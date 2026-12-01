param([switch]$SmokeTest, [string]$AppVersion)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

function Get-B1Ports {
    $active = [IO.Ports.SerialPort]::GetPortNames()
    $usb = 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB\VID_3513&PID_0002&MI_00'
    if (!(Test-Path -LiteralPath $usb)) { return }
    foreach ($device in Get-ChildItem -LiteralPath $usb) {
        $parameters = Join-Path $device.PSPath 'Device Parameters'
        $port = Get-ItemPropertyValue -LiteralPath $parameters -Name PortName -ErrorAction SilentlyContinue
        if ($port -in $active) { $port }
    }
}

$form = [Windows.Forms.Form]::new()
$form.Text = if ($AppVersion) { "NIIMBOT B1 USB | v$AppVersion" } else { 'NIIMBOT B1 USB' }
$form.ClientSize = [Drawing.Size]::new(560, 400)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.Font = [Drawing.Font]::new('Segoe UI', 10)
$form.BackColor = [Drawing.Color]::FromArgb(246, 248, 251)
if ($PSScriptRoot) {
    $iconPath = Join-Path $PSScriptRoot 'printer.ico'
    if (Test-Path -LiteralPath $iconPath) { $form.Icon = [Drawing.Icon]::new($iconPath) }
}

function Add-Control($control, $text, $x, $y, $width, $height) {
    $control.Text = $text
    $control.SetBounds($x, $y, $width, $height)
    $form.Controls.Add($control)
    return $control
}

$title = Add-Control ([Windows.Forms.Label]::new()) 'NIIMBOT B1 USB' 24 18 420 36
$title.Font = [Drawing.Font]::new('Segoe UI', 20, [Drawing.FontStyle]::Bold)
$connectionArt = Add-Control ([Windows.Forms.PictureBox]::new()) '' 484 6 46 46
$connectionArt.SizeMode = 'Zoom'
$connectionArt.AccessibleName = 'Connection type icon'
$connectionFile = Join-Path $PSScriptRoot 'connection.txt'
$bridge = Join-Path $PSScriptRoot 'b1-ble.exe'
$null = Add-Control ([Windows.Forms.Label]::new()) 'Connection' 24 72 110 24
$transport = Add-Control ([Windows.Forms.ComboBox]::new()) '' 138 69 271 32
$transport.DropDownStyle = 'DropDownList'
$transport.Items.AddRange(@('USB','Bluetooth'))
$saved = if (Test-Path -LiteralPath $connectionFile) { [IO.File]::ReadAllText($connectionFile).Trim() } else { 'usb' }
$transport.SelectedIndex = if ($saved -match '^[0-9]{1,15}/[01]$') { 1 } else { 0 }

function Update-ConnectionArt {
    $previous = $connectionArt.Image
    $connectionArt.Image = $null
    if ($previous) { $previous.Dispose() }
    if (!$PSScriptRoot) { return }
    $name = if ($transport.SelectedIndex -eq 1) { 'bluetooth.png' } else { 'usb.png' }
    $path = Join-Path $PSScriptRoot $name
    if (Test-Path -LiteralPath $path) {
        $image = [Drawing.Image]::FromFile($path)
        try { $connectionArt.Image = [Drawing.Bitmap]::new($image) }
        finally { $image.Dispose() }
    }
}
$null = Add-Control ([Windows.Forms.Label]::new()) 'Printer' 24 118 110 24
$ports = Add-Control ([Windows.Forms.ComboBox]::new()) '' 138 115 271 32
$ports.DropDownStyle = 'DropDownList'
$refresh = Add-Control ([Windows.Forms.Button]::new()) 'Find B1' 421 114 112 32
$null = Add-Control ([Windows.Forms.Label]::new()) 'Label stock' 24 163 110 24
$stock = Add-Control ([Windows.Forms.ComboBox]::new()) '' 138 159 395 32
$stock.DropDownStyle = 'DropDownList'
$null = $stock.Items.Add('50 x 30 mm gap labels')
$stock.SelectedIndex = 0

$test = Add-Control ([Windows.Forms.Button]::new()) 'Print test label' 24 209 166 38
$print = Add-Control ([Windows.Forms.Button]::new()) 'Choose image and print' 202 209 202 38
$register = Add-Control ([Windows.Forms.Button]::new()) 'Add to Windows print dialogs' 24 259 240 36
$save = Add-Control ([Windows.Forms.Button]::new()) 'Use for Windows printing' 276 259 257 36
$launcher = Join-Path $PSScriptRoot 'NIIMBOT-B1-USB.exe'
$register.Enabled = Test-Path -LiteralPath $launcher
$register.Add_Click({ Start-Process -FilePath $launcher -ArgumentList '--register' })
$status = Add-Control ([Windows.Forms.Label]::new()) '' 24 316 508 70
$script:worker = $null
$script:pending = $null

function Refresh-Ports {
    $previous = $ports.SelectedItem
    $ports.Items.Clear()
    if ($transport.SelectedIndex -eq 1) {
        $status.Text = 'Scanning for a powered-on B1 over Bluetooth...'
        $form.Refresh()
        try {
            $info = [Diagnostics.ProcessStartInfo]::new($bridge, 'scan')
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            $scan = [Diagnostics.Process]::Start($info)
            try {
                $output = $scan.StandardOutput.ReadToEndAsync()
                $errors = $scan.StandardError.ReadToEndAsync()
                if (!$scan.WaitForExit(10000)) { $scan.Kill(); throw 'Bluetooth scanning timed out.' }
                if ($scan.ExitCode -ne 0) { throw $errors.Result.Trim() }
                foreach ($line in ($output.Result -split "\r?\n")) {
                    if ($line -match '^([0-9]{1,15}/[01])\t(.+)$') {
                        $null = $ports.Items.Add("$($Matches[2]) [$($Matches[1])]")
                    }
                }
            } finally { $scan.Dispose() }
        } catch {
            $status.Text = "Bluetooth scan failed. $($_.Exception.Message)"
            return
        }
    } else {
        foreach ($port in @(Get-B1Ports | Sort-Object -Unique)) {
            $null = $ports.Items.Add($port)
        }
    }
    if ($previous -and $ports.Items.Contains($previous)) {
        $ports.SelectedItem = $previous
    } elseif ($ports.Items.Count -eq 1) {
        $ports.SelectedIndex = 0
    }
    $status.Text = if ($ports.Items.Count -eq 0) {
        if ($transport.SelectedIndex -eq 1) {
            'Turn on the B1 and Windows Bluetooth, then click Find B1.'
        } else { 'Plug in and turn on the B1, then click Find B1.' }
    } elseif ($ports.Items.Count -gt 1 -and $ports.SelectedIndex -lt 0) {
        'More than one B1 was found. Choose its port.'
    } else {
        'B1 detected. Load the selected stock and print a test label.'
    }
}

function Update-Buttons {
    $available = !$script:worker -and $ports.SelectedIndex -ge 0
    $test.Enabled = $available
    $print.Enabled = $available
    $refresh.Enabled = !$script:worker
    $ports.Enabled = !$script:worker
    $transport.Enabled = !$script:worker
    $save.Enabled = !$script:worker -and ($transport.SelectedIndex -eq 0 -or $available)
}

function Get-BluetoothId {
    if ($ports.SelectedItem -match '\[([0-9]{1,15}/[01])\]$') { return $Matches[1] }
    throw 'Scan for and select a Bluetooth B1 first.'
}

function Save-B1Connection([string]$Path, [string]$Selection) {
    $tempPath = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    $backupPath = "$tempPath.bak"
    try {
        [IO.File]::WriteAllText($tempPath, $Selection, [Text.Encoding]::ASCII)
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($tempPath, $Path, $backupPath)
        } else {
            [IO.File]::Move($tempPath, $Path)
        }
    } finally {
        [IO.File]::Delete($tempPath)
        [IO.File]::Delete($backupPath)
    }
}

function Start-Print([string]$imagePath) {
    $backend = Join-Path $PSScriptRoot 'Print-B1.ps1'
    $script:worker = [PowerShell]::Create()
    try {
        $null = $script:worker.AddCommand($backend)
        if ($transport.SelectedIndex -eq 1) {
            $null = $script:worker.AddParameter('BluetoothId', (Get-BluetoothId))
        } else {
            $null = $script:worker.AddParameter('PortName', $ports.SelectedItem)
        }
        if ($imagePath) {
            $null = $script:worker.AddParameter('ImagePath', $imagePath)
        } else {
            $null = $script:worker.AddParameter('Demo')
        }
        $script:pending = $script:worker.BeginInvoke()
        $status.Text = 'Sending one label. Wait for the printer to finish.'
        Update-Buttons
        $timer.Start()
    } catch {
        $status.Text = $_.Exception.Message
        $script:worker.Dispose()
        $script:worker = $null
        Update-Buttons
    }
}

$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 200
$timer.Add_Tick({
    if (!$script:pending -or !$script:pending.IsCompleted) { return }
    $timer.Stop()
    try {
        $null = $script:worker.EndInvoke($script:pending)
        if ($script:worker.HadErrors) { throw $script:worker.Streams.Error[0] }
        $status.Text = 'The printer confirmed one label completed.'
    } catch {
        $reason = $_.Exception.GetBaseException().Message
        $status.Text = if ($reason -match 'access.*denied|in use') {
            'Could not open the port. Close any printer app using it, then retry.'
        } else { "Print could not be confirmed. $reason" }
    } finally {
        $script:worker.Dispose()
        $script:worker = $null
        $script:pending = $null
        Update-Buttons
    }
})

$refresh.Add_Click({ Refresh-Ports; Update-Buttons })
$transport.Add_SelectedIndexChanged({
    Update-ConnectionArt
    $ports.Items.Clear()
    $status.Text = 'Click Find B1 to scan using the selected connection.'
    Update-Buttons
})
$save.Add_Click({
    try {
        $selected = if ($transport.SelectedIndex -eq 1) { Get-BluetoothId } else { 'usb' }
        Save-B1Connection $connectionFile $selected
        $status.Text = "Windows print jobs will use $($transport.SelectedItem)."
    } catch { $status.Text = $_.Exception.Message }
})
$ports.Add_SelectedIndexChanged({ Update-Buttons })
$test.Add_Click({ Start-Print })
$print.Add_Click({
    $dialog = [Windows.Forms.OpenFileDialog]::new()
    $dialog.Title = 'Choose a label image to print'
    $dialog.Filter = 'Label images (*.png;*.bmp;*.jpg)|*.png;*.bmp;*.jpg;*.jpeg'
    try {
        if ($dialog.ShowDialog($form) -eq 'OK') { Start-Print $dialog.FileName }
    } finally { $dialog.Dispose() }
})
$form.Add_FormClosing({
    param($sender, $eventArgs)
    if ($script:worker) {
        $eventArgs.Cancel = $true
        $status.Text = 'Wait for the current label before closing.'
    }
})

try {
    Update-ConnectionArt
    Refresh-Ports
    Update-Buttons
    if ($SmokeTest) {
        Write-Output "$($form.Text). Detected ports: $($ports.Items -join ', ')"
    } else {
        $null = $form.ShowDialog()
    }
} finally {
    $timer.Dispose()
    if ($connectionArt.Image) { $connectionArt.Image.Dispose() }
    $form.Dispose()
}
