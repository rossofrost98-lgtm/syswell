// Проверка обновлений при запуске Syswell.exe (до запуска самой программы).
// 1. Читает version.json (адрес из UpdateKey.DefaultUrl или из settings.json -> UpdateUrl).
//    На всю проверку отведено не больше ~2.5 секунд: нет интернета или сайт медленный - Syswell просто запускается.
// 2. Если версия новее, проверяет подпись version.json открытым ключом, зашитым в exe
//    (подделать обновление без закрытого ключа нельзя, даже захватив сайт или репозиторий).
// 3. Скачивает Syswell.exe с окном прогресса, сверяет размер и SHA-256, подменяет файл и запускает новую версию.
// Любая ошибка = запуск текущей версии, программа никогда не ломается из-за обновления.
// Синтаксис C# 5: собирается и встроенным в Windows csc.exe.
using System;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

static class SyswellUpdate
{
    public const int CheckTimeoutMs = 2500;

    public sealed class Manifest
    {
        public string Version, Exe, Sha256, Notes, Sig;
        public long Size;
    }

    static string CfgPath()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Syswell", "settings.json");
    }

    // settings.json пишет PowerShell (ConvertTo-Json); полноценный разбор не нужен - достаём два поля.
    static string CfgString(string json, string key)
    {
        Match m = Regex.Match(json, "\"" + key + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
        return m.Success ? Unescape(m.Groups[1].Value) : null;
    }
    static bool CfgFalse(string json, string key)
    {
        return Regex.IsMatch(json, "\"" + key + "\"\\s*:\\s*false", RegexOptions.IgnoreCase);
    }

    static string Unescape(string s)
    {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (c != '\\' || i + 1 >= s.Length) { sb.Append(c); continue; }
            char n = s[++i];
            if (n == 'n') sb.Append('\n');
            else if (n == 'r') sb.Append('\r');
            else if (n == 't') sb.Append('\t');
            else if (n == 'u' && i + 4 < s.Length) { sb.Append((char)int.Parse(s.Substring(i + 1, 4), NumberStyles.HexNumber)); i += 4; }
            else sb.Append(n);
        }
        return sb.ToString();
    }

    public static Manifest ParseManifest(string json)
    {
        Manifest m = new Manifest();
        m.Version = CfgString(json, "version");
        m.Exe = CfgString(json, "exe");
        m.Sha256 = CfgString(json, "sha256");
        m.Notes = CfgString(json, "notes") ?? "";
        m.Sig = CfgString(json, "sig");
        Match sz = Regex.Match(json, "\"size\"\\s*:\\s*(\\d+)");
        m.Size = sz.Success ? long.Parse(sz.Groups[1].Value) : 0;
        return m;
    }

    // Строка, которую подписывает инструмент выпуска (tools/make_release.py или build/Release.ps1).
    public static string SignedText(string version, string sha256, long size, string exe)
    {
        return "syswell-update|1|" + version + "|" + sha256.ToLowerInvariant() + "|" + size.ToString(CultureInfo.InvariantCulture) + "|" + exe;
    }

    public static bool VerifySig(Manifest m, string publicKeyXml)
    {
        if (string.IsNullOrEmpty(publicKeyXml) || string.IsNullOrEmpty(m.Sig) || string.IsNullOrEmpty(m.Sha256) || string.IsNullOrEmpty(m.Exe) || string.IsNullOrEmpty(m.Version) || m.Size <= 0) return false;
        try
        {
            byte[] data = Encoding.UTF8.GetBytes(SignedText(m.Version, m.Sha256, m.Size, m.Exe));
            byte[] sig = Convert.FromBase64String(m.Sig);
            using (RSACryptoServiceProvider rsa = new RSACryptoServiceProvider())
            {
                rsa.PersistKeyInCsp = false;
                rsa.FromXmlString(publicKeyXml);
                using (SHA256 sha = SHA256.Create())
                    return rsa.VerifyHash(sha.ComputeHash(data), CryptoConfig.MapNameToOID("SHA256"), sig);
            }
        }
        catch { return false; }
    }

    public static int[] ParseVer(string v)
    {
        int[] r = new int[4];
        if (v == null) return r;
        string[] p = Regex.Replace(v, "[^0-9.]", "").Split(new[] { '.' }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < 4 && i < p.Length; i++) { int x; int.TryParse(p[i], out x); r[i] = x; }
        return r;
    }
    public static int CompareVer(string a, string b)
    {
        int[] x = ParseVer(a), y = ParseVer(b);
        for (int i = 0; i < 4; i++) if (x[i] != y[i]) return x[i] < y[i] ? -1 : 1;
        return 0;
    }

    static void Tls()
    {
        try { ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; } catch { }
    }

    static string FetchText(string url, int timeoutMs)
    {
        HttpWebRequest r = (HttpWebRequest)WebRequest.Create(url);
        r.Timeout = timeoutMs; r.ReadWriteTimeout = timeoutMs;
        r.UserAgent = "Syswell-Updater";
        r.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
        r.Headers[HttpRequestHeader.CacheControl] = "no-cache";
        using (HttpWebResponse resp = (HttpWebResponse)r.GetResponse())
        using (Stream s = resp.GetResponseStream())
        using (MemoryStream ms = new MemoryStream())
        {
            byte[] buf = new byte[8192]; int n;
            while ((n = s.Read(buf, 0, buf.Length)) > 0)
            {
                ms.Write(buf, 0, n);
                if (ms.Length > 64 * 1024) throw new IOException("version.json слишком большой");
            }
            return Encoding.UTF8.GetString(ms.ToArray()).TrimStart(new char[] { '\uFEFF' });
        }
    }

    static void Log(string msg)
    {
        try
        {
            string p = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Syswell", "update.log");
            Directory.CreateDirectory(Path.GetDirectoryName(p));
            if (File.Exists(p) && new FileInfo(p).Length > 256 * 1024) File.Delete(p);
            File.AppendAllText(p, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + "\r\n", Encoding.UTF8);
        }
        catch { }
    }

    static void CleanupOld(string exe)
    {
        string old = exe + ".old";
        if (!File.Exists(old)) return;
        // Старая версия могла ещё не закрыться: пробуем несколько раз в фоне.
        Thread t = new Thread(() =>
        {
            for (int i = 0; i < 20; i++) { try { File.Delete(old); return; } catch { Thread.Sleep(500); } }
        });
        t.IsBackground = true; t.Start();
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern bool MoveFileEx(string from, string to, int flags);

    static string ResolveUrl()
    {
        string url = UpdateKey.DefaultUrl;
        string cfg = "";
        try { if (File.Exists(CfgPath())) cfg = File.ReadAllText(CfgPath()); } catch { }
        if (CfgFalse(cfg, "AutoUpdate")) return null;
        string u = CfgString(cfg, "UpdateUrl");
        if (!string.IsNullOrEmpty(u)) url = u.Trim();
        if (string.IsNullOrEmpty(url) || !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return null;
        return url;
    }

    // Подписанное описание новой версии или null (нет новее, нет ответа, подпись не та).
    static Manifest GetNewer(string url, string currentVersion)
    {
        // Жёсткий предел: проверка идёт в отдельном потоке, ждём не дольше CheckTimeoutMs.
        string json = null; Exception err = null;
        Thread th = new Thread(() =>
        {
            try { Tls(); json = FetchText(url, CheckTimeoutMs); } catch (Exception ex) { err = ex; }
        });
        th.IsBackground = true; th.Start();
        if (!th.Join(CheckTimeoutMs + 300) || json == null)
        {
            Log("проверка пропущена: " + (err != null ? err.Message : "нет ответа за " + CheckTimeoutMs + " мс"));
            return null;
        }
        Manifest m = ParseManifest(json);
        if (CompareVer(m.Version, currentVersion) <= 0) return null;
        if (!VerifySig(m, UpdateKey.PublicKeyXml))
        {
            Log("версия " + m.Version + " отклонена: подпись version.json не подходит");
            return null;
        }
        if (!m.Exe.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return null;
        return m;
    }

    static bool Writable(string dir)
    {
        try { string probe = Path.Combine(dir, ".syswell_w"); File.WriteAllText(probe, "1"); File.Delete(probe); return true; }
        catch { return false; }
    }

    // Скачать, сверить и подменить exe. true = файл заменён.
    static bool Apply(string exe, Manifest m, string currentVersion, bool elevated)
    {
        string tmp = exe + ".new";
        if (!UpdateForm.Download(m.Exe, tmp, m.Size, m.Version, m.Notes))
        {
            Log("версия " + m.Version + " не скачана (отмена, обрыв или размер не совпадает)");
            TryDelete(tmp); return false;
        }
        string hash;
        using (FileStream fs = File.OpenRead(tmp))
        using (SHA256 sha = SHA256.Create())
            hash = BitConverter.ToString(sha.ComputeHash(fs)).Replace("-", "").ToLowerInvariant();
        if (new FileInfo(tmp).Length != m.Size || hash != m.Sha256.ToLowerInvariant())
        {
            Log("версия " + m.Version + " отклонена: файл не совпадает с подписанным (sha256)");
            TryDelete(tmp); return false;
        }
        // Работающий exe Windows разрешает переименовать, но не перезаписать.
        string old = exe + ".old";
        TryDelete(old);
        if (File.Exists(old)) old = exe + "." + DateTime.Now.ToString("yyyyMMddHHmmss") + ".old";
        File.Move(exe, old);
        try { File.Move(tmp, exe); }
        catch { File.Move(old, exe); TryDelete(tmp); throw; }
        // Старый файл ещё занят запущенной копией: от администратора просим Windows удалить его при перезагрузке.
        if (elevated) { try { MoveFileEx(old, null, 4); } catch { } }
        Log("обновлено: " + currentVersion + " -> " + m.Version + (elevated ? " (с правами администратора)" : ""));
        return true;
    }

    static void StartNew(string exe, string[] args)
    {
        StringBuilder sb = new StringBuilder("--updated");
        foreach (string a in args) sb.Append(" \"").Append(a.Replace("\"", "")).Append('"');
        ProcessStartInfo psi = new ProcessStartInfo(exe, sb.ToString());
        psi.UseShellExecute = false;
        psi.WorkingDirectory = Path.GetDirectoryName(exe);
        Process.Start(psi);
    }

    // Режим «--apply-update <url>»: Syswell установлен в Program Files, обновление ставит копия с правами администратора.
    public static int ApplyElevated(string exe, string url, string currentVersion)
    {
        try
        {
            if (string.IsNullOrEmpty(url) || !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return 2;
            Manifest m = GetNewer(url, currentVersion);
            if (m == null) return 3;
            return Apply(exe, m, currentVersion, true) ? 0 : 4;
        }
        catch (Exception ex) { Log("ошибка обновления (администратор): " + ex.Message); return 5; }
    }

    // true = запущена новая версия, текущий процесс должен завершиться.
    public static bool Run(string exe, string[] args, string currentVersion)
    {
        try
        {
            CleanupOld(exe);
            foreach (string a in args)
            {
                string l = a.ToLowerInvariant();
                if (l == "--updated" || l == "--no-update" || l == "--check" || l == "--net" || l == "--uninstall" || l == "--tray") return false;
            }
            string url = ResolveUrl();
            if (url == null) return false;
            Manifest m = GetNewer(url, currentVersion);
            if (m == null) return false;
            string dir = Path.GetDirectoryName(exe);
            if (Writable(dir))
            {
                if (!Apply(exe, m, currentVersion, false)) return false;
            }
            else
            {
                // Program Files: Windows один раз спросит разрешение (UAC), только когда есть новая версия.
                // Отказ или нет прав администратора - просто запускается текущая версия.
                ProcessStartInfo psi = new ProcessStartInfo(exe, "--apply-update \"" + url + "\"");
                psi.UseShellExecute = true; psi.Verb = "runas";
                Process p;
                try { p = Process.Start(psi); }
                catch (Exception ex) { Log("обновление " + m.Version + " отложено: " + ex.Message); return false; }
                if (p == null) return false;
                p.WaitForExit();
                if (p.ExitCode != 0) { Log("обновление " + m.Version + " не установлено (код " + p.ExitCode + ")"); return false; }
            }
            StartNew(exe, args);
            return true;
        }
        catch (Exception ex)
        {
            Log("ошибка обновления: " + ex.Message);
            return false;
        }
    }

    static void TryDelete(string p) { try { if (File.Exists(p)) File.Delete(p); } catch { } }
}

// Небольшое окно с прогрессом скачивания и кнопкой «Пропустить».
sealed class UpdateForm : Form
{
    readonly ProgressBar bar = new ProgressBar();
    readonly Label lbl = new Label();
    volatile bool cancel;
    bool ok;

    UpdateForm(string version, string notes)
    {
        Text = "Syswell";
        FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(420, 150);
        BackColor = Color.FromArgb(18, 24, 21); ForeColor = Color.FromArgb(230, 239, 234);
        Font = new Font("Segoe UI", 10f);
        try { Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); } catch { }
        Label h = new Label();
        h.Text = "Обновляю Syswell до версии " + version; h.Font = new Font("Segoe UI", 12f, FontStyle.Bold);
        h.ForeColor = Color.FromArgb(61, 220, 132); h.SetBounds(16, 12, 390, 26);
        lbl.Text = string.IsNullOrEmpty(notes) ? "Скачивание..." : notes; lbl.SetBounds(16, 42, 390, 40);
        lbl.ForeColor = Color.FromArgb(140, 154, 147);
        bar.SetBounds(16, 88, 388, 16); bar.Maximum = 1000;
        Button b = new Button(); b.Text = "Пропустить"; b.SetBounds(304, 112, 100, 28);
        b.FlatStyle = FlatStyle.Flat; b.ForeColor = ForeColor;
        b.Click += (s, e) => { cancel = true; Close(); };
        Controls.AddRange(new Control[] { h, lbl, bar, b });
    }

    public static bool Download(string url, string path, long size, string version, string notes)
    {
        Application.EnableVisualStyles();
        UpdateForm f = new UpdateForm(version, notes);
        f.Shown += (s, e) =>
        {
            Thread t = new Thread(() =>
            {
                bool r = false;
                try { r = f.Fetch(url, path, size); } catch { r = false; }
                try { f.BeginInvoke((MethodInvoker)(() => { f.ok = r && !f.cancel; f.Close(); })); } catch { }
            });
            t.IsBackground = true; t.Start();
        };
        Application.Run(f);
        return f.ok;
    }

    bool Fetch(string url, string path, long size)
    {
        HttpWebRequest r = (HttpWebRequest)WebRequest.Create(url);
        r.Timeout = 15000; r.ReadWriteTimeout = 20000; r.UserAgent = "Syswell-Updater";
        using (HttpWebResponse resp = (HttpWebResponse)r.GetResponse())
        using (Stream s = resp.GetResponseStream())
        using (FileStream fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            byte[] buf = new byte[65536]; int n; long got = 0;
            while ((n = s.Read(buf, 0, buf.Length)) > 0)
            {
                if (cancel) return false;
                fs.Write(buf, 0, n); got += n;
                if (got > size) return false;
                int v = (int)(got * 1000 / Math.Max(1, size));
                try { BeginInvoke((MethodInvoker)(() => { bar.Value = Math.Min(1000, v); })); } catch { }
            }
            return got == size;
        }
    }
}
