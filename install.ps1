<#
.SYNOPSIS
Builds jfplay.exe, installs it for the current user and makes jfplay: links open with it.

.DESCRIPTION
No admin rights needed. Needs the .NET 11 SDK (or newer): winget install Microsoft.DotNet.SDK.11
Your jfplay.ini is kept if it already exists.

.PARAMETER InstallDir
Where jfplay.exe and jfplay.ini go. Default: %LOCALAPPDATA%\Programs\jfplay
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\jfplay')
)

$ErrorActionPreference = 'Stop'

# No usage data to Microsoft, no welcome banner, no ASP.NET development certificate on first use.
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_NOLOGO = '1'
$env:DOTNET_GENERATE_ASPNET_CERTIFICATE = 'false'

if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    throw 'The .NET SDK is not installed. Install it with: winget install Microsoft.DotNet.SDK.11'
}
$sdks = @(dotnet --list-sdks | Where-Object { $_ -match '^(\d+)\.' -and [int]$Matches[1] -ge 11 })
if ($sdks.Count -eq 0) {
    throw 'jfplay needs the .NET 11 SDK or newer. Install it with: winget install Microsoft.DotNet.SDK.11'
}

$publishDir = Join-Path $PSScriptRoot 'publish'
dotnet publish (Join-Path $PSScriptRoot 'src\jfplay.csproj') --configuration Release --output $publishDir --nologo
if ($LASTEXITCODE -ne 0) {
    throw "Building jfplay.exe failed (dotnet publish exit code $LASTEXITCODE)."
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$exe = Join-Path $InstallDir 'jfplay.exe'
try {
    Copy-Item -LiteralPath (Join-Path $publishDir 'jfplay.exe') -Destination $exe -Force
} catch {
    throw "Could not replace $exe. Is a jfplay message box still open? Close it and run install.ps1 again."
}

$ini = Join-Path $InstallDir 'jfplay.ini'
if (Test-Path -LiteralPath $ini) {
    Write-Host "Kept your settings: $ini"
} else {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'jfplay.ini') -Destination $ini
    Write-Host "Settings: $ini"
}

$register = Start-Process -FilePath $exe -ArgumentList '--register' -Wait -PassThru
if ($register.ExitCode -ne 0) {
    throw "jfplay.exe --register failed (exit code $($register.ExitCode))."
}

Write-Host "Installed: $exe"
Write-Host 'jfplay: links now open with it.'
Write-Host ''
Write-Host 'Next: install the userscript in Violentmonkey from'
Write-Host '  https://raw.githubusercontent.com/zotabee/jfplay/main/jfplay.user.js'
Write-Host 'then reload Jellyfin and press Play.'
Write-Host 'The first time, your browser asks whether Jellyfin may open jfplay links: tick "Always allow".'
