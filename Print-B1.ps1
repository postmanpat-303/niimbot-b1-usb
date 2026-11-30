[CmdletBinding(DefaultParameterSetName='Demo')]
param(
    [Parameter(Mandatory, ParameterSetName='Image')]
    [string]$ImagePath,
    [Parameter(ParameterSetName='Image')]
    [switch]$ExactRaster,
    [Parameter(ParameterSetName='Demo')]
    [switch]$Demo,
    [ValidatePattern('^COM[1-9][0-9]*$')]
    [string]$PortName = 'COM8',
    [switch]$AutoPort,
    [ValidatePattern('^[0-9]{1,15}/[01]$')]
    [string]$BluetoothId,
    [ValidateRange(1, 5)]
    [int]$Density = 3,
    [ValidateRange(1, 2)]
    [int]$Jobs = 1,
    [string]$PreviewPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

class B1BluetoothPort {
    hidden [Diagnostics.Process]$Process
    hidden [Collections.Generic.Queue[byte]]$Bytes = [Collections.Generic.Queue[byte]]::new()
    hidden [System.Threading.Tasks.Task[string]]$Errors
    [int]$ReadTimeout = 10000

    B1BluetoothPort([string]$Path, [string]$Id) {
        $start = [Diagnostics.ProcessStartInfo]::new($Path, "connect $Id")
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $this.Process = [Diagnostics.Process]::Start($start)
        $this.Errors = $this.Process.StandardError.ReadToEndAsync()
    }

    hidden [string] ReadLine([int]$Timeout) {
        $pending = $this.Process.StandardOutput.ReadLineAsync()
        if (!$pending.Wait($Timeout)) { throw 'Timed out waiting for Windows Bluetooth.' }
        if ($null -eq $pending.Result) {
            if ($this.Errors.Wait(500) -and $this.Errors.Result.Trim()) {
                throw $this.Errors.Result.Trim()
            }
            throw 'The Windows Bluetooth connection closed.'
        }
        return $pending.Result
    }

    [void] Open() {
        if ($this.ReadLine(35000) -ne 'OK') { throw 'Could not open the Bluetooth print channel.' }
    }

    [void] Write([byte[]]$Frame, [int]$Offset, [int]$Length) {
        $hex = [BitConverter]::ToString($Frame, $Offset, $Length).Replace('-', '')
        $this.Process.StandardInput.WriteLine("W $hex")
        if ($this.ReadLine($this.ReadTimeout) -ne 'OK') { throw 'Bluetooth write failed.' }
    }

    [int] ReadByte() {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while ($this.Bytes.Count -eq 0) {
            $remaining = $this.ReadTimeout - [int]$timer.ElapsedMilliseconds
            if ($remaining -le 0) { throw 'The B1 did not reply over Bluetooth.' }
            $this.Process.StandardInput.WriteLine('R')
            $response = $this.ReadLine($remaining)
            for ($i = 0; $i -lt $response.Length; $i += 2) {
                $this.Bytes.Enqueue([Convert]::ToByte($response.Substring($i, 2), 16))
            }
            if ($this.Bytes.Count -eq 0) { Start-Sleep -Milliseconds 25 }
        }
        return $this.Bytes.Dequeue()
    }

    [void] Dispose() {
        try {
            if (!$this.Process.HasExited) {
                try { $this.Process.StandardInput.WriteLine('Q') } catch {}
                if (!$this.Process.WaitForExit(500)) { $this.Process.Kill() }
            }
        } finally { $this.Process.Dispose() }
    }
}

function New-Label {
    $canvas = [Drawing.Bitmap]::new(384, 240)
    $graphics = [Drawing.Graphics]::FromImage($canvas)
    $font = [Drawing.Font]::new('Arial', 28, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    try {
        $graphics.Clear([Drawing.Color]::White)
        if ($ImagePath) {
            $source = [Drawing.Image]::FromFile((Resolve-Path -LiteralPath $ImagePath).ProviderPath)
            try {
                if ($ExactRaster) {
                    if ($source.Width -ne 384 -or $source.Height -ne 240) {
                        throw 'An exact B1 raster must be 384 x 240 dots.'
                    }
                    $pixels = [Drawing.Rectangle]::new(0, 0, 384, 240)
                    $graphics.DrawImage($source, $pixels, $pixels, [Drawing.GraphicsUnit]::Pixel)
                    return $canvas
                }
                # Fit inside the printable area, preserving aspect ratio and a white margin.
                $scale = [Math]::Min(368.0 / $source.Width, 224.0 / $source.Height)
                $width = [Math]::Max(1, [int][Math]::Floor($source.Width * $scale))
                $height = [Math]::Max(1, [int][Math]::Floor($source.Height * $scale))
                $x = [int][Math]::Floor((384 - $width) / 2)
                $y = [int][Math]::Floor((240 - $height) / 2)
                $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
                $graphics.DrawImage($source, $x, $y, $width, $height)
            } finally { $source.Dispose() }
        } else {
            $graphics.DrawString('B1 USB TEST', $font, [Drawing.Brushes]::Black, 107, 44)
            # Code 39 "*1*". Each symbol has nine alternating bars/spaces.
            $x = 115
            foreach ($pattern in @(0x094, 0x121, 0x094)) {
                for ($element = 0; $element -lt 9; $element++) {
                    $wide = ($pattern -band (1 -shl (8 - $element))) -ne 0
                    $width = if ($wide) { 12 } else { 4 }
                    if ($element % 2 -eq 0) {
                        $graphics.FillRectangle([Drawing.Brushes]::Black, $x, 93, $width, 62)
                    }
                    $x += $width
                }
                $x += 4
            }
            $graphics.DrawString('1', $font, [Drawing.Brushes]::Black, 182, 161)
        }
    } catch {
        $canvas.Dispose()
        throw
    } finally {
        $font.Dispose()
        $graphics.Dispose()
    }
    return $canvas
}

function New-Raster([Drawing.Bitmap]$Bitmap) {
    $rows = [Collections.Generic.List[byte[]]]::new()
    for ($y = 0; $y -lt 240; $y++) {
        $row = [byte[]]::new(54)
        $row[0] = $y -shr 8
        $row[1] = $y -band 255
        $row[5] = 1
        for ($x = 0; $x -lt 384; $x++) {
            $pixel = $Bitmap.GetPixel($x, $y)
            if ((299 * $pixel.R + 587 * $pixel.G + 114 * $pixel.B) -lt 128000) {
                $byte = $x -shr 3
                $row[6 + $byte] = $row[6 + $byte] -bor (128 -shr ($x -band 7))
                $row[2 + ($x -shr 7)]++
            }
        }
        $dots = [int]$row[2] + $row[3] + $row[4]
        if ($dots -eq 0) {
            $rows.Add([byte[]]@(0x84, $row[0], $row[1], 1))
        } else {
            if ($BluetoothId) {
                $row[2] = 0
                $row[3] = $dots -band 255
                $row[4] = $dots -shr 8
            }
            $rows.Add([byte[]](@(0x85) + $row))
        }
    }
    return ,$rows
}

function Send-B1 {
    param([byte]$Command, [byte[]]$Data, [int]$Expected = -1, [switch]$Connect)
    $checksum = $Command -bxor $Data.Length
    foreach ($value in $Data) { $checksum = $checksum -bxor $value }
    [byte[]]$frame = @(0x55,0x55,$Command,$Data.Length) + $Data + @($checksum,0xAA,0xAA)
    if ($Connect) { $frame = [byte[]](@(3) + $frame) }

    Start-Sleep -Milliseconds 10
    $port.Write($frame, 0, $frame.Length)
    if ($Expected -lt 0) { return }

    for ($attempt = 0; $attempt -lt 16; $attempt++) {
        if ($port.ReadByte() -ne 0x55 -or $port.ReadByte() -ne 0x55) {
            throw 'Unexpected B1 reply header.'
        }
        $reply = $port.ReadByte()
        $length = $port.ReadByte()
        $payload = [byte[]]::new($length)
        $check = $reply -bxor $length
        for ($i = 0; $i -lt $length; $i++) {
            $payload[$i] = $port.ReadByte()
            $check = $check -bxor $payload[$i]
        }
        if ($port.ReadByte() -ne $check -or $port.ReadByte() -ne 0xAA -or $port.ReadByte() -ne 0xAA) {
            throw 'Invalid checksum or trailer in B1 reply.'
        }
        if ($reply -eq $Expected) { return ,$payload }
        if ($reply -eq 0xD3 -or ($Connect -and $reply -eq 0xF4) -or
            ($BluetoothId -and $reply -in 0xC2, 0xB5, 0xD9)) { continue }
        throw ('Command {0:X2} returned {1:X2} [{2}]' -f $Command,$reply,[BitConverter]::ToString($payload))
    }
    throw ('Too many status frames before reply {0:X2}.' -f $Expected)
}

function Write-B1Label($Rows) {
    $started = $false
    $endSent = $false
    try {
        if ($BluetoothId) {
            Send-B1 0xC1 @(1) -Connect
            Start-Sleep -Milliseconds 200
            $port.ReadTimeout = 1500
            try {
                $status = Send-B1 0xA5 @(1) 0xB5
                $protocol = if ($status.Length -ge 13) { 100 * [int]$status[11] + $status[12] } else { 0 }
                if ($protocol -lt 204 -or $protocol -ge 300) {
                    throw 'The printer did not identify itself as using protocol v3.'
                }
                $model = Send-B1 0x40 @(8) 0x48
                if (!$model.Length -or $model[0] -ne 0x10 -or ($model.Length -gt 1 -and $model[1] -ne 0)) {
                    throw 'This Bluetooth printer is not the standard NIIMBOT B1.'
                }
                foreach ($id in @(11,13,10,7,3,12,9)) {
                    try { $null = Send-B1 0x40 @($id) (0x40 + $id) }
                    catch {
                        if ($_.Exception.Message -notmatch 'did not reply over Bluetooth') { throw }
                    }
                }
                try { $null = Send-B1 0xDC @(4) 0xD9 }
                catch {
                    if ($_.Exception.Message -notmatch 'did not reply over Bluetooth') { throw }
                }
            } finally { $port.ReadTimeout = 10000 }
        } else {
            $reply = Send-B1 0xC1 @(1) 0xC2 -Connect
            if ($reply.Length -ne 1 -or $reply[0] -ne 3) { throw 'Expected a B1 v3 connection.' }
        }

        $null = Send-B1 0x21 @($Density) 0x31
        $null = Send-B1 0x23 @(1) 0x33
        $started = $true
        $null = Send-B1 0x01 @(0,1,0,0,0,0,0) 0x02
        $reply = Send-B1 0x03 @(1) 0x04
        if ($reply[0] -ne 1) { throw 'B1 refused to start the label.' }
        $null = Send-B1 0x13 @(0,240,1,128,0,1) 0x14

        foreach ($row in $Rows) {
            Send-B1 $row[0] ($row[1..($row.Length - 1)])
        }

        $reply = Send-B1 0xE3 @(1) 0xE4
        if ($reply[0] -ne 1) { throw 'B1 refused to end the page.' }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            if ($timer.Elapsed.TotalSeconds -ge 15) { throw 'B1 did not confirm the label in time.' }
            Start-Sleep -Milliseconds 350
            $status = Send-B1 0xA3 @(1) 0xB3
            if ($status.Length -lt 4) { throw 'B1 print status was incomplete.' }
            if ($status.Length -eq 10 -and $status[6] -ne 0) {
                throw ('B1 reported print error {0:X2}.' -f $status[6])
            }
            $pages = ([int]$status[0] * 256) + $status[1]
        } until ($pages -ge 1)

        $endSent = $true
        $reply = Send-B1 0xF3 @(1) 0xF4
        if ($reply[0] -ne 1) { throw 'B1 did not confirm job closure.' }
    } finally {
        if ($started -and !$endSent) {
            try { $null = Send-B1 0xF3 @(1) 0xF4 }
            catch { Write-Warning $_.Exception.Message }
        }
    }
}

$label = New-Label
try {
    $rows = New-Raster $label
    if ($PreviewPath) {
        # Preview the actual thresholded bitmap sent to the printer.
        for ($y = 0; $y -lt 240; $y++) {
            $row = $rows[$y]
            for ($x = 0; $x -lt 384; $x++) {
                $black = $row[0] -eq 0x85 -and
                    ($row[7 + ($x -shr 3)] -band (128 -shr ($x -band 7))) -ne 0
                $color = if ($black) { [Drawing.Color]::Black } else { [Drawing.Color]::White }
                $label.SetPixel($x, $y, $color)
            }
        }
        $label.Save($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PreviewPath), [Drawing.Imaging.ImageFormat]::Png)
        Write-Output 'Saved the monochrome preview. No label sent.'
        return
    }
} finally { $label.Dispose() }

if ($AutoPort -and !$BluetoothId) {
    $active = [IO.Ports.SerialPort]::GetPortNames()
    $usb = 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB\VID_3513&PID_0002&MI_00'
    $detected = @(Get-ChildItem -LiteralPath $usb -ErrorAction SilentlyContinue | ForEach-Object {
        Get-ItemPropertyValue -LiteralPath (Join-Path $_.PSPath 'Device Parameters') -Name PortName -ErrorAction SilentlyContinue
    } | Where-Object { $_ -in $active } | Sort-Object -Unique)
    if ($detected.Count -ne 1) { throw 'Connect exactly one NIIMBOT B1 by USB for the Windows print queue.' }
    $PortName = $detected[0]
}
$port = if ($BluetoothId) {
    [B1BluetoothPort]::new((Join-Path $PSScriptRoot 'b1-ble.exe'), $BluetoothId)
} else {
    $serial = [IO.Ports.SerialPort]::new($PortName,115200,'None',8,'One')
    $serial.ReadTimeout = 10000
    $serial.WriteTimeout = 2000
    $serial
}
try {
    $port.Open()
    Start-Sleep -Milliseconds 250
    if (!$BluetoothId) { $port.DiscardInBuffer() }
    for ($job = 1; $job -le $Jobs; $job++) {
        Write-B1Label $rows
        Write-Output "B1 confirmed label $job of $Jobs."
    }
} finally { $port.Dispose() }
