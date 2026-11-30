[CmdletBinding(DefaultParameterSetName='Demo')]
param(
    [Parameter(Mandatory, ParameterSetName='Image')]
    [string]$ImagePath,
    [Parameter(ParameterSetName='Demo')]
    [switch]$Demo,
    [ValidatePattern('^COM[1-9][0-9]*$')]
    [string]$PortName = 'COM8',
    [ValidateRange(1, 5)]
    [int]$Density = 3,
    [ValidateRange(1, 2)]
    [int]$Jobs = 1,
    [string]$PreviewPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-Label {
    $canvas = [Drawing.Bitmap]::new(384, 240)
    $graphics = [Drawing.Graphics]::FromImage($canvas)
    $font = [Drawing.Font]::new('Arial', 28, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    try {
        $graphics.Clear([Drawing.Color]::White)
        if ($ImagePath) {
            $source = [Drawing.Image]::FromFile((Resolve-Path -LiteralPath $ImagePath).ProviderPath)
            try {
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
        if (($row[2] + $row[3] + $row[4]) -eq 0) {
            $rows.Add([byte[]]@(0x84, $row[0], $row[1], 1))
        } else {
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
        if ($reply -eq 0xD3 -or ($Connect -and $reply -eq 0xF4)) { continue }
        throw ('Command {0:X2} returned {1:X2} [{2}]' -f $Command,$reply,[BitConverter]::ToString($payload))
    }
    throw ('Too many status frames before reply {0:X2}.' -f $Expected)
}

function Write-B1Label($Rows) {
    $started = $false
    $endSent = $false
    try {
        $reply = Send-B1 0xC1 @(1) 0xC2 -Connect
        if ($reply.Length -ne 1 -or $reply[0] -ne 3) { throw 'Expected a B1 v3 connection.' }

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

$port = [IO.Ports.SerialPort]::new($PortName,115200,'None',8,'One')
$port.ReadTimeout = 10000
$port.WriteTimeout = 2000
try {
    $port.Open()
    Start-Sleep -Milliseconds 250
    $port.DiscardInBuffer()
    for ($job = 1; $job -le $Jobs; $job++) {
        Write-B1Label $rows
        Write-Output "B1 confirmed label $job of $Jobs."
    }
} finally { $port.Dispose() }
