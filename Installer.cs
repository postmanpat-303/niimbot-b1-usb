using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

static partial class Installer
{
    const string Name = "NIIMBOT B1 USB";
    const string Version = "0.1.0-rc6";
    const string RegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\NIIMBOT-B1-USB";
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string QueueName = "NIIMBOT B1";
    const string QueueMarker = "NIIMBOT B1 USB setup-managed queue";
    const string IppUri = "ipp://127.0.0.1:8631/ipp/print";
    const string MutexName = @"Local\NIIMBOT-B1-USB-IPP";
    static readonly string[] Assets = { "B1-Setup.ps1", "Print-B1.ps1", "README.md", "b1_ipp.py", "pwg_to_b1.py", "b1-ble.exe",
        "printer.ico", "printer.png", "usb.png", "bluetooth.png" };
    static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Name);
    static readonly string Shortcut = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), Name + ".lnk");
    static readonly string InstalledExe = Path.Combine(Folder, "NIIMBOT-B1-USB.exe");
    static readonly string PythonConfig = Path.Combine(Folder, "python-path.txt");
    static readonly string StopFile = Path.Combine(Folder, "stop-ipp");
    static readonly string ConnectionFile = Path.Combine(Folder, "connection.txt");
    static readonly string Shell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            string action = args.Length == 1 ? args[0] : "";
            if (action == "--verify")
            {
                foreach (string asset in Assets)
                    using (Stream stream = OpenAsset(asset))
                        if (stream.Length == 0) throw new IOException("Empty installer resource: " + asset);
                return 0;
            }
            if (action == "--launch")
            {
                StartBackground();
                Process.Start(new ProcessStartInfo(Shell, "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "
                    + Quote(Path.Combine(Folder, Assets[0])) + " -AppVersion " + Quote(Version)) {
                    UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Folder
                });
                return 0;
            }
            if (action == "--serve") return Serve();
            if (action == "--register")
            {
                StartBackground();
                if (!WaitForService()) throw new IOException("The local print service did not start. Stop any manually started B1 IPP server and try again.");
                if (ConfigureQueue(false))
                    MessageBox.Show("NIIMBOT B1 is available in Windows print dialogs.", Name);
                return 0;
            }
            if (action == "--uninstall")
            {
                if (Confirm("Remove the NIIMBOT B1 USB app?")) Uninstall();
                return 0;
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (var setup = CreateSetupWindow()) Application.Run(setup);
            return 0;
        }
        catch (Exception error)
        {
            if (args.Length != 1 || (args[0] != "--verify" && args[0] != "--serve"))
                MessageBox.Show(error.Message, Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static Stream OpenAsset(string name)
    {
        Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
        if (stream == null) throw new IOException("Missing installer resource: " + name);
        return stream;
    }

    static bool Confirm(string message)
    {
        return MessageBox.Show(message, Name, MessageBoxButtons.OKCancel, MessageBoxIcon.Information) == DialogResult.OK;
    }

    static string Quote(string value) { return "\"" + value + "\""; }

    static bool IsPython(string path)
    {
        if (!File.Exists(path)) return false;
        using (var probe = Process.Start(new ProcessStartInfo(path, "-I -c \"import sys; sys.exit(sys.version_info < (3, 8))\"") {
            UseShellExecute = false, CreateNoWindow = true
        }))
        {
            if (probe.WaitForExit(3000)) return probe.ExitCode == 0;
            probe.Kill();
            return false;
        }
    }

    static string FindPython()
    {
        if (File.Exists(PythonConfig))
        {
            string saved = File.ReadAllText(PythonConfig);
            if (IsPython(saved)) return saved;
        }
        foreach (string entry in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
        {
            string directory = entry.Trim().Trim('"');
            if (!Path.IsPathRooted(directory) || directory.IndexOf("WindowsApps", StringComparison.OrdinalIgnoreCase) >= 0)
                continue;
            string candidate = Path.Combine(directory, "python.exe");
            if (IsPython(candidate)) return candidate;
        }
        using (var dialog = new OpenFileDialog {
            Title = "Select a Python 3.8 or newer executable", Filter = "Python executable|python.exe", CheckFileExists = true
        })
        {
            if (dialog.ShowDialog() != DialogResult.OK) return null;
            if (!IsPython(dialog.FileName)) throw new InvalidOperationException("The selected file did not run as Python 3.8 or newer.");
            return dialog.FileName;
        }
    }

    static void StartBackground()
    {
        Process.Start(new ProcessStartInfo(InstalledExe, "--serve") { UseShellExecute = false });
    }

    static int Serve()
    {
        using (var gate = new Mutex(false, MutexName))
        {
            try { if (!gate.WaitOne(0)) return 0; }
            catch (AbandonedMutexException) { }
            try
            {
                if (File.Exists(StopFile)) return 0;
                string python = File.ReadAllText(PythonConfig);
                string command = "-B " + Quote(Path.Combine(Folder, "b1_ipp.py"))
                    + " --usb-port auto --stop-file " + Quote(StopFile) + " --connection-file " + Quote(ConnectionFile);
                using (var server = Process.Start(new ProcessStartInfo(python, command) {
                    UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Folder
                }))
                {
                    server.WaitForExit();
                    return server.ExitCode;
                }
            }
            finally { gate.ReleaseMutex(); }
        }
    }

    static bool ServiceReady()
    {
        try
        {
            var request = WebRequest.CreateHttp("http://127.0.0.1:8631/health");
            request.Proxy = null;
            request.Timeout = 500;
            using (var response = request.GetResponse())
            using (var reader = new StreamReader(response.GetResponseStream()))
                return reader.ReadLine() == "NIIMBOT B1 managed IPP";
        }
        catch (WebException) { return false; }
    }

    static bool WaitForService()
    {
        for (int attempt = 0; attempt < 20; attempt++)
        {
            if (ServiceReady()) return true;
            Thread.Sleep(150);
        }
        return false;
    }

    static bool ConfigureQueue(bool remove)
    {
        string prefix = "$ErrorActionPreference='Stop'; $p=Get-Printer -Name '" + QueueName
            + "' -ErrorAction SilentlyContinue; ";
        string operation = remove
            ? "if($p -and $p.Comment -eq '" + QueueMarker + "'){Remove-Printer -Name '" + QueueName + "'}"
            : "if(!$p){Add-Printer -Name '" + QueueName + "' -IppURL '" + IppUri
                + "'; Set-Printer -Name '" + QueueName + "' -Comment '" + QueueMarker + "'}"
                + "elseif($p.DriverName -ne 'Microsoft IPP Class Driver' -or $p.Comment -notin 'NIIMBOT B1 USB','" + QueueMarker
                + "'){throw 'A different printer already uses the NIIMBOT B1 name.'}";
        string body = "try {" + prefix + operation + "; exit 0} catch {Add-Type -AssemblyName System.Windows.Forms;"
            + "[void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'NIIMBOT B1 USB'); exit 1}";
        try
        {
            using (var elevated = Process.Start(new ProcessStartInfo(Shell, "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand "
                + Convert.ToBase64String(Encoding.Unicode.GetBytes(body))) {
                    UseShellExecute = true, Verb = "runas", WindowStyle = ProcessWindowStyle.Hidden
                }))
            {
                elevated.WaitForExit();
                return elevated.ExitCode == 0;
            }
        }
        catch (Win32Exception error)
        {
            MessageBox.Show(error.Message, Name);
            return false;
        }
    }

    static void StopBackground()
    {
        File.WriteAllText(StopFile, "");
        using (var gate = new Mutex(false, MutexName))
        {
            try
            {
                if (!gate.WaitOne(TimeSpan.FromSeconds(95)))
                    throw new IOException("The B1 print service is busy. Wait for the print job and try again.");
            }
            catch (AbandonedMutexException) { }
            gate.ReleaseMutex();
        }
    }

    static void Install(string python)
    {
        Directory.CreateDirectory(Folder);
        StopBackground();
        foreach (string asset in Assets)
            using (Stream input = OpenAsset(asset))
            using (Stream output = File.Create(Path.Combine(Folder, asset)))
                input.CopyTo(output);

        File.Copy(Application.ExecutablePath, InstalledExe, true);
        File.WriteAllText(PythonConfig, python);
        File.Delete(StopFile);
        using (RegistryKey run = Registry.CurrentUser.CreateSubKey(RunKey))
            run.SetValue(Name, Quote(InstalledExe) + " --serve");
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic shortcut = shell.CreateShortcut(Shortcut);
        shortcut.TargetPath = InstalledExe;
        shortcut.Arguments = "--launch";
        shortcut.WorkingDirectory = Folder;
        shortcut.IconLocation = InstalledExe + ",0";
        shortcut.Description = "Print labels to the NIIMBOT B1 over USB";
        shortcut.Save();

        using (RegistryKey key = Registry.CurrentUser.CreateSubKey(RegistryPath))
        {
            long installedBytes = new FileInfo(InstalledExe).Length + new FileInfo(PythonConfig).Length;
            foreach (string asset in Assets)
                installedBytes += new FileInfo(Path.Combine(Folder, asset)).Length;
            key.SetValue("DisplayName", Name);
            key.SetValue("DisplayVersion", Version);
            key.SetValue("DisplayIcon", InstalledExe);
            key.SetValue("EstimatedSize", checked((int)((installedBytes + 1023) / 1024)), RegistryValueKind.DWord);
            key.SetValue("InstallDate", DateTime.Now.ToString("yyyyMMdd", CultureInfo.InvariantCulture));
            key.SetValue("InstallLocation", Folder);
            key.SetValue("UninstallString", Quote(InstalledExe) + " --uninstall");
            key.SetValue("NoModify", 1, RegistryValueKind.DWord);
            key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        }
    }

    static void Uninstall()
    {
        if (Confirm("Remove the Windows printer queue created by this installer too?") && !ConfigureQueue(true)) return;
        using (RegistryKey run = Registry.CurrentUser.OpenSubKey(RunKey, true))
            if (run != null) run.DeleteValue(Name, false);
        StopBackground();
        foreach (string asset in Assets) File.Delete(Path.Combine(Folder, asset));
        File.Delete(PythonConfig);
        File.Delete(ConnectionFile);
        File.Delete(ConnectionFile + ".tmp");
        File.Delete(Shortcut);
        Registry.CurrentUser.DeleteSubKey(RegistryPath, false);

        // Delete the launcher after this process releases its executable.
        var start = new ProcessStartInfo(Shell) { UseShellExecute = false, CreateNoWindow = true };
        string command = "Wait-Process -Id " + Process.GetCurrentProcess().Id
            + " -ErrorAction SilentlyContinue; [IO.File]::Delete('" + InstalledExe.Replace("'", "''")
            + "'); [IO.File]::Delete('" + StopFile.Replace("'", "''")
            + "'); if(![IO.Directory]::EnumerateFileSystemEntries('" + Folder.Replace("'", "''")
            + "').GetEnumerator().MoveNext()){[IO.Directory]::Delete('" + Folder.Replace("'", "''") + "')}";
        start.Arguments = "-NoProfile -NonInteractive -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(command));
        Process.Start(start);
    }
}
