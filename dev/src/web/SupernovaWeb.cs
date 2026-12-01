// Анимация «паутина» во время работы (как граф в Obsidian).
// Каждая строка журнала становится узлом с подписью и связывается с предыдущей: видно, что выполняется по очереди.
// Чем больше шагов, тем больше паутина (и выше полоса). Фоновые точки плавают и цепляются за ближайшие узлы,
// по связям бегут импульсы, курсор мягко притягивает точки.
// Рисуется в OnRender, без тысяч WPF-элементов. Компилируется Add-Type в фоне при старте Supernova. Синтаксис C# 5.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace SupernovaUi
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
            if (LogMode) { tx = 20 + steps[idx].TX; ty = Top + idx * RowH - scroll; return; }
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
        // Журнал: цвета цепочки плавно переходят от зелёного к фиолетовому, как в туманности.
        SolidColorBrush[] logCore, logHalo; Pen[] logChain;
        static readonly Color Violet = Color.FromRgb(0x99, 0x6B, 0xFF), Teal = Color.FromRgb(0x2E, 0xE6, 0xBF);
        static Color Mix(Color a, Color b, double f) { return Color.FromRgb((byte)(a.R + (b.R - a.R) * f), (byte)(a.G + (b.G - a.G) * f), (byte)(a.B + (b.B - a.B) * f)); }
        int LogIdx(int i) { return Lvl(0.5 + 0.5 * Math.Sin(i * 0.33)); }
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
            logCore = new SolidColorBrush[16]; logHalo = new SolidColorBrush[16]; logChain = new Pen[16];
            for (int i = 0; i < 16; i++)
            {
                double f = i / 15.0; Color c = f < 0.5 ? Mix(Accent, Teal, f * 2) : Mix(Teal, Violet, (f - 0.5) * 2);
                logCore[i] = new SolidColorBrush(Color.FromArgb(230, c.R, c.G, c.B)); logCore[i].Freeze();
                logHalo[i] = new SolidColorBrush(Color.FromArgb(34, c.R, c.G, c.B)); logHalo[i].Freeze();
                SolidColorBrush lb = new SolidColorBrush(Color.FromArgb(95, c.R, c.G, c.B)); lb.Freeze();
                logChain[i] = new Pen(lb, 1.1); logChain[i].Freeze();
            }
        }
        static int Lvl(double f) { int i = (int)(f * 15.99); return i < 0 ? 0 : (i > 15 ? 15 : i); }

        void Seed()
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 10 || h < 10) return;
            int want = AmbientCount <= 0 ? 0 : Math.Max(10, Math.Min(AmbientCount, (int)(w * h / 4000)));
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
            n.Text = text; n.Born = time; n.R = LogMode ? 2.4 : 3.2;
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
                double wob = LogMode ? 0.12 : (Labels ? 1 : 4);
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
            for (int i = 0; i < all.Count && !LogMode; i++)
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
                if (InView(steps[i]) || InView(steps[i - 1])) dc.DrawLine(LogMode ? logChain[LogIdx(i)] : chain, new Point(steps[i - 1].X, steps[i - 1].Y), new Point(steps[i].X, steps[i].Y));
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
                if (LogMode)
                {
                    int li = LogIdx(i);
                    dc.DrawEllipse(logHalo[li], null, new Point(n.X, n.Y), r * (age == 0 ? 3.4 : 2.6), r * (age == 0 ? 3.4 : 2.6));
                    dc.DrawEllipse(logCore[li], null, new Point(n.X, n.Y), r, r);
                }
                else
                {
                    dc.DrawEllipse(halos[Lvl(age == 0 ? 0.9 : 0.5)], null, new Point(n.X, n.Y), r * 2.8, r * 2.8);
                    dc.DrawEllipse(coreStep, null, new Point(n.X, n.Y), r, r);
                }
                double vis = LogMode ? (age == 0 ? 1.0 : 0.86) : (age < 8 ? 1.0 - age * 0.06 : Math.Max(0.15, 0.5 - (age - 8) * 0.05));
                n.Ft.SetForegroundBrush(texts[Lvl(vis * appear)]);
                n.Ft.MaxTextWidth = LogMode ? Math.Max(60, ActualWidth - n.X - 24) : Math.Max(40, ColW - 40); n.Ft.MaxLineCount = 1; n.Ft.Trimming = TextTrimming.CharacterEllipsis;
                if (!Labels || n.X < -ColW) continue;
                dc.DrawText(n.Ft, new Point(n.X + (LogMode ? 14 : 10), n.Y - n.Ft.Height / 2));
            }
        }
    }

    // Живой фон «туманность» (дизайн 2026): мягкие облака медленно дрейфуют и переливаются
    // от зелёного к фиолетовому, звёзды мерцают. Облака считаются в маленькой картинке (240x150)
    // и растягиваются на окно, поэтому почти не грузят процессор. Свёрнутое окно не рисуется.
    public class Nebula : FrameworkElement
    {
        const int W = 240, H = 150;
        public bool Animate = true;
        public bool Light = false;
        public double Speed = 1.0;
        readonly WriteableBitmap bmp;
        readonly int[] buf = new int[W * H];
        readonly double[] n = new double[W * H], tmp = new double[W * H];
        readonly double[][,] grids; readonly double[] gw = { 0.62, 0.22, 0.62 };
        readonly double[] gdx = { 0.010, -0.018, 0.006 }, gdy = { 0.004, 0.009, -0.003 };
        double t = 20.0;
        bool hooked; TimeSpan last = TimeSpan.Zero; double acc;
        readonly Point[] stars; readonly SolidColorBrush[] starBr; readonly double[] starR;

        public Nebula()
        {
            IsHitTestVisible = false; Focusable = false;
            bmp = new WriteableBitmap(W, H, 96, 96, PixelFormats.Pbgra32, null);
            RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.Linear);
            Random rnd = new Random(1);
            int[,] sizes = { { 7, 11 }, { 14, 22 }, { 4, 6 } };
            grids = new double[3][,];
            for (int k = 0; k < 3; k++)
            {
                grids[k] = new double[sizes[k, 0], sizes[k, 1]];
                for (int y = 0; y < sizes[k, 0]; y++) for (int x = 0; x < sizes[k, 1]; x++) grids[k][y, x] = rnd.NextDouble();
            }
            Random rs = new Random(3);
            stars = new Point[140]; starBr = new SolidColorBrush[140]; starR = new double[140];
            for (int i = 0; i < stars.Length; i++)
            {
                double b = 0.3 + rs.NextDouble() * 0.7;
                stars[i] = new Point(rs.NextDouble(), rs.NextDouble());
                starR[i] = 0.6 + b * 0.9;
                starBr[i] = new SolidColorBrush(Color.FromArgb((byte)(b * 230), 0xE8, 0xFF, 0xF4));
                starBr[i].Opacity = 0.7;
            }
            Paint();
            IsVisibleChanged += (s, e) => Hook();
            Loaded += (s, e) => Hook();
            Unloaded += (s, e) => { if (hooked) { hooked = false; CompositionTarget.Rendering -= OnFrame; } };
        }

        void Hook()
        {
            bool want = Animate && IsVisible;
            if (want && !hooked)
            {
                hooked = true; last = TimeSpan.Zero; CompositionTarget.Rendering += OnFrame;
                // Мерцание звёзд: у каждой своя скорость, анимацию ведёт сам WPF.
                Random rs = new Random(5);
                foreach (SolidColorBrush b in starBr)
                {
                    var an = new System.Windows.Media.Animation.DoubleAnimation(0.25, 1.0, new Duration(TimeSpan.FromSeconds(1.5 + rs.NextDouble() * 3.5)));
                    an.AutoReverse = true; an.RepeatBehavior = System.Windows.Media.Animation.RepeatBehavior.Forever;
                    an.BeginTime = TimeSpan.FromSeconds(rs.NextDouble() * 3);
                    b.BeginAnimation(Brush.OpacityProperty, an);
                }
            }
            else if (!want && hooked)
            {
                hooked = false; CompositionTarget.Rendering -= OnFrame;
                foreach (SolidColorBrush b in starBr) b.BeginAnimation(Brush.OpacityProperty, null);
            }
        }
        public void SetAnimate(bool on) { Animate = on; Hook(); }

        void OnFrame(object sender, EventArgs e)
        {
            TimeSpan now = ((RenderingEventArgs)e).RenderingTime;
            if (last == TimeSpan.Zero) { last = now; return; }
            double dt = (now - last).TotalSeconds; last = now;
            if (dt <= 0) return; if (dt > 0.2) dt = 0.2;
            acc += dt;
            if (acc < 1.0 / 20) return;          // облака медленные: 20 кадров в секунду достаточно
            Window w = Window.GetWindow(this);
            if (w != null && w.WindowState == WindowState.Minimized) { acc = 0; return; }
            t += acc * Speed; acc = 0;
            Paint();
        }

        static double Smooth(double f) { return f * f * (3 - 2 * f); }

        void Paint()
        {
            Array.Clear(n, 0, n.Length);
            for (int k = 0; k < 3; k++)
            {
                double[,] g = grids[k]; int gh = g.GetLength(0), gwid = g.GetLength(1);
                double ox = gdx[k] * t, oy = gdy[k] * t, wgt = gw[k];
                for (int y = 0; y < H; y++)
                {
                    double Y = (y / (double)H + oy) * gh; Y -= Math.Floor(Y / gh) * gh;
                    int y0 = (int)Y; double fy = Smooth(Y - y0); int y1 = (y0 + 1) % gh; y0 %= gh;
                    int row = y * W;
                    for (int x = 0; x < W; x++)
                    {
                        double X = (x / (double)W + ox) * gwid; X -= Math.Floor(X / gwid) * gwid;
                        int x0 = (int)X; double fx = Smooth(X - x0); int x1 = (x0 + 1) % gwid; x0 %= gwid;
                        double a = g[y0, x0], b = g[y0, x1], c = g[y1, x0], d = g[y1, x1];
                        n[row + x] += wgt * ((a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy);
                    }
                }
            }
            // Сглаживание 5x5 (по строкам, затем по столбцам), чтобы облака были мягкими.
            for (int y = 0; y < H; y++) { int row = y * W; for (int x = 0; x < W; x++) { double s = 0; for (int q = -2; q <= 2; q++) s += n[row + ((x + q + W) % W)]; tmp[row + x] = s / 5; } }
            for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) { double s = 0; for (int q = -2; q <= 2; q++) s += tmp[((y + q + H) % H) * W + x]; n[y * W + x] = s / 5; }
            double gain = Light ? 1.9 : 1.6;
            for (int y = 0; y < H; y++)
            {
                double v = y / (double)H;
                for (int x = 0; x < W; x++)
                {
                    double u = x / (double)W;
                    double e = n[y * W + x] - 0.55; if (e <= 0) { buf[y * W + x] = 0; continue; }
                    double neb = Math.Pow(e, 1.6) * 2.4;
                    double mp = u * 1.1 - 0.1 + 0.15 * Math.Sin(t * 0.05 + v * 3); if (mp < 0) mp = 0; if (mp > 1) mp = 1;
                    double tw = Math.Sin(t * 0.07 + u * 4); tw *= tw * 0.2;
                    double r = (0.13 * (1 - mp) + 0.44 * mp) * 0.8 + 0.15 * tw;
                    double g = (0.88 * (1 - mp) + 0.32 * mp) * 0.8 + 0.85 * tw;
                    double b = (0.48 * (1 - mp) + 0.78 * mp) * 0.8 + 0.75 * tw;
                    double k = neb * 0.55 * gain;
                    double rr = 1 - Math.Exp(-r * k), gg = 1 - Math.Exp(-g * k), bb = 1 - Math.Exp(-b * k);
                    double al = Math.Max(rr, Math.Max(gg, bb));
                    if (al < 0.004) { buf[y * W + x] = 0; continue; }
                    buf[y * W + x] = ((int)(al * 255) << 24) | ((int)(rr * 255) << 16) | ((int)(gg * 255) << 8) | (int)(bb * 255);
                }
            }
            bmp.WritePixels(new Int32Rect(0, 0, W, H), buf, W * 4, 0);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 2 || h < 2) return;
            dc.DrawImage(bmp, new Rect(0, 0, w, h));
            if (!Light)
                for (int i = 0; i < stars.Length; i++)
                    dc.DrawEllipse(starBr[i], null, new Point(stars[i].X * w, stars[i].Y * h), starR[i], starR[i]);
        }
    }
}
