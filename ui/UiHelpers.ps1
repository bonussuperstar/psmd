<#
.SYNOPSIS
WinForms helper functions: double buffering, dark studio styling, and modal dialogs.
#>

function Enable-DoubleBuffer {
    param([System.Windows.Forms.Control]$Control)
    $prop = $Control.GetType().GetProperty(
        'DoubleBuffered',
        [System.Reflection.BindingFlags]'Instance,NonPublic'
    )
    if ($null -ne $prop) {
        $prop.SetValue($Control, $true, $null)
    }
}

function Show-PsmdKeyConfigDialog {
    param(
        [System.Windows.Forms.Form]$Owner,
        [System.Collections.IDictionary]$Config
    )

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Configuració de Teclat (Comandament 1)"
    $dlg.Size = New-Object System.Drawing.Size(420, 480)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(24, 28, 36)
    $dlg.ForeColor = [System.Drawing.Color]::FromArgb(230, 236, 244)
    $dlg.KeyPreview = $true

    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Text = "Fes clic a un botó i prem la tecla desitjada:"
    $lblInfo.Location = New-Object System.Drawing.Point(16, 12)
    $lblInfo.Size = New-Object System.Drawing.Size(380, 22)
    $dlg.Controls.Add($lblInfo)

    $script:waitingBtnName = $null
    $script:waitingButtonCtrl = $null
    $tempMap = @{}
    foreach ($k in $Config.KeyMap.Keys) { $tempMap[$k] = $Config.KeyMap[$k] }

    $orderedBtns = @('Up','Down','Left','Right','A','B','C','Start','X','Y','Z','Mode')
    $btnLabels = @{
        'Up'='Amunt (Up)'; 'Down'='Avall (Down)'; 'Left'='Esquerra (Left)'; 'Right'='Dreta (Right)';
        'A'='Botó A'; 'B'='Botó B'; 'C'='Botó C'; 'Start'='Start';
        'X'='Botó X (6-btn)'; 'Y'='Botó Y (6-btn)'; 'Z'='Botó Z (6-btn)'; 'Mode'='Mode (6-btn)'
    }

    $y = 42
    $btnCtrls = @{}
    foreach ($bName in $orderedBtns) {
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = $btnLabels[$bName]
        $lbl.Location = New-Object System.Drawing.Point(20, ($y + 5))
        $lbl.Size = New-Object System.Drawing.Size(160, 20)
        $dlg.Controls.Add($lbl)

        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = $tempMap[$bName]
        $btn.Tag = $bName
        $btn.Location = New-Object System.Drawing.Point(195, $y)
        $btn.Size = New-Object System.Drawing.Size(185, 26)
        $btn.FlatStyle = 'Flat'
        $btn.BackColor = [System.Drawing.Color]::FromArgb(40, 46, 58)
        $btn.ForeColor = [System.Drawing.Color]::FromArgb(0, 229, 255)
        $btn.Add_Click({
            param($s, $e)
            if ($null -ne $script:waitingButtonCtrl) {
                $script:waitingButtonCtrl.Text = $tempMap[$script:waitingBtnName]
                $script:waitingButtonCtrl.BackColor = [System.Drawing.Color]::FromArgb(40, 46, 58)
            }
            $script:waitingBtnName = [string]$s.Tag
            $script:waitingButtonCtrl = $s
            $s.Text = "< Prem una tecla... >"
            $s.BackColor = [System.Drawing.Color]::FromArgb(0, 95, 130)
        })
        $dlg.Controls.Add($btn)
        $btnCtrls[$bName] = $btn
        $y += 30
    }

    $dlg.Add_KeyDown({
        param($s, $e)
        if ($null -ne $script:waitingBtnName) {
            $keyStr = $e.KeyCode.ToString()
            $tempMap[$script:waitingBtnName] = $keyStr
            $script:waitingButtonCtrl.Text = $keyStr
            $script:waitingButtonCtrl.BackColor = [System.Drawing.Color]::FromArgb(40, 46, 58)
            $script:waitingBtnName = $null
            $script:waitingButtonCtrl = $null
            $e.Handled = $true
            $e.SuppressKeyPress = $true
        }
    })

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text = "Desar"
    $btnSave.Location = New-Object System.Drawing.Point(195, 405)
    $btnSave.Size = New-Object System.Drawing.Size(90, 30)
    $btnSave.FlatStyle = 'Flat'
    $btnSave.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
    $btnSave.ForeColor = [System.Drawing.Color]::White
    $btnSave.Add_Click({
        foreach ($k in $tempMap.Keys) { $Config.KeyMap[$k] = $tempMap[$k] }
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $dlg.Close()
    })
    $dlg.Controls.Add($btnSave)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = "Cancel·lar"
    $btnCancel.Location = New-Object System.Drawing.Point(290, 405)
    $btnCancel.Size = New-Object System.Drawing.Size(90, 30)
    $btnCancel.FlatStyle = 'Flat'
    $btnCancel.BackColor = [System.Drawing.Color]::FromArgb(52, 58, 70)
    $btnCancel.ForeColor = [System.Drawing.Color]::White
    $btnCancel.Add_Click({
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $dlg.Close()
    })
    $dlg.Controls.Add($btnCancel)

    return $dlg.ShowDialog($Owner)
}

function Show-PsmdVolumeDialog {
    param(
        [System.Windows.Forms.Form]$Owner,
        [Psmd.Core.MegaDriveSystem]$System,
        [System.Collections.IDictionary]$Config
    )

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Opcions d'Àudio"
    $dlg.Size = New-Object System.Drawing.Size(360, 195)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(24, 28, 36)
    $dlg.ForeColor = [System.Drawing.Color]::FromArgb(230, 236, 244)

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "Volum Mestre: $($Config.MasterVolume)%"
    $lbl.Location = New-Object System.Drawing.Point(16, 18)
    $lbl.Size = New-Object System.Drawing.Size(310, 20)
    $dlg.Controls.Add($lbl)

    $track = New-Object System.Windows.Forms.TrackBar
    $track.Minimum = 0
    $track.Maximum = 150
    $track.TickFrequency = 10
    $track.Value = [Math]::Max(0, [Math]::Min(150, [int]$Config.MasterVolume))
    $track.Location = New-Object System.Drawing.Point(16, 44)
    $track.Size = New-Object System.Drawing.Size(315, 45)
    $track.Add_ValueChanged({
        $v = $track.Value
        $lbl.Text = "Volum Mestre: $v%"
        $Config.MasterVolume = $v
        $System.Audio.MasterVolume = [float]($v / 100.0)
    })
    $dlg.Controls.Add($track)

    $chkMute = New-Object System.Windows.Forms.CheckBox
    $chkMute.Text = "Silenciar sortida d'àudio (Mute)"
    $chkMute.Checked = $System.Audio.Muted
    $chkMute.Location = New-Object System.Drawing.Point(20, 96)
    $chkMute.Size = New-Object System.Drawing.Size(215, 24)
    $chkMute.Add_CheckedChanged({
        $System.Audio.Muted = $chkMute.Checked
        $Config.AudioMuted = $chkMute.Checked
        if ($chkMute.Checked) { $System.Audio.ResetPlayback() }
    })
    $dlg.Controls.Add($chkMute)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = "Desar i Tancar"
    $btnOk.Location = New-Object System.Drawing.Point(225, 114)
    $btnOk.Size = New-Object System.Drawing.Size(110, 28)
    $btnOk.FlatStyle = 'Flat'
    $btnOk.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
    $btnOk.ForeColor = [System.Drawing.Color]::White
    $btnOk.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($btnOk)

    [void]$dlg.ShowDialog($Owner)
}
