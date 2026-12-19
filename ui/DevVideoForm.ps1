<#
.SYNOPSIS
Dev Video Inspector: VRAM Tileset (2048 tiles + CRAM 64 colors),
Tilemaps (Plane A, Plane B, Window), and Sprites (SAT table + preview + overlay).
#>

function New-PsmdDevVideoForm {
    param([Psmd.Core.MegaDriveSystem]$System)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "PSMD Dev — Inspector de Vídeo (Sprites, Tiles, Tileset i Tilemaps)"
    $form.Size = New-Object System.Drawing.Size(960, 700)
    $form.MinimumSize = New-Object System.Drawing.Size(820, 580)
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(140, 80)
    $form.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 30)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)

    $script:VideoUi = @{
        System            = $System
        Form              = $form
        SelectedTileId    = 0
        SelectedSpriteIdx = 0
        SingleTileBmp     = New-Object System.Drawing.Bitmap(8, 8, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        TilesetBmp        = New-Object System.Drawing.Bitmap(256, 512, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        PenSprAll         = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(0, 200, 255), 1)
        PenSprSel         = New-Object System.Drawing.Pen([System.Drawing.Color]::Yellow, 2)
        PrevSatKeys       = New-Object string[] 80
        LastSprListMs     = [DateTime]::MinValue
        LastSprRefresh    = [DateTime]::MinValue
    }

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $form.Controls.Add($tabs)
    $script:VideoUi.Tabs = $tabs

    # =========================================================================
    # TAB 1: TILESET & PALETA CRAM
    # =========================================================================
    $tabTiles = New-Object System.Windows.Forms.TabPage
    $tabTiles.Text = "Tileset & Paleta CRAM"
    $tabTiles.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 30)
    $tabs.TabPages.Add($tabTiles)

    $tilesTop = New-Object System.Windows.Forms.Panel
    $tilesTop.Dock = 'Top'
    $tilesTop.Height = 36
    $tilesTop.BackColor = [System.Drawing.Color]::FromArgb(26, 32, 42)
    $tabTiles.Controls.Add($tilesTop)

    $lblPalSel = New-Object System.Windows.Forms.Label
    $lblPalSel.Text = "Paleta:"
    $lblPalSel.Location = New-Object System.Drawing.Point(12, 10)
    $lblPalSel.Size = New-Object System.Drawing.Size(50, 18)
    $tilesTop.Controls.Add($lblPalSel)

    $cmbPal = New-Object System.Windows.Forms.ComboBox
    $cmbPal.DropDownStyle = 'DropDownList'
    [void]$cmbPal.Items.AddRange(@('Paleta 0', 'Paleta 1', 'Paleta 2', 'Paleta 3'))
    $cmbPal.SelectedIndex = 0
    $cmbPal.Location = New-Object System.Drawing.Point(64, 6)
    $cmbPal.Size = New-Object System.Drawing.Size(100, 24)
    $cmbPal.BackColor = [System.Drawing.Color]::FromArgb(38, 46, 60)
    $cmbPal.ForeColor = [System.Drawing.Color]::White
    $tilesTop.Controls.Add($cmbPal)
    $script:VideoUi.CmbPal = $cmbPal

    $chkAutoVid = New-Object System.Windows.Forms.CheckBox
    $chkAutoVid.Text = "Actualització en viu"
    $chkAutoVid.Checked = $true
    $chkAutoVid.Location = New-Object System.Drawing.Point(180, 8)
    $chkAutoVid.Size = New-Object System.Drawing.Size(150, 22)
    $tilesTop.Controls.Add($chkAutoVid)
    $script:VideoUi.ChkAutoVid = $chkAutoVid

    $tilesRight = New-Object System.Windows.Forms.Panel
    $tilesRight.Dock = 'Right'
    $tilesRight.Width = 320
    $tilesRight.BackColor = [System.Drawing.Color]::FromArgb(22, 27, 36)
    $tabTiles.Controls.Add($tilesRight)

    $lblSelTile = New-Object System.Windows.Forms.Label
    $lblSelTile.Text = "Tile Seleccionat: #000 (VRAM `$0000)"
    $lblSelTile.Font = New-Object System.Drawing.Font('Consolas', 9, [System.Drawing.FontStyle]::Bold)
    $lblSelTile.Location = New-Object System.Drawing.Point(14, 14)
    $lblSelTile.Size = New-Object System.Drawing.Size(295, 22)
    $tilesRight.Controls.Add($lblSelTile)
    $script:VideoUi.LblSelTile = $lblSelTile

    $picSingleTile = New-Object System.Windows.Forms.Panel
    $picSingleTile.Location = New-Object System.Drawing.Point(14, 42)
    $picSingleTile.Size = New-Object System.Drawing.Size(128, 128)
    $picSingleTile.BorderStyle = 'FixedSingle'
    Enable-DoubleBuffer $picSingleTile
    $tilesRight.Controls.Add($picSingleTile)
    $script:VideoUi.PicSingleTile = $picSingleTile

    $picSingleTile.Add_Paint({
        param($s, $e)
        $u = $script:VideoUi
        $g = $e.Graphics
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
        $u.System.RenderSingleTileToBitmap($u.SingleTileBmp, $u.SelectedTileId, $u.CmbPal.SelectedIndex)
        $g.DrawImage($u.SingleTileBmp, 0, 0, $s.Width, $s.Height)
    })

    $lblCramTitle = New-Object System.Windows.Forms.Label
    $lblCramTitle.Text = "Paleta CRAM (64 Colors — 4x16)"
    $lblCramTitle.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblCramTitle.Location = New-Object System.Drawing.Point(14, 190)
    $lblCramTitle.Size = New-Object System.Drawing.Size(290, 20)
    $tilesRight.Controls.Add($lblCramTitle)

    $cramPanel = New-Object System.Windows.Forms.Panel
    $cramPanel.Location = New-Object System.Drawing.Point(14, 216)
    $cramPanel.Size = New-Object System.Drawing.Size(288, 96)
    Enable-DoubleBuffer $cramPanel
    $tilesRight.Controls.Add($cramPanel)
    $script:VideoUi.CramPanel = $cramPanel

    $lblCramInfo = New-Object System.Windows.Forms.Label
    $lblCramInfo.Text = "Fes clic a un color per veure RGB333"
    $lblCramInfo.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $lblCramInfo.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $lblCramInfo.Location = New-Object System.Drawing.Point(14, 320)
    $lblCramInfo.Size = New-Object System.Drawing.Size(290, 36)
    $tilesRight.Controls.Add($lblCramInfo)
    $script:VideoUi.LblCramInfo = $lblCramInfo

    $cramPanel.Add_Paint({
        param($s, $e)
        $u = $script:VideoUi
        $g = $e.Graphics
        $cols = $u.System.Vdp.GetPaletteArgb()
        $cell = 18
        for ($r = 0; $r -lt 4; $r++) {
            for ($c = 0; $c -lt 16; $c++) {
                $idx = $r * 16 + $c
                $uCol = $cols[$idx]
                $colObj = [System.Drawing.Color]::FromArgb(255, (($uCol -shr 16) -band 0xFF), (($uCol -shr 8) -band 0xFF), ($uCol -band 0xFF))
                $b = New-Object System.Drawing.SolidBrush($colObj)
                $g.FillRectangle($b, ($c * $cell), ($r * 24), ($cell - 1), 22)
                $b.Dispose()
            }
            if ($r -eq $u.CmbPal.SelectedIndex) {
                $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 2)
                $g.DrawRectangle($pen, 0, ($r * 24), (16 * $cell - 1), 22)
                $pen.Dispose()
            }
        }
    })

    $cramPanel.Add_MouseClick({
        param($s, $e)
        $u = $script:VideoUi
        $c = [int][Math]::Floor($e.X / 18)
        $r = [int][Math]::Floor($e.Y / 24)
        if ($c -ge 0 -and $c -lt 16 -and $r -ge 0 -and $r -lt 4) {
            $idx = $r * 16 + $c
            $raw = $u.System.Vdp.Cram[$idx]
            $argb = $u.System.Vdp.GetPaletteArgb()[$idx]
            $u.LblCramInfo.Text = ("CRAM[{0:D2}] Pal{1}:{2:D2}  MD=${3:X3}  RGB=#{4:X6}" -f $idx, $r, $c, $raw, ($argb -band 0xFFFFFF))
        }
    })

    $tilesScroll = New-Object System.Windows.Forms.Panel
    $tilesScroll.Dock = 'Fill'
    $tilesScroll.AutoScroll = $true
    $tilesScroll.BackColor = [System.Drawing.Color]::FromArgb(12, 15, 22)
    $tabTiles.Controls.Add($tilesScroll)
    $tilesScroll.BringToFront()

    $tilesCanvas = New-Object System.Windows.Forms.Panel
    $tilesCanvas.Location = New-Object System.Drawing.Point(8, 8)
    $tilesCanvas.Size = New-Object System.Drawing.Size(512, 1024)
    Enable-DoubleBuffer $tilesCanvas
    $tilesScroll.Controls.Add($tilesCanvas)
    $script:VideoUi.TilesCanvas = $tilesCanvas

    $tilesCanvas.Add_Paint({
        param($s, $e)
        $u = $script:VideoUi
        $g = $e.Graphics
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
        $u.System.RenderTilesetToBitmap($u.TilesetBmp, $u.CmbPal.SelectedIndex, 32)
        $g.DrawImage($u.TilesetBmp, 0, 0, 512, 1024)

        $tx = ($u.SelectedTileId % 32) * 16
        $ty = [int][Math]::Floor($u.SelectedTileId / 32) * 16
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::Yellow, 2)
        $g.DrawRectangle($pen, $tx, $ty, 16, 16)
        $pen.Dispose()
    })

    $tilesCanvas.Add_MouseClick({
        param($s, $e)
        $u = $script:VideoUi
        $col = [int][Math]::Floor($e.X / 16)
        $row = [int][Math]::Floor($e.Y / 16)
        $tid = $row * 32 + $col
        if ($tid -ge 0 -and $tid -lt 2048) {
            $u.SelectedTileId = $tid
            $u.LblSelTile.Text = ("Tile Seleccionat: #{0:X3} ({0}) VRAM `${1:X4}" -f $tid, ($tid * 32))
            $u.TilesCanvas.Invalidate()
            $u.PicSingleTile.Invalidate()
        }
    })

    $cmbPal.Add_SelectedIndexChanged({
        $u = $script:VideoUi
        $u.TilesCanvas.Invalidate()
        $u.PicSingleTile.Invalidate()
        $u.CramPanel.Invalidate()
    })

    # =========================================================================
    # TAB 2: TILEMAPS (PLANE A, PLANE B, WINDOW)
    # =========================================================================
    $tabMaps = New-Object System.Windows.Forms.TabPage
    $tabMaps.Text = "Tilemaps (Planes A / B / Window)"
    $tabMaps.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 30)
    $tabs.TabPages.Add($tabMaps)

    $mapsTop = New-Object System.Windows.Forms.Panel
    $mapsTop.Dock = 'Top'
    $mapsTop.Height = 38
    $mapsTop.BackColor = [System.Drawing.Color]::FromArgb(26, 32, 42)
    $tabMaps.Controls.Add($mapsTop)

    $cmbPlane = New-Object System.Windows.Forms.ComboBox
    $cmbPlane.DropDownStyle = 'DropDownList'
    [void]$cmbPlane.Items.AddRange(@('Plane A (Primer Pla)', 'Plane B (Fons)', 'Window Plane'))
    $cmbPlane.SelectedIndex = 0
    $cmbPlane.Location = New-Object System.Drawing.Point(12, 7)
    $cmbPlane.Size = New-Object System.Drawing.Size(200, 24)
    $cmbPlane.BackColor = [System.Drawing.Color]::FromArgb(38, 46, 60)
    $cmbPlane.ForeColor = [System.Drawing.Color]::White
    $mapsTop.Controls.Add($cmbPlane)
    $script:VideoUi.CmbPlane = $cmbPlane

    $lblMapInfo = New-Object System.Windows.Forms.Label
    $lblMapInfo.Text = "Mapa de tiles"
    $lblMapInfo.Font = New-Object System.Drawing.Font('Consolas', 9)
    $lblMapInfo.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
    $lblMapInfo.Location = New-Object System.Drawing.Point(226, 10)
    $lblMapInfo.Size = New-Object System.Drawing.Size(650, 20)
    $mapsTop.Controls.Add($lblMapInfo)
    $script:VideoUi.LblMapInfo = $lblMapInfo

    $mapsScroll = New-Object System.Windows.Forms.Panel
    $mapsScroll.Dock = 'Fill'
    $mapsScroll.AutoScroll = $true
    $mapsScroll.BackColor = [System.Drawing.Color]::FromArgb(12, 15, 22)
    $tabMaps.Controls.Add($mapsScroll)
    $mapsScroll.BringToFront()

    $picPlane = New-Object System.Windows.Forms.PictureBox
    $picPlane.Location = New-Object System.Drawing.Point(8, 8)
    $picPlane.SizeMode = 'AutoSize'
    $mapsScroll.Controls.Add($picPlane)
    $script:VideoUi.PicPlane = $picPlane

    # =========================================================================
    # TAB 3: SPRITES (SAT TABLE & PREVIEW)
    # =========================================================================
    $tabSpr = New-Object System.Windows.Forms.TabPage
    $tabSpr.Text = "Sprites (Taula SAT)"
    $tabSpr.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 30)
    $tabs.TabPages.Add($tabSpr)

    $sprRight = New-Object System.Windows.Forms.Panel
    $sprRight.Dock = 'Right'
    $sprRight.Width = 360
    $sprRight.BackColor = [System.Drawing.Color]::FromArgb(22, 27, 36)
    $tabSpr.Controls.Add($sprRight)

    $lblSprPrev = New-Object System.Windows.Forms.Label
    $lblSprPrev.Text = "Previsualització Sprite #0"
    $lblSprPrev.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblSprPrev.Location = New-Object System.Drawing.Point(14, 12)
    $lblSprPrev.Size = New-Object System.Drawing.Size(320, 20)
    $sprRight.Controls.Add($lblSprPrev)
    $script:VideoUi.LblSprPrev = $lblSprPrev

    $picSprPreview = New-Object System.Windows.Forms.Panel
    $picSprPreview.Location = New-Object System.Drawing.Point(14, 38)
    $picSprPreview.Size = New-Object System.Drawing.Size(160, 160)
    $picSprPreview.BorderStyle = 'FixedSingle'
    Enable-DoubleBuffer $picSprPreview
    $sprRight.Controls.Add($picSprPreview)
    $script:VideoUi.PicSprPreview = $picSprPreview

    $lblSprOverlay = New-Object System.Windows.Forms.Label
    $lblSprOverlay.Text = "Mapa de Posicions SAT (320x224)"
    $lblSprOverlay.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblSprOverlay.Location = New-Object System.Drawing.Point(14, 214)
    $lblSprOverlay.Size = New-Object System.Drawing.Size(320, 20)
    $sprRight.Controls.Add($lblSprOverlay)

    $sprMapCanvas = New-Object System.Windows.Forms.Panel
    $sprMapCanvas.Location = New-Object System.Drawing.Point(14, 238)
    $sprMapCanvas.Size = New-Object System.Drawing.Size(320, 224)
    $sprMapCanvas.BackColor = [System.Drawing.Color]::FromArgb(10, 14, 20)
    $sprMapCanvas.BorderStyle = 'FixedSingle'
    Enable-DoubleBuffer $sprMapCanvas
    $sprRight.Controls.Add($sprMapCanvas)
    $script:VideoUi.SprMapCanvas = $sprMapCanvas

    $picSprPreview.Add_Paint({
        param($s, $e)
        $u = $script:VideoUi
        $g = $e.Graphics
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
        $bmp = $u.System.RenderSpriteToNewBitmap($u.SelectedSpriteIdx)
        $scale = [Math]::Min([int][Math]::Floor($s.Width / $bmp.Width), [int][Math]::Floor($s.Height / $bmp.Height))
        if ($scale -lt 1) { $scale = 1 }
        $g.DrawImage($bmp, 0, 0, ($bmp.Width * $scale), ($bmp.Height * $scale))
        $bmp.Dispose()
    })

    $sprMapCanvas.Add_Paint({
        param($s, $e)
        $u = $script:VideoUi
        $g = $e.Graphics
        $infos = $u.System.Vdp.GetSpriteInfos()
        $penAll = $u.PenSprAll
        $penSel = $u.PenSprSel
        $idx = 0
        for ($c = 0; $c -lt $infos.Length; $c++) {
            $sp = $infos[$idx]
            $w = $sp.WidthTiles * 8
            $h = $sp.HeightTiles * 8
            $p = if ($idx -eq $u.SelectedSpriteIdx) { $penSel } else { $penAll }
            if ($sp.X -gt -32 -and $sp.X -lt 320 -and $sp.Y -gt -32 -and $sp.Y -lt 240) {
                $g.DrawRectangle($p, $sp.X, $sp.Y, $w, $h)
            }
            if ($sp.Link -eq 0 -or $sp.Link -ge $infos.Length) { break }
            $idx = $sp.Link
        }
    })

    $lvSprites = New-Object System.Windows.Forms.ListView
    $lvSprites.Dock = 'Fill'
    $lvSprites.View = 'Details'
    $lvSprites.FullRowSelect = $true
    $lvSprites.GridLines = $true
    $lvSprites.BackColor = [System.Drawing.Color]::FromArgb(14, 18, 25)
    $lvSprites.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $lvSprites.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    Enable-DoubleBuffer $lvSprites
    [void]$lvSprites.Columns.Add('#', 36)
    [void]$lvSprites.Columns.Add('X', 48)
    [void]$lvSprites.Columns.Add('Y', 48)
    [void]$lvSprites.Columns.Add('Mida', 52)
    [void]$lvSprites.Columns.Add('Tile', 56)
    [void]$lvSprites.Columns.Add('Pal', 40)
    [void]$lvSprites.Columns.Add('Prio', 44)
    [void]$lvSprites.Columns.Add('Flip', 48)
    [void]$lvSprites.Columns.Add('Link', 48)
    $tabSpr.Controls.Add($lvSprites)
    $lvSprites.BringToFront()
    $script:VideoUi.LvSprites = $lvSprites

    $lvSprites.Add_SelectedIndexChanged({
        $u = $script:VideoUi
        if ($u.LvSprites.SelectedItems.Count -gt 0) {
            $u.SelectedSpriteIdx = [int]$u.LvSprites.SelectedItems[0].Tag
            $u.LblSprPrev.Text = "Previsualització Sprite #$($u.SelectedSpriteIdx)"
            $u.PicSprPreview.Invalidate()
            $u.SprMapCanvas.Invalidate()
        }
    })

    $refreshAction = {
        param([switch]$Force)
        $u = $script:VideoUi
        if (-not $u.Form.Visible -or (-not $Force -and -not $u.ChkAutoVid.Checked)) { return }
        $now = [DateTime]::UtcNow
        if (-not $Force -and ($now - $u.LastSprRefresh).TotalMilliseconds -lt 100) { return }
        $u.LastSprRefresh = $now

        $tabIdx = $u.Tabs.SelectedIndex
        if ($tabIdx -eq 0) {
            $u.TilesCanvas.Invalidate()
            $u.PicSingleTile.Invalidate()
            $u.CramPanel.Invalidate()
        }
        elseif ($tabIdx -eq 1) {
            $oldBmp = $u.PicPlane.Image
            $newBmp = $u.System.RenderPlaneToNewBitmap($u.CmbPlane.SelectedIndex)
            $u.PicPlane.Image = $newBmp
            if ($null -ne $oldBmp) { $oldBmp.Dispose() }
            $baseAddr = if ($u.CmbPlane.SelectedIndex -eq 0) { ($u.System.Vdp.Regs[2] -band 0x38) -shl 10 } elseif ($u.CmbPlane.SelectedIndex -eq 1) { ($u.System.Vdp.Regs[4] -band 0x07) -shl 13 } else { ($u.System.Vdp.Regs[3] -band 0x3C) -shl 10 }
            $u.LblMapInfo.Text = ("Mida: {0}x{1} px  |  VRAM Base: `${2:X4}" -f $newBmp.Width, $newBmp.Height, $baseAddr)
        }
        elseif ($tabIdx -eq 2) {
            $u.PicSprPreview.Invalidate()
            $u.SprMapCanvas.Invalidate()

            if ($Force -or ($now - $u.LastSprListMs).TotalMilliseconds -ge 250) {
                $u.LastSprListMs = $now
                $infos = $u.System.Vdp.GetSpriteInfos()
                $lv = $u.LvSprites
                $needInit = ($lv.Items.Count -ne $infos.Length)
                if ($needInit) {
                    $lv.BeginUpdate()
                    $lv.Items.Clear()
                    for ($i = 0; $i -lt $infos.Length; $i++) {
                        $it = New-Object System.Windows.Forms.ListViewItem($i.ToString())
                        $it.Tag = $i
                        for ($c = 0; $c -lt 8; $c++) { [void]$it.SubItems.Add('') }
                        [void]$lv.Items.Add($it)
                        $u.PrevSatKeys[$i] = ''
                    }
                    $lv.EndUpdate()
                }

                $begun = $false
                for ($i = 0; $i -lt $infos.Length; $i++) {
                    $sp = $infos[$i]
                    $key = "$($sp.X)|$($sp.Y)|$($sp.WidthTiles)|$($sp.HeightTiles)|$($sp.TileIndex)|$($sp.Palette)|$($sp.Priority)|$($sp.HFlip)|$($sp.VFlip)|$($sp.Link)"
                    if ($u.PrevSatKeys[$i] -eq $key) { continue }
                    $u.PrevSatKeys[$i] = $key

                    if (-not $begun) { $lv.BeginUpdate(); $begun = $true }
                    $it = $lv.Items[$i]
                    $it.SubItems[1].Text = $sp.X.ToString()
                    $it.SubItems[2].Text = $sp.Y.ToString()
                    $it.SubItems[3].Text = "$($sp.WidthTiles * 8)x$($sp.HeightTiles * 8)"
                    $it.SubItems[4].Text = ('$' + $sp.TileIndex.ToString('X3'))
                    $it.SubItems[5].Text = $sp.Palette.ToString()
                    $it.SubItems[6].Text = if ($sp.Priority) { 'Hi' } else { 'Lo' }
                    $hf = if ($sp.HFlip) { 'H' } else { '-' }
                    $vf = if ($sp.VFlip) { 'V' } else { '-' }
                    $it.SubItems[7].Text = "$hf$vf"
                    $it.SubItems[8].Text = $sp.Link.ToString()
                }
                if ($begun) { $lv.EndUpdate() }
            }
        }
    }

    $script:VideoUi.Refresh = $refreshAction
    $cmbPlane.Add_SelectedIndexChanged({ & $script:VideoUi.Refresh -Force })
    $tabs.Add_SelectedIndexChanged({ & $script:VideoUi.Refresh -Force })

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
