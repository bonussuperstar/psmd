<#
.SYNOPSIS
Dev Debugger Form: 68000 Disassembler with Breakpoints & Stepping,
68K/Z80 CPU Registers, and Multi-region Hex Memory Viewer.
#>

function New-PsmdDevDebugForm {
    param([Psmd.Core.MegaDriveSystem]$System)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "PSMD Dev — Desensamblador 68000, Registres i Memòria Hex"
    $form.Size = New-Object System.Drawing.Size(1100, 740)
    $form.MinimumSize = New-Object System.Drawing.Size(920, 620)
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(180, 90)
    $form.BackColor = [System.Drawing.Color]::FromArgb(16, 20, 28)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)

    $fontMono = New-Object System.Drawing.Font('Consolas', 9, [System.Drawing.FontStyle]::Regular)

    $script:DebugUi = @{
        System         = $System
        Form           = $form
        DisasmViewAddr = [uint32]0x200
        MemOffset      = [uint32]0
        FollowPc       = $true
        LastDbgRefresh = [DateTime]::MinValue
    }

    # =========================================================================
    # Top Control Toolbar
    # =========================================================================
    $toolbar = New-Object System.Windows.Forms.Panel
    $toolbar.Dock = 'Top'
    $toolbar.Height = 40
    $toolbar.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $form.Controls.Add($toolbar)

    $btnRunPause = New-Object System.Windows.Forms.Button
    $btnRunPause.Text = "Pausa"
    $btnRunPause.FlatStyle = 'Flat'
    $btnRunPause.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
    $btnRunPause.ForeColor = [System.Drawing.Color]::White
    $btnRunPause.Location = New-Object System.Drawing.Point(10, 7)
    $btnRunPause.Size = New-Object System.Drawing.Size(95, 26)
    $toolbar.Controls.Add($btnRunPause)
    $script:DebugUi.BtnRunPause = $btnRunPause

    $btnStep = New-Object System.Windows.Forms.Button
    $btnStep.Text = "Pas (Step)"
    $btnStep.FlatStyle = 'Flat'
    $btnStep.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnStep.ForeColor = [System.Drawing.Color]::White
    $btnStep.Location = New-Object System.Drawing.Point(112, 7)
    $btnStep.Size = New-Object System.Drawing.Size(95, 26)
    $toolbar.Controls.Add($btnStep)

    $btnStepFrame = New-Object System.Windows.Forms.Button
    $btnStepFrame.Text = "Pas Frame"
    $btnStepFrame.FlatStyle = 'Flat'
    $btnStepFrame.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnStepFrame.ForeColor = [System.Drawing.Color]::White
    $btnStepFrame.Location = New-Object System.Drawing.Point(214, 7)
    $btnStepFrame.Size = New-Object System.Drawing.Size(95, 26)
    $toolbar.Controls.Add($btnStepFrame)

    $btnReset = New-Object System.Windows.Forms.Button
    $btnReset.Text = "Reiniciar"
    $btnReset.FlatStyle = 'Flat'
    $btnReset.BackColor = [System.Drawing.Color]::FromArgb(153, 27, 27)
    $btnReset.ForeColor = [System.Drawing.Color]::White
    $btnReset.Location = New-Object System.Drawing.Point(316, 7)
    $btnReset.Size = New-Object System.Drawing.Size(85, 26)
    $toolbar.Controls.Add($btnReset)

    $chkFollow = New-Object System.Windows.Forms.CheckBox
    $chkFollow.Text = "Seguir PC"
    $chkFollow.Checked = $true
    $chkFollow.Location = New-Object System.Drawing.Point(414, 9)
    $chkFollow.Size = New-Object System.Drawing.Size(95, 22)
    $chkFollow.Add_CheckedChanged({ param($s,$e) $script:DebugUi.FollowPc = $s.Checked })
    $toolbar.Controls.Add($chkFollow)
    $script:DebugUi.ChkFollow = $chkFollow

    $lblGoPc = New-Object System.Windows.Forms.Label
    $lblGoPc.Text = "Adreça ($):"
    $lblGoPc.Location = New-Object System.Drawing.Point(515, 11)
    $lblGoPc.Size = New-Object System.Drawing.Size(72, 20)
    $toolbar.Controls.Add($lblGoPc)

    $txtGoAddr = New-Object System.Windows.Forms.TextBox
    $txtGoAddr.Text = "000200"
    $txtGoAddr.Font = $fontMono
    $txtGoAddr.BackColor = [System.Drawing.Color]::FromArgb(14, 18, 25)
    $txtGoAddr.ForeColor = [System.Drawing.Color]::White
    $txtGoAddr.Location = New-Object System.Drawing.Point(590, 8)
    $txtGoAddr.Size = New-Object System.Drawing.Size(80, 22)
    $toolbar.Controls.Add($txtGoAddr)
    $script:DebugUi.TxtGoAddr = $txtGoAddr

    $btnGoAddr = New-Object System.Windows.Forms.Button
    $btnGoAddr.Text = "Anar"
    $btnGoAddr.FlatStyle = 'Flat'
    $btnGoAddr.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnGoAddr.ForeColor = [System.Drawing.Color]::White
    $btnGoAddr.Location = New-Object System.Drawing.Point(676, 7)
    $btnGoAddr.Size = New-Object System.Drawing.Size(58, 26)
    $toolbar.Controls.Add($btnGoAddr)

    $lblBpHint = New-Object System.Windows.Forms.Label
    $lblBpHint.Text = "Doble-clic a una línia per Breakpoint"
    $lblBpHint.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $lblBpHint.Location = New-Object System.Drawing.Point(748, 11)
    $lblBpHint.Size = New-Object System.Drawing.Size(320, 20)
    $toolbar.Controls.Add($lblBpHint)

    # =========================================================================
    # Split Container: Left (Disassembler) | Right (Registers + Memory Hex)
    # =========================================================================
    $mainSplit = New-Object System.Windows.Forms.SplitContainer
    $mainSplit.Dock = 'Fill'
    $mainSplit.SplitterDistance = 470
    $form.Controls.Add($mainSplit)
    $mainSplit.BringToFront()

    $lvDisasm = New-Object System.Windows.Forms.ListView
    $lvDisasm.Dock = 'Fill'
    $lvDisasm.View = 'Details'
    $lvDisasm.FullRowSelect = $true
    $lvDisasm.GridLines = $true
    $lvDisasm.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 22)
    $lvDisasm.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $lvDisasm.Font = $fontMono
    [void]$lvDisasm.Columns.Add('BP', 32)
    [void]$lvDisasm.Columns.Add('Adreça', 78)
    [void]$lvDisasm.Columns.Add('Codi Hex', 120)
    [void]$lvDisasm.Columns.Add('Instrucció 68000', 225)
    $mainSplit.Panel1.Controls.Add($lvDisasm)
    $script:DebugUi.LvDisasm = $lvDisasm

    $rightSplit = New-Object System.Windows.Forms.SplitContainer
    $rightSplit.Dock = 'Fill'
    $rightSplit.Orientation = 'Horizontal'
    $rightSplit.SplitterDistance = 265
    $mainSplit.Panel2.Controls.Add($rightSplit)

    $txtRegs = New-Object System.Windows.Forms.TextBox
    $txtRegs.Dock = 'Fill'
    $txtRegs.Multiline = $true
    $txtRegs.ReadOnly = $true
    $txtRegs.ScrollBars = 'Vertical'
    $txtRegs.Font = $fontMono
    $txtRegs.BackColor = [System.Drawing.Color]::FromArgb(14, 18, 25)
    $txtRegs.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $rightSplit.Panel1.Controls.Add($txtRegs)
    $script:DebugUi.TxtRegs = $txtRegs

    $memPanel = New-Object System.Windows.Forms.Panel
    $memPanel.Dock = 'Fill'
    $rightSplit.Panel2.Controls.Add($memPanel)

    $memTop = New-Object System.Windows.Forms.Panel
    $memTop.Dock = 'Top'
    $memTop.Height = 36
    $memTop.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $memPanel.Controls.Add($memTop)

    $cmbRegion = New-Object System.Windows.Forms.ComboBox
    $cmbRegion.DropDownStyle = 'DropDownList'
    [void]$cmbRegion.Items.AddRange(@('68K RAM', 'VRAM', 'CRAM', 'VSRAM', 'Z80 RAM', 'ROM', 'SRAM'))
    $cmbRegion.SelectedIndex = 0
    $cmbRegion.Location = New-Object System.Drawing.Point(8, 6)
    $cmbRegion.Size = New-Object System.Drawing.Size(110, 24)
    $cmbRegion.BackColor = [System.Drawing.Color]::FromArgb(38, 46, 60)
    $cmbRegion.ForeColor = [System.Drawing.Color]::White
    $memTop.Controls.Add($cmbRegion)
    $script:DebugUi.CmbRegion = $cmbRegion

    $lblMemOff = New-Object System.Windows.Forms.Label
    $lblMemOff.Text = "Offset ($):"
    $lblMemOff.Location = New-Object System.Drawing.Point(126, 10)
    $lblMemOff.Size = New-Object System.Drawing.Size(70, 18)
    $memTop.Controls.Add($lblMemOff)

    $txtMemAddr = New-Object System.Windows.Forms.TextBox
    $txtMemAddr.Text = "000000"
    $txtMemAddr.Font = $fontMono
    $txtMemAddr.BackColor = [System.Drawing.Color]::FromArgb(14, 18, 25)
    $txtMemAddr.ForeColor = [System.Drawing.Color]::White
    $txtMemAddr.Location = New-Object System.Drawing.Point(198, 7)
    $txtMemAddr.Size = New-Object System.Drawing.Size(76, 22)
    $memTop.Controls.Add($txtMemAddr)
    $script:DebugUi.TxtMemAddr = $txtMemAddr

    $btnMemGo = New-Object System.Windows.Forms.Button
    $btnMemGo.Text = "Anar"
    $btnMemGo.FlatStyle = 'Flat'
    $btnMemGo.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemGo.ForeColor = [System.Drawing.Color]::White
    $btnMemGo.Location = New-Object System.Drawing.Point(280, 6)
    $btnMemGo.Size = New-Object System.Drawing.Size(52, 24)
    $memTop.Controls.Add($btnMemGo)

    $btnMemPrev = New-Object System.Windows.Forms.Button
    $btnMemPrev.Text = "< -256"
    $btnMemPrev.FlatStyle = 'Flat'
    $btnMemPrev.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemPrev.ForeColor = [System.Drawing.Color]::White
    $btnMemPrev.Location = New-Object System.Drawing.Point(340, 6)
    $btnMemPrev.Size = New-Object System.Drawing.Size(64, 24)
    $memTop.Controls.Add($btnMemPrev)

    $btnMemNext = New-Object System.Windows.Forms.Button
    $btnMemNext.Text = "+256 >"
    $btnMemNext.FlatStyle = 'Flat'
    $btnMemNext.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemNext.ForeColor = [System.Drawing.Color]::White
    $btnMemNext.Location = New-Object System.Drawing.Point(410, 6)
    $btnMemNext.Size = New-Object System.Drawing.Size(64, 24)
    $memTop.Controls.Add($btnMemNext)

    $txtHex = New-Object System.Windows.Forms.TextBox
    $txtHex.Dock = 'Fill'
    $txtHex.Multiline = $true
    $txtHex.ReadOnly = $true
    $txtHex.ScrollBars = 'Both'
    $txtHex.WordWrap = $false
    $txtHex.Font = $fontMono
    $txtHex.BackColor = [System.Drawing.Color]::FromArgb(10, 14, 20)
    $txtHex.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
    $memPanel.Controls.Add($txtHex)
    $txtHex.BringToFront()
    $script:DebugUi.TxtHex = $txtHex

    $refreshAction = {
        param([switch]$Force)
        $u = $script:DebugUi
        if (-not $u.Form.Visible) { return }
        $now = [DateTime]::UtcNow
        if (-not $Force -and ($now - $u.LastDbgRefresh).TotalMilliseconds -lt 100) { return }
        $u.LastDbgRefresh = $now

        $sys = $u.System
        $u.BtnRunPause.Text = if ($sys.Paused) { "Executar" } else { "Pausa" }
        $u.BtnRunPause.BackColor = if ($sys.Paused) { [System.Drawing.Color]::FromArgb(22, 163, 74) } else { [System.Drawing.Color]::FromArgb(0, 122, 204) }

        $c68 = $sys.GetCpu68kSnapshot()
        $cz80 = $sys.GetCpuZ80Snapshot()

        if ($u.FollowPc) {
            $u.DisasmViewAddr = ($c68.PC -band 0x00FFFFFE)
        }

        $lines = $sys.GetDisassembly($u.DisasmViewAddr, 34)
        $lv = $u.LvDisasm
        $lv.BeginUpdate()
        if ($lv.Items.Count -ne $lines.Count) {
            $lv.Items.Clear()
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $it = New-Object System.Windows.Forms.ListViewItem('')
                for ($c = 0; $c -lt 3; $c++) { [void]$it.SubItems.Add('') }
                [void]$lv.Items.Add($it)
            }
        }
        $curPc = $c68.PC -band 0x00FFFFFF
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $ln = $lines[$i]
            $it = $lv.Items[$i]
            $it.Tag = $ln.Address
            $hasBp = $sys.Breakpoints.Contains($ln.Address)
            $isPc  = ($ln.Address -eq $curPc)

            $it.Text = if ($hasBp) { "●" } elseif ($isPc) { ">" } else { "" }
            $it.SubItems[1].Text = ("{0:X6}" -f $ln.Address)
            $it.SubItems[2].Text = $ln.HexBytes
            $it.SubItems[3].Text = $ln.Mnemonic

            if ($isPc) {
                $it.BackColor = [System.Drawing.Color]::FromArgb(66, 56, 12)
                $it.ForeColor = [System.Drawing.Color]::FromArgb(253, 224, 71)
            }
            elseif ($hasBp) {
                $it.BackColor = [System.Drawing.Color]::FromArgb(75, 20, 28)
                $it.ForeColor = [System.Drawing.Color]::FromArgb(254, 202, 202)
            }
            else {
                $it.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 22)
                $it.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
            }
        }
        $lv.EndUpdate()

        $sr = $c68.SR
        $flags = "{0}{1} I={2} {3}{4}{5}{6}{7}" -f `
            $(if ($sr -band 0x8000) {'T'} else {'-'}),
            $(if ($sr -band 0x2000) {'S'} else {'U'}),
            (($sr -shr 8) -band 7),
            $(if ($sr -band 0x10) {'X'} else {'-'}),
            $(if ($sr -band 0x08) {'N'} else {'-'}),
            $(if ($sr -band 0x04) {'Z'} else {'-'}),
            $(if ($sr -band 0x02) {'V'} else {'-'}),
            $(if ($sr -band 0x01) {'C'} else {'-'})

        $sbReg = New-Object System.Text.StringBuilder
        [void]$sbReg.AppendLine(("MOTOROLA 68000   PC: `${0:X6}   SR: `${1:X4} [{2}]   Frame: {3}" -f $c68.PC, $sr, $flags, $c68.FrameCount))
        [void]$sbReg.AppendLine(("D0:{0:X8}  D1:{1:X8}  D2:{2:X8}  D3:{3:X8}" -f $c68.D[0], $c68.D[1], $c68.D[2], $c68.D[3]))
        [void]$sbReg.AppendLine(("D4:{0:X8}  D5:{1:X8}  D6:{2:X8}  D7:{3:X8}" -f $c68.D[4], $c68.D[5], $c68.D[6], $c68.D[7]))
        [void]$sbReg.AppendLine(("A0:{0:X8}  A1:{1:X8}  A2:{2:X8}  A3:{3:X8}" -f $c68.A[0], $c68.A[1], $c68.A[2], $c68.A[3]))
        [void]$sbReg.AppendLine(("A4:{0:X8}  A5:{1:X8}  A6:{2:X8}  A7:{3:X8}  USP:{4:X8} SSP:{5:X8}" -f $c68.A[4], $c68.A[5], $c68.A[6], $c68.A[7], $c68.USP, $c68.SSP))
        [void]$sbReg.AppendLine("-----------------------------------------------------------------")
        [void]$sbReg.AppendLine(("ZILOG Z80        PC: `${0:X4}  SP: `${1:X4}  BusReq: {2}  ResetHeld: {3}" -f $cz80.PC, $cz80.SP, $cz80.BusRequested, $cz80.ResetHeld))
        [void]$sbReg.AppendLine(("AF:{0:X4}  BC:{1:X4}  DE:{2:X4}  HL:{3:X4}  IX:{4:X4}  IY:{5:X4}  IFF1:{6}" -f $cz80.AF, $cz80.BC, $cz80.DE, $cz80.HL, $cz80.IX, $cz80.IY, $cz80.IFF1))
        [void]$sbReg.AppendLine("-----------------------------------------------------------------")
        [void]$sbReg.AppendLine(("VDP: {0}x{1}  Display:{2}  VInt:{3}  HInt:{4}  PlaneA:`${5:X4}  PlaneB:`${6:X4}  SAT:`${7:X4}" -f `
            $sys.Vdp.ActiveWidth, $sys.Vdp.ActiveHeight, $sys.Vdp.IsDisplayEnabled,
            $sys.Vdp.IsVIntEnabled, $sys.Vdp.IsHIntEnabled,
            (($sys.Vdp.Regs[2] -band 0x38) -shl 10),
            (($sys.Vdp.Regs[4] -band 0x07) -shl 13),
            (($sys.Vdp.Regs[5] -band 0x7E) -shl 9)))

        $u.TxtRegs.Text = $sbReg.ToString()

        $region = [string]$u.CmbRegion.SelectedItem
        $regSize = $sys.Bus.GetRegionSize($region)
        if ($regSize -le 0) {
            $u.TxtHex.Text = "(Regió buida)"
            return
        }
        if ($u.MemOffset -ge $regSize) { $u.MemOffset = 0 }
        $bytes = $sys.GetMemorySlice($region, $u.MemOffset, 256)

        $sbHex = New-Object System.Text.StringBuilder
        [void]$sbHex.AppendLine("Adreça    00 01 02 03 04 05 06 07  08 09 0A 0B 0C 0D 0E 0F   ASCII")
        [void]$sbHex.AppendLine("---------------------------------------------------------------------------")
        for ($row = 0; $row -lt 16; $row++) {
            $base = $u.MemOffset + ($row * 16)
            if ($base -ge $regSize) { break }
            [void]$sbHex.AppendFormat("{0:X6}: ", $base)
            $ascii = New-Object System.Text.StringBuilder 16
            for ($c = 0; $c -lt 16; $c++) {
                if ($c -eq 8) { [void]$sbHex.Append(' ') }
                $idx = $row * 16 + $c
                if ($base + $c -lt $regSize) {
                    $b = $bytes[$idx]
                    [void]$sbHex.AppendFormat("{0:X2} ", $b)
                    $ch = if ($b -ge 32 -and $b -lt 127) { [char]$b } else { '.' }
                    [void]$ascii.Append($ch)
                }
                else {
                    [void]$sbHex.Append("   ")
                    [void]$ascii.Append(' ')
                }
            }
            [void]$sbHex.Append("  ")
            [void]$sbHex.AppendLine($ascii.ToString())
        }
        $u.TxtHex.Text = $sbHex.ToString()
    }

    $script:DebugUi.Refresh = $refreshAction

    $btnRunPause.Add_Click({
        $u = $script:DebugUi
        $u.System.Paused = -not $u.System.Paused
        & $u.Refresh -Force
    })

    $btnStep.Add_Click({
        $u = $script:DebugUi
        $u.System.Paused = $true
        $u.System.StepInstruction()
        $u.FollowPc = $true
        $u.ChkFollow.Checked = $true
        & $u.Refresh -Force
    })

    $btnStepFrame.Add_Click({
        $u = $script:DebugUi
        $u.System.Paused = $true
        $u.System.StepFrameEvenIfPaused()
        & $u.Refresh -Force
    })

    $btnReset.Add_Click({
        $u = $script:DebugUi
        $u.System.Reset()
        & $u.Refresh -Force
    })

    $btnGoAddr.Add_Click({
        $u = $script:DebugUi
        $txt = $u.TxtGoAddr.Text.Trim().TrimStart('$').Replace('0x', '')
        $parsed = [uint32]0
        if ([uint32]::TryParse($txt, [System.Globalization.NumberStyles]::HexNumber, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            $u.FollowPc = $false
            $u.ChkFollow.Checked = $false
            $u.DisasmViewAddr = ($parsed -band 0x00FFFFFE)
            & $u.Refresh -Force
        }
    })

    $lvDisasm.Add_DoubleClick({
        $u = $script:DebugUi
        if ($u.LvDisasm.SelectedItems.Count -gt 0) {
            $addr = [uint32]$u.LvDisasm.SelectedItems[0].Tag
            if ($u.System.Breakpoints.Contains($addr)) {
                [void]$u.System.Breakpoints.Remove($addr)
            }
            else {
                [void]$u.System.Breakpoints.Add($addr)
            }
            & $u.Refresh -Force
        }
    })

    $btnMemGo.Add_Click({
        $u = $script:DebugUi
        $txt = $u.TxtMemAddr.Text.Trim().TrimStart('$').Replace('0x', '')
        $parsed = [uint32]0
        if ([uint32]::TryParse($txt, [System.Globalization.NumberStyles]::HexNumber, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            $u.MemOffset = $parsed
            & $u.Refresh -Force
        }
    })

    $btnMemPrev.Add_Click({
        $u = $script:DebugUi
        if ($u.MemOffset -ge 256) { $u.MemOffset -= 256 } else { $u.MemOffset = 0 }
        $u.TxtMemAddr.Text = $u.MemOffset.ToString('X6')
        & $u.Refresh -Force
    })

    $btnMemNext.Add_Click({
        $u = $script:DebugUi
        $regSize = $u.System.Bus.GetRegionSize([string]$u.CmbRegion.SelectedItem)
        if ($u.MemOffset + 256 -lt $regSize) { $u.MemOffset += 256 }
        $u.TxtMemAddr.Text = $u.MemOffset.ToString('X6')
        & $u.Refresh -Force
    })

    $cmbRegion.Add_SelectedIndexChanged({
        $u = $script:DebugUi
        $u.MemOffset = 0
        $u.TxtMemAddr.Text = '000000'
        & $u.Refresh -Force
    })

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
