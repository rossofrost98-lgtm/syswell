// setup_supernova.exe - установщик Supernova для всех пользователей компьютера.
// Внутри лежит готовый Supernova.exe (ресурс "Supernova.exe"). Ставит его в C:\Program Files\Supernova,
// добавляет ярлыки, запись в «Параметры > Приложения» и (по желанию) значок у часов для всех пользователей.
// Ключи: /S - тихая установка с настройками по умолчанию (для массовой раздачи);
//        /uninstall - удаление (с /S - без вопросов).
// Сборка: см. build_setup.bat (Windows) или build_setup.sh (Linux, mono mcs).
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Установка Supernova")]
[assembly: AssemblyProduct("Supernova")]
[assembly: AssemblyDescription("Установщик Supernova Engine - Advanced System Optimization & Repair")]
[assembly: AssemblyVersion("3.1.9.0")]
[assembly: AssemblyFileVersion("3.1.9.0")]
[assembly: AssemblyInformationalVersion("3.1.9")]

static class SupernovaSetup
{
    const string Version = "3.1.9";
    const string UninstKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Supernova";
    const string RunKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run";
    // Юридические документы (соглашение, конфиденциальность) в репозитории программы.
    const string LegalUrl = "https://github.com/rossofrost98-lgtm/syswell/blob/main/docs/legal/";
    static readonly Color Bg = Color.FromArgb(0x0B, 0x0E, 0x0D);
    static readonly Color Card = Color.FromArgb(0x11, 0x15, 0x13);
    static readonly Color Fg = Color.FromArgb(0xE6, 0xEF, 0xEA);
    static readonly Color Muted = Color.FromArgb(0x8C, 0x9A, 0x93);
    static readonly Color Green = Color.FromArgb(0x3D, 0xDC, 0x84);

    static string InstDir { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Supernova"); } }
    static string ExeDst { get { return Path.Combine(InstDir, "Supernova.exe"); } }
    static string StartLnk { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms), "Supernova.lnk"); } }
    static string DeskLnk { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "Supernova.lnk"); } }

    static bool Has(string[] args, params string[] keys)
    {
        foreach (string a in args) foreach (string k in keys) if (string.Equals(a, k, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool silent = Has(args, "/S", "/silent", "/quiet", "-s");
        // Установка в Program Files требует прав администратора: если их нет, перезапускаемся с запросом прав.
        if (!new System.Security.Principal.WindowsPrincipal(System.Security.Principal.WindowsIdentity.GetCurrent()).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator))
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(Assembly.GetExecutingAssembly().Location, string.Join(" ", args));
                psi.UseShellExecute = true; psi.Verb = "runas";
                Process.Start(psi);
                return 0;
            }
            catch (System.ComponentModel.Win32Exception)
            {
                if (!silent) MessageBox.Show("Для установки нужны права администратора. Запустите установщик ещё раз и нажмите «Да».", "Supernova", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }
        }
        try
        {
            if (Has(args, "/uninstall", "--uninstall")) return Uninstall(silent);
            if (silent) { Install(true, false, false); return 0; }
            Application.EnableVisualStyles();
            Application.Run(BuildForm());
            return 0;
        }
        catch (Exception ex)
        {
            if (!silent) MessageBox.Show("Не удалось выполнить установку: " + ex.Message, "Supernova", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    // ---------------- Окно установщика ----------------
    static Form BuildForm()
    {
        bool installed = File.Exists(ExeDst);
        Form f = new Form();
        f.Text = "Установка Supernova " + Version;
        f.ClientSize = new Size(560, 430);
        f.FormBorderStyle = FormBorderStyle.FixedDialog; f.MaximizeBox = false; f.MinimizeBox = false;
        f.StartPosition = FormStartPosition.CenterScreen;
        f.BackColor = Bg; f.ForeColor = Fg; f.Font = new Font("Segoe UI", 10f);
        try { f.Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); } catch { }

        Label title = new Label(); title.Text = "Supernova"; title.Font = new Font("Segoe UI", 24f, FontStyle.Bold); title.ForeColor = Green; title.AutoSize = true; title.Location = new Point(28, 22);
        Label sub = new Label(); sub.Text = installed ? "Supernova уже установлен. Установка обновит его до версии " + Version + "." : "Помощник для обслуживания и исправления Windows. Версия " + Version + ".";
        sub.ForeColor = Muted; sub.Location = new Point(30, 76); sub.Size = new Size(500, 44);

        Panel box = new Panel(); box.BackColor = Card; box.Location = new Point(28, 128); box.Size = new Size(504, 176);
        Label where = new Label(); where.Text = "Папка: " + InstDir + " (для всех пользователей)"; where.ForeColor = Muted; where.Location = new Point(16, 12); where.Size = new Size(476, 22);
        CheckBox cDesk = MakeCheck("Ярлык на рабочем столе", 44, true);
        // Фоновое слежение по умолчанию выключено: человек включает его сам, если хочет (без заранее отмеченных галочек).
        CheckBox cTray = MakeCheck("Значок у часов: следит за ПК и даёт кнопку «Сообщить о проблеме» (запускается вместе с Windows)", 76, false);
        CheckBox cRun = MakeCheck("Запустить Supernova после установки", 120, true);
        cTray.Size = new Size(476, 40);
        box.Controls.AddRange(new Control[] { where, cDesk, cTray, cRun });

        // Условия видны до установки: ссылки на соглашение и политику конфиденциальности.
        LinkLabel legal = new LinkLabel(); legal.Location = new Point(30, 310); legal.Size = new Size(504, 40);
        legal.ForeColor = Muted; legal.LinkColor = Green; legal.ActiveLinkColor = Green; legal.VisitedLinkColor = Green;
        legal.Text = "Нажимая «" + (installed ? "Обновить" : "Установить") + "», вы принимаете Пользовательское соглашение и Политику конфиденциальности.";
        string t1 = "Пользовательское соглашение", t2 = "Политику конфиденциальности";
        legal.Links.Add(legal.Text.IndexOf(t1), t1.Length, LegalUrl + "EULA.ru.md");
        legal.Links.Add(legal.Text.IndexOf(t2), t2.Length, LegalUrl + "PRIVACY.ru.md");
        legal.LinkClicked += delegate(object s, LinkLabelLinkClickedEventArgs e) { try { Process.Start(new ProcessStartInfo((string)e.Link.LinkData) { UseShellExecute = true }); } catch { } };
        Label status = new Label(); status.ForeColor = Muted; status.Location = new Point(30, 352); status.Size = new Size(500, 22);

        Button ok = new Button(); ok.Text = installed ? "Обновить" : "Установить"; ok.Size = new Size(150, 38); ok.Location = new Point(382, 378);
        ok.FlatStyle = FlatStyle.Flat; ok.BackColor = Green; ok.ForeColor = Bg; ok.Font = new Font("Segoe UI", 10f, FontStyle.Bold); ok.FlatAppearance.BorderSize = 0;
        Button cancel = new Button(); cancel.Text = "Отмена"; cancel.Size = new Size(110, 38); cancel.Location = new Point(264, 378);
        cancel.FlatStyle = FlatStyle.Flat; cancel.BackColor = Card; cancel.ForeColor = Fg; cancel.FlatAppearance.BorderColor = Color.FromArgb(0x2A, 0x35, 0x30);
        cancel.Click += delegate { f.Close(); };
        ok.Click += delegate
        {
            ok.Enabled = false; cancel.Enabled = false; status.Text = "Устанавливаю..."; f.Refresh();
            try
            {
                Install(cDesk.Checked, cTray.Checked, cRun.Checked);
                status.ForeColor = Green; status.Text = "Готово. Supernova есть в меню «Пуск»" + (cDesk.Checked ? " и на рабочем столе." : ".");
                ok.Text = "Закрыть"; ok.Enabled = true;
                ok.Click += delegate { f.Close(); };
            }
            catch (Exception ex)
            {
                status.ForeColor = Color.FromArgb(0xF8, 0x71, 0x71); status.Text = "Ошибка: " + ex.Message;
                ok.Enabled = true; cancel.Enabled = true;
            }
        };
        f.AcceptButton = ok; f.CancelButton = cancel;
        // Порядок Tab: галочки, ссылки, «Отмена», «Установить».
        int ti = 0; foreach (Control c in new Control[] { cDesk, cTray, cRun, legal, cancel, ok }) { c.TabIndex = ti++; c.TabStop = true; }
        f.Controls.AddRange(new Control[] { title, sub, box, legal, status, ok, cancel });
        return f;
    }

    static CheckBox MakeCheck(string text, int y, bool on)
    {
        CheckBox c = new CheckBox(); c.Text = text; c.Checked = on; c.ForeColor = Fg; c.Location = new Point(16, y); c.Size = new Size(476, 26);
        return c;
    }

    // ---------------- Установка ----------------
    static void Install(bool desktop, bool tray, bool runAfter)
    {
        StopRunning();
        Directory.CreateDirectory(InstDir);
        byte[] exe;
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Supernova.exe"))
        using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); exe = ms.ToArray(); }
        WriteWithRetry(ExeDst, exe);
        File.WriteAllText(Path.Combine(InstDir, "version.txt"), Version);
        // Копия установщика: через неё работает «Удалить» в «Параметры > Приложения».
        string self = Assembly.GetExecutingAssembly().Location;
        string unin = Path.Combine(InstDir, "uninstall.exe");
        if (!string.Equals(Path.GetFullPath(self), Path.GetFullPath(unin), StringComparison.OrdinalIgnoreCase)) File.Copy(self, unin, true);

        MakeShortcut(StartLnk, ExeDst, "Supernova: проверка и исправление Windows");
        if (desktop) MakeShortcut(DeskLnk, ExeDst, "Supernova"); else TryDelete(DeskLnk);

        using (RegistryKey run = Registry.LocalMachine.CreateSubKey(RunKey))
        {
            if (tray) run.SetValue("Supernova tray", "\"" + ExeDst + "\" --tray");
            else if (run.GetValue("Supernova tray") != null) run.DeleteValue("Supernova tray", false);
        }
        using (RegistryKey k = Registry.LocalMachine.CreateSubKey(UninstKey))
        {
            k.SetValue("DisplayName", "Supernova");
            k.SetValue("DisplayVersion", Version);
            k.SetValue("Publisher", "Supernova");
            k.SetValue("DisplayIcon", ExeDst);
            k.SetValue("InstallLocation", InstDir);
            k.SetValue("UninstallString", "\"" + unin + "\" /uninstall");
            k.SetValue("QuietUninstallString", "\"" + unin + "\" /uninstall /S");
            k.SetValue("EstimatedSize", (int)(exe.Length / 1024) + 400, RegistryValueKind.DWord);
            k.SetValue("NoModify", 1, RegistryValueKind.DWord);
            k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        }
        RemoveOldSyswell();
        // Значок у часов запускаем сразу у текущего пользователя (у остальных он появится при входе).
        if (tray) StartAsUser(ExeDst, "--tray");
        if (runAfter) StartAsUser(ExeDst, "");
    }

    // Старая установка Syswell (до версии 3.0): ярлыки, значок у часов, запись «Удаление программ» и папка.
    static void RemoveOldSyswell()
    {
        string oldDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Syswell");
        foreach (Process p in Process.GetProcessesByName("Syswell"))
        {
            try { if (p.MainModule.FileName.StartsWith(oldDir, StringComparison.OrdinalIgnoreCase)) { p.Kill(); p.WaitForExit(5000); } } catch { }
        }
        TryDelete(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms), "Syswell.lnk"));
        TryDelete(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "Syswell.lnk"));
        try { using (RegistryKey run = Registry.LocalMachine.OpenSubKey(RunKey, true)) { if (run != null && run.GetValue("Syswell tray") != null) run.DeleteValue("Syswell tray", false); } } catch { }
        try { Registry.LocalMachine.DeleteSubKeyTree(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Syswell", false); } catch { }
        if (Directory.Exists(oldDir)) RunHidden("cmd.exe", "/c timeout /t 3 /nobreak >nul & rd /s /q \"" + oldDir + "\"", 0);
    }

    // ---------------- Удаление ----------------
    static int Uninstall(bool silent)
    {
        if (!silent && MessageBox.Show("Удалить Supernova с этого компьютера? Ярлыки и значок у часов тоже будут удалены. Настройки пользователей останутся.", "Supernova", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return 0;
        StopRunning();
        TryDelete(StartLnk); TryDelete(DeskLnk);
        using (RegistryKey run = Registry.LocalMachine.OpenSubKey(RunKey, true)) { if (run != null && run.GetValue("Supernova tray") != null) run.DeleteValue("Supernova tray", false); }
        try { Registry.LocalMachine.DeleteSubKeyTree(UninstKey, false); } catch { }
        foreach (string tn in new string[] { "Supernova weekly check", "Supernova network" }) RunHidden("schtasks.exe", "/delete /tn \"" + tn + "\" /f", 15000);
        // Папку удаляем после выхода: uninstall.exe лежит в ней же.
        RunHidden("cmd.exe", "/c timeout /t 3 /nobreak >nul & rd /s /q \"" + InstDir + "\"", 0);
        if (!silent) MessageBox.Show("Supernova удалена.", "Supernova", MessageBoxButtons.OK, MessageBoxIcon.Information);
        return 0;
    }

    // ---------------- Помощники ----------------
    static void StopRunning()
    {
        foreach (Process p in Process.GetProcessesByName("Supernova"))
        {
            try { if (string.Equals(Path.GetFullPath(p.MainModule.FileName), Path.GetFullPath(ExeDst), StringComparison.OrdinalIgnoreCase)) { p.Kill(); p.WaitForExit(5000); } } catch { }
        }
    }

    static void WriteWithRetry(string path, byte[] data)
    {
        for (int i = 0; ; i++)
        {
            try { File.WriteAllBytes(path, data); return; }
            catch (IOException) { if (i >= 10) throw; System.Threading.Thread.Sleep(500); }
        }
    }

    static void TryDelete(string path) { try { if (File.Exists(path)) File.Delete(path); } catch { } }

    static void RunHidden(string file, string arguments, int waitMs)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(file, arguments);
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            Process p = Process.Start(psi);
            if (waitMs > 0) p.WaitForExit(waitMs);
        }
        catch { }
    }

    // Установщик работает с правами администратора. Чтобы Supernova открылась с обычными правами
    // (как при запуске из меню «Пуск»), запускаем его через Проводник.
    static void StartAsUser(string exe, string arguments)
    {
        try
        {
            if (arguments.Length == 0) { Process.Start("explorer.exe", "\"" + exe + "\""); return; }
            ProcessStartInfo psi = new ProcessStartInfo(exe, arguments);
            psi.UseShellExecute = true;
            Process.Start(psi);
        }
        catch { }
    }

    static void MakeShortcut(string lnk, string target, string description)
    {
        Type t = Type.GetTypeFromProgID("WScript.Shell");
        object shell = Activator.CreateInstance(t);
        object sc = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnk });
        Type st = sc.GetType();
        st.InvokeMember("TargetPath", BindingFlags.SetProperty, null, sc, new object[] { target });
        st.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, sc, new object[] { Path.GetDirectoryName(target) });
        st.InvokeMember("IconLocation", BindingFlags.SetProperty, null, sc, new object[] { target + ",0" });
        st.InvokeMember("Description", BindingFlags.SetProperty, null, sc, new object[] { description });
        st.InvokeMember("Save", BindingFlags.InvokeMethod, null, sc, null);
    }
}
