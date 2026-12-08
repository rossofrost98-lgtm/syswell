// Supernova.exe - запускатель: внутри лежит готовый Supernova (WinHelper.ps1).
// При запуске копирует его в %LOCALAPPDATA%\Supernova\app и запускает Windows PowerShell без окна консоли.
// Сборка: см. build_exe.sh (Linux, mono mcs) или build_exe.bat (Windows, встроенный csc.exe).
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Runtime.InteropServices;

[assembly: AssemblyTitle("Supernova")]
[assembly: AssemblyProduct("Supernova")]
[assembly: AssemblyDescription("Supernova Engine - Advanced System Optimization & Repair")]
[assembly: AssemblyVersion("3.1.3.0")]
[assembly: AssemblyFileVersion("3.1.3.0")]
[assembly: AssemblyInformationalVersion("3.1.3")]

static class SupernovaLauncher
{
    // Версия для автообновления. Меняет инструмент выпуска (tools/make_release.py).
    public const string AppVer = "3.1.3";

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);
    static void ShowError(string text) { MessageBoxW(IntPtr.Zero, text, "Supernova", 0x10); }

    [STAThread]
    static int Main(string[] args)
    {
        // Замер скорости: время запуска exe; окно программы пишет в speed.txt, сколько прошло до его появления.
        try { Environment.SetEnvironmentVariable("SUPERNOVA_T0", DateTime.UtcNow.Ticks.ToString()); } catch { }
        // Portable (флешка): exe с именем *Portable* или папка Supernova_Data рядом — все данные хранятся там.
        string dataRoot = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        bool portable = false;
        try
        {
            string me = Assembly.GetExecutingAssembly().Location;
            string pd = Path.Combine(Path.GetDirectoryName(me), "Supernova_Data");
            if (Path.GetFileName(me).IndexOf("portable", StringComparison.OrdinalIgnoreCase) >= 0 || Directory.Exists(pd))
            {
                Directory.CreateDirectory(pd); dataRoot = pd; portable = true;
                Environment.SetEnvironmentVariable("SUPERNOVA_ROOT", pd);
            }
        }
        catch { }
        // Программа раньше называлась Syswell: папка настроек переезжает в %LOCALAPPDATA%\Supernova (один раз).
        if (!portable) try
        {
            string la = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string oldD = Path.Combine(la, "Syswell"), newD = Path.Combine(la, "Supernova");
            if (Directory.Exists(oldD) && !Directory.Exists(newD)) Directory.Move(oldD, newD);
        }
        catch { }
        try
        {
            if (args.Length >= 1 && string.Equals(args[0], "--apply-update", StringComparison.OrdinalIgnoreCase))
                return SupernovaUpdate.ApplyElevated(Assembly.GetExecutingAssembly().Location, args.Length > 1 ? args[1] : null, AppVer);
            if (args.Length >= 1 && string.Equals(args[0], "--rollback", StringComparison.OrdinalIgnoreCase))
                return SupernovaUpdate.RollbackElevated(Assembly.GetExecutingAssembly().Location);
            byte[] script;
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Supernova.ps1"))
            using (MemoryStream ms = new MemoryStream())
            {
                s.CopyTo(ms);
                script = ms.ToArray();
            }
            string hash;
            using (SHA256 sha = SHA256.Create())
                hash = BitConverter.ToString(sha.ComputeHash(script)).Replace("-", "").Substring(0, 12);

            string dir = Path.Combine(dataRoot, "Supernova", "app");
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, "Supernova-" + hash + ".ps1");
            if (!File.Exists(path) || new FileInfo(path).Length != script.Length)
            {
                // Скрытый файл нельзя перезаписать, поэтому сначала снимаем атрибуты.
                if (File.Exists(path)) File.SetAttributes(path, FileAttributes.Normal);
                File.WriteAllBytes(path, script);
                try { File.SetAttributes(path, FileAttributes.Hidden); } catch { }
            }
            // Старые версии скрипта удаляем, чтобы не копились.
            foreach (string old in Directory.GetFiles(dir, "Supernova-*.ps1"))
                if (!string.Equals(old, path, StringComparison.OrdinalIgnoreCase)) { try { File.SetAttributes(old, FileAttributes.Normal); File.Delete(old); } catch { } }
            // Крупные данные (иконка, базы, recovery) лежат рядом в Supernova.dat — скрипт читает их как данные.
            try {
                using (Stream ds = Assembly.GetExecutingAssembly().GetManifestResourceStream("Supernova.dat"))
                {
                    if (ds != null)
                    {
                        using (MemoryStream dms = new MemoryStream())
                        {
                            ds.CopyTo(dms);
                            byte[] dat = dms.ToArray();
                            string datPath = Path.Combine(dir, "Supernova.dat");
                            if (!File.Exists(datPath) || new FileInfo(datPath).Length != dat.Length)
                            {
                                if (File.Exists(datPath)) File.SetAttributes(datPath, FileAttributes.Normal);
                                File.WriteAllBytes(datPath, dat);
                            }
                        }
                    }
                }
            } catch { }

            string exe = Assembly.GetExecutingAssembly().Location;
            bool selftest = Array.Exists(args, a => string.Equals(a, "--selftest", StringComparison.OrdinalIgnoreCase));
            // Обновление, найденное прошлым запуском, ставится сразу; иначе проверка уходит в фон и запуск не ждёт сеть.
            if (!selftest && SupernovaUpdate.Run(exe, args, AppVer)) return 0;

            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            bool admin = Array.Exists(args, a => string.Equals(a, "--admin", StringComparison.OrdinalIgnoreCase));
            bool check = Array.Exists(args, a => string.Equals(a, "--check", StringComparison.OrdinalIgnoreCase));
            // -ExePath: скрипт знает, где лежит Supernova.exe (для еженедельной проверки и перезапуска).
            // --check: тихая проверка по расписанию, без окна программы, только уведомление.
            string psArgs = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File \"" + path + "\" -ExePath \"" + exe + "\"";
            if (check) psArgs += " -ScheduledCheck";
            if (selftest) psArgs += " -SelfTest";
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
            bool ui = !check && !Array.Exists(args, a => { string l = a.ToLowerInvariant(); return l == "--net" || l == "--tray" || l == "--uninstall"; });
            // Окно программы: читаем поток ошибок PowerShell, чтобы при сбое запуска показать причину.
            System.Text.StringBuilder err = new System.Text.StringBuilder();
            bool readErr = ui && !admin && !selftest;
            if (readErr)
            {
                psi.RedirectStandardError = true;
                try { psi.StandardErrorEncoding = System.Text.Encoding.GetEncoding(SupernovaUpdate.GetOEMCP()); } catch { }
            }
            DateTime t0 = DateTime.Now;
            Process p = Process.Start(psi);
            if (readErr)
            {
                p.ErrorDataReceived += (s2, e2) => { if (e2.Data != null) lock (err) { if (err.Length < 40000) err.AppendLine(e2.Data); } };
                p.BeginErrorReadLine();
            }
            if (selftest)
            {
                // --selftest: проверка перед выпуском. Итог пишется в %LOCALAPPDATA%\Supernova\selftest.txt.
                p.WaitForExit();
                string rep = Path.Combine(dataRoot, "Supernova", "selftest.txt");
                try { File.AppendAllText(rep, "запускатель " + AppVer + ": " + SupernovaUpdate.SelfCheck(AppVer) + "\r\nкод выхода интерфейса: " + p.ExitCode + "\r\n"); } catch { }
                return p.ExitCode;
            }
            // Окно программы после обновления: если оно не откроется, вернётся прошлая версия.
            if (ui)
            {
                bool rolledBack = SupernovaUpdate.Watch(p, exe, AppVer, 90);
                if (!rolledBack && readErr) { SupernovaUpdate.CurrentVer = AppVer; SupernovaUpdate.WatchStart(p, t0, err); }
            }
            // Запускатель закрывается раньше окна (запуск от администратора): даём фоновой проверке обновлений закончить.
            SupernovaUpdate.WaitBackground(15000);
            return 0;
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            if (ex.NativeErrorCode == 1223) return 1; // пользователь нажал «Нет» в окне UAC
            ShowError("Supernova не удалось запустить: " + ex.Message);
            return 1;
        }
        catch (Exception ex)
        {
            ShowError("Supernova не удалось запустить: " + ex.Message);
            return 1;
        }
    }
}
