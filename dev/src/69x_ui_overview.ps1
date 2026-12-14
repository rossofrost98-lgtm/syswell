# ------------------------------------------------------------------------------------
#  Дизайн 2026: экран «Обзор», кольцо оценки, живые показатели, последние действия,
#  поиск инструментов (Ctrl+K), раздел «Инструменты» и сфера из точек.
# ------------------------------------------------------------------------------------

# --- Заголовок в шапке: на «Обзоре» приветствие по времени суток, на остальных страницах имя раздела ---
$script:PageTitles = @{ Diag = 'Диагностика'; Simple = 'Диагностика'; Home = 'Диагностика'; Tools = 'Инструменты'; Log = 'Журнал выполнения'; Fix = 'Исправление Windows'; Disks = 'Диски (SSD / HDD)'; Print = 'Принтеры'; Winget = 'Программы (winget)'; Err = 'Справочник ошибок'; Net = 'Сетевое обслуживание'; WinR = 'Команды Win+R' }
function Update-Greeting {
    $tag = ''; try { $tag = [string]$script:UI.Nav.SelectedItem.Tag } catch {}
    if ($script:PageTitles.ContainsKey($tag)) { $script:UI.TbGreeting.Text = (T $script:PageTitles[$tag]); return }
    $h = (Get-Date).Hour
    if ($h -ge 5 -and $h -lt 12) { $g = 'Доброе утро' }
    elseif ($h -ge 12 -and $h -lt 18) { $g = 'Добрый день' }
    elseif ($h -ge 18 -and $h -lt 23) { $g = 'Добрый вечер' }
    else { $g = 'Доброй ночи' }
    $script:UI.TbGreeting.Text = (T $g)
}

# --- Кольцо оценки: дуга из четырёх частей с маленькими зазорами, как в шаблоне ---
function Get-RingGeometry([double]$frac) {
    $cx = 118.0; $cy = 118.0; $r = 105.0
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $end = 360.0 * [Math]::Max(0.0, [Math]::Min(1.0, $frac))
    $sb = New-Object System.Text.StringBuilder
    for ($k = 0; $k -lt 4; $k++) {
        $a1 = $k * 90.0 + 3.0; $a2 = [Math]::Min(($k + 1) * 90.0 - 3.0, $end)
        if ($a2 -le $a1) { break }
        $r1 = $a1 * [Math]::PI / 180; $r2 = $a2 * [Math]::PI / 180
        $x1 = $cx + $r * [Math]::Sin($r1); $y1 = $cy - $r * [Math]::Cos($r1)
        $x2 = $cx + $r * [Math]::Sin($r2); $y2 = $cy - $r * [Math]::Cos($r2)
        [void]$sb.Append([string]::Format($inv, 'M {0:0.##},{1:0.##} A {2},{2} 0 0 1 {3:0.##},{4:0.##} ', $x1, $y1, $r, $x2, $y2))
    }
    if ($sb.Length -eq 0) { return $null }
    return [System.Windows.Media.Geometry]::Parse($sb.ToString().Trim())
}
# Кольцо заполняется от нуля, когда появляется новая оценка (учитывает настройку анимаций Windows).
$script:RingShown = -1.0
$script:RingTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:RingTimer.Interval = [TimeSpan]::FromMilliseconds(16)
$script:RingTimer.Add_Tick({
    $t = [Math]::Min(1.0, $script:RingWatch.ElapsedMilliseconds / 700.0)
    $script:UI.RingArc.Data = Get-RingGeometry ($script:RingShown * (1.0 - [Math]::Pow(1.0 - $t, 3)))
    if ($t -ge 1.0) { $script:RingTimer.Stop() }
})
function Show-Ring([double]$frac) {
    if ($frac -eq $script:RingShown -and $script:RingTimer.IsEnabled) { return }
    $anim = $script:AnimOn -and [System.Windows.SystemParameters]::ClientAreaAnimation -and $script:UI.P_Overview.Visibility -eq 'Visible'
    if ($anim -and $frac -ne $script:RingShown) {
        $script:RingShown = $frac; $script:UI.RingArc.Data = $null
        $script:RingWatch = [System.Diagnostics.Stopwatch]::StartNew(); $script:RingTimer.Start()
        return
    }
    $script:RingTimer.Stop()
    $script:UI.RingArc.Data = Get-RingGeometry $frac
}
function Hide-Ring { $script:RingTimer.Stop(); $script:RingShown = -1.0; $script:UI.RingArc.Data = $null }
function Get-ScoreColors([int]$score) {
    if ($score -ge 85) { return @('#34F08E', '#13A85A', '#22E07A') }
    if ($score -ge 60) { return @('#FFC35A', '#D9820B', '#F5A524') }
    return @('#FF8A8A', '#D93636', '#F87171')
}
function New-GradBrush([string]$a, [string]$b) {
    $g = New-Object System.Windows.Media.LinearGradientBrush
    $g.StartPoint = '0,0'; $g.EndPoint = '1,1'
    [void]$g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br $a).Color), 0))
    [void]$g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br $b).Color), 1))
    return $g
}

# --- Последняя оценка: хранится в настройках, чтобы кольцо показывало её и после перезапуска ---
function Save-LastScore([int]$score, [int]$bad, [int]$warn) {
    try {
        $c = Get-Cfg
        $c['LastScore'] = $score; $c['LastBad'] = $bad; $c['LastWarn'] = $warn
        $c['LastScoreAt'] = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        Save-Cfg $c
    } catch {}
}
function Format-WhenUi([datetime]$d) {
    $day = (Get-Date).Date
    if ($d.Date -eq $day) { return (T 'Сегодня') + ', ' + $d.ToString('HH:mm') }
    if ($d.Date -eq $day.AddDays(-1)) { return (T 'Вчера') + ', ' + $d.ToString('HH:mm') }
    return $d.ToString('dd.MM, HH:mm')
}

$script:OvChecking = $false
function Update-Overview {
    $ui = $script:UI
    if ($null -eq $ui.TbHeroTitle) { return }
    Update-Greeting
    $c = $null; try { $c = Get-Cfg } catch {}
    $score = -1; $bad = 0; $warn = 0; $at = ''
    if ($null -ne $script:LastScore) { $score = [int]$script:LastScore }
    elseif ($c -and $null -ne $c['LastScore']) { try { $score = [int]$c['LastScore'] } catch {} }
    if ($c) { try { $bad = [int]$c['LastBad']; $warn = [int]$c['LastWarn']; $at = [string]$c['LastScoreAt'] } catch {} }
    $hasRows = $false; try { $hasRows = ($script:dtChecks.Rows.Count -gt 0) } catch {}
    if ($script:OvChecking -and -not ($script:Job -and -not $script:Job.Done)) { $script:OvChecking = $false }
    if ($script:OvChecking) {
        $ui.TbRingScore.Text = '...'; $ui.TbRingOf.Text = (T 'идёт проверка')
        Hide-Ring
        $ui.TbHeroTitle.Text = (T 'Идёт проверка...')
        $ui.TbHeroSub.Text = (T 'Это займёт около минуты. Программа только смотрит и ничего не меняет.')
        $cols = Get-ScoreColors 100
    } elseif ($score -lt 0) {
        $ui.TbRingScore.Text = [string][char]0x2014; $ui.TbRingOf.Text = (T 'нет проверки')
        Hide-Ring
        $ui.TbHeroTitle.Text = (T 'Проверим компьютер?')
        $ui.TbHeroSub.Text = (T 'Около минуты. Программа только смотрит и ничего не меняет.')
        $cols = Get-ScoreColors 100
    } else {
        $cols = Get-ScoreColors $score
        $ui.TbRingScore.Text = [string]$score; $ui.TbRingOf.Text = (T 'из 100')
        Show-Ring ($score / 100.0)
        if ($score -ge 85) {
            $ui.TbHeroTitle.Text = (T 'Всё работает отлично')
            if ($warn -gt 0) { $ui.TbHeroSub.Text = (T 'Система в порядке. Есть мелкие замечания:') + ' ' + $warn + '.' }
            else { $ui.TbHeroSub.Text = (T 'Система в порядке. Можете продолжать работу.') }
        } else {
            if ($score -ge 60) { $ui.TbHeroTitle.Text = (T 'Есть что улучшить') } else { $ui.TbHeroTitle.Text = (T 'Нужно исправить') }
            $ui.TbHeroSub.Text = (T 'Проблем:') + ' ' + $bad + ', ' + (T 'замечаний:') + ' ' + $warn + '. ' + (T 'Откройте результаты, там есть кнопки «Исправить».')
        }
        if ($at) { try { $ui.TbHeroSub.Text += "`r`n" + (T 'Последняя проверка:') + ' ' + (Format-WhenUi ([datetime]::ParseExact($at, 'yyyy-MM-dd HH:mm', $null))).ToLower() } catch {} }
    }
    $ui.RingArc.Stroke = New-GradBrush $cols[0] $cols[1]
    try { $ui.RingArc.Effect.Color = (Br $cols[2]).Color } catch {}
    if ($hasRows -and -not $script:OvChecking) { $ui.BtnHeroResults.Visibility = 'Visible' } else { $ui.BtnHeroResults.Visibility = 'Collapsed' }
    if (-not $script:OvChecking -and $script:dvOv -and $script:dvOv.Count -gt 0) { $ui.OvProblems.Visibility = 'Visible' } else { $ui.OvProblems.Visibility = 'Collapsed' }
    Update-RecentList
}

# --- Последние действия: что запускалось и чем закончилось (файл recent.json) ---
$script:RecentFile = Join-Path $env:SUPERNOVA_ROOT 'Supernova\recent.json'
function Get-RecentActions {
    try {
        if (Test-Path -LiteralPath $script:RecentFile) {
            $j = [System.IO.File]::ReadAllText($script:RecentFile, [System.Text.Encoding]::UTF8)
            # Windows PowerShell 5.1 отдаёт массив из JSON одним объектом: раскладываем его по элементам.
            if ($j.Trim()) { $o = $j | ConvertFrom-Json; return @($o | ForEach-Object { $_ }) }
        }
    } catch {}
    return @()
}
function Add-RecentAction([string]$title, [string]$level) {
    if (-not $title) { return }
    try {
        $list = New-Object System.Collections.ArrayList
        [void]$list.Add([pscustomobject]@{ t = $title; l = $level; at = (Get-Date).ToString('yyyy-MM-dd HH:mm') })
        foreach ($x in (Get-RecentActions | Select-Object -First 19)) { [void]$list.Add($x) }
        [System.IO.File]::WriteAllText($script:RecentFile, (ConvertTo-Json @($list) -Depth 3 -Compress), (New-Object System.Text.UTF8Encoding $false))
    } catch {}
    try { Update-RecentList } catch {}
}
function Update-RecentList {
    $ui = $script:UI
    if ($null -eq $ui.SpRecent) { return }
    $ui.SpRecent.Children.Clear()
    $items = @(Get-RecentActions | Select-Object -First 3)
    if ($items.Count -eq 0) { $ui.TbRecentEmpty.Visibility = 'Visible'; return }
    $ui.TbRecentEmpty.Visibility = 'Collapsed'
    foreach ($it in $items) {
        switch ([string]$it.l) {
            'ok'   { $col = '#22E07A'; $bg1 = '#1E7A4A'; $bg2 = '#0C3520'; $gl = [string][char]0xE73E; $sub = 'Готово, всё в порядке' }
            'warn' { $col = '#F5A524'; $bg1 = '#6E4710'; $bg2 = '#2F1F08'; $gl = [string][char]0xE7BA; $sub = 'Готово, есть замечания' }
            'bad'  { $col = '#F87171'; $bg1 = '#6E1F1F'; $bg2 = '#2E0D0D'; $gl = [string][char]0xE711; $sub = 'Есть ошибки, смотрите журнал' }
            'stop' { $col = '#8FA39C'; $bg1 = '#2A3A36'; $bg2 = '#131C1A'; $gl = [string][char]0xE71A; $sub = 'Остановлено' }
            default { $col = '#4C8DFF'; $bg1 = '#1E3A70'; $bg2 = '#0D1B3A'; $gl = [string][char]0xE73E; $sub = 'Выполнено' }
        }
        $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = '0,0,0,12'
        $box = New-Object System.Windows.Controls.Border
        $box.Width = 38; $box.Height = 38; $box.CornerRadius = '11'; $box.BorderThickness = '1'; $box.Margin = '0,0,14,0'
        $box.BorderBrush = Br ('#55' + $col.Substring(1)); $box.Background = New-GradBrush $bg1 $bg2
        $fx = New-Object System.Windows.Media.Effects.DropShadowEffect; $fx.Color = (Br $col).Color; $fx.BlurRadius = 16; $fx.ShadowDepth = 0; $fx.Opacity = 0.45; $box.Effect = $fx
        $ic = New-Object System.Windows.Controls.TextBlock; $ic.Text = $gl; $ic.FontFamily = 'Segoe Fluent Icons, Segoe MDL2 Assets'; $ic.FontSize = 15
        $ic.Foreground = Br $col; $ic.HorizontalAlignment = 'Center'; $ic.VerticalAlignment = 'Center'; $box.Child = $ic
        [System.Windows.Controls.DockPanel]::SetDock($box, 'Left'); [void]$row.Children.Add($box)
        $when = ''; try { $when = Format-WhenUi ([datetime]::ParseExact([string]$it.at, 'yyyy-MM-dd HH:mm', $null)) } catch {}
        $tw = New-Tb $when 12.5 '#8FA39C'; $tw.TextWrapping = 'NoWrap'; $tw.VerticalAlignment = 'Center'; $tw.Margin = '10,0,0,0'
        [System.Windows.Controls.DockPanel]::SetDock($tw, 'Right'); [void]$row.Children.Add($tw)
        $sp = New-Object System.Windows.Controls.StackPanel; $sp.VerticalAlignment = 'Center'
        $t1 = New-Tb ([string]$it.t) 13.5 '#E8F1EE'; $t1.TextWrapping = 'NoWrap'; $t1.TextTrimming = 'CharacterEllipsis'; [void]$sp.Children.Add($t1)
        $t2 = New-Tb (T $sub) 11.5 '#6F857D'; $t2.TextWrapping = 'NoWrap'; $t2.TextTrimming = 'CharacterEllipsis'; [void]$sp.Children.Add($t2)
        [void]$row.Children.Add($sp)
        [void]$ui.SpRecent.Children.Add($row)
    }
}

# --- Живые показатели: процессор, память, диск, сеть (замер в фоне, раз в 2 секунды) ---
$script:Met = [hashtable]::Synchronized(@{ Run = $true; Cpu = -1; RamTotal = 0; RamFree = 0; Ping = -2; NetUp = $true })
try {
    $script:MetRs = [runspacefactory]::CreateRunspace(); $script:MetRs.Open()
    $script:MetPs = [powershell]::Create(); $script:MetPs.Runspace = $script:MetRs
    [void]$script:MetPs.AddScript({
        param($m)
        $n = 0
        while ($m.Run) {
            try {
                $p = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
                $m.Cpu = [int]$p.PercentProcessorTime
            } catch { try { $m.Cpu = [int](Get-CimInstance Win32_Processor -ErrorAction Stop | Measure-Object -Property LoadPercentage -Average).Average } catch {} }
            try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; $m.RamTotal = [double]$os.TotalVisibleMemorySize; $m.RamFree = [double]$os.FreePhysicalMemory } catch {}
            if (($n % 5) -eq 0) {
                try { $m.NetUp = [System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable() } catch {}
                $ms = -1
                foreach ($h in '1.1.1.1', '8.8.8.8') {
                    try { $r = (New-Object System.Net.NetworkInformation.Ping).Send($h, 1500); if ($r.Status -eq 'Success') { $ms = [int]$r.RoundtripTime; break } } catch {}
                }
                $m.Ping = $ms
            }
            $n++
            for ($i = 0; $i -lt 20 -and $m.Run; $i++) { Start-Sleep -Milliseconds 100 }
        }
    }).AddArgument($script:Met)
    $script:MetH = $script:MetPs.BeginInvoke()
} catch {}
$script:Window.Add_Closed({ $script:Met.Run = $false })
function Set-MetBar($bar, [double]$frac) { try { $bar.Width = 44.0 * [Math]::Max(0.0, [Math]::Min(1.0, $frac)) } catch {} }
function Update-Metrics {
    $ui = $script:UI; $m = $script:Met
    if ($m.Cpu -ge 0) { $ui.TbMetCpu.Text = [string]$m.Cpu + '%'; Set-MetBar $ui.BarCpu ($m.Cpu / 100.0) }
    if ($m.RamTotal -gt 0) {
        $used = ($m.RamTotal - $m.RamFree) * 1KB
        $ui.TbMetRam.Text = ('{0:N1} ' -f ($used / 1GB)) + (T 'ГБ')
        Set-MetBar $ui.BarRam (1.0 - $m.RamFree / $m.RamTotal)
    }
    try {
        $d = New-Object System.IO.DriveInfo ($env:SystemDrive)
        $pc = [int][Math]::Round(100.0 * (1.0 - $d.AvailableFreeSpace / [double]$d.TotalSize))
        $ui.TbMetDisk.Text = [string]$pc + '%'; Set-MetBar $ui.BarDisk ($pc / 100.0)
    } catch {}
    $p = [int]$m.Ping
    if ($p -eq -2) { $ui.TbMetNet.Text = '...'; Set-MetBar $ui.BarNet 0 }
    elseif ($p -ge 0 -and $p -le 150) { $ui.TbMetNet.Text = (T 'Стабильно'); Set-MetBar $ui.BarNet 1.0 }
    elseif ($p -gt 150) { $ui.TbMetNet.Text = (T 'Медленно'); Set-MetBar $ui.BarNet 0.45 }
    elseif ($m.NetUp) { $ui.TbMetNet.Text = (T 'Нет интернета'); Set-MetBar $ui.BarNet 0.1 }
    else { $ui.TbMetNet.Text = (T 'Нет сети'); Set-MetBar $ui.BarNet 0 }
}
$script:MetTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:MetTimer.Interval = [TimeSpan]::FromMilliseconds(2000)
$script:MetTimer.Add_Tick({ if ($script:UI.P_Overview.Visibility -eq 'Visible' -and $script:Window.WindowState -ne 'Minimized') { try { Update-Metrics } catch {} } })
$script:Window.Add_ContentRendered({ try { Update-Metrics } catch {}; $script:MetTimer.Start() })

# --- Живой фон «туманность»: класс компилируется вместе с «паутиной» (src/web/SupernovaWeb.cs) ---
$script:Aurora = $null
$script:AuroraBoot = New-Object System.Windows.Threading.DispatcherTimer
$script:AuroraBoot.Interval = [TimeSpan]::FromMilliseconds(200)
function Show-Nebula {
    if ($script:BgPlain) { $script:UI.AuroraHost.Content = $null; $script:Aurora = $null; return }
    if (-not ('SupernovaUi.Nebula' -as [type])) { return }
    try {
        $a = New-Object SupernovaUi.Nebula
        $a.Light = ($script:Theme -eq 'light')
        $a.Animate = ($script:AnimOn -ne $false)
        $a.Opacity = 0.0
        $script:UI.AuroraHost.Content = $a
        $script:Aurora = $a
        $to = 1.0; if ($a.Light) { $to = 0.9 }
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $to, [System.Windows.Duration][TimeSpan]::FromMilliseconds(900))
        $a.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
    } catch {}
}
$script:AuroraBoot.Add_Tick({
    if ($script:BgPlain) { $script:AuroraBoot.Stop(); return }
    if ('SupernovaUi.Nebula' -as [type]) {
        $script:AuroraBoot.Stop()
        try {
            $a = New-Object SupernovaUi.Nebula
            $a.Light = ($script:Theme -eq 'light')
            $a.Animate = ($script:AnimOn -ne $false)
            $a.Opacity = 0.0
            $script:UI.AuroraHost.Content = $a
            $script:Aurora = $a
            # Плавное появление, чтобы фон не «мигнул».
            $to = 1.0; if ($a.Light) { $to = 0.9 }
            $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $to, [System.Windows.Duration][TimeSpan]::FromMilliseconds(900))
            $a.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        } catch {}
    } elseif ($script:WebH -and $script:WebH.IsCompleted) { $script:AuroraBoot.Stop() }
})
$script:AuroraBoot.Start()

# --- Кнопки «Обзора» нажимают те же плитки, что и раньше: обработчики не дублируются ---
$script:UI.BtnHeroCheck.Add_Click({ Invoke-TileClick $script:UI.BtnSimpleCheck })
$script:UI.BtnHeroResults.Add_Click({ Set-NavTo 'Diag'; try { if ($script:Mode -eq 'simple') { $script:UI.SimpleResults.Visibility = 'Visible' } else { $script:UI.ProChecksCard.Visibility = 'Visible' } } catch {} })
$script:UI.BtnOvClean.Add_Click({ Invoke-TileClick $script:UI.BtnSimpleClean })
$script:UI.BtnOvNet.Add_Click({ Invoke-TileClick $script:UI.BtnSimpleSpeed })
$script:UI.BtnOvUpdate.Add_Click({ Invoke-TileClick $script:UI.BtnSimpleUpdateApps })
$script:UI.BtnOvRestore.Add_Click({ Invoke-TileClick $script:UI.BtnGrpRestore })
$script:UI.BtnOpenLog.Add_Click({ Switch-LogPage })

# Раздел «Инструменты»: плитка с Tag = раздел.
$script:UI.ToolsHub.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler] {
    param($s, $e)
    $b = $e.OriginalSource
    if (-not ($b -is [System.Windows.Controls.Button])) { return }
    $tag = [string]$b.Tag
    if ($tag) { Set-NavTo $tag }
})

# --- Поиск инструментов (Ctrl+K): разделы, плитки и действия ---
$script:SearchIdx = $null
function Get-SearchIndex {
    if ($null -ne $script:SearchIdx) { return $script:SearchIdx }
    $idx = New-Object System.Collections.ArrayList
    foreach ($s in @(@('Overview', 'Обзор'), @('Diag', 'Диагностика'), @('Tools', 'Инструменты'), @('Log', 'Журнал'),
            @('Fix', 'Исправление Windows'), @('Disks', 'Диски (SSD / HDD)'), @('Print', 'Принтеры'), @('Net', 'Сеть (обслуживание ПК)'),
            @('Winget', 'Программы (winget)'), @('Err', 'Справочник ошибок'), @('WinR', 'Команды Win+R'))) {
        [void]$idx.Add(@{ Text = (T $s[1]); Kind = (T 'Раздел'); Nav = $s[0] })
    }
    $seen = @{}
    $uiMap = $script:UI
    foreach ($k in @($uiMap.Keys)) {
        $b = $uiMap[$k]
        if (-not ($b -is [System.Windows.Controls.Button]) -or $k -notmatch '^Btn(Simple|Grp|Pro|Ov)' ) { continue }
        $title = ''
        try {
            foreach ($tb in (Get-LangItems $b)) { if ($tb -is [System.Windows.Controls.TextBlock] -and $tb.FontWeight -eq [System.Windows.FontWeights]::SemiBold -and $tb.Text) { $title = $tb.Text; break } }
            if (-not $title) { foreach ($tb in (Get-LangItems $b)) { if ($tb -is [System.Windows.Controls.TextBlock] -and $tb.Text -and $tb.Text.Length -gt 3 -and $tb.FontFamily.Source -notmatch 'Icons|MDL2') { $title = $tb.Text; break } } }
        } catch {}
        if (-not $title -or $seen.ContainsKey($title)) { continue }
        $seen[$title] = $true
        [void]$idx.Add(@{ Text = $title; Kind = (T 'Инструмент'); Btn = $k })
    }
    foreach ($a in $script:Actions) {
        $t = [string]$a.Title
        if (-not $t -or $seen.ContainsKey($t)) { continue }
        $seen[$t] = $true
        [void]$idx.Add(@{ Text = $t; Kind = [string]$a.Group; Act = [string]$a.Id })
    }
    foreach ($x in @(@('Вернуть удалённый файл', { Show-FileRestore }), @('Нет звука, микрофона или камеры', { Start-Wizard 'wiz-nosound' }), @('Флешка не открывается', { Start-Wizard 'wiz-usb' }))) {
        $t = T $x[0]
        if ($seen.ContainsKey($t)) { continue }
        $seen[$t] = $true
        [void]$idx.Add(@{ Text = $t; Kind = (T 'Мастер'); Fn = $x[1] })
    }
    $script:SearchIdx = $idx
    return $idx
}
function Invoke-SearchItem($it) {
    if ($null -eq $it) { return }
    $script:UI.PopSearch.IsOpen = $false
    $script:UI.TbToolSearch.Text = ''
    try {
        if ($it.Nav) { Set-NavTo $it.Nav }
        elseif ($it.Btn) { Invoke-TileClick $script:UI[$it.Btn] }
        elseif ($it.Act) { Set-NavTo 'Fix'; Invoke-FixAction $it.Act }
        elseif ($it.Fn) { & $it.Fn }
    } catch { Append-Log ('Поиск: ' + $_.Exception.Message) }
}
function Update-SearchResults {
    $ui = $script:UI
    $q = $ui.TbToolSearch.Text.Trim()
    if ($q) { $ui.TbSearchHint.Visibility = 'Hidden' } else { $ui.TbSearchHint.Visibility = 'Visible' }
    $ui.LbSearch.Items.Clear()
    if (-not $q) { $ui.PopSearch.IsOpen = $false; return }
    $n = 0
    foreach ($it in (Get-SearchIndex)) {
        if ($it.Text.IndexOf($q, [StringComparison]::CurrentCultureIgnoreCase) -lt 0) { continue }
        $li = New-Object System.Windows.Controls.ListBoxItem
        $bd = New-Object System.Windows.Controls.Border; $bd.Padding = '12,8'; $bd.CornerRadius = '10'; $bd.Background = [System.Windows.Media.Brushes]::Transparent
        $sp = New-Object System.Windows.Controls.StackPanel
        $t1 = New-Tb $it.Text 13.5 '#E8F1EE'; [void]$sp.Children.Add($t1)
        $t2 = New-Tb $it.Kind 11.5 '#6F857D'; [void]$sp.Children.Add($t2)
        $bd.Child = $sp; $li.Content = $bd; $li.Tag = $it; $li.Cursor = 'Hand'
        [System.Windows.Automation.AutomationProperties]::SetName($li, ($it.Text + ', ' + $it.Kind))
        $li.Add_MouseEnter({ param($s, $e) $s.Content.Background = Br '#1A2E28' })
        $li.Add_MouseLeave({ param($s, $e) if (-not $s.IsSelected) { $s.Content.Background = [System.Windows.Media.Brushes]::Transparent } })
        $li.Add_PreviewMouseLeftButtonUp({ param($s, $e) Invoke-SearchItem $s.Tag })
        [void]$ui.LbSearch.Items.Add($li)
        $n++; if ($n -ge 12) { break }
    }
    if ($n -eq 0) {
        $li = New-Object System.Windows.Controls.ListBoxItem
        $li.Content = (New-Tb (T 'Ничего не найдено') 13 '#8FA39C'); $li.Padding = '12,8'
        [void]$ui.LbSearch.Items.Add($li)
    }
    $ui.PopSearch.IsOpen = $true
}
$script:UI.TbToolSearch.Add_TextChanged({ Update-SearchResults })
$script:UI.TbToolSearch.Add_GotKeyboardFocus({ $script:UI.SearchBox.BorderBrush = Br '#3DDC84' })
$script:UI.TbToolSearch.Add_LostKeyboardFocus({ $script:UI.SearchBox.BorderBrush = $script:Window.FindResource('GlassBorder') })
$script:UI.TbToolSearch.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -eq 'Escape') { $script:UI.TbToolSearch.Text = ''; $script:UI.PopSearch.IsOpen = $false; $e.Handled = $true }
    elseif ($e.Key -eq 'Down' -or $e.Key -eq 'Up') {
        # Стрелки выбирают результат поиска, фокус остаётся в поле: можно дальше печатать.
        Move-SearchSel $(if ($e.Key -eq 'Down') { 1 } else { -1 }); $e.Handled = $true
    }
    elseif ($e.Key -eq 'Enter') {
        $sel = $script:UI.LbSearch.SelectedItem
        if ($sel -and $sel.Tag -is [hashtable]) { Invoke-SearchItem $sel.Tag }
        else { foreach ($li in $script:UI.LbSearch.Items) { if ($li.Tag -is [hashtable]) { Invoke-SearchItem $li.Tag; break } } }
        $e.Handled = $true
    }
})
function Move-SearchSel([int]$step) {
    $lb = $script:UI.LbSearch; $n = $lb.Items.Count
    if (-not $n -or -not ($lb.Items[0].Tag -is [hashtable])) { return }
    $i = $lb.SelectedIndex + $step
    if ($i -lt 0) { $i = $n - 1 } elseif ($i -ge $n) { $i = 0 }
    foreach ($li in $lb.Items) { try { $li.Content.Background = [System.Windows.Media.Brushes]::Transparent } catch {} }
    $lb.SelectedIndex = $i
    $cur = $lb.Items[$i]; try { $cur.Content.Background = Br '#1A2E28' } catch {}
    $lb.ScrollIntoView($cur)
}
$script:Window.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -eq 'K' -and ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control)) {
        [void]$script:UI.TbToolSearch.Focus(); $script:UI.TbToolSearch.SelectAll(); $e.Handled = $true
    }
})

Update-Greeting
try { Update-Overview } catch {}
$script:Window.Add_ContentRendered({ try { Update-Overview } catch {} })
