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

    // Светящаяся сфера из точек и линий на экране «Обзор» (дизайн 2026). Медленно вращается,
    // ближние точки ярче и крупнее, дальние тусклее. Animate=false: неподвижная картинка.
    public class Sphere : FrameworkElement
    {
        struct P3 { public double X, Y, Z; }
        readonly List<P3> pts = new List<P3>();
        readonly List<int[]> edges = new List<int[]>();
        public Color Accent = Color.FromRgb(0x2E, 0xE6, 0xB0);
        public bool Animate = true;
        public double Speed = 0.10;
        double angle = 0.6, tilt = 0.38;
        bool hooked; TimeSpan last = TimeSpan.Zero;
        Pen[] pens; SolidColorBrush[] dots; SolidColorBrush[] halo; Color built;

        public Sphere()
        {
            IsHitTestVisible = false;
            Random rnd = new Random(7);
            int n = 190;
            double ga = Math.PI * (3 - Math.Sqrt(5));
            for (int i = 0; i < n; i++)
            {
                double y = 1 - (i + 0.5) * 2.0 / n;
                double r = Math.Sqrt(1 - y * y);
                double th = ga * i + (rnd.NextDouble() - 0.5) * 0.35;
                double k = 1 + (rnd.NextDouble() - 0.5) * 0.04;
                P3 p; p.X = Math.Cos(th) * r * k; p.Y = y * k; p.Z = Math.Sin(th) * r * k;
                pts.Add(p);
            }
            for (int i = 0; i < n; i++)
            {
                // Каждая точка соединяется с тремя ближайшими: получается сетка-паутина.
                int[] best = new int[] { -1, -1, -1 }; double[] bd = new double[] { 9, 9, 9 };
                for (int j = 0; j < n; j++)
                {
                    if (j == i) continue;
                    double dx = pts[i].X - pts[j].X, dy = pts[i].Y - pts[j].Y, dz = pts[i].Z - pts[j].Z;
                    double d = dx * dx + dy * dy + dz * dz;
                    for (int q = 0; q < 3; q++) { if (d < bd[q]) { for (int s = 2; s > q; s--) { bd[s] = bd[s - 1]; best[s] = best[s - 1]; } bd[q] = d; best[q] = j; break; } }
                }
                for (int q = 0; q < 3; q++) { int j = best[q]; if (j > i || (j >= 0 && !Has(j, i))) edges.Add(new int[] { i, j }); }
            }
            IsVisibleChanged += (s, e) => Hook();
            Loaded += (s, e) => Hook();
            Unloaded += (s, e) => { if (hooked) { hooked = false; CompositionTarget.Rendering -= OnFrame; } };
        }
        bool Has(int a, int b) { foreach (int[] e in edges) if ((e[0] == a && e[1] == b) || (e[0] == b && e[1] == a)) return true; return false; }

        void Hook()
        {
            bool want = Animate && IsVisible;
            if (want && !hooked) { hooked = true; last = TimeSpan.Zero; CompositionTarget.Rendering += OnFrame; }
            else if (!want && hooked) { hooked = false; CompositionTarget.Rendering -= OnFrame; }
        }
        public void SetAnimate(bool on) { Animate = on; Hook(); InvalidateVisual(); }

        void OnFrame(object sender, EventArgs e)
        {
            TimeSpan now = ((RenderingEventArgs)e).RenderingTime;
            if (last == TimeSpan.Zero) { last = now; return; }
            double dt = (now - last).TotalSeconds;
            if (dt < 0.033) return;
            last = now;
            if (dt > 0.2) dt = 0.2;
            angle += Speed * dt;
            InvalidateVisual();
        }

        void Build()
        {
            if (pens != null && built == Accent) return;
            built = Accent; pens = new Pen[16]; dots = new SolidColorBrush[16]; halo = new SolidColorBrush[16];
            for (int i = 0; i < 16; i++)
            {
                SolidColorBrush b = new SolidColorBrush(Color.FromArgb((byte)(8 + i * 7), Accent.R, Accent.G, Accent.B)); b.Freeze();
                pens[i] = new Pen(b, 0.9); pens[i].Freeze();
                dots[i] = new SolidColorBrush(Color.FromArgb((byte)(50 + i * 13), Accent.R, Accent.G, Accent.B)); dots[i].Freeze();
                halo[i] = new SolidColorBrush(Color.FromArgb((byte)(i * 3), Accent.R, Accent.G, Accent.B)); halo[i].Freeze();
            }
        }
        static int Lvl(double f) { int i = (int)(f * 15.99); return i < 0 ? 0 : (i > 15 ? 15 : i); }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth, h = ActualHeight;
            if (w < 20 || h < 20) return;
            Build();
            double R = Math.Min(w, h) * 0.46, cx = w / 2, cy = h / 2;
            // Мягкое свечение позади сферы.
            RadialGradientBrush g = new RadialGradientBrush();
            g.GradientStops.Add(new GradientStop(Color.FromArgb(60, Accent.R, Accent.G, Accent.B), 0));
            g.GradientStops.Add(new GradientStop(Color.FromArgb(18, Accent.R, Accent.G, Accent.B), 0.6));
            g.GradientStops.Add(new GradientStop(Color.FromArgb(0, Accent.R, Accent.G, Accent.B), 1));
            dc.DrawEllipse(g, null, new Point(cx, cy), R * 1.25, R * 1.25);
            int n = pts.Count;
            double[] sx = new double[n], sy = new double[n], sz = new double[n];
            double ca = Math.Cos(angle), sa = Math.Sin(angle), ct = Math.Cos(tilt), st = Math.Sin(tilt);
            for (int i = 0; i < n; i++)
            {
                P3 p = pts[i];
                double x = p.X * ca + p.Z * sa, z = -p.X * sa + p.Z * ca, y = p.Y;
                double y2 = y * ct - z * st, z2 = y * st + z * ct;
                sx[i] = cx + x * R; sy[i] = cy + y2 * R; sz[i] = z2;
            }
            foreach (int[] e in edges)
            {
                double f = ((sz[e[0]] + sz[e[1]]) / 2 + 1) / 2;
                dc.DrawLine(pens[Lvl(0.15 + f * 0.85)], new Point(sx[e[0]], sy[e[0]]), new Point(sx[e[1]], sy[e[1]]));
            }
            for (int i = 0; i < n; i++)
            {
                double f = (sz[i] + 1) / 2;
                double r = 0.8 + f * 1.9;
                if (f > 0.55) dc.DrawEllipse(halo[Lvl(f)], null, new Point(sx[i], sy[i]), r * 3.2, r * 3.2);
                dc.DrawEllipse(dots[Lvl(0.1 + f * 0.9)], null, new Point(sx[i], sy[i]), r, r);
            }
        }
    }
}
