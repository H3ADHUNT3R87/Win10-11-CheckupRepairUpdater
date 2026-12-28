using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Win11 Checkup & Repair - Uninstaller")]
[assembly: AssemblyDescription("Entfernt die Windows 11 Checkup & Repair Suite sauber vom PC.")]
[assembly: AssemblyCompany("Win11 Checkup & Repair Suite")]
[assembly: AssemblyProduct("Win11 Checkup & Repair Uninstaller")]
[assembly: AssemblyVersion("1.14.3.0")]
[assembly: AssemblyFileVersion("1.14.3.0")]

namespace Win11CheckupRepairUninstaller
{
    static class Program
    {
        private const string TaskName = "Win11CheckupRepair_Auto";
        private const string AutostartTaskName = "Win11CheckupRepair_TrayStart";

        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            string baseDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            string caption = "Win11 Checkup & Repair — Deinstallation";

            // Sicherheitsprüfung: niemals System- oder Laufwerks-Stammordner anfassen!
            if (!IsSafeInstallFolder(baseDir))
            {
                MessageBox.Show(
                    "Sicherheitsabbruch!\n\nDieser Ordner sieht nicht nach einem gültigen Win11-CheckupRepair-Ordner aus " +
                    "oder ist ein geschützter Systemordner:\n" + baseDir + "\n\n" +
                    "Bitte Uninstall.exe nur direkt aus dem Programmordner starten.",
                    caption,
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return 1;
            }

            using (UninstallForm form = new UninstallForm(baseDir))
            {
                if (form.ShowDialog() != DialogResult.OK)
                {
                    return 0;
                }

                // Prüfen ob das Hauptprogramm noch läuft
                string mainExe = Path.Combine(baseDir, "Win11CheckupRepair.exe");
                while (IsFileLocked(mainExe))
                {
                    DialogResult retry = MessageBox.Show(
                        "Win11CheckupRepair.exe scheint noch geöffnet zu sein (evtl. im Infobereich/Tray!).\n\n" +
                        "Bitte beende das Programm zuerst (Rechtsklick auf Tray-Symbol → Beenden) und klicke auf 'Wiederholen'.",
                        caption,
                        MessageBoxButtons.RetryCancel,
                        MessageBoxIcon.Warning
                    );
                    if (retry != DialogResult.Retry)
                    {
                        return 2;
                    }
                }

                List<string> log = new List<string>();
                List<string> warnings = new List<string>();

                // 1) Geplante Aufgaben entfernen (Wartung + Autostart minimiert im Tray)
                if (form.RemoveTask)
                {
                    foreach (string tn in new string[] { TaskName, AutostartTaskName })
                    {
                        try
                        {
                            ProcessStartInfo psi = new ProcessStartInfo("schtasks.exe", "/Delete /TN \"" + tn + "\" /F");
                            psi.UseShellExecute = false;
                            psi.CreateNoWindow = true;
                            psi.RedirectStandardOutput = true;
                            psi.RedirectStandardError = true;
                            using (Process p = Process.Start(psi))
                            {
                                p.WaitForExit(15000);
                                if (p.ExitCode == 0)
                                    log.Add("• Geplante Aufgabe '" + tn + "' entfernt");
                                else
                                    log.Add("• Keine geplante Aufgabe '" + tn + "' gefunden (oder bereits entfernt)");
                            }
                        }
                        catch (Exception ex)
                        {
                            warnings.Add("Aufgabe '" + tn + "': " + ex.Message);
                        }
                    }
                }

                // 2) Desktop-Verknüpfungen entfernen
                if (form.RemoveShortcuts)
                {
                    int removedLnk = RemoveSuiteShortcuts(warnings);
                    log.Add("• Desktop-Verknüpfungen entfernt: " + removedLnk);
                }

                // 3) Optionale Uninstall-Registry-Einträge bereinigen (falls vorhanden)
                try
                {
                    Registry.LocalMachine.DeleteSubKeyTree(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Win11CheckupRepair", false);
                    Registry.CurrentUser.DeleteSubKeyTree(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Win11CheckupRepair", false);
                }
                catch { }

                // 4) Programmdateien entfernen (config/Reports/_update_backup nur auf ausdrücklichen Wunsch)
                string selfExe = Path.GetFullPath(Application.ExecutablePath);
                if (form.RemoveAppFiles)
                {
                    int delFiles = 0;
                    int delDirs = 0;

                    string[] appFiles = new string[] {
                        "Win11CheckupRepair.exe",
                        "Win11CheckupRepair.ps1",
                        "CheckupEngine.ps1",
                        "Updater.exe",
                        "Build_EXE.bat",
                        "Start_CheckupRepair.bat",
                        "Start_CLI_Vollcheck.bat",
                        "Create_Desktop_Shortcut.ps1",
                        "README.md",
                        "CHANGELOG.md"
                    };

                    foreach (string name in appFiles)
                    {
                        string fp = Path.Combine(baseDir, name);
                        if (File.Exists(fp))
                        {
                            try
                            {
                                File.SetAttributes(fp, FileAttributes.Normal);
                                File.Delete(fp);
                                delFiles++;
                            }
                            catch (Exception ex)
                            {
                                warnings.Add(name + ": " + ex.Message);
                            }
                        }
                    }

                    // exe_builder-Ordner entfernen
                    string builderDir = Path.Combine(baseDir, "exe_builder");
                    if (Directory.Exists(builderDir))
                    {
                        try
                        {
                            DeleteDirectoryForce(builderDir);
                            delDirs++;
                        }
                        catch (Exception ex)
                        {
                            warnings.Add("exe_builder\\: " + ex.Message);
                        }
                    }

                    // Alte Update-ZIPs im Programmordner entfernen (nur Win11-CheckupRepair*.zip)
                    try
                    {
                        foreach (string z in Directory.GetFiles(baseDir, "Win11-CheckupRepair*.zip"))
                        {
                            try
                            {
                                File.SetAttributes(z, FileAttributes.Normal);
                                File.Delete(z);
                                delFiles++;
                            }
                            catch (Exception ex)
                            {
                                warnings.Add(Path.GetFileName(z) + ": " + ex.Message);
                            }
                        }
                    }
                    catch { }

                    log.Add("• Programmdateien entfernt: " + delFiles + " Datei(en), " + delDirs + " Ordner");
                }

                // 5) Optional config\
                if (form.RemoveConfig)
                {
                    string cfgDir = Path.Combine(baseDir, "config");
                    if (Directory.Exists(cfgDir))
                    {
                        try
                        {
                            DeleteDirectoryForce(cfgDir);
                            log.Add("• Einstellungs-Ordner 'config\\' gelöscht");
                        }
                        catch (Exception ex)
                        {
                            warnings.Add("config\\: " + ex.Message);
                        }
                    }
                }
                else
                {
                    if (Directory.Exists(Path.Combine(baseDir, "config")))
                        log.Add("• 'config\\' behalten (Einstellungen, Verlauf, Webhook)");
                }

                // 6) Optional Reports\ & _update_backup\
                if (form.RemoveReports)
                {
                    foreach (string sub in new string[] { "Reports", "_update_backup" })
                    {
                        string d = Path.Combine(baseDir, sub);
                        if (Directory.Exists(d))
                        {
                            try
                            {
                                DeleteDirectoryForce(d);
                                log.Add("• Ordner '" + sub + "\\' gelöscht");
                            }
                            catch (Exception ex)
                            {
                                warnings.Add(sub + "\\: " + ex.Message);
                            }
                        }
                    }
                }
                else
                {
                    if (Directory.Exists(Path.Combine(baseDir, "Reports")))
                        log.Add("• 'Reports\\' behalten (Berichte & Deinstallations-Backups)");
                }

                string summary = "Deinstallation abgeschlossen!\n\n" + string.Join("\n", log.ToArray());
                if (warnings.Count > 0)
                {
                    summary += "\n\nHinweise:\n• " + string.Join("\n• ", warnings.ToArray());
                }
                summary += "\n\nHinweis: WinGet-Pins und bereits erstellte System-Wiederherstellungspunkte wurden nicht verändert.";
                if (form.RemoveAppFiles)
                {
                    summary += "\n\nUninstall.exe löscht sich gleich selbst (und den Hauptordner, falls er danach leer ist).";
                }

                MessageBox.Show(summary, caption, MessageBoxButtons.OK,
                    warnings.Count > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Information);

                // 7) Selbstlöschung von Uninstall.exe (+ rmdir OHNE /s — löscht Ordner nur wenn komplett leer!)
                if (form.RemoveAppFiles && File.Exists(selfExe))
                {
                    ScheduleSelfDelete(selfExe, baseDir);
                }
            }

            return 0;
        }

        private static bool IsSafeInstallFolder(string dir)
        {
            if (string.IsNullOrEmpty(dir)) return false;
            try
            {
                string full = Path.GetFullPath(dir).TrimEnd('\\');
                string root = Path.GetPathRoot(full).TrimEnd('\\');
                if (string.Equals(full, root, StringComparison.OrdinalIgnoreCase)) return false;

                string[] forbidden = new string[] {
                    Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    Environment.GetFolderPath(Environment.SpecialFolder.System),
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                    Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                    Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
                    Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
                };
                foreach (string f in forbidden)
                {
                    if (!string.IsNullOrEmpty(f) && string.Equals(full, Path.GetFullPath(f).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
                        return false;
                }

                bool hasMarker =
                    File.Exists(Path.Combine(full, "Win11CheckupRepair.ps1")) ||
                    File.Exists(Path.Combine(full, "CheckupEngine.ps1")) ||
                    File.Exists(Path.Combine(full, "Win11CheckupRepair.exe"));
                return hasMarker;
            }
            catch
            {
                return false;
            }
        }

        private static int RemoveSuiteShortcuts(List<string> warnings)
        {
            int count = 0;
            string[] desktops = new string[] {
                Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory)
            };
            foreach (string d in desktops)
            {
                if (string.IsNullOrEmpty(d) || !Directory.Exists(d)) continue;
                try
                {
                    foreach (string lnk in Directory.GetFiles(d, "Win11 Checkup*.lnk"))
                    {
                        try
                        {
                            File.SetAttributes(lnk, FileAttributes.Normal);
                            File.Delete(lnk);
                            count++;
                        }
                        catch (Exception ex)
                        {
                            warnings.Add(Path.GetFileName(lnk) + ": " + ex.Message);
                        }
                    }
                }
                catch { }
            }
            return count;
        }

        private static void DeleteDirectoryForce(string path)
        {
            foreach (string file in Directory.GetFiles(path, "*", SearchOption.AllDirectories))
            {
                try { File.SetAttributes(file, FileAttributes.Normal); } catch { }
            }
            Directory.Delete(path, true);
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
            catch (IOException)
            {
                return true;
            }
            catch
            {
                return false;
            }
        }

        private static void ScheduleSelfDelete(string exePath, string installDir)
        {
            try
            {
                // ping wartet ~2 Sek., bis der Prozess beendet ist; rmdir OHNE /s löscht den Ordner nur wenn komplett leer!
                string args = "/c ping 127.0.0.1 -n 3 >nul & del /f /q \"" + exePath + "\" & rmdir \"" + installDir + "\" >nul 2>&1";
                ProcessStartInfo psi = new ProcessStartInfo("cmd.exe", args);
                psi.WorkingDirectory = Path.GetTempPath();
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process.Start(psi);
            }
            catch { }
        }
    }

    internal sealed class UninstallForm : Form
    {
        private readonly CheckBox chkTask;
        private readonly CheckBox chkShortcuts;
        private readonly CheckBox chkAppFiles;
        private readonly CheckBox chkConfig;
        private readonly CheckBox chkReports;

        public bool RemoveTask { get { return chkTask.Checked; } }
        public bool RemoveShortcuts { get { return chkShortcuts.Checked; } }
        public bool RemoveAppFiles { get { return chkAppFiles.Checked; } }
        public bool RemoveConfig { get { return chkConfig.Checked; } }
        public bool RemoveReports { get { return chkReports.Checked; } }

        public UninstallForm(string installDir)
        {
            Text = "Win11 Checkup & Repair — Deinstallieren";
            Size = new Size(540, 395);
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            BackColor = Color.FromArgb(15, 22, 31);
            ForeColor = Color.FromArgb(226, 232, 240);
            Font = new Font("Segoe UI", 9.5f);

            Label lblTitle = new Label();
            lblTitle.Text = "Win11 Checkup & Repair entfernen";
            lblTitle.Font = new Font("Segoe UI", 13.5f, FontStyle.Bold);
            lblTitle.ForeColor = Color.FromArgb(241, 245, 249);
            lblTitle.Location = new Point(22, 18);
            lblTitle.Size = new Size(480, 28);
            Controls.Add(lblTitle);

            Label lblDir = new Label();
            lblDir.Text = "Ordner: " + installDir;
            lblDir.Font = new Font("Segoe UI", 8.75f);
            lblDir.ForeColor = Color.FromArgb(96, 165, 250);
            lblDir.Location = new Point(22, 48);
            lblDir.Size = new Size(485, 32);
            Controls.Add(lblDir);

            chkTask = CreateOption("Geplante Aufgabe entfernen (Win11CheckupRepair_Auto)", true, 90);
            chkShortcuts = CreateOption("Desktop-Verknüpfungen entfernen (Win11 Checkup*.lnk)", true, 120);
            chkAppFiles = CreateOption("Programmdateien entfernen (.exe, .ps1, .bat, exe_builder\\, Update-ZIPs)", true, 150);
            chkConfig = CreateOption("Auch config\\ löschen (Zeitplan, Discord-Webhook, Verlauf, Live-Auswahl)", false, 190);
            chkConfig.ForeColor = Color.FromArgb(251, 191, 36);
            chkReports = CreateOption("Auch Reports\\ & _update_backup\\ löschen (Berichte & App-Backups)", false, 220);
            chkReports.ForeColor = Color.FromArgb(251, 191, 36);

            Label lblNote = new Label();
            lblNote.Text = "Sicher: WinGet-Pins und bereits erstellte System-Wiederherstellungspunkte bleiben unverändert.";
            lblNote.Font = new Font("Segoe UI", 8.5f);
            lblNote.ForeColor = Color.FromArgb(148, 163, 184);
            lblNote.Location = new Point(22, 260);
            lblNote.Size = new Size(480, 32);
            Controls.Add(lblNote);

            Button btnCancel = new Button();
            btnCancel.Text = "Abbrechen";
            btnCancel.DialogResult = DialogResult.Cancel;
            btnCancel.Location = new Point(268, 306);
            btnCancel.Size = new Size(105, 34);
            btnCancel.FlatStyle = FlatStyle.Flat;
            btnCancel.FlatAppearance.BorderColor = Color.FromArgb(51, 65, 85);
            btnCancel.BackColor = Color.FromArgb(30, 41, 59);
            btnCancel.ForeColor = Color.FromArgb(226, 232, 240);
            Controls.Add(btnCancel);

            Button btnUninstall = new Button();
            btnUninstall.Text = "Deinstallieren";
            btnUninstall.DialogResult = DialogResult.OK;
            btnUninstall.Location = new Point(383, 306);
            btnUninstall.Size = new Size(125, 34);
            btnUninstall.FlatStyle = FlatStyle.Flat;
            btnUninstall.FlatAppearance.BorderSize = 0;
            btnUninstall.BackColor = Color.FromArgb(220, 38, 38);
            btnUninstall.ForeColor = Color.White;
            btnUninstall.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
            Controls.Add(btnUninstall);

            AcceptButton = btnUninstall;
            CancelButton = btnCancel;
        }

        private CheckBox CreateOption(string text, bool isChecked, int top)
        {
            CheckBox cb = new CheckBox();
            cb.Text = text;
            cb.Checked = isChecked;
            cb.Location = new Point(24, top);
            cb.Size = new Size(485, 24);
            cb.ForeColor = Color.FromArgb(226, 232, 240);
            Controls.Add(cb);
            return cb;
        }
    }
}
