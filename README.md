# NIIMBOT B1 standalone driver

## Direct USB serial printing on Windows

Open Windows PowerShell in this folder, with the B1 connected over USB and a 50 � 30 mm gap roll loaded. The demo prints a text label with a Code 39 barcode for the digit 1. Two jobs exercise the command acknowledgements back to back.

```powershell
& .\Print-B1.ps1 -Demo -PortName COM8 -Jobs 2
& .\Print-B1.ps1 -ImagePath .\my-label.png -PortName COM8
& .\Print-B1.ps1 -ImagePath .\my-label.png -PreviewPath .\preview.png
```

Use the port shown under **Ports (COM & LPT)** in Device Manager if it differs from COM8. Close other software using the port. The script uses a 384 � 240 monochrome raster on the 203 dpi B1. It fits images proportionally inside the printable area, with an eight-dot margin on each side. Preview mode skips the printer connection. This version targets one label per job and accepts Windows System.Drawing images such as PNG and BMP.

The original PowerShell square test printed successfully on COM8 with the B1 v3 serial protocol. This reusable script uses that protocol and handles interleaved row acknowledgements and delayed end-of-job replies. The USB serial path uses the built-in Windows serial driver.

## Windows printer-driver raster encoder

The dependency-free Rust encoder accepts a packed monochrome bitmap and writes the raster blocks and observed trailer to any Rust writer. Run `cargo test --offline` to check the encoder. It covers the Windows printer-driver stream, distinct from the USB serial protocol used by the PowerShell script.

## What the Windows driver emits

Ghidra analysis used the x64 `NIIMB1UNI.dll` from Niimbot installer 3.0.2.1. The DLL SHA-256 is `7DE2B2C73E1D428083C899041F7C1A0CC496FE1ECF244998C95D060D8B0A31F6`.

| Evidence | Behavior |
|---|---|
| B1 GPD | The default 203 dpi profile declares a 400 � 240-dot page and a job start sequence of `1B 40`. |
| `ImageProcessing` at RVA `0xA7C0` | Transforms and thresholds an 8-bit raster, packs pixels MSB first, and sends the output through the Unidrv callback. |
| Block writer at RVA `0xB2D0` | Emits `1D 76 30 00`, then two little-endian 16-bit integers for bytes per row and row count, then packed row data. Blocks contain up to 24 actual rows. |
| Job trailer | Emits `03 65 6E 64 0D 0A` after the final block. |

Two additional prefixes depend on driver settings. Their meaning and the values used by a stock B1 job still need confirmation. The encoder takes the final raster in feed order and leaves rotation, thresholding, and device settings to the caller.

## From encoder to system printer

Capture a known 50 � 30 mm USB job on an actual B1 to confirm initialization, optional prefixes, data, and feed behavior before sending the generated stream. The installer contains a USBPRINT match. Its GPD also declares SERIAL, so the physical transport must be established on the connected printer before choosing a USB implementation.

For Bluetooth, use the separate B1 job protocol already used by Label-IT. Share media handling and raster preparation across transports. To expose the printer to arbitrary applications on Windows, macOS, and Linux, prototype a local IPP printer service and verify installation, raster negotiation, and job status with each OS's native print system.

The PowerShell backend is for Windows. macOS and Linux transports, Bluetooth integration in this package, and system printer registration remain separate work.
