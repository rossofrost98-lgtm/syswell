# ------------------------------------------------------------------------------------
#  Два режима: «простой» (для тех, кто не разбирается в Windows) и «Pro» (все инструменты).
# ------------------------------------------------------------------------------------
$script:Mode = 'simple'
function Set-AppMode([string]$mode) {
    $ui = $script:UI
    $script:ModeSw = [System.Diagnostics.Stopwatch]::StartNew()
    if ($mode -ne 'pro') { $mode = 'simple' }
    $script:Mode = $mode
    # Дизайн 2026: в меню всегда четыре пункта (Обзор, Диагностика, Инструменты, Журнал),
    # остальные разделы открываются из «Инструментов» (их пункты в меню скрыты, но работают).
    foreach ($item in $ui.Nav.Items) {
        if ([string]$item.Tag -in @('Overview', 'Diag', 'Tools', 'Log')) { $item.Visibility = 'Visible' } else { $item.Visibility = 'Collapsed' }
    }
    Update-ModeCard
    $sel = $ui.Nav.SelectedItem
    $cur = ''; if ($null -ne $sel) { $cur = [string]$sel.Tag }
    if ($mode -eq 'simple') {
        # В простом режиме нет пробного прогона, а точка восстановления перед изменениями создаётся всегда.
        $ui.ChkDryRun.IsChecked = $false
        $ui.ChkRestore.IsChecked = $true
    } else {
        # Переход в Pro: результаты проверки из простого режима закрываются, открывается чистая главная Pro.
        $ui.ProChecksCard.Visibility = 'Collapsed'
        try { if (-not ($script:Job -and -not $script:Job.Done)) { Hide-Verdict } } catch {}
        # Точка восстановления перед изменениями: как в настройках («Безопасность»).
        try { if ((Get-Cfg)['RestorePoint'] -eq $false) { $ui.ChkRestore.IsChecked = $false } } catch {}
    }
    # Сначала снимаем выбор, чтобы переключение раздела сработало даже при повторном выборе.
    $ui.Nav.SelectedItem = $null
    $to = 'Overview'
    if ($cur -in @('Diag', 'Tools', 'Log')) { $to = $cur }
    elseif ($mode -eq 'pro' -and $cur -and $cur -notin @('Simple', 'Home', 'Overview')) { $to = $cur }
    foreach ($item in $ui.Nav.Items) { if ([string]$item.Tag -eq $to) { $ui.Nav.SelectedItem = $item } }
}
# Карточка режима внизу меню: в простом режиме зовёт в Pro, в Pro - обратно в простой.
function Update-ModeCard {
    $ui = $script:UI
    $pro = ($script:Mode -eq 'pro')
    if ($pro) { $ui.TbLogoSub.Text = 'ENGINE  ' + [char]0x2022 + '  PRO'; $ui.TbModeName.Text = (T 'Все инструменты и расширенная защита системы') }
    else { $ui.TbLogoSub.Text = 'ENGINE'; $ui.TbModeName.Text = (T 'Большие кнопки и только безопасные действия.') }
    $ui.BtnMode.Style = $script:Window.FindResource($(if ($pro) { 'BtnGreen' } else { 'BtnGhost' }))
    $ui.BtnModeSimple.Style = $script:Window.FindResource($(if ($pro) { 'BtnGhost' } else { 'BtnGreen' }))
    foreach ($b in $ui.BtnMode, $ui.BtnModeSimple) { $b.Margin = '0,0,3,0'; $b.Padding = '4,8'; $b.HorizontalContentAlignment = 'Center' }
}
# Переключение режимов мгновенное, без перезапуска программы.
# Права администратора запрашиваются только когда действие действительно их требует.
function Switch-ModeTimed([string]$mode) {
    Set-AppMode $mode
    try { Set-CfgValue 'LastMode' $script:Mode } catch {}
    $script:ModeCode = [int]$script:ModeSw.ElapsedMilliseconds
    # Время до того, как новый режим реально нарисован на экране.
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ContextIdle, [Action] {
        Write-SpeedLog ('переключение в ' + $script:Mode + ': код ' + $script:ModeCode + ' мс, до отрисовки ' + $script:ModeSw.ElapsedMilliseconds + ' мс')
    })
}
function Switch-ToPro { Switch-ModeTimed 'pro' }
function Switch-ToSimple { Switch-ModeTimed 'simple' }
$script:UI.BtnMode.Add_Click({ if ($script:Mode -ne 'pro') { Switch-ToPro } })
$script:UI.BtnModeSimple.Add_Click({ if ($script:Mode -ne 'simple') { Switch-ToSimple } })

# В Pro пункт «Простой помощник» в меню скрыт: в простой режим ведёт кнопка внизу.
# --- Кнопки простого помощника ---
function Get-ActionSteps([string[]]$ids) {
    $all = @()
    foreach ($id in $ids) {
        $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1
        if ($null -ne $a) { $all += @($a.Steps) }
    }
    return $all
}
function Start-Care([bool]$Full) {
    $ids = @('temp-clean', 'dns-flush', 'time-sync', 'defender-update')
    $title = 'Быстрое обслуживание'
    $what = 'Удалить временные файлы, очистить кэш DNS, синхронизировать время и обновить антивирус Защитник. Займёт 5-15 минут.'
    if ($Full) {
        $ids += @('dism-restore', 'chkdsk-scan', 'component-cleanup')
        $title = 'Полное обслуживание'
        $what = 'Всё из быстрого обслуживания, а также проверить и восстановить системные файлы Windows (DISM и SFC), проверить диск и удалить старые файлы обновлений. Займёт 30-60 минут, нужен интернет. Компьютером можно пользоваться.'
    }
    if (-not $script:IsAdmin) {
        $then = 'care'; if ($Full) { $then = 'care-full' }
        Restart-AsAdmin $false $then
        return
    }
    Append-Log ($title + ': ' + $what)
    Set-Status ('Запускаю: ' + $title + '...')
    $steps = @($script:RestoreStep) + @(Get-ActionSteps $ids)
    [void](Start-WorkJob -Title $title -Steps $steps -NeedAdmin $true -SkipVerdict $true -NoRestore $true -OnDone {
        param($t, $x)
        $v = Get-Verdict -id '' -text $t -exits $x -IsAdmin $script:IsAdmin
        if ($v.Level -eq 'ok') { Show-Verdict 'ok' 'Обслуживание завершено. Перезагрузите компьютер, когда будет удобно.' '' }
        else {
            $h = @(Find-ErrorHints $t 4); $hints = ''
            if ($h.Count -gt 0) { $hints = 'Подсказки из справочника:' + "`r`n" + ($h -join "`r`n") }
            Show-Verdict 'warn' 'Обслуживание завершено, но часть шагов прошла с замечаниями. Перезагрузите компьютер. Если проблемы останутся, нажмите «Сохранить отчёт для мастера» и покажите его специалисту.' $hints
        }
    })
}
$script:SimpleAppIds = @('7zip.7zip', 'VideoLAN.VLC', 'SumatraPDF.SumatraPDF', 'Microsoft.VCRedist.2015+.x64', 'Microsoft.VCRedist.2015+.x86', 'Microsoft.DotNet.DesktopRuntime.8')
function Start-SimpleApps {
    if (-not (Need-Winget)) { return }
    $steps = @($script:SimpleAppIds | ForEach-Object { S-Exe 'winget.exe' ([string[]](Build-InstallArgs -Id $_ -Silent $true)) 'utf8' })
    [void](Start-WorkJob -Title 'Установка базового набора программ' -Steps $steps -SkipVerdict $true -NoRestore $true -OnDone { param($t, $x) Summarize-Install $t $x 'Установка' })
}
function Start-UpgradeAll {
    if (-not (Need-Winget)) { return }
    $args2 = @('upgrade', '--all', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($script:UI.ChkSilent.IsChecked -or $script:Mode -eq 'simple') { $args2 += '--silent' }
    [void](Start-WorkJob -Title 'Обновление всех программ' -Steps @( (S-Exe 'winget.exe' ([string[]]$args2) 'utf8') ) -Risk 'medium' -Warn 'Будут обновлены все программы, для которых есть новые версии. Это может занять много времени. Закройте программы, которые будут обновляться.' -NoRestore $true -SkipVerdict $true -OnDone { param($t, $x) Summarize-Install $t $x 'Обновление' })
}
$script:UI.BtnSimpleCheck.Add_Click({ Start-QuickDiag })
$script:UI.BtnSimpleCare.Add_Click({ Start-Care $false })
$script:UI.BtnSimpleCareFull.Add_Click({ Start-Care $true })
$script:UI.BtnSimpleApps.Add_Click({ Start-SimpleApps })
$script:UI.BtnSimpleUpdateApps.Add_Click({ Start-UpgradeAll })
$script:UI.BtnSimpleLicense.Add_Click({ Invoke-FixAction 'license-check' })
$script:UI.BtnSimpleDevices.Add_Click({ Invoke-FixAction 'devices-problems' })
$script:UI.BtnSimpleReport.Add_Click({ Start-MasterReport })
# ------------------------------------------------------------------------------------
#  Supernova 2.0: оценка, «Исправить всё», автозагрузка, очистка, монитор, безопасность,
#  сведения о ПК, копия драйверов, проверка раз в неделю, обновления, отчёт мастеру
# ------------------------------------------------------------------------------------
function Get-JobData([string]$prefix) {
    $out = @()
    if ($null -ne $script:Job -and $null -ne $script:Job.Data) {
        foreach ($d in $script:Job.Data) { if (([string]$d).StartsWith($prefix + '|')) { $out += [string]$d } }
    }
    return $out
}
function Format-SizeUi([double]$b) {
    if ($b -ge 1GB) { return ('{0:N1} ГБ' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} МБ' -f ($b / 1MB)) }
    return ('{0:N0} КБ' -f ($b / 1KB))
}
function New-Tb([string]$text, [double]$size = 13, [string]$color = '#E6EFEA', [bool]$bold = $false) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = $size; $t.Foreground = Br $color; $t.TextWrapping = 'Wrap'
    if ($bold) { $t.FontWeight = 'SemiBold' }
    return $t
}
function New-DarkWindow([string]$title, [int]$w, [int]$h) {
    $win = New-Object System.Windows.Window
    $win.Title = $script:AppTitle + ': ' + $title
    # Содержимое лежит в стеклянной карточке: окно чуть больше, чтобы ничего не сжалось.
    $win.Width = $w + 24; $win.Height = $h + 16
    if ($script:Window -and $script:Window.IsVisible) { $win.WindowStartupLocation = 'CenterOwner'; $win.Owner = $script:Window } else { $win.WindowStartupLocation = 'CenterScreen' }
    $win.Background = Br '#040A09'; $win.Foreground = Br '#E6EFEA'
    $win.Add_SourceInitialized({ param($s, $e) Set-DarkTitleBar $s })
    $win.FontFamily = $script:Window.FontFamily; $win.FontSize = $script:Window.FontSize
    try { $win.Icon = $script:Window.Icon } catch {}
    # Тёмные стили кнопок, галочек и списков берём из главного окна.
    try { foreach ($k in @($script:Window.Resources.Keys)) { $win.Resources[$k] = $script:Window.Resources[$k] } } catch {}
    # Во всех окнах Supernova на фоне живая «паутина», как в окнах-вопросах.
    $win.Add_Loaded({ param($s, $e) try { $c = $s.Content; if ($c -and -not ($c -is [System.Windows.Controls.Grid] -and [string]$c.Tag -eq 'swweb')) { $s.Content = $null; Set-WebBackground $s $c } } catch {}
        try { if ($s.Content -is [System.Windows.Controls.Grid] -and [string]$s.Content.Tag -eq 'swweb' -and -not $s.Content.Uid) { $s.Content.Uid = 'cap'; Add-GlassCaption $s $s.Content } } catch {} })
    return $win
}
# Живая «паутина» на фоне окна (как в окнах-вопросах): видна в пустых местах под содержимым.
$script:BgGrids = New-Object System.Collections.ArrayList
# Смена фона во всех открытых окнах: строгий прячет туманность, «Туманность» возвращает её.
function Update-WindowBackgrounds {
    foreach ($g in @($script:BgGrids)) {
        try {
            $neb = $null; foreach ($c in $g.Children) { $tn = $c.GetType().FullName; if ($tn -eq 'SupernovaUi.Nebula' -or $tn -eq 'SupernovaUi.WebView') { $neb = $c } }
            if ($script:BgPlain) { if ($neb) { $neb.Visibility = 'Collapsed' } }
            elseif ($neb) { $neb.Visibility = 'Visible' }
            elseif ('SupernovaUi.Nebula' -as [type]) {
                $au = New-Object SupernovaUi.Nebula
                $au.Light = ($script:Theme -eq 'light'); $au.Animate = ($script:AnimOn -ne $false)
                if ($au.Light) { $au.Opacity = 0.9 } else { $au.Opacity = 1.0 }
                $g.Children.Insert([math]::Min(1, $g.Children.Count), $au)
            }
        } catch {}
    }
}
function Set-WebBackground($win, $content) {
    # Содержимое - в стеклянной карточке, как в главном окне (кроме окон со своими карточками).
    if ($content -is [System.Windows.FrameworkElement] -and [string]$content.Tag -ne 'noglass') {
        try {
            $card = New-Object System.Windows.Controls.Border; $card.Margin = '12,4,12,12'; $card.CornerRadius = '20'; $card.BorderThickness = '1'; $card.Padding = '4'
            $card.Background = $script:Window.FindResource('GlassBg'); $card.BorderBrush = $script:Window.FindResource('GlassBorder')
            $card.Child = $content; $content = $card
        } catch {}
    }
    $g = New-Object System.Windows.Controls.Grid; $g.ClipToBounds = $true; $g.Tag = 'swweb'
    # Запоминаем открытые окна, чтобы смена «Фон» сразу меняла и их.
    [void]$script:BgGrids.Add($g); $win.Add_Closed({ param($s, $e) try { [void]$script:BgGrids.Remove($s.Content) } catch {} })
    # Дизайн 2026: тёмно-зелёный фон и живое северное сияние, как в главном окне.
    try {
        $bg = New-Object System.Windows.Shapes.Rectangle; $bg.IsHitTestVisible = $false
        $lg = New-Object System.Windows.Media.LinearGradientBrush; $lg.StartPoint = '0,0'; $lg.EndPoint = '1,1'
        foreach ($st in @(@('#071311', 0), @('#040A09', 0.55), @('#030706', 1))) { $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop((Br $st[0]).Color, $st[1]))) }
        $bg.Fill = $lg; [void]$g.Children.Add($bg)
    } catch {}
    if (-not $script:BgPlain -and ('SupernovaUi.Nebula' -as [type])) {
        try {
            $au = New-Object SupernovaUi.Nebula
            $au.Light = ($script:Theme -eq 'light'); $au.Animate = ($script:AnimOn -ne $false)
            if ($au.Light) { $au.Opacity = 0.9 } else { $au.Opacity = 1.0 }
            [void]$g.Children.Add($au)
            [void]$g.Children.Add($content)
            $win.Content = $g
            return
        } catch {}
    }
    if (-not $script:BgPlain -and $script:AnimOn -ne $false -and ('SupernovaUi.WebView' -as [type])) {
        try {
            $v = New-Object SupernovaUi.WebView
            $v.AmbientCount = 34; $v.LinkDistance = 120
            $v.Accent = (Br '#3DDC84').Color
            $v.IsHitTestVisible = $false; $v.Opacity = 0.75
            [void]$g.Children.Add($v)
            $v.Start(); $v.Height = [double]::NaN; $v.Finish()
            $win.Add_Closed({ param($s, $e) try { foreach ($c in $s.Content.Children) { if ($c.GetType().FullName -eq 'SupernovaUi.WebView') { $c.Stop() } } } catch {} })
        } catch { $g.Children.Clear() }
    }
    [void]$g.Children.Add($content)
    $win.Content = $g
}
function New-DlgButton([string]$text, [string]$style = 'BtnGhost') {
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $text; $b.Margin = '8,0,0,0'; $b.Padding = '16,8'
    try { $b.Style = $script:Window.FindResource($style) } catch {}
    return $b
}

# --- 1. Оценка «X из 100» ---
function Get-FixAllIds {
    $ids = New-Object System.Collections.ArrayList
    foreach ($r in @($script:dtChecks.Select("Level='bad' OR Level='warn'"))) {
        $a = [string]$r['ActionId']
        if (-not $a -or $a.StartsWith('nav:') -or $a -eq 'reboot-now') { continue }
        if ($a -eq 'ui:clean') { $a = 'temp-clean' }
        if (-not ($script:Actions | Where-Object { $_.Id -eq $a })) { continue }
        if (-not $ids.Contains($a)) { [void]$ids.Add($a) }
    }
    return $ids
}
# Проблемы, которые «Исправить всё» умеет исправлять сама (по ним потом считается «исправлено N из M»).
function Get-FixableProblems {
    $ids = @(Get-FixAllIds)
    return @(@($script:dtChecks.Select("Level='bad' OR Level='warn'")) | Where-Object {
        $a = [string]$_['ActionId']; if ($a -eq 'ui:clean') { $a = 'temp-clean' }
        $a -and $ids -contains $a
    } | ForEach-Object { [string]$_['Title'] })
}
function Update-Score {
    $ui = $script:UI
    $bad = @($script:dtChecks.Select("Level='bad'")).Count
    $warn = @($script:dtChecks.Select("Level='warn'")).Count
    $score = [math]::Max(5, 100 - 15 * $bad - 6 * $warn)
    $script:LastScore = $score
    $ui.TbScore.Text = [string]$score
    if ($score -ge 85) { $c = '#3DDC84'; $word = 'Отличное состояние' }
    elseif ($score -ge 60) { $c = '#F5A524'; $word = 'Есть что улучшить' }
    else { $c = '#F87171'; $word = 'Нужно исправить' }
    $ui.TbScore.Foreground = Br $c
    $ui.TbScoreText.Text = $word + ' (проблем: ' + $bad + ', замечаний: ' + $warn + ')'
    if (@(Get-FixAllIds).Count -gt 0) { $ui.BtnFixAll.Visibility = 'Visible' } else { $ui.BtnFixAll.Visibility = 'Collapsed' }
    # Экран «Обзор»: кольцо и главная карточка показывают настоящую оценку последней проверки.
    $script:OvChecking = $false
    try { Save-LastScore $score $bad $warn; Update-Overview } catch {}
    return $score
}
function Reset-Score {
    $script:UI.TbScore.Text = '...'
    $script:UI.TbScore.Foreground = Br '#8C9A93'
    $script:UI.TbScoreText.Text = 'Идёт проверка, подождите...'
    $script:UI.BtnFixAll.Visibility = 'Collapsed'
    $script:OvChecking = $true
    try { Update-Overview } catch {}
}

# --- 2. «Исправить всё» ---
function Start-FixAll {
    $ids = @(Get-FixAllIds)
    $needReboot = @($script:dtChecks.Select("ActionId='reboot-now'")).Count -gt 0
    if ($ids.Count -eq 0) {
        $m = 'Автоматически исправлять нечего.'
        if ($needReboot) { $m += ' Компьютеру нужна перезагрузка: нажмите плитку «Перезагрузить».' }
        Show-Msg $m; return
    }
    $acts = @($ids | ForEach-Object { $i = $_; $script:Actions | Where-Object { $_.Id -eq $i } | Select-Object -First 1 })
    $admin = @($acts | Where-Object { $_.Admin }).Count -gt 0
    $list = ($acts | ForEach-Object { '- ' + $_.Title }) -join "`r`n"
    $script:FixAllReboot = $needReboot
    $script:FixBefore = @(Get-FixableProblems)
    # Для итога «до и после»: оценка, все замечания и свободное место до исправлений.
    $script:FixSummary = @{ Score = $script:LastScore; Problems = @(Get-CheckProblems); Free = (Get-FreeBytesC); Boot = (Get-BootSeconds); At = (Get-Date) }
    $started = (Start-WorkJob -Title 'Исправить всё' -Steps @(Get-ActionSteps $ids) -NeedAdmin $admin -Risk 'medium' -Warn ('По очереди будут выполнены исправления (' + $acts.Count + '):' + "`r`n" + $list) -SkipVerdict $true -OnDone {
        param($t, $x)
        $msg = 'Исправления выполнены. Сейчас Supernova проверит компьютер ещё раз.'
        if ($script:FixAllReboot) { $msg += ' После этого перезагрузите компьютер.' }
        Set-Status $msg
        Start-QuickDiag
    })
    if (-not $started) { $script:FixBefore = $null; $script:FixSummary = $null }
}
# --- Итог «Исправить всё» простыми словами и «до и после» ---
function Get-FreeBytesC {
    try { $d = New-Object System.IO.DriveInfo ($env:SystemDrive.Substring(0, 1)); return [double]$d.AvailableFreeSpace } catch { return -1.0 }
}
# Время запуска Windows по журналу «Diagnostics-Performance» (событие 100), в секундах. -1, если журнал недоступен.
function Get-BootSeconds {
    try {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 1 -ErrorAction Stop
        $x = [xml]$e.ToXml()
        foreach ($d in $x.Event.EventData.Data) { if ($d.Name -eq 'BootTime') { return [math]::Round([double]$d.'#text' / 1000.0) } }
    } catch {}
    return -1
}
function Format-Gb([double]$b) { return ('{0:0.0}' -f ($b / 1GB)) + ' ' + (T 'ГБ') }
function Show-FixSummary {
    $s = $script:FixSummary; $script:FixSummary = $null
    if (-not $s) { return }
    $now = @(Get-CheckProblems)
    $fixed = @($s.Problems | Where-Object { $now -notcontains $_ })
    $left = @($s.Problems | Where-Object { $now -contains $_ })
    $free = Get-FreeBytesC
    $score = $script:LastScore
    # Запоминаем время запуска: после перезагрузки Supernova скажет, стал ли запуск быстрее.
    if ($s.Boot -gt 0) { try { Set-CfgValue 'BootBefore' $s.Boot } catch {} }
    $rep = New-Object System.Collections.ArrayList
    [void]$rep.Add('Supernova ' + $script:AppVersion + ' · ' + (T 'Итог исправлений') + ' · ' + (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    $win = New-DarkWindow (T 'Итог') 560 560
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '22,14,22,14'
    [void]$sp.Children.Add((New-Tb (T 'Итог исправлений') 22 '#E6EFEA' $true))
    $sub = New-Tb (T 'Что было, что исправлено и что осталось.') 13 '#8C9A93'; $sub.Margin = '0,4,0,14'; [void]$sp.Children.Add($sub)
    # Плитки «до и после».
    $g = New-Object System.Windows.Controls.Primitives.UniformGrid; $g.Columns = 2; $g.Margin = '0,0,0,12'
    $tile = {
        param($cap, $big, $small, $good)
        $b = New-Object System.Windows.Controls.Border; $b.CornerRadius = '14'; $b.Padding = '14,10'; $b.Margin = '0,0,8,8'; $b.BorderThickness = '1'
        try { $b.Background = $script:Window.FindResource('GlassBg'); $b.BorderBrush = $script:Window.FindResource('GlassBorder') } catch {}
        $p = New-Object System.Windows.Controls.StackPanel
        [void]$p.Children.Add((New-Tb $cap 12 '#8C9A93'))
        $t = New-Tb $big 20 $(if ($good) { '#3DDC84' } else { '#E6EFEA' }) $true; $t.Margin = '0,2,0,0'; [void]$p.Children.Add($t)
        if ($small) { [void]$p.Children.Add((New-Tb $small 12 '#8C9A93')) }
        $b.Child = $p; return $b
    }
    $sb = [int]$s.Score; $sa = [int]$score
    [void]$g.Children.Add((& $tile (T 'Оценка компьютера') ([string]$sb + ' → ' + [string]$sa) ((T 'из 100')) ($sa -gt $sb)))
    [void]$rep.Add((T 'Оценка компьютера') + ': ' + $sb + ' → ' + $sa)
    if ($s.Free -ge 0 -and $free -ge 0) {
        $gain = $free - $s.Free
        $small = $(if ($gain -ge 50MB) { (T 'освободилось') + ' ' + (Format-Gb $gain) } else { (T 'свободно сейчас') })
        [void]$g.Children.Add((& $tile ((T 'Свободно на диске') + ' ' + $env:SystemDrive) (Format-Gb $free) $small ($gain -ge 50MB)))
        [void]$rep.Add((T 'Свободно на диске') + ' ' + $env:SystemDrive + ': ' + (Format-Gb $s.Free) + ' → ' + (Format-Gb $free))
    }
    [void]$sp.Children.Add($g)
    if ($s.Boot -gt 0) {
        $bt = New-Tb ((T 'Запуск Windows сейчас занимает') + ' ' + $s.Boot + ' ' + (T 'с. После перезагрузки Supernova покажет, стал ли он быстрее.')) 12.5 '#8C9A93'; $bt.Margin = '0,0,0,12'
        [void]$sp.Children.Add($bt); [void]$rep.Add((T 'Запуск Windows') + ': ' + $s.Boot + ' ' + (T 'с'))
    }
    $sec = {
        param($title, $items, $mark, $color)
        if (-not $items.Count) { return }
        $h = New-Tb $title 15 '#E6EFEA' $true; $h.Margin = '0,6,0,6'; [void]$sp.Children.Add($h)
        [void]$rep.Add(''); [void]$rep.Add($title)
        foreach ($it in $items) {
            $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = '0,0,0,4'
            $m = New-Tb $mark 14 $color $true; $m.Width = 22; [System.Windows.Controls.DockPanel]::SetDock($m, 'Left'); [void]$row.Children.Add($m)
            [void]$row.Children.Add((New-Tb (T $it) 13.5 '#E6EFEA')); [void]$sp.Children.Add($row)
            [void]$rep.Add($mark + ' ' + (T $it))
        }
    }
    & $sec ((T 'Исправлено') + ' (' + $fixed.Count + ')') $fixed '✓' '#3DDC84'
    & $sec ((T 'Осталось') + ' (' + $left.Count + ')') $left '!' '#F5A524'
    if (-not $fixed.Count -and -not $left.Count) { [void]$sp.Children.Add((New-Tb (T 'Замечаний не было.') 13.5 '#E6EFEA')) }
    $adv = $(if ($left.Count) { T 'Что делать дальше: перезагрузите компьютер и проверьте ещё раз. Если не помогло, откройте «Что-то не работает» или отправьте этот отчёт мастеру.' } else { T 'Всё, что Supernova умеет исправлять сама, исправлено. Перезагрузите компьютер, чтобы изменения вступили в силу.' })
    $at = New-Tb $adv 13 '#B9C7C0'; $at.Margin = '0,12,0,0'; [void]$sp.Children.Add($at); [void]$rep.Add(''); [void]$rep.Add($adv)
    $btns = New-Object System.Windows.Controls.StackPanel; $btns.Orientation = 'Horizontal'; $btns.HorizontalAlignment = 'Right'; $btns.Margin = '0,16,0,0'
    $bSave = New-DlgButton (T 'Сохранить отчёт'); $bClose = New-DlgButton (T 'Закрыть') 'BtnGreen'
    $bSave.Tag = ($rep -join "`r`n")
    $bSave.Add_Click({
        try {
            $f = Join-Path ([Environment]::GetFolderPath('Desktop')) ('Supernova_итог_' + (Get-Date).ToString('yyyy-MM-dd_HH-mm') + '.txt')
            [System.IO.File]::WriteAllText($f, [string]$this.Tag, (New-Object System.Text.UTF8Encoding $true))
            $this.Content = (T 'Сохранено на рабочий стол'); $this.IsEnabled = $false
        } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' }
    })
    $bClose.Add_Click({ try { [System.Windows.Window]::GetWindow($this).Close() } catch {} })
    [void]$btns.Children.Add($bSave); [void]$btns.Children.Add($bClose); [void]$sp.Children.Add($btns)
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Content = $sp
    $win.Content = $sv
    try { Add-RecentAction ((T 'Исправлено') + ' ' + $fixed.Count + ' ' + (T 'из') + ' ' + $s.Problems.Count) $(if ($left.Count) { 'warn' } else { 'ok' }) } catch {}
    if ($script:ShotNoModal) { $script:ShotWin = $win; $win.Show() } else { [void]$win.ShowDialog() }
}
# После перезагрузки: стал ли запуск Windows быстрее, чем до исправлений.
function Test-BootImproved {
    $c = Get-Cfg; $before = 0; try { $before = [int]$c['BootBefore'] } catch {}
    if ($before -le 0) { return }
    $now = Get-BootSeconds; if ($now -le 0 -or $now -eq $before) { return }
    Set-CfgValue 'BootBefore' 0
    if ($now -lt $before) { Add-RecentAction ((T 'Windows запускается быстрее:') + ' ' + $before + ' → ' + $now + ' ' + (T 'с')) 'ok'; Append-Log ('Запуск Windows стал быстрее: было ' + $before + ' с, стало ' + $now + ' с.') }
}
$script:UI.BtnFixAll.Add_Click({ Start-FixAll })

# --- 3. Автозагрузка ---
function Get-ApprovedOn([string]$key, [string]$name) {
    try {
        $v = (Get-Item -LiteralPath $key -ErrorAction Stop).GetValue($name)
        if ($v -is [byte[]] -and $v.Length -gt 0) { return (($v[0] -band 1) -eq 0) }
    } catch {}
    return $true
}
function Get-StartupHint([string]$name, [string]$cmd) {
    $s = $name + ' ' + $cmd
    if ($s -match '(?i)SecurityHealth|Defender|antivir|kaspersky|\bavp\b|eset|egui|avast|\bavg\b|drweb|bitdefender|norton|mcafee|realtek|RtkAud|nvidia|nvcpl|radeon|\bamd\b|igfx|intel|synaptics|elan|touchpad|bluetooth|waves|dolby|hotkey|ctfmon|lenovo|asus|logitech|razer|wacom|PenService|Rainmeter') {
        return @('лучше оставить', '#3DDC84', 'Драйвер, антивирус или служебная программа: без неё может не работать звук, тачпад, клавиши или защита.')
    }
    if ($s -match '(?i)steam|epicgames|discord|spotify|skype|teams|telegram|whatsapp|viber|zoom|utorrent|qbittorrent|bittorrent|mediaget|adobe|acrotray|ccleaner|opera|yandex|browser|chrome|msedge|edge.*autolaunch|origin|eadesktop|battle\.net|googleupdate|itunes|ubisoft|galaxy|onedrive|dropbox|mail\.ru|agent|icq|cortana|wallpaper|java|update') {
        return @('можно отключить', '#F5A524', 'Программа откроется, когда вы сами её запустите. Отключение ускоряет включение компьютера.')
    }
    return @('по желанию', '#8C9A93', 'Если не знаете, что это, лучше оставьте или найдите название в интернете.')
}
function Get-StartupEntries {
    $list = New-Object System.Collections.ArrayList
    $appr = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\'
    $regs = @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Appr = 'HKCU:\' + $appr + 'Run'; Admin = $false; Where = 'для вас' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Appr = 'HKLM:\' + $appr + 'Run'; Admin = $true; Where = 'для всех' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Appr = 'HKLM:\' + $appr + 'Run32'; Admin = $true; Where = 'для всех' }
    )
    foreach ($r in $regs) {
        try { $k = Get-Item -LiteralPath $r.Path -ErrorAction Stop } catch { continue }
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            $cmd = [string]$k.GetValue($n)
            [void]$list.Add(@{ Name = $n; Command = $cmd; Appr = $r.Appr; Admin = $r.Admin; Where = $r.Where; Enabled = (Get-ApprovedOn $r.Appr $n) })
        }
    }
    $folders = @(
        @{ Dir = [Environment]::GetFolderPath('Startup'); Appr = 'HKCU:\' + $appr + 'StartupFolder'; Admin = $false; Where = 'папка автозагрузки' },
        @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Appr = 'HKLM:\' + $appr + 'StartupFolder'; Admin = $true; Where = 'общая папка автозагрузки' }
    )
    foreach ($f in $folders) {
        if (-not $f.Dir -or -not (Test-Path -LiteralPath $f.Dir)) { continue }
        foreach ($fi in @(Get-ChildItem -LiteralPath $f.Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
            [void]$list.Add(@{ Name = $fi.Name; Command = $fi.FullName; Appr = $f.Appr; Admin = $f.Admin; Where = $f.Where; Enabled = (Get-ApprovedOn $f.Appr $fi.Name) })
        }
    }
    return $list
}
function Set-StartupApproved($e, [bool]$on) {
    if (-not (Test-Path -LiteralPath $e.Appr)) { [void](New-Item -Path $e.Appr -Force -ErrorAction Stop) }
    # Так же, как это делает Диспетчер задач: 02 - включено, 03 + время отключения - выключено.
    if ($on) { $bytes = [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
    else { $bytes = [byte[]](@(3, 0, 0, 0) + @([BitConverter]::GetBytes([DateTime]::Now.ToFileTime()))) }
    [void](New-ItemProperty -LiteralPath $e.Appr -Name $e.Name -PropertyType Binary -Value $bytes -Force -ErrorAction Stop)
}
function Set-StartupFromCheck($cb) {
    $e = $cb.Tag
    $on = [bool]$cb.IsChecked
    $owner = [System.Windows.Window]::GetWindow($cb)
    if ($e.Admin -and -not $script:IsAdmin) {
        $cb.IsChecked = -not $on
        [void](Show-SwDialog $owner ('«' + $e.Name + '» запускается для всех пользователей компьютера. Чтобы изменить это, нужны права администратора: закройте окно и запустите Supernova от имени администратора.') $script:AppTitle 'OK' 'Information')
        return
    }
    try {
        Set-StartupApproved $e $on
        Append-Log ('Автозагрузка: «' + $e.Name + '» ' + $(if ($on) { 'включена' } else { 'отключена' }))
    } catch {
        $cb.IsChecked = -not $on
        [void](Show-SwDialog $owner ('Не удалось изменить: ' + $_.Exception.Message) $script:AppTitle 'OK' 'Warning')
    }
}
# Насколько программа замедляет включение: Windows сама пишет это в журнал Diagnostics-Performance
# (событие 101: приложение замедлило загрузку, DegradationTime в мс). Берём максимум за 60 дней по имени exe.
function Get-StartupSlowdown {
    $m = @{}
    try {
        foreach ($e in @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 101; StartTime = (Get-Date).AddDays(-60) } -MaxEvents 300 -ErrorAction Stop)) {
            $nm = ''; $deg = 0
            try { foreach ($x in ([xml]$e.ToXml()).Event.EventData.Data) { if ($x.Name -eq 'Name') { $nm = [string]$x.'#text' }; if ($x.Name -eq 'DegradationTime') { $deg = [int]('0' + [string]$x.'#text') } } } catch {}
            $k = [System.IO.Path]::GetFileNameWithoutExtension($nm).ToLowerInvariant()
            if ($k -and (-not $m.ContainsKey($k) -or $m[$k] -lt $deg)) { $m[$k] = $deg }
        }
    } catch {}
    return $m
}
function Get-StartupExeKey([string]$cmd) {
    $c = [System.Net.WebUtility]::HtmlDecode($cmd).Trim()
    if ($c -match '^"([^"]+)"') { $c = $Matches[1] } elseif ($c -match '^(\S+\.(exe|lnk))') { $c = $Matches[1] } else { $c = ($c -split '\s')[0] }
    try { return [System.IO.Path]::GetFileNameWithoutExtension($c).ToLowerInvariant() } catch { return '' }
}
function Show-StartupManager {
    $entries = @(Get-StartupEntries)
    $slow = @{}; try { $slow = Get-StartupSlowdown } catch {}
    $bootS = -1; try { $bootS = Get-BootSeconds } catch {}
    foreach ($e in $entries) { $e.Slow = 0; $k = Get-StartupExeKey ([string]$e.Command); if (-not $k) { $k = [System.IO.Path]::GetFileNameWithoutExtension([string]$e.Name).ToLowerInvariant() }; if ($k -and $slow.ContainsKey($k)) { $e.Slow = [int]$slow[$k] } }
    $win = New-DarkWindow 'автозагрузка' 820 640
    $dock = New-Object System.Windows.Controls.DockPanel
    $dock.Margin = '20'
    $head = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.DockPanel]::SetDock($head, 'Top')
    [void]$head.Children.Add((New-Tb 'Что запускается вместе с Windows' 20 '#E6EFEA' $true))
    $sub = New-Tb ('Найдено программ: ' + $entries.Count + '. Снимите галочку, чтобы программа не запускалась сама. Программа не удаляется, галочку можно вернуть в любой момент. Изменения заработают после перезагрузки.') 13 '#8C9A93'
    $sub.Margin = '0,4,0,6'
    [void]$head.Children.Add($sub)
    $bt = if ($bootS -gt 0) { (T 'Windows сейчас загружается за') + ' ' + $bootS + ' ' + (T 'с.') + ' ' } else { '' }
    if ($slow.Count) { $bt += T 'Программы, которые заметно замедляют включение, стоят первыми, рядом написано на сколько секунд.' }
    elseif (-not $script:IsAdmin) { $bt += T 'Насколько каждая программа замедляет включение, Windows показывает только с правами администратора.' }
    else { $bt += T 'Windows не замечала программ, которые заметно замедляют включение.' }
    $btTb = New-Tb $bt 12 '#9FB3AC'; $btTb.TextWrapping = 'Wrap'; $btTb.Margin = '0,0,0,12'
    [void]$head.Children.Add($btTb)
    [void]$dock.Children.Add($head)
    $bottom = New-Object System.Windows.Controls.StackPanel
    $bottom.Orientation = 'Horizontal'; $bottom.HorizontalAlignment = 'Right'; $bottom.Margin = '0,12,0,0'
    [System.Windows.Controls.DockPanel]::SetDock($bottom, 'Bottom')
    $close = New-DlgButton 'Готово' 'BtnGreen'
    $close.Add_Click({ param($s, $ev) [System.Windows.Window]::GetWindow($s).Close() })
    [void]$bottom.Children.Add($close)
    [void]$dock.Children.Add($bottom)
    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = 'Auto'
    $sp = New-Object System.Windows.Controls.StackPanel
    $order = @{ 'можно отключить' = 0; 'по желанию' = 1; 'лучше оставить' = 2 }
    $rows = @($entries | ForEach-Object { $h = Get-StartupHint $_.Name $_.Command; @{ E = $_; H = $h; O = $order[$h[0]] } } | Sort-Object { -[int]$_.E.Slow }, { $_.O }, { $_.E.Name })
    if ($rows.Count -eq 0) { [void]$sp.Children.Add((New-Tb 'В автозагрузке ничего нет.' 14 '#8C9A93')) }
    foreach ($r in $rows) {
        $e = $r.E; $h = $r.H
        $bd = New-Object System.Windows.Controls.Border
        $bd.Background = Br '#111513'; $bd.BorderBrush = Br '#1E2622'; $bd.BorderThickness = '1'; $bd.CornerRadius = '10'
        $bd.Padding = '12,10'; $bd.Margin = '0,0,0,8'
        $g = New-Object System.Windows.Controls.Grid
        foreach ($wd in 'Auto', '*', '190') {
            $cd = New-Object System.Windows.Controls.ColumnDefinition
            $cd.Width = [System.Windows.GridLengthConverter]::new().ConvertFromString($wd)
            [void]$g.ColumnDefinitions.Add($cd)
        }
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.IsChecked = [bool]$e.Enabled; $cb.Tag = $e; $cb.VerticalAlignment = 'Center'; $cb.Margin = '0,0,12,0'
        $cb.ToolTip = 'Галочка стоит: запускается вместе с Windows'
        $cb.Add_Click({ param($s, $ev) Set-StartupFromCheck $s })
        [System.Windows.Controls.Grid]::SetColumn($cb, 0); [void]$g.Children.Add($cb)
        $mid = New-Object System.Windows.Controls.StackPanel
        [void]$mid.Children.Add((New-Tb ([string]$e.Name) 14 '#E6EFEA' $true))
        $cmdTb = New-Tb ([System.Net.WebUtility]::HtmlDecode([string]$e.Command)) 11 '#6E7C75'
        $cmdTb.TextTrimming = 'CharacterEllipsis'; $cmdTb.TextWrapping = 'NoWrap'; $cmdTb.ToolTip = [string]$e.Command
        [void]$mid.Children.Add($cmdTb)
        [System.Windows.Controls.Grid]::SetColumn($mid, 1); [void]$g.Children.Add($mid)
        $right = New-Object System.Windows.Controls.StackPanel
        $right.Margin = '12,0,0,0'; $right.VerticalAlignment = 'Center'
        [void]$right.Children.Add((New-Tb $h[0] 13 $h[1] $true))
        $whereTb = New-Tb ([string]$e.Where) 11 '#6E7C75'
        [void]$right.Children.Add($whereTb)
        if ($e.Slow -ge 500) { [void]$right.Children.Add((New-Tb ((T 'замедляет включение на') + ' ' + [math]::Round($e.Slow / 1000, 1) + ' ' + (T 'с')) 11 '#F5A524' $true)) }
        $right.ToolTip = $h[2]
        [System.Windows.Controls.Grid]::SetColumn($right, 2); [void]$g.Children.Add($right)
        $bd.Child = $g
        [void]$sp.Children.Add($bd)
    }
    $sv.Content = $sp
    [void]$dock.Children.Add($sv)
    $win.Content = $dock
    [void]$win.ShowDialog()
}

# --- 4. Очистка с подсчётом ---
function Start-CleanScan {
    [void](Start-WorkJob -Title 'Очистка диска: подсчёт' -Steps @( (S-Fn 'Invoke-CleanScan') ) -ActionId 'clean-scan' -OnDone {
        param($t, $x)
        $items = @(Get-JobData 'CLEAN')
        if ($items.Count -eq 0) { return }
        Show-CleanDialog $items
    })
}
function Update-CleanTotal {
    $sum = [double]0
    foreach ($c in $script:CleanBoxes) { if ($c.IsChecked -and $c.IsEnabled) { $sum += [double]$c.Tag.Bytes } }
    $script:CleanTotalTb.Text = 'Будет освобождено примерно: ' + (Format-SizeUi $sum)
}
function Show-CleanDialog($items) {
    $win = New-DarkWindow 'очистка диска' 640 560
    $dock = New-Object System.Windows.Controls.DockPanel
    $dock.Margin = '20'
    $head = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.DockPanel]::SetDock($head, 'Top')
    [void]$head.Children.Add((New-Tb 'Что удалить?' 20 '#E6EFEA' $true))
    $sub = New-Tb 'Отмечено то, что точно безопасно удалить. Личные файлы, документы и пароли браузеров не затрагиваются.' 13 '#8C9A93'
    $sub.Margin = '0,4,0,6'
    [void]$head.Children.Add($sub)
    $bt = if ($bootS -gt 0) { (T 'Windows сейчас загружается за') + ' ' + $bootS + ' ' + (T 'с.') + ' ' } else { '' }
    if ($slow.Count) { $bt += T 'Программы, которые заметно замедляют включение, стоят первыми, рядом написано на сколько секунд.' }
    elseif (-not $script:IsAdmin) { $bt += T 'Насколько каждая программа замедляет включение, Windows показывает только с правами администратора.' }
    else { $bt += T 'Windows не замечала программ, которые заметно замедляют включение.' }
    $btTb = New-Tb $bt 12 '#9FB3AC'; $btTb.TextWrapping = 'Wrap'; $btTb.Margin = '0,0,0,12'
    [void]$head.Children.Add($btTb)
    [void]$dock.Children.Add($head)
    $bottom = New-Object System.Windows.Controls.DockPanel
    $bottom.Margin = '0,12,0,0'
    [System.Windows.Controls.DockPanel]::SetDock($bottom, 'Bottom')
    $btns = New-Object System.Windows.Controls.StackPanel
    $btns.Orientation = 'Horizontal'
    [System.Windows.Controls.DockPanel]::SetDock($btns, 'Right')
    $cancel = New-DlgButton 'Отмена'
    $cancel.Add_Click({ param($s, $ev) $script:CleanPick = @(); [System.Windows.Window]::GetWindow($s).Close() })
    $ok = New-DlgButton 'Очистить' 'BtnGreen'
    $ok.Add_Click({
        param($s, $ev)
        $script:CleanPick = @($script:CleanBoxes | Where-Object { $_.IsChecked -and $_.IsEnabled } | ForEach-Object { $_.Tag.Key })
        [System.Windows.Window]::GetWindow($s).Close()
    })
    [void]$btns.Children.Add($cancel); [void]$btns.Children.Add($ok)
    [void]$bottom.Children.Add($btns)
    $script:CleanTotalTb = New-Tb '' 14 '#3DDC84' $true
    $script:CleanTotalTb.VerticalAlignment = 'Center'
    [void]$bottom.Children.Add($script:CleanTotalTb)
    [void]$dock.Children.Add($bottom)
    $sp = New-Object System.Windows.Controls.StackPanel
    $script:CleanBoxes = New-Object System.Collections.ArrayList
    foreach ($line in $items) {
        # CLEAN|ключ|байты|название|отмечено по умолчанию
        $it = ([string]$line).Split('|')
        $bytes = [double]$it[2]
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Margin = '0,0,0,10'
        $cb.Tag = @{ Key = $it[1]; Bytes = [math]::Max(0, $bytes) }
        if ($bytes -lt 0) {
            $cb.Content = $it[3] + ' (нужны права администратора)'
            $cb.IsEnabled = $false; $cb.IsChecked = $false
        } else {
            $cb.Content = $it[3] + '  -  ' + (Format-SizeUi $bytes)
            $cb.IsChecked = ($it[4] -eq '1' -and $bytes -gt 0)
            if ($bytes -le 0) { $cb.IsEnabled = $false }
        }
        $cb.Add_Click({ Update-CleanTotal })
        [void]$script:CleanBoxes.Add($cb)
        [void]$sp.Children.Add($cb)
    }
    if (-not $script:IsAdmin) {
        $n = New-Tb 'Чтобы очистить и системные папки, запустите Supernova от имени администратора.' 12 '#8C9A93'
        $n.Margin = '0,6,0,0'
        [void]$sp.Children.Add($n)
    }
    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Content = $sp
    [void]$dock.Children.Add($sv)
    $win.Content = $dock
    Update-CleanTotal
    $script:CleanPick = @()
    [void]$win.ShowDialog()
    $keys = @($script:CleanPick)
    if ($keys.Count -eq 0) { return }
    $names = ($script:CleanBoxes | Where-Object { $keys -contains $_.Tag.Key } | ForEach-Object { '- ' + ([string]$_.Content) }) -join "`r`n"
    [void](Start-WorkJob -Title 'Очистка диска' -Steps @( (S-Fn 'Invoke-CleanSelected' @(($keys -join ','))) ) -Risk 'medium' -NoRestore $true -Warn ('Будут удалены:' + "`r`n" + $names) -OnDone { param($t, $x) try { Update-HomeInfo } catch {} })
}

# --- 5. Монитор температуры и нагрузки ---
$script:MonCode = {
    param($h)
    $cores = [Environment]::ProcessorCount
    while (-not $h.Stop) {
        try {
            $h.Cpu = [int](Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop).PercentProcessorTime
            $os = Get-CimInstance Win32_OperatingSystem
            $h.Ram = [int](100 - [math]::Round($os.FreePhysicalMemory * 100 / $os.TotalVisibleMemorySize))
            $h.RamText = ([math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)).ToString() + ' из ' + ([math]::Round($os.TotalVisibleMemorySize / 1MB, 1)).ToString() + ' ГБ'
            try { $h.Disk = [int][math]::Min(100, (Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -ErrorAction Stop).PercentDiskTime) } catch {}
            $temp = $null
            try {
                $vals = @(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation -ErrorAction Stop | ForEach-Object {
                        if ($_.HighPrecisionTemperature) { $_.HighPrecisionTemperature / 10 - 273.15 } elseif ($_.Temperature) { $_.Temperature - 273.15 } } | Where-Object { $_ -gt 5 -and $_ -lt 125 })
                if ($vals.Count -gt 0) { $temp = ($vals | Measure-Object -Maximum).Maximum }
            } catch {}
            if ($null -eq $temp) {
                try {
                    $vals = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | ForEach-Object { $_.CurrentTemperature / 10 - 273.15 } | Where-Object { $_ -gt 5 -and $_ -lt 125 })
                    if ($vals.Count -gt 0) { $temp = ($vals | Measure-Object -Maximum).Maximum }
                } catch {}
            }
            $h.Temp = $temp
            $procs = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop | Where-Object { $_.Name -ne '_Total' -and $_.Name -ne 'Idle' } |
                    Sort-Object PercentProcessorTime -Descending | Select-Object -First 6)
            $h.Top = (@($procs | ForEach-Object { ('{0,5}%  {1,7:N0} МБ  {2}' -f [math]::Round($_.PercentProcessorTime / $cores), ($_.WorkingSetPrivate / 1MB), ($_.Name -replace '#\d+$', '')) }) -join "`n")
            $h.Ok = $true
        } catch { $h.Err = $_.Exception.Message }
        $i = 0
        while ($i -lt 15 -and -not $h.Stop) { Start-Sleep -Milliseconds 100; $i++ }
    }
}
function New-MonRow($parent, [string]$label) {
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = '0,0,0,14'
    foreach ($wd in '170', '*', '150') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = [System.Windows.GridLengthConverter]::new().ConvertFromString($wd)
        [void]$g.ColumnDefinitions.Add($cd)
    }
    $l = New-Tb $label 14 '#E6EFEA' $true
    $l.VerticalAlignment = 'Center'
    [void]$g.Children.Add($l)
    $pb = New-Object System.Windows.Controls.ProgressBar
    $pb.Height = 14; $pb.Minimum = 0; $pb.Maximum = 100; $pb.Background = Br '#1A211D'; $pb.BorderThickness = '0'; $pb.Foreground = Br '#3DDC84'
    [System.Windows.Controls.Grid]::SetColumn($pb, 1); [void]$g.Children.Add($pb)
    $v = New-Tb '...' 14 '#E6EFEA' $true
    $v.Margin = '12,0,0,0'; $v.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($v, 2); [void]$g.Children.Add($v)
    [void]$parent.Children.Add($g)
    return @{ Bar = $pb; Val = $v }
}
function Set-MonBar($row, $value, [string]$text, [int]$warnAt, [int]$badAt) {
    if ($null -eq $value) { $row.Bar.Value = 0; $row.Val.Text = $text; return }
    $row.Bar.Value = [math]::Min(100, [math]::Max(0, [double]$value))
    $row.Val.Text = $text
    $c = '#3DDC84'; if ($value -ge $warnAt) { $c = '#F5A524' }; if ($value -ge $badAt) { $c = '#F87171' }
    $row.Bar.Foreground = Br $c
}
function Update-Monitor {
    $m = $script:Mon
    if ($null -eq $m) { return }
    $h = $m.H
    if (-not $h.Ok) { if ($h.Err) { $m.Hint.Text = 'Не удалось прочитать датчики: ' + $h.Err }; return }
    Set-MonBar $m.Cpu $h.Cpu ([string]$h.Cpu + ' %') 70 90
    Set-MonBar $m.Ram $h.Ram ([string]$h.Ram + ' %  (' + $h.RamText + ')') 80 92
    Set-MonBar $m.Disk $h.Disk ([string]$h.Disk + ' %') 70 95
    if ($null -ne $h.Temp) { Set-MonBar $m.Temp $h.Temp ([string][math]::Round($h.Temp) + ' °C') 75 88 }
    else { Set-MonBar $m.Temp $null 'нет датчика' 0 0 }
    $m.Top.Text = [string]$h.Top
    # Подсказка по самому заметному показателю. Счётчик сглаживает короткие всплески.
    if ($h.Cpu -ge 85) { $m.HotCpu++ } else { $m.HotCpu = 0 }
    $hint = 'Всё спокойно. Окно можно не закрывать: показатели обновляются каждые 1-2 секунды.'
    if ($null -ne $h.Temp -and $h.Temp -ge 88) { $hint = 'Очень горячо! Компьютер может тормозить и выключаться сам. Почистите его от пыли, проверьте, крутятся ли вентиляторы, не ставьте ноутбук на мягкое.' }
    elseif ($m.HotCpu -ge 5) { $hint = 'Процессор долго загружен почти полностью. Посмотрите в списке ниже, какая программа его занимает, и закройте её, если она не нужна.' }
    elseif ($h.Ram -ge 92) { $hint = 'Почти закончилась оперативная память: закройте лишние вкладки браузера и программы. Если так всегда, стоит добавить память.' }
    elseif ($h.Disk -ge 95) { $hint = 'Диск занят на 100 %. Если так долго, это обычно обновление Windows, антивирус или старый жёсткий диск (HDD). Замена на SSD сильно ускоряет компьютер.' }
    $m.Hint.Text = $hint
}
function Show-Monitor {
    $win = New-DarkWindow 'монитор' 720 600
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = '22'
    [void]$sp.Children.Add((New-Tb 'Нагрузка и температура сейчас' 20 '#E6EFEA' $true))
    $sub = New-Tb 'Температура берётся с датчика материнской платы, если Windows его видит (видят не все компьютеры).' 12 '#8C9A93'
    $sub.Margin = '0,4,0,18'
    [void]$sp.Children.Add($sub)
    $h = [hashtable]::Synchronized(@{ Stop = $false; Ok = $false })
    $m = @{ H = $h; HotCpu = 0 }
    $m.Cpu = New-MonRow $sp 'Процессор'
    $m.Ram = New-MonRow $sp 'Память'
    $m.Disk = New-MonRow $sp 'Диск'
    $m.Temp = New-MonRow $sp 'Температура'
    $m.Hint = New-Tb 'Собираю данные...' 13 '#F5A524' $true
    $m.Hint.Margin = '0,4,0,16'
    [void]$sp.Children.Add($m.Hint)
    [void]$sp.Children.Add((New-Tb 'Больше всего нагружают процессор:' 14 '#E6EFEA' $true))
    $m.Top = New-Tb '' 13 '#C9D4CE'
    $m.Top.FontFamily = 'Consolas'; $m.Top.Margin = '0,6,0,0'
    [void]$sp.Children.Add($m.Top)
    $win.Content = $sp
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:MonCode).AddArgument($h)
    $m.PS = $ps; $m.RS = $rs; $m.Handle = $ps.BeginInvoke()
    $tm = New-Object System.Windows.Threading.DispatcherTimer
    $tm.Interval = [TimeSpan]::FromMilliseconds(1000)
    $tm.Add_Tick({ try { Update-Monitor } catch {} })
    $m.Timer = $tm
    $script:Mon = $m
    $win.Add_Closed({
        $mm = $script:Mon
        if ($null -eq $mm) { return }
        $script:Mon = $null
        try { $mm.Timer.Stop() } catch {}
        $mm.H.Stop = $true
        try { [void]$mm.PS.EndInvoke($mm.Handle) } catch {}
        try { $mm.PS.Dispose(); $mm.RS.Close(); $mm.RS.Dispose() } catch {}
    })
    $tm.Start()
    [void]$win.ShowDialog()
}

# --- 6-7. Безопасность: подозрительные настройки, потом (по желанию) проверка на вирусы ---
function Start-Security {
    [void](Start-WorkJob -Title 'Поиск подозрительных настроек' -Steps @( (S-Fn 'Invoke-SuspiciousCheck') ) -ActionId 'suspicious-check' -OnDone {
        param($t, $x)
        # Сразу за проверкой настроек запускаем быструю проверку на вирусы.
        Invoke-FixAction 'virus-quick'
    })
}

# --- 10. Отчёт для мастера одной кнопкой ---
function Start-MasterReport {
    $script:dtChecks.Rows.Clear()
    $script:UI.SimpleResults.Visibility = 'Visible'
    $script:UI.P_Simple.ScrollToTop()
    Reset-Score
    [void](Start-WorkJob -Title 'Отчёт для мастера' -Steps @( (S-Fn 'Invoke-QuickDiag'), (S-Fn 'Invoke-MasterReport' @($script:AppVersion)) ) -OnDone {
        param($t, $x)
        [void](Update-Score)
        $p = @(Get-JobData 'REPORT')
        if ($p.Count -gt 0) { $p = @(, $p[0].Split('|')) }
        if ($p.Count -gt 0 -and (Test-Path -LiteralPath $p[0][1])) {
            try { Start-Process -FilePath $p[0][1] } catch {}
            Show-Msg ('Отчёт сохранён на Рабочем столе и открыт в браузере:' + "`r`n" + $p[0][1] + "`r`n`r`n" + 'Отправьте этот файл мастеру. Нужен PDF? В браузере нажмите Ctrl+P и выберите принтер «Сохранить как PDF».')
        }
    })
}

# --- 11. Сведения о компьютере ---
function Start-HardwareInfo {
    [void](Start-WorkJob -Title 'Сведения о компьютере' -Steps @( (S-Fn 'Invoke-HardwareInfo') ) -ActionId 'hardware-info' -OnDone {
        param($t, $x)
        $script:UI.ExpLog.IsExpanded = $true
        $w = @(Get-JobData 'WARRANTY')
        if ($w.Count -gt 0) { $w = @(, $w[0].Split('|')) }
        if ($w.Count -gt 0 -and $w[0][1]) {
            try { [System.Windows.Clipboard]::SetText([string]$w[0][2]) } catch {}
            Append-Log ('Серийный номер ' + $w[0][2] + ' скопирован. Проверить гарантию: ' + $w[0][1])
        }
    })
}

# --- 8. Проверка раз в неделю с уведомлением ---
$script:AutoTaskName = 'Supernova weekly check'
function Switch-AutoCheck {
    $t = $null
    try { $t = Get-ScheduledTask -TaskName $script:AutoTaskName -ErrorAction Stop } catch {}
    if ($t) {
        try { Unregister-ScheduledTask -TaskName $script:AutoTaskName -Confirm:$false -ErrorAction Stop; Show-Verdict 'info' 'Проверка раз в неделю выключена. Нажмите плитку ещё раз, чтобы включить.' '' }
        catch { Show-Verdict 'warn' ('Не удалось выключить: ' + $_.Exception.Message) '' }
        return
    }
    try {
        if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) {
            $act = New-ScheduledTaskAction -Execute $script:ExePath -Argument '--check'
        } else {
            $act = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -ScheduledCheck')
        }
        $trg = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday -At '12:00'
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
        [void](Register-ScheduledTask -TaskName $script:AutoTaskName -Action $act -Trigger $trg -Settings $set -Description 'Supernova: еженедельная проверка компьютера с уведомлением' -Force -ErrorAction Stop)
        Show-Verdict 'ok' 'Проверка раз в неделю включена: по понедельникам в 12:00 придёт уведомление с оценкой. Нажмите плитку ещё раз, чтобы выключить.' ''
    } catch { Show-Msg ('Не удалось включить: ' + $_.Exception.Message) '' 'Warning' }
}

# --- 9. Проверка обновлений Supernova ---
function Start-UpdateCheck {
    if (-not $script:UpdateUrl) {
        Show-Msg ('У вас Supernova ' + $script:AppVersion + '.' + "`r`n`r`n" + 'Автоматическая проверка обновлений заработает, когда у программы появится страница для скачивания (например, на GitHub). Тогда эта кнопка будет сама сообщать о новой версии.')
        return
    }
    [void](Start-WorkJob -Title 'Проверка обновлений Supernova' -Steps @( (S-Fn 'Invoke-UpdateCheck' @($script:UpdateUrl, $script:AppVersion)) ) -OnDone {
        param($t, $x)
        $u = @(Get-JobData 'UPDATE')
        if ($u.Count -gt 0) { $u = @(, $u[0].Split('|')) }
        if ($u.Count -gt 0) {
            $notes = ''; if ($u[0].Count -gt 3 -and $u[0][3]) { $notes = "`r`n`r`nЧто нового: " + $u[0][3] }
            # Обновление ставит сам Supernova.exe при запуске (с проверкой подписи): просто перезапускаем программу.
            if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) {
                $r = (Show-SwDialog $script:Window ('Вышла новая версия Supernova ' + $u[0][1] + ' (у вас ' + $script:AppVersion + ').' + $notes + "`r`n`r`nПерезапустить Supernova и обновить сейчас?") $script:AppTitle 'YesNo' 'Question')
                if ($r -eq 'Yes') { try { Start-Process -FilePath $script:ExePath -ArgumentList '--update-now'; $script:Window.Close() } catch {} }
            } else {
                $r = (Show-SwDialog $script:Window ('Вышла новая версия Supernova ' + $u[0][1] + ' (у вас ' + $script:AppVersion + ').' + $notes + "`r`n`r`nОткрыть страницу скачивания?") $script:AppTitle 'YesNo' 'Question')
                if ($r -eq 'Yes' -and $u[0][2]) { try { Start-Process -FilePath $u[0][2] } catch {} }
            }
        }
    })
}

$script:UI.BtnSimpleStartup.Add_Click({ try { Show-StartupManager } catch { Show-Msg ('Не удалось открыть автозагрузку: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnSimpleClean.Add_Click({ Start-CleanScan })
$script:UI.BtnSimpleMonitor.Add_Click({ try { Show-Monitor } catch { Show-Msg ('Не удалось открыть монитор: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnSimpleSecurity.Add_Click({ Start-Security })
$script:UI.BtnSimpleHardware.Add_Click({ Start-HardwareInfo })
$script:UI.BtnSimpleDrivers.Add_Click({ Invoke-FixAction 'drivers-backup' })
$script:UI.BtnSimpleAutoCheck.Add_Click({ Switch-AutoCheck })
$script:UI.BtnSimpleUpdate.Add_Click({ Start-UpdateCheck })

# Плитки «Что-то не работает?» и дополнительные мастера на «Главной»: id мастера лежит в Tag кнопки.
$script:WizTileClick = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    $btn = $e.OriginalSource
    if ($btn -isnot [System.Windows.Controls.Button]) { return }
    $wid = [string]$btn.Tag
    if ($wid -and $wid.StartsWith('wiz-')) { Start-Wizard $wid }
}
$script:UI.SimpleWizPanel.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:WizTileClick)
# Простой режим: одна плитка «Что-то не работает» открывает список мастеров и перезагрузку.
function Show-ProblemDialog {
    $win = New-DarkWindow 'что случилось?' 560 640
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb (T 'Что-то не работает') 18 '#3DDC84' $true))
    $h = New-Tb (T 'Выберите, что случилось. Supernova выполнит все исправления подряд и в конце покажет, стало ли лучше.') 13 '#8C9A93'; $h.Margin = '0,6,0,12'; [void]$sp.Children.Add($h)
    $items = @($script:Wizards | ForEach-Object { ,@($_.Id, $_.Title) }) + ,@('reboot', 'Просто перезагрузить компьютер')
    foreach ($it in $items) {
        $b = New-DlgButton (T $it[1]); $b.Margin = '0,0,0,8'; $b.HorizontalAlignment = 'Stretch'; $b.HorizontalContentAlignment = 'Left'; $b.Tag = $it[0]
        $b.Add_Click({
            $id = [string]$this.Tag; $win.Close()
            if ($id -eq 'reboot') { Invoke-FixAction 'reboot-now' } else { Start-Wizard $id }
        })
        [void]$sp.Children.Add($b)
    }
    $sv.Content = $sp; Set-WebBackground $win $sv
    [void]$win.ShowDialog()
}
$script:UI.BtnSimpleProblem.Add_Click({ try { Show-ProblemDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.HomeWizPanel.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:WizTileClick)

# ------------------------------------------------------------------------------------
#  Стресс-тест (режим Pro): процессор, оперативная память, видеокарта, диск
# ------------------------------------------------------------------------------------
$script:StressCs = @'
using System;
using System.IO;
using System.Threading;
using System.Diagnostics;
using System.Collections.Generic;
public static class SwStress {
    public static volatile bool Stop;
    public static long[] CpuOps = new long[512];
    public static long RamPasses, RamErrors, RamBytes;
    public static volatile string RamStatus = "";
    public static double DiskWriteMBs, DiskReadMBs;
    public static long DiskErrors, DiskPasses;
    public static volatile string DiskStatus = "";
    public static void Reset() {
        Stop = false; CpuOps = new long[512]; RamPasses = 0; RamErrors = 0; RamBytes = 0; RamStatus = "";
        DiskWriteMBs = 0; DiskReadMBs = 0; DiskErrors = 0; DiskPasses = 0; DiskStatus = "";
    }
    public static long CpuTotal() { long s = 0; long[] a = CpuOps; for (int i = 0; i < a.Length; i++) s += Interlocked.Read(ref a[i]); return s; }
    public static void StartCpu(int n) {
        for (int i = 0; i < n && i < 512; i++) {
            int idx = i;
            Thread t = new Thread(() => CpuLoop(idx)); t.IsBackground = true; t.Priority = ThreadPriority.BelowNormal; t.Start();
        }
    }
    static void CpuLoop(int idx) {
        double x = 1.0; long k = 1;
        while (!Stop) {
            for (int i = 1; i < 100000; i++) { x = Math.Sqrt(x * 1.0000001 + i) * Math.Sin(i * 0.001) + (double)((i ^ k) & 7); k = k * 6364136223846793005L + 1442695040888963407L; }
            Interlocked.Increment(ref CpuOps[idx]);
        }
        if (x == 42.4242) Console.Write("");
    }
    public static void StartRam(long bytes) { Thread t = new Thread(() => RamLoop(bytes)); t.IsBackground = true; t.Start(); }
    static void RamLoop(long bytes) {
        const int CH = 64 * 1024 * 1024;
        long n = Math.Max(1, bytes / CH);
        List<long[]> list = new List<long[]>();
        RamStatus = "выделение памяти";
        try { for (long i = 0; i < n && !Stop; i++) { list.Add(new long[CH / 8]); Interlocked.Add(ref RamBytes, CH); } } catch (OutOfMemoryException) { }
        RamStatus = "запись и проверка";
        ulong pat = 0;
        while (!Stop) {
            pat++;
            long v = (long)(pat * 0x9E3779B97F4A7C15UL);
            foreach (long[] a in list) { if (Stop) break; for (int j = 0; j < a.Length; j++) a[j] = v ^ j; }
            foreach (long[] a in list) { if (Stop) break; for (int j = 0; j < a.Length; j++) if (a[j] != (v ^ j)) Interlocked.Increment(ref RamErrors); }
            if (!Stop) Interlocked.Increment(ref RamPasses);
        }
        list.Clear(); list = null; GC.Collect();
        RamStatus = "остановлено";
    }
    static void Fill(byte[] buf, long blk) { for (int i = 0; i < buf.Length; i++) buf[i] = (byte)(i * 31 + blk * 7 + (i >> 9)); }
    public static void StartDisk(string dir, long sizeMB) { Thread t = new Thread(() => DiskLoop(dir, sizeMB)); t.IsBackground = true; t.Start(); }
    static void DiskLoop(string dir, long sizeMB) {
        string path = Path.Combine(dir, "syswell_stress.tmp");
        byte[] buf = new byte[4 * 1024 * 1024]; byte[] chk = new byte[buf.Length]; byte[] rb = new byte[buf.Length];
        long blocks = Math.Max(1, sizeMB / 4);
        try {
            while (!Stop) {
                DiskStatus = "запись";
                Stopwatch sw = Stopwatch.StartNew(); long done = 0;
                using (FileStream fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20, FileOptions.WriteThrough)) {
                    for (long b = 0; b < blocks && !Stop; b++) { Fill(buf, b); fs.Write(buf, 0, buf.Length); done += buf.Length; DiskWriteMBs = done / 1048576.0 / Math.Max(0.001, sw.Elapsed.TotalSeconds); }
                    fs.Flush(true);
                }
                if (Stop) break;
                DiskStatus = "чтение и сверка";
                sw.Restart(); done = 0;
                using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None, 1 << 20, FileOptions.SequentialScan)) {
                    for (long b = 0; b < blocks && !Stop; b++) {
                        int got = 0; while (got < rb.Length) { int r = fs.Read(rb, got, rb.Length - got); if (r <= 0) break; got += r; }
                        Fill(chk, b);
                        for (int i = 0; i < got; i++) if (rb[i] != chk[i]) { Interlocked.Increment(ref DiskErrors); break; }
                        done += got; DiskReadMBs = done / 1048576.0 / Math.Max(0.001, sw.Elapsed.TotalSeconds);
                    }
                }
                if (!Stop) Interlocked.Increment(ref DiskPasses);
            }
        } catch (Exception ex) { DiskStatus = "ошибка: " + ex.Message; Interlocked.Increment(ref DiskErrors); }
        finally { try { File.Delete(path); } catch { } }
        if (!DiskStatus.StartsWith("ошибка")) DiskStatus = "остановлено";
    }
}
'@
function Initialize-StressKit {
    if (-not ('SwStress' -as [type])) { Add-Type -TypeDefinition $script:StressCs -Language CSharp -ErrorAction Stop }
}
function Start-GpuLoad {
    $w = New-Object System.Windows.Window
    $w.Title = 'Supernova: нагрузка на видеокарту (закроется сама в конце теста)'
    $w.Width = 1000; $w.Height = 640; $w.Background = Br '#000000'
    $w.WindowStartupLocation = 'CenterScreen'
    try { $w.Icon = $script:Window.Icon } catch {}
    $cv = New-Object System.Windows.Controls.Canvas
    $cv.ClipToBounds = $true
    $rnd = New-Object System.Random
    $colors = @('#3DDC84', '#1FBF68', '#4BE38A', '#0EA5E9', '#A3E635', '#22D3EE', '#F5A524')
    for ($i = 0; $i -lt 140; $i++) {
        $el = New-Object System.Windows.Shapes.Ellipse
        $sz = $rnd.Next(90, 300); $el.Width = $sz; $el.Height = $sz
        $g = New-Object System.Windows.Media.RadialGradientBrush
        $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString($colors[$rnd.Next($colors.Count)])), 0))
        $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Colors]::Transparent), 1))
        $el.Fill = $g; $el.Opacity = 0.55
        $bl = New-Object System.Windows.Media.Effects.BlurEffect
        $bl.Radius = $rnd.Next(20, 60); $bl.RenderingBias = 'Quality'
        $el.Effect = $bl
        $tg = New-Object System.Windows.Media.TransformGroup
        $rt = New-Object System.Windows.Media.RotateTransform; $tt = New-Object System.Windows.Media.TranslateTransform
        [void]$tg.Children.Add($rt); [void]$tg.Children.Add($tt)
        $el.RenderTransform = $tg; $el.RenderTransformOrigin = '0.5,0.5'
        [System.Windows.Controls.Canvas]::SetLeft($el, $rnd.Next(-100, 900)); [System.Windows.Controls.Canvas]::SetTop($el, $rnd.Next(-100, 550))
        [void]$cv.Children.Add($el)
        foreach ($prop in @(@($tt, [System.Windows.Media.TranslateTransform]::XProperty, 500), @($tt, [System.Windows.Media.TranslateTransform]::YProperty, 350), @($rt, [System.Windows.Media.RotateTransform]::AngleProperty, 360))) {
            $an = New-Object System.Windows.Media.Animation.DoubleAnimation
            $an.From = - $prop[2] * $rnd.NextDouble(); $an.To = $prop[2] * $rnd.NextDouble()
            $an.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($rnd.Next(900, 3200)))
            $an.AutoReverse = $true; $an.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $prop[0].BeginAnimation($prop[1], $an)
        }
    }
    $w.Content = $cv
    $script:GpuFrames = 0
    $script:GpuRender = [System.EventHandler] { $script:GpuFrames++ }
    [System.Windows.Media.CompositionTarget]::add_Rendering($script:GpuRender)
    $w.Add_Closed({ try { [System.Windows.Media.CompositionTarget]::remove_Rendering($script:GpuRender) } catch {}; $script:GpuWin = $null })
    $script:GpuWin = $w
    $w.Show()
}
function Stop-StressAll([string]$reason) {
    $st = $script:Stress
    if ($null -eq $st -or -not $st.Running) { return }
    $st.Running = $false
    try { [SwStress]::Stop = $true } catch {}
    if ($script:GpuWin) { try { $script:GpuWin.Close() } catch {} }
    $st.Btn.Content = 'Начать тест'
    $el = ((Get-Date) - $st.Start).TotalSeconds
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('Тест длился ' + [math]::Round($el / 60, 1) + ' мин. ' + $reason)
    $verdict = 'ok'
    if ($st.Cpu) {
        $ops = [SwStress]::CpuTotal()
        $lines.Add('Процессор: нагрузка на все ' + [Environment]::ProcessorCount + ' потоков, средняя загрузка ' + [math]::Round($st.CpuSum / [math]::Max(1, $st.Samples)) + ' %, производительность ' + [math]::Round($ops / [math]::Max(1, $el), 1) + ' блоков/с (сравнивайте с прошлыми запусками на этом же ПК).')
    }
    if ($null -ne $st.MaxTemp) {
        $lines.Add('Максимальная температура: ' + [math]::Round($st.MaxTemp) + ' °C.')
        if ($st.MaxTemp -ge 90) { $verdict = 'warn'; $lines.Add('  Температура очень высокая: почистите компьютер от пыли и проверьте вентиляторы, замените термопасту.') }
    } else { $lines.Add('Температура: датчик недоступен в Windows (для точной температуры используйте HWiNFO или Core Temp из каталога программ).') }
    if ($st.Ram) {
        $lines.Add('Память: проверено ' + [math]::Round([SwStress]::RamBytes / 1GB, 1) + ' ГБ, проходов ' + [SwStress]::RamPasses + ', ошибок ' + [SwStress]::RamErrors + '.')
        if ([SwStress]::RamErrors -gt 0) { $verdict = 'bad'; $lines.Add('  НАЙДЕНЫ ОШИБКИ ПАМЯТИ: вероятно, неисправна планка ОЗУ или нестабилен разгон. Запустите «Проверить оперативную память» (средство Windows) и отключите разгон (XMP) в BIOS.') }
    }
    if ($st.Disk) {
        $lines.Add('Диск ' + $st.DiskDir + ': запись ' + [math]::Round([SwStress]::DiskWriteMBs) + ' МБ/с, чтение ' + [math]::Round([SwStress]::DiskReadMBs) + ' МБ/с, проходов ' + [SwStress]::DiskPasses + ', ошибок ' + [SwStress]::DiskErrors + '. ' + [SwStress]::DiskStatus)
        if ([SwStress]::DiskErrors -gt 0) { $verdict = 'bad'; $lines.Add('  НАЙДЕНЫ ОШИБКИ ДИСКА: сохраните важные данные и проверьте диск (вкладка «Диски», SMART).') }
        $lines.Add('  Чтение может быть быстрее реального: Windows держит недавно записанные данные в памяти.')
    }
    if ($st.Gpu) {
        $fps = [math]::Round($st.FpsSum / [math]::Max(1, $st.FpsN))
        $lines.Add('Видеокарта: средняя частота кадров ' + $fps + ' FPS, минимальная ' + $st.FpsMin + ' FPS. Если изображение мигало, появлялись артефакты или компьютер перезагрузился, видеокарта или блок питания неисправны.')
    }
    if ($verdict -eq 'ok') { $lines.Add('Итог: ошибок не найдено, система стабильна под нагрузкой.') }
    elseif ($verdict -eq 'warn') { $lines.Add('Итог: ошибок нет, но есть замечания (см. выше).') }
    else { $lines.Add('Итог: найдены ошибки (см. выше).') }
    $st.Result.Text = ($lines -join "`r`n")
    $st.Result.Foreground = Br $(switch ($verdict) { 'ok' { '#3DDC84' } 'warn' { '#F5A524' } default { '#F87171' } })
    foreach ($l in $lines) { Append-Log ('[Стресс-тест] ' + $l) }
}
function Update-Stress {
    $st = $script:Stress
    if ($null -eq $st) { return }
    $h = $st.H
    if ($h.Ok) {
        Set-MonBar $st.RowCpu $h.Cpu ([string]$h.Cpu + ' %') 101 101
        Set-MonBar $st.RowRam $h.Ram ([string]$h.Ram + ' %  (' + $h.RamText + ')') 85 95
        if ($null -ne $h.Temp) { Set-MonBar $st.RowTemp $h.Temp ([string][math]::Round($h.Temp) + ' °C') 80 90 } else { Set-MonBar $st.RowTemp $null 'нет датчика' 0 0 }
    }
    if (-not $st.Running) { return }
    $el = ((Get-Date) - $st.Start).TotalSeconds
    $st.Samples++; $st.CpuSum += [double]$h.Cpu
    if ($null -ne $h.Temp) { if ($null -eq $st.MaxTemp -or $h.Temp -gt $st.MaxTemp) { $st.MaxTemp = $h.Temp } }
    $info = @()
    if ($st.Ram) { $info += ('память: ' + [math]::Round([SwStress]::RamBytes / 1GB, 1) + ' ГБ, ' + [SwStress]::RamStatus + ', проходов ' + [SwStress]::RamPasses + ', ошибок ' + [SwStress]::RamErrors) }
    if ($st.Disk) { $info += ('диск: ' + [SwStress]::DiskStatus + ', запись ' + [math]::Round([SwStress]::DiskWriteMBs) + ' МБ/с, чтение ' + [math]::Round([SwStress]::DiskReadMBs) + ' МБ/с, ошибок ' + [SwStress]::DiskErrors) }
    if ($st.Gpu -and $script:GpuWin) {
        $fps = $script:GpuFrames - $st.LastFrames; $st.LastFrames = $script:GpuFrames
        if ($el -gt 3) { $st.FpsSum += $fps; $st.FpsN++; if ($fps -lt $st.FpsMin) { $st.FpsMin = $fps } }
        $info += ('видеокарта: ' + $fps + ' FPS')
    }
    $left = [math]::Max(0, $st.Duration - $el)
    $st.Status.Text = 'Идёт тест: осталось ' + [int][math]::Floor($left / 60) + ':' + ('{0:D2}' -f [int]($left % 60)) + "`r`n" + ($info -join "`r`n")
    if ($null -ne $h.Temp -and $h.Temp -ge 95) { Stop-StressAll 'Тест остановлен досрочно: перегрев (95 °C и выше).'; return }
    if ([SwStress]::RamErrors -gt 0 -or [SwStress]::DiskErrors -gt 0) { Stop-StressAll 'Тест остановлен: найдены ошибки.'; return }
    if ($st.Gpu -and -not $script:GpuWin -and $el -gt 3) { Stop-StressAll 'Окно нагрузки видеокарты было закрыто.'; return }
    if ($el -ge $st.Duration) { Stop-StressAll 'Тест завершён по времени.' }
}
function Start-StressFromDialog {
    $st = $script:Stress
    if ($st.Running) { Stop-StressAll 'Остановлен вручную.'; return }
    $st.Cpu = [bool]$st.CbCpu.IsChecked; $st.Ram = [bool]$st.CbRam.IsChecked; $st.Gpu = [bool]$st.CbGpu.IsChecked; $st.Disk = [bool]$st.CbDisk.IsChecked
    if (-not ($st.Cpu -or $st.Ram -or $st.Gpu -or $st.Disk)) { [void](Show-SwDialog $st.Win 'Отметьте хотя бы один тест.' $script:AppTitle 'OK' 'Information'); return }
    $mins = @(1, 5, 10, 15, 30)[$st.CmbTime.SelectedIndex]
    $st.DiskDir = [string]$st.CmbDisk.SelectedItem
    $msg = 'Компьютер будет работать на пределе ' + $mins + ' мин. Закройте важные программы и сохраните документы. Ноутбук подключите к зарядке.' + "`r`n`r`n" + 'Тест остановится сам при перегреве (95 °C) или при найденных ошибках. Начать?'
    try { Initialize-StressKit } catch { [void](Show-SwDialog $st.Win ('Не удалось подготовить тест: ' + $_.Exception.Message) $script:AppTitle 'OK' 'Warning'); return }
    [SwStress]::Reset()
    $st.Start = Get-Date; $st.Duration = $mins * 60; $st.Running = $true
    $st.Samples = 0; $st.CpuSum = 0.0; $st.MaxTemp = $null; $st.FpsSum = 0; $st.FpsN = 0; $st.FpsMin = 100000; $st.LastFrames = 0
    $st.Result.Text = ''
    if ($st.Cpu) { [SwStress]::StartCpu([Environment]::ProcessorCount) }
    if ($st.Ram) {
        $free = 0
        try { $free = [double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB } catch {}
        $bytes = [int64]([math]::Max(256MB, $free * 0.7))
        [SwStress]::StartRam($bytes)
    }
    if ($st.Disk) {
        $dir = $st.DiskDir
        if ($dir -eq ($env:SystemDrive + '\')) { $dir = $env:TEMP }
        [SwStress]::StartDisk($dir, 2048)
    }
    if ($st.Gpu) { Start-GpuLoad; try { $st.Win.Activate() | Out-Null } catch {} }
    $st.Btn.Content = 'Остановить тест'
    $what = @(); if ($st.Cpu) { $what += 'процессор' }; if ($st.Ram) { $what += 'память' }; if ($st.Gpu) { $what += 'видеокарта' }; if ($st.Disk) { $what += 'диск' }
    Append-Log ('[Стресс-тест] Начат на ' + $mins + ' мин: ' + ($what -join ', '))
}
function Show-StressTest {
    $win = New-DarkWindow 'стресс-тест' 780 760
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = '22'
    [void]$sp.Children.Add((New-Tb 'Стресс-тест компьютера' 20 '#E6EFEA' $true))
    $sub = New-Tb 'Нагружает железо на полную, чтобы найти перегрев, ошибки памяти и диска, нестабильность видеокарты и блока питания. Используйте после сборки или ремонта ПК, при случайных зависаниях и синих экранах.' 13 '#8C9A93'
    $sub.Margin = '0,4,0,14'
    [void]$sp.Children.Add($sub)
    $st = @{ Win = $win; Running = $false }
    function New-StressCb([string]$t, [bool]$on) { $c = New-Object System.Windows.Controls.CheckBox; $c.Content = $t; $c.IsChecked = $on; $c.Margin = '0,0,0,8'; return $c }
    $st.CbCpu = New-StressCb ('Процессор: все ' + [Environment]::ProcessorCount + ' потоков на 100 %') $true
    $st.CbRam = New-StressCb 'Оперативная память: запись и проверка около 70 % свободной памяти' $true
    $st.CbGpu = New-StressCb 'Видеокарта: окно с тяжёлой анимацией (простая нагрузка, для серьёзного теста есть FurMark и OCCT в каталоге)' $false
    $st.CbDisk = New-StressCb 'Диск: запись и проверка файла 2 ГБ по кругу (файл удаляется после теста)' $false
    foreach ($c in $st.CbCpu, $st.CbRam, $st.CbGpu, $st.CbDisk) { [void]$sp.Children.Add($c) }
    $row = New-Object System.Windows.Controls.WrapPanel
    $row.Margin = '0,4,0,14'
    $l1 = New-Tb 'Длительность:' 13 '#8C9A93'; $l1.VerticalAlignment = 'Center'; $l1.Margin = '0,0,8,0'
    [void]$row.Children.Add($l1)
    $st.CmbTime = New-Object System.Windows.Controls.ComboBox
    foreach ($t in '1 минута (быстрая проверка)', '5 минут', '10 минут (рекомендуется)', '15 минут', '30 минут') { [void]$st.CmbTime.Items.Add($t) }
    $st.CmbTime.SelectedIndex = 2; $st.CmbTime.Width = 230
    [void]$row.Children.Add($st.CmbTime)
    $l2 = New-Tb 'Диск для теста:' 13 '#8C9A93'; $l2.VerticalAlignment = 'Center'; $l2.Margin = '20,0,8,0'
    [void]$row.Children.Add($l2)
    $st.CmbDisk = New-Object System.Windows.Controls.ComboBox
    foreach ($dr in [System.IO.DriveInfo]::GetDrives()) { if ($dr.DriveType -eq 'Fixed' -and $dr.IsReady -and $dr.AvailableFreeSpace -gt 4GB) { [void]$st.CmbDisk.Items.Add($dr.RootDirectory.FullName) } }
    if ($st.CmbDisk.Items.Count -eq 0) { [void]$st.CmbDisk.Items.Add($env:SystemDrive + '\') }
    $st.CmbDisk.SelectedIndex = 0; $st.CmbDisk.Width = 80
    [void]$row.Children.Add($st.CmbDisk)
    [void]$sp.Children.Add($row)
    $st.Btn = New-DlgButton 'Начать тест' 'BtnGreen'
    $st.Btn.Margin = '0,0,0,16'; $st.Btn.HorizontalAlignment = 'Left'; $st.Btn.Padding = '24,10'
    $st.Btn.Add_Click({ Start-StressFromDialog })
    [void]$sp.Children.Add($st.Btn)
    $st.RowCpu = New-MonRow $sp 'Процессор'
    $st.RowRam = New-MonRow $sp 'Память'
    $st.RowTemp = New-MonRow $sp 'Температура'
    $st.Status = New-Tb 'Отметьте тесты и нажмите «Начать тест».' 13 '#C9D4CE'
    $st.Status.Margin = '0,0,0,10'
    [void]$sp.Children.Add($st.Status)
    $st.Result = New-Tb '' 13 '#3DDC84' $true
    [void]$sp.Children.Add($st.Result)
    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Content = $sp
    $win.Content = $sv
    $h = [hashtable]::Synchronized(@{ Stop = $false; Ok = $false })
    $st.H = $h
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:MonCode).AddArgument($h)
    $st.PS = $ps; $st.RS = $rs; $st.Handle = $ps.BeginInvoke()
    $tm = New-Object System.Windows.Threading.DispatcherTimer
    $tm.Interval = [TimeSpan]::FromMilliseconds(1000)
    $tm.Add_Tick({ try { Update-Stress } catch { Append-Log ('Стресс-тест: ' + $_.Exception.Message) } })
    $st.Timer = $tm
    $script:Stress = $st
    $win.Add_Closing({
        param($s, $e)
        if ($script:Stress -and $script:Stress.Running) { Stop-StressAll 'Окно теста закрыто.' }
    })
    $win.Add_Closed({
        $x = $script:Stress
        if ($null -eq $x) { return }
        $script:Stress = $null
        try { $x.Timer.Stop() } catch {}
        $x.H.Stop = $true
        try { [void]$x.PS.EndInvoke($x.Handle) } catch {}
        try { $x.PS.Dispose(); $x.RS.Close(); $x.RS.Dispose() } catch {}
    })
    $tm.Start()
    [void]$win.ShowDialog()
}
$script:UI.BtnNetMode.Add_Click({ Set-NavTo 'Net' })

# ------------------------------------------------------------------------------------
#  Редактор реестра: просмотр веток и значений, изменение с резервной копией.
#  Перед каждым изменением ветка сохраняется (reg export) в %LOCALAPPDATA%\Supernova\reg-backup,
#  кнопка «Отменить последнее» возвращает её (reg import). HKLM меняется только с правами администратора.
# ------------------------------------------------------------------------------------
$script:RegFav = @(
    @('Автозагрузка (пользователь)', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'),
    @('Автозагрузка (все)', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'),
    @('Установленные программы', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'),
    @('Вход в систему (Winlogon)', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'),
    @('Запреты (Policies, пользователь)', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies'),
    @('Запреты (Policies, все)', 'HKLM:\SOFTWARE\Policies'),
    @('Службы', 'HKLM:\SYSTEM\CurrentControlSet\Services'),
    @('Сведения о Windows', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion')
)
$script:Reg = @{ Win = $null; Path = ''; LastBackup = $null }
function ConvertTo-RegExePath([string]$p) { return ($p -replace '^HKLM:\\', 'HKEY_LOCAL_MACHINE\' -replace '^HKCU:\\', 'HKEY_CURRENT_USER\' -replace '^HKCR:\\', 'HKEY_CLASSES_ROOT\' -replace '^HKU:\\', 'HKEY_USERS\') }
function ConvertFrom-RegInput([string]$p) {
    $p = $p.Trim().Trim('"').TrimEnd('\')
    $p = $p -replace '^(Компьютер|Computer)\\', ''
    $p = $p -replace '^(HKEY_LOCAL_MACHINE|HKLM)(\\|:\\|:|$)', 'HKLM:\' -replace '^(HKEY_CURRENT_USER|HKCU)(\\|:\\|:|$)', 'HKCU:\' -replace '^(HKEY_CLASSES_ROOT|HKCR)(\\|:\\|:|$)', 'HKCR:\' -replace '^(HKEY_USERS|HKU)(\\|:\\|:|$)', 'HKU:\'
    return $p.TrimEnd('\')
}
function Initialize-RegDrives {
    foreach ($d in @(@('HKCR', 'HKEY_CLASSES_ROOT'), @('HKU', 'HKEY_USERS'))) {
        if (-not (Get-PSDrive -Name $d[0] -ErrorAction SilentlyContinue)) { try { [void](New-PSDrive -Name $d[0] -PSProvider Registry -Root $d[1] -Scope Script) } catch {} }
    }
}
function Show-RegKey([string]$path) {
    $r = $script:Reg
    $path = ConvertFrom-RegInput $path
    if (-not $path) { return }
    if (-not (Test-Path -LiteralPath $path)) { $r.St.Text = (T 'Ветка не найдена:') + ' ' + $path; return }
    $r.Path = $path; $r.TbPath.Text = $path
    $r.LbKeys.Items.Clear()
    try { foreach ($k in @(Get-ChildItem -LiteralPath $path -ErrorAction Stop | Sort-Object PSChildName)) { [void]$r.LbKeys.Items.Add($k.PSChildName) } } catch { $r.St.Text = (T 'Нет доступа к подразделам:') + ' ' + $_.Exception.Message }
    $r.Dt.Rows.Clear()
    try {
        $key = Get-Item -LiteralPath $path -ErrorAction Stop
        foreach ($n in @($key.GetValueNames() | Sort-Object)) {
            $row = $r.Dt.NewRow()
            $row['Name'] = $(if ($n) { $n } else { '(По умолчанию)' }); $row['Raw'] = $n
            try { $row['Type'] = [string]$key.GetValueKind($n) } catch { $row['Type'] = '?' }
            $v = $key.GetValue($n, $null, 'DoNotExpandEnvironmentNames')
            if ($v -is [byte[]]) { $s = (($v | Select-Object -First 64 | ForEach-Object { $_.ToString('x2') }) -join ' '); if ($v.Count -gt 64) { $s += ' ...' } }
            elseif ($v -is [array]) { $s = ($v -join ' | ') }
            else { $s = [string]$v }
            if ($s.Length -gt 400) { $s = $s.Substring(0, 400) + '...' }
            $row['Data'] = $s
            [void]$r.Dt.Rows.Add($row)
        }
        $r.St.Text = (T 'Подразделов:') + ' ' + $r.LbKeys.Items.Count + ', ' + (T 'значений:') + ' ' + $r.Dt.Rows.Count + $(if ($path -like 'HKLM:*' -and -not $script:IsAdmin) { '. ' + (T 'Изменять HKLM можно только с правами администратора (режим Pro).') } else { '' })
    } catch { $r.St.Text = (T 'Ошибка чтения:') + ' ' + $_.Exception.Message }
}
# Резервная копия ветки перед изменением. Возвращает путь к .reg или $null.
function Backup-RegKey([string]$path) {
    $dir = Join-Path $env:SUPERNOVA_ROOT 'Supernova\reg-backup'
    [void](New-Item -ItemType Directory -Path $dir -Force)
    $safe = ($path -replace '[\\/:*?"<>|]', '_') -replace '_+', '_'
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0, 80) }
    $file = Join-Path $dir ((Get-Date).ToString('yyyyMMdd-HHmmss') + '_' + $safe + '.reg')
    $p = Start-Process -FilePath 'reg.exe' -ArgumentList @('export', ('"' + (ConvertTo-RegExePath $path) + '"'), ('"' + $file + '"'), '/y') -WindowStyle Hidden -Wait -PassThru
    if ($p.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $file)) { return $null }
    $script:Reg.LastBackup = $file
    return $file
}
function Invoke-RegChange([string]$what, [scriptblock]$change) {
    $r = $script:Reg
    if ($r.Path -like 'HKLM:*' -and -not $script:IsAdmin) { Show-Msg (T 'Изменять HKLM можно только с правами администратора (режим Pro).') '' 'Warning'; return }
    $bk = Backup-RegKey $r.Path
    if (-not $bk) { Show-Msg (T 'Не удалось сохранить резервную копию ветки, изменение отменено.') '' 'Warning'; return }
    try { & $change; Append-Log ('Реестр: ' + $what + ' (' + $r.Path + '). Копия: ' + $bk); $r.St.Text = (T 'Готово. Резервная копия:') + ' ' + $bk }
    catch { Show-Msg ((T 'Не удалось изменить:') + ' ' + $_.Exception.Message) '' 'Warning' }
    Show-RegKey $r.Path
}
function Read-RegInput([string]$title, [string]$label, [string]$value) {
    $w = New-DarkWindow $title 520 220
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '18'
    [void]$sp.Children.Add((New-Tb $label 13 '#A9B8B0'))
    $tb = New-Object System.Windows.Controls.TextBox; $tb.Text = $value; $tb.Margin = '0,8,0,14'; $tb.Padding = '6'
    [void]$sp.Children.Add($tb)
    $ok = New-DlgButton (T 'Сохранить') 'BtnGreen'; $ok.HorizontalAlignment = 'Right'; $ok.IsDefault = $true; $ok.Margin = '0'
    [void]$sp.Children.Add($ok)
    $w.Content = $sp; $w.Tag = @{ Ok = $false }
    $ok.Add_Click({ param($s, $e) $ww = [System.Windows.Window]::GetWindow($s); $ww.Tag.Ok = $true; $ww.Close() })
    $w.Add_ContentRendered({ param($s, $e) try { $s.Content.Children[1].Focus(); $s.Content.Children[1].SelectAll() } catch {} })
    [void]$w.ShowDialog()
    if ($w.Tag.Ok) { return $tb.Text }
    return $null
}
function Show-RegEditor {
    Initialize-RegDrives
    $win = New-DarkWindow (T 'Редактор реестра') 980 640
    $r = $script:Reg; $r.Win = $win
    $root = New-Object System.Windows.Controls.DockPanel; $root.Margin = '14'
    $top = New-Object System.Windows.Controls.DockPanel; $top.Margin = '0,0,0,8'; [System.Windows.Controls.DockPanel]::SetDock($top, 'Top')
    $bGo = New-DlgButton (T 'Открыть') 'BtnGreen'; [System.Windows.Controls.DockPanel]::SetDock($bGo, 'Right')
    $bUp = New-DlgButton (T 'Вверх'); [System.Windows.Controls.DockPanel]::SetDock($bUp, 'Right')
    $r.TbPath = New-Object System.Windows.Controls.TextBox; $r.TbPath.Padding = '6'; $r.TbPath.FontFamily = 'Consolas'; $r.TbPath.ToolTip = (T 'Путь к ветке, например HKEY_CURRENT_USER\Software или HKLM:\SOFTWARE')
    [void]$top.Children.Add($bGo); [void]$top.Children.Add($bUp); [void]$top.Children.Add($r.TbPath)
    $fav = New-Object System.Windows.Controls.WrapPanel; $fav.Margin = '0,0,0,8'; [System.Windows.Controls.DockPanel]::SetDock($fav, 'Top')
    foreach ($f in $script:RegFav) { $b = New-DlgButton (T $f[0]); $b.Padding = '10,4'; $b.Margin = '0,0,6,6'; $b.Tag = $f[1]; $b.Add_Click({ param($s, $e) Show-RegKey ([string]$s.Tag) }); [void]$fav.Children.Add($b) }
    $bottom = New-Object System.Windows.Controls.WrapPanel; $bottom.Margin = '0,8,0,0'; [System.Windows.Controls.DockPanel]::SetDock($bottom, 'Bottom')
    $bEdit = New-DlgButton (T 'Изменить значение') 'BtnGreen'; $bNew = New-DlgButton (T 'Новое значение (строка)'); $bDw = New-DlgButton (T 'Новое значение (DWORD)')
    $bDel = New-DlgButton (T 'Удалить значение'); $bUndo = New-DlgButton (T 'Отменить последнее изменение'); $bReg = New-DlgButton (T 'Открыть в regedit'); $bBk = New-DlgButton (T 'Папка резервных копий')
    foreach ($b in $bEdit, $bNew, $bDw, $bDel, $bUndo, $bReg, $bBk) { $b.Margin = '0,0,8,6'; [void]$bottom.Children.Add($b) }
    $r.St = New-Tb '' 12 '#8C9A93'; $r.St.Margin = '0,6,0,0'; [System.Windows.Controls.DockPanel]::SetDock($r.St, 'Bottom')
    $grid = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = '280'; $c2 = New-Object System.Windows.Controls.ColumnDefinition
    [void]$grid.ColumnDefinitions.Add($c1); [void]$grid.ColumnDefinitions.Add($c2)
    $r.LbKeys = New-Object System.Windows.Controls.ListBox; $r.LbKeys.Margin = '0,0,10,0'; $r.LbKeys.Background = Br '#0F1412'; $r.LbKeys.Foreground = Br '#E6EFEA'; $r.LbKeys.BorderBrush = Br '#1E2622'
    $r.LbKeys.ToolTip = (T 'Двойной щелчок - открыть подраздел')
    $r.Dt = New-DT -Names @('Name', 'Type', 'Data', 'Raw')
    $dg = New-Object System.Windows.Controls.DataGrid; $dg.AutoGenerateColumns = $false; $dg.IsReadOnly = $true; $dg.SelectionMode = 'Single'
    try { $dg.Style = $script:Window.FindResource('DG') } catch {}
    foreach ($cd in @(@('Имя', 'Name', 200), @('Тип', 'Type', 110), @('Значение', 'Data', 0))) {
        $col = New-Object System.Windows.Controls.DataGridTextColumn; $col.Header = T $cd[0]; $col.Binding = New-Object System.Windows.Data.Binding ($cd[1])
        if ($cd[2]) { $col.Width = $cd[2] } else { $col.Width = New-Object System.Windows.Controls.DataGridLength (1, 'Star') }
        [void]$dg.Columns.Add($col)
    }
    $dg.ItemsSource = $r.Dt.DefaultView; $r.Dg = $dg
    [System.Windows.Controls.Grid]::SetColumn($dg, 1)
    [void]$grid.Children.Add($r.LbKeys); [void]$grid.Children.Add($dg)
    foreach ($el in $top, $fav, $r.St, $bottom, $grid) { [void]$root.Children.Add($el) }
    $win.Content = $root
    $bGo.IsDefault = $true
    $bGo.Add_Click({ Show-RegKey $script:Reg.TbPath.Text })
    $bUp.Add_Click({ $p = $script:Reg.Path; $i = $p.LastIndexOf('\'); if ($i -gt 5 -and $p.Substring(0, $i) -notmatch ':$') { Show-RegKey $p.Substring(0, $i) } })
    $r.LbKeys.Add_MouseDoubleClick({ $s = $script:Reg.LbKeys.SelectedItem; if ($s) { Show-RegKey ($script:Reg.Path + '\' + $s) } })
    $bEdit.Add_Click({
        $rg = $script:Reg; $row = $rg.Dg.SelectedItem; if (-not $row) { Show-Msg (T 'Выберите значение в таблице.'); return }
        $name = [string]$row['Raw']; $type = [string]$row['Type']; if (-not $name) { $name = '(default)' }
        if ($type -notin 'String', 'ExpandString', 'DWord', 'QWord') { Show-Msg ((T 'Значения типа') + ' ' + $type + ' ' + (T 'меняйте в regedit (кнопка «Открыть в regedit»).')); return }
        $nv = Read-RegInput (T 'Изменить значение') ($(if ($name) { $name } else { '(По умолчанию)' }) + ' (' + $type + ')') ([string]$row['Data'])
        if ($null -eq $nv) { return }
        if ($type -in 'DWord', 'QWord') { $num = 0L; if (-not [long]::TryParse($nv.Trim(), [ref]$num)) { Show-Msg (T 'Для DWORD/QWORD нужно число.') '' 'Warning'; return } ; $nv = $num }
        $script:RegTmp = @{ N = $name; V = $nv; T = $type }
        Invoke-RegChange ('изменено «' + $name + '»') { Set-ItemProperty -LiteralPath $script:Reg.Path -Name $script:RegTmp.N -Value $script:RegTmp.V -Type $script:RegTmp.T -ErrorAction Stop }
    })
    $newVal = {
        param([string]$kind)
        $n = Read-RegInput (T 'Новое значение') (T 'Имя нового значения:') ''
        if (-not $n) { return }
        $v = Read-RegInput (T 'Новое значение') (T 'Данные:') ''
        if ($null -eq $v) { return }
        if ($kind -eq 'DWord') { $num = 0L; if (-not [long]::TryParse($v.Trim(), [ref]$num)) { Show-Msg (T 'Для DWORD/QWORD нужно число.') '' 'Warning'; return }; $v = [int]$num }
        $script:RegTmp = @{ N = $n; V = $v; T = $kind }
        Invoke-RegChange ('создано «' + $n + '»') { New-ItemProperty -LiteralPath $script:Reg.Path -Name $script:RegTmp.N -Value $script:RegTmp.V -PropertyType $script:RegTmp.T -Force -ErrorAction Stop | Out-Null }
    }
    $script:RegNewVal = $newVal
    $bNew.Add_Click({ & $script:RegNewVal 'String' })
    $bDw.Add_Click({ & $script:RegNewVal 'DWord' })
    $bDel.Add_Click({
        $rg = $script:Reg; $row = $rg.Dg.SelectedItem; if (-not $row) { Show-Msg (T 'Выберите значение в таблице.'); return }
        $name = [string]$row['Raw']; if (-not $name) { $name = '(default)' }
        if ((Show-SwDialog $rg.Win ((T 'Удалить значение') + ' «' + [string]$row['Name'] + '»?' + "`r`n`r`n" + (T 'Перед удалением будет сохранена резервная копия ветки.')) '' 'YesNo' 'Warning') -ne 'Yes') { return }
        $script:RegTmp = @{ N = $name }
        Invoke-RegChange ('удалено «' + $name + '»') { Remove-ItemProperty -LiteralPath $script:Reg.Path -Name $script:RegTmp.N -ErrorAction Stop }
    })
    $bUndo.Add_Click({
        $bk = $script:Reg.LastBackup
        if (-not $bk -or -not (Test-Path -LiteralPath $bk)) { Show-Msg (T 'В этом окне ещё ничего не менялось.'); return }
        $p = Start-Process -FilePath 'reg.exe' -ArgumentList @('import', ('"' + $bk + '"')) -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -eq 0) { Append-Log ('Реестр: восстановлено из ' + $bk); $script:Reg.St.Text = (T 'Восстановлено из резервной копии.') } else { Show-Msg ((T 'Не удалось восстановить, код') + ' ' + $p.ExitCode) '' 'Warning' }
        Show-RegKey $script:Reg.Path
    })
    $bReg.Add_Click({
        try { Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Applets\Regedit' -Name LastKey -Value ('Компьютер\' + (ConvertTo-RegExePath $script:Reg.Path)) -ErrorAction SilentlyContinue } catch {}
        try { Start-Process regedit.exe } catch { Show-Msg ((T 'Не удалось открыть regedit:') + ' ' + $_.Exception.Message) '' 'Warning' }
    })
    $bBk.Add_Click({ $d = Join-Path $env:SUPERNOVA_ROOT 'Supernova\reg-backup'; [void](New-Item -ItemType Directory -Path $d -Force); Start-Process explorer.exe $d })
    $win.Add_ContentRendered({ Show-RegKey 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' })
    [void]$win.ShowDialog()
}
Mark-Boot '64'
