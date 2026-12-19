<#
.SYNOPSIS
Dev SVP Inspector Form: Samsung SSP1601 Registers, Status/Wait Flags,
68K Handshake, Diagnostics, SSP1601 Disassembler, Live DRAM 4bpp Visual
Viewer (Linear / Cell 1 / Cell 2), Internal Memory/PMAC Hex Viewer, and
Live Cycles/Scanline Tuner.
#>

function New-PsmdDevSvpForm {
    param([Psmd.Core.MegaDriveSystem]$System)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "PSMD Dev - Inspector SVP (SSP1601)"
    $form.Size = New-Object System.Drawing.Size(1120, 740)
    $form.MinimumSize = New-Object System.Drawing.Size(940, 620)
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(210, 80)
    $form.BackColor = [System.Drawing.Color]::FromArgb(16, 20, 28)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)

    $fontMono = New-Object System.Drawing.Font('Consolas', 9, [System.Drawing.FontStyle]::Regular)
    $fontUi   = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)

    $script:SvpUi = @{
        System      = $System
        Form        = $form
        LastRefresh = [DateTime]::MinValue
        FollowPc    = $true
        DisasmAddr  = 0x400
        DramMode    = 0
        DramOffset  = 0x1CA0
        DramPalRow  = 0
        MemRegion   = 0
        MemOffset   = 0
        DramBmp     = $null
        ClosingReal = $false
    }

    # =========================================================================
    # Top Control Toolbar
    # =========================================================================
    $toolbar = New-Object System.Windows.Forms.Panel
    $toolbar.Dock = 'Top'
    $toolbar.Height = 42
    $toolbar.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $form.Controls.Add($toolbar)

    $lblActive = New-Object System.Windows.Forms.Label
    $lblActive.Text = "SVP: INACTIU"
    $lblActive.Font = New-Object System.Drawing.Font('Consolas', 9.5, [System.Drawing.FontStyle]::Bold)
    $lblActive.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $lblActive.Location = New-Object System.Drawing.Point(12, 12)
    $lblActive.Size = New-Object System.Drawing.Size(120, 20)
    $toolbar.Controls.Add($lblActive)
    $script:SvpUi.LblActive = $lblActive

    $lblCyc = New-Object System.Windows.Forms.Label
    $lblCyc.Text = "Cicles/scanline:"
    $lblCyc.Font = $fontUi
    $lblCyc.Location = New-Object System.Drawing.Point(140, 12)
    $lblCyc.Size = New-Object System.Drawing.Size(102, 20)
    $toolbar.Controls.Add($lblCyc)

    $numCyc = New-Object System.Windows.Forms.NumericUpDown
    $numCyc.Minimum = 100
    $numCyc.Maximum = 4000
    $numCyc.Increment = 50
    $numCyc.Value = [Math]::Max(100, [Math]::Min(4000, $System.SvpCyclesPerScanline))
    $numCyc.BackColor = [System.Drawing.Color]::FromArgb(16, 20, 28)
    $numCyc.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $numCyc.Location = New-Object System.Drawing.Point(244, 9)
    $numCyc.Size = New-Object System.Drawing.Size(74, 24)
    $toolbar.Controls.Add($numCyc)
    $script:SvpUi.NumCyc = $numCyc

    $lblCycFrame = New-Object System.Windows.Forms.Label
    $lblCycFrame.Text = "Cicles/frame: 0"
    $lblCycFrame.Font = $fontMono
    $lblCycFrame.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $lblCycFrame.Location = New-Object System.Drawing.Point(330, 12)
    $lblCycFrame.Size = New-Object System.Drawing.Size(175, 20)
    $toolbar.Controls.Add($lblCycFrame)
    $script:SvpUi.LblCycFrame = $lblCycFrame

    $btnResetDiag = New-Object System.Windows.Forms.Button
    $btnResetDiag.Text = "Netejar Comptadors"
    $btnResetDiag.FlatStyle = 'Flat'
    $btnResetDiag.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnResetDiag.ForeColor = [System.Drawing.Color]::White
    $btnResetDiag.Location = New-Object System.Drawing.Point(515, 7)
    $btnResetDiag.Size = New-Object System.Drawing.Size(145, 27)
    $toolbar.Controls.Add($btnResetDiag)

    $btnForceRef = New-Object System.Windows.Forms.Button
    $btnForceRef.Text = "Actualitzar"
    $btnForceRef.FlatStyle = 'Flat'
    $btnForceRef.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
    $btnForceRef.ForeColor = [System.Drawing.Color]::White
    $btnForceRef.Location = New-Object System.Drawing.Point(670, 7)
    $btnForceRef.Size = New-Object System.Drawing.Size(95, 27)
    $toolbar.Controls.Add($btnForceRef)

    $btnPause = New-Object System.Windows.Forms.Button
    $btnPause.Text = "Pausa / Seg."
    $btnPause.FlatStyle = 'Flat'
    $btnPause.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnPause.ForeColor = [System.Drawing.Color]::White
    $btnPause.Location = New-Object System.Drawing.Point(775, 7)
    $btnPause.Size = New-Object System.Drawing.Size(100, 27)
    $toolbar.Controls.Add($btnPause)

    # =========================================================================
    # Main Split Layout (Left: Registers + Disasm | Right: DRAM Visual + Hex)
    # =========================================================================
    $splitMain = New-Object System.Windows.Forms.SplitContainer
    $splitMain.Dock = 'Fill'
    $splitMain.Orientation = 'Vertical'
    $splitMain.FixedPanel = 'Panel1'
    $splitMain.BackColor = [System.Drawing.Color]::FromArgb(30, 38, 52)
    $form.Controls.Add($splitMain)
    $splitMain.BringToFront()
    $script:SvpUi.SplitMain = $splitMain

    # Left Split: Top Registers, Bottom Disassembler
    $splitLeft = New-Object System.Windows.Forms.SplitContainer
    $splitLeft.Dock = 'Fill'
    $splitLeft.Orientation = 'Horizontal'
    $splitLeft.FixedPanel = 'Panel1'
    $splitMain.Panel1.Controls.Add($splitLeft)
    $script:SvpUi.SplitLeft = $splitLeft

    $txtRegs = New-Object System.Windows.Forms.TextBox
    $txtRegs.Dock = 'Fill'
    $txtRegs.Multiline = $true
    $txtRegs.ReadOnly = $true
    $txtRegs.ScrollBars = 'Vertical'
    $txtRegs.Font = $fontMono
    $txtRegs.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtRegs.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
    $txtRegs.BorderStyle = 'FixedSingle'
    $splitLeft.Panel1.Controls.Add($txtRegs)
    $script:SvpUi.TxtRegs = $txtRegs

    # Disassembler panel
    $disBar = New-Object System.Windows.Forms.Panel
    $disBar.Dock = 'Top'
    $disBar.Height = 30
    $disBar.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $splitLeft.Panel2.Controls.Add($disBar)

    $chkFollow = New-Object System.Windows.Forms.CheckBox
    $chkFollow.Text = "Seguir PC"
    $chkFollow.Checked = $true
    $chkFollow.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $chkFollow.Location = New-Object System.Drawing.Point(8, 5)
    $chkFollow.Size = New-Object System.Drawing.Size(88, 22)
    $disBar.Controls.Add($chkFollow)
    $script:SvpUi.ChkFollow = $chkFollow

    $lblDisGo = New-Object System.Windows.Forms.Label
    $lblDisGo.Text = "Word PC:"
    $lblDisGo.Location = New-Object System.Drawing.Point(104, 7)
    $lblDisGo.Size = New-Object System.Drawing.Size(60, 18)
    $disBar.Controls.Add($lblDisGo)

    $txtDisAddr = New-Object System.Windows.Forms.TextBox
    $txtDisAddr.Text = "0400"
    $txtDisAddr.Font = $fontMono
    $txtDisAddr.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtDisAddr.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $txtDisAddr.Location = New-Object System.Drawing.Point(166, 4)
    $txtDisAddr.Size = New-Object System.Drawing.Size(68, 22)
    $disBar.Controls.Add($txtDisAddr)
    $script:SvpUi.TxtDisAddr = $txtDisAddr

    $btnDisGo = New-Object System.Windows.Forms.Button
    $btnDisGo.Text = "Anar"
    $btnDisGo.FlatStyle = 'Flat'
    $btnDisGo.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnDisGo.ForeColor = [System.Drawing.Color]::White
    $btnDisGo.Location = New-Object System.Drawing.Point(240, 3)
    $btnDisGo.Size = New-Object System.Drawing.Size(58, 24)
    $disBar.Controls.Add($btnDisGo)

    $txtDisasm = New-Object System.Windows.Forms.TextBox
    $txtDisasm.Dock = 'Fill'
    $txtDisasm.Multiline = $true
    $txtDisasm.ReadOnly = $true
    $txtDisasm.ScrollBars = 'Vertical'
    $txtDisasm.Font = $fontMono
    $txtDisasm.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtDisasm.ForeColor = [System.Drawing.Color]::FromArgb(125, 211, 252)
    $txtDisasm.BorderStyle = 'FixedSingle'
    $splitLeft.Panel2.Controls.Add($txtDisasm)
    $txtDisasm.BringToFront()
    $script:SvpUi.TxtDisasm = $txtDisasm

    # Right Side: TabControl (DRAM Visual + Memòria Hex / PMAC)
    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $splitMain.Panel2.Controls.Add($tabs)
    $script:SvpUi.Tabs = $tabs

    # --- Tab 1: DRAM Visual (4bpp) ---
    $tabDram = New-Object System.Windows.Forms.TabPage
    $tabDram.Text = "DRAM Visual (4bpp)"
    $tabDram.BackColor = [System.Drawing.Color]::FromArgb(16, 20, 28)
    [void]$tabs.TabPages.Add($tabDram)

    $dramBar = New-Object System.Windows.Forms.Panel
    $dramBar.Dock = 'Top'
    $dramBar.Height = 36
    $dramBar.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $tabDram.Controls.Add($dramBar)

    $cmbMode = New-Object System.Windows.Forms.ComboBox
    $cmbMode.DropDownStyle = 'DropDownList'
    [void]$cmbMode.Items.AddRange(@("Lineal (`$300000)", "Cell 1 (`$390000)", "Cell 2 (`$3A0000)"))
    $cmbMode.SelectedIndex = 0
    $cmbMode.Location = New-Object System.Drawing.Point(8, 7)
    $cmbMode.Size = New-Object System.Drawing.Size(130, 24)
    $dramBar.Controls.Add($cmbMode)
    $script:SvpUi.CmbMode = $cmbMode

    $cmbPal = New-Object System.Windows.Forms.ComboBox
    $cmbPal.DropDownStyle = 'DropDownList'
    [void]$cmbPal.Items.AddRange(@("CRAM Pal 0", "CRAM Pal 1", "CRAM Pal 2", "CRAM Pal 3", "Escala Grisos"))
    $cmbPal.SelectedIndex = 0
    $cmbPal.Location = New-Object System.Drawing.Point(144, 7)
    $cmbPal.Size = New-Object System.Drawing.Size(108, 24)
    $dramBar.Controls.Add($cmbPal)
    $script:SvpUi.CmbPal = $cmbPal

    $lblDOff = New-Object System.Windows.Forms.Label
    $lblDOff.Text = "Word Off:"
    $lblDOff.Location = New-Object System.Drawing.Point(258, 10)
    $lblDOff.Size = New-Object System.Drawing.Size(60, 18)
    $dramBar.Controls.Add($lblDOff)

    $txtDramOff = New-Object System.Windows.Forms.TextBox
    $txtDramOff.Text = "1CA0"
    $txtDramOff.Font = $fontMono
    $txtDramOff.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtDramOff.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $txtDramOff.Location = New-Object System.Drawing.Point(320, 7)
    $txtDramOff.Size = New-Object System.Drawing.Size(62, 22)
    $dramBar.Controls.Add($txtDramOff)
    $script:SvpUi.TxtDramOff = $txtDramOff

    $btnDramPrev = New-Object System.Windows.Forms.Button
    $btnDramPrev.Text = "-0x400"
    $btnDramPrev.FlatStyle = 'Flat'
    $btnDramPrev.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnDramPrev.ForeColor = [System.Drawing.Color]::White
    $btnDramPrev.Location = New-Object System.Drawing.Point(388, 6)
    $btnDramPrev.Size = New-Object System.Drawing.Size(62, 24)
    $dramBar.Controls.Add($btnDramPrev)

    $btnDramNext = New-Object System.Windows.Forms.Button
    $btnDramNext.Text = "+0x400"
    $btnDramNext.FlatStyle = 'Flat'
    $btnDramNext.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnDramNext.ForeColor = [System.Drawing.Color]::White
    $btnDramNext.Location = New-Object System.Drawing.Point(454, 6)
    $btnDramNext.Size = New-Object System.Drawing.Size(62, 24)
    $dramBar.Controls.Add($btnDramNext)

    $btnDram0 = New-Object System.Windows.Forms.Button
    $btnDram0.Text = "0000"
    $btnDram0.FlatStyle = 'Flat'
    $btnDram0.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnDram0.ForeColor = [System.Drawing.Color]::White
    $btnDram0.Location = New-Object System.Drawing.Point(520, 6)
    $btnDram0.Size = New-Object System.Drawing.Size(50, 24)
    $dramBar.Controls.Add($btnDram0)

    $picDram = New-Object System.Windows.Forms.PictureBox
    $picDram.Dock = 'Fill'
    $picDram.BackColor = [System.Drawing.Color]::FromArgb(8, 10, 16)
    $picDram.SizeMode = 'Zoom'
    $tabDram.Controls.Add($picDram)
    $picDram.BringToFront()
    $script:SvpUi.PicDram = $picDram

    # --- Tab 2: Memòria Hex / PMAC ---
    $tabMem = New-Object System.Windows.Forms.TabPage
    $tabMem.Text = "Memòria Hex / PMAC"
    $tabMem.BackColor = [System.Drawing.Color]::FromArgb(16, 20, 28)
    [void]$tabs.TabPages.Add($tabMem)

    $memBar = New-Object System.Windows.Forms.Panel
    $memBar.Dock = 'Top'
    $memBar.Height = 36
    $memBar.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 40)
    $tabMem.Controls.Add($memBar)

    $cmbRegion = New-Object System.Windows.Forms.ComboBox
    $cmbRegion.DropDownStyle = 'DropDownList'
    [void]$cmbRegion.Items.AddRange(@("DRAM (128 KB)", "IRAM (2 KB)", "RAM0/RAM1 (512 w)", "PMAC (PM0..PM5)"))
    $cmbRegion.SelectedIndex = 0
    $cmbRegion.Location = New-Object System.Drawing.Point(8, 7)
    $cmbRegion.Size = New-Object System.Drawing.Size(150, 24)
    $memBar.Controls.Add($cmbRegion)
    $script:SvpUi.CmbRegion = $cmbRegion

    $lblMOff = New-Object System.Windows.Forms.Label
    $lblMOff.Text = "Word Off:"
    $lblMOff.Location = New-Object System.Drawing.Point(168, 10)
    $lblMOff.Size = New-Object System.Drawing.Size(60, 18)
    $memBar.Controls.Add($lblMOff)

    $txtMemOff = New-Object System.Windows.Forms.TextBox
    $txtMemOff.Text = "0000"
    $txtMemOff.Font = $fontMono
    $txtMemOff.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtMemOff.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $txtMemOff.Location = New-Object System.Drawing.Point(230, 7)
    $txtMemOff.Size = New-Object System.Drawing.Size(68, 22)
    $memBar.Controls.Add($txtMemOff)
    $script:SvpUi.TxtMemOff = $txtMemOff

    $btnMemPrev = New-Object System.Windows.Forms.Button
    $btnMemPrev.Text = "-0x100"
    $btnMemPrev.FlatStyle = 'Flat'
    $btnMemPrev.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemPrev.ForeColor = [System.Drawing.Color]::White
    $btnMemPrev.Location = New-Object System.Drawing.Point(306, 6)
    $btnMemPrev.Size = New-Object System.Drawing.Size(64, 24)
    $memBar.Controls.Add($btnMemPrev)

    $btnMemNext = New-Object System.Windows.Forms.Button
    $btnMemNext.Text = "+0x100"
    $btnMemNext.FlatStyle = 'Flat'
    $btnMemNext.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemNext.ForeColor = [System.Drawing.Color]::White
    $btnMemNext.Location = New-Object System.Drawing.Point(374, 6)
    $btnMemNext.Size = New-Object System.Drawing.Size(64, 24)
    $memBar.Controls.Add($btnMemNext)

    $btnMemSync = New-Object System.Windows.Forms.Button
    $btnMemSync.Text = "30FE00"
    $btnMemSync.FlatStyle = 'Flat'
    $btnMemSync.BackColor = [System.Drawing.Color]::FromArgb(45, 55, 72)
    $btnMemSync.ForeColor = [System.Drawing.Color]::White
    $btnMemSync.Location = New-Object System.Drawing.Point(442, 6)
    $btnMemSync.Size = New-Object System.Drawing.Size(68, 24)
    $memBar.Controls.Add($btnMemSync)

    $txtMem = New-Object System.Windows.Forms.TextBox
    $txtMem.Dock = 'Fill'
    $txtMem.Multiline = $true
    $txtMem.ReadOnly = $true
    $txtMem.ScrollBars = 'Vertical'
    $txtMem.Font = $fontMono
    $txtMem.BackColor = [System.Drawing.Color]::FromArgb(12, 16, 24)
    $txtMem.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
    $txtMem.BorderStyle = 'FixedSingle'
    $tabMem.Controls.Add($txtMem)
    $txtMem.BringToFront()
    $script:SvpUi.TxtMem = $txtMem

    # =========================================================================
    # Refresh Callback stored in $form.Tag
    # =========================================================================
    $refreshAction = {
        param([switch]$Force)
        $u = $script:SvpUi
        $sys = $u.System
        $now = [DateTime]::UtcNow
        if (-not $Force -and ($now - $u.LastRefresh).TotalMilliseconds -lt 100) {
            return
        }
        $u.LastRefresh = $now

        $snap = $sys.Bus.Svp.GetSnapshot()
        if ($snap.Active) {
            $u.LblActive.Text = "SVP: ACTIU"
            $u.LblActive.ForeColor = [System.Drawing.Color]::FromArgb(52, 211, 153)
        }
        else {
            $u.LblActive.Text = "SVP: INACTIU"
            $u.LblActive.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
        }

        $u.LblCycFrame.Text = ("Cicles/frame: {0:N0}" -f $snap.CyclesLastFrame)

        # Format registers & flags
        $st = [int]($snap.Gr[4] -shr 16)
        $fN = if (($st -band 0x8000) -ne 0) { 'N' } else { 'n' }
        $fV = if (($st -band 0x4000) -ne 0) { 'V' } else { 'v' }
        $fZ = if (($st -band 0x2000) -ne 0) { 'Z' } else { 'z' }
        $fL = if (($st -band 0x1000) -ne 0) { 'L' } else { 'l' }
        $rpl = $st -band 7
        $gp0 = ($st -shr 5) -band 3

        $es = [int64]$snap.EmuStatus
        $waitList = @()
        if (($es -band 0x2000) -ne 0) { $waitList += 'WAIT_PM0' }
        if (($es -band 0x4000) -ne 0) { $waitList += 'WAIT_30FE06' }
        if (($es -band 0x8000) -ne 0) { $waitList += 'WAIT_30FE08' }
        if (($es -band 0x0001) -ne 0) { $waitList += 'PMC_ADDR' }
        if (($es -band 0x0002) -ne 0) { $waitList += 'PMC_SET' }
        $waitStr = if ($waitList.Count -gt 0) { $waitList -join ' | ' } else { 'RUN' }

        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine(("PC   : 0x{0:X4} (byte 0x{1:X5})   LastOp: 0x{2:X4} @ 0x{3:X4}" -f $snap.Pc, ($snap.Pc * 2), $snap.LastOp, $snap.LastPcWord))
        [void]$sb.AppendLine(("ST   : 0x{0:X4} [{1}{2}{3}{4}]  RPL={5}  GP0={6}" -f $st, $fN, $fV, $fZ, $fL, $rpl, $gp0))
        [void]$sb.AppendLine(("STAT : 0x{0:X4} ({1})" -f $snap.EmuStatus, $waitStr))
        [void]$sb.AppendLine(("X    : 0x{0:X4}   Y    : 0x{1:X4}   STACK: {2}" -f ($snap.Gr[1] -shr 16), ($snap.Gr[2] -shr 16), ($snap.Gr[5] -shr 16)))
        [void]$sb.AppendLine(("A    : 0x{0:X8}        P    : 0x{1:X8}" -f $snap.Gr[3], $snap.Gr[7]))
        [void]$sb.AppendLine(("PM0  : 0x{0:X4}   PM1  : 0x{1:X4}   PM2  : 0x{2:X4}" -f ($snap.Gr[8] -shr 16), ($snap.Gr[9] -shr 16), ($snap.Gr[10] -shr 16)))
        [void]$sb.AppendLine(("XST  : 0x{0:X4}   PM4  : 0x{1:X4}   PMC  : 0x{2:X8}" -f ($snap.Gr[11] -shr 16), ($snap.Gr[12] -shr 16), $snap.Gr[14]))
        [void]$sb.AppendLine(("r0-r3: {0:X2} {1:X2} {2:X2} {3:X2}   r4-r7: {4:X2} {5:X2} {6:X2} {7:X2}" -f $snap.Ptr[0], $snap.Ptr[1], $snap.Ptr[2], $snap.Ptr[3], $snap.Ptr[4], $snap.Ptr[5], $snap.Ptr[6], $snap.Ptr[7]))
        [void]$sb.AppendLine(("STK  : {0:X4} {1:X4} {2:X4} {3:X4} {4:X4} {5:X4}" -f $snap.Stack[0], $snap.Stack[1], $snap.Stack[2], $snap.Stack[3], $snap.Stack[4], $snap.Stack[5]))
        [void]$sb.AppendLine("-------------------------------------------------")
        [void]$sb.AppendLine(("Handshake: 30FE02={0:X4}  30FE06={1:X4}  30FE08={2:X4}" -f $snap.Sync30FE02, $snap.Sync30FE06, $snap.Sync30FE08))
        [void]$sb.AppendLine(("UnhOp : {0} (last 0x{1:X4})   UnhPm : {2} (last 0x{3:X4})" -f $snap.UnhandledOpCount, $snap.LastUnhandledOp, $snap.UnhandledPmModeCount, $snap.LastUnhandledPmMode))
        [void]$sb.AppendLine(("UnhMod: {0}                 UnhCnd: {1}" -f $snap.UnhandledModCount, $snap.UnhandledCondCount))
        $u.TxtRegs.Text = $sb.ToString()

        # Disassembler
        if ($u.FollowPc) {
            $basePc = [int]$snap.Pc - 6
            if ($basePc -lt 0) { $basePc = 0 }
            $u.DisasmAddr = $basePc
        }
        $lines = $sys.Bus.Svp.DisassembleRange([uint32]$u.DisasmAddr, 26)
        $u.TxtDisasm.Text = ($lines -join "`r`n")

        # Active right tab
        if ($u.Tabs.SelectedIndex -eq 0) {
            $palParam = if ($u.DramPalRow -ge 4) { -1 } else { $u.DramPalRow }
            $bmp = $sys.RenderSvpDramBitmap($u.DramMode, $u.DramOffset, 32, 24, $palParam)
            $old = $u.PicDram.Image
            $u.PicDram.Image = $bmp
            if ($null -ne $old) { $old.Dispose() }
        }
        else {
            $ms = New-Object System.Text.StringBuilder
            if ($u.MemRegion -eq 3) {
                [void]$ms.AppendLine("REG   PMAC_READ (mode:addr)    PMAC_WRITE (mode:addr)")
                [void]$ms.AppendLine("------------------------------------------------------")
                for ($i = 0; $i -lt 6; $i++) {
                    $pr = $snap.PmacRead[$i]
                    $pw = $snap.PmacWrite[$i]
                    [void]$ms.AppendLine(("PM{0}   {1:X4}:{2:X4} (0x{3:X8})    {4:X4}:{5:X4} (0x{6:X8})" -f $i, ($pr -shr 16), ($pr -band 0xFFFF), $pr, ($pw -shr 16), ($pw -band 0xFFFF), $pw))
                }
            }
            else {
                $words = $null
                $addrMul = 1
                $prefix = ""
                if ($u.MemRegion -eq 0) {
                    $words = $sys.Bus.Svp.GetDramWords($u.MemOffset, 256)
                    $addrMul = 2
                    $prefix = "30"
                }
                elseif ($u.MemRegion -eq 1) {
                    $words = $sys.Bus.Svp.GetIramWords($u.MemOffset, 256)
                }
                else {
                    $allRam = $sys.Bus.Svp.GetInternalRamWords()
                    $words = $allRam
                }
                $count = $words.Length
                for ($row = 0; $row -lt $count; $row += 8) {
                    $baseDisp = if ($u.MemRegion -eq 2) { $row } else { $u.MemOffset + $row }
                    $hexAddr = if ($prefix -ne "") { "{0}{1:X4}" -f $prefix, (($baseDisp * $addrMul) -band 0xFFFF) } else { "{0:X4}" -f $baseDisp }
                    $vals = @()
                    for ($c = 0; $c -lt 8 -and ($row + $c) -lt $count; $c++) {
                        $vals += ("{0:X4}" -f $words[$row + $c])
                    }
                    [void]$ms.AppendLine(("{0}: {1}" -f $hexAddr, ($vals -join ' ')))
                }
            }
            $u.TxtMem.Text = $ms.ToString()
        }
    }
    $form.Tag = $refreshAction

    # =========================================================================
    # Event Handlers
    # =========================================================================
    $numCyc.Add_ValueChanged({
        $u = $script:SvpUi
        $u.System.SvpCyclesPerScanline = [int]$u.NumCyc.Value
    })
    $btnResetDiag.Add_Click({
        $script:SvpUi.System.Bus.Svp.ResetDiagnostics()
        & $script:SvpUi.Form.Tag -Force
    })
    $btnForceRef.Add_Click({
        & $script:SvpUi.Form.Tag -Force
    })
    $btnPause.Add_Click({
        $s = $script:SvpUi.System
        $s.Paused = -not $s.Paused
    })
    $chkFollow.Add_CheckedChanged({
        $script:SvpUi.FollowPc = [bool]$script:SvpUi.ChkFollow.Checked
        & $script:SvpUi.Form.Tag -Force
    })
    $btnDisGo.Add_Click({
        $u = $script:SvpUi
        $val = 0
        if ([int]::TryParse($u.TxtDisAddr.Text.Replace('0x', '').Replace('$', '').Trim(), [System.Globalization.NumberStyles]::HexNumber, $null, [ref]$val)) {
            $u.FollowPc = $false
            $u.ChkFollow.Checked = $false
            $u.DisasmAddr = $val -band 0xFFFF
            & $u.Form.Tag -Force
        }
    })
    $cmbMode.Add_SelectedIndexChanged({
        $script:SvpUi.DramMode = $script:SvpUi.CmbMode.SelectedIndex
        & $script:SvpUi.Form.Tag -Force
    })
    $cmbPal.Add_SelectedIndexChanged({
        $script:SvpUi.DramPalRow = $script:SvpUi.CmbPal.SelectedIndex
        & $script:SvpUi.Form.Tag -Force
    })
    $txtDramOff.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $u = $script:SvpUi
            $val = 0
            if ([int]::TryParse($u.TxtDramOff.Text.Replace('0x', '').Replace('$', '').Trim(), [System.Globalization.NumberStyles]::HexNumber, $null, [ref]$val)) {
                $u.DramOffset = $val -band 0xFFFF
                & $u.Form.Tag -Force
            }
            $e.SuppressKeyPress = $true
        }
    })
    $btnDramPrev.Add_Click({
        $u = $script:SvpUi
        $u.DramOffset = ($u.DramOffset - 0x400) -band 0xFFFF
        $u.TxtDramOff.Text = ("{0:X4}" -f $u.DramOffset)
        & $u.Form.Tag -Force
    })
    $btnDramNext.Add_Click({
        $u = $script:SvpUi
        $u.DramOffset = ($u.DramOffset + 0x400) -band 0xFFFF
        $u.TxtDramOff.Text = ("{0:X4}" -f $u.DramOffset)
        & $u.Form.Tag -Force
    })
    $btnDram0.Add_Click({
        $u = $script:SvpUi
        $u.DramOffset = 0
        $u.TxtDramOff.Text = "0000"
        & $u.Form.Tag -Force
    })
    $cmbRegion.Add_SelectedIndexChanged({
        $u = $script:SvpUi
        $u.MemRegion = $u.CmbRegion.SelectedIndex
        & $u.Form.Tag -Force
    })
    $txtMemOff.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $u = $script:SvpUi
            $val = 0
            if ([int]::TryParse($u.TxtMemOff.Text.Replace('0x', '').Replace('$', '').Trim(), [System.Globalization.NumberStyles]::HexNumber, $null, [ref]$val)) {
                $u.MemOffset = $val -band 0xFFFF
                & $u.Form.Tag -Force
            }
            $e.SuppressKeyPress = $true
        }
    })
    $btnMemPrev.Add_Click({
        $u = $script:SvpUi
        $u.MemOffset = ($u.MemOffset - 0x100) -band 0xFFFF
        $u.TxtMemOff.Text = ("{0:X4}" -f $u.MemOffset)
        & $u.Form.Tag -Force
    })
    $btnMemNext.Add_Click({
        $u = $script:SvpUi
        $u.MemOffset = ($u.MemOffset + 0x100) -band 0xFFFF
        $u.TxtMemOff.Text = ("{0:X4}" -f $u.MemOffset)
        & $u.Form.Tag -Force
    })
    $btnMemSync.Add_Click({
        $u = $script:SvpUi
        $u.MemRegion = 0
        $u.CmbRegion.SelectedIndex = 0
        $u.MemOffset = 0x7F00
        $u.TxtMemOff.Text = "7F00"
        & $u.Form.Tag -Force
    })
    $tabs.Add_SelectedIndexChanged({
        & $script:SvpUi.Form.Tag -Force
    })

    $form.Add_Shown({
        $u = $script:SvpUi
        try {
            $u.SplitMain.Panel1MinSize = 360
            $u.SplitMain.Panel2MinSize = 500
            if ($u.SplitMain.Width -gt 900) {
                $u.SplitMain.SplitterDistance = 420
            }
            $u.SplitLeft.Panel1MinSize = 230
            if ($u.SplitLeft.Height -gt 400) {
                $u.SplitLeft.SplitterDistance = 265
            }
        } catch { }
    })

    $form.Add_FormClosing({
        param($s, $e)
        if ($e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
            $e.Cancel = $true
            $s.Hide()
        }
        else {
            $old = $script:SvpUi.PicDram.Image
            if ($null -ne $old) { $old.Dispose() }
        }
    })

    return $form
}
