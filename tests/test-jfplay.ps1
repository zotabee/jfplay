<#
.SYNOPSIS
Checks jfplay.exe without starting any player: every case runs with --dry-run.

.DESCRIPTION
Needs PowerShell 7. Build first, from the project folder:
    dotnet publish src -c Release -o publish
then run:
    pwsh -File tests\test-jfplay.ps1

The exe is copied to a temporary folder with a test jfplay.ini and empty stand-in player files,
so your installed jfplay, its settings and your players are never touched.
#>
param(
    [string]$Exe = (Join-Path $PSScriptRoot '..\publish\jfplay.exe'),
    [string]$IniSource = (Join-Path $PSScriptRoot '..\jfplay.ini')
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Exe)) {
    throw "jfplay.exe not found: $Exe`nBuild it first: dotnet publish src -c Release -o publish"
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('jfplay-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$bin = Join-Path $work 'bin'
$players = Join-Path $work 'players'
$media = Join-Path $work 'media'
$other = Join-Path $work 'other'
$jfplay = Join-Path $bin 'jfplay.exe'
$ini = Join-Path $bin 'jfplay.ini'

function Hex([string]$s) { [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($s)).ToLowerInvariant() }
function Link([string]$path, [long]$ms = 0) { "jfplay:v1/$ms/$(Hex $path)" }

function Run([string[]]$argv) {
    $o = Join-Path $work 'out.txt'; $e = Join-Path $work 'err.txt'
    $p = Start-Process -FilePath $jfplay -ArgumentList $argv -Wait -PassThru -NoNewWindow -RedirectStandardOutput $o -RedirectStandardError $e
    [pscustomobject]@{ Code = $p.ExitCode; Out = (Get-Content -Raw $o); Err = (Get-Content -Raw $e) }
}

function SetIni([hashtable]$replace) {
    $text = $baseIni
    foreach ($k in $replace.Keys) { $text = $text -replace $k, $replace[$k] }
    Set-Content -LiteralPath $ini -Value $text -NoNewline
}

$results = [Collections.Generic.List[object]]::new()
function Check([string]$name, $r, [int]$code, [string]$expect) {
    $text = "$($r.Out)$($r.Err)"
    $ok = ($r.Code -eq $code) -and ($expect -eq '' -or $text.Contains($expect))
    $results.Add([pscustomobject]@{ Ok = $(if ($ok) { 'PASS' } else { 'FAIL' }); Test = $name; Code = $r.Code; Output = ($text -replace "`r?`n", ' | ').Trim() })
}
function Fail([string]$name, [string]$output) {
    $results.Add([pscustomobject]@{ Ok = 'FAIL'; Test = $name; Code = ''; Output = $output })
}
function Skip([string]$name, [string]$why) {
    $results.Add([pscustomobject]@{ Ok = 'SKIP'; Test = $name; Code = ''; Output = $why })
}
$commandKey = 'HKCU:\Software\Classes\jfplay\shell\open\command'
function RegisteredCommand { (Get-ItemProperty -LiteralPath $commandKey -ErrorAction SilentlyContinue).'(default)' }

$oldPath = $env:PATH
try {
    New-Item -ItemType Directory $bin, $players, $media, $other | Out-Null
    Copy-Item -LiteralPath $Exe -Destination $jfplay

    # Stand-in players: jfplay only checks that the file exists, and --dry-run never starts it.
    foreach ($name in 'mpc-hc64.exe', 'mpvnet.exe', 'mpc-qt.exe') {
        New-Item -ItemType File (Join-Path $players $name) | Out-Null
    }
    $baseIni = (Get-Content -Raw -LiteralPath $IniSource).Replace('%ProgramFiles%\MPC-HC\mpc-hc64.exe', '%JFPLAY_TEST_PLAYERS%\mpc-hc64.exe')
    $baseIni = $baseIni.Replace('%LOCALAPPDATA%\Programs\mpv.net\mpvnet.exe', '%JFPLAY_TEST_PLAYERS%\mpvnet.exe')
    if (-not $baseIni.Contains('%JFPLAY_TEST_PLAYERS%\mpc-hc64.exe') -or -not $baseIni.Contains('%JFPLAY_TEST_PLAYERS%\mpvnet.exe')) {
        throw "The player paths in $IniSource are not the default ones; update this test."
    }
    $env:JFPLAY_TEST_PLAYERS = $players
    $env:PATH = "$players;$oldPath"

    # Test media: empty files are enough, jfplay only checks existence and extension.
    $movie = Join-Path $media 'Film été (2020) {start} [1080p].mkv'
    $text = Join-Path $media 'notes.txt'
    $dvd = Join-Path $media 'Some DVD'
    $tool = Join-Path $other 'tool.exe'
    New-Item -ItemType File $movie, $text, $tool | Out-Null
    New-Item -ItemType Directory "$dvd\VIDEO_TS" | Out-Null
    New-Item -ItemType File "$dvd\VIDEO_TS\VIDEO_TS.IFO" | Out-Null

    # --- players and arguments
    SetIni @{}
    $r = Run @('--dry-run', (Link $movie 1234567))
    Check 'MPC-HC: resume, close, odd file name' $r 0 "`"$movie`" /new /play /fullscreen /start 1234567 /close"
    Check 'player path from an environment variable' $r 0 "$players\mpc-hc64.exe"

    SetIni @{ 'close_at_end = yes' = 'close_at_end = no' }
    $r = Run @('--dry-run', (Link $movie 0))
    Check 'close_at_end = no' $r 0 "`"$movie`" /new /play /fullscreen /start 0"
    if ($r.Out -match '/close') { Fail 'close_at_end = no drops /close' $r.Out }

    SetIni @{ 'player = MPC-HC' = 'player = mpv.net' }
    Check 'mpv.net line' (Run @('--dry-run', (Link $movie 1234567))) 0 "--process-instance=multi --fs --autocreate-playlist=no --resume-playback=no --start=1234 --keep-open=no --idle=no `"$movie`""

    SetIni @{ 'player = MPC-HC' = 'player = mpc-qt' }
    $r = Run @('--dry-run', (Link $movie 5000))
    Check 'mpc-qt found on PATH' $r 0 "$players\mpc-qt.exe"
    if ((($r.Out -split "`r?`n")[1]) -ne "`"$movie`"") { Fail 'mpc-qt gets the file only' $r.Out }

    # --- links and paths
    SetIni @{}
    Check 'DVD folder -> VIDEO_TS.IFO' (Run @('--dry-run', (Link $dvd 0))) 0 "$dvd\VIDEO_TS\VIDEO_TS.IFO"
    Check 'trailing slash in link' (Run @('--dry-run', ((Link $movie 0) + '/'))) 0 "`"$movie`""
    Check 'uppercase hex' (Run @('--dry-run', ('jfplay:v1/0/' + [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($movie))))) 0 "`"$movie`""
    Check 'uppercase scheme' (Run @('--dry-run', ('JFPLAY:V1/0/' + (Hex $movie)))) 0 "`"$movie`""
    $c1 = Join-Path $media ('Don' + [char]0x92 + 't.mkv'); New-Item -ItemType File $c1 | Out-Null
    Check 'C1 control character in a file name' (Run @('--dry-run', (Link $c1))) 0 "`"$c1`""

    Check 'not a video' (Run @('--dry-run', (Link $text))) 1 'only opens video files'
    $asx = Join-Path $media 'list.asx'; New-Item -ItemType File $asx | Out-Null
    Check '.asx refused (URL playlist)' (Run @('--dry-run', (Link $asx))) 1 'only opens video files'
    Check 'dot-dot to an exe refused' (Run @('--dry-run', (Link "$media\..\other\tool.exe"))) 1 'only opens video files'
    Check 'missing file' (Run @('--dry-run', (Link (Join-Path $media 'nope.mkv')))) 1 'File not found'
    Check 'folder without disc' (Run @('--dry-run', (Link $media))) 1 'no DVD or Blu-ray'
    Check 'UNC refused by default' (Run @('--dry-run', (Link '\\192.0.2.1\share\x.mkv'))) 1 'network share'
    Check 'device path refused' (Run @('--dry-run', (Link ('\\?\' + $movie)))) 1 'not a local file path'
    Check 'relative path refused' (Run @('--dry-run', (Link 'x.mkv'))) 1 'not a local file path'
    Check 'switch-like path refused' (Run @('--dry-run', (Link '/shutdown'))) 1 'not a local file path'
    Check 'quote in path refused' (Run @('--dry-run', (Link 'C:\a" /shutdown "b.mkv'))) 1 'characters jfplay does not accept'
    Check 'newline in path refused' (Run @('--dry-run', (Link "C:\a`nb.mkv"))) 1 'characters jfplay does not accept'
    Check 'unknown link version' (Run @('--dry-run', ('jfplay:v2/0/' + (Hex $movie)))) 1 'format this jfplay.exe does not know'
    Check 'odd hex length' (Run @('--dry-run', 'jfplay:v1/0/abc')) 1 'damaged'
    Check 'non-hex' (Run @('--dry-run', 'jfplay:v1/0/zz')) 1 'damaged'
    Check 'start too long' (Run @('--dry-run', ('jfplay:v1/1234567890123/' + (Hex $movie)))) 1 'damaged'
    Check 'negative start' (Run @('--dry-run', ('jfplay:v1/-5/' + (Hex $movie)))) 1 'damaged'
    Check 'extra part' (Run @('--dry-run', ('jfplay:v1/0/' + (Hex $movie) + '/ff'))) 1 'damaged'
    Check 'invalid UTF-8' (Run @('--dry-run', 'jfplay:v1/0/c3')) 1 'damaged'

    # --- command line
    Check 'two arguments -> status, no play' (Run @('--dry-run', (Link $movie), '--register')) 0 'Opens jfplay: links'
    $before = RegisteredCommand
    Check '--dry-run --register only shows status' (Run @('--dry-run', '--register')) 0 'Opens jfplay: links'
    Check '--dry-run --unregister only shows status' (Run @('--dry-run', '--unregister')) 0 'Opens jfplay: links'
    $after = RegisteredCommand
    if ($after -ne $before) {
        Fail 'registry untouched by --dry-run' "The jfplay: link command changed from [$before] to [$after]. Run install.ps1 again to restore it."
    }
    Check 'no arguments -> status' (Run @('--dry-run')) 0 'Opens jfplay: links'

    # --- settings file
    SetIni @{ 'player = MPC-HC' = 'player = VLC' }
    Check 'unknown player' (Run @('--dry-run', (Link $movie))) 1 'has no [VLC] section'
    SetIni @{ 'close_at_end = yes' = 'close_at_end = maybe' }
    Check 'bad yes/no' (Run @('--dry-run', (Link $movie))) 1 'must be yes or no'
    SetIni @{ 'close_at_end = yes' = 'close_at_ned = yes' }
    Check 'typo in a key' (Run @('--dry-run', (Link $movie))) 1 'unknown setting "close_at_ned"'
    SetIni @{ 'close_at_end = yes' = '' }
    Add-Content -LiteralPath $ini -Value 'close_at_end = yes'
    Check 'global key inside a section' (Run @('--dry-run', (Link $movie))) 1 'must come before the first [section]'
    SetIni @{ '(\[MPC-HC\]\r?\n)' = "`$1path = C:\nope.exe`r`n" }
    Check 'key set twice' (Run @('--dry-run', (Link $movie))) 1 'is set twice'
    SetIni @{ '"\{file\}" /new' = '/new' }
    Check 'args without {file}' (Run @('--dry-run', (Link $movie))) 1 'must contain {file}'
    SetIni @{ '"\{file\}" /new /play' = '"{file}" /title "A  B" /new /play' }
    Check 'quoted double spaces kept' (Run @('--dry-run', (Link $movie 0))) 0 '/title "A  B" /new'
    SetIni @{ 'mpc-hc64\.exe' = 'nosuchplayer.exe' }
    Check 'player exe missing' (Run @('--dry-run', (Link $movie))) 1 'was not found'
    # An ini saved in the PC's ANSI code page, as older editors do (only testable where that code page has 'é').
    $ansi = [Text.Encoding]::GetEncoding(0)
    if ($ansi.CodePage -ne 65001 -and $ansi.GetString($ansi.GetBytes('é')) -eq 'é') {
        SetIni @{ '%JFPLAY_TEST_PLAYERS%\\mpc-hc64' = 'C:\Programmé\mpc-hc64' }
        [IO.File]::WriteAllText($ini, [IO.File]::ReadAllText($ini), $ansi)
        Check 'ANSI ini with an accent' (Run @('--dry-run', (Link $movie))) 1 'C:\Programmé\mpc-hc64.exe'
    } else {
        Skip 'ANSI ini with an accent' "code page $($ansi.CodePage) has no 'é' or is UTF-8"
    }
    SetIni @{}
    [IO.File]::WriteAllText($ini, [IO.File]::ReadAllText($ini), [Text.Encoding]::Unicode)
    Check 'UTF-16 ini' (Run @('--dry-run', (Link $movie 0))) 0 '/new /play /fullscreen /start 0 /close'
    Remove-Item -LiteralPath $ini
    Check 'missing ini' (Run @('--dry-run', (Link $movie))) 1 'settings file is missing'
}
finally {
    $env:PATH = $oldPath
    Remove-Item Env:JFPLAY_TEST_PLAYERS -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

$results | Format-Table -AutoSize -Wrap | Out-String -Width 220
$failed = @($results | Where-Object Ok -eq 'FAIL').Count
$skipped = @($results | Where-Object Ok -eq 'SKIP').Count
'{0} passed, {1} failed{2}' -f ($results.Count - $failed - $skipped), $failed, $(if ($skipped) { ", $skipped skipped" } else { '' })
if ($failed) { exit 1 }
