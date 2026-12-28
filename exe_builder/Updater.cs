using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text.RegularExpressions;
using System.Windows.Forms;

[assembly: AssemblyTitle("Win11 Checkup & Repair - Updater")]
[assembly: AssemblyDescription("Installiert automatisch die neueste Win11-CheckupRepair ZIP-Datei im Hauptordner.")]
[assembly: AssemblyCompany("Win11 Checkup & Repair Suite")]
[assembly: AssemblyProduct("Win11 Checkup & Repair Updater")]
[assembly: AssemblyVersion("1.14.1.0")]
[assembly: AssemblyFileVersion("1.14.1.0")]

namespace Win11CheckupRepairUpdater
{
    static class Program
    {
        private static readonly string[] PreservedTopFolders = new string[] {
            "config", "Reports", "_update_backup"
        };

        private static readonly string[] PreservedExtensions = new string[] {
            ".zip", ".lnk"
        };

        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string caption = "Win11 Checkup & Repair — Updater";
            bool autoMode = false;
            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    if (string.Equals(args[i], "-Auto", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(args[i], "/Auto", StringComparison.OrdinalIgnoreCase))
                    {
                        autoMode = true;
                    }
                }
            }

            try
            {
                // 1. Neueste ZIP im Hauptordner suchen
                string zipPath = FindNewestZip(baseDir);
                if (zipPath == null)
                {
                    if (!autoMode)
                    {
                        MessageBox.Show(
                            "Keine Update-ZIP im Hauptordner gefunden!\n\n" +
                            "Bitte lege die neue Datei (z. B. Win11-CheckupRepair_v1.14.1.zip)\n" +
                            "direkt in diesen Ordner:\n" + baseDir,
                            caption,
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Information
                        );
                    }
                    return 1;
                }

                string zipName = Path.GetFileName(zipPath);

                // 2. Zuerst bestätigen (außer bei -Auto aus der Suite heraus)
                string targetExe = Path.Combine(baseDir, "Win11CheckupRepair.exe");
                if (!autoMode)
                {
                    DialogResult confirm = MessageBox.Show(
                        "Gefundenes Update:\n  " + zipName + "\n\n" +
                        "Jetzt in diesen Ordner installieren?\n  " + baseDir + "\n\n" +
                        "Ablauf:\n" +
                        "• Falls Win11CheckupRepair läuft (auch im Tray), wird es automatisch geschlossen\n" +
                        "• config\\ & Reports\\ bleiben komplett erhalten\n" +
                        "• Backup der alten Dateien in _update_backup\\\n" +
                        "• Nach dem Update startet Win11CheckupRepair.exe automatisch minimiert im Tray neu",
                        caption,
                        MessageBoxButtons.YesNo,
                        MessageBoxIcon.Question
                    );
                    if (confirm != DialogResult.Yes)
                    {
                        return 0;
                    }
                }

                // 3. Laufende Instanz sauber beenden (Win11CheckupRepair.exe + zugehörige PowerShell-GUI im Tray)
                StopRunningSuiteInstances(baseDir);
                int waitTries = 0;
                while (IsFileLocked(targetExe) && waitTries < 10)
                {
                    System.Threading.Thread.Sleep(500);
                    waitTries++;
                }
                while (IsFileLocked(targetExe))
                {
                    DialogResult retryRes = MessageBox.Show(
                        "Win11CheckupRepair.exe scheint noch gesperrt zu sein.\n\n" +
                        "Bitte schließe das Programm manuell (Tray -> Beenden) und klicke auf 'Wiederholen'.",
                        caption,
                        MessageBoxButtons.RetryCancel,
                        MessageBoxIcon.Warning
                    );
                    if (retryRes != DialogResult.Retry)
                    {
                        return 2;
                    }
                    StopRunningSuiteInstances(baseDir);
                }

                // 4. In temporären Ordner entpacken
                string tempDir = Path.Combine(Path.GetTempPath(), "Win11CR_Update_" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tempDir);

                int updatedCount = 0;
                int skippedCount = 0;
                string backupDir = Path.Combine(baseDir, "_update_backup\\" + DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss"));
                bool backupCreated = false;

                try
                {
                    ZipFile.ExtractToDirectory(zipPath, tempDir);

                    // Falls ZIP einen einzelnen Hauptordner (z.B. Win11-CheckupRepair\) enthält, diesen als Quelle nutzen
                    string sourceRoot = tempDir;
                    string[] subDirs = Directory.GetDirectories(tempDir);
                    string[] rootFiles = Directory.GetFiles(tempDir);
                    if (subDirs.Length == 1 && rootFiles.Length == 0)
                    {
                        sourceRoot = subDirs[0];
                    }

                    string[] allFiles = Directory.GetFiles(sourceRoot, "*", SearchOption.AllDirectories);
                    foreach (string srcFile in allFiles)
                    {
                        string relPath = GetRelativePath(sourceRoot, srcFile);
                        if (ShouldSkipRelativePath(relPath))
                        {
                            skippedCount++;
                            continue;
                        }

                        string destFile = Path.Combine(baseDir, relPath);
                        string destFolder = Path.GetDirectoryName(destFile);
                        if (!string.IsNullOrEmpty(destFolder) && !Directory.Exists(destFolder))
                        {
                            Directory.CreateDirectory(destFolder);
                        }

                        // Backup der bisherigen Datei anlegen
                        if (File.Exists(destFile))
                        {
                            string bkpFile = Path.Combine(backupDir, relPath);
                            string bkpFolder = Path.GetDirectoryName(bkpFile);
                            if (!string.IsNullOrEmpty(bkpFolder) && !Directory.Exists(bkpFolder))
                            {
                                Directory.CreateDirectory(bkpFolder);
                            }
                            File.Copy(destFile, bkpFile, true);
                            backupCreated = true;
                        }

                        File.Copy(srcFile, destFile, true);
                        updatedCount++;
                    }
                }
                finally
                {
                    try
                    {
                        if (Directory.Exists(tempDir))
                        {
                            Directory.Delete(tempDir, true);
                        }
                    }
                    catch { }
                }

                // 5. Win11CheckupRepair.exe & Uninstall.exe automatisch mit neuer Version neu kompilieren
                string rebuildNote = "Nicht neu kompiliert";
                string cscExe = FindCscExe();
                string csLauncher = Path.Combine(baseDir, "exe_builder\\Launcher.cs");
                string csUninst = Path.Combine(baseDir, "exe_builder\\Uninstaller.cs");
                string uninstExe = Path.Combine(baseDir, "Uninstall.exe");
                string icoFile = Path.Combine(baseDir, "exe_builder\\app.ico");
                string manFile = Path.Combine(baseDir, "exe_builder\\app.manifest");

                if (cscExe != null && File.Exists(csLauncher) && File.Exists(icoFile) && File.Exists(manFile))
                {
                    if (TryCompileLauncher(cscExe, targetExe, csLauncher, icoFile, manFile))
                    {
                        rebuildNote = "Win11CheckupRepair.exe erfolgreich neu erstellt!";
                    }
                    else
                    {
                        rebuildNote = "EXE-Neubau fehlgeschlagen — bitte Build_EXE.bat manuell starten.";
                    }
                }
                if (cscExe != null && File.Exists(csUninst) && File.Exists(icoFile) && File.Exists(manFile))
                {
                    if (TryCompileWithDrawing(cscExe, uninstExe, csUninst, icoFile, manFile))
                    {
                        rebuildNote += "\n  Uninstall.exe ebenfalls aktualisiert!";
                    }
                }

                // 6. Optional alte ZIP entfernen (im -Auto-Modus direkt ohne Rückfrage)
                if (autoMode)
                {
                    try { File.Delete(zipPath); } catch { }
                }
                else
                {
                    DialogResult delZip = MessageBox.Show(
                        "Update erfolgreich abgeschlossen!\n\n" +
                        "• Quelle: " + zipName + "\n" +
                        "• Aktualisierte Dateien: " + updatedCount + " (übersprungen: " + skippedCount + ")\n" +
                        "• Backup: " + (backupCreated ? backupDir : "keines nötig") + "\n" +
                        "• EXEs: " + rebuildNote + "\n\n" +
                        "Update-ZIP (" + zipName + ") jetzt entfernen?\n" +
                        "(Danach wird Win11CheckupRepair.exe automatisch minimiert im Tray neu gestartet.)",
                        caption,
                        MessageBoxButtons.YesNo,
                        MessageBoxIcon.Information
                    );
                    if (delZip == DialogResult.Yes)
                    {
                        try { File.Delete(zipPath); } catch { }
                    }
                }

                // 7. Nach erfolgreichem Update automatisch minimiert im Tray neu starten!
                if (File.Exists(targetExe))
                {
                    ProcessStartInfo psi = new ProcessStartInfo();
                    psi.FileName = targetExe;
                    psi.Arguments = "-StartMinimized";
                    psi.WorkingDirectory = baseDir;
                    psi.UseShellExecute = true;
                    Process.Start(psi);
                }

                return 0;
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "Fehler beim Update:\n\n" + ex.Message,
                    caption,
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return 99;
            }
        }

        private static string FindNewestZip(string dir)
        {
            string[] zips = Directory.GetFiles(dir, "Win11-CheckupRepair*.zip", SearchOption.TopDirectoryOnly);
            if (zips.Length == 0)
            {
                zips = Directory.GetFiles(dir, "*.zip", SearchOption.TopDirectoryOnly);
            }
            if (zips.Length == 0) return null;

            string best = null;
            Version bestVer = new Version(0, 0, 0, 0);
            DateTime bestTime = DateTime.MinValue;

            Regex verRe = new Regex(@"_v(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?", RegexOptions.IgnoreCase);
            foreach (string z in zips)
            {
                string name = Path.GetFileName(z);
                Version curVer = new Version(0, 0, 0, 0);
                Match m = verRe.Match(name);
                if (m.Success)
                {
                    int maj = int.Parse(m.Groups[1].Value);
                    int min = int.Parse(m.Groups[2].Value);
                    int bld = int.Parse(m.Groups[3].Value);
                    int rev = m.Groups[4].Success ? int.Parse(m.Groups[4].Value) : 0;
                    curVer = new Version(maj, min, bld, rev);
                }
                DateTime curTime = File.GetLastWriteTimeUtc(z);

                if (best == null || curVer > bestVer || (curVer == bestVer && curTime > bestTime))
                {
                    best = z;
                    bestVer = curVer;
                    bestTime = curTime;
                }
            }
            return best;
        }

        private static bool ShouldSkipRelativePath(string relPath)
        {
            string normalized = relPath.Replace('/', '\\').TrimStart('\\');
            string[] parts = normalized.Split('\\');
            if (parts.Length == 0) return true;

            string top = parts[0];
            foreach (string preserved in PreservedTopFolders)
            {
                if (string.Equals(top, preserved, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            string fileName = Path.GetFileName(normalized);
            if (string.Equals(fileName, "Updater.exe", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            string ext = Path.GetExtension(fileName);
            foreach (string pExt in PreservedExtensions)
            {
                if (string.Equals(ext, pExt, StringComparison.OrdinalIgnoreCase))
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
            catch (IOException)
            {
                return true;
            }
            catch
            {
                return false;
            }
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

        private static void StopRunningSuiteInstances(string baseDir)
        {
            // 1) Eventuell laufende Launcher-EXE beenden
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

            // 2) Laufende PowerShell-GUI-Instanz (auch im Infobereich/Tray!) gezielt anhand von Pfad beenden
            try
            {
                string scriptPath = Path.GetFullPath(Path.Combine(baseDir, "Win11CheckupRepair.ps1"));
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = "powershell.exe";
                psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"$sp=$env:WIN11CR_SCRIPT_PATH; Get-CimInstance Win32_Process -Filter \\\"Name='powershell.exe'\\\" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($sp,[StringComparison]::OrdinalIgnoreCase) -ge 0 } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }\"";
                psi.EnvironmentVariables["WIN11CR_SCRIPT_PATH"] = scriptPath;
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                using (Process kp = Process.Start(psi))
                {
                    if (kp != null) kp.WaitForExit(10000);
                }
            }
            catch { }
        }

        private static bool TryCompileWithDrawing(string cscExe, string outExe, string csFile, string icoFile, string manFile)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = cscExe;
                psi.Arguments = string.Format(
                    "/nologo /target:winexe /optimize+ /codepage:65001 /out:\"{0}\" /win32icon:\"{1}\" /win32manifest:\"{2}\" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.dll \"{3}\"",
                    outExe, icoFile, manFile, csFile
                );
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;

                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit(30000);
                    return (p.HasExited && p.ExitCode == 0);
                }
            }
            catch
            {
                return false;
            }
        }

        private static bool TryCompileLauncher(string cscExe, string outExe, string csFile, string icoFile, string manFile)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = cscExe;
                psi.Arguments = string.Format(
                    "/nologo /target:winexe /optimize+ /codepage:65001 /out:\"{0}\" /win32icon:\"{1}\" /win32manifest:\"{2}\" /r:System.Windows.Forms.dll /r:System.dll \"{3}\"",
                    outExe, icoFile, manFile, csFile
                );
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;

                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit(30000);
                    return (p.HasExited && p.ExitCode == 0);
                }
            }
            catch
            {
                return false;
            }
        }
    }
}
