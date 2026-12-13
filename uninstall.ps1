<#
.SYNOPSIS
Removes the jfplay: link registration and the installed jfplay.exe (and jfplay.ini unless -KeepSettings).

.PARAMETER InstallDir
Where jfplay was installed. Default: %LOCALAPPDATA%\Programs\jfplay

.PARAMETER KeepSettings
Keep jfplay.ini.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\jfplay'),
    [switch]$KeepSettings
)

$ErrorActionPreference = 'Stop'

$key = 'HKCU:\Software\Classes\jfplay'
if (Test-Path -LiteralPath $key) {
    Remove-Item -LiteralPath $key -Recurse -Force
    Write-Host 'Removed the jfplay: link registration.'
}

$exe = Join-Path $InstallDir 'jfplay.exe'
if (Test-Path -LiteralPath $exe) {
    Remove-Item -LiteralPath $exe -Force
    Write-Host "Removed $exe"
}

$ini = Join-Path $InstallDir 'jfplay.ini'
if ((Test-Path -LiteralPath $ini) -and -not $KeepSettings) {
    Remove-Item -LiteralPath $ini -Force
    Write-Host "Removed $ini"
}

if ((Test-Path -LiteralPath $InstallDir) -and -not (Get-ChildItem -LiteralPath $InstallDir -Force)) {
    Remove-Item -LiteralPath $InstallDir -Force
}

Write-Host ''
Write-Host 'Also remove the jfplay userscript in Violentmonkey.'
Write-Host 'Your browser keeps its "Always allow" choice for jfplay links. To clear it, open Jellyfin,'
Write-Host 'click the icon left of the address and remove the "Open applications" permission.'
