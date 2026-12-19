<#
.SYNOPSIS
Manages loading, saving, and default options for PSMD Emulator (config.json).
#>

function Get-PsmdDefaultConfig {
    return [ordered]@{
        VideoScale       = 2
        Scanlines        = $false
        AudioEnabled     = $true
        AudioMuted       = $false
        MasterVolume     = 100
        RegionMode       = 'Auto'   # Auto, NTSCU, NTSCJ, PAL
        SixButtonPad     = $false
        LastRomDir       = ''
        RecentRoms       = @()
        ScopeTrigger     = $true
        ScopeZoom        = 1        # 1, 2, 4
        ScopeOverlayMode = $false
        KeyMap           = [ordered]@{
            Up    = 'Up'
            Down  = 'Down'
            Left  = 'Left'
            Right = 'Right'
            A     = 'Z'
            B     = 'X'
            C     = 'C'
            Start = 'Return'
            X     = 'A'
            Y     = 'S'
            Z     = 'D'
            Mode  = 'ShiftKey'
        }
    }
}

function Load-PsmdConfig {
    param([string]$RootDir)

    $cfgPath = Join-Path $RootDir 'config.json'
    $def = Get-PsmdDefaultConfig

    if (-not (Test-Path $cfgPath)) {
        return $def
    }

    try {
        $raw = Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $raw.VideoScale)       { $def.VideoScale = [int]$raw.VideoScale }
        if ($null -ne $raw.Scanlines)        { $def.Scanlines = [bool]$raw.Scanlines }
        if ($null -ne $raw.AudioEnabled)     { $def.AudioEnabled = [bool]$raw.AudioEnabled }
        if ($null -ne $raw.AudioMuted)       { $def.AudioMuted = [bool]$raw.AudioMuted }
        if ($null -ne $raw.MasterVolume)     { $def.MasterVolume = [int]$raw.MasterVolume }
        if ($null -ne $raw.RegionMode)       { $def.RegionMode = [string]$raw.RegionMode }
        if ($null -ne $raw.SixButtonPad)     { $def.SixButtonPad = [bool]$raw.SixButtonPad }
        if ($null -ne $raw.LastRomDir)       { $def.LastRomDir = [string]$raw.LastRomDir }
        if ($null -ne $raw.RecentRoms)       { $def.RecentRoms = @($raw.RecentRoms) }
        if ($null -ne $raw.ScopeTrigger)     { $def.ScopeTrigger = [bool]$raw.ScopeTrigger }
        if ($null -ne $raw.ScopeZoom)        { $def.ScopeZoom = [int]$raw.ScopeZoom }
        if ($null -ne $raw.ScopeOverlayMode) { $def.ScopeOverlayMode = [bool]$raw.ScopeOverlayMode }

        if ($null -ne $raw.KeyMap) {
            foreach ($k in @($def.KeyMap.Keys)) {
                $prop = $raw.KeyMap.PSObject.Properties[$k]
                if ($null -ne $prop -and -not [string]::IsNullOrEmpty([string]$prop.Value)) {
                    $def.KeyMap[$k] = [string]$prop.Value
                }
            }
        }
    }
    catch {
        # Keep defaults on corrupt JSON
    }
    return $def
}

function Save-PsmdConfig {
    param(
        [string]$RootDir,
        [System.Collections.IDictionary]$Config
    )
    $cfgPath = Join-Path $RootDir 'config.json'
    try {
        $json = $Config | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($cfgPath, $json, [System.Text.Encoding]::UTF8)
    }
    catch { }
}

function Add-PsmdRecentRom {
    param(
        [System.Collections.IDictionary]$Config,
        [string]$Path
    )
    if ([string]::IsNullOrEmpty($Path)) { return }
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add($Path)
    foreach ($item in $Config.RecentRoms) {
        if ($item -and ($item -ne $Path) -and ($list.Count -lt 8)) {
            [void]$list.Add($item)
        }
    }
    $Config.RecentRoms = @($list)
    $Config.LastRomDir = [System.IO.Path]::GetDirectoryName($Path)
}

function Build-PsmdKeyLookup {
    param([System.Collections.IDictionary]$KeyMap)

    $lookup = @{}
    $flagMap = @{
        'Up'    = [Psmd.Core.PadButtons]::Up
        'Down'  = [Psmd.Core.PadButtons]::Down
        'Left'  = [Psmd.Core.PadButtons]::Left
        'Right' = [Psmd.Core.PadButtons]::Right
        'A'     = [Psmd.Core.PadButtons]::A
        'B'     = [Psmd.Core.PadButtons]::B
        'C'     = [Psmd.Core.PadButtons]::C
        'Start' = [Psmd.Core.PadButtons]::Start
        'X'     = [Psmd.Core.PadButtons]::X
        'Y'     = [Psmd.Core.PadButtons]::Y
        'Z'     = [Psmd.Core.PadButtons]::Z
        'Mode'  = [Psmd.Core.PadButtons]::Mode
    }

    foreach ($btnName in $KeyMap.Keys) {
        $keyStr = $KeyMap[$btnName]
        try {
            $kEnum = [System.Windows.Forms.Keys]::Parse([System.Windows.Forms.Keys], $keyStr)
            $lookup[[int]$kEnum] = $flagMap[$btnName]
        }
        catch { }
    }
    return $lookup
}
