# NIIMBOT B1 standalone driver

## Windows setup app

For Bluetooth setup, run the installer without a USB cable. Turn on the B1 and Windows Bluetooth. In the setup app, select **Bluetooth**, click **Find B1**, select the printer, and print a test label. Click **Use for Windows printing** to save that printer for the existing **NIIMBOT B1** print queue. Use **Add to Windows print dialogs** if the queue has not yet been registered. To switch back, choose **USB** and click **Use for Windows printing**.

The Bluetooth connection uses the Windows GATT transport from Label-IT and reconnects for each job. Close other apps connected to the B1 before testing. Bluetooth is being tested on the standard 203 dpi B1 with 50 � 30 mm gap stock.

Run the Windows installer and open **NIIMBOT B1 USB** from the Start menu. Connect the powered-on printer over USB and click **Refresh** if needed. If multiple B1 printers are connected, choose the port from the list. Load **50 x 30 mm gap labels**, then choose **Print test label** or **Choose image and print**. Remove the app from Windows **Installed apps**.

The installer requires Python 3.8 or newer and includes the local IPP service. If a manually started B1 IPP server is running, stop it before installing. Approve the Windows administrator prompt to register the printer, or select **Add to Windows print dialogs** later. The background service starts at Windows sign-in and finds the COM port when a job arrives. Connect exactly one standard B1 over USB for system printing.

Run `Build-Installer.ps1` from Windows PowerShell to build and check the unsigned installer. The source app can be checked without printing with `powershell -NoProfile -STA -File .\B1-Setup.ps1 -SmokeTest`.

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

The experimental system-print path starts with `pwg_to_b1.py`, which converts a single 203 dpi, 50 � 30 mm PWG sGray page into a B1-sized bitmap. It crops the across-feed edges to the 384-dot printhead and preserves the remaining pixels at native size. Use this to test captured raster output before registering an IPP queue.

```powershell
python .\pwg_to_b1.py .\capture.pwg .\label.bmp
& .\Print-B1.ps1 -ImagePath .\label.bmp -ExactRaster -PreviewPath .\preview.png
& .\Print-B1.ps1 -ImagePath .\label.bmp -ExactRaster -PortName COM8
```

## Experimental Windows print queue

The loopback IPP service requires Python 3 and the USB print backend in this folder. Use a regular Windows PowerShell window that can open the printer's COM port. Close any application holding that port.

```powershell
python .\b1_ipp.py --usb-port COM8
```

Keep that window open. From a second Windows PowerShell window, register the queue:

```powershell
Add-Printer -Name 'NIIMBOT B1' -IppURL 'ipp://127.0.0.1:8631/ipp/print'
Get-Printer -Name 'NIIMBOT B1'
```

In the app's print dialog, select **NIIMBOT B1**, the 50 � 30 mm media size, and one copy. The prototype accepts one monochrome PWG Raster page at 203 dpi per job. It binds only to localhost. To exercise the queue without using paper, start the service with `--preview-dir .\previews` and check for a completed BMP there.

The manual IPP setup printed successfully from a Windows application's print dialog. The installer candidate still needs a clean installation and physical print test.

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
