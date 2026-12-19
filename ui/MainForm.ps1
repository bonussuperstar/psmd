<#
.SYNOPSIS
Main Emulator WinForms Window: Single Menu Bar, Options, Drag&Drop,
High-Precision 60Hz/50Hz Loop, Keyboard Input, and Dev Tools Orchestration.
#>

function Start-PsmdMainForm {
    param(
        [string]$RootDir,
        [string]$InitialRomPath = ''
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $config = Load-PsmdConfig -RootDir $RootDir
    $system = New-Object Psmd.Core.MegaDriveSystem
    $system.AudioEnabled = [bool]$config.AudioEnabled
    $system.Audio.MasterVolume = [float]([int]$config.MasterVolume / 100.0)
    $system.Audio.Muted = [bool]$config.AudioMuted

    if (-not [string]::IsNullOrEmpty($InitialRomPath) -and (Test-Path $InitialRomPath)) {
        try {
            $system.LoadRomFile($InitialRomPath)
            Add-PsmdRecentRom -Config $config -Path $InitialRomPath
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("Error en carregar la ROM: $_", "PSMD", 'OK', 'Error') | Out-Null
        }
    }

    $onAudioChanged = {
        if ($null -ne $script:MainUi) {
            & $script:MainUi.SyncVolumeUi
            Save-PsmdConfig -RootDir $script:MainUi.RootDir -Config $script:MainUi.Config
        }
    }

    $devAudioForm = New-PsmdDevAudioForm -System $system -Config $config -OnAudioSettingsChanged $onAudioChanged
    $devVideoForm = New-PsmdDevVideoForm -System $system
    $devDebugForm = New-PsmdDevDebugForm -System $system
    $devSvpForm   = New-PsmdDevSvpForm -System $system

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "PSMD — Emulador Sega Mega Drive"
    $form.StartPosition = 'CenterScreen'
    $form.BackColor = [System.Drawing.Color]::FromArgb(14, 17, 23)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $form.KeyPreview = $true
    $form.AllowDrop = $true

    $script:MainUi = @{
        RootDir      = $RootDir
        Config       = $config
        System       = $system
        Form         = $form
        DevAudioForm = $devAudioForm
        DevVideoForm = $devVideoForm
        DevDebugForm = $devDebugForm
        DevSvpForm   = $devSvpForm
        FrameBmp     = New-Object System.Drawing.Bitmap(320, 224, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        KeyLookup    = Build-PsmdKeyLookup -KeyMap $config.KeyMap
        PressedKeys  = New-Object 'System.Collections.Generic.HashSet[int]'
        Stopwatch    = [System.Diagnostics.Stopwatch]::StartNew()
        LastTickSec  = 0.0
        AccSec       = 0.0
        FpsFrames    = 0
        FpsTimer     = 0.0
        CurrentFps   = 0.0
        IdleFontBig  = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
        IdleFontSub  = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Regular)
        IdleBrush1   = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(0, 229, 255))
        IdleBrush2   = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(148, 163, 184))
    }

    # =========================================================================
    # Single Clean Menu Strip
    # =========================================================================
    $menu = New-Object System.Windows.Forms.MenuStrip
    $menu.BackColor = [System.Drawing.Color]::FromArgb(26, 31, 41)
    $menu.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $form.MainMenuStrip = $menu
    $form.Controls.Add($menu)
    $script:MainUi.Menu = $menu

    $mFile = New-Object System.Windows.Forms.ToolStripMenuItem("&Fitxer")
    $mOpen = New-Object System.Windows.Forms.ToolStripMenuItem("&Obrir ROM (.bin/.md/.gen/.smd/.zip)...")
    $mOpen.ShortcutKeys = [System.Windows.Forms.Keys]'Control, O'
    $mRecent = New-Object System.Windows.Forms.ToolStripMenuItem("ROMs &Recents")
    $mDemo = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar &Demo Integrada (Test Stereo/VDP)")
    $mRomInfo = New-Object System.Windows.Forms.ToolStripMenuItem("&Informació de la ROM...")
    $mExit = New-Object System.Windows.Forms.ToolStripMenuItem("&Sortir")
    [void]$mFile.DropDownItems.AddRange(@($mOpen, $mRecent, $mDemo, (New-Object System.Windows.Forms.ToolStripSeparator), $mRomInfo, (New-Object System.Windows.Forms.ToolStripSeparator), $mExit))
    [void]$menu.Items.Add($mFile)

    $mEmu = New-Object System.Windows.Forms.ToolStripMenuItem("&Emulació")
    $mPause = New-Object System.Windows.Forms.ToolStripMenuItem("&Pausa / Continuar")
    $mPause.ShortcutKeys = [System.Windows.Forms.Keys]::F5
    $mStepFrame = New-Object System.Windows.Forms.ToolStripMenuItem("Avançar &1 Frame")
    $mStepFrame.ShortcutKeys = [System.Windows.Forms.Keys]::F6
    $mReset = New-Object System.Windows.Forms.ToolStripMenuItem("&Reiniciar Consola")
    $mReset.ShortcutKeys = [System.Windows.Forms.Keys]'Control, R'

    $mRegion = New-Object System.Windows.Forms.ToolStripMenuItem("Re&gió")
    $mRegAuto  = New-Object System.Windows.Forms.ToolStripMenuItem("Auto (segons ROM)")
    $mRegNtscU = New-Object System.Windows.Forms.ToolStripMenuItem("NTSC-U (60 Hz)")
    $mRegNtscJ = New-Object System.Windows.Forms.ToolStripMenuItem("NTSC-J (60 Hz)")
    $mRegPal   = New-Object System.Windows.Forms.ToolStripMenuItem("PAL (50 Hz)")
    [void]$mRegion.DropDownItems.AddRange(@($mRegAuto, $mRegNtscU, $mRegNtscJ, $mRegPal))

    $mPad = New-Object System.Windows.Forms.ToolStripMenuItem("&Comandament 1")
    $mPad3 = New-Object System.Windows.Forms.ToolStripMenuItem("3 Botons (A, B, C)")
    $mPad6 = New-Object System.Windows.Forms.ToolStripMenuItem("6 Botons (A, B, C, X, Y, Z, Mode)")
    [void]$mPad.DropDownItems.AddRange(@($mPad3, $mPad6))

    [void]$mEmu.DropDownItems.AddRange(@($mPause, $mStepFrame, $mReset, (New-Object System.Windows.Forms.ToolStripSeparator), $mRegion, $mPad))
    [void]$menu.Items.Add($mEmu)

    $mOpts = New-Object System.Windows.Forms.ToolStripMenuItem("&Opcions")
    $mScale = New-Object System.Windows.Forms.ToolStripMenuItem("&Escala de Vídeo")
    $mSc1 = New-Object System.Windows.Forms.ToolStripMenuItem("1x (320x224)")
    $mSc2 = New-Object System.Windows.Forms.ToolStripMenuItem("2x (640x448)")
    $mSc3 = New-Object System.Windows.Forms.ToolStripMenuItem("3x (960x672)")
    $mSc4 = New-Object System.Windows.Forms.ToolStripMenuItem("4x (1280x896)")
    [void]$mScale.DropDownItems.AddRange(@($mSc1, $mSc2, $mSc3, $mSc4))

    $mScanlines = New-Object System.Windows.Forms.ToolStripMenuItem("Scanlines &CRT")
    $mAudioEn   = New-Object System.Windows.Forms.ToolStripMenuItem("&Àudio Activat")
    $mKeysDlg   = New-Object System.Windows.Forms.ToolStripMenuItem("Configurar &Teclat...")
    [void]$mOpts.DropDownItems.AddRange(@($mScale, $mScanlines, (New-Object System.Windows.Forms.ToolStripSeparator), $mAudioEn, (New-Object System.Windows.Forms.ToolStripSeparator), $mKeysDlg))
    [void]$menu.Items.Add($mOpts)

    $mDev = New-Object System.Windows.Forms.ToolStripMenuItem("Eines &Dev")
    $mDevAudio = New-Object System.Windows.Forms.ToolStripMenuItem("Visualitzador d'Àudio i &Oscil·loscopis Stereo R/L")
    $mDevAudio.ShortcutKeys = [System.Windows.Forms.Keys]::F9
    $mDevVideo = New-Object System.Windows.Forms.ToolStripMenuItem("Inspector de &Vídeo: Sprites, Tiles, Tileset i Tilemaps")
    $mDevVideo.ShortcutKeys = [System.Windows.Forms.Keys]::F10
    $mDevDebug = New-Object System.Windows.Forms.ToolStripMenuItem("&Debugger 68K, Desensamblador i Memòria Hex")
    $mDevDebug.ShortcutKeys = [System.Windows.Forms.Keys]::F11
    $mDevSvp   = New-Object System.Windows.Forms.ToolStripMenuItem("Inspector &SVP (SSP1601)")
    $mDevSvp.ShortcutKeys = [System.Windows.Forms.Keys]::F12
    $mDevVis   = New-Object System.Windows.Forms.ToolStripMenuItem("Visualitzadors &musicals")
    $mDevVisPlaceholder = New-Object System.Windows.Forms.ToolStripMenuItem("(Carregant...)")
    $mDevVisPlaceholder.Enabled = $false
    [void]$mDevVis.DropDownItems.Add($mDevVisPlaceholder)
    $mDevAll   = New-Object System.Windows.Forms.ToolStripMenuItem("&Obrir Totes les Eines Dev")
    [void]$mDev.DropDownItems.AddRange(@($mDevAudio, $mDevVideo, $mDevDebug, $mDevSvp, (New-Object System.Windows.Forms.ToolStripSeparator), $mDevVis, (New-Object System.Windows.Forms.ToolStripSeparator), $mDevAll))
    [void]$menu.Items.Add($mDev)

    $script:MainUi.SyncVolumeUi = {
        $u = $script:MainUi
        $v = [int]$u.Config.MasterVolume
        $muted = (-not [bool]$u.Config.AudioEnabled) -or [bool]$u.Config.AudioMuted
        if ($null -ne $u.StVol) {
            $u.StVol.Text = if ($muted) { "Vol: Silenci" } else { "Vol: $v%" }
        }
        if ($null -ne $u.DevAudioForm -and $null -ne $u.DevAudioForm.Tag) {
            & $u.DevAudioForm.Tag -SyncVol
        }
    }

    # =========================================================================
    # Status Strip
    # =========================================================================
    $statusStrip = New-Object System.Windows.Forms.StatusStrip
    $statusStrip.BackColor = [System.Drawing.Color]::FromArgb(22, 27, 36)
    $statusStrip.ForeColor = [System.Drawing.Color]::FromArgb(180, 194, 212)
    $stRom    = New-Object System.Windows.Forms.ToolStripStatusLabel("ROM: Cap ROM carregada")
    $stFps    = New-Object System.Windows.Forms.ToolStripStatusLabel("FPS: --")
    $stRegion = New-Object System.Windows.Forms.ToolStripStatusLabel("NTSC 60Hz")
    $stAudio  = New-Object System.Windows.Forms.ToolStripStatusLabel("L/R: -- dB")
    $volInitTxt = if ((-not $config.AudioEnabled) -or $config.AudioMuted) { "Vol: Silenci" } else { "Vol: $($config.MasterVolume)%" }
    $stVol    = New-Object System.Windows.Forms.ToolStripStatusLabel($volInitTxt)
    $stVol.IsLink = $true
    $stVol.LinkColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $stVol.ToolTipText = "Fes clic per activar/silenciar àudio (o usa les tecles + / - per canviar el volum)"
    $stVol.Add_Click({
        $u = $script:MainUi
        $u.Config.AudioEnabled = -not $u.Config.AudioEnabled
        $u.System.AudioEnabled = [bool]$u.Config.AudioEnabled
        if (-not $u.System.AudioEnabled) { $u.System.Audio.ResetPlayback() }
        & $u.SyncChecks
        & $u.SyncVolumeUi
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
    })
    $stState  = New-Object System.Windows.Forms.ToolStripStatusLabel("Esperant ROM")
    $stRom.Spring = $true
    $stRom.TextAlign = 'MiddleLeft'
    [void]$statusStrip.Items.AddRange(@($stRom, $stFps, $stRegion, $stAudio, $stVol, $stState))
    $form.Controls.Add($statusStrip)
    $script:MainUi.StatusStrip = $statusStrip
    $script:MainUi.StRom    = $stRom
    $script:MainUi.StFps    = $stFps
    $script:MainUi.StRegion = $stRegion
    $script:MainUi.StAudio  = $stAudio
    $script:MainUi.StVol    = $stVol
    $script:MainUi.StState  = $stState

    # =========================================================================
    # Video Viewport Panel
    # =========================================================================
    $screenPanel = New-Object System.Windows.Forms.Panel
    $screenPanel.Dock = 'Fill'
    $screenPanel.BackColor = [System.Drawing.Color]::Black
    Enable-DoubleBuffer $screenPanel
    $form.Controls.Add($screenPanel)
    $screenPanel.BringToFront()
    $script:MainUi.ScreenPanel = $screenPanel

    $script:MainUi.MPause     = $mPause
    $script:MainUi.MRecent    = $mRecent
    $script:MainUi.MScanlines = $mScanlines
    $script:MainUi.MAudioEn   = $mAudioEn
    $script:MainUi.MRegAuto   = $mRegAuto
    $script:MainUi.MRegNtscU  = $mRegNtscU
    $script:MainUi.MRegNtscJ  = $mRegNtscJ
    $script:MainUi.MRegPal    = $mRegPal
    $script:MainUi.MPad3      = $mPad3
    $script:MainUi.MPad6      = $mPad6
    $script:MainUi.MSc1       = $mSc1
    $script:MainUi.MSc2       = $mSc2
    $script:MainUi.MSc3       = $mSc3
    $script:MainUi.MSc4       = $mSc4

    $screenPanel.Add_Paint({
        param($s, $e)
        $u = $script:MainUi
        $sys = $u.System
        $g = $e.Graphics

        $pw = $s.ClientSize.Width
        $ph = $s.ClientSize.Height
        if ($pw -le 0 -or $ph -le 0) { return }

        if (-not $sys.RomLoaded) {
            $sf = New-Object System.Drawing.StringFormat
            $sf.Alignment = 'Center'
            $sf.LineAlignment = 'Center'
            $g.DrawString("PSMD — Emulador Sega Mega Drive", $u.IdleFontBig, $u.IdleBrush1, [float]($pw / 2), [float]($ph / 2 - 22), $sf)
            $g.DrawString("Fitxer -> Obrir ROM (Ctrl+O) o arrossega una ROM (.bin/.md/.gen/.smd/.zip) aquí", $u.IdleFontSub, $u.IdleBrush2, [float]($pw / 2), [float]($ph / 2 + 12), $sf)
            $sf.Dispose()
            return
        }

        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half

        $aw = $sys.Vdp.ActiveWidth
        $ah = $sys.Vdp.ActiveHeight
        if ($u.FrameBmp.Width -ne $aw -or $u.FrameBmp.Height -ne $ah) {
            $u.FrameBmp.Dispose()
            $u.FrameBmp = New-Object System.Drawing.Bitmap($aw, $ah, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        }
        $sys.CopyFrameToBitmap($u.FrameBmp, [bool]$u.Config.Scanlines)

        $sc = [Math]::Min(($pw / [double]$aw), ($ph / [double]$ah))
        $drawW = [int]([Math]::Round($aw * $sc))
        $drawH = [int]([Math]::Round($ah * $sc))
        $dx = [int](($pw - $drawW) / 2)
        $dy = [int](($ph - $drawH) / 2)

        $g.DrawImage($u.FrameBmp, $dx, $dy, $drawW, $drawH)
    })

    $script:MainUi.ApplyRegion = {
        $u = $script:MainUi
        switch ($u.Config.RegionMode) {
            'NTSCU' { $u.System.SetRegion($false, $false) }
            'NTSCJ' { $u.System.SetRegion($false, $true) }
            'PAL'   { $u.System.SetRegion($true, $false) }
            default {
                $pal = ($null -ne $u.System.CurrentRomInfo) -and $u.System.CurrentRomInfo.IsPalPreferred
                $jap = ($null -ne $u.System.CurrentRomInfo) -and $u.System.CurrentRomInfo.IsJapanesePreferred
                $u.System.SetRegion($pal, $jap)
            }
        }
    }

    $script:MainUi.ChangeRegion = {
        param([string]$mode)
        $u = $script:MainUi
        $u.Config.RegionMode = $mode
        $wasPaused = $u.System.Paused
        $u.System.Paused = $true
        & $u.ApplyRegion
        if ($u.System.RomLoaded) {
            $u.System.Reset()
        }
        & $u.SyncChecks
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
        $u.System.Paused = $wasPaused
        $u.ScreenPanel.Invalidate()
    }

    $script:MainUi.ApplyScale = {
        param([int]$sc)
        $u = $script:MainUi
        $u.Config.VideoScale = $sc
        $chromeW = $u.Form.Width - $u.Form.ClientSize.Width
        $chromeH = $u.Form.Height - $u.Form.ClientSize.Height
        $extraH = $u.Menu.Height + $u.StatusStrip.Height
        $u.Form.Size = New-Object System.Drawing.Size((320 * $sc + $chromeW), (224 * $sc + $extraH + $chromeH))
        $u.MSc1.Checked = ($sc -eq 1)
        $u.MSc2.Checked = ($sc -eq 2)
        $u.MSc3.Checked = ($sc -eq 3)
        $u.MSc4.Checked = ($sc -eq 4)
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
    }

    $script:MainUi.LoadRomByPath = {
        param([string]$path)
        $u = $script:MainUi
        try {
            $u.System.Paused = $true
            $u.System.LoadRomFile($path)
            Add-PsmdRecentRom -Config $u.Config -Path $path
            & $u.ApplyRegion
            if ($u.Config.RegionMode -ne 'Auto') {
                $u.System.Reset()
            }
            & $u.SyncChecks
            Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
            $u.System.Paused = $false
            $u.ScreenPanel.Invalidate()
        }
        catch {
            $u.System.Paused = $false
            [System.Windows.Forms.MessageBox]::Show("No s'ha pogut carregar la ROM:`n$_", "PSMD Error", 'OK', 'Error') | Out-Null
        }
    }

    $script:MainUi.SyncChecks = {
        $u = $script:MainUi
        $cfg = $u.Config
        $u.MScanlines.Checked = [bool]$cfg.Scanlines
        $u.MAudioEn.Checked   = [bool]$cfg.AudioEnabled
        $u.MRegAuto.Checked   = ($cfg.RegionMode -eq 'Auto')
        $u.MRegNtscU.Checked  = ($cfg.RegionMode -eq 'NTSCU')
        $u.MRegNtscJ.Checked  = ($cfg.RegionMode -eq 'NTSCJ')
        $u.MRegPal.Checked    = ($cfg.RegionMode -eq 'PAL')
        $u.MPad3.Checked      = (-not $cfg.SixButtonPad)
        $u.MPad6.Checked      = ([bool]$cfg.SixButtonPad)
        $u.MSc1.Checked       = ($cfg.VideoScale -eq 1)
        $u.MSc2.Checked       = ($cfg.VideoScale -eq 2)
        $u.MSc3.Checked       = ($cfg.VideoScale -eq 3)
        $u.MSc4.Checked       = ($cfg.VideoScale -eq 4)

        $u.MRecent.DropDownItems.Clear()
        if ($cfg.RecentRoms.Count -eq 0) {
            $emptyItem = New-Object System.Windows.Forms.ToolStripMenuItem("(Cap ROM recent)")
            $emptyItem.Enabled = $false
            [void]$u.MRecent.DropDownItems.Add($emptyItem)
        }
        else {
            foreach ($rp in $cfg.RecentRoms) {
                $ri = New-Object System.Windows.Forms.ToolStripMenuItem($rp)
                $ri.Tag = $rp
                $ri.Add_Click({
                    param($s, $e)
                    $p = [string]$s.Tag
                    if (Test-Path $p) { & $script:MainUi.LoadRomByPath $p }
                })
                [void]$u.MRecent.DropDownItems.Add($ri)
            }
        }
    }

    & $script:MainUi.ApplyRegion
    if ($system.RomLoaded -and $config.RegionMode -ne 'Auto') {
        $system.Reset()
    }
    & $script:MainUi.ApplyScale $config.VideoScale
    & $script:MainUi.SyncChecks

    # =========================================================================
    # Drag & Drop ROMs
    # =========================================================================
    $form.Add_DragEnter({
        param($s, $e)
        if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
            $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
        }
    })
    $form.Add_DragDrop({
        param($s, $e)
        $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        if ($null -ne $files -and $files.Length -gt 0) {
            & $script:MainUi.LoadRomByPath $files[0]
        }
    })

    # =========================================================================
    # Menu Actions
    # =========================================================================
    $mOpen.Add_Click({
        $u = $script:MainUi
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title = "Obrir ROM de Sega Mega Drive"
        $ofd.Filter = "ROMs Mega Drive (*.bin;*.md;*.gen;*.smd;*.zip)|*.bin;*.md;*.gen;*.smd;*.zip|Tots els fitxers (*.*)|*.*"
        if (-not [string]::IsNullOrEmpty($u.Config.LastRomDir) -and (Test-Path $u.Config.LastRomDir)) {
            $ofd.InitialDirectory = $u.Config.LastRomDir
        }
        if ($ofd.ShowDialog($u.Form) -eq [System.Windows.Forms.DialogResult]::OK) {
            & $u.LoadRomByPath $ofd.FileName
        }
    })

    $mDemo.Add_Click({
        $u = $script:MainUi
        $u.System.Paused = $false
        $u.System.LoadBuiltInDemo()
        & $u.ApplyRegion
        $u.ScreenPanel.Invalidate()
    })

    $mPause.Add_Click({
        $u = $script:MainUi
        if (-not $u.System.RomLoaded) { return }
        $u.System.Paused = -not $u.System.Paused
        if ($u.System.Paused) { $u.System.Audio.ResetPlayback() }
    })

    $mReset.Add_Click({
        $u = $script:MainUi
        if ($u.System.RomLoaded) { $u.System.Reset() }
    })

    $mStepFrame.Add_Click({
        $u = $script:MainUi
        if (-not $u.System.RomLoaded) { return }
        $u.System.Paused = $true
        $u.System.StepFrameEvenIfPaused()
        $u.ScreenPanel.Invalidate()
    })

    $mExit.Add_Click({ $script:MainUi.Form.Close() })

    $mRomInfo.Add_Click({
        $u = $script:MainUi
        $info = $u.System.CurrentRomInfo
        if ($null -eq $info) {
            [System.Windows.Forms.MessageBox]::Show("No hi ha cap ROM carregada.", "Informació de la ROM", 'OK', 'Information') | Out-Null
            return
        }
        $msg = @(
            "Fitxer: $($info.FileName)",
            "Consola: $($info.ConsoleName)",
            "Títol Domèstic: $($info.DomesticTitle)",
            "Títol Internacional: $($info.OverseasTitle)",
            "Sèrie: $($info.SerialNumber)",
            "Regió: $($info.Region)",
            "Mida ROM: $([Math]::Round($info.RomSize / 1024.0, 1)) KB",
            "Format SMD Desentrellaçat: $($info.WasSmdDeinterleaved)",
            "SRAM: $(if ($info.HasSram) { ('Sí ($' + $info.SramStart.ToString('X6') + '-$' + $info.SramEnd.ToString('X6') + ')') } else { 'No' })",
            "Checksum Capçalera: `$$($info.HeaderChecksum.ToString('X4'))  |  Calculat: `$$($info.ComputedChecksum.ToString('X4'))"
        ) -join "`n"
        [System.Windows.Forms.MessageBox]::Show($msg, "Informació de la ROM", 'OK', 'Information') | Out-Null
    })

    $mRegAuto.Add_Click({  & $script:MainUi.ChangeRegion 'Auto' })
    $mRegNtscU.Add_Click({ & $script:MainUi.ChangeRegion 'NTSCU' })
    $mRegNtscJ.Add_Click({ & $script:MainUi.ChangeRegion 'NTSCJ' })
    $mRegPal.Add_Click({   & $script:MainUi.ChangeRegion 'PAL' })

    $mPad3.Add_Click({ $u = $script:MainUi; $u.Config.SixButtonPad = $false; & $u.SyncChecks; Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config })
    $mPad6.Add_Click({ $u = $script:MainUi; $u.Config.SixButtonPad = $true;  & $u.SyncChecks; Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config })

    $mSc1.Add_Click({ & $script:MainUi.ApplyScale 1 })
    $mSc2.Add_Click({ & $script:MainUi.ApplyScale 2 })
    $mSc3.Add_Click({ & $script:MainUi.ApplyScale 3 })
    $mSc4.Add_Click({ & $script:MainUi.ApplyScale 4 })

    $mScanlines.Add_Click({
        $u = $script:MainUi
        $u.Config.Scanlines = -not $u.Config.Scanlines
        & $u.SyncChecks
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
        $u.ScreenPanel.Invalidate()
    })
    $mAudioEn.Add_Click({
        $u = $script:MainUi
        $u.Config.AudioEnabled = -not $u.Config.AudioEnabled
        $u.System.AudioEnabled = [bool]$u.Config.AudioEnabled
        if (-not $u.System.AudioEnabled) { $u.System.Audio.ResetPlayback() }
        & $u.SyncChecks
        & $u.SyncVolumeUi
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
    })
    $mKeysDlg.Add_Click({
        $u = $script:MainUi
        if ((Show-PsmdKeyConfigDialog -Owner $u.Form -Config $u.Config) -eq [System.Windows.Forms.DialogResult]::OK) {
            $u.KeyLookup = Build-PsmdKeyLookup -KeyMap $u.Config.KeyMap
            Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
        }
    })

    $script:MainUi.ShowDevAudio = { $u = $script:MainUi; if (-not $u.DevAudioForm.Visible) { $u.DevAudioForm.Show() } else { $u.DevAudioForm.Activate() } }
    $script:MainUi.ShowDevVideo = { $u = $script:MainUi; if (-not $u.DevVideoForm.Visible) { $u.DevVideoForm.Show() } else { $u.DevVideoForm.Activate() }; & $u.DevVideoForm.Tag -Force }
    $script:MainUi.ShowDevDebug = { $u = $script:MainUi; if (-not $u.DevDebugForm.Visible) { $u.DevDebugForm.Show() } else { $u.DevDebugForm.Activate() }; & $u.DevDebugForm.Tag -Force }
    $script:MainUi.ShowDevSvp   = { $u = $script:MainUi; if (-not $u.DevSvpForm.Visible) { $u.DevSvpForm.Show() } else { $u.DevSvpForm.Activate() }; & $u.DevSvpForm.Tag -Force }

    $mDevAudio.Add_Click({ & $script:MainUi.ShowDevAudio })
    $mDevVideo.Add_Click({ & $script:MainUi.ShowDevVideo })
    $mDevDebug.Add_Click({ & $script:MainUi.ShowDevDebug })
    $mDevSvp.Add_Click({ & $script:MainUi.ShowDevSvp })
    $mDevVis.Add_DropDownOpening({
        param($menuSender, $menuArgs)
        $menuSender.DropDownItems.Clear()
        $visDir = Join-Path $script:MainUi.RootDir 'visualizers'
        $plugins = @()
        if (Test-Path -LiteralPath $visDir) {
            $plugins = @(Get-ChildItem -LiteralPath $visDir -Filter '*.ps1' -File -ErrorAction SilentlyContinue | Sort-Object Name)
        }
        if ($plugins.Count -eq 0) {
            $emptyItem = New-Object System.Windows.Forms.ToolStripMenuItem("(Cap visualitzador a visualizers\)")
            $emptyItem.Enabled = $false
            [void]$menuSender.DropDownItems.Add($emptyItem)
        }
        else {
            foreach ($pf in $plugins) {
                $pItem = New-Object System.Windows.Forms.ToolStripMenuItem($pf.BaseName)
                $pItem.Tag = $pf.FullName
                $pItem.Add_Click({
                    param($sender, $evt)
                    $pluginPath = [string]$sender.Tag
                    if ($pluginPath -and (Test-Path -LiteralPath $pluginPath)) {
                        try {
                            $psExe = (Get-Process -Id $PID).Path
                            if ([string]::IsNullOrEmpty($psExe)) { $psExe = 'powershell.exe' }
                            $quotedPath = '"' + $pluginPath + '"'
                            $launchArgs = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $quotedPath)
                            Start-Process -FilePath $psExe -ArgumentList $launchArgs -WindowStyle Hidden -WorkingDirectory (Split-Path -Parent $pluginPath) | Out-Null
                        }
                        catch {
                            [System.Windows.Forms.MessageBox]::Show("No s'ha pogut llançar el visualitzador:`n$_", "PSMD", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                        }
                    }
                })
                [void]$menuSender.DropDownItems.Add($pItem)
            }
        }
        [void]$menuSender.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        $openDirItem = New-Object System.Windows.Forms.ToolStripMenuItem("Obrir carpeta visualizers\")
        $openDirItem.Tag = $visDir
        $openDirItem.Add_Click({
            param($sender, $evt)
            $dir = [string]$sender.Tag
            if (-not (Test-Path -LiteralPath $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $dir + '"') | Out-Null
        })
        [void]$menuSender.DropDownItems.Add($openDirItem)
    })
    $mDevAll.Add_Click({
        $u = $script:MainUi
        & $u.ShowDevAudio
        & $u.ShowDevVideo
        & $u.ShowDevDebug
        & $u.ShowDevSvp
    })

    # =========================================================================
    # Keyboard Input Handling
    # =========================================================================
    $script:MainUi.UpdatePad = {
        $u = $script:MainUi
        $btns = [Psmd.Core.PadButtons]::None
        foreach ($kc in $u.PressedKeys) {
            if ($u.KeyLookup.ContainsKey($kc)) {
                $btns = $btns -bor $u.KeyLookup[$kc]
            }
        }
        $u.System.SetPad1Buttons($btns, [bool]$u.Config.SixButtonPad)
    }

    $form.Add_KeyDown({
        param($s, $e)
        $u = $script:MainUi
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Add -or $e.KeyCode -eq [System.Windows.Forms.Keys]::Oemplus) {
            $v = [Math]::Min(100, [int]$u.Config.MasterVolume + 5)
            $u.Config.MasterVolume = $v
            $u.Config.AudioMuted = $false
            $u.System.Audio.MasterVolume = [float]($v / 100.0)
            $u.System.Audio.Muted = $false
            & $u.SyncVolumeUi
            Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
            $e.Handled = $true
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Subtract -or $e.KeyCode -eq [System.Windows.Forms.Keys]::OemMinus) {
            $v = [Math]::Max(0, [int]$u.Config.MasterVolume - 5)
            $u.Config.MasterVolume = $v
            $u.System.Audio.MasterVolume = [float]($v / 100.0)
            & $u.SyncVolumeUi
            Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
            $e.Handled = $true
            return
        }
        [void]$u.PressedKeys.Add([int]$e.KeyCode)
        & $u.UpdatePad
    })

    $form.Add_KeyUp({
        param($s, $e)
        $u = $script:MainUi
        [void]$u.PressedKeys.Remove([int]$e.KeyCode)
        & $u.UpdatePad
    })

    $form.Add_Deactivate({
        $u = $script:MainUi
        $u.PressedKeys.Clear()
        $u.System.SetPad1Buttons([Psmd.Core.PadButtons]::None, [bool]$u.Config.SixButtonPad)
    })

    # =========================================================================
    # UI & Dev Tools Refresh Timer (Emulation + Audio run on dedicated thread)
    # =========================================================================
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 8
    $script:MainUi.Timer = $timer

    $timer.Add_Tick({
        $u = $script:MainUi
        $sys = $u.System
        $now = $u.Stopwatch.Elapsed.TotalSeconds

        if (-not $u.ContainsKey("LastDrawnCycle")) {
            $u["LastDrawnCycle"] = [uint64]0
            $u["LastDrawnFrame"] = [uint64]0
            $u["LastBreakpointHandled"] = $false
        }

        $didUpdate = $false
        if ($sys.RomLoaded) {
            $curFrame = $sys.FrameCount
            $curCycle = $sys.CycleCount
            if ($curFrame -ne $u.LastDrawnFrame -or $curCycle -ne $u.LastDrawnCycle) {
                $deltaF = [int64]$curFrame - [int64]$u.LastDrawnFrame
                if ($deltaF -gt 0) { $u.FpsFrames += $deltaF }
                $u.LastDrawnFrame = $curFrame
                $u.LastDrawnCycle = $curCycle
                $didUpdate = $true
            }
            if ($sys.HitBreakpoint -and -not $u.LastBreakpointHandled) {
                $u.LastBreakpointHandled = $true
                if (-not $u.DevDebugForm.Visible) { $u.DevDebugForm.Show() }
                & $u.DevDebugForm.Tag -Force
            }
            elseif (-not $sys.HitBreakpoint) {
                $u.LastBreakpointHandled = $false
            }
        }

        if ($didUpdate) {
            $u.ScreenPanel.Invalidate()
        }

        if ($u.DevAudioForm.Visible) { & $u.DevAudioForm.Tag }
        if ($u.DevVideoForm.Visible -and $didUpdate) { & $u.DevVideoForm.Tag }
        if ($u.DevDebugForm.Visible) { & $u.DevDebugForm.Tag }
        if ($u.DevSvpForm.Visible) { & $u.DevSvpForm.Tag }

        if (($now - $u.FpsTimer) -ge 0.25) {
            $elapsed = $now - $u.FpsTimer
            $u.CurrentFps = $u.FpsFrames / $elapsed
            $u.FpsFrames = 0
            $u.FpsTimer = $now

            if (-not $sys.RomLoaded) {
                $u.StRom.Text = "ROM: Cap ROM carregada"
                $u.StFps.Text = "FPS: --"
                $u.StAudio.Text = "L/R: -- dB"
                $u.StState.Text = "Esperant ROM"
            }
            else {
                $u.StRom.Text = "ROM: $($sys.CurrentRomInfo.FileName)"
                $u.StFps.Text = ("FPS: {0:F1}" -f $u.CurrentFps)
                $u.StRegion.Text = if ($sys.Vdp.IsPal) { "PAL 50Hz" } elseif ($sys.Bus.IsJapanese) { "NTSC-J 60Hz" } else { "NTSC-U 60Hz" }
                $m = $sys.Audio.GetMetrics()
                $u.StAudio.Text = ("L:{0:F0}dB  R:{1:F0}dB" -f $m.DbL, $m.DbR)
                $u.StState.Text = if ($sys.HitBreakpoint) { ("Breakpoint `${0:X6}" -f $sys.LastBreakpointAddr) } elseif ($sys.Paused) { "Pausa" } else { "Executant" }
            }
        }
    })

    $form.Add_Shown({
        $script:MainUi.System.StartRealtimeLoop()
        $script:MainUi.Timer.Start()
    })
    $form.Add_FormClosing({
        $u = $script:MainUi
        $u.Timer.Stop()
        $u.Timer.Dispose()
        Save-PsmdConfig -RootDir $u.RootDir -Config $u.Config
        $u.DevAudioForm.Dispose()
        $u.DevVideoForm.Dispose()
        $u.DevDebugForm.Dispose()
        $u.DevSvpForm.Dispose()
        if ($null -ne $u.FrameBmp) { $u.FrameBmp.Dispose() }
        $u.System.Dispose()
    })

    [void][System.Windows.Forms.Application]::Run($form)
}
