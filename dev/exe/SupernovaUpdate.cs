// Проверка обновлений при запуске Supernova.exe (до запуска самой программы).
// 1. Читает version.json (адрес из UpdateKey.DefaultUrl или из settings.json -> UpdateUrl).
//    Проверка ждёт ответа не дольше ~2.5 секунд: успела - новая версия ставится сразу; нет -
//    найденная версия запоминается (update_found.json) и ставится при следующем запуске Supernova.exe.
// 2. Если версия новее, проверяет подпись version.json открытым ключом, зашитым в exe
//    (подделать обновление без закрытого ключа нельзя, даже захватив сайт или репозиторий).
// 3. Скачивает Supernova.exe с окном прогресса, сверяет размер и SHA-256, подменяет файл и запускает новую версию.
// Любая ошибка = запуск текущей версии, программа никогда не ломается из-за обновления.
// 4. Откат: прошлая версия остаётся рядом (Supernova.exe.old). Если новая версия не открыла окно за 90 с,
//    запускатель возвращает прошлую и больше не предлагает эту версию (update_skip.txt).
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

static class SupernovaUpdate
{
    public const int CheckTimeoutMs = 2500;

    public sealed class Manifest
    {
        public string Version, Exe, Sha256, Notes, Sig;
        public long Size;
    }

    static string CfgPath()
    {
        return Path.Combine(DataRoot(), "Supernova", "settings.json");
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
        r.UserAgent = "Supernova-Updater";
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
            string p = Path.Combine(DataRoot(), "Supernova", "update.log");
            Directory.CreateDirectory(Path.GetDirectoryName(p));
            if (File.Exists(p) && new FileInfo(p).Length > 256 * 1024) File.Delete(p);
            File.AppendAllText(p, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + "\r\n", Encoding.UTF8);
        }
        catch { }
    }

    // Portable: лаунчер кладёт папку данных в SUPERNOVA_ROOT (Supernova_Data рядом с exe на флешке).
    static string DataRoot() { string r = Environment.GetEnvironmentVariable("SUPERNOVA_ROOT"); return string.IsNullOrEmpty(r) ? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) : r; }
    static string DataPath(string name) { return Path.Combine(DataRoot(), "Supernova", name); }
    static string PendingPath() { return DataPath("update_pending.txt"); }
    static string OkPath() { return DataPath("started.ok"); }
    static string SkipPath() { return DataPath("update_skip.txt"); }
    public static bool Quiet; // для тестов: без окон-сообщений

    static void CleanupOld(string exe)
    {
        string bad = exe + ".bad";
        if (File.Exists(bad)) { try { File.Delete(bad); } catch { } }
        // Пока новая версия не подтвердила запуск, прошлую не трогаем: она нужна для отката.
        if (File.Exists(PendingPath())) return;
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

    // --- Фоновая проверка обновлений (не задерживает запуск) ---
    static string FoundPath() { return DataPath("update_found.json"); }
    static Thread bgCheck;

    // Подписанное описание новой версии, найденное прошлым запуском в фоне, или null.
    // Подпись проверяется заново: файл лежит в папке пользователя и сам по себе не доверенный.
    static Manifest TakeFound(string currentVersion)
    {
        try
        {
            if (!File.Exists(FoundPath())) return null;
            Manifest m = CheckManifest(File.ReadAllText(FoundPath()), currentVersion);
            if (m == null) TryDelete(FoundPath());
            return m;
        }
        catch { TryDelete(FoundPath()); return null; }
    }

    static void StartBackgroundCheck(string url, string currentVersion)
    {
        bgCheck = new Thread(() =>
        {
            try
            {
                Tls();
                string json = FetchText(url + (url.IndexOf('?') >= 0 ? "&" : "?") + "t=" + DateTime.UtcNow.Ticks, 15000);
                Manifest m = CheckManifest(json, currentVersion);
                if (m == null) { TryDelete(FoundPath()); return; }
                Directory.CreateDirectory(Path.GetDirectoryName(FoundPath()));
                File.WriteAllText(FoundPath(), json, Encoding.UTF8);
                Log("найдена версия " + m.Version + ": установится при следующем запуске");
            }
            catch (Exception ex) { Log("фоновая проверка пропущена: " + ex.Message); }
        });
        bgCheck.IsBackground = true;
        try { bgCheck.Start(); } catch { bgCheck = null; }
    }

    // Запускатель скоро закроется (запуск от администратора, самопроверка): даём фоновой проверке закончить.
    public static void WaitBackground(int ms)
    {
        try { if (bgCheck != null) bgCheck.Join(ms); } catch { }
    }

    // Подписанное описание новой версии или null (нет новее, нет ответа, подпись не та).
    static Manifest GetNewer(string url, string currentVersion)
    {
        // Жёсткий предел: проверка идёт в отдельном потоке, ждём не дольше CheckTimeoutMs.
        string json = null; Exception err = null;
        Thread th = new Thread(() =>
        {
            try { Tls(); json = FetchText(url + (url.IndexOf('?') >= 0 ? "&" : "?") + "t=" + DateTime.UtcNow.Ticks, CheckTimeoutMs); } catch (Exception ex) { err = ex; }
        });
        th.IsBackground = true; th.Start();
        if (!th.Join(CheckTimeoutMs + 300) || json == null)
        {
            Log("проверка пропущена: " + (err != null ? err.Message : "нет ответа за " + CheckTimeoutMs + " мс"));
            return null;
        }
        return CheckManifest(json, currentVersion);
    }

    // Разбор и проверка version.json: новее текущей, не пропущена после неудачи, подпись верна, ссылка https.
    static Manifest CheckManifest(string json, string currentVersion)
    {
        if (string.IsNullOrEmpty(json)) return null;
        Manifest m = ParseManifest(json);
        if (CompareVer(m.Version, currentVersion) <= 0) return null;
        try
        {
            if (File.Exists(SkipPath()) && File.ReadAllText(SkipPath()).Trim() == m.Version)
            {
                Log("версия " + m.Version + " пропущена: она уже не запустилась на этом ПК (дождитесь следующей)");
                return null;
            }
        }
        catch { }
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
        // Отметка для отката: какая версия поставлена и где лежит прошлая.
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(PendingPath()));
            TryDelete(OkPath());
            File.WriteAllText(PendingPath(), old + "\n" + currentVersion + "\n" + m.Version + "\n" + exe);
        }
        catch { }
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

    // Режим «--apply-update <url>»: Supernova установлена в Program Files, обновление ставит копия с правами администратора.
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
            bool now = false;
            foreach (string a in args)
            {
                string l = a.ToLowerInvariant();
                if (l == "--updated" || l == "--no-update" || l == "--check" || l == "--net" || l == "--uninstall" || l == "--tray") return false;
                if (l == "--update-now") now = true;
            }
            if (now) args = Array.FindAll(args, a => !string.Equals(a, "--update-now", StringComparison.OrdinalIgnoreCase));
            string url = ResolveUrl();
            if (url == null) return false;
            // Проверка идёт в фоне, пока открывается окно. Ответила быстро (обычно за доли секунды) -
            // новая версия ставится сразу, при этом же запуске. Сеть медленная - не ждём дольше CheckTimeoutMs:
            // найденная версия запоминается (update_found.json) и ставится при следующем запуске.
            // «--update-now» (кнопка «Обновить сейчас» в окне): ждём ответа до 15 секунд.
            Manifest m = TakeFound(currentVersion);
            if (m == null)
            {
                StartBackgroundCheck(url, currentVersion);
                WaitBackground(now ? 15000 : CheckTimeoutMs);
                m = TakeFound(currentVersion);
                if (m == null) return false;
            }
            string dir = Path.GetDirectoryName(exe);
            // Найденная версия пробуется один раз; при неудаче фоновая проверка найдёт её снова к следующему запуску.
            TryDelete(FoundPath());
            if (Writable(dir))
            {
                if (!Apply(exe, m, currentVersion, false)) { StartBackgroundCheck(url, currentVersion); return false; }
            }
            else
            {
                // Program Files: Windows один раз спросит разрешение (UAC), только когда есть новая версия.
                // Отказ или нет прав администратора - просто запускается текущая версия.
                ProcessStartInfo psi = new ProcessStartInfo(exe, "--apply-update \"" + url + "\"");
                psi.UseShellExecute = true; psi.Verb = "runas";
                Process p;
                try { p = Process.Start(psi); }
                catch (Exception ex) { Log("обновление " + m.Version + " отложено: " + ex.Message); StartBackgroundCheck(url, currentVersion); return false; }
                if (p == null) return false;
                p.WaitForExit();
                if (p.ExitCode != 0) { Log("обновление " + m.Version + " не установлено (код " + p.ExitCode + ")"); StartBackgroundCheck(url, currentVersion); return false; }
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

    static void Say(string text, bool error)
    {
        if (Quiet) return;
        try { MessageBox.Show(text, "Supernova", MessageBoxButtons.OK, error ? MessageBoxIcon.Warning : MessageBoxIcon.Information); } catch { }
    }

    static bool OkFor(string ver)
    {
        try { return File.Exists(OkPath()) && File.ReadAllText(OkPath()).Trim() == ver; } catch { return false; }
    }

    // Запуск окна после обновления: ждём, пока программа отметится (started.ok), иначе откат.
    // p - процесс PowerShell с интерфейсом. Вызывается только для запуска с окном.
    public static bool Watch(Process p, string exe, string ver, int timeoutSec)
    {
        string[] l;
        try
        {
            if (!File.Exists(PendingPath())) return false;
            l = File.ReadAllText(PendingPath()).Replace("\r", "").Split('\n');
        }
        catch { return false; }
        if (l.Length < 3 || l[2].Trim() != ver) { TryDelete(PendingPath()); return false; }
        // Отметка от обновления другого файла Supernova.exe (например, в Program Files): этот запуск её не касается.
        if (l.Length >= 4 && l[3].Trim().Length > 0 && !string.Equals(Path.GetFullPath(l[3].Trim()), Path.GetFullPath(exe), StringComparison.OrdinalIgnoreCase)) return false;
        string old = l[0].Trim(), prev = l[1].Trim();
        DateTime t0 = DateTime.Now;
        bool exited = false;
        while ((DateTime.Now - t0).TotalSeconds < timeoutSec)
        {
            if (OkFor(ver)) { Confirm(old, ver); return false; }
            try { if (p != null && p.HasExited) { exited = true; break; } } catch { }
            Thread.Sleep(400);
        }
        Thread.Sleep(600);
        if (OkFor(ver)) { Confirm(old, ver); return false; }
        if (!exited) { try { if (p != null && !p.HasExited) p.Kill(); } catch { } }
        Log("версия " + ver + (exited ? " закрылась с ошибкой, не открыв окно" : " не открыла окно за " + timeoutSec + " с") + ", возвращаю " + prev);
        Rollback(exe, old, prev, ver);
        return true;
    }

    // Обычный запуск окна: если PowerShell закрылся, так и не открыв окно, показываем причину,
    // а не молчим (раньше человек видел только «проверку обновлений», и дальше ничего).
    // Запускатель ждёт до конца работы программы, чтобы дочитать её поток ошибок.
    public static void WatchStart(Process p, DateTime t0, StringBuilder err)
    {
        bool shown = false;
        try
        {
            bool slowTold = false;
            while (!p.HasExited)
            {
                if (!shown) { try { shown = File.Exists(OkPath()) && File.GetLastWriteTime(OkPath()) >= t0.AddSeconds(-2); } catch { } }
                // Окно не появилось за 2 минуты: процесс жив, но что-то держит запуск. Говорим об этом один раз.
                if (!shown && !slowTold && (DateTime.Now - t0).TotalSeconds > 120)
                {
                    slowTold = true;
                    Log("окно не открылось за 2 минуты");
                    string e0; lock (err) { e0 = err.ToString().Trim(); }
                    if (e0.Length > 1500) e0 = "..." + e0.Substring(e0.Length - 1500);
                    if (!Quiet) new Thread(() => MessageBoxW(IntPtr.Zero, "Supernova запущена, но окно не открылось за 2 минуты." + (e0.Length > 0 ? "\n\n" + e0 : "") +
                        "\n\nСфотографируйте это окно и отправьте разработчику.", "Supernova", 0x30)) { IsBackground = true }.Start();
                }
                Thread.Sleep(shown ? 1500 : 400);
            }
            p.WaitForExit();
            if (!shown) { try { shown = File.Exists(OkPath()) && File.GetLastWriteTime(OkPath()) >= t0.AddSeconds(-2); } catch { } }
        }
        catch { return; }
        if (shown) return;
        string e; lock (err) { e = err.ToString().Trim(); }
        if (e.Length > 1500) e = "..." + e.Substring(e.Length - 1500);
        int code = 0; try { code = p.ExitCode; } catch { }
        string rep = DataPath("start_error.txt");
        try { Directory.CreateDirectory(Path.GetDirectoryName(rep)); File.WriteAllText(rep, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " Supernova " + CurrentVer + ", код " + code + "\r\n" + err.ToString()); } catch { }
        Log("окно не открылось: PowerShell завершился с кодом " + code);
        if (!Quiet)
            MessageBoxW(IntPtr.Zero, "Supernova не смогла открыть окно (код " + code + ").\n\n" + (e.Length > 0 ? e : "PowerShell закрылся без сообщения об ошибке.") +
                "\n\nПодробности сохранены в файле:\n" + rep + "\n\nСфотографируйте это окно и отправьте разработчику.", "Supernova", 0x10);
    }
    public static string CurrentVer = "";
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    public static extern int GetOEMCP();

    static void Confirm(string old, string ver)
    {
        TryDelete(PendingPath());
        TryDelete(old);
        Log("версия " + ver + " запустилась нормально, обновление подтверждено");
    }

    static bool Swap(string exe, string old)
    {
        if (!File.Exists(old)) return false;
        string bad = exe + ".bad";
        TryDelete(bad);
        File.Move(exe, bad);
        try { File.Move(old, exe); }
        catch { File.Move(bad, exe); throw; }
        return true;
    }

    static void Rollback(string exe, string old, string prev, string ver)
    {
        try { File.WriteAllText(SkipPath(), ver); } catch { }
        bool ok = false;
        try
        {
            if (Writable(Path.GetDirectoryName(exe))) ok = Swap(exe, old);
            else
            {
                ProcessStartInfo psi = new ProcessStartInfo(exe, "--rollback");
                psi.UseShellExecute = true; psi.Verb = "runas";
                Process e = Process.Start(psi);
                if (e != null) { e.WaitForExit(); ok = e.ExitCode == 0; }
            }
        }
        catch (Exception ex) { Log("откат не удался: " + ex.Message); }
        TryDelete(PendingPath());
        if (ok)
        {
            Log("откат выполнен: снова версия " + prev);
            // Сообщение покажет сама возвращённая программа при запуске (окно Supernova, а не системное).
            try { File.WriteAllText(DataPath("update_rollback.txt"), ver + "\n" + prev); } catch { }
            try
            {
                ProcessStartInfo s = new ProcessStartInfo(exe, "--no-update");
                s.UseShellExecute = false; s.WorkingDirectory = Path.GetDirectoryName(exe);
                if (!Quiet) Process.Start(s);
            }
            catch { }
        }
        else Say("Новая версия Supernova " + ver + " не запустилась, а вернуть прошлую не получилось.\r\n\r\nПереустановите Supernova через setup_supernova.exe.", true);
    }

    // Режим «--rollback»: откат в Program Files, запускается с правами администратора.
    public static int RollbackElevated(string exe)
    {
        try
        {
            string[] l = File.ReadAllText(PendingPath()).Replace("\r", "").Split('\n');
            return Swap(exe, l[0].Trim()) ? 0 : 2;
        }
        catch (Exception ex) { Log("откат (администратор): " + ex.Message); return 5; }
    }

    // Самопроверка канала обновлений: version.json доступен и подпись верна. Строка для отчёта.
    public static string SelfCheck(string currentVersion)
    {
        try
        {
            string url = ResolveUrl();
            if (url == null) return "обновления: выключены в настройках";
            Tls();
            Manifest m = ParseManifest(FetchText(url, 10000));
            bool sig = VerifySig(m, UpdateKey.PublicKeyXml);
            return "обновления: на сервере " + m.Version + ", у вас " + currentVersion + ", подпись " + (sig ? "верна" : "НЕ ВЕРНА") + (sig ? "" : " PROBLEM");
        }
        catch (Exception ex) { return "обновления: PROBLEM " + ex.Message; }
    }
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
        Text = "Supernova";
        FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(420, 150);
        BackColor = Color.FromArgb(18, 24, 21); ForeColor = Color.FromArgb(230, 239, 234);
        Font = new Font("Segoe UI", 10f);
        try { Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); } catch { }
        Label h = new Label();
        h.Text = "Обновляю Supernova до версии " + version; h.Font = new Font("Segoe UI", 12f, FontStyle.Bold);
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
        r.Timeout = 15000; r.ReadWriteTimeout = 20000; r.UserAgent = "Supernova-Updater";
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
