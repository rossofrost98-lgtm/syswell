// Анимация «паутина» во время работы (как граф в Obsidian).
// Каждая строка журнала становится узлом с подписью и связывается с предыдущей: видно, что выполняется по очереди.
// Чем больше шагов, тем больше паутина (и выше полоса). Фоновые точки плавают и цепляются за ближайшие узлы,
// по связям бегут импульсы, курсор мягко притягивает точки.
// Рисуется в OnRender, без тысяч WPF-элементов. Компилируется Add-Type в фоне при старте Syswell. Синтаксис C# 5.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace SyswellUi
{
    public class WebView : FrameworkElement
    {
        class Node { public double X, Y, VX, VY, R, Phase, TX, TY; public string Text; public double Born; public FormattedText Ft; }
        class Pulse { public Node A, B; public double T; }

        readonly List<Node> ambient = new List<Node>();
        readonly List<Node> steps = new List<Node>();
        readonly List<Pulse> pulses = new List<Pulse>();
        readonly Random rnd = new Random();
        bool running, animating;
        TimeSpan last = TimeSpan.Zero;
        double time;
        Point? mouse;

        public Color Accent = Color.FromRgb(0x3D, 0xDC, 0x84);
        public Color TextColor = Color.FromRgb(0xE6, 0xEF, 0xEA);
        public int AmbientCount = 22;
        public int MaxSteps = 60;
        public double LinkDistance = 110;
        public double MinH = 160, MaxH = 340;
        // Labels=false: шаги без подписей (фон журнала, текст и так виден). Fill=true: высоту задаёт родитель.
        public bool Labels = true, Fill = false;
        // LogMode: это и есть журнал. Все строки идут одной колонкой сверху вниз, колесо мыши прокручивает,
        // новые строки сами прокручивают вниз (пока пользователь не отмотал вверх). Видимые строки рисуются, остальные нет.
        public bool LogMode = false;
        double scroll; bool follow = true;
        double MaxScroll() { return Math.Max(0, Top + steps.Count * RowH + 12 - ActualHeight); }
        bool InView(Node n) { return !LogMode || (n.Y > -RowH && n.Y < ActualHeight + RowH); }
        // Очередь шагов: каждая строка в своём ряду (подписи не пересекаются), при нехватке высоты - новая колонка.
        public double RowH = 22, Top = 40, ColW = 360;
        void Target(int idx, out double tx, out double ty)
        {
            if (LogMode) { tx = 22 + steps[idx].TX + ((idx % 2) == 0 ? 0 : 12); ty = Top + idx * RowH - scroll; return; }
            if (!Labels) { Node s = steps[idx]; tx = s.TX * ActualWidth; ty = s.TY * ActualHeight; return; }
            double h = Math.Max(ActualHeight, MinH);
            int rows = Math.Max(1, (int)((h - Top - 10) / RowH));
            int col = idx / rows, row = idx % rows;
            // Сдвигаем колонки влево, если не помещаются: видны последние.
            int cols = Math.Max(1, (int)((Math.Max(ActualWidth, 400) - 20) / ColW));
            int lastCol = (steps.Count - 1) / rows;
            int shift = Math.Max(0, lastCol - cols + 1);
            tx = 30 + (col - shift) * ColW + ((row % 2) == 0 ? 0 : 16);
            ty = Top + row * RowH;
        }

        Pen[] pens; SolidColorBrush[] glows, halos, texts; SolidColorBrush core, coreStep; Pen chain; Color built;
        readonly Typeface face = new Typeface("Segoe UI");

        public WebView()
        {
            Height = MinH;
            SizeChanged += (s, e) => Seed();
            MouseMove += (s, e) => { mouse = e.GetPosition(this); };
            MouseLeave += (s, e) => { mouse = null; };
            MouseWheel += (s, e) =>
            {
                if (!LogMode) return;
                scroll = Math.Max(0, Math.Min(MaxScroll(), scroll - e.Delta / 120.0 * RowH * 3));
                follow = scroll >= MaxScroll() - 1;
                e.Handled = true;
            };
        }

        void Build()
        {
            if (pens != null && built == Accent) return;
            built = Accent; pens = new Pen[16]; glows = new SolidColorBrush[16]; halos = new SolidColorBrush[16]; texts = new SolidColorBrush[16];
            for (int i = 0; i < 16; i++)
            {
                SolidColorBrush b = new SolidColorBrush(Color.FromArgb((byte)(i * 10), Accent.R, Accent.G, Accent.B)); b.Freeze();
                pens[i] = new Pen(b, 1); pens[i].Freeze();
                glows[i] = new SolidColorBrush(Color.FromArgb((byte)(i * 16), 255, 255, 255)); glows[i].Freeze();
                halos[i] = new SolidColorBrush(Color.FromArgb((byte)(i * 5), Accent.R, Accent.G, Accent.B)); halos[i].Freeze();
                texts[i] = new SolidColorBrush(Color.FromArgb((byte)(40 + i * 14), TextColor.R, TextColor.G, TextColor.B)); texts[i].Freeze();
            }
            core = new SolidColorBrush(Color.FromArgb(200, Accent.R, Accent.G, Accent.B)); core.Freeze();
            coreStep = new SolidColorBrush(Color.FromArgb(255, Accent.R, Accent.G, Accent.B)); coreStep.Freeze();
            SolidColorBrush cb = new SolidColorBrush(Color.FromArgb(190, Accent.R, Accent.G, Accent.B)); cb.Freeze();
            chain = new Pen(cb, 1.6); chain.Freeze();
        }
        static int Lvl(double f) { int i = (int)(f * 15.99); return i < 0 ? 0 : (i > 15 ? 15 : i); }

        void Seed()
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 10 || h < 10) return;
            int want = Math.Max(10, Math.Min(AmbientCount, (int)(w * h / 4000)));
            while (ambient.Count < want)
            {
                Node n = new Node();
                n.X = LogMode ? w * (0.62 + rnd.NextDouble() * 0.38) : rnd.NextDouble() * w; n.Y = rnd.NextDouble() * h;
                double a = rnd.NextDouble() * Math.PI * 2, sp = 8 + rnd.NextDouble() * 16;
                n.VX = Math.Cos(a) * sp; n.VY = Math.Sin(a) * sp;
                n.R = 1.4 + rnd.NextDouble() * 1.6; n.Phase = rnd.NextDouble() * 6.28;
                ambient.Add(n);
            }
            if (ambient.Count > want) ambient.RemoveRange(want, ambient.Count - want);
        }

        // Новая задача: паутина собирается заново.
        public void Start()
        {
            if (!LogMode) { steps.Clear(); pulses.Clear(); }
            if (!Fill && !LogMode) Height = MinH;
            running = true; Seed();
            if (!animating) { animating = true; last = TimeSpan.Zero; CompositionTarget.Rendering += OnFrame; }
        }

        // Задача закончилась: новые строки больше не добавляются, паутина остаётся видна и спокойно движется.
        public void Finish() { running = false; }

        // Полностью остановить анимацию (полоса скрыта).
        public void Stop()
        {
            running = false;
            if (animating) { animating = false; CompositionTarget.Rendering -= OnFrame; }
            InvalidateVisual();
        }

        // Очистить журнал-паутину (кнопка «Очистить»).
        public void Clear() { steps.Clear(); pulses.Clear(); scroll = 0; follow = true; if (LogMode && !Fill) Height = MinH; InvalidateVisual(); }

        // Окно свёрнуто: перестаём рисовать (процессор отдыхает), шаги продолжают копиться.
        public void Pause() { if (animating) { animating = false; CompositionTarget.Rendering -= OnFrame; } }
        public void Resume() { if (!animating) { animating = true; last = TimeSpan.Zero; CompositionTarget.Rendering += OnFrame; } }

        public void AddNode(string text)
        {
            if (text == null) return;
            if (LogMode && text.IndexOf('\n') >= 0) { foreach (string part in text.Replace("\r", "").Split('\n')) AddNode(part); return; }
            if (!running && !LogMode) return;
            int indent = text.Length - text.TrimStart(' ').Length;
            text = text.Trim().Trim('=').Trim();
            if (text.Length == 0) return;
            int cap = LogMode ? 400 : 70;
            if (text.Length > cap) text = text.Substring(0, cap - 3) + "...";
            Node n = new Node();
            if (LogMode) n.TX = Math.Min(40, indent * 6);
            n.Text = text; n.Born = time; n.R = 3.2;
            // Появляется рядом с предыдущим шагом и плавно встаёт на своё место в очереди.
            if (steps.Count == 0) { n.X = 30; n.Y = Top - scroll; }
            else { Node p = steps[steps.Count - 1]; n.X = p.X + 10; n.Y = p.Y + 6; }
            if (!Labels)
            {
                // Цепочка бродит по фону: каждый шаг рядом с предыдущим.
                double px = 0.5, py = 0.5;
                if (steps.Count > 0) { px = steps[steps.Count - 1].TX; py = steps[steps.Count - 1].TY; }
                else { px = 0.1 + rnd.NextDouble() * 0.8; py = 0.2 + rnd.NextDouble() * 0.6; }
                n.TX = Math.Max(0.04, Math.Min(0.96, px + (rnd.NextDouble() - 0.5) * 0.22));
                n.TY = Math.Max(0.08, Math.Min(0.92, py + (rnd.NextDouble() - 0.5) * 0.5));
                if (steps.Count > 0) { n.X = steps[steps.Count - 1].X; n.Y = steps[steps.Count - 1].Y; }
                else { n.X = n.TX * ActualWidth; n.Y = n.TY * ActualHeight; }
            }
#pragma warning disable 618
            n.Ft = new FormattedText(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, face, 11.5, Brushes.White);
#pragma warning restore 618
            steps.Add(n);
            if (steps.Count > MaxSteps) { steps.RemoveAt(0); if (LogMode) scroll = Math.Max(0, scroll - RowH); }
            if (LogMode && !Fill) Height = Math.Min(MaxH, Math.Max(MinH, Top + steps.Count * RowH + 14));
            if (LogMode && follow) scroll = MaxScroll();
            // Импульс от предыдущего шага к новому.
            if (steps.Count > 1) { Pulse pu = new Pulse(); pu.A = steps[steps.Count - 2]; pu.B = n; pulses.Add(pu); }
            // Паутина растёт: полоса становится выше с количеством шагов.
            if (!Fill) Height = Math.Min(MaxH, Math.Max(MinH, Top + steps.Count * RowH + 14));
        }

        void OnFrame(object sender, EventArgs e)
        {
            RenderingEventArgs re = e as RenderingEventArgs;
            TimeSpan now = re != null ? re.RenderingTime : TimeSpan.FromMilliseconds(Environment.TickCount);
            if (now == last) return;
            double dt = last == TimeSpan.Zero ? 0.016 : Math.Min(0.05, (now - last).TotalSeconds);
            last = now; time += dt;
            Step(dt);
            InvalidateVisual();
        }

        void Step(double dt)
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 10 || h < 10) return;
            foreach (Node n in ambient)
            {
                if (mouse.HasValue)
                {
                    double dx = mouse.Value.X - n.X, dy = mouse.Value.Y - n.Y, d = Math.Sqrt(dx * dx + dy * dy);
                    if (d < 140 && d > 1) { n.VX += dx / d * 40 * dt; n.VY += dy / d * 40 * dt; }
                }
                double sp = Math.Sqrt(n.VX * n.VX + n.VY * n.VY);
                if (sp > 30) { n.VX *= 30 / sp; n.VY *= 30 / sp; }
                if (sp < 6) { n.VX *= 1.05; n.VY *= 1.05; }
                n.X += n.VX * dt; n.Y += n.VY * dt;
                Bounce(n, LogMode ? w * 0.62 : 0, w, h);
            }
            if (LogMode) { double ms = MaxScroll(); if (follow) scroll = ms; else if (scroll > ms) scroll = ms; }
            // Шаги: мягко тянутся к своему месту в очереди и чуть «дышат», чтобы паутина оставалась живой.
            for (int i = 0; i < steps.Count; i++)
            {
                Node a = steps[i];
                double tx, ty; Target(i, out tx, out ty);
                double wob = Labels ? 1 : 4;
                tx += Math.Sin(time * 0.9 + i * 1.7) * 3 * wob; ty += Math.Cos(time * 1.1 + i * 2.3) * 1.5 * wob;
                a.X += (tx - a.X) * Math.Min(1, dt * 6); a.Y += (ty - a.Y) * Math.Min(1, dt * 6);
            }
            // Фоновые импульсы по случайным связям.
            if (rnd.NextDouble() < dt * 2.5)
            {
                List<Node> all = new List<Node>(ambient); foreach (Node s in steps) if (InView(s)) all.Add(s);
                if (all.Count > 1)
                {
                    Node a = all[rnd.Next(all.Count)], best = null; double bd = LinkDistance * LinkDistance;
                    foreach (Node b in all)
                    {
                        if (b == a) continue;
                        double dx = b.X - a.X, dy = b.Y - a.Y, d = dx * dx + dy * dy;
                        if (d < bd && rnd.NextDouble() < 0.5) { bd = d; best = b; }
                    }
                    if (best != null) { Pulse p = new Pulse(); p.A = a; p.B = best; pulses.Add(p); }
                }
            }
            for (int i = pulses.Count - 1; i >= 0; i--) { pulses[i].T += dt * 1.3; if (pulses[i].T >= 1) pulses.RemoveAt(i); }
        }

        // В журнале фоновые точки живут справа, чтобы не перечёркивать текст строк.
        static void Bounce(Node n, double minX, double w, double h)
        {
            if (n.X < minX) { n.X = minX; n.VX = Math.Abs(n.VX); }
            if (n.X > w) { n.X = w; n.VX = -Math.Abs(n.VX); }
            if (n.Y < 0) { n.Y = 0; n.VY = Math.Abs(n.VY); }
            if (n.Y > h) { n.Y = h; n.VY = -Math.Abs(n.VY); }
        }

        protected override void OnRender(DrawingContext dc)
        {
            dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (!animating) return;
            Build();
            double ld2 = LinkDistance * LinkDistance;
            List<Node> all = new List<Node>(ambient);
            foreach (Node s in steps) if (InView(s)) all.Add(s);
            // Связи по близости (тонкие).
            for (int i = 0; i < all.Count; i++)
            {
                Node a = all[i];
                for (int j = i + 1; j < all.Count; j++)
                {
                    Node b = all[j];
                    double dx = a.X - b.X, dy = a.Y - b.Y, d2 = dx * dx + dy * dy;
                    if (d2 > ld2) continue;
                    dc.DrawLine(pens[Lvl(0.8 * (1 - Math.Sqrt(d2) / LinkDistance))], new Point(a.X, a.Y), new Point(b.X, b.Y));
                }
            }
            // Цепочка шагов по порядку (яркая).
            for (int i = 1; i < steps.Count; i++)
                if (InView(steps[i]) || InView(steps[i - 1])) dc.DrawLine(chain, new Point(steps[i - 1].X, steps[i - 1].Y), new Point(steps[i].X, steps[i].Y));
            foreach (Pulse pu in pulses)
            {
                double x = pu.A.X + (pu.B.X - pu.A.X) * pu.T, y = pu.A.Y + (pu.B.Y - pu.A.Y) * pu.T;
                int lv = Lvl(Math.Sin(pu.T * Math.PI));
                dc.DrawEllipse(pens[lv].Brush, null, new Point(x, y), 6, 6);
                dc.DrawEllipse(glows[lv], null, new Point(x, y), 2, 2);
            }
            foreach (Node n in ambient)
            {
                double glow = 0.6 + 0.4 * Math.Sin(time * 2 + n.Phase);
                dc.DrawEllipse(halos[Lvl(glow * 0.6)], null, new Point(n.X, n.Y), n.R * 2.6, n.R * 2.6);
                dc.DrawEllipse(core, null, new Point(n.X, n.Y), n.R, n.R);
            }
            // Шаги с подписями: последние ярче, старые бледнее.
            for (int i = 0; i < steps.Count; i++)
            {
                Node n = steps[i];
                if (!InView(n)) continue;
                int age = steps.Count - 1 - i;
                double appear = Math.Min(1, (time - n.Born) * 3);
                double r = n.R * (0.4 + 0.6 * appear) + (age == 0 && running ? 1.2 * Math.Sin(time * 5) + 1.2 : 0);
                dc.DrawEllipse(halos[Lvl(age == 0 ? 0.9 : 0.5)], null, new Point(n.X, n.Y), r * 2.8, r * 2.8);
                dc.DrawEllipse(coreStep, null, new Point(n.X, n.Y), r, r);
                double vis = LogMode ? (age == 0 ? 1.0 : 0.86) : (age < 8 ? 1.0 - age * 0.06 : Math.Max(0.15, 0.5 - (age - 8) * 0.05));
                n.Ft.SetForegroundBrush(texts[Lvl(vis * appear)]);
                n.Ft.MaxTextWidth = LogMode ? Math.Max(60, ActualWidth - n.X - 24) : Math.Max(40, ColW - 40); n.Ft.MaxLineCount = 1; n.Ft.Trimming = TextTrimming.CharacterEllipsis;
                if (!Labels || n.X < -ColW) continue;
                dc.DrawText(n.Ft, new Point(n.X + 10, n.Y - n.Ft.Height / 2));
            }
        }
    }

    // Живой фон «северное сияние» (дизайн 2026). Сияние считается в маленькой картинке
    // (240x150) и растягивается на всё окно: так оно само получается мягким и почти не грузит
    // процессор. Несколько лент-занавесей медленно колышутся и переливаются зелёным, бирюзовым
    // и фиолетовым. Animate=false: неподвижная картинка. Свёрнутое окно не рисуется.
    public class Aurora : FrameworkElement
    {
        const int W = 240, H = 150;
        public bool Animate = true;
        public bool Light = false;
        public double Speed = 1.0;
        readonly WriteableBitmap bmp;
        readonly int[] buf = new int[W * H];
        readonly float[] r = new float[W * H], g = new float[W * H], b = new float[W * H];
        readonly double[] yc = new double[W], br = new double[W];
        double t = 40.0;
        bool hooked; TimeSpan last = TimeSpan.Zero; double acc;
        readonly Point[] stars; readonly double[] starA;

        // Ленты: высота края, наклон, размах волны, сила, цвет у нижнего края, цвет вверху, сдвиг фазы, длина «хвоста».
        struct Band { public double Sl, Y, Amp, Pow, Ph, Tail; public double R0, G0, B0, R1, G1, B1; }
        readonly Band[] bands;

        static Band Mk(double y, double sl, double amp, double pow, double ph, double tail, int c0, int c1)
        {
            Band k; k.Sl = sl; k.Y = y; k.Amp = amp; k.Pow = pow; k.Ph = ph; k.Tail = tail;
            k.R0 = ((c0 >> 16) & 255) / 255.0; k.G0 = ((c0 >> 8) & 255) / 255.0; k.B0 = (c0 & 255) / 255.0;
            k.R1 = ((c1 >> 16) & 255) / 255.0; k.G1 = ((c1 >> 8) & 255) / 255.0; k.B1 = (c1 & 255) / 255.0;
            return k;
        }

        public Aurora()
        {
            IsHitTestVisible = false; Focusable = false;
            bmp = new WriteableBitmap(W, H, 96, 96, PixelFormats.Pbgra32, null);
            RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.Linear);
            bands = new Band[] {
                Mk(0.52, -0.30, 0.075, 1.00, 0.0, 0.28, 0x2BF5A0, 0x18B8C8),   // главная зелёная лента
                Mk(0.36, -0.22, 0.060, 0.70, 2.1, 0.24, 0x1FD8C0, 0x6A5CF0),   // бирюзовая с фиолетовым верхом
                Mk(0.80, -0.35, 0.055, 0.50, 4.3, 0.20, 0x3DDC84, 0x2A9DF0),   // нижняя слабая
                Mk(0.20, -0.10, 0.050, 0.30, 5.7, 0.16, 0x7A6CF5, 0xC060E0)    // верхняя фиолетово-розовая дымка
            };
            Random rnd = new Random(11);
            stars = new Point[70]; starA = new double[70];
            for (int i = 0; i < stars.Length; i++)
            {
                stars[i] = new Point(rnd.NextDouble(), Math.Pow(rnd.NextDouble(), 1.6) * 0.7);
                starA[i] = 0.15 + rnd.NextDouble() * 0.45;
            }
            Paint();
            IsVisibleChanged += (s, e) => Hook();
            Loaded += (s, e) => Hook();
            Unloaded += (s, e) => { if (hooked) { hooked = false; CompositionTarget.Rendering -= OnFrame; } };
        }

        void Hook()
        {
            bool want = Animate && IsVisible;
            if (want && !hooked) { hooked = true; last = TimeSpan.Zero; CompositionTarget.Rendering += OnFrame; }
            else if (!want && hooked) { hooked = false; CompositionTarget.Rendering -= OnFrame; }
        }
        public void SetAnimate(bool on) { Animate = on; Hook(); }

        void OnFrame(object sender, EventArgs e)
        {
            TimeSpan now = ((RenderingEventArgs)e).RenderingTime;
            if (last == TimeSpan.Zero) { last = now; return; }
            double dt = (now - last).TotalSeconds; last = now;
            if (dt <= 0) return; if (dt > 0.2) dt = 0.2;
            acc += dt;
            if (acc < 1.0 / 30) return;          // не чаще 30 кадров в секунду
            Window w = Window.GetWindow(this);
            if (w != null && w.WindowState == WindowState.Minimized) { acc = 0; return; }
            t += acc * Speed; acc = 0;
            Paint();
        }

        void Paint()
        {
            Array.Clear(r, 0, r.Length); Array.Clear(g, 0, g.Length); Array.Clear(b, 0, b.Length);
            for (int k = 0; k < bands.Length; k++)
            {
                Band q = bands[k];
                for (int x = 0; x < W; x++)
                {
                    double u = x / (double)(W - 1);
                    yc[x] = q.Y + q.Sl * (u - 0.5) + q.Amp * Math.Sin(u * 6.6 + t * 0.21 + q.Ph)
                                + q.Amp * 0.55 * Math.Sin(u * 13.7 - t * 0.33 + q.Ph * 1.7)
                                + q.Amp * 0.22 * Math.Sin(u * 29.0 + t * 0.52 + q.Ph * 0.6);
                    double m1 = 0.5 + 0.5 * Math.Sin(u * 4.3 + t * 0.17 + q.Ph * 2.3);
                    double m2 = 0.6 + 0.4 * Math.Sin(u * 10.9 - t * 0.29 + q.Ph);
                    double rays = 0.78 + 0.22 * Math.Sin(u * 52.0 + 3.0 * Math.Sin(u * 6.0 + t * 0.25 + q.Ph));
                    double edgeFade = Math.Min(1.0, Math.Min(u, 1 - u) * 5 + 0.25);
                    br[x] = q.Pow * (0.25 + 0.75 * m1 * m2) * rays * edgeFade;
                }
                double inv = 1.0 / 0.045, tailInv = 1.0 / q.Tail;
                for (int y = 0; y < H; y++)
                {
                    double v = y / (double)(H - 1);
                    int row = y * W;
                    for (int x = 0; x < W; x++)
                    {
                        double d = v - yc[x];
                        double f;
                        if (d > 0) { double z = d * inv; if (z > 4) continue; f = Math.Exp(-z * z); }
                        else { double z = -d * tailInv; if (z > 5) continue; f = Math.Exp(-z); }
                        double i = f * br[x];
                        if (i < 0.003) continue;
                        double mix = d >= 0 ? 0 : Math.Min(1.0, -d * tailInv * 0.9);
                        int p = row + x;
                        r[p] += (float)(i * (q.R0 + (q.R1 - q.R0) * mix));
                        g[p] += (float)(i * (q.G0 + (q.G1 - q.G0) * mix));
                        b[p] += (float)(i * (q.B0 + (q.B1 - q.B0) * mix));
                    }
                }
            }
            double gain = Light ? 1.1 : 1.35;
            for (int p = 0; p < buf.Length; p++)
            {
                double rr = 1 - Math.Exp(-r[p] * gain), gg = 1 - Math.Exp(-g[p] * gain), bb = 1 - Math.Exp(-b[p] * gain);
                double a = Math.Max(rr, Math.Max(gg, bb));
                if (a < 0.004) { buf[p] = 0; continue; }
                buf[p] = ((int)(a * 255) << 24) | ((int)(rr * 255) << 16) | ((int)(gg * 255) << 8) | (int)(bb * 255);
            }
            bmp.WritePixels(new Int32Rect(0, 0, W, H), buf, W * 4, 0);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 2 || h < 2) return;
            if (!Light)
            {
                // Редкие звёзды под сиянием.
                for (int i = 0; i < stars.Length; i++)
                {
                    SolidColorBrush s = new SolidColorBrush(Color.FromArgb((byte)(starA[i] * 255), 0xE8, 0xFF, 0xF4)); s.Freeze();
                    double rad = 0.6 + starA[i] * 0.9;
                    dc.DrawEllipse(s, null, new Point(stars[i].X * w, stars[i].Y * h), rad, rad);
                }
            }
            dc.DrawImage(bmp, new Rect(0, 0, w, h));
        }
    }
}
