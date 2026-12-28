using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("Windows 11 Checkup & Repair Suite")]
[assembly: AssemblyDescription("Starter für die Windows 11 Checkup & Repair Suite")]
[assembly: AssemblyProduct("Windows 11 Checkup & Repair Suite")]
[assembly: AssemblyVersion("1.14.0.0")]
[assembly: AssemblyFileVersion("1.14.0.0")]

namespace Win11CheckupRepair
{
    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string psScript = Path.Combine(baseDir, "Win11CheckupRepair.ps1");

            if (!File.Exists(psScript))
            {
                MessageBox.Show(
                    "Win11CheckupRepair.ps1 wurde im selben Ordner nicht gefunden!\n\nErwarteter Pfad:\n" + psScript +
                    "\n\nHinweis: Bitte erstelle eine Verknuepfung auf dem Desktop statt nur die .exe allein zu verschieben.",
                    "Windows 11 Checkup & Repair Suite",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return 1;
            }

            string sysDir = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string psExe = Path.Combine(sysDir, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(psExe))
            {
                psExe = "powershell.exe";
            }

            StringBuilder argBuilder = new StringBuilder();
            bool isCli = false;
            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], "-Cli", StringComparison.OrdinalIgnoreCase))
                {
                    isCli = true;
                }
            }

            argBuilder.Append("-NoProfile -ExecutionPolicy Bypass");
            if (!isCli)
            {
                argBuilder.Append(" -WindowStyle Hidden");
            }
            argBuilder.Append(" -File \"");
            argBuilder.Append(psScript.Replace("\"", "\\\""));
            argBuilder.Append("\"");

            for (int i = 0; i < args.Length; i++)
            {
                argBuilder.Append(" ");
                string a = args[i];
                if (a.IndexOf(' ') >= 0 && !(a.StartsWith("\"") && a.EndsWith("\"")))
                {
                    argBuilder.Append("\"" + a + "\"");
                }
                else
                {
                    argBuilder.Append(a);
                }
            }

            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psExe;
                psi.Arguments = argBuilder.ToString();
                psi.WorkingDirectory = baseDir;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = !isCli;
                psi.WindowStyle = isCli ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden;

                Process.Start(psi);
                return 0;
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "Fehler beim Starten von PowerShell:\n\n" + ex.Message,
                    "Windows 11 Checkup & Repair Suite",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
                return 2;
            }
        }
    }
}
