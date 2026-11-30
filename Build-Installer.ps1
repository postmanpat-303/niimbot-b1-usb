$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $null = New-Item -ItemType Directory -Force dist
    cargo build --locked --release --features bluetooth --bin b1-ble
    if ($LASTEXITCODE -ne 0) { throw 'Bluetooth helper compilation failed.' }
    & $compiler /nologo /target:winexe /platform:anycpu /reference:System.Windows.Forms.dll /reference:Microsoft.CSharp.dll /out:dist/NIIMBOT-B1-USB-0.1.0-rc3-Setup.exe /resource:B1-Setup.ps1,B1-Setup.ps1 /resource:Print-B1.ps1,Print-B1.ps1 /resource:README.md,README.md /resource:b1_ipp.py,b1_ipp.py /resource:pwg_to_b1.py,pwg_to_b1.py /resource:target/release/b1-ble.exe,b1-ble.exe Installer.cs
    if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed.' }
    $check = Start-Process -FilePath (Join-Path $PWD 'dist\NIIMBOT-B1-USB-0.1.0-rc3-Setup.exe') -ArgumentList '--verify' -WindowStyle Hidden -Wait -PassThru
    if ($check.ExitCode -ne 0) { throw 'Installer resource verification failed.' }
} finally { Pop-Location }
