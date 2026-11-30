// Syswell.exe - запускатель: внутри лежит готовый Syswell (WinHelper.ps1).
// При запуске копирует его в %LOCALAPPDATA%\Syswell\app и запускает Windows PowerShell без окна консоли.
// Сборка: см. build_exe.sh (Linux, mono mcs) или build_exe.bat (Windows, встроенный csc.exe).
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Runtime.InteropServices;

[assembly: AssemblyTitle("Syswell")]
[assembly: AssemblyProduct("Syswell")]
[assembly: AssemblyDescription("Syswell - помощник для исправления ошибок Windows 10/11")]
[assembly: AssemblyVersion("2.1.2.0")]
[assembly: AssemblyFileVersion("2.1.2.0")]
[assembly: AssemblyInformationalVersion("2.1.2")]

static class SyswellLauncher
{
    // Версия для автообновления. Меняет инструмент выпуска (tools/make_release.py).
    public const string AppVer = "2.1.2";

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);
    static void ShowError(string text) { MessageBoxW(IntPtr.Zero, text, "Syswell", 0x10); }

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            if (args.Length >= 1 && string.Equals(args[0], "--apply-update", StringComparison.OrdinalIgnoreCase))
                return SyswellUpdate.ApplyElevated(Assembly.GetExecutingAssembly().Location, args.Length > 1 ? args[1] : null, AppVer);
            byte[] script;
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Syswell.ps1"))
            using (MemoryStream ms = new MemoryStream())
            {
                s.CopyTo(ms);
                script = ms.ToArray();
            }
            string hash;
            using (SHA256 sha = SHA256.Create())
                hash = BitConverter.ToString(sha.ComputeHash(script)).Replace("-", "").Substring(0, 12);

            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Syswell", "app");
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, "Syswell-" + hash + ".ps1");
            if (!File.Exists(path) || new FileInfo(path).Length != script.Length)
            {
                // Скрытый файл нельзя перезаписать, поэтому сначала снимаем атрибуты.
                if (File.Exists(path)) File.SetAttributes(path, FileAttributes.Normal);
                File.WriteAllBytes(path, script);
                try { File.SetAttributes(path, FileAttributes.Hidden); } catch { }
            }
            // Старые версии скрипта удаляем, чтобы не копились.
            foreach (string old in Directory.GetFiles(dir, "Syswell-*.ps1"))
                if (!string.Equals(old, path, StringComparison.OrdinalIgnoreCase)) { try { File.SetAttributes(old, FileAttributes.Normal); File.Delete(old); } catch { } }

            string exe = Assembly.GetExecutingAssembly().Location;
            // Сначала быстрая проверка обновлений (не дольше ~2.5 с), потом запуск.
            if (SyswellUpdate.Run(exe, args, AppVer)) return 0;

            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            bool admin = Array.Exists(args, a => string.Equals(a, "--admin", StringComparison.OrdinalIgnoreCase));
            bool check = Array.Exists(args, a => string.Equals(a, "--check", StringComparison.OrdinalIgnoreCase));
            // -ExePath: скрипт знает, где лежит Syswell.exe (для еженедельной проверки и перезапуска).
            // --check: тихая проверка по расписанию, без окна программы, только уведомление.
            string psArgs = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File \"" + path + "\" -ExePath \"" + exe + "\"";
            if (check) psArgs += " -ScheduledCheck";
            // --net: сетевое обслуживание по расписанию; --tray: значок у часов; --uninstall: удаление.
            if (Array.Exists(args, a => string.Equals(a, "--net", StringComparison.OrdinalIgnoreCase))) psArgs += " -StartPro -NetAuto";
            if (Array.Exists(args, a => string.Equals(a, "--tray", StringComparison.OrdinalIgnoreCase))) psArgs += " -Tray";
            if (Array.Exists(args, a => string.Equals(a, "--uninstall", StringComparison.OrdinalIgnoreCase))) psArgs += " -Uninstall";
            ProcessStartInfo psi = new ProcessStartInfo(ps, psArgs);
            if (admin)
            {
                // Запуск от администратора требует ShellExecute; окно консоли прячет -WindowStyle Hidden.
                psi.UseShellExecute = true;
                psi.Verb = "runas";
                psi.WindowStyle = ProcessWindowStyle.Hidden;
            }
            else
            {
                // CreateNoWindow: консоль создаётся без окна (и в Windows 11 не открывается Терминал).
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
            }
            psi.WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory;
            Process.Start(psi);
            return 0;
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            if (ex.NativeErrorCode == 1223) return 1; // пользователь нажал «Нет» в окне UAC
            ShowError("Syswell не удалось запустить: " + ex.Message);
            return 1;
        }
        catch (Exception ex)
        {
            ShowError("Syswell не удалось запустить: " + ex.Message);
            return 1;
        }
    }
}
