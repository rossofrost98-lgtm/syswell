// Supernova: сервер сетевой загрузки (proxyDHCP + TFTP + HTTP) для Supernova Recovery.
// Встраивается в WinHelper.ps1 и компилируется через Add-Type. Существующий DHCP-сервер (роутер)
// продолжает раздавать адреса: этот сервер только подсказывает PXE-клиентам, откуда загрузиться.
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class SupernovaPxeServer
{
    public string Root;
    public IPAddress Ip;
    public int HttpPort;
    public bool DhcpOn = true;
    public volatile bool Running;
    public int Offers, Transfers, Active;
    public ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
    UdpClient dhcp67, dhcp4011, tftp;
    HttpListener http;

    public SupernovaPxeServer(string root, string ip, int httpPort)
    {
        Root = Path.GetFullPath(root);
        Ip = IPAddress.Parse(ip);
        HttpPort = httpPort;
    }

    void Ev(string s)
    {
        Events.Enqueue(s);
        string x;
        while (Events.Count > 1000) Events.TryDequeue(out x);
    }

    static UdpClient Bind(int port)
    {
        var u = new UdpClient();
        u.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        u.Client.Bind(new IPEndPoint(IPAddress.Any, port));
        u.EnableBroadcast = true;
        return u;
    }

    static void Spawn(ThreadStart f)
    {
        var t = new Thread(f);
        t.IsBackground = true;
        t.Start();
    }

    // Пустая строка: запущено. Иначе: текст ошибки.
    public string Start()
    {
        Running = true;
        try { tftp = Bind(69); } catch (Exception e) { Stop(); return "TFTP (порт 69): " + e.Message; }
        if (DhcpOn)
        {
            try { dhcp67 = Bind(67); dhcp4011 = Bind(4011); }
            catch (Exception e) { Stop(); return "DHCP (порт 67/4011, возможно, занят другим DHCP-сервером): " + e.Message; }
        }
        if (HttpPort > 0)
        {
            try { http = new HttpListener(); http.Prefixes.Add("http://+:" + HttpPort + "/pxe/"); http.Start(); }
            catch (Exception e) { Stop(); return "HTTP (порт " + HttpPort + "): " + e.Message; }
        }
        Spawn(TftpLoop);
        if (DhcpOn) { Spawn(delegate { DhcpLoop(dhcp67, false); }); Spawn(delegate { DhcpLoop(dhcp4011, true); }); }
        if (http != null) Spawn(HttpLoop);
        Ev("INFO|Сервер сетевой загрузки запущен на " + Ip);
        return "";
    }

    public void Stop()
    {
        Running = false;
        foreach (var u in new[] { tftp, dhcp67, dhcp4011 }) { try { if (u != null) u.Close(); } catch { } }
        try { if (http != null) { http.Stop(); http.Close(); } } catch { }
        tftp = dhcp67 = dhcp4011 = null; http = null;
    }

    // ---------------- proxyDHCP ----------------
    static Dictionary<int, byte[]> ParseOpts(byte[] p)
    {
        var d = new Dictionary<int, byte[]>();
        int i = 240;
        while (i < p.Length)
        {
            int code = p[i];
            if (code == 255) break;
            if (code == 0) { i++; continue; }
            if (i + 1 >= p.Length) break;
            int len = p[i + 1];
            if (i + 2 + len > p.Length) break;
            var v = new byte[len];
            Array.Copy(p, i + 2, v, 0, len);
            if (!d.ContainsKey(code)) d[code] = v;
            i += 2 + len;
        }
        return d;
    }

    static void Opt(List<byte> o, int code, byte[] v) { o.Add((byte)code); o.Add((byte)v.Length); o.AddRange(v); }

    public static string MacOf(byte[] p, int off)
    {
        var sb = new StringBuilder();
        for (int i = 0; i < 6; i++) sb.Append(p[off + i].ToString("X2"));
        return sb.ToString();
    }

    public byte[] BuildReply(byte[] p, bool is4011)
    {
        if (p.Length < 240 || p[0] != 1) return null;
        if (p[236] != 99 || p[237] != 130 || p[238] != 83 || p[239] != 99) return null;
        var opt = ParseOpts(p);
        byte[] v;
        if (!opt.TryGetValue(60, out v) || !Encoding.ASCII.GetString(v).StartsWith("PXEClient")) return null;
        if (!opt.TryGetValue(53, out v) || v.Length < 1) return null;
        int type = v[0], reply;
        if (type == 1 && !is4011) reply = 2;
        else if (type == 3)
        {
            if (!is4011)
            {
                byte[] sid;
                if (!opt.TryGetValue(54, out sid) || sid.Length != 4 || !new IPAddress(sid).Equals(Ip)) return null;
            }
            reply = 5;
        }
        else return null;
        int arch = 0;
        if (opt.TryGetValue(93, out v) && v.Length >= 2) arch = (v[0] << 8) | v[1];
        bool uefi;
        if (arch == 0) uefi = false;
        else if (arch == 7 || arch == 9) uefi = true;
        else { Ev("INFO|ПК " + MacOf(p, 28) + ": тип загрузки " + arch + " не поддерживается (нужен 64-битный UEFI или BIOS)"); return null; }
        string file = uefi ? "bootmgfw.efi" : "pxeboot.n12";
        string bcd = uefi ? "\\Boot\\BCD" : "\\Boot\\BCDbios";
        var r = new byte[236];
        r[0] = 2; r[1] = p[1]; r[2] = p[2]; r[3] = 0;
        Array.Copy(p, 4, r, 4, 4);       // xid
        Array.Copy(p, 10, r, 10, 2);     // flags
        if (is4011) Array.Copy(p, 12, r, 12, 4); // ciaddr
        Array.Copy(Ip.GetAddressBytes(), 0, r, 20, 4); // siaddr
        Array.Copy(p, 24, r, 24, 4);     // giaddr
        Array.Copy(p, 28, r, 28, 16);    // chaddr
        var sn = Encoding.ASCII.GetBytes(Ip.ToString()); Array.Copy(sn, 0, r, 44, Math.Min(sn.Length, 63));
        var fn = Encoding.ASCII.GetBytes(file); Array.Copy(fn, 0, r, 108, fn.Length);
        var o = new List<byte>(r);
        o.AddRange(new byte[] { 99, 130, 83, 99 });
        Opt(o, 53, new[] { (byte)reply });
        Opt(o, 54, Ip.GetAddressBytes());
        Opt(o, 60, Encoding.ASCII.GetBytes("PXEClient"));
        Opt(o, 66, Encoding.ASCII.GetBytes(Ip.ToString()));
        Opt(o, 67, Encoding.ASCII.GetBytes(file));
        if (opt.TryGetValue(97, out v)) Opt(o, 97, v);
        Opt(o, 43, new byte[] { 6, 1, 8, 255 });
        Opt(o, 252, Encoding.ASCII.GetBytes(bcd));
        o.Add(255);
        while (o.Count < 300) o.Add(0);
        if (reply == 2) Interlocked.Increment(ref Offers);
        Ev("INFO|ПК " + MacOf(p, 28) + " загружается по сети (" + (uefi ? "UEFI" : "BIOS") + ")");
        return o.ToArray();
    }

    void DhcpLoop(UdpClient u, bool is4011)
    {
        while (Running)
        {
            var from = new IPEndPoint(IPAddress.Any, 0);
            byte[] p;
            try { p = u.Receive(ref from); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            try
            {
                var r = BuildReply(p, is4011);
                if (r == null) continue;
                if (is4011) u.Send(r, r.Length, from);
                else u.Send(r, r.Length, new IPEndPoint(IPAddress.Broadcast, 68));
            }
            catch (Exception e) { Ev("INFO|DHCP: " + e.Message); }
        }
    }

    // ---------------- TFTP (RFC 1350 + blksize, tsize, windowsize) ----------------
    public string Resolve(string name)
    {
        name = name.Replace('\\', '/').Trim('/');
        if (name.Length == 0 || name.Contains("..")) return null;
        string cur = Root;
        foreach (var part in name.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
        {
            string hit = null;
            try
            {
                foreach (var e in Directory.GetFileSystemEntries(cur))
                    if (string.Equals(Path.GetFileName(e), part, StringComparison.OrdinalIgnoreCase)) { hit = e; break; }
            }
            catch { return null; }
            if (hit == null) return null;
            cur = hit;
        }
        // Служебная папка http (ответы для переустановки) по TFTP не отдаётся.
        string rel = cur.Substring(Root.Length).TrimStart('/', '\\');
        if (rel.StartsWith("http", StringComparison.OrdinalIgnoreCase) && (rel.Length == 4 || rel[4] == '/' || rel[4] == '\\')) return null;
        return File.Exists(cur) ? cur : null;
    }

    void TftpLoop()
    {
        while (Running)
        {
            var from = new IPEndPoint(IPAddress.Any, 0);
            byte[] p;
            try { p = tftp.Receive(ref from); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            if (p.Length < 4 || p[0] != 0 || p[1] != 1) continue;
            var pk = p; var cl = from;
            ThreadPool.QueueUserWorkItem(delegate { try { Serve(pk, cl); } catch (Exception e) { Ev("INFO|TFTP: " + e.Message); } });
        }
    }

    static void SendErr(UdpClient u, IPEndPoint to, int code, string msg)
    {
        var m = Encoding.ASCII.GetBytes(msg);
        var b = new byte[5 + m.Length];
        b[1] = 5; b[3] = (byte)code; Array.Copy(m, 0, b, 4, m.Length);
        try { u.Send(b, b.Length, to); } catch { }
    }

    public static long Unwrap(int n, long acked)
    {
        long c = (acked & ~0xFFFFL) + n;
        if (c < acked - 32768) c += 65536; else if (c > acked + 32768) c -= 65536;
        return c;
    }

    void Serve(byte[] p, IPEndPoint client)
    {
        var parts = new List<string>();
        int s = 2;
        for (int i = 2; i < p.Length; i++) if (p[i] == 0) { parts.Add(Encoding.ASCII.GetString(p, s, i - s)); s = i + 1; }
        if (parts.Count < 2) return;
        string name = parts[0];
        using (var u = new UdpClient(new IPEndPoint(IPAddress.Any, 0)))
        {
            u.Client.ReceiveTimeout = 1000;
            string path = Resolve(name);
            if (path == null) { SendErr(u, client, 1, "File not found"); return; }
            long size = new FileInfo(path).Length;
            int blk = 512, win = 1;
            var ack = new List<string>();
            for (int i = 2; i + 1 < parts.Count; i += 2)
            {
                string k = parts[i].ToLowerInvariant(), val = parts[i + 1]; int n;
                if (k == "blksize" && int.TryParse(val, out n)) { blk = Math.Max(8, Math.Min(n, 1456)); ack.Add(k); ack.Add(blk.ToString()); }
                else if (k == "tsize") { ack.Add(k); ack.Add(size.ToString()); }
                else if (k == "windowsize" && int.TryParse(val, out n)) { win = Math.Max(1, Math.Min(n, 64)); ack.Add(k); ack.Add(win.ToString()); }
                else if (k == "timeout" && int.TryParse(val, out n)) { u.Client.ReceiveTimeout = Math.Max(1, Math.Min(n, 10)) * 1000; ack.Add(k); ack.Add(n.ToString()); }
            }
            Interlocked.Increment(ref Active);
            try
            {
                var buf = new byte[4 + blk];
                var from = new IPEndPoint(IPAddress.Any, 0);
                if (ack.Count > 0)
                {
                    var o = new List<byte> { 0, 6 };
                    foreach (var x in ack) { o.AddRange(Encoding.ASCII.GetBytes(x)); o.Add(0); }
                    var oa = o.ToArray();
                    bool got = false;
                    for (int t = 0; t < 5 && !got && Running; t++)
                    {
                        u.Send(oa, oa.Length, client);
                        try
                        {
                            var r = u.Receive(ref from);
                            if (r.Length >= 4 && r[1] == 4 && r[2] == 0 && r[3] == 0) got = true;
                            else if (r.Length >= 2 && r[1] == 5) return;
                        }
                        catch (SocketException) { }
                    }
                    if (!got) return;
                }
                long total = size / blk + 1;
                long acked = 0;
                int retries = 0;
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16))
                {
                    while (acked < total && Running)
                    {
                        long end = Math.Min(acked + win, total);
                        for (long b = acked + 1; b <= end; b++)
                        {
                            fs.Position = (b - 1) * blk;
                            int n = 0, rd;
                            while (n < blk && (rd = fs.Read(buf, 4 + n, blk - n)) > 0) n += rd;
                            buf[0] = 0; buf[1] = 3; buf[2] = (byte)((b >> 8) & 0xFF); buf[3] = (byte)(b & 0xFF);
                            u.Send(buf, 4 + n, client);
                        }
                        try
                        {
                            // Ждём подтверждение, затем забираем все накопившиеся и берём самое дальнее.
                            bool first = true;
                            while (first || u.Available > 0)
                            {
                                first = false;
                                var r = u.Receive(ref from);
                                if (r.Length >= 4 && r[1] == 4)
                                {
                                    long idx = Unwrap((r[2] << 8) | r[3], acked);
                                    if (idx > acked && idx <= end) { acked = idx; retries = 0; }
                                }
                                else if (r.Length >= 2 && r[1] == 5) return;
                            }
                        }
                        catch (SocketException) { if (++retries > 8) { Ev("INFO|TFTP: ПК " + client.Address + " перестал отвечать при загрузке " + name); return; } }
                    }
                }
                if (acked >= total)
                {
                    Interlocked.Increment(ref Transfers);
                    if (size > 50L * 1024 * 1024) Ev("INFO|ПК " + client.Address + " получил образ Supernova Recovery (" + (size >> 20) + " МБ)");
                }
            }
            finally { Interlocked.Decrement(ref Active); }
        }
    }

    // ---------------- HTTP: режим ПК, файлы переустановки, ход работы ----------------
    static string San(string m)
    {
        if (m == null) return "";
        var sb = new StringBuilder();
        foreach (char c in m.ToUpperInvariant()) if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F')) sb.Append(c);
        return sb.Length == 12 ? sb.ToString() : "";
    }

    void HttpLoop()
    {
        while (Running)
        {
            HttpListenerContext c;
            try { c = http.GetContext(); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            try { Handle(c); } catch (Exception e) { Ev("INFO|HTTP: " + e.Message); try { c.Response.StatusCode = 500; } catch { } }
            try { c.Response.Close(); } catch { }
        }
    }

    void Reply(HttpListenerContext c, byte[] b, string type)
    {
        c.Response.ContentType = type;
        c.Response.ContentLength64 = b.Length;
        c.Response.OutputStream.Write(b, 0, b.Length);
    }

    void Handle(HttpListenerContext c)
    {
        var q = c.Request.QueryString;
        string mac = San(q["mac"]);
        string act = c.Request.Url.AbsolutePath.ToLowerInvariant().TrimEnd('/');
        act = act.Substring(act.LastIndexOf('/') + 1);
        string dir = Path.Combine(Path.Combine(Root, "http"), mac);
        string ip = c.Request.RemoteEndPoint.Address.ToString();
        if (mac.Length == 0) { c.Response.StatusCode = 400; return; }
        switch (act)
        {
            case "mode":
                bool re = File.Exists(Path.Combine(dir, "deploy.cmd"));
                Ev("MODE|" + mac + "|" + ip + "|" + (re ? "reinstall" : "recovery"));
                Reply(c, Encoding.ASCII.GetBytes(re ? "reinstall" : "recovery"), "text/plain");
                break;
            case "file":
                string n = q["n"] ?? "";
                if (n != "deploy.cmd" && n != "unattend.xml") { c.Response.StatusCode = 404; return; }
                string f = Path.Combine(dir, n);
                if (!File.Exists(f)) { c.Response.StatusCode = 404; return; }
                Reply(c, File.ReadAllBytes(f), "application/octet-stream");
                break;
            case "log":
                string m = (q["m"] ?? "").Replace('|', '/');
                if (m.Length > 300) m = m.Substring(0, 300);
                Ev("LOG|" + mac + "|" + ip + "|" + m);
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            case "done":
                string ok = Path.Combine(dir, "deploy.cmd");
                if (File.Exists(ok)) { try { File.Delete(Path.Combine(dir, "deploy.done")); } catch { } File.Move(ok, Path.Combine(dir, "deploy.done")); }
                try { File.Delete(Path.Combine(dir, "unattend.xml")); } catch { }
                string nip = q["ip"] ?? ip;
                Ev("DONE|" + mac + "|" + nip.Replace('|', '/'));
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            case "ready":
                Ev("READY|" + mac + "|" + (q["ip"] ?? ip).Replace('|', '/'));
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            default:
                c.Response.StatusCode = 404;
                break;
        }
    }
}
