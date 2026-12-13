<#
.SYNOPSIS
Installs jfplay.exe for the current user and makes jfplay: links open with it.

.DESCRIPTION
No admin rights needed.
- From a release zip: installs the ready-made jfplay.exe that sits next to this script.
- From the source code: builds jfplay.exe first, which needs the .NET 11 SDK (or newer):
  winget install Microsoft.DotNet.SDK.11
An existing jfplay.ini is replaced by this version's file only if its settings are the same as this
version's (only comments differ, your own comments included); otherwise it is kept as it is.

.PARAMETER InstallDir
Where jfplay.exe and jfplay.ini go. Default: %LOCALAPPDATA%\Programs\jfplay
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\jfplay')
)

$ErrorActionPreference = 'Stop'

$exeSource = Join-Path $PSScriptRoot 'jfplay.exe'
if (Test-Path -LiteralPath $exeSource) {
    Write-Host 'Installing the ready-made jfplay.exe from this folder.'
} else {
    # Build from source. No usage data to Microsoft, no welcome banner, no ASP.NET development certificate.
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $env:DOTNET_NOLOGO = '1'
    $env:DOTNET_GENERATE_ASPNET_CERTIFICATE = 'false'

    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
        throw 'Building jfplay.exe needs the .NET SDK. Install it with: winget install Microsoft.DotNet.SDK.11 (or download a ready-made release instead).'
    }
    $sdks = @(dotnet --list-sdks | Where-Object { $_ -match '^(\d+)\.' -and [int]$Matches[1] -ge 11 })
    if ($sdks.Count -eq 0) {
        throw 'Building jfplay.exe needs the .NET 11 SDK or newer. Install it with: winget install Microsoft.DotNet.SDK.11'
    }

    $publishDir = Join-Path $PSScriptRoot 'publish'
    dotnet publish (Join-Path $PSScriptRoot 'src\jfplay.csproj') --configuration Release --output $publishDir --nologo
    if ($LASTEXITCODE -ne 0) {
        throw "Building jfplay.exe failed (dotnet publish exit code $LASTEXITCODE)."
    }
    $exeSource = Join-Path $publishDir 'jfplay.exe'
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$exe = Join-Path $InstallDir 'jfplay.exe'
try {
    Copy-Item -LiteralPath $exeSource -Destination $exe -Force
} catch {
    throw "Could not replace $exe. Is a jfplay message box still open? Close it and run install.ps1 again."
}
# A copy keeps the zip's "downloaded from the internet" mark. Remove it from the installed jfplay.exe
# only, as installers do, so Windows does not show a security prompt when a jfplay: link starts it.
Unblock-File -LiteralPath $exe

# The setting lines of an ini file, without comments and blank lines.
function Get-SettingLines([string]$file) {
    @(Get-Content -LiteralPath $file | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^[;#]' }) -join "`n"
}

$iniSource = Join-Path $PSScriptRoot 'jfplay.ini'
$ini = Join-Path $InstallDir 'jfplay.ini'
if (-not (Test-Path -LiteralPath $ini)) {
    Copy-Item -LiteralPath $iniSource -Destination $ini
    Write-Host "Settings: $ini"
} elseif ((Get-SettingLines $ini) -ceq (Get-SettingLines $iniSource)) {
    Copy-Item -LiteralPath $iniSource -Destination $ini -Force
    Write-Host "Settings file replaced by this version's (your settings were the same as its settings): $ini"
} else {
    Write-Host "Kept your settings: $ini"
    Write-Host "This version's default settings are in $iniSource; compare the two if you want its new comments or settings."
}

$register = Start-Process -FilePath $exe -ArgumentList '--register' -NoNewWindow -Wait -PassThru
if ($register.ExitCode -ne 0) {
    throw "jfplay.exe --register failed (exit code $($register.ExitCode)). The jfplay.exe that is not self-contained needs the .NET 11 runtime or newer: winget install Microsoft.DotNet.Runtime.11"
}

Write-Host "Installed: $exe"
Write-Host 'jfplay: links now open with it.'
Write-Host ''
Write-Host 'Next: install the userscript in Violentmonkey from'
Write-Host '  https://raw.githubusercontent.com/zotabee/jfplay/main/jfplay.user.js'
Write-Host 'then reload Jellyfin and press Play.'
Write-Host 'The first time, your browser asks whether Jellyfin may open jfplay links: tick "Always allow".'
