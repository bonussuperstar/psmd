<#
.SYNOPSIS
PSMD — Sega Mega Drive / Genesis Emulator in PowerShell + Modular C#.
.DESCRIPTION
Compiles/loads the C# emulation engine (core\*.cs) and launches the
WinForms GUI and Dev Tools (Stereo R/L Oscilloscopes, Sprites/Tiles/Tilemaps,
68000 Disassembler & Memory Hex Viewer).
#>
param(
    [string]$RomPath = '',
    [switch]$Recompile
)

$ErrorActionPreference = 'Stop'
$rootDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($rootDir)) {
    $rootDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}

# WinForms requires STA thread
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', $MyInvocation.MyCommand.Path)
    if ($RomPath) { $argsList += @('-RomPath', $RomPath) }
    if ($Recompile) { $argsList += '-Recompile' }
    & powershell.exe @argsList
    exit $LASTEXITCODE
}

. (Join-Path $rootDir 'ui\ModuleLoader.ps1')
Import-PsmdCore -RootDir $rootDir -ForceRecompile:$Recompile

. (Join-Path $rootDir 'ui\ConfigManager.ps1')
. (Join-Path $rootDir 'ui\UiHelpers.ps1')
. (Join-Path $rootDir 'ui\DevAudioForm.ps1')
. (Join-Path $rootDir 'ui\DevVideoForm.ps1')
. (Join-Path $rootDir 'ui\DevDebugForm.ps1')
. (Join-Path $rootDir 'ui\DevSvpForm.ps1')
. (Join-Path $rootDir 'ui\MainForm.ps1')

Start-PsmdMainForm -RootDir $rootDir -InitialRomPath $RomPath
