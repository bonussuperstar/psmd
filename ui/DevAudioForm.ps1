<#
.SYNOPSIS
Audio Visualizer & Stereo R/L Oscilloscope Suite (Master L/R, XY Phase Scope,
YM2612 6 FM/DAC channels with Stereo Pan/VU, and SN76489 4 PSG channels).
Uses responsive TableLayoutPanel layout and C# ScopeRenderer.
#>

function New-PsmdDevAudioForm {
    param(
        [Psmd.Core.MegaDriveSystem]$System,
        [System.Collections.IDictionary]$Config,
        [scriptblock]$OnAudioSettingsChanged = $null
    )

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "PSMD Dev — Visualitzador d'Àudio i Oscil·loscopis Estèreo R/L"
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $form.Size = New-Object System.Drawing.Size(1120, 800)
    $form.MinimumSize = New-Object System.Drawing.Size(900, 640)
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(80, 40)
    $form.BackColor = [System.Drawing.Color]::FromArgb(13, 17, 23)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)

    $colCyan  = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $colAmber = [System.Drawing.Color]::FromArgb(255, 160, 0)
    $colGreen = [System.Drawing.Color]::FromArgb(56, 239, 125)
    $colPsg   = [System.Drawing.Color]::FromArgb(192, 132, 252)

    $script:AudioUi = @{
        System           = $System
        Config           = $Config
        Form             = $form
        OnAudioChanged   = $OnAudioSettingsChanged
        Renderer         = New-Object Psmd.Core.ScopeRenderer
        LastRefresh      = [DateTime]::MinValue
        SyncingControls  = $false
        BgScope          = [System.Drawing.Color]::FromArgb(9, 13, 19)
        BgCard           = [System.Drawing.Color]::FromArgb(20, 25, 34)
        BrushScope       = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(9, 13, 19))
        PenGrid          = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(26, 36, 48), 1)
        PenCenter        = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(46, 62, 82), 1)
        PenLeft          = New-Object System.Drawing.Pen($colCyan, 1.8)
        PenRight         = New-Object System.Drawing.Pen($colAmber, 1.8)
        PenLeftThin      = New-Object System.Drawing.Pen($colCyan, 1.3)
        PenRightThin     = New-Object System.Drawing.Pen($colAmber, 1.3)
        PenPsgTrace      = New-Object System.Drawing.Pen($colPsg, 1.4)
        PenXy            = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(180, 56, 239, 125), 1.3)
        PenBorder        = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(44, 54, 70), 1)
        BrushBgVu        = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(16, 20, 28))
        BrushGreen       = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(46, 213, 115))
        BrushYellow      = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 195, 18))
        BrushRed         = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 71, 87))
        BrushCyan        = New-Object System.Drawing.SolidBrush($colCyan)
        BrushAmber       = New-Object System.Drawing.SolidBrush($colAmber)
        BrushPsg         = New-Object System.Drawing.SolidBrush($colPsg)
        BrushWhite       = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(230, 236, 244))
        BrushMuted       = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(110, 124, 144))
        BrushPanOff      = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(35, 42, 54))
        BrushDac         = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(236, 72, 153))
        FontTitle        = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        FontMono         = New-Object System.Drawing.Font('Consolas', 8.5, [System.Drawing.FontStyle]::Regular)
        FontSmall        = New-Object System.Drawing.Font('Consolas', 7.5, [System.Drawing.FontStyle]::Bold)
        MasterL          = New-Object float[] ([Psmd.Core.WaveOutAudio]::MasterScopeSize)
        MasterR          = New-Object float[] ([Psmd.Core.WaveOutAudio]::MasterScopeSize)
        YmL              = New-Object float[] ([Psmd.Core.Ym2612]::ScopeBufferSize)
        YmR              = New-Object float[] ([Psmd.Core.Ym2612]::ScopeBufferSize)
        PsgBuf           = New-Object float[] ([Psmd.Core.Sn76489]::ScopeBufferSize)
        YmCards          = New-Object 'System.Windows.Forms.Panel[]' 6
        YmMuteBtns       = New-Object 'System.Windows.Forms.Button[]' 6
        YmSoloBtns       = New-Object 'System.Windows.Forms.Button[]' 6
        PsgCards         = New-Object 'System.Windows.Forms.Panel[]' 4
        PsgMuteBtns      = New-Object 'System.Windows.Forms.Button[]' 4
        PsgSoloBtns      = New-Object 'System.Windows.Forms.Button[]' 4
    }

    # =========================================================================
    # Top Toolbar (with integrated Volume Slider & Mute)
    # =========================================================================
    $toolbar = New-Object System.Windows.Forms.Panel
    $toolbar.Dock = 'Top'
    $toolbar.Height = 42
    $toolbar.BackColor = [System.Drawing.Color]::FromArgb(22, 27, 36)
    $form.Controls.Add($toolbar)

    $chkTrigger = New-Object System.Windows.Forms.CheckBox
    $chkTrigger.Text = "Trigger Zero-Cross"
    $chkTrigger.Checked = [bool]$Config.ScopeTrigger
    $chkTrigger.Location = New-Object System.Drawing.Point(12, 10)
    $chkTrigger.Size = New-Object System.Drawing.Size(134, 22)
    $chkTrigger.Add_CheckedChanged({ param($s,$e) $script:AudioUi.Config.ScopeTrigger = $s.Checked })
    $toolbar.Controls.Add($chkTrigger)

    $chkOverlay = New-Object System.Windows.Forms.CheckBox
    $chkOverlay.Text = "Superposar L+R"
    $chkOverlay.Checked = [bool]$Config.ScopeOverlayMode
    $chkOverlay.Location = New-Object System.Drawing.Point(150, 10)
    $chkOverlay.Size = New-Object System.Drawing.Size(124, 22)
    $chkOverlay.Add_CheckedChanged({ param($s,$e) $script:AudioUi.Config.ScopeOverlayMode = $s.Checked })
    $toolbar.Controls.Add($chkOverlay)

    $lblZoom = New-Object System.Windows.Forms.Label
    $lblZoom.Text = "Zoom:"
    $lblZoom.Location = New-Object System.Drawing.Point(280, 12)
    $lblZoom.Size = New-Object System.Drawing.Size(44, 20)
    $toolbar.Controls.Add($lblZoom)

    $cmbZoom = New-Object System.Windows.Forms.ComboBox
    $cmbZoom.DropDownStyle = 'DropDownList'
    [void]$cmbZoom.Items.AddRange(@('1x (Completa)', '2x (Detall)', '4x (Micro-ona)'))
    $cmbZoom.SelectedIndex = if ($Config.ScopeZoom -eq 2) { 1 } elseif ($Config.ScopeZoom -eq 4) { 2 } else { 0 }
    $cmbZoom.Location = New-Object System.Drawing.Point(326, 8)
    $cmbZoom.Size = New-Object System.Drawing.Size(116, 24)
    $cmbZoom.BackColor = [System.Drawing.Color]::FromArgb(32, 38, 48)
    $cmbZoom.ForeColor = [System.Drawing.Color]::White
    $cmbZoom.Add_SelectedIndexChanged({
        param($s, $e)
        $script:AudioUi.Config.ScopeZoom = if ($s.SelectedIndex -eq 1) { 2 } elseif ($s.SelectedIndex -eq 2) { 4 } else { 1 }
    })
    $toolbar.Controls.Add($cmbZoom)

    $btnResetMix = New-Object System.Windows.Forms.Button
    $btnResetMix.Text = "Restaurar Mute/Solo"
    $btnResetMix.FlatStyle = 'Flat'
    $btnResetMix.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnResetMix.ForeColor = [System.Drawing.Color]::White
    $btnResetMix.Location = New-Object System.Drawing.Point(452, 8)
    $btnResetMix.Size = New-Object System.Drawing.Size(134, 26)
    $toolbar.Controls.Add($btnResetMix)

    # Volume Slider + Mute inside Audio Form Toolbar
    $lblVol = New-Object System.Windows.Forms.Label
    $lblVol.Text = "Volum: $($Config.MasterVolume)%"
    $lblVol.ForeColor = $colCyan
    $lblVol.Location = New-Object System.Drawing.Point(600, 12)
    $lblVol.Size = New-Object System.Drawing.Size(86, 20)
    $toolbar.Controls.Add($lblVol)
    $script:AudioUi.LblVol = $lblVol

    $trkVol = New-Object System.Windows.Forms.TrackBar
    $trkVol.Minimum = 0
    $trkVol.Maximum = 150
    $trkVol.TickStyle = 'None'
    $trkVol.AutoSize = $false
    $trkVol.Value = [Math]::Max(0, [Math]::Min(150, [int]$Config.MasterVolume))
    $trkVol.Location = New-Object System.Drawing.Point(688, 9)
    $trkVol.Size = New-Object System.Drawing.Size(130, 26)
    $toolbar.Controls.Add($trkVol)
    $script:AudioUi.TrkVol = $trkVol

    $chkMute = New-Object System.Windows.Forms.CheckBox
    $chkMute.Text = "Silenci"
    $chkMute.Checked = [bool]$Config.AudioMuted
    $chkMute.Location = New-Object System.Drawing.Point(824, 10)
    $chkMute.Size = New-Object System.Drawing.Size(70, 22)
    $toolbar.Controls.Add($chkMute)
    $script:AudioUi.ChkMute = $chkMute

    $lblAudioDevice = New-Object System.Windows.Forms.Label
    $lblAudioDevice.Text = if ($System.Audio.IsOpen) { "waveOut 44.1kHz" } else { "Sense àudio" }
    $lblAudioDevice.ForeColor = if ($System.Audio.IsOpen) { $colGreen } else { $colAmber }
    $lblAudioDevice.TextAlign = 'MiddleRight'
    $lblAudioDevice.Anchor = 'Top,Right'
    $lblAudioDevice.Location = New-Object System.Drawing.Point(960, 11)
    $lblAudioDevice.Size = New-Object System.Drawing.Size(130, 20)
    $toolbar.Controls.Add($lblAudioDevice)

    $trkVol.Add_ValueChanged({
        $u = $script:AudioUi
        if ($u.SyncingControls) { return }
        $v = $u.TrkVol.Value
        $u.Config.MasterVolume = $v
        $u.System.Audio.MasterVolume = [float]($v / 100.0)
        $u.LblVol.Text = "Volum: $v%"
        if ($null -ne $u.OnAudioChanged) { & $u.OnAudioChanged }
    })

    $chkMute.Add_CheckedChanged({
        $u = $script:AudioUi
        if ($u.SyncingControls) { return }
        $u.Config.AudioMuted = $u.ChkMute.Checked
        $u.System.Audio.Muted = $u.ChkMute.Checked
        if ($null -ne $u.OnAudioChanged) { & $u.OnAudioChanged }
    })

    # =========================================================================
    # Responsive Main TableLayoutPanel (3 Rows: Master, YM2612, PSG)
    # =========================================================================
    $rootLayout = New-Object System.Windows.Forms.TableLayoutPanel
    $rootLayout.Dock = 'Fill'
    $rootLayout.ColumnCount = 1
    $rootLayout.RowCount = 3
    $rootLayout.Padding = New-Object System.Windows.Forms.Padding(8)
    [void]$rootLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$rootLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 31)))
    [void]$rootLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 43)))
    [void]$rootLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 26)))
    $form.Controls.Add($rootLayout)
    $rootLayout.BringToFront()

    # --- ROW 0: Master Stereo Panel ---
    $masterPanel = New-Object System.Windows.Forms.Panel
    $masterPanel.Dock = 'Fill'
    $masterPanel.Margin = New-Object System.Windows.Forms.Padding(2)
    $masterPanel.BackColor = $script:AudioUi.BgCard
    Enable-DoubleBuffer $masterPanel
    $rootLayout.Controls.Add($masterPanel, 0, 0)
    $script:AudioUi.MasterPanel = $masterPanel

    $masterPanel.Add_Paint({
        param($s, $e)
        $u = $script:AudioUi
        $sys = $u.System
        $cfg = $u.Config
        $r = $u.Renderer
        $g = $e.Graphics
        $w = $s.ClientSize.Width
        $h = $s.ClientSize.Height
        if ($w -lt 200 -or $h -lt 80) { return }

        $g.DrawRectangle($u.PenBorder, 0, 0, ($w - 1), ($h - 1))
        $sys.Audio.CopyMasterScope($u.MasterL, $u.MasterR)
        $metrics = $sys.Audio.GetMetrics()

        $zoom = [Math]::Max(1, [int]$cfg.ScopeZoom)
        $winLen = [int]($u.MasterL.Length / $zoom)
        if ($winLen -lt 64) { $winLen = 64 }

        $trigL = if ($cfg.ScopeTrigger) { [Psmd.Core.ScopeRenderer]::FindZeroCrossTrigger($u.MasterL, $winLen) } else { $u.MasterL.Length - $winLen }
        $trigR = if ($cfg.ScopeTrigger) { [Psmd.Core.ScopeRenderer]::FindZeroCrossTrigger($u.MasterR, $winLen) } else { $u.MasterR.Length - $winLen }

        $scH = $h - 34
        $xySize = [Math]::Max(110, [Math]::Min(190, $scH))
        $xyX = $w - $xySize - 10
        $vuX = $xyX - 88
        $scopeW = $vuX - 20

        if ($cfg.ScopeOverlayMode) {
            $g.FillRectangle($u.BrushScope, 10, 24, $scopeW, $scH)
            [Psmd.Core.ScopeRenderer]::DrawGridAndCenter($g, 10, 24, $scopeW, $scH, $u.PenGrid, $u.PenCenter)
            $r.DrawWaveTrace($g, $u.MasterL, $trigL, $winLen, 10, 24, $scopeW, $scH, 1.0, $u.PenLeft)
            $r.DrawWaveTrace($g, $u.MasterR, $trigL, $winLen, 10, 24, $scopeW, $scH, 1.0, $u.PenRight)
            $g.DrawRectangle($u.PenBorder, 10, 24, $scopeW, $scH)

            $g.DrawString("MASTER ESTÈREO L + R SUPERPOSAT", $u.FontTitle, $u.BrushWhite, 12, 5)
            $g.DrawString(("L: {0:F1} dBFS   R: {1:F1} dBFS" -f $metrics.DbL, $metrics.DbR), $u.FontMono, $u.BrushCyan, 270, 6)
        }
        else {
            $halfScopeW = [int](($scopeW - 10) / 2)
            $rX = 10 + $halfScopeW + 10

            $g.DrawString(("CANAL ESQUERRE (L) | {0:F1} dBFS | {1:P0}" -f $metrics.DbL, $metrics.PeakL), $u.FontTitle, $u.BrushCyan, 10, 5)
            $g.FillRectangle($u.BrushScope, 10, 24, $halfScopeW, $scH)
            [Psmd.Core.ScopeRenderer]::DrawGridAndCenter($g, 10, 24, $halfScopeW, $scH, $u.PenGrid, $u.PenCenter)
            $r.DrawWaveTrace($g, $u.MasterL, $trigL, $winLen, 10, 24, $halfScopeW, $scH, 1.0, $u.PenLeft)
            $g.DrawRectangle($u.PenBorder, 10, 24, $halfScopeW, $scH)

            $g.DrawString(("CANAL DRET (R) | {0:F1} dBFS | {1:P0}" -f $metrics.DbR, $metrics.PeakR), $u.FontTitle, $u.BrushAmber, $rX, 5)
            $g.FillRectangle($u.BrushScope, $rX, 24, $halfScopeW, $scH)
            [Psmd.Core.ScopeRenderer]::DrawGridAndCenter($g, $rX, 24, $halfScopeW, $scH, $u.PenGrid, $u.PenCenter)
            $r.DrawWaveTrace($g, $u.MasterR, $trigR, $winLen, $rX, 24, $halfScopeW, $scH, 1.0, $u.PenRight)
            $g.DrawRectangle($u.PenBorder, $rX, 24, $halfScopeW, $scH)
        }

        $g.DrawString("VU L / R", $u.FontTitle, $u.BrushWhite, ($vuX + 6), 5)
        [Psmd.Core.ScopeRenderer]::DrawVuBar($g, ($vuX + 8),  26, 22, ($h - 70), $metrics.PeakL, $u.BrushBgVu, $u.BrushGreen, $u.BrushYellow, $u.BrushRed)
        [Psmd.Core.ScopeRenderer]::DrawVuBar($g, ($vuX + 42), 26, 22, ($h - 70), $metrics.PeakR, $u.BrushBgVu, $u.BrushGreen, $u.BrushYellow, $u.BrushRed)
        $g.DrawString("L", $u.FontSmall, $u.BrushCyan, ($vuX + 14), ($h - 42))
        $g.DrawString("R", $u.FontSmall, $u.BrushAmber, ($vuX + 48), ($h - 42))

        if ($metrics.ClipL -or $metrics.ClipR) {
            $g.FillRectangle($u.BrushRed, ($vuX + 8), ($h - 26), 56, 16)
            $g.DrawString("CLIP", $u.FontSmall, $u.BrushWhite, ($vuX + 20), ($h - 24))
        }
        else {
            $balX = $vuX + 4
            $g.FillRectangle($u.BrushBgVu, $balX, ($h - 24), 68, 10)
            $g.DrawLine($u.PenCenter, ($balX + 34), ($h - 25), ($balX + 34), ($h - 13))
            $dotX = [int]($balX + 34 + ($metrics.Balance * 30))
            $g.FillRectangle($u.BrushGreen, ($dotX - 3), ($h - 24), 6, 10)
        }

        $g.DrawString("FASE ESTÈREO XY", $u.FontTitle, $u.BrushWhite, $xyX, 5)
        $g.FillRectangle($u.BrushScope, $xyX, 24, $xySize, $scH)
        $r.DrawXyPhaseScope($g, $u.MasterL, $u.MasterR, $xyX, 24, $xySize, $scH, $u.PenGrid, $u.PenXy)
        $g.DrawRectangle($u.PenBorder, $xyX, 24, $xySize, $scH)
    })

    # --- ROW 1: YM2612 Section (Header + 3x2 TableLayoutPanel) ---
    $ymContainer = New-Object System.Windows.Forms.Panel
    $ymContainer.Dock = 'Fill'
    $ymContainer.Margin = New-Object System.Windows.Forms.Padding(0, 6, 0, 2)
    $rootLayout.Controls.Add($ymContainer, 0, 1)

    $lblYmSec = New-Object System.Windows.Forms.Label
    $lblYmSec.Text = "YAMAHA YM2612 — 6 CANALS FM / DAC ESTÈREO (Panoramització R/L, Nota, Algorisme i Oscil·loscopi)"
    $lblYmSec.Font = $script:AudioUi.FontTitle
    $lblYmSec.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $lblYmSec.Dock = 'Top'
    $lblYmSec.Height = 20
    $ymContainer.Controls.Add($lblYmSec)

    $ymGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $ymGrid.Dock = 'Fill'
    $ymGrid.ColumnCount = 3
    $ymGrid.RowCount = 2
    for ($c = 0; $c -lt 3; $c++) { [void]$ymGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 33.333))) }
    for ($r = 0; $r -lt 2; $r++) { [void]$ymGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 50))) }
    $ymContainer.Controls.Add($ymGrid)
    $ymGrid.BringToFront()

    for ($ch = 0; $ch -lt 6; $ch++) {
        $col = $ch % 3
        $row = [int][Math]::Floor($ch / 3)

        $card = New-Object System.Windows.Forms.Panel
        $card.Dock = 'Fill'
        $card.Margin = New-Object System.Windows.Forms.Padding(3)
        $card.BackColor = $script:AudioUi.BgCard
        $card.Tag = $ch
        Enable-DoubleBuffer $card
        $ymGrid.Controls.Add($card, $col, $row)
        $script:AudioUi.YmCards[$ch] = $card

        $btnM = New-Object System.Windows.Forms.Button
        $btnM.Text = "M"
        $btnM.Tag = $ch
        $btnM.Font = $script:AudioUi.FontSmall
        $btnM.FlatStyle = 'Flat'
        $btnM.BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        $btnM.ForeColor = [System.Drawing.Color]::White
        $btnM.Anchor = 'Top,Right'
        $btnM.Size = New-Object System.Drawing.Size(24, 20)
        $btnM.Location = New-Object System.Drawing.Point(($card.ClientSize.Width - 56), 5)
        $btnM.Add_Click({
            param($s, $e)
            $cIdx = [int]$s.Tag
            $ym = $script:AudioUi.System.Ym
            $newState = -not $ym.GetMute($cIdx)
            $ym.SetMute($cIdx, $newState)
            $s.BackColor = if ($newState) { [System.Drawing.Color]::FromArgb(190, 45, 55) } else { [System.Drawing.Color]::FromArgb(40, 48, 62) }
        })
        $card.Controls.Add($btnM)
        $script:AudioUi.YmMuteBtns[$ch] = $btnM

        $btnS = New-Object System.Windows.Forms.Button
        $btnS.Text = "S"
        $btnS.Tag = $ch
        $btnS.Font = $script:AudioUi.FontSmall
        $btnS.FlatStyle = 'Flat'
        $btnS.BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        $btnS.ForeColor = [System.Drawing.Color]::White
        $btnS.Anchor = 'Top,Right'
        $btnS.Size = New-Object System.Drawing.Size(24, 20)
        $btnS.Location = New-Object System.Drawing.Point(($card.ClientSize.Width - 29), 5)
        $btnS.Add_Click({
            param($s, $e)
            $cIdx = [int]$s.Tag
            $ym = $script:AudioUi.System.Ym
            $newState = -not $ym.GetSolo($cIdx)
            $ym.SetSolo($cIdx, $newState)
            $s.BackColor = if ($newState) { [System.Drawing.Color]::FromArgb(202, 138, 4) } else { [System.Drawing.Color]::FromArgb(40, 48, 62) }
        })
        $card.Controls.Add($btnS)
        $script:AudioUi.YmSoloBtns[$ch] = $btnS

        $card.Add_Paint({
            param($s, $e)
            $u = $script:AudioUi
            $r = $u.Renderer
            $cIdx = [int]$s.Tag
            $g = $e.Graphics
            $w = $s.ClientSize.Width
            $h = $s.ClientSize.Height
            if ($w -lt 120 -or $h -lt 70) { return }
            $g.DrawRectangle($u.PenBorder, 0, 0, ($w - 1), ($h - 1))

            $st = $u.System.Ym.GetChannelStatus($cIdx)
            $u.System.Ym.CopyScopeBuffer($cIdx, $u.YmL, $u.YmR)

            $ledBrush = if ($st.KeyOn) { $u.BrushGreen } else { $u.BrushPanOff }
            $g.FillEllipse($ledBrush, 8, 9, 10, 10)
            $g.DrawString($st.Name, $u.FontTitle, $u.BrushWhite, 22, 5)

            $panX = 114
            $bPanL = if ($st.PanL) { $u.BrushCyan } else { $u.BrushPanOff }
            $bTxtL = if ($st.PanL) { $u.BrushBgVu } else { $u.BrushMuted }
            $bPanR = if ($st.PanR) { $u.BrushAmber } else { $u.BrushPanOff }
            $bTxtR = if ($st.PanR) { $u.BrushBgVu } else { $u.BrushMuted }
            $g.FillRectangle($bPanL, $panX, 6, 18, 16)
            $g.DrawString("L", $u.FontSmall, $bTxtL, ($panX + 4), 8)
            $g.FillRectangle($bPanR, ($panX + 21), 6, 18, 16)
            $g.DrawString("R", $u.FontSmall, $bTxtR, ($panX + 25), 8)

            if ($st.IsDac) {
                $g.FillRectangle($u.BrushDac, ($panX + 44), 6, 32, 16)
                $g.DrawString("DAC", $u.FontSmall, $u.BrushWhite, ($panX + 47), 8)
            }
            else {
                $g.DrawString(("A{0} F{1}" -f $st.Algorithm, $st.Feedback), $u.FontSmall, $u.BrushMuted, ($panX + 44), 8)
            }

            $freqTxt = if ($st.IsDac) { "PCM 8-bit Stream" } elseif ($st.FrequencyHz -gt 1.0) { "{0,-4}  {1,6:F1} Hz" -f $st.NoteName, $st.FrequencyHz } else { "---    0.0 Hz" }
            $g.DrawString($freqTxt, $u.FontMono, $u.BrushCyan, 8, 26)

            $scX = 8; $scY = 44; $scW = $w - 44; $scH = $h - 52
            $g.FillRectangle($u.BrushScope, $scX, $scY, $scW, $scH)
            [Psmd.Core.ScopeRenderer]::DrawGridAndCenter($g, $scX, $scY, $scW, $scH, $u.PenGrid, $u.PenCenter)

            $win = 256
            $trigSrc = if ($st.PanL) { $u.YmL } else { $u.YmR }
            $startIdx = if ($u.Config.ScopeTrigger) { [Psmd.Core.ScopeRenderer]::FindZeroCrossTrigger($trigSrc, $win) } else { $u.YmL.Length - $win }
            if ($st.PanL) { $r.DrawWaveTrace($g, $u.YmL, $startIdx, $win, $scX, $scY, $scW, $scH, 1.4, $u.PenLeftThin) }
            if ($st.PanR) { $r.DrawWaveTrace($g, $u.YmR, $startIdx, $win, $scX, $scY, $scW, $scH, 1.4, $u.PenRightThin) }
            $g.DrawRectangle($u.PenBorder, $scX, $scY, $scW, $scH)

            [Psmd.Core.ScopeRenderer]::DrawVuBar($g, ($w - 30), $scY, 10, $scH, $st.PeakL, $u.BrushBgVu, $u.BrushGreen, $u.BrushYellow, $u.BrushRed)
            [Psmd.Core.ScopeRenderer]::DrawVuBar($g, ($w - 17), $scY, 10, $scH, $st.PeakR, $u.BrushBgVu, $u.BrushGreen, $u.BrushYellow, $u.BrushRed)
        })
    }

    # --- ROW 2: SN76489 PSG Section (Header + 4x1 TableLayoutPanel) ---
    $psgContainer = New-Object System.Windows.Forms.Panel
    $psgContainer.Dock = 'Fill'
    $psgContainer.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
    $rootLayout.Controls.Add($psgContainer, 0, 2)

    $lblPsgSec = New-Object System.Windows.Forms.Label
    $lblPsgSec.Text = "TI SN76489 PSG — 4 CANALS (3 Tons Quadrats + 1 Soroll)"
    $lblPsgSec.Font = $script:AudioUi.FontTitle
    $lblPsgSec.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $lblPsgSec.Dock = 'Top'
    $lblPsgSec.Height = 20
    $psgContainer.Controls.Add($lblPsgSec)

    $psgGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $psgGrid.Dock = 'Fill'
    $psgGrid.ColumnCount = 4
    $psgGrid.RowCount = 1
    for ($c = 0; $c -lt 4; $c++) { [void]$psgGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 25))) }
    [void]$psgGrid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $psgContainer.Controls.Add($psgGrid)
    $psgGrid.BringToFront()

    for ($ch = 0; $ch -lt 4; $ch++) {
        $card = New-Object System.Windows.Forms.Panel
        $card.Dock = 'Fill'
        $card.Margin = New-Object System.Windows.Forms.Padding(3)
        $card.BackColor = $script:AudioUi.BgCard
        $card.Tag = $ch
        Enable-DoubleBuffer $card
        $psgGrid.Controls.Add($card, $ch, 0)
        $script:AudioUi.PsgCards[$ch] = $card

        $btnM = New-Object System.Windows.Forms.Button
        $btnM.Text = "M"
        $btnM.Tag = $ch
        $btnM.Font = $script:AudioUi.FontSmall
        $btnM.FlatStyle = 'Flat'
        $btnM.BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        $btnM.ForeColor = [System.Drawing.Color]::White
        $btnM.Anchor = 'Top,Right'
        $btnM.Size = New-Object System.Drawing.Size(24, 20)
        $btnM.Location = New-Object System.Drawing.Point(($card.ClientSize.Width - 56), 5)
        $btnM.Add_Click({
            param($s, $e)
            $cIdx = [int]$s.Tag
            $psg = $script:AudioUi.System.Psg
            $newState = -not $psg.GetMute($cIdx)
            $psg.SetMute($cIdx, $newState)
            $s.BackColor = if ($newState) { [System.Drawing.Color]::FromArgb(190, 45, 55) } else { [System.Drawing.Color]::FromArgb(40, 48, 62) }
        })
        $card.Controls.Add($btnM)
        $script:AudioUi.PsgMuteBtns[$ch] = $btnM

        $btnS = New-Object System.Windows.Forms.Button
        $btnS.Text = "S"
        $btnS.Tag = $ch
        $btnS.Font = $script:AudioUi.FontSmall
        $btnS.FlatStyle = 'Flat'
        $btnS.BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        $btnS.ForeColor = [System.Drawing.Color]::White
        $btnS.Anchor = 'Top,Right'
        $btnS.Size = New-Object System.Drawing.Size(24, 20)
        $btnS.Location = New-Object System.Drawing.Point(($card.ClientSize.Width - 29), 5)
        $btnS.Add_Click({
            param($s, $e)
            $cIdx = [int]$s.Tag
            $psg = $script:AudioUi.System.Psg
            $newState = -not $psg.GetSolo($cIdx)
            $psg.SetSolo($cIdx, $newState)
            $s.BackColor = if ($newState) { [System.Drawing.Color]::FromArgb(202, 138, 4) } else { [System.Drawing.Color]::FromArgb(40, 48, 62) }
        })
        $card.Controls.Add($btnS)
        $script:AudioUi.PsgSoloBtns[$ch] = $btnS

        $card.Add_Paint({
            param($s, $e)
            $u = $script:AudioUi
            $r = $u.Renderer
            $cIdx = [int]$s.Tag
            $g = $e.Graphics
            $w = $s.ClientSize.Width
            $h = $s.ClientSize.Height
            if ($w -lt 100 -or $h -lt 60) { return }
            $g.DrawRectangle($u.PenBorder, 0, 0, ($w - 1), ($h - 1))

            $st = $u.System.Psg.GetChannelStatus($cIdx)
            $u.System.Psg.CopyScopeBuffer($cIdx, $u.PsgBuf)

            $g.DrawString($st.Name, $u.FontTitle, $u.BrushWhite, 8, 6)
            $infoTxt = if ($st.VolumeReg -lt 15) { "{0} | {1:F0} Hz | Att:{2}" -f $st.NoteName, $st.FrequencyHz, $st.VolumeReg } else { "Silenci (Att: 15)" }
            $g.DrawString($infoTxt, $u.FontMono, $u.BrushPsg, 8, 25)

            $scX = 8; $scY = 44; $scW = $w - 30; $scH = $h - 52
            $g.FillRectangle($u.BrushScope, $scX, $scY, $scW, $scH)
            [Psmd.Core.ScopeRenderer]::DrawGridAndCenter($g, $scX, $scY, $scW, $scH, $u.PenGrid, $u.PenCenter)
            $win = 256
            $startIdx = if ($u.Config.ScopeTrigger) { [Psmd.Core.ScopeRenderer]::FindZeroCrossTrigger($u.PsgBuf, $win) } else { $u.PsgBuf.Length - $win }
            $r.DrawWaveTrace($g, $u.PsgBuf, $startIdx, $win, $scX, $scY, $scW, $scH, 1.0, $u.PenPsgTrace)
            $g.DrawRectangle($u.PenBorder, $scX, $scY, $scW, $scH)

            [Psmd.Core.ScopeRenderer]::DrawVuBar($g, ($w - 18), $scY, 11, $scH, $st.LevelNormalized, $u.BrushBgVu, $u.BrushGreen, $u.BrushYellow, $u.BrushRed)
        })
    }

    $btnResetMix.Add_Click({
        $u = $script:AudioUi
        for ($i = 0; $i -lt 6; $i++) {
            $u.System.Ym.SetMute($i, $false)
            $u.System.Ym.SetSolo($i, $false)
            $u.YmMuteBtns[$i].BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
            $u.YmSoloBtns[$i].BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        }
        for ($i = 0; $i -lt 4; $i++) {
            $u.System.Psg.SetMute($i, $false)
            $u.System.Psg.SetSolo($i, $false)
            $u.PsgMuteBtns[$i].BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
            $u.PsgSoloBtns[$i].BackColor = [System.Drawing.Color]::FromArgb(40, 48, 62)
        }
    })

    $script:AudioUi.SyncVol = {
        $u = $script:AudioUi
        $u.SyncingControls = $true
        $v = [Math]::Max(0, [Math]::Min(150, [int]$u.Config.MasterVolume))
        $u.TrkVol.Value = $v
        $u.LblVol.Text = "Volum: $v%"
        $u.ChkMute.Checked = [bool]$u.Config.AudioMuted
        $u.SyncingControls = $false
    }

    $refreshAction = {
        param([switch]$SyncVol)
        $u = $script:AudioUi
        if ($SyncVol) { & $u.SyncVol; return }
        if (-not $u.Form.Visible) { return }
        $now = [DateTime]::UtcNow
        if (($now - $u.LastRefresh).TotalMilliseconds -lt 40) { return }
        $u.LastRefresh = $now
        $u.MasterPanel.Invalidate()
        for ($i = 0; $i -lt 6; $i++) { $u.YmCards[$i].Invalidate() }
        for ($i = 0; $i -lt 4; $i++) { $u.PsgCards[$i].Invalidate() }
    }

    $form.Tag = $refreshAction
    $form.Add_FormClosing({
        param($s, $e)
        if ($e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
            $e.Cancel = $true
            $s.Hide()
        }
    })

    return $form
}
