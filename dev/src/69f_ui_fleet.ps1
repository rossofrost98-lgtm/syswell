# ------------------------------------------------------------------------------------
#  «Парк ПК»: здоровье всех компьютеров по кабинетам на одном экране (для админа/школы)
#  «Что ломается чаще всего»: счётчик проблем по всем проверкам этого ПК
# ------------------------------------------------------------------------------------

# =============================== Что ломается чаще всего ===============================
$script:ProbStatsPath = Join-Path $env:SUPERNOVA_ROOT 'Supernova\problem_stats.json'

function Get-ProblemStats {
    $st = @{ runs = 0; items = @{} }
    try {
        if (Test-Path -LiteralPath $script:ProbStatsPath) {
            $j = [IO.File]::ReadAllText($script:ProbStatsPath) | ConvertFrom-Json
            $st.runs = [int]$j.runs
            if ($j.items) { foreach ($p in $j.items.PSObject.Properties) { $st.items[$p.Name] = @{ n = [int]$p.Value.n; first = [string]$p.Value.first; last = [string]$p.Value.last; lvl = [string]$p.Value.lvl; a = [string]$p.Value.a } } }
        }
    } catch {}
    return $st
}
function Save-ProblemStats($st) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:ProbStatsPath))
        $items = [ordered]@{}
        foreach ($k in @($st.items.Keys | Sort-Object)) { $it = $st.items[$k]; $items[$k] = [ordered]@{ n = [int]$it.n; first = [string]$it.first; last = [string]$it.last; lvl = [string]$it.lvl; a = [string]$it.a } }
        $o = [ordered]@{ runs = [int]$st.runs; items = $items }
        [IO.File]::WriteAllText($script:ProbStatsPath, ($o | ConvertTo-Json -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding $false))
    } catch {}
}
# После каждой обычной проверки: каждая найденная проблема (ошибка или замечание) считается один раз.
function Add-ProblemStats($rows) {
    $st = Get-ProblemStats
    $st.runs = [int]$st.runs + 1
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $seen = @{}
    foreach ($r in @($rows)) {
        $lvl = [string]$r['Level']; if ($lvl -ne 'bad' -and $lvl -ne 'warn') { continue }
        $t = ([string]$r['Title']).Trim(); if (-not $t -or $seen.ContainsKey($t)) { continue }
        $seen[$t] = 1
        if (-not $st.items.ContainsKey($t)) { $st.items[$t] = @{ n = 0; first = $today; last = $today; lvl = $lvl; a = '' } }
        $it = $st.items[$t]; $it.n = [int]$it.n + 1; $it.last = $today; $it.lvl = $lvl
        $a = [string]$r['ActionId']; if ($a) { $it.a = $a }
    }
    # Файл не растёт бесконечно: храним 200 самых частых проблем.
    if ($st.items.Count -gt 200) {
        $keep = @($st.items.Keys | Sort-Object { [int]$st.items[$_].n } -Descending | Select-Object -First 200)
        $n = @{}; foreach ($k in $keep) { $n[$k] = $st.items[$k] }; $st.items = $n
    }
    Save-ProblemStats $st
}
function New-StatsBar([double]$part, [string]$lvl) {
    $g = New-Object System.Windows.Controls.Grid; $g.Width = 150; $g.Height = 8; $g.VerticalAlignment = 'Center'
    $tr = New-Object System.Windows.Controls.Border; $tr.CornerRadius = '4'; $tr.Background = Br '#1AFFFFFF'
    [void]$g.Children.Add($tr)
    $f = New-Object System.Windows.Controls.Border; $f.CornerRadius = '4'; $f.HorizontalAlignment = 'Left'
    $f.Width = [math]::Max(6, [math]::Min(150, 150 * $part))
    if ($lvl -eq 'bad') { $f.Background = Br '#F87171' } else { $f.Background = Br '#F5A524' }
    [void]$g.Children.Add($f)
    return $g
}
function New-ProblemStatsWindow($st) {
    $win = New-DarkWindow (T 'Что ломается чаще всего') 880 600
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '18'
    $runs = [int]$st.runs
    $items = @($st.items.Keys | ForEach-Object { $it = $st.items[$_]; [pscustomobject]@{ T = [string]$_; N = [int]$it.n; Last = [string]$it.last; First = [string]$it.first; Lvl = [string]$it.lvl; A = [string]$it.a } } | Sort-Object @{ Expression = { $_.N }; Descending = $true }, @{ Expression = { $_.Last }; Descending = $true })
    $top = New-Object System.Windows.Controls.StackPanel; $top.Margin = '0,0,0,14'
    [void]$top.Children.Add((New-Tb (T 'Что ломается чаще всего') 20 '#E6EFEA' $true))
    $sub = New-Tb ((T 'Проверок на этом компьютере:') + ' ' + $runs + '. ' + (T 'Сверху то, что находится чаще всего: это стоит чинить в первую очередь.')) 13 '#8C9A93'
    $sub.Margin = '0,4,0,0'; [void]$top.Children.Add($sub)
    [System.Windows.Controls.DockPanel]::SetDock($top, 'Top'); [void]$dp.Children.Add($top)
    $bp = New-Object System.Windows.Controls.StackPanel; $bp.Orientation = 'Horizontal'; $bp.HorizontalAlignment = 'Right'; $bp.Margin = '0,12,0,0'
    $bReset = New-DlgButton (T 'Сбросить статистику'); $bClose = New-DlgButton (T 'Закрыть') 'BtnBase'
    $bReset.IsEnabled = ($items.Count -gt 0)
    $bReset.Add_Click({ param($s, $e)
        $w = [System.Windows.Window]::GetWindow($s)
        if ((Show-SwDialog $w (T 'Обнулить статистику проблем этого компьютера?') $script:AppTitle 'YesNo' 'Question') -ne 'Yes') { return }
        try { Remove-Item -LiteralPath $script:ProbStatsPath -Force -ErrorAction SilentlyContinue } catch {}
        $w.Close()
    })
    $bClose.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).Close() })
    [void]$bp.Children.Add($bReset); [void]$bp.Children.Add($bClose)
    [System.Windows.Controls.DockPanel]::SetDock($bp, 'Bottom'); [void]$dp.Children.Add($bp)
    if (-not $items.Count) {
        $em = New-Tb (T 'Пока нет данных. Статистика копится после каждой проверки компьютера: запустите проверку, и здесь появятся найденные проблемы.') 14 '#9FB3AC'
        $em.Margin = '0,20,0,0'; [void]$dp.Children.Add($em)
    } else {
        $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
        $sp = New-Object System.Windows.Controls.StackPanel
        $max = [math]::Max(1, $runs)
        foreach ($it in @($items | Select-Object -First 40)) {
            $row = New-Object System.Windows.Controls.Border; $row.CornerRadius = '12'; $row.Padding = '14,10'; $row.Margin = '0,0,0,8'; $row.BorderThickness = '1'
            try { $row.Background = $script:Window.FindResource('GlassBg'); $row.BorderBrush = $script:Window.FindResource('GlassBorder') } catch { $row.Background = Br '#111513' }
            $g = New-Object System.Windows.Controls.Grid
            foreach ($w0 in @('14', '*', '170', '160', '170')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $w0; [void]$g.ColumnDefinitions.Add($cd) }
            $dot = New-Object System.Windows.Shapes.Ellipse; $dot.Width = 9; $dot.Height = 9; $dot.VerticalAlignment = 'Center'
            if ($it.Lvl -eq 'bad') { $dot.Fill = Br '#F87171' } else { $dot.Fill = Br '#F5A524' }
            [void]$g.Children.Add($dot)
            $tt = New-Tb $it.T 14 '#E6EFEA'; $tt.Margin = '10,0,12,0'; $tt.VerticalAlignment = 'Center'
            [System.Windows.Controls.Grid]::SetColumn($tt, 1); [void]$g.Children.Add($tt)
            $bar = New-StatsBar ($it.N / $max) $it.Lvl; [System.Windows.Controls.Grid]::SetColumn($bar, 2); [void]$g.Children.Add($bar)
            $cs = New-Object System.Windows.Controls.StackPanel; $cs.Margin = '12,0,8,0'; $cs.VerticalAlignment = 'Center'
            [void]$cs.Children.Add((New-Tb ([string]$it.N + ' ' + (T 'из') + ' ' + $runs) 13 '#E6EFEA' $true))
            $lt = ''; try { $lt = (T 'последний раз') + ' ' + ([datetime]::ParseExact($it.Last, 'yyyy-MM-dd', $null)).ToString('dd.MM.yyyy') } catch {}
            [void]$cs.Children.Add((New-Tb $lt 11 '#8C9A93'))
            [System.Windows.Controls.Grid]::SetColumn($cs, 3); [void]$g.Children.Add($cs)
            if ($it.A -and $it.A -ne 'reboot-now') {
                $lbl = 'Исправить'; if ($it.A.StartsWith('nav:')) { $lbl = 'Перейти' } elseif ($script:ActionLabels.ContainsKey($it.A)) { $lbl = $script:ActionLabels[$it.A] }
                $fb = New-Object System.Windows.Controls.Button; $fb.Content = (T $lbl); $fb.Tag = $it.A; $fb.Padding = '12,5'; $fb.VerticalAlignment = 'Center'; $fb.HorizontalAlignment = 'Right'
                try { $fb.Style = $script:Window.FindResource('BtnGhost') } catch {}
                $fb.Add_Click({ param($s, $e) $id = [string]$s.Tag; [System.Windows.Window]::GetWindow($s).Close(); try { Invoke-NextStep $id } catch { Append-Log ('Исправление: ' + $_.Exception.Message) } })
                [System.Windows.Controls.Grid]::SetColumn($fb, 4); [void]$g.Children.Add($fb)
            }
            $row.Child = $g; [void]$sp.Children.Add($row)
        }
        $sv.Content = $sp; [void]$dp.Children.Add($sv)
    }
    $win.Content = $dp
    return $win
}
function Show-ProblemStats { $w = New-ProblemStatsWindow (Get-ProblemStats); [void]$w.ShowDialog() }

# ====================================== Парк ПК ======================================
# Компьютеры из строк «Кабинет 12: 192.168.1.10-40» (как на странице «Сеть»). Возвращает @{ Ip; Group }.
function ConvertTo-FleetIpGroups([string]$text) {
    $out = New-Object System.Collections.ArrayList; $seen = @{}
    foreach ($line in @(([string]$text) -split '\r?\n')) {
        $g = ''; $body = $line
        if ($line -match '^\s*([^:\d][^:]*):(.*)$') { $g = $Matches[1].Trim(); $body = $Matches[2] }
        foreach ($tok in @($body -split '[\s,;]+' | Where-Object { $_ })) {
            $ips = New-Object System.Collections.Generic.List[string]
            if ($tok -match '^(\d{1,3}\.\d{1,3}\.\d{1,3})\.(\d{1,3})-(\d{1,3})$') {
                $a = [int]$Matches[2]; $b = [int]$Matches[3]; $pre = $Matches[1]
                for ($i = [math]::Min($a, $b); $i -le [math]::Min(254, [math]::Max($a, $b)); $i++) { $ips.Add($pre + '.' + $i) }
            } elseif ($tok -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}/24$') {
                for ($i = 1; $i -le 254; $i++) { $ips.Add($Matches[1] + '.' + $Matches[2] + '.' + $Matches[3] + '.' + $i) }
            } elseif ($tok -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$') { $ips.Add($tok) }
            foreach ($ip in $ips) { if (-not $seen.ContainsKey($ip) -and $out.Count -lt 1024) { $seen[$ip] = 1; [void]$out.Add(@{ Ip = $ip; Group = $g }) } }
        }
    }
    return @($out)
}
function Get-ComplaintCategory([string]$t) {
    $l = ([string]$t).ToLower()
    if ($l -match 'принтер|печат|сканер') { return 'Принтер и печать' }
    if ($l -match 'интернет|сеть|сети|wi-?fi|вай-?фай|браузер|сайт') { return 'Интернет и сеть' }
    if ($l -match 'медлен|тормоз|завис|долго|глючит|лагает') { return 'Медленно работает, зависает' }
    if ($l -match 'звук|колонк|наушник|микрофон') { return 'Звук и микрофон' }
    if ($l -match 'мыш|клавиатур') { return 'Мышь и клавиатура' }
    if ($l -match 'экран|монитор|проектор|изображен') { return 'Экран и проектор' }
    if ($l -match 'парол|вход|войти|учётн|учетн') { return 'Вход и пароль' }
    if ($l -match 'не включ|выключ|перезагруж|синий экран') { return 'Включение и сбои' }
    return 'Другое'
}
# Почему ПК требует внимания и насколько срочно (Weight: 40 и больше - «требует внимания»).
function Set-FleetAttention($r) {
    $why = @(); $w = 0
    if ($r.DiskBad) { $why += (T 'неисправен диск'); $w += 100 }
    if ([string]$r.Score -match '^\d+$') { $s = [int]$r.Score; if ($s -lt 60) { $why += ((T 'низкая оценка') + ' ' + $s); $w += 80 } elseif ($s -lt 85) { $w += 15 } }
    if ($r.DeltaN -le -10) { $why += ((T 'хуже на') + ' ' + (-$r.DeltaN)); $w += 40 }
    if ($r.Complaints -gt 0) { $why += ((T 'жалобы:') + ' ' + $r.Complaints); $w += 50 }
    if (-not $r.Known) { $why += (T 'не обслуживался'); $w += 5 }
    elseif ($r.LastDays -gt 30) { $why += (T 'давно не обслуживался'); $w += 10 }
    $r.Why = ($why -join ', '); $r.Weight = $w
}
function New-FleetRow([string]$name, [string]$group, [string]$ip, [bool]$known) {
    return @{ Name = $name; Group = $group; Ip = $ip; Score = ''; Delta = ''; DeltaN = 0; Disk = ''; DiskBad = $false; Last = ''; LastDays = -1; Complaints = 0; ComplaintText = ''; Probs = @(); Online = $null; Known = $known; Why = ''; Weight = 0 }
}
# Сводит историю обслуживания, жалобы и список «Сеть» в одну таблицу. Без интерфейса: проверяется в SelfTest.
function Get-FleetData($hist, $inbox, [string]$ipText, [datetime]$now) {
    $rows = New-Object System.Collections.ArrayList; $byIp = @{}
    foreach ($k in @($hist.Keys)) {
        $l = @($hist[$k]); if (-not $l.Count) { continue }
        $a = $l[$l.Count - 1]; $b = $null; if ($l.Count -gt 1) { $b = $l[$l.Count - 2] }
        $r = New-FleetRow ([string]$k) ([string]$a.g) ([string]$a.ip) $true
        $r.Score = [string]$a.s; $r.Disk = [string]$a.disk; $r.Last = [string]$a.d
        $r.DiskBad = [bool]([string]$a.disk -and [string]$a.disk -notlike 'ok*')
        if ($b -and [string]$a.s -match '^\d+$' -and [string]$b.s -match '^\d+$') { $r.DeltaN = [int]$a.s - [int]$b.s; if ($r.DeltaN -gt 0) { $r.Delta = '+' + $r.DeltaN } elseif ($r.DeltaN -lt 0) { $r.Delta = [string]$r.DeltaN } }
        try { $r.LastDays = [int]($now - [datetime]::ParseExact(([string]$a.d), 'yyyy-MM-dd HH:mm', $null)).TotalDays } catch {}
        if ($a.p) { $r.Probs = @($a.p | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
        [void]$rows.Add($r)
        if ($r.Ip) { $byIp[$r.Ip] = $r }
    }
    $ranges = @(ConvertTo-FleetIpGroups $ipText)
    foreach ($x in $ranges) { if ($byIp.ContainsKey($x.Ip) -and -not $byIp[$x.Ip].Group -and $x.Group) { $byIp[$x.Ip].Group = $x.Group } }
    $byKey = @{}; foreach ($r in $rows) { $byKey[(ConvertTo-PcKey $r.Name)] = $r }
    $cats = @{}
    foreach ($e in @($inbox)) {
        $o = $e[1]; if (-not $o) { continue }
        $t = $null; try { $t = [datetime]::ParseExact(([string]$o.time), 'yyyy-MM-dd HH:mm:ss', $null) } catch {}
        if ($t -and ($now - $t).TotalDays -gt 30) { continue }
        $cat = Get-ComplaintCategory ([string]$o.text); $cats[$cat] = [int]$cats[$cat] + 1
        $r = $byKey[(ConvertTo-PcKey ([string]$o.pc))]; if (-not $r -and [string]$o.ip) { $r = $byIp[[string]$o.ip] }
        if ($r) { $r.Complaints++; if (-not $r.ComplaintText) { $r.ComplaintText = [string]$o.text } }
    }
    foreach ($r in $rows) { Set-FleetAttention $r }
    $pf = @{}; foreach ($r in $rows) { foreach ($p in @($r.Probs)) { $pf[$p] = [int]$pf[$p] + 1 } }
    return @{ Rows = $rows; Ranges = $ranges; ProbFreq = $pf; Cats = $cats; ByIp = $byIp; Pinged = $false }
}
# Результат опроса «кто в сети»: отмечает ПК и добавляет найденные включённые ПК, которых нет в истории.
function Set-FleetOnline($data, $online) {
    foreach ($r in $data.Rows) { if ($r.Ip -and $online.ContainsKey($r.Ip)) { $r.Online = [bool]$online[$r.Ip] } }
    foreach ($x in @($data.Ranges)) {
        if ($data.ByIp.ContainsKey($x.Ip) -or -not $online.ContainsKey($x.Ip) -or -not $online[$x.Ip]) { continue }
        $r = New-FleetRow (T '(не обслуживался)') $x.Group $x.Ip $false; $r.Online = $true
        Set-FleetAttention $r; [void]$data.Rows.Add($r); $data.ByIp[$x.Ip] = $r
    }
    $data.Pinged = $true
}
# Опрос «кто в сети» в отдельном потоке, чтобы окно не подвисало.
$script:FleetPingCode = {
    param($ips)
    $res = @{}
    $list = @($ips)
    for ($i = 0; $i -lt $list.Count; $i += 128) {
        $tasks = @{}
        foreach ($ip in @($list[$i..([math]::Min($list.Count, $i + 128) - 1)])) { try { $tasks[$ip] = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($ip, 900) } catch { $res[$ip] = $false } }
        foreach ($ip in @($tasks.Keys)) { try { [void]$tasks[$ip].Wait(2500); $res[$ip] = ($tasks[$ip].Status -eq 'RanToCompletion' -and $tasks[$ip].Result.Status -eq 'Success') } catch { $res[$ip] = $false } }
    }
    return $res
}
function Start-FleetPing {
    $f = $script:Fleet; if (-not $f) { return }
    $ips = @(@($f.Data.Rows | ForEach-Object { $_.Ip }) + @($f.Data.Ranges | ForEach-Object { $_.Ip }) | Where-Object { $_ } | Select-Object -Unique)
    if (-not $ips.Count) { return }
    $f.Header.Text = $f.Header.Text + '  ·  ' + (T 'проверяю, кто в сети…')
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:FleetPingCode.ToString()).AddArgument($ips)
    $f.PingPs = $ps; $f.PingH = $ps.BeginInvoke()
    $f.Timer = New-Object System.Windows.Threading.DispatcherTimer; $f.Timer.Interval = [TimeSpan]::FromMilliseconds(400)
    $f.Timer.Add_Tick({
        $f = $script:Fleet
        if (-not $f -or -not $f.PingH) { try { $this.Stop() } catch {}; return }
        if (-not $f.PingH.IsCompleted) { return }
        $f.Timer.Stop()
        $res = @{}
        try { $o = $f.PingPs.EndInvoke($f.PingH); if ($o.Count -gt 0) { $b0 = $o[0]; if ($b0 -is [System.Management.Automation.PSObject]) { $b0 = $b0.BaseObject }; if ($b0 -is [hashtable]) { $res = $b0 } } } catch {}
        try { $f.PingPs.Runspace.Close(); $f.PingPs.Dispose() } catch {}
        $f.PingPs = $null; $f.PingH = $null
        Set-FleetOnline $f.Data $res
        Update-FleetView
    })
    $f.Timer.Start()
}
function Stop-FleetPing {
    $f = $script:Fleet; if (-not $f) { return }
    try { if ($f.Timer) { $f.Timer.Stop() } } catch {}
    try { if ($f.PingPs) { $f.PingPs.Stop(); $f.PingPs.Runspace.Close(); $f.PingPs.Dispose() } } catch {}
    $f.PingPs = $null; $f.PingH = $null
}
function Get-ScoreBrush([string]$s) {
    if ($s -notmatch '^\d+$') { return (Br '#8C9A93') }
    $n = [int]$s; if ($n -ge 85) { return (Br '#3DDC84') }; if ($n -ge 60) { return (Br '#F5A524') }; return (Br '#F87171')
}
function New-FleetCard([string]$title, [int]$pcs, $online, [string]$avg, [int]$attn) {
    $c = New-Object System.Windows.Controls.Border; $c.CornerRadius = '14'; $c.Padding = '14,10'; $c.Margin = '0,0,10,10'; $c.BorderThickness = '1'; $c.MinWidth = 170
    try { $c.Background = $script:Window.FindResource('GlassBg'); $c.BorderBrush = $script:Window.FindResource('GlassBorder') } catch { $c.Background = Br '#111513' }
    $sp = New-Object System.Windows.Controls.StackPanel
    [void]$sp.Children.Add((New-Tb $title 14 '#E6EFEA' $true))
    $l2 = (T 'ПК:') + ' ' + $pcs; if ($null -ne $online) { $l2 += '  ·  ' + (T 'в сети:') + ' ' + $online }
    [void]$sp.Children.Add((New-Tb $l2 12 '#8C9A93'))
    $sc = New-Tb $(if ($avg) { (T 'средняя оценка:') + ' ' + $avg } else { (T 'оценки нет') }) 13; $sc.Foreground = Get-ScoreBrush $avg; $sc.Margin = '0,4,0,0'
    [void]$sp.Children.Add($sc)
    $at = New-Tb ((T 'требуют внимания:') + ' ' + $attn) 12 $(if ($attn -gt 0) { '#F5A524' } else { '#8C9A93' })
    [void]$sp.Children.Add($at)
    $c.Child = $sp
    return $c
}
function New-FleetTopList([string]$title, $pairs, [string]$unit) {
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '0,0,24,0'
    [void]$sp.Children.Add((New-Tb $title 13 '#9FB3AC' $true))
    if (-not @($pairs).Count) { [void]$sp.Children.Add((New-Tb (T 'нет данных') 12 '#5F6E68')) }
    foreach ($p in @($pairs)) { $t = New-Tb ('•  ' + $p.Name + ' — ' + $p.Value + ' ' + $unit) 13 '#E6EFEA'; $t.Margin = '0,3,0,0'; [void]$sp.Children.Add($t) }
    return $sp
}
# Перерисовывает сводку, карточки кабинетов и таблицу (после открытия и после опроса «кто в сети»).
function Update-FleetView {
    $f = $script:Fleet; if (-not $f) { return }
    $rows = @($f.Data.Rows)
    $scs = @($rows | Where-Object { [string]$_.Score -match '^\d+$' } | ForEach-Object { [int]$_.Score })
    $avg = ''; if ($scs.Count) { $avg = [string][math]::Round(($scs | Measure-Object -Average).Average) }
    $attn = @($rows | Where-Object { $_.Weight -ge 40 }).Count
    $compl = 0; foreach ($r in $rows) { $compl += [int]$r.Complaints }
    $h = (T 'Компьютеров:') + ' ' + $rows.Count
    if ($f.Data.Pinged) { $h += '  ·  ' + (T 'в сети:') + ' ' + @($rows | Where-Object { $_.Online -eq $true }).Count }
    if ($avg) { $h += '  ·  ' + (T 'средняя оценка:') + ' ' + $avg }
    $h += '  ·  ' + (T 'требуют внимания:') + ' ' + $attn
    if ($compl) { $h += '  ·  ' + (T 'жалоб за 30 дней:') + ' ' + $compl }
    $f.Header.Text = $h
    # Карточки кабинетов.
    $f.Cards.Children.Clear()
    foreach ($grp in @($rows | Group-Object { if ($_.Group) { $_.Group } else { (T 'Без кабинета') } } | Sort-Object Name)) {
        $gs = @($grp.Group | Where-Object { [string]$_.Score -match '^\d+$' } | ForEach-Object { [int]$_.Score })
        $ga = ''; if ($gs.Count) { $ga = [string][math]::Round(($gs | Measure-Object -Average).Average) }
        $on = $null; if ($f.Data.Pinged) { $on = @($grp.Group | Where-Object { $_.Online -eq $true }).Count }
        [void]$f.Cards.Children.Add((New-FleetCard $grp.Name $grp.Count $on $ga @($grp.Group | Where-Object { $_.Weight -ge 40 }).Count))
    }
    # Что чаще всего находит проверка и о чём жалуются.
    $f.Freq.Children.Clear()
    $pp = @($f.Data.ProbFreq.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Value = [int]$f.Data.ProbFreq[$_] } } | Sort-Object Value -Descending | Select-Object -First 6)
    $cc = @($f.Data.Cats.Keys | ForEach-Object { [pscustomobject]@{ Name = (T $_); Value = [int]$f.Data.Cats[$_] } } | Sort-Object Value -Descending | Select-Object -First 6)
    if ($pp.Count -or $cc.Count) {
        [void]$f.Freq.Children.Add((New-FleetTopList (T 'Чаще всего находит проверка') $pp (T 'ПК')))
        [void]$f.Freq.Children.Add((New-FleetTopList (T 'О чём жалуются (30 дней)') $cc (T 'раз')))
        $f.Freq.Visibility = 'Visible'
    } else { $f.Freq.Visibility = 'Collapsed' }
    # Таблица: сначала ПК, которым нужно внимание.
    $dt = $f.Dt; $dt.Rows.Clear()
    foreach ($r in @($rows | Sort-Object @{ Expression = { $_.Weight }; Descending = $true }, @{ Expression = { if ([string]$_.Score -match '^\d+$') { [int]$_.Score } else { 999 } } })) {
        $x = $dt.NewRow()
        $x['Why'] = $(if ($r.Why) { $r.Why } else { (T 'в порядке') })
        $x['Name'] = $r.Name; $x['Group'] = $r.Group; $x['Ip'] = $r.Ip
        $x['Online'] = $(if ($null -eq $r.Online) { $(if ($f.Data.Pinged) { '—' } else { '…' }) } elseif ($r.Online) { (T 'в сети') } else { (T 'нет связи') })
        $x['Score'] = $r.Score; $x['Delta'] = $r.Delta
        $x['Disk'] = $(if ($r.DiskBad) { (T 'ДИСК!') } elseif ($r.Disk) { (T 'исправен') } else { '' })
        $x['Compl'] = $(if ($r.Complaints) { [string]$r.Complaints } else { '' })
        $x['Last'] = $r.Last
        [void]$dt.Rows.Add($x)
    }
}
function New-FleetWindow($data, [bool]$noPing = $false) {
    $win = New-DarkWindow (T 'Парк ПК') 1120 720
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '18'
    $top = New-Object System.Windows.Controls.StackPanel; $top.Margin = '0,0,0,10'
    [void]$top.Children.Add((New-Tb (T 'Парк ПК') 20 '#E6EFEA' $true))
    $hd = New-Tb '' 13 '#9FB3AC'; $hd.Margin = '0,4,0,12'; [void]$top.Children.Add($hd)
    $cards = New-Object System.Windows.Controls.WrapPanel; [void]$top.Children.Add($cards)
    $freq = New-Object System.Windows.Controls.StackPanel; $freq.Orientation = 'Horizontal'; $freq.Margin = '0,4,0,8'; [void]$top.Children.Add($freq)
    [System.Windows.Controls.DockPanel]::SetDock($top, 'Top'); [void]$dp.Children.Add($top)
    $bp = New-Object System.Windows.Controls.DockPanel; $bp.Margin = '0,12,0,0'; $bp.LastChildFill = $false
    $hint = New-Tb (T 'Данные берутся из сетевого обслуживания и сообщений о проблемах. Чтобы обновить оценки, запустите обслуживание на странице «Сеть».') 12 '#5F6E68'
    $hint.MaxWidth = 560; $hint.VerticalAlignment = 'Center'; [System.Windows.Controls.DockPanel]::SetDock($hint, 'Left'); [void]$bp.Children.Add($hint)
    $bClose = New-DlgButton (T 'Закрыть') 'BtnBase'; [System.Windows.Controls.DockPanel]::SetDock($bClose, 'Right')
    $bInbox = New-DlgButton (T 'Сообщения о проблемах'); [System.Windows.Controls.DockPanel]::SetDock($bInbox, 'Right')
    $bRef = New-DlgButton (T 'Обновить'); [System.Windows.Controls.DockPanel]::SetDock($bRef, 'Right')
    [void]$bp.Children.Add($bClose); [void]$bp.Children.Add($bInbox); [void]$bp.Children.Add($bRef)
    $bClose.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).Close() })
    $bInbox.Add_Click({ try { Show-Inbox } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })
    $bRef.Add_Click({
        $f = $script:Fleet; if (-not $f) { return }
        Stop-FleetPing
        $f.Data = Get-FleetData (Get-NetHistoryData) @(Get-InboxItems) (Get-FleetIpText) (Get-Date)
        Update-FleetView; Start-FleetPing
    })
    [System.Windows.Controls.DockPanel]::SetDock($bp, 'Bottom'); [void]$dp.Children.Add($bp)
    $dt = New-DT -Names @('Why', 'Name', 'Group', 'Ip', 'Online', 'Score', 'Delta', 'Disk', 'Compl', 'Last')
    if (-not @($data.Rows).Count -and -not @($data.Ranges).Count) {
        $em = New-Tb (T 'Пока пусто. Впишите компьютеры на странице «Сеть» (строки вида «Кабинет 12: 192.168.1.10-40») и запустите обслуживание: здесь появятся оценки, диски и жалобы по каждому кабинету.') 14 '#9FB3AC'
        $em.Margin = '0,20,0,0'; [void]$dp.Children.Add($em)
        $bRef.IsEnabled = $false
    } else {
        $g = New-Object System.Windows.Controls.DataGrid; $g.IsReadOnly = $true; $g.AutoGenerateColumns = $false
        try { $g.Style = $script:Window.FindResource('DG') } catch {}
        foreach ($c in @(@('Что не так', 'Why', 250), @('Компьютер', 'Name', 150), @('Кабинет', 'Group', 120), @('IP', 'Ip', 115), @('Связь', 'Online', 85), @('Оценка', 'Score', 70), @('Изм.', 'Delta', 55), @('Диск', 'Disk', 85), @('Жалобы', 'Compl', 70), @('Обслужен', 'Last', 130))) {
            $col = New-Object System.Windows.Controls.DataGridTextColumn; $col.Header = (T $c[0]); $col.Binding = New-Object System.Windows.Data.Binding($c[1]); $col.Width = $c[2]; [void]$g.Columns.Add($col)
        }
        $g.ItemsSource = $dt.DefaultView
        [void]$dp.Children.Add($g)
    }
    $win.Content = $dp
    $script:Fleet = @{ Win = $win; Data = $data; Dt = $dt; Header = $hd; Cards = $cards; Freq = $freq; PingPs = $null; PingH = $null; Timer = $null }
    Update-FleetView
    $win.Add_Closed({ Stop-FleetPing; $script:Fleet = $null })
    if (-not $noPing) { $win.Add_ContentRendered({ try { Start-FleetPing } catch { Append-Log ('Парк ПК: ' + $_.Exception.Message) } }) }
    return $win
}
function Get-FleetIpText {
    $t = ''; try { $t = [string]$script:UI.TbNetIps.Text } catch {}
    if (-not $t.Trim()) { try { $t = [string](Get-Cfg)['NetIps'] } catch {} }
    return $t
}
function Show-Fleet {
    $data = Get-FleetData (Get-NetHistoryData) @(Get-InboxItems) (Get-FleetIpText) (Get-Date)
    $w = New-FleetWindow $data
    [void]$w.ShowDialog()
}
# Кнопка «Парк ПК» на странице «Сеть», рядом с историей обслуживания.
if ($script:UI.BtnNetHistory) {
    $b = New-Object System.Windows.Controls.Button; $b.Content = (T 'Парк ПК'); $b.ToolTip = (T 'Здоровье всех компьютеров по кабинетам: кто в сети, оценки, диски, жалобы')
    try { $b.Style = $script:Window.FindResource('BtnBase') } catch {}
    [void](Add-AfterElement $script:UI.BtnNetHistory $b); $script:UI['BtnNetFleet'] = $b
    $b.Add_Click({ try { Show-Fleet } catch { Show-Msg ((T 'Не удалось открыть «Парк ПК»:') + ' ' + $_.Exception.Message) '' 'Warning' } })
}
