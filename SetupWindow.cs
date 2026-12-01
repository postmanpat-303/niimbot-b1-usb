using System;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

static partial class Installer
{
    static Form CreateSetupWindow()
    {
        var ink = Color.FromArgb(24, 37, 53);
        var accent = Color.FromArgb(0, 98, 109);
        var form = new Form {
            Text = Name + " Setup", ClientSize = new Size(680, 378),
            Font = new Font("Segoe UI", 10), BackColor = Color.White,
            FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false,
            MinimizeBox = false, StartPosition = FormStartPosition.CenterScreen,
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath)
        };

        var rail = new Panel { Dock = DockStyle.Left, Width = 224, BackColor = Color.FromArgb(19, 34, 50) };
        var artwork = new PictureBox { Location = new Point(24, 71), Size = new Size(176, 176), SizeMode = PictureBoxSizeMode.Zoom };
        using (var stream = OpenAsset("printer.png"))
        using (var image = Image.FromStream(stream))
            artwork.Image = new Bitmap(image);
        form.Disposed += delegate {
            artwork.Image.Dispose();
            form.Icon.Dispose();
        };
        rail.Controls.Add(artwork);
        rail.Controls.Add(new Label {
            Text = "WINDOWS SETUP", ForeColor = Color.FromArgb(105, 223, 224),
            Location = new Point(22, 267), Size = new Size(180, 22), TextAlign = ContentAlignment.MiddleCenter
        });
        rail.Controls.Add(new Label {
            Text = "v" + Version, ForeColor = Color.White,
            Location = new Point(22, 295), Size = new Size(180, 22), TextAlign = ContentAlignment.MiddleCenter
        });
        form.Controls.Add(rail);

        var heading = new Label {
            Text = "Set up your B1", Font = new Font("Segoe UI Semibold", 25), ForeColor = ink,
            Location = new Point(251, 28), Size = new Size(400, 56)
        };
        var description = new Label {
            Text = "Print labels over USB or Bluetooth from your Windows apps.",
            ForeColor = ink, Location = new Point(255, 91), Size = new Size(388, 52)
        };
        var addQueue = new CheckBox {
            Text = "Add NIIMBOT B1 to Windows print dialogs", Checked = true, ForeColor = ink,
            Location = new Point(255, 154), Size = new Size(394, 28)
        };
        var hint = new Label {
            Text = "Windows may ask for administrator approval. Setup uses Python 3.8 or later.",
            ForeColor = Color.FromArgb(72, 90, 109), Location = new Point(274, 190), Size = new Size(358, 45)
        };
        var status = new Label {
            ForeColor = ink, Location = new Point(255, 246), Size = new Size(388, 56)
        };
        var install = new Button {
            Text = "Install", FlatStyle = FlatStyle.Flat, BackColor = accent, ForeColor = Color.White,
            Location = new Point(505, 318), Size = new Size(144, 37)
        };
        install.FlatAppearance.BorderSize = 0;
        var close = new Button { Text = "Cancel", Location = new Point(397, 318), Size = new Size(96, 37) };
        close.Click += delegate { form.Close(); };
        form.Controls.AddRange(new Control[] { heading, description, addQueue, hint, status, install, close });
        form.AcceptButton = install;
        form.CancelButton = close;
        form.FormClosing += delegate(object sender, FormClosingEventArgs e) {
            if (!close.Enabled) e.Cancel = true;
        };

        install.Click += delegate {
            install.Enabled = false;
            close.Enabled = false;
            addQueue.Enabled = false;
            status.Text = "Checking Python and installing the app...";
            form.Refresh();
            bool succeeded = false;
            try {
                string python = FindPython();
                if (python == null) {
                    status.Text = "Select a Python 3.8 or newer installation to continue.";
                    return;
                }
                Install(python);
                succeeded = true;
                StartBackground();
                if (!WaitForService()) {
                    status.Text = "Installed. If a manual B1 server is running, stop it and reopen the app.";
                } else if (addQueue.Checked) {
                    status.Text = "Preparing the Windows printer queue...";
                    form.Refresh();
                    status.Text = ConfigureQueue(false)
                        ? "Ready. NIIMBOT B1 is available in Windows print dialogs."
                        : "Installed. You can add the Windows printer later from the app.";
                } else {
                    status.Text = "Installed. Open the app to choose USB or Bluetooth.";
                }
            } catch (Exception error) {
                status.Text = "Setup could not finish. " + error.GetBaseException().Message;
            } finally {
                close.Enabled = true;
                if (succeeded) {
                    close.Text = "Close";
                    install.Text = "Open app";
                    var open = new Button { Text = install.Text, Location = install.Location, Size = install.Size,
                        FlatStyle = FlatStyle.Flat, BackColor = accent, ForeColor = Color.White };
                    open.FlatAppearance.BorderSize = 0;
                    open.Click += delegate {
                        System.Diagnostics.Process.Start(InstalledExe, "--launch");
                        form.Close();
                    };
                    form.Controls.Remove(install);
                    install.Dispose();
                    form.Controls.Add(open);
                    form.AcceptButton = open;
                } else {
                    addQueue.Enabled = true;
                    install.Enabled = true;
                }
            }
        };
        return form;
    }
}
