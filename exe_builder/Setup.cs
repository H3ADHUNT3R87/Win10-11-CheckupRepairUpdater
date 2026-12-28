using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Win11 Checkup & Repair — Setup & Updater")]
[assembly: AssemblyDescription("Installiert oder aktualisiert die Windows 11 Checkup & Repair Suite direkt von GitHub")]
[assembly: AssemblyProduct("Windows 11 Checkup & Repair Suite")]
[assembly: AssemblyVersion("1.14.3.0")]
[assembly: AssemblyFileVersion("1.14.3.0")]

namespace Win11CheckupSetup
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new SetupForm(args));
        }
    }

    internal class RunningState
    {
        public bool WasRunning;
        public bool WasHiddenInTray;
        public string DetectedDir;
        public List<int> PowerShellPids = new List<int>();
    }

    internal class ReleaseInfo
    {
        public bool Ok;
        public string Tag = "";
        public string Version = "";
        public string DownloadUrl = "";
        public string AssetName = "";
        public string Error = "";
    }

    public class SetupForm : Form
    {
        private const string RepoSlug = "H3ADHUNT3R87/Win10-11-CheckupRepairUpdater";
        private const string LatestApiUrl = "https://api.github.com/repos/" + RepoSlug + "/releases/latest";
        private const string FallbackZipUrl = "https://github.com/" + RepoSlug + "/releases/latest/download/Win11-CheckupRepair_latest.zip";

        private static readonly string[] PreservedTopFolders = new string[] { "config", "Reports", "_update_backup" };
        private static readonly string[] PreservedExtensions = new string[] { ".zip", ".lnk" };

        private readonly string[] _args;
        private TextBox _txtDir;
        private Button _btnBrowse;
        private Label _lblDetected;
        private Label _lblRemote;
        private Label _lblRunning;
        private CheckBox _chkShortcut;
        private CheckBox _chkAutostart;
        private CheckBox _chkRestart;
        private ProgressBar _bar;
        private TextBox _txtLog;
        private Button _btnRun;
        private Button _btnClose;

        private RunningState _initialRunState;
        private ReleaseInfo _releaseInfo;
        private string _localVersion = "";
        private bool _isUpdateMode = false;
        private bool _busy = false;

        // Win32 for visible/hidden window detection
        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        public SetupForm(string[] args)
        {
            _args = args ?? new string[0];
            EnableTls12();
            BuildUi();
            this.Shown += delegate { BeginInitialScan(); };
        }

        private static void EnableTls12()
        {
            try
            {
                ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; // Tls12
            }
            catch
            {
                try { ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; } catch { }
            }
            try
            {
                ServicePointManager.SecurityProtocol |= (SecurityProtocolType)12288; // Tls13 (optional)
            }
            catch { }
        }

        private void BuildUi()
        {
            this.Text = "Win11 Checkup & Repair — Setup & Updater";
            this.Size = new Size(640, 510);
            this.MinimumSize = new Size(600, 480);
            this.StartPosition = FormStartPosition.CenterScreen;
            this.FormBorderStyle = FormBorderStyle.FixedDialog;
            this.MaximizeBox = false;
            this.BackColor = Color.FromArgb(11, 15, 20);
            this.ForeColor = Color.FromArgb(241, 245, 249);
            this.Font = new Font("Segoe UI", 9.5f, FontStyle.Regular);

            try
            {
                Icon exeIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                if (exeIcon != null) this.Icon = exeIcon;
            }
            catch { }

            Label lblTitle = new Label();
            lblTitle.Text = "Windows 11 Checkup & Repair Suite";
            lblTitle.Font = new Font("Segoe UI", 15f, FontStyle.Bold);
            lblTitle.ForeColor = Color.FromArgb(248, 250, 252);
            lblTitle.Location = new Point(22, 18);
            lblTitle.AutoSize = true;
            this.Controls.Add(lblTitle);

            Label lblSub = new Label();
            lblSub.Text = "Installieren oder Aktualisieren direkt von GitHub (" + RepoSlug + ")";
            lblSub.Font = new Font("Segoe UI", 9f, FontStyle.Regular);
            lblSub.ForeColor = Color.FromArgb(148, 163, 184);
            lblSub.Location = new Point(24, 48);
            lblSub.AutoSize = true;
            this.Controls.Add(lblSub);

            // Card: Status & Zielordner
            Panel card = new Panel();
            card.Location = new Point(22, 78);
            card.Size = new Size(580, 202);
            card.BackColor = Color.FromArgb(17, 24, 33);
            this.Controls.Add(card);

            _lblDetected = new Label();
            _lblDetected.Text = "Suche nach vorhandener Installation...";
            _lblDetected.ForeColor = Color.FromArgb(96, 165, 250);
            _lblDetected.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
            _lblDetected.Location = new Point(14, 12);
            _lblDetected.Size = new Size(550, 20);
            card.Controls.Add(_lblDetected);

            _lblRemote = new Label();
            _lblRemote.Text = "Neueste Version auf GitHub: wird abgefragt...";
            _lblRemote.ForeColor = Color.FromArgb(203, 213, 225);
            _lblRemote.Location = new Point(14, 34);
            _lblRemote.Size = new Size(550, 20);
            card.Controls.Add(_lblRemote);

            _lblRunning = new Label();
            _lblRunning.Text = "Programm-Status: wird geprüft...";
            _lblRunning.ForeColor = Color.FromArgb(148, 163, 184);
            _lblRunning.Location = new Point(14, 54);
            _lblRunning.Size = new Size(550, 20);
            card.Controls.Add(_lblRunning);

            Label lblDirTitle = new Label();
            lblDirTitle.Text = "Installations-Ordner:";
            lblDirTitle.ForeColor = Color.FromArgb(226, 232, 240);
            lblDirTitle.Location = new Point(14, 82);
            lblDirTitle.AutoSize = true;
            card.Controls.Add(lblDirTitle);

            _txtDir = new TextBox();
            _txtDir.Location = new Point(14, 104);
            _txtDir.Size = new Size(442, 26);
            _txtDir.BackColor = Color.FromArgb(11, 15, 20);
            _txtDir.ForeColor = Color.FromArgb(241, 245, 249);
            _txtDir.BorderStyle = BorderStyle.FixedSingle;
            _txtDir.TextChanged += delegate { RefreshTargetInfoOnly(); };
            card.Controls.Add(_txtDir);

            _btnBrowse = new Button();
            _btnBrowse.Text = "Ändern...";
            _btnBrowse.Location = new Point(464, 102);
            _btnBrowse.Size = new Size(100, 28);
            _btnBrowse.FlatStyle = FlatStyle.Flat;
            _btnBrowse.FlatAppearance.BorderColor = Color.FromArgb(51, 65, 85);
            _btnBrowse.BackColor = Color.FromArgb(30, 41, 59);
            _btnBrowse.ForeColor = Color.FromArgb(241, 245, 249);
            _btnBrowse.Click += delegate { BrowseFolder(); };
            card.Controls.Add(_btnBrowse);

            _chkShortcut = new CheckBox();
            _chkShortcut.Text = "Desktop-Verknüpfung erstellen";
            _chkShortcut.ForeColor = Color.FromArgb(226, 232, 240);
            _chkShortcut.Location = new Point(14, 138);
            _chkShortcut.Size = new Size(250, 22);
            _chkShortcut.Checked = true;
            card.Controls.Add(_chkShortcut);

            _chkAutostart = new CheckBox();
            _chkAutostart.Text = "Autostart minimiert im Tray einrichten";
            _chkAutostart.ForeColor = Color.FromArgb(226, 232, 240);
            _chkAutostart.Location = new Point(275, 138);
            _chkAutostart.Size = new Size(290, 22);
            _chkAutostart.Checked = false;
            card.Controls.Add(_chkAutostart);

            _chkRestart = new CheckBox();
            _chkRestart.Text = "Programm danach im vorherigen Zustand wieder starten";
            _chkRestart.ForeColor = Color.FromArgb(226, 232, 240);
            _chkRestart.Location = new Point(14, 166);
            _chkRestart.Size = new Size(540, 22);
            _chkRestart.Checked = true;
            card.Controls.Add(_chkRestart);

            _bar = new ProgressBar();
            _bar.Location = new Point(22, 290);
            _bar.Size = new Size(580, 14);
            _bar.Style = ProgressBarStyle.Continuous;
            _bar.Value = 0;
            this.Controls.Add(_bar);

            _txtLog = new TextBox();
            _txtLog.Location = new Point(22, 312);
            _txtLog.Size = new Size(580, 102);
            _txtLog.Multiline = true;
            _txtLog.ReadOnly = true;
            _txtLog.ScrollBars = ScrollBars.Vertical;
            _txtLog.BackColor = Color.FromArgb(11, 15, 20);
            _txtLog.ForeColor = Color.FromArgb(203, 213, 225);
            _txtLog.BorderStyle = BorderStyle.FixedSingle;
            _txtLog.Font = new Font("Consolas", 8.5f, FontStyle.Regular);
            this.Controls.Add(_txtLog);

            _btnRun = new Button();
            _btnRun.Text = "Installieren / Aktualisieren";
            _btnRun.Location = new Point(342, 426);
            _btnRun.Size = new Size(260, 34);
            _btnRun.FlatStyle = FlatStyle.Flat;
            _btnRun.FlatAppearance.BorderSize = 0;
            _btnRun.BackColor = Color.FromArgb(37, 99, 235);
            _btnRun.ForeColor = Color.White;
            _btnRun.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
            _btnRun.Enabled = false;
            _btnRun.Click += delegate { StartInstallOrUpdate(); };
            this.Controls.Add(_btnRun);

            _btnClose = new Button();
            _btnClose.Text = "Schließen";
            _btnClose.Location = new Point(222, 426);
            _btnClose.Size = new Size(110, 34);
            _btnClose.FlatStyle = FlatStyle.Flat;
            _btnClose.FlatAppearance.BorderColor = Color.FromArgb(51, 65, 85);
            _btnClose.BackColor = Color.FromArgb(30, 41, 59);
            _btnClose.ForeColor = Color.FromArgb(226, 232, 240);
            _btnClose.Click += delegate { if (!_busy) this.Close(); };
            this.Controls.Add(_btnClose);
        }

        private void Log(string msg)
        {
            if (this.InvokeRequired)
            {
                this.BeginInvoke(new Action<string>(Log), msg);
                return;
            }
            _txtLog.AppendText("[" + DateTime.Now.ToString("HH:mm:ss") + "] " + msg + Environment.NewLine);
        }

        private void SetProgress(int pct)
        {
            if (this.InvokeRequired)
            {
                this.BeginInvoke(new Action<int>(SetProgress), pct);
                return;
            }
            if (pct < 0) pct = 0;
            if (pct > 100) pct = 100;
            _bar.Value = pct;
        }

        private void BrowseFolder()
        {
            if (_busy) return;
            using (FolderBrowserDialog fbd = new FolderBrowserDialog())
            {
                fbd.Description = "Wähle den Zielordner für Win11 Checkup & Repair:";
                if (!string.IsNullOrEmpty(_txtDir.Text) && Directory.Exists(_txtDir.Text))
                {
                    fbd.SelectedPath = _txtDir.Text;
                }
                fbd.ShowNewFolderButton = true;
                if (fbd.ShowDialog(this) == DialogResult.OK)
                {
                    string picked = fbd.SelectedPath;
                    // Wenn der Benutzer einen Oberordner wählt und dort keine Installation liegt, Unterordner vorschlagen
                    if (!File.Exists(Path.Combine(picked, "Win11CheckupRepair.ps1")))
                    {
                        string sub = Path.Combine(picked, "Win11-CheckupRepair");
                        if (File.Exists(Path.Combine(sub, "Win11CheckupRepair.ps1")))
                        {
                            picked = sub;
                        }
                        else if (!picked.EndsWith("Win11-CheckupRepair", StringComparison.OrdinalIgnoreCase))
                        {
                            picked = sub;
                        }
                    }
                    _txtDir.Text = picked;
                }
            }
        }

        private void BeginInitialScan()
        {
            Log("Starte Erkennung (vorhandene Installation, laufender Zustand & GitHub)...");
            ThreadPool.QueueUserWorkItem(delegate
            {
                RunningState rs = DetectRunningState(null);
                string detectedDir = DetectExistingInstallDir(rs);
                if (!string.IsNullOrEmpty(detectedDir))
                {
                    // Running state nochmals gezielt für den gefundenen Ordner abgleichen
                    rs = DetectRunningState(detectedDir);
                }
                ReleaseInfo rel = FetchLatestReleaseInfo();

                this.BeginInvoke(new Action(delegate
                {
                    _initialRunState = rs;
                    _releaseInfo = rel;

                    if (!string.IsNullOrEmpty(detectedDir))
                    {
                        _txtDir.Text = detectedDir;
                        _isUpdateMode = true;
                        _chkShortcut.Checked = false;
                        _chkAutostart.Checked = IsTrayAutostartTaskPresent();
                    }
                    else
                    {
                        string defDir = Path.Combine(
                            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                            "Programs\\Win11-CheckupRepair"
                        );
                        _txtDir.Text = defDir;
                        _isUpdateMode = false;
                        _chkShortcut.Checked = true;
                        _chkAutostart.Checked = false;
                    }

                    RefreshTargetInfoOnly();

                    if (rel.Ok)
                    {
                        _lblRemote.Text = "Neueste Version auf GitHub: " + rel.Tag + " (" + rel.AssetName + ")";
                        _lblRemote.ForeColor = Color.FromArgb(74, 222, 128);
                        Log("GitHub-Release gefunden: " + rel.Tag + " — " + rel.AssetName);
                    }
                    else
                    {
                        _lblRemote.Text = "GitHub-Abfrage fehlgeschlagen — Fallback-Download wird genutzt.";
                        _lblRemote.ForeColor = Color.FromArgb(250, 204, 21);
                        Log("Warnung bei GitHub-API: " + rel.Error);
                    }

                    if (rs.WasRunning)
                    {
                        string modeTxt = rs.WasHiddenInTray ? "minimiert im System-Tray" : "als offenes Fenster";
                        _lblRunning.Text = "Programm läuft aktuell (" + modeTxt + ") — wird kurz geschlossen & genau so neu gestartet.";
                        _lblRunning.ForeColor = Color.FromArgb(250, 204, 21);
                        _chkRestart.Text = "Danach wieder " + (rs.WasHiddenInTray ? "minimiert im Tray" : "als offenes Fenster") + " starten";
                        _chkRestart.Checked = true;
                        Log("Laufende Instanz erkannt (" + modeTxt + ").");
                    }
                    else
                    {
                        _lblRunning.Text = "Programm läuft aktuell nicht.";
                        _lblRunning.ForeColor = Color.FromArgb(148, 163, 184);
                        _chkRestart.Text = _isUpdateMode
                            ? "Nach dem Update starten (minimiert im Tray)"
                            : "Nach der Installation starten";
                        _chkRestart.Checked = !_isUpdateMode;
                    }

                    _btnRun.Enabled = true;
                }));
            });
        }

        private void RefreshTargetInfoOnly()
        {
            string dir = (_txtDir.Text ?? "").Trim();
            if (!string.IsNullOrEmpty(dir) && File.Exists(Path.Combine(dir, "Win11CheckupRepair.ps1")))
            {
                _localVersion = ReadLocalVersion(dir);
                _isUpdateMode = true;
                string vTxt = string.IsNullOrEmpty(_localVersion) ? "unbekannt" : ("v" + _localVersion);
                _lblDetected.Text = "Vorhandene Installation erkannt (" + vTxt + ") — Update-Modus";
                _lblDetected.ForeColor = Color.FromArgb(74, 222, 128);
                _btnRun.Text = "Jetzt aktualisieren";
            }
            else
            {
                _localVersion = "";
                _isUpdateMode = false;
                _lblDetected.Text = "Keine Installation im gewählten Ordner — Neuinstallation";
                _lblDetected.ForeColor = Color.FromArgb(96, 165, 250);
                _btnRun.Text = "Jetzt installieren";
            }
        }

        private void StartInstallOrUpdate()
        {
            if (_busy) return;
            string targetDir = (_txtDir.Text ?? "").Trim();
            if (string.IsNullOrEmpty(targetDir))
            {
                MessageBox.Show(this, "Bitte einen gültigen Zielordner angeben.", "Hinweis", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            try
            {
                targetDir = Path.GetFullPath(targetDir);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Ungültiger Pfad:\n" + ex.Message, "Fehler", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            // Aktuellen Laufstatus unmittelbar vor dem Update nochmals frisch prüfen
            bool createShortcut = _chkShortcut.Checked;
            bool setupAutostart = _chkAutostart.Checked;
            bool restartAfter = _chkRestart.Checked;
            bool wasUpdate = _isUpdateMode;
            RunningState freshRun = DetectRunningState(targetDir);
            if (_initialRunState != null && _initialRunState.WasRunning && !freshRun.WasRunning)
            {
                freshRun = _initialRunState;
            }

            _busy = true;
            _btnRun.Enabled = false;
            _btnClose.Enabled = false;
            _btnBrowse.Enabled = false;
            _txtDir.Enabled = false;
            _chkShortcut.Enabled = false;
            _chkAutostart.Enabled = false;
            _chkRestart.Enabled = false;
            SetProgress(5);

            ThreadPool.QueueUserWorkItem(delegate
            {
                string tempZip = Path.Combine(Path.GetTempPath(), "Win11CR_Setup_" + Guid.NewGuid().ToString("N") + ".zip");
                string tempExtract = Path.Combine(Path.GetTempPath(), "Win11CR_Extract_" + Guid.NewGuid().ToString("N"));
                bool ok = false;
                string finalMsg = "";

                try
                {
                    // 1) ZIP herunterladen (oder lokale ZIP direkt daneben nutzen)
                    string localZip = FindLocalZipNearSetup();
                    if (!string.IsNullOrEmpty(localZip) && (_releaseInfo == null || !_releaseInfo.Ok))
                    {
                        Log("Offline-Modus: Nutze lokale ZIP " + Path.GetFileName(localZip));
                        File.Copy(localZip, tempZip, true);
                    }
                    else
                    {
                        string dlUrl = (_releaseInfo != null && _releaseInfo.Ok && !string.IsNullOrEmpty(_releaseInfo.DownloadUrl))
                            ? _releaseInfo.DownloadUrl
                            : FallbackZipUrl;
                        Log("Lade neueste Version herunter: " + dlUrl);
                        DownloadFile(dlUrl, tempZip);
                        FileInfo fi = new FileInfo(tempZip);
                        if (!fi.Exists || fi.Length < 10000)
                        {
                            throw new Exception("Die heruntergeladene ZIP-Datei ist leer oder unvollständig.");
                        }
                        Log("Download abgeschlossen (" + Math.Round(fi.Length / 1024.0, 1) + " KB).");
                    }
                    SetProgress(35);

                    // 2) Zielordner anlegen
                    if (!Directory.Exists(targetDir))
                    {
                        Directory.CreateDirectory(targetDir);
                    }

                    // 3) Laufende Instanz sauber schließen (Launcher + passende PowerShell-GUI im Tray/Fenster)
                    if (freshRun.WasRunning)
                    {
                        string prevTxt = freshRun.WasHiddenInTray ? "Tray" : "Fenster";
                        Log("Schließe laufendes Programm (vorheriger Zustand: " + prevTxt + ")...");
                    }
                    StopRunningSuiteInstances(targetDir);

                    string targetExe = Path.Combine(targetDir, "Win11CheckupRepair.exe");
                    int tries = 0;
                    while (IsFileLocked(targetExe) && tries < 12)
                    {
                        Thread.Sleep(400);
                        tries++;
                    }
                    SetProgress(50);

                    // 4) Entpacken + Dateien aktualisieren (config\, Reports\, _update_backup\ bleiben erhalten!)
                    Directory.CreateDirectory(tempExtract);
                    ZipFile.ExtractToDirectory(tempZip, tempExtract);
                    string sourceRoot = tempExtract;
                    string[] subDirs = Directory.GetDirectories(tempExtract);
                    string[] rootFiles = Directory.GetFiles(tempExtract);
                    if (subDirs.Length == 1 && rootFiles.Length == 0)
                    {
                        sourceRoot = subDirs[0];
                    }

                    string backupDir = Path.Combine(targetDir, "_update_backup\\" + DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss"));
                    int copied = 0;
                    int skipped = 0;
                    string[] allFiles = Directory.GetFiles(sourceRoot, "*", SearchOption.AllDirectories);
                    string myExeName = Path.GetFileName(Application.ExecutablePath);

                    foreach (string src in allFiles)
                    {
                        string rel = GetRelativePath(sourceRoot, src);
                        if (ShouldSkipRelativePath(rel, myExeName))
                        {
                            skipped++;
                            continue;
                        }
                        string dst = Path.Combine(targetDir, rel);
                        string dstFolder = Path.GetDirectoryName(dst);
                        if (!string.IsNullOrEmpty(dstFolder) && !Directory.Exists(dstFolder))
                        {
                            Directory.CreateDirectory(dstFolder);
                        }
                        if (File.Exists(dst))
                        {
                            string bkp = Path.Combine(backupDir, rel);
                            string bkpFolder = Path.GetDirectoryName(bkp);
                            if (!string.IsNullOrEmpty(bkpFolder) && !Directory.Exists(bkpFolder))
                            {
                                Directory.CreateDirectory(bkpFolder);
                            }
                            File.Copy(dst, bkp, true);
                        }
                        File.Copy(src, dst, true);
                        copied++;
                    }
                    Log("Dateien eingespielt: " + copied + " (geschützt/übersprungen: " + skipped + ").");
                    SetProgress(72);

                    // 5) Alle 3 EXEs (Win11CheckupRepair.exe, Updater.exe, Uninstall.exe) lokal frisch kompilieren!
                    string csc = FindCscExe();
                    string icoFile = Path.Combine(targetDir, "exe_builder\\app.ico");
                    string manFile = Path.Combine(targetDir, "exe_builder\\app.manifest");
                    if (csc != null && File.Exists(icoFile) && File.Exists(manFile))
                    {
                        string csLaunch = Path.Combine(targetDir, "exe_builder\\Launcher.cs");
                        string csUpd = Path.Combine(targetDir, "exe_builder\\Updater.cs");
                        string csUninst = Path.Combine(targetDir, "exe_builder\\Uninstaller.cs");
                        string cscDir = Path.GetDirectoryName(csc);

                        if (File.Exists(csLaunch))
                        {
                            bool r1 = CompileCs(csc, targetExe, csLaunch, icoFile, manFile, new string[] { "System.Windows.Forms.dll", "System.dll" });
                            Log(r1 ? "Win11CheckupRepair.exe erstellt." : "WARN: Win11CheckupRepair.exe konnte nicht kompiliert werden.");
                        }
                        if (File.Exists(csUpd))
                        {
                            string rZip1 = Path.Combine(cscDir, "System.IO.Compression.FileSystem.dll");
                            string rZip2 = Path.Combine(cscDir, "System.IO.Compression.dll");
                            bool r2 = CompileCs(csc, Path.Combine(targetDir, "Updater.exe"), csUpd, icoFile, manFile, new string[] { "System.Windows.Forms.dll", "System.dll", rZip1, rZip2 });
                            Log(r2 ? "Updater.exe erstellt (inkl. neustem Update-Code)." : "WARN: Updater.exe konnte nicht kompiliert werden.");
                        }
                        if (File.Exists(csUninst))
                        {
                            bool r3 = CompileCs(csc, Path.Combine(targetDir, "Uninstall.exe"), csUninst, icoFile, manFile, new string[] { "System.Windows.Forms.dll", "System.Drawing.dll", "System.dll" });
                            Log(r3 ? "Uninstall.exe erstellt." : "WARN: Uninstall.exe konnte nicht kompiliert werden.");
                        }
                    }
                    else
                    {
                        Log("Hinweis: csc.exe nicht gefunden — bitte Build_EXE.bat manuell starten.");
                    }
                    SetProgress(88);

                    // 6) Optional Desktop-Verknüpfung & Autostart
                    if (createShortcut && File.Exists(targetExe))
                    {
                        CreateDesktopShortcut(targetExe, targetDir);
                        Log("Desktop-Verknüpfung erstellt.");
                    }
                    if (setupAutostart && File.Exists(targetExe))
                    {
                        RegisterTrayAutostartTask(targetExe, targetDir);
                        Log("Autostart minimiert im Tray eingerichtet (Win11CheckupRepair_TrayStart).");
                    }

                    // 7) Programm exakt im vorherigen Zustand wieder starten!
                    if (restartAfter && File.Exists(targetExe))
                    {
                        string launchArg = "";
                        if (freshRun.WasRunning)
                        {
                            launchArg = freshRun.WasHiddenInTray ? "-StartMinimized" : "";
                        }
                        else if (wasUpdate)
                        {
                            launchArg = "-StartMinimized";
                        }

                        ProcessStartInfo psi = new ProcessStartInfo();
                        psi.FileName = targetExe;
                        psi.Arguments = launchArg;
                        psi.WorkingDirectory = targetDir;
                        psi.UseShellExecute = true;
                        Process.Start(psi);
                        Log("Programm neu gestartet (" + (launchArg == "-StartMinimized" ? "minimiert im Tray" : "offenes Fenster") + ").");
                    }

                    SetProgress(100);
                    ok = true;
                    string newVer = ReadLocalVersion(targetDir);
                    finalMsg = (wasUpdate ? "Update" : "Installation") + " erfolgreich abgeschlossen!" +
                               (string.IsNullOrEmpty(newVer) ? "" : ("\nVersion: v" + newVer)) +
                               "\nOrdner: " + targetDir +
                               (wasUpdate ? "\n\nconfig\\ und Reports\\ blieben vollständig erhalten." : "");
                }
                catch (Exception ex)
                {
                    Log("FEHLER: " + ex.Message);
                    finalMsg = "Fehler bei der Installation/Aktualisierung:\n\n" + ex.Message;
                }
                finally
                {
                    try { if (File.Exists(tempZip)) File.Delete(tempZip); } catch { }
                    try { if (Directory.Exists(tempExtract)) Directory.Delete(tempExtract, true); } catch { }
                }

                this.BeginInvoke(new Action(delegate
                {
                    _busy = false;
                    _btnClose.Enabled = true;
                    _btnBrowse.Enabled = true;
                    _txtDir.Enabled = true;
                    _chkShortcut.Enabled = true;
                    _chkAutostart.Enabled = true;
                    _chkRestart.Enabled = true;
                    _btnRun.Enabled = true;
                    RefreshTargetInfoOnly();

                    if (ok)
                    {
                        MessageBox.Show(this, finalMsg, "Fertig", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    }
                    else
                    {
                        MessageBox.Show(this, finalMsg, "Fehler", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    }
                }));
            });
        }

        private static ReleaseInfo FetchLatestReleaseInfo()
        {
            ReleaseInfo info = new ReleaseInfo();
            try
            {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(LatestApiUrl);
                req.Method = "GET";
                req.UserAgent = "Win11-CheckupRepair-Setup";
                req.Accept = "application/vnd.github+json";
                req.Timeout = 8000;
                req.ReadWriteTimeout = 8000;

                using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string json = sr.ReadToEnd();
                    Match mTag = Regex.Match(json, "\"tag_name\"\\s*:\\s*\"([^\"]+)\"");
                    if (mTag.Success)
                    {
                        info.Tag = mTag.Groups[1].Value;
                        info.Version = info.Tag.TrimStart('v', 'V');
                    }

                    // Bevorzugt Win11-CheckupRepair_v*.zip, sonst erstes .zip Asset
                    MatchCollection mUrls = Regex.Matches(json, "\"browser_download_url\"\\s*:\\s*\"(https://[^\"]+\\.zip)\"");
                    string fallbackUrl = "";
                    string fallbackName = "";
                    foreach (Match m in mUrls)
                    {
                        string u = m.Groups[1].Value;
                        string name = Path.GetFileName(u);
                        if (Regex.IsMatch(name, "^Win11-CheckupRepair_v.*\\.zip$", RegexOptions.IgnoreCase))
                        {
                            info.DownloadUrl = u;
                            info.AssetName = name;
                            break;
                        }
                        if (string.IsNullOrEmpty(fallbackUrl))
                        {
                            fallbackUrl = u;
                            fallbackName = name;
                        }
                    }
                    if (string.IsNullOrEmpty(info.DownloadUrl) && !string.IsNullOrEmpty(fallbackUrl))
                    {
                        info.DownloadUrl = fallbackUrl;
                        info.AssetName = fallbackName;
                    }
                    if (!string.IsNullOrEmpty(info.DownloadUrl))
                    {
                        info.Ok = true;
                    }
                    else
                    {
                        info.Error = "Keine ZIP-Datei im neuesten Release gefunden.";
                    }
                }
            }
            catch (Exception ex)
            {
                info.Error = ex.Message;
            }
            return info;
        }

        private static void DownloadFile(string url, string destPath)
        {
            using (WebClient wc = new WebClient())
            {
                wc.Headers.Add("User-Agent", "Win11-CheckupRepair-Setup");
                wc.DownloadFile(url, destPath);
            }
        }

        private static string FindLocalZipNearSetup()
        {
            try
            {
                string dir = AppDomain.CurrentDomain.BaseDirectory;
                string[] zips = Directory.GetFiles(dir, "Win11-CheckupRepair*.zip", SearchOption.TopDirectoryOnly);
                if (zips.Length == 0) return null;
                Array.Sort(zips);
                return zips[zips.Length - 1];
            }
            catch { return null; }
        }

        private static string ReadLocalVersion(string dir)
        {
            try
            {
                string ps = Path.Combine(dir, "Win11CheckupRepair.ps1");
                if (!File.Exists(ps)) return "";
                string txt = File.ReadAllText(ps, Encoding.UTF8);
                Match m = Regex.Match(txt, "\\$script:SuiteVersion\\s*=\\s*\"([0-9]+\\.[0-9]+\\.[0-9]+)\"");
                if (m.Success) return m.Groups[1].Value;
                Match m2 = Regex.Match(txt, "Repair Suite v([0-9]+\\.[0-9]+\\.[0-9]+)");
                if (m2.Success) return m2.Groups[1].Value;
            }
            catch { }
            return "";
        }

        private static string DetectExistingInstallDir(RunningState rs)
        {
            List<string> candidates = new List<string>();

            // 1) Selber Ordner wie Setup.exe
            candidates.Add(AppDomain.CurrentDomain.BaseDirectory);

            // 2) Laufende Instanz
            if (rs != null && !string.IsNullOrEmpty(rs.DetectedDir))
            {
                candidates.Add(rs.DetectedDir);
            }

            // 3) Geplante Aufgaben & Desktop-Verknüpfung über PowerShell abfragen
            string probe = RunPsAndCapture(
                "foreach($n in 'Win11CheckupRepair_TrayStart','Win11CheckupRepair_Auto'){" +
                "  $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue;" +
                "  if($t -and $t.Actions){" +
                "    foreach($a in $t.Actions){" +
                "      if($a.WorkingDirectory){ Write-Output $a.WorkingDirectory }" +
                "      if($a.Execute -and (Test-Path -LiteralPath $a.Execute)){ Write-Output (Split-Path -Parent $a.Execute) }" +
                "    }" +
                "  }" +
                "};" +
                "$ws = New-Object -ComObject WScript.Shell;" +
                "$dsk = [Environment]::GetFolderPath('Desktop');" +
                "Get-ChildItem -LiteralPath $dsk -Filter '*Checkup*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {" +
                "  $s = $ws.CreateShortcut($_.FullName);" +
                "  if($s.WorkingDirectory){ Write-Output $s.WorkingDirectory }" +
                "  if($s.TargetPath){ Write-Output (Split-Path -Parent $s.TargetPath) }" +
                "}"
            );
            foreach (string line in probe.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                candidates.Add(line.Trim());
            }

            // 4) Typische Standard-Ordner
            string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string desk = Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
            candidates.Add(Path.Combine(localApp, "Programs\\Win11-CheckupRepair"));
            candidates.Add(Path.Combine(desk, "Win11-CheckupRepair"));
            candidates.Add("C:\\Tools\\Win11-CheckupRepair");
            candidates.Add("C:\\Win11-CheckupRepair");

            foreach (string raw in candidates)
            {
                try
                {
                    if (string.IsNullOrEmpty(raw)) continue;
                    string clean = Path.GetFullPath(raw.Trim().Trim('"'));
                    if (File.Exists(Path.Combine(clean, "Win11CheckupRepair.ps1")))
                    {
                        return clean;
                    }
                }
                catch { }
            }
            return "";
        }

        private static RunningState DetectRunningState(string targetDir)
        {
            RunningState state = new RunningState();
            try
            {
                string filterPath = "";
                if (!string.IsNullOrEmpty(targetDir))
                {
                    filterPath = Path.GetFullPath(Path.Combine(targetDir, "Win11CheckupRepair.ps1"));
                }

                string psOut = RunPsAndCapture(
                    "$sp = $env:WIN11CR_SETUP_FILTER;" +
                    "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" -ErrorAction SilentlyContinue | ForEach-Object {" +
                    "  $cmd = [string]$_.CommandLine;" +
                    "  if($cmd -and $cmd.IndexOf('Win11CheckupRepair.ps1',[StringComparison]::OrdinalIgnoreCase) -ge 0){" +
                    "    if(-not $sp -or $cmd.IndexOf($sp,[StringComparison]::OrdinalIgnoreCase) -ge 0){" +
                    "      $m = [regex]::Match($cmd, '([A-Za-z]:\\\\[^\"\\r\\n]*Win11CheckupRepair\\.ps1)', 'IgnoreCase');" +
                    "      $p = if($m.Success){ Split-Path -Parent $m.Groups[1].Value } else { '' };" +
                    "      Write-Output ($_.ProcessId.ToString() + '|' + $p);" +
                    "    }" +
                    "  }" +
                    "}",
                    "WIN11CR_SETUP_FILTER",
                    filterPath
                );

                foreach (string line in psOut.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
                {
                    string[] parts = line.Split('|');
                    int pid = 0;
                    if (parts.Length >= 1 && int.TryParse(parts[0].Trim(), out pid) && pid > 0)
                    {
                        state.WasRunning = true;
                        if (!state.PowerShellPids.Contains(pid)) state.PowerShellPids.Add(pid);
                        if (parts.Length >= 2 && string.IsNullOrEmpty(state.DetectedDir) && !string.IsNullOrEmpty(parts[1].Trim()))
                        {
                            state.DetectedDir = parts[1].Trim();
                        }
                    }
                }

                if (state.WasRunning)
                {
                    bool foundVisible = false;
                    HashSet<int> pidSet = new HashSet<int>(state.PowerShellPids);
                    EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
                    {
                        uint winPid = 0;
                        GetWindowThreadProcessId(hWnd, out winPid);
                        if (pidSet.Contains((int)winPid) && IsWindowVisible(hWnd) && !IsIconic(hWnd))
                        {
                            StringBuilder sb = new StringBuilder(256);
                            GetWindowText(hWnd, sb, sb.Capacity);
                            string title = sb.ToString();
                            if (title.IndexOf("Checkup", StringComparison.OrdinalIgnoreCase) >= 0)
                            {
                                foundVisible = true;
                                return false;
                            }
                        }
                        return true;
                    }, IntPtr.Zero);

                    state.WasHiddenInTray = !foundVisible;
                }
            }
            catch { }
            return state;
        }

        private static bool IsTrayAutostartTaskPresent()
        {
            string outTxt = RunPsAndCapture(
                "if(Get-ScheduledTask -TaskName 'Win11CheckupRepair_TrayStart' -ErrorAction SilentlyContinue){ 'YES' } else { 'NO' }"
            );
            return outTxt.Trim().Equals("YES", StringComparison.OrdinalIgnoreCase);
        }

        private static void StopRunningSuiteInstances(string baseDir)
        {
            try
            {
                string fullTarget = Path.GetFullPath(Path.Combine(baseDir, "Win11CheckupRepair.exe"));
                foreach (Process p in Process.GetProcessesByName("Win11CheckupRepair"))
                {
                    try
                    {
                        if (p.Id == Process.GetCurrentProcess().Id) continue;
                        string modPath = null;
                        try { modPath = p.MainModule.FileName; } catch { }
                        if (string.IsNullOrEmpty(modPath) || string.Equals(Path.GetFullPath(modPath), fullTarget, StringComparison.OrdinalIgnoreCase))
                        {
                            try { p.CloseMainWindow(); p.WaitForExit(1500); } catch { }
                            if (!p.HasExited) { p.Kill(); p.WaitForExit(2000); }
                        }
                    }
                    catch { }
                    finally { try { p.Dispose(); } catch { } }
                }
            }
            catch { }

            string scriptPath = Path.GetFullPath(Path.Combine(baseDir, "Win11CheckupRepair.ps1"));
            RunPsAndCapture(
                "$sp=$env:WIN11CR_SCRIPT_PATH;" +
                "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" -ErrorAction SilentlyContinue | " +
                "Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($sp,[StringComparison]::OrdinalIgnoreCase) -ge 0 } | " +
                "ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }",
                "WIN11CR_SCRIPT_PATH",
                scriptPath
            );
        }

        private static void CreateDesktopShortcut(string exePath, string workDir)
        {
            RunPsAndCapture(
                "$ws=New-Object -ComObject WScript.Shell;" +
                "$lnk=Join-Path ([Environment]::GetFolderPath('Desktop')) 'Win11 Checkup & Repair.lnk';" +
                "$s=$ws.CreateShortcut($lnk);" +
                "$s.TargetPath=$env:WIN11CR_EXE;" +
                "$s.WorkingDirectory=$env:WIN11CR_DIR;" +
                "$s.IconLocation=($env:WIN11CR_EXE + ',0');" +
                "$s.Description='Windows 11 Checkup & Repair Suite';" +
                "$s.Save();",
                "WIN11CR_EXE",
                exePath,
                "WIN11CR_DIR",
                workDir
            );
        }

        private static void RegisterTrayAutostartTask(string exePath, string workDir)
        {
            RunPsAndCapture(
                "$u=\"$env:USERDOMAIN\\$env:USERNAME\";" +
                "$a=New-ScheduledTaskAction -Execute $env:WIN11CR_EXE -Argument '-StartMinimized' -WorkingDirectory $env:WIN11CR_DIR;" +
                "$tr=New-ScheduledTaskTrigger -AtLogOn -User $u; $tr.Delay='PT10S';" +
                "$p=New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Highest;" +
                "$st=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew;" +
                "Register-ScheduledTask -TaskName 'Win11CheckupRepair_TrayStart' -Action $a -Trigger $tr -Principal $p -Settings $st -Description 'Startet die Win11 Checkup & Repair Suite beim Windows-Login minimiert im Infobereich (Tray).' -Force | Out-Null;",
                "WIN11CR_EXE",
                exePath,
                "WIN11CR_DIR",
                workDir
            );
        }

        private static string RunPsAndCapture(string command)
        {
            return RunPsAndCapture(command, null, null, null, null);
        }

        private static string RunPsAndCapture(string command, string env1Key, string env1Val)
        {
            return RunPsAndCapture(command, env1Key, env1Val, null, null);
        }

        private static string RunPsAndCapture(string command, string env1Key, string env1Val, string env2Key, string env2Val)
        {
            try
            {
                string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(command ?? ""));
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = "powershell.exe";
                psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand " + encoded;
                if (!string.IsNullOrEmpty(env1Key)) psi.EnvironmentVariables[env1Key] = env1Val ?? "";
                if (!string.IsNullOrEmpty(env2Key)) psi.EnvironmentVariables[env2Key] = env2Val ?? "";
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.StandardOutputEncoding = Encoding.UTF8;
                psi.WindowStyle = ProcessWindowStyle.Hidden;

                using (Process p = Process.Start(psi))
                {
                    if (p == null) return "";
                    string output = p.StandardOutput.ReadToEnd();
                    p.WaitForExit(15000);
                    return output ?? "";
                }
            }
            catch { return ""; }
        }

        private static bool ShouldSkipRelativePath(string relPath, string selfExeName)
        {
            string normalized = relPath.Replace('/', '\\').TrimStart('\\');
            string[] parts = normalized.Split('\\');
            if (parts.Length == 0) return true;

            string top = parts[0];
            for (int i = 0; i < PreservedTopFolders.Length; i++)
            {
                if (string.Equals(top, PreservedTopFolders[i], StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            string fileName = Path.GetFileName(normalized);
            if (!string.IsNullOrEmpty(selfExeName) && string.Equals(fileName, selfExeName, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            if (string.Equals(fileName, "Win11CheckupRepair_Setup.exe", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            string ext = Path.GetExtension(fileName);
            for (int i = 0; i < PreservedExtensions.Length; i++)
            {
                if (string.Equals(ext, PreservedExtensions[i], StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        private static string GetRelativePath(string rootDir, string fullPath)
        {
            string root = Path.GetFullPath(rootDir);
            if (!root.EndsWith(Path.DirectorySeparatorChar.ToString()))
            {
                root += Path.DirectorySeparatorChar;
            }
            Uri rootUri = new Uri(root);
            Uri fileUri = new Uri(Path.GetFullPath(fullPath));
            return Uri.UnescapeDataString(rootUri.MakeRelativeUri(fileUri).ToString().Replace('/', '\\'));
        }

        private static bool IsFileLocked(string path)
        {
            if (!File.Exists(path)) return false;
            try
            {
                using (FileStream fs = File.Open(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
                {
                    fs.Close();
                }
                return false;
            }
            catch (IOException) { return true; }
            catch { return false; }
        }

        private static string FindCscExe()
        {
            string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string p64 = Path.Combine(winDir, "Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe");
            if (File.Exists(p64)) return p64;
            string p32 = Path.Combine(winDir, "Microsoft.NET\\Framework\\v4.0.30319\\csc.exe");
            if (File.Exists(p32)) return p32;
            return null;
        }

        private static bool CompileCs(string cscExe, string outExe, string csFile, string icoFile, string manFile, string[] refs)
        {
            try
            {
                StringBuilder sb = new StringBuilder();
                sb.AppendFormat("/nologo /target:winexe /optimize+ /codepage:65001 /out:\"{0}\" /win32icon:\"{1}\" /win32manifest:\"{2}\"", outExe, icoFile, manFile);
                if (refs != null)
                {
                    for (int i = 0; i < refs.Length; i++)
                    {
                        if (!string.IsNullOrEmpty(refs[i]))
                        {
                            sb.AppendFormat(" /r:\"{0}\"", refs[i]);
                        }
                    }
                }
                sb.AppendFormat(" \"{0}\"", csFile);

                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = cscExe;
                psi.Arguments = sb.ToString();
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;

                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit(30000);
                    return (p.HasExited && p.ExitCode == 0);
                }
            }
            catch { return false; }
        }
    }
}
