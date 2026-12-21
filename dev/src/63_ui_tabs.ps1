# ------------------------------------------------------------------------------------
#  Вкладка «Главная»
# ------------------------------------------------------------------------------------
# Базы (ошибки, Win+R, каталог программ) готовились в фоне, пока строилось окно: забираем результат.
Wait-SwData
Mark-Boot 'data'
function Update-HomeInfo {
    $ui = $script:UI
    try {
        $os = $null
        if ($script:OsPs) { try { $os = @($script:OsPs.EndInvoke($script:OsH))[0] } catch {}; try { $script:OsPs.Dispose() } catch {}; $script:OsPs = $null }
        if (-not $os) { $os = Get-CimInstance Win32_OperatingSystem }
        $ui.TbOS.Text = $os.Caption + ' (сборка ' + $os.BuildNumber + ', ' + $os.OSArchitecture + ')'
        $days = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
        $ui.TbUptime.Text = [string]$days + ' дн.'
        $ram = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        # Имя процессора из реестра: мгновенно, без второго запроса WMI.
        $cpu = ''
        try { $cpu = [string](Get-ItemProperty -Path 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -Name ProcessorNameString -ErrorAction Stop).ProcessorNameString } catch {}
        if (-not $cpu) { $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name }
        $ui.TbCpuRam.Text = ([string]$cpu).Trim() + ', ОЗУ ' + $ram + ' ГБ'
    } catch { $ui.TbOS.Text = 'Не удалось получить сведения' }
    try {
        # DriveInfo вместо Get-Volume: модуль Storage грузится около секунды.
        $v = New-Object System.IO.DriveInfo ($env:SystemDrive)
        $ui.TbDisk.Text = $env:SystemDrive + ' свободно ' + [math]::Round($v.AvailableFreeSpace / 1GB, 1) + ' ГБ из ' + [math]::Round($v.TotalSize / 1GB, 1) + ' ГБ'
    } catch { $ui.TbDisk.Text = '-' }
    if ($script:IsAdmin) { $ui.TbAdmin.Text = (T 'Администратор: доступны все функции') } else { $ui.TbAdmin.Text = (T 'Обычный пользователь: часть функций недоступна') }
    $wg = 'winget не найден'
    if (Get-WingetPath) { $wg = 'winget есть' }
    $sp = 'печать: служба не найдена'
    try { $s = Get-Service Spooler -ErrorAction Stop; $sp = 'служба печати: ' + $s.Status } catch {}
    $ui.TbTools.Text = $wg + '; ' + $sp
    if (-not $script:IsAdmin) {
        $ui.TbBanner.Text = (T 'Программа запущена без прав администратора: проверки доступны, а многие исправления (SFC, DISM, сброс обновлений и сети) - нет. Нажмите кнопку справа.')
        $ui.BannerAdmin.Visibility = 'Visible'
    }
}

$script:UI.BtnElevate.Add_Click({ Restart-AsAdmin })

# Результаты в Pro: свёрнуто - только замечания и проблемы, развёрнуто - все проверки.
function Set-ChecksCollapsed([bool]$on) {
    $ui = $script:UI; $script:ChecksCollapsed = $on
    $all = $script:dtChecks.Rows.Count
    $bad = @($script:dtChecks.Select("Level='bad'")).Count; $warn = @($script:dtChecks.Select("Level='warn'")).Count
    try { if ($on) { $script:dvChecksPro.RowFilter = "Level='bad' OR Level='warn'" } else { $script:dvChecksPro.RowFilter = '' } } catch {}
    if ($on) { $ui.BtnChecksToggle.Content = (T 'Показать все') + ' (' + $all + ')' } else { $ui.BtnChecksToggle.Content = (T 'Свернуть') }
    $ui.BtnChecksToggle.Visibility = $(if ($all -gt 0 -and -not $script:OvChecking) { 'Visible' } else { 'Collapsed' })
    if ($script:OvChecking) { $ui.TbChecksSum.Text = (T 'Идёт проверка...') + ' ' + (T 'Проверено:') + ' ' + $all }
    elseif ($bad + $warn -eq 0) { $ui.TbChecksSum.Text = (T 'Всё в порядке: проверок') + ' ' + $all + '.' }
    else { $ui.TbChecksSum.Text = (T 'Проверок') + ' ' + $all + '. ' + (T 'Проблем:') + ' ' + $bad + ', ' + (T 'замечаний:') + ' ' + $warn + '.' }
    $ui.LbChecks.Visibility = $(if ($on -and $bad + $warn -eq 0) { 'Collapsed' } else { 'Visible' })
}
$script:UI.BtnChecksToggle.Add_Click({ Set-ChecksCollapsed (-not $script:ChecksCollapsed) })
$script:UI.BtnChecksClose.Add_Click({ $script:UI.ProChecksCard.Visibility = 'Collapsed' })
$script:UI.BtnSimpleResultsHide.Add_Click({ $script:UI.SimpleResults.Visibility = 'Collapsed' })
$script:dtChecks.Add_RowChanged({ if (-not $script:ChecksCollapsed) { try { Set-ChecksCollapsed $false } catch {} } })
function Start-QuickDiag {
    $script:dtChecks.Rows.Clear()
    $script:ChecksCollapsed = $false
    # В простом помощнике результаты показываются над плитками, чтобы их было сразу видно.
    $script:UI.SimpleResults.Visibility = 'Visible'
    if ($script:Mode -eq 'pro') { $script:UI.ProChecksCard.Visibility = 'Visible' }
    $script:UI.P_Simple.ScrollToTop()
    try { if ($script:UI.P_Home -and $script:UI.P_Home.PSObject.Methods['ScrollToTop']) { $script:UI.P_Home.ScrollToTop() } } catch {}
    Reset-Score
    [void](Start-WorkJob -Title 'Быстрая диагностика' -Steps @( (S-Fn 'Invoke-QuickDiag') ) -ActionId 'quick' -SkipVerdict $true -OnDone {
        param($t, $x)
        $script:OvChecking = $false
        try { Set-ChecksCollapsed $true } catch {}
        $bad = @($script:dtChecks.Select("Level='bad'")).Count
        $warn = @($script:dtChecks.Select("Level='warn'")).Count
        # «Что ломается чаще всего»: считаем только обычные проверки, не повторную после исправления.
        if (-not $script:FixSummary -and $null -eq $script:FixBefore) { try { Add-ProblemStats @($script:dtChecks.Rows) } catch {} }
        $sc = Update-Score
        try { Add-RecentAction (T 'Проверка системы завершена') $(if ($bad -gt 0) { 'bad' } elseif ($warn -gt 0) { 'warn' } else { 'ok' }) } catch {}
        if ($script:FixSummary) { $script:FixBefore = $null; try { Show-FixSummary } catch { Append-Log ('Итог: ' + $_.Exception.Message) }; return }
        if (Show-FixResult) { return }
        # В простом режиме оценка и список уже на карточке «Результаты проверки»: плашка внизу её только дублирует.
        if ($script:Mode -eq 'simple') { Hide-Verdict; return }
        if ($bad -gt 0) { Show-Verdict 'bad' ('Оценка ' + $sc + ' из 100. Найдено проблем: ' + $bad + ', замечаний: ' + $warn + '. Смотрите красные и оранжевые пункты в списке «Результаты проверки».') '' }
        elseif ($warn -gt 0) { Show-Verdict 'warn' ('Оценка ' + $sc + ' из 100. Серьёзных проблем нет, замечаний: ' + $warn + '. Смотрите оранжевые пункты в списке «Результаты проверки».') '' }
        else { Show-Verdict 'ok' ('Оценка ' + $sc + ' из 100. Всё в порядке: проблем не найдено.') '' }
    })
}
$script:UI.BtnQuick.Add_Click({ Start-QuickDiag })
$script:UI.BtnNetDiag.Add_Click({ Invoke-FixAction 'net-diag' })
$script:UI.BtnRestorePoint.Add_Click({ Invoke-FixAction 'restore-point' })
$script:UI.BtnCopyChecks.Add_Click({
    $sb = New-Object System.Text.StringBuilder
    foreach ($r in $script:dtChecks.Rows) {
        $tag = '[i]'
        switch ([string]$r['Level']) { 'ok' { $tag = '[ОК]' } 'warn' { $tag = '[ВНИМАНИЕ]' } 'bad' { $tag = '[ОШИБКА]' } }
        [void]$sb.AppendLine($tag + ' ' + $r['Title'] + ' - ' + $r['Details'])
    }
    if ($sb.Length -eq 0) { Show-Msg 'Сначала запустите быструю диагностику.'; return }
    [System.Windows.Clipboard]::SetText($sb.ToString())
    Set-Status 'Отчёт скопирован в буфер обмена.'
})
function Save-ChecksReport {
    if ($script:dtChecks.Rows.Count -eq 0) { Show-Msg 'Сначала запустите быструю диагностику.'; return }
    $checks = @($script:dtChecks.Rows | ForEach-Object { @{ Level = [string]$_['Level']; Title = [string]$_['Title']; Details = [string]$_['Details'] } })
    $meta = New-Object System.Collections.Specialized.OrderedDictionary
    $meta.Add('Дата и время', (Get-Date).ToString('dd.MM.yyyy HH:mm'))
    $meta.Add('Компьютер', $env:COMPUTERNAME)
    try { $os = Get-CimInstance Win32_OperatingSystem; $meta.Add('Система', $os.Caption + ' (сборка ' + $os.BuildNumber + ')') } catch {}
    $meta.Add('Права программы', $(if ($script:IsAdmin) { 'администратор' } else { 'обычный пользователь' }))
    $meta.Add('Supernova', 'версия ' + $script:AppVersion)
    try {
        $html = ConvertTo-ReportHtml -Checks $checks -Meta $meta
        $desk = [Environment]::GetFolderPath('Desktop')
        $path = Join-Path $desk ('Supernova_report_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.html')
        [System.IO.File]::WriteAllText($path, $html, (New-Object System.Text.UTF8Encoding $true))
        Set-Status ('Отчёт сохранён: ' + $path)
        Show-Msg ('Отчёт сохранён на рабочем столе:' + "`r`n" + $path + "`r`n`r`nЕго можно открыть в браузере, сохранить или отправить.")
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $path + '"')
    } catch {
        Show-Msg ('Не удалось сохранить отчёт: ' + $_.Exception.Message) '' 'Warning'
    }
}
$script:UI.BtnSaveReport.Add_Click({ Save-ChecksReport })

# ------------------------------------------------------------------------------------
#  Вкладка «Исправление Windows»
# ------------------------------------------------------------------------------------
function Invoke-FixAction([string]$id) {
    $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if ($null -eq $a) { return }
    # «Пробный прогон» обрабатывается внутри Start-WorkJob (для всех задач сразу).
    [void](Start-WorkJob -Title $a.Title -Steps $a.Steps -ActionId $a.Id -NeedAdmin ([bool]$a.Admin) -Risk $a.Risk -Warn $a.Desc)
}
$script:UI.BtnUndoLast.Add_Click({
    if (-not $script:LastUndo) { return }
    $u = $script:LastUndo
    $script:UI.BtnUndoLast.Visibility = 'Collapsed'
    Start-WorkJob -Title ('Отмена: ' + $u.Title) -Steps @((S-Ps $u.Code)) -NeedAdmin ([bool]$u.NeedAdmin) -SkipVerdict $true -NoRestore $true -OnDone {
        Show-Verdict 'ok' 'Готово: прежние значения восстановлены.' ''
    }
})

# ------------------------------------------------------------------------------------
#  Мастера сценариев: по очереди выполняет шаги мастера (каждый шаг - обычное действие
#  из $script:Actions, со своим окном подтверждения), после каждого шага спрашивает "помогло?".
# ------------------------------------------------------------------------------------
# Все действия мастера одним списком шагов: перед каждым действием строка-заголовок в журнале,
# в конце быстрая диагностика (по ней видно, стало ли лучше).
function Get-WizardSteps($acts) {
    $steps = @()
    foreach ($a in $acts) {
        $steps += ,(S-Ps ("Emit '--- " + ([string]$a.Title -replace "'", "''") + "'"))
        if ($a.Desc) { $steps += ,(S-Ps ("Emit 'Зачем: " + ([string]$a.Desc -replace "'", "''") + "'")) }
        foreach ($st in @($a.Steps)) { $steps += ,$st }
    }
    $steps += ,(S-Ps "Emit '--- Проверяю, стало ли лучше...'")
    $steps += ,(S-Fn 'Invoke-QuickDiag')
    return $steps
}
function Start-Wizard([string]$id) {
    $w = $script:Wizards | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if ($null -eq $w) { return }
    # Собираем все действия мастера в один список шагов и прогоняем подряд без вопросов между ними.
    # В конце запускаем быструю диагностику и показываем одну общую оценку.
    $acts = @(); $needAdmin = $false; $titles = @()
    foreach ($ws in @($w.Steps)) {
        $a = $script:Actions | Where-Object { $_.Id -eq [string]$ws.ActionId } | Select-Object -First 1
        if ($null -eq $a) { continue }
        $acts += ,$a; if ($a.Admin) { $needAdmin = $true }; $titles += $a.Title
    }
    if ($acts.Count -eq 0) { return }
    if ($script:UI.ChkDryRun.IsChecked) {
        $all = @(); foreach ($a in $acts) { $all += @($a.Steps) }
        [void](Start-WorkJob -Title ('Пробный прогон мастера: ' + $w.Title) -Steps @(ConvertTo-DryRunSteps -Steps $all) -SkipVerdict $true -NoRestore $true -IsDryRun $true -OnDone {
            Show-Verdict 'info' 'Это был пробный прогон мастера: показаны все его шаги, в системе ничего не изменялось.' ''
        })
        return
    }
    $steps = @(Get-WizardSteps $acts)
    $script:dtChecks.Rows.Clear(); Reset-Score
    $warnMsg = 'Мастер «' + $w.Title + '» выполнит ' + $acts.Count + ' действий подряд без вопросов между ними: ' + ($titles -join '; ') + '. В конце покажет, стало ли лучше.'
    [void](Start-WorkJob -Title ('Мастер: ' + $w.Title) -Steps $steps -ActionId ('wiz-' + $w.Id) -NeedAdmin $needAdmin -Risk 'medium' -Warn $warnMsg -SkipVerdict $true -OnDone {
        param($t, $x)
        $script:OvChecking = $false
        try { Set-ChecksCollapsed $true } catch {}
        $bad = @($script:dtChecks.Select("Level='bad'")).Count
        $warn = @($script:dtChecks.Select("Level='warn'")).Count
        $sc = Update-Score
        if ($bad -gt 0) { Show-Verdict 'warn' ('Мастер «' + $t.Title + '» завершён. Остались проблемы: ' + $bad + ', замечаний: ' + $warn + '. Смотрите красные пункты в списке «Результаты проверки» или обратитесь к специалисту.') '' }
        elseif ($warn -gt 0) { Show-Verdict 'warn' ('Мастер «' + $t.Title + '» завершён. Серьёзных проблем нет, остались замечания: ' + $warn + '. Смотрите оранжевые пункты.') '' }
        else { Show-Verdict 'ok' ('Отлично! Мастер «' + $t.Title + '» завершён, проблем не найдено. Оценка ' + $sc + ' из 100.') '' }
    })
}
$script:UI.BtnWizSlow.Add_Click({ Start-Wizard 'wiz-slow' })
$script:UI.BtnWizNoInet.Add_Click({ Start-Wizard 'wiz-noinet' })
$script:UI.BtnWizNoPrint.Add_Click({ Start-Wizard 'wiz-noprint' })
$script:UI.BtnWizNoUpdate.Add_Click({ Start-Wizard 'wiz-noupdate' })

function New-FixCard($a) {
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $script:Window.FindResource('Card')
    $grid = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $c2.Width = [System.Windows.GridLength]::Auto
    [void]$grid.ColumnDefinitions.Add($c1)
    [void]$grid.ColumnDefinitions.Add($c2)
    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = [string]$a.Title; $t1.FontSize = 14; $t1.FontWeight = [System.Windows.FontWeights]::SemiBold; $t1.TextWrapping = 'Wrap'
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = [string]$a.Desc; $t2.TextWrapping = 'Wrap'; $t2.Foreground = Br '#A9B8B0'; $t2.Margin = New-Object System.Windows.Thickness(0, 3, 0, 4)
    $riskRu = 'низкий'; $riskColor = '#3DDC84'
    if ($a.Risk -eq 'medium') { $riskRu = 'средний'; $riskColor = '#F5A524' }
    if ($a.Risk -eq 'high') { $riskRu = 'высокий'; $riskColor = '#F87171' }
    $adm = 'права админа не нужны'; if ($a.Admin) { $adm = 'нужны права администратора' }
    $t3 = New-Object System.Windows.Controls.TextBlock
    $t3.Text = 'Время: ' + $a.Time + '   |   ' + $adm + '   |   Риск: ' + $riskRu
    $t3.FontSize = 12; $t3.Foreground = Br $riskColor
    [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2); [void]$sp.Children.Add($t3)
    $preview = @(Format-StepsPreview -Steps $a.Steps)
    $tPrev = New-Object System.Windows.Controls.TextBlock
    $tPrev.Text = ($preview -join "`n")
    $tPrev.FontFamily = 'Consolas'; $tPrev.FontSize = 11; $tPrev.Foreground = Br '#8C9A93'
    $tPrev.TextWrapping = 'Wrap'; $tPrev.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0); $tPrev.Visibility = 'Collapsed'
    $btnPrev = New-Object System.Windows.Controls.Button
    $btnPrev.Content = 'Показать команды'
    $btnPrev.Style = $script:Window.FindResource('BtnGhost')
    $btnPrev.HorizontalAlignment = 'Left'; $btnPrev.Padding = New-Object System.Windows.Thickness(8, 2, 8, 2)
    $btnPrev.FontSize = 11; $btnPrev.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
    $btnPrev.Tag = $tPrev
    $btnPrev.Add_Click({
        param($s, $e)
        $tb = $s.Tag
        if ($tb.Visibility -eq 'Visible') { $tb.Visibility = 'Collapsed'; $s.Content = 'Показать команды' }
        else { $tb.Visibility = 'Visible'; $s.Content = 'Скрыть команды' }
    })
    [void]$sp.Children.Add($btnPrev); [void]$sp.Children.Add($tPrev)
    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Запустить'
    $btn.Style = $script:Window.FindResource('BtnBase')
    $btn.Tag = [string]$a.Id
    $btn.VerticalAlignment = 'Center'
    $btn.Margin = New-Object System.Windows.Thickness(14, 0, 0, 0)
    $btn.Add_Click({ param($s, $e) Invoke-FixAction ([string]$s.Tag) })
    [System.Windows.Controls.Grid]::SetColumn($btn, 1)
    [void]$grid.Children.Add($sp)
    [void]$grid.Children.Add($btn)
    $card.Child = $grid
    $card.Tag = (([string]$a.Title + ' ' + [string]$a.Desc + ' ' + [string]$a.Group)).ToLower()
    return $card
}

function Build-FixList {
    $list = $script:UI.FixList
    $list.Children.Clear()
    $cur = ''
    foreach ($a in $script:Actions) {
        if ($a.Group -ne $cur) {
            $h = New-Object System.Windows.Controls.TextBlock
            $h.Text = [string]$a.Group; $h.FontSize = 15; $h.FontWeight = [System.Windows.FontWeights]::SemiBold
            $h.Foreground = Br '#E6EFEA'; $h.Margin = New-Object System.Windows.Thickness(0, 10, 0, 8)
            [void]$list.Children.Add($h)
            $cur = $a.Group
        }
        [void]$list.Children.Add((New-FixCard $a))
    }
}

$script:UI.TbFixFilter.Add_TextChanged({
    $q = $script:UI.TbFixFilter.Text.Trim().ToLower()
    foreach ($ch in $script:UI.FixList.Children) {
        if ($ch -is [System.Windows.Controls.Border]) {
            if ($q -eq '' -or ([string]$ch.Tag).Contains($q)) { $ch.Visibility = 'Visible' } else { $ch.Visibility = 'Collapsed' }
        }
    }
})

# --- Обновления Windows (карточка в верхней части вкладки) ---
$script:dtUpdates = New-DT -Names @('KB', 'Description', 'InstalledOn', 'InstalledBy')
$script:UI.GridUpdates.ItemsSource = $script:dtUpdates.DefaultView
$script:UI.BtnUpdatesList.Add_Click({
    $a = $script:Actions | Where-Object { $_.Id -eq 'updates-list' } | Select-Object -First 1
    if ($null -eq $a) { return }
    Start-WorkJob -Title $a.Title -Steps $a.Steps -ActionId $a.Id -NeedAdmin ([bool]$a.Admin) -Risk $a.Risk -Warn $a.Desc -SkipVerdict $true -OnDone {
        param($t, $x)
        $script:dtUpdates.Rows.Clear()
        $rows = @(ConvertTo-HotfixRows -Text $t)
        foreach ($row in $rows) {
            $r = $script:dtUpdates.NewRow()
            $r['KB'] = $row.KB; $r['Description'] = $row.Description; $r['InstalledOn'] = $row.InstalledOn; $r['InstalledBy'] = $row.InstalledBy
            [void]$script:dtUpdates.Rows.Add($r)
        }
        if ($rows.Count -eq 0) { Show-Verdict 'warn' 'Список пуст или не удалось разобрать вывод. Смотрите журнал ниже.' '' }
        else { Show-Verdict 'ok' ('Найдено обновлений: ' + $rows.Count + '.') '' }
    }
})
$script:UI.BtnUpdateUninstall.Add_Click({
    $raw = $script:UI.TbKbNumber.Text.Trim()
    $digits = $raw -replace '(?i)^KB', ''
    if ($digits -notmatch '^\d{5,8}$') { Show-Msg 'Введите номер обновления: только цифры, например 5034441 (можно с префиксом KB).' '' 'Warning'; return }
    Start-WorkJob -Title ('Удаление обновления KB' + $digits) -NeedAdmin $true -Risk 'high' -Warn ('Обновление KB' + $digits + ' будет удалено. Если оно чинило известную уязвимость - эта уязвимость вернётся, пока не поставится более новое обновление. Может потребоваться перезагрузка.') -NoRestore $true -Steps @(
        (S-Exe 'wusa.exe' @('/uninstall', ('/kb:' + $digits), '/quiet', '/norestart'))
    ) -OnDone {
        param($t, $x)
        $code = 0; if ($x.Count -gt 0) { $code = [int]$x[0].Code }
        if ($code -eq 0) { Show-Verdict 'ok' 'Обновление удалено. Если программа попросит - перезагрузите компьютер.' '' }
        elseif ($code -eq 2359302) { Show-Verdict 'warn' 'Это обновление не установлено (или уже удалено).' '' }
        else { Show-Verdict 'warn' ('Код завершения: ' + $code + '. Если не получилось - перезагрузите ПК и повторите, либо удалите через «Параметры -> Центр обновления -> Журнал обновлений -> Удалить обновления».') '' }
    }
})

# ------------------------------------------------------------------------------------
#  Вкладка «Диски»
# ------------------------------------------------------------------------------------
$script:dtDisks = New-DT -Names @('Name', 'Media', 'Bus', 'SizeGB', 'Health', 'Oper')
$script:dtVols  = New-DT -Names @('Letter', 'Label', 'FS', 'SizeGB', 'FreeGB', 'FreePct', 'Health')
$script:UI.GridDisks.ItemsSource = $script:dtDisks.DefaultView
$script:UI.GridVols.ItemsSource = $script:dtVols.DefaultView

function Refresh-Disks {
    $script:dtDisks.Rows.Clear(); $script:dtVols.Rows.Clear()
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            $r = $script:dtDisks.NewRow()
            $r['Name'] = [string]$d.FriendlyName; $r['Media'] = [string]$d.MediaType; $r['Bus'] = [string]$d.BusType
            $r['SizeGB'] = [string][math]::Round($d.Size / 1GB); $r['Health'] = [string]$d.HealthStatus
            $r['Oper'] = (@($d.OperationalStatus) -join ', ')
            [void]$script:dtDisks.Rows.Add($r)
        }
    } catch { Append-Log ('Не удалось получить список дисков: ' + $_.Exception.Message) }
    try {
        foreach ($v in @(Get-Volume -ErrorAction Stop | Where-Object { $_.DriveLetter })) {
            $r = $script:dtVols.NewRow()
            $r['Letter'] = [string]$v.DriveLetter; $r['Label'] = [string]$v.FileSystemLabel; $r['FS'] = [string]$v.FileSystem
            $size = [double]$v.Size; $free = [double]$v.SizeRemaining
            $r['SizeGB'] = [string][math]::Round($size / 1GB, 1); $r['FreeGB'] = [string][math]::Round($free / 1GB, 1)
            if ($size -gt 0) { $r['FreePct'] = [string][math]::Round(($free / $size) * 100) + '%' } else { $r['FreePct'] = '-' }
            $r['Health'] = [string]$v.HealthStatus
            [void]$script:dtVols.Rows.Add($r)
        }
    } catch { Append-Log ('Не удалось получить список разделов: ' + $_.Exception.Message) }
}

function Get-SelVol {
    $r = $script:UI.GridVols.SelectedItem
    if ($null -eq $r) { Show-Msg 'Выберите раздел в таблице «Разделы».'; return $null }
    return [string]$r['Letter']
}

$script:UI.BtnDiskRefresh.Add_Click({ Refresh-Disks })
$script:UI.BtnDiskHealth.Add_Click({
    Start-WorkJob -Title 'Подробное здоровье дисков' -Steps @( (S-Ps (SB {
        'Состояние дисков по данным Windows:'
        Get-PhysicalDisk | Format-Table FriendlyName, MediaType, BusType, HealthStatus, OperationalStatus -AutoSize
        'Счётчики надёжности (нужны права администратора; у части дисков пусто):'
        try {
            Get-PhysicalDisk | Get-StorageReliabilityCounter -ErrorAction Stop | Select-Object DeviceId, Temperature, Wear, PowerOnHours, ReadErrorsTotal, WriteErrorsTotal, ReadErrorsUncorrected | Format-Table -AutoSize
        } catch { 'Счётчики недоступны: ' + $_.Exception.Message }
        'Как читать: HealthStatus должен быть Healthy; Wear - износ SSD в процентах (чем ближе к 100, тем хуже); ошибки чтения/записи должны быть 0.'
    })) ) -SkipVerdict $true
})
$script:UI.BtnDiskEvents.Add_Click({
    Start-WorkJob -Title 'Ошибки дисков за 14 дней' -Steps @( (S-Ps (SB {
        $found = 0
        foreach ($f in @(@{ P = 'disk'; I = @(7, 11, 51, 153) }, @{ P = 'Ntfs'; I = @(55) }, @{ P = 'stornvme'; I = @(129, 157) })) {
            $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = $f.P; Id = $f.I; StartTime = (Get-Date).AddDays(-14) } -MaxEvents 30 -ErrorAction SilentlyContinue)
            foreach ($e in $ev) {
                $found++
                $m = ($e.Message -split "`r?`n")[0]; if ($m.Length -gt 130) { $m = $m.Substring(0, 130) + '...' }
                '{0:dd.MM HH:mm}  {1,-9} #{2,-4} {3}' -f $e.TimeCreated, $e.ProviderName, $e.Id, $m
            }
        }
        if ($found -eq 0) { 'Ошибок дисков и файловой системы за 14 дней не найдено (это хорошо).' }
        else { 'Найдено событий: ' + $found + '. disk 7/11/51/153 и Ntfs 55 - повод сделать резервную копию и проверить диск и кабель.' }
    })) ) -OnDone {
        param($t, $x)
        if ($t -match 'не найдено') { Show-Verdict 'ok' 'Ошибок дисков в журнале нет.' '' }
        else { Show-Verdict 'warn' 'В журнале есть ошибки дисков: сделайте резервную копию и проверьте диск (SMART, chkdsk, кабель).' '' }
    } -SkipVerdict $true
})
$script:UI.BtnTrimQ.Add_Click({
    Start-WorkJob -Title 'Проверка TRIM' -Steps @( (S-Exe 'fsutil.exe' @('behavior', 'query', 'DisableDeleteNotify')) ) -ActionId 'trimq' -NeedAdmin $true
})
$script:UI.BtnSmart.Add_Click({
    Start-WorkJob -Title 'SMART через smartctl' -NeedAdmin $true -Steps @( (S-Ps (SB {
        $sc = $null
        $cmd = Get-Command smartctl -ErrorAction SilentlyContinue
        if ($cmd) { $sc = $cmd.Source }
        if (-not $sc) { $try = Join-Path $env:ProgramFiles 'smartmontools\bin\smartctl.exe'; if (Test-Path $try) { $sc = $try } }
        if (-not $sc) { 'smartctl не найден. Установите: раздел «Программы (winget)», набор «Диагностика железа» (пакет smartmontools.smartmontools).'; return }
        $scan = @(& $sc --scan 2>&1)
        $scan | ForEach-Object { [string]$_ }
        foreach ($line in $scan) {
            $ls = [string]$line
            if ($ls -match '^(\S+)\s') {
                $dev = $Matches[1]
                ''
                '=== ' + $dev + ' ==='
                & $sc -H -A $dev 2>&1 | ForEach-Object { [string]$_ }
            }
        }
        'Как читать: PASSED - диск считает себя исправным; ищите ненулевые Reallocated_Sector_Ct, Current_Pending_Sector, Offline_Uncorrectable, UDMA_CRC_Error_Count.'
    })) ) -SkipVerdict $true
})
$script:UI.BtnChkdsk.Add_Click({
    $l = Get-SelVol; if (-not $l) { return }
    Start-WorkJob -Title ('Проверка раздела ' + $l + ': (chkdsk /scan)') -ActionId 'chkdsk-scan' -NeedAdmin $true -Steps @( (S-Exe 'chkdsk.exe' @(($l + ':'), '/scan')) )
})
$script:UI.BtnTrim.Add_Click({
    $l = Get-SelVol; if (-not $l) { return }
    Start-WorkJob -Title ('TRIM для раздела ' + $l + ':') -NeedAdmin $true -Steps @( (S-Ps (PsWith @{ L = $l } (SB {
        try { Optimize-Volume -DriveLetter $L -ReTrim -Verbose 4>&1 | Out-String -Width 200 } catch { 'Не выполнено: ' + $_.Exception.Message + ' (TRIM нужен только для SSD).' }
    }))) ) -SkipVerdict $true
})
$script:UI.BtnDefragA.Add_Click({
    $l = Get-SelVol; if (-not $l) { return }
    Start-WorkJob -Title ('Анализ фрагментации ' + $l + ':') -NeedAdmin $true -Steps @( (S-Exe 'defrag.exe' @(($l + ':'), '/A', '/V')) ) -SkipVerdict $true
})


# ------------------------------------------------------------------------------------
#  Вкладка «Принтеры»
# ------------------------------------------------------------------------------------
$script:dtPrn = New-DT -Names @('Name', 'Def', 'Status', 'Port', 'Addr', 'Driver')
$script:UI.GridPrinters.ItemsSource = $script:dtPrn.DefaultView

function Refresh-Printers {
    $script:dtPrn.Rows.Clear()
    try {
        $def = ''
        try { $dp = Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object { $_.Default } | Select-Object -First 1; if ($dp) { $def = [string]$dp.Name } } catch {}
        $ports = @{}
        foreach ($pt in @(Get-PrinterPort -ErrorAction SilentlyContinue)) { $ports[[string]$pt.Name] = [string]$pt.PrinterHostAddress }
        foreach ($p in @(Get-Printer -ErrorAction Stop)) {
            $r = $script:dtPrn.NewRow()
            $r['Name'] = [string]$p.Name
            if ([string]$p.Name -eq $def) { $r['Def'] = 'Да' } else { $r['Def'] = '' }
            $r['Status'] = [string]$p.PrinterStatus
            $r['Port'] = [string]$p.PortName
            $addr = ''; if ($ports.ContainsKey([string]$p.PortName)) { $addr = $ports[[string]$p.PortName] }
            $r['Addr'] = $addr
            $r['Driver'] = [string]$p.DriverName
            [void]$script:dtPrn.Rows.Add($r)
        }
        Set-Status ('Принтеров найдено: ' + $script:dtPrn.Rows.Count)
    } catch {
        Append-Log ('Не удалось получить список принтеров: ' + $_.Exception.Message)
        Show-Verdict 'warn' 'Список принтеров не получен. Возможно, не работает служба печати: нажмите «Перезапустить службу печати».' ''
    }
}

function Refresh-Drivers {
    $cmb = $script:UI.CmbDrivers
    $cmb.Items.Clear()
    try { foreach ($d in @(Get-PrinterDriver -ErrorAction Stop | Sort-Object Name)) { [void]$cmb.Items.Add([string]$d.Name) } } catch {}
    if ($cmb.Items.Count -gt 0) { $cmb.SelectedIndex = 0 }
}

function Get-SelPrinter {
    $r = $script:UI.GridPrinters.SelectedItem
    if ($null -eq $r) { Show-Msg 'Выберите принтер в таблице.'; return $null }
    return [string]$r['Name']
}

$script:UI.BtnPrnRefresh.Add_Click({ Refresh-Printers; Refresh-Drivers })
$script:UI.BtnPrnDriversRefresh.Add_Click({ Refresh-Drivers })
$script:UI.BtnPrnDiag.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Диагностика принтера: ' + $n) -Steps @( (S-Fn 'Invoke-PrinterDiag' @($n)) )
})
$script:UI.BtnPrnFw.Add_Click({
    # Принтер из таблицы; если не выбран - IP из поля «IP-адрес принтера» (принтер может быть и не установлен на этом ПК).
    $n = ''; $r = $script:UI.GridPrinters.SelectedItem; if ($null -ne $r) { $n = [string]$r['Name'] }
    $ip = $script:UI.TbPrnIp.Text.Trim(); $addr = $null
    if ($ip -and -not [System.Net.IPAddress]::TryParse($ip, [ref]$addr)) { Show-Msg 'Введите корректный IP-адрес принтера, например 192.168.1.50.' '' 'Warning'; return }
    if ($n -and $ip) { $ip = '' }
    if (-not $n -and -not $ip) { Show-Msg 'Выберите принтер в таблице или впишите его IP-адрес в поле «IP-адрес принтера» ниже.'; return }
    Start-WorkJob -Title ('Прошит ли принтер: ' + $(if ($n) { $n } else { $ip })) -Steps @( (S-Fn 'Invoke-PrinterFwCheck' @($n, $ip)) )
})
$script:UI.BtnPrnSpooler.Add_Click({
    Start-WorkJob -Title 'Перезапуск службы печати' -NeedAdmin $true -Steps @( (S-Ps (SB {
        Restart-Service -Name Spooler -Force
        Get-Service -Name Spooler | Format-Table Name, Status -AutoSize
        'Служба печати перезапущена.'
    })) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnClear.Add_Click({
    Start-WorkJob -Title 'Очистка очереди печати' -NeedAdmin $true -Risk 'medium' -Warn 'Будут удалены ВСЕ задания печати у всех принтеров.' -NoRestore $true -Steps @( (S-Ps (SB {
        Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $dir = Join-Path $env:windir 'System32\spool\PRINTERS'
        $files = @(Get-ChildItem $dir -Force -ErrorAction SilentlyContinue)
        'Файлов в очереди: ' + $files.Count
        $files | Remove-Item -Force -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction SilentlyContinue
        Get-Service -Name Spooler | Format-Table Name, Status -AutoSize
        'Очередь очищена, служба печати запущена.'
    })) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnJobs.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Задания печати: ' + $n) -Steps @( (S-Ps (PsWith @{ n = $n } (SB {
        $j = @(Get-PrintJob -PrinterName $n -ErrorAction SilentlyContinue)
        if ($j.Count -eq 0) { 'Очередь пуста.' }
        else { $j | Select-Object Id, DocumentName, UserName, JobStatus, TotalPages | Format-Table -AutoSize }
    }))) ) -SkipVerdict $true
})
$script:UI.BtnPrnDelJobs.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Удаление заданий: ' + $n) -Risk 'medium' -Warn 'Все задания этого принтера будут удалены.' -NoRestore $true -Steps @( (S-Ps (PsWith @{ n = $n } (SB {
        $j = @(Get-PrintJob -PrinterName $n -ErrorAction SilentlyContinue)
        'Заданий в очереди: ' + $j.Count
        $j | Remove-PrintJob -ErrorAction SilentlyContinue
        'Готово.'
    }))) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnTest.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Пробная страница: ' + $n) -Steps @( (S-Exe 'rundll32.exe' @('printui.dll,PrintUIEntry', '/k', '/n', $n)) ) -SkipVerdict $true
})
$script:UI.BtnPrnDefault.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Принтер по умолчанию: ' + $n) -Steps @( (S-Ps (PsWith @{ n = $n } (SB {
        (New-Object -ComObject WScript.Network).SetDefaultPrinter($n)
        'Принтер по умолчанию: ' + $n
    }))) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnRemove.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    Start-WorkJob -Title ('Удаление принтера: ' + $n) -NeedAdmin $true -Risk 'medium' -Warn ('Принтер «' + $n + '» будет удалён из системы (драйвер останется).') -NoRestore $true -Steps @( (S-Ps (PsWith @{ n = $n } (SB {
        Remove-Printer -Name $n
        'Принтер удалён: ' + $n
    }))) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnQueue.Add_Click({ $n = Get-SelPrinter; if ($n) { Open-Win ('rundll32 printui.dll,PrintUIEntry /o /n "' + $n + '"') } })
$script:UI.BtnPrnProps.Add_Click({ $n = Get-SelPrinter; if ($n) { Open-Win ('rundll32 printui.dll,PrintUIEntry /p /n "' + $n + '"') } })
$script:UI.BtnPrnPrefs.Add_Click({ $n = Get-SelPrinter; if ($n) { Open-Win ('rundll32 printui.dll,PrintUIEntry /e /n "' + $n + '"') } })

$script:UI.BtnPrnWsd.Add_Click({
    $n = Get-SelPrinter; if (-not $n) { return }
    $ip = $script:UI.TbPrnIp.Text.Trim()
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($ip, [ref]$addr)) { Show-Msg 'Введите корректный IP-адрес принтера, например 192.168.1.50.' '' 'Warning'; return }
    Start-WorkJob -Title ('Порт TCP/IP для принтера: ' + $n) -NeedAdmin $true -Risk 'medium' -Warn ('Принтер «' + $n + '» будет переключён на порт IP_' + $ip + '.') -NoRestore $true -Steps @( (S-Ps (PsWith @{ n = $n; ip = $ip } (SB {
        $port = 'IP_' + $ip
        if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $port -PrinterHostAddress $ip; 'Создан порт ' + $port }
        else { 'Порт ' + $port + ' уже существует.' }
        Set-Printer -Name $n -PortName $port
        'Принтер ' + $n + ' переключён на порт ' + $port
        Get-Printer -Name $n | Format-Table Name, PortName, PrinterStatus -AutoSize
    }))) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnAdd.Add_Click({
    $name = $script:UI.TbNewName.Text.Trim()
    $ip = $script:UI.TbNewIp.Text.Trim()
    $drv = [string]$script:UI.CmbDrivers.SelectedItem
    $addr = $null
    if (-not $name) { Show-Msg 'Введите имя принтера.' '' 'Warning'; return }
    if (-not [System.Net.IPAddress]::TryParse($ip, [ref]$addr)) { Show-Msg 'Введите корректный IP-адрес принтера.' '' 'Warning'; return }
    if (-not $drv) { Show-Msg 'Выберите драйвер. Если списка нет - установите драйвер из папки.' '' 'Warning'; return }
    Start-WorkJob -Title ('Добавление принтера: ' + $name) -NeedAdmin $true -Risk 'medium' -Warn ('Будет добавлен принтер «' + $name + '» (' + $ip + ') с драйвером «' + $drv + '».') -NoRestore $true -Steps @( (S-Ps (PsWith @{ n = $name; ip = $ip; drv = $drv } (SB {
        $port = 'IP_' + $ip
        if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $port -PrinterHostAddress $ip; 'Создан порт ' + $port }
        Add-Printer -Name $n -DriverName $drv -PortName $port
        'Принтер добавлен: ' + $n
    }))) ) -OnDone { Refresh-Printers }
})
$script:UI.BtnPrnDriverFolder.Add_Click({
    $fd = New-Object System.Windows.Forms.FolderBrowserDialog
    $fd.Description = 'Выберите папку с распакованным драйвером принтера (внутри должны быть файлы .inf)'
    if ($fd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $folder = $fd.SelectedPath
    Start-WorkJob -Title ('Установка драйвера из папки: ' + $folder) -NeedAdmin $true -Risk 'medium' -Warn 'В систему будут добавлены драйверы из выбранной папки. Используйте драйверы только от производителя принтера.' -NoRestore $true -Steps @( (S-Exe 'pnputil.exe' @('/add-driver', ($folder + '\*.inf'), '/subdirs', '/install')) ) -OnDone { Refresh-Drivers }
})
# Окна Windows для печати собраны в одно меню (раньше было 6 отдельных кнопок).
function Open-PrintMgmt {
    if (Test-Path (Join-Path $env:windir 'System32\printmanagement.msc')) { Open-Win 'printmanagement.msc' }
    else { Show-Msg 'Консоль «Управление печатью» есть только в Windows Pro/Enterprise/Education. Если у вас такая редакция, добавьте компонент командой: DISM /Online /Add-Capability /CapabilityName:Print.Management.Console~~~~0.0.1.0' '' 'Information' }
}
$script:WinPrnItems = @(
    @('Устройства и принтеры', 'control printers'),
    @('Параметры: принтеры и сканеры', 'ms-settings:printers'),
    @('Драйверы принтеров (удаление)', 'printui /s /t2'),
    @('Порты принтеров', 'printui /s /t1'),
    @('Управление печатью (Pro)', '*mgmt'),
    @('Службы (Диспетчер печати)', 'services.msc')
)
$script:UI.BtnWinPrnMenu.Add_Click({
    $cm = New-Object System.Windows.Controls.ContextMenu
    foreach ($it in $script:WinPrnItems) {
        $mi = New-Object System.Windows.Controls.MenuItem; $mi.Header = (T $it[0]); $mi.Tag = $it[1]
        $mi.Add_Click({ $c = [string]$this.Tag; if ($c -eq '*mgmt') { Open-PrintMgmt } else { Open-Win $c } })
        [void]$cm.Items.Add($mi)
    }
    $cm.PlacementTarget = $this; $cm.Placement = 'Bottom'; $cm.IsOpen = $true
})
$script:UI.BtnPrnErrCodes.Add_Click({
    Set-NavTo 'Err'
    $script:UI.CmbErrGroup.SelectedItem = 'Принтеры'
})

# ------------------------------------------------------------------------------------
#  Вкладка «Программы (winget)»
# ------------------------------------------------------------------------------------
$script:dtSearch = New-DT -Names @('Sel', 'Name', 'Id', 'Version', 'Source') -Bools @('Sel')
$script:dtInst   = New-DT -Names @('Sel', 'Name', 'Id', 'Version', 'Available', 'Source') -Bools @('Sel')
$script:UI.GridSearch.ItemsSource = $script:dtSearch.DefaultView
$script:UI.GridInst.ItemsSource = $script:dtInst.DefaultView
$script:UI.GridCatalog.ItemsSource = $script:dtCatalog.DefaultView

function Get-WingetPath {
    # Обычное место winget: быстрая проверка без поиска по всем путям и модулям.
    $fast = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    if (Test-Path -LiteralPath $fast) { return $fast }
    $c = Get-Command winget -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return $null
}
function Update-WingetState {
    $tb = $script:UI.TbWingetState
    if (Get-WingetPath) {
        $v = ''
        try { $v = ((& winget --version 2>$null) | Out-String).Trim() } catch {}
        $tb.Text = 'winget найден, версия ' + $v + '. Можно искать и устанавливать программы.'
        $tb.Foreground = Br '#3DDC84'
    } else {
        $tb.Text = 'winget не найден. Нажмите «Проверить / починить winget».'
        $tb.Foreground = Br '#F87171'
    }
}
function Need-Winget {
    if (Get-WingetPath) { return $true }
    Show-Msg 'winget не найден. Нажмите «Проверить / починить winget» (в Windows 10 до 1809 и на LTSC/Server его может не быть).' '' 'Warning'
    return $false
}


function Fill-WingetGrid([string]$text, $dt, [string]$mode) {
    $dt.Rows.Clear()
    $count = 0
    foreach ($x in @(ConvertTo-WingetRows -Text $text -Mode $mode)) {
        $r = $dt.NewRow()
        $r['Sel'] = $false
        $r['Name'] = $x.Name; $r['Id'] = $x.Id; $r['Version'] = $x.Version; $r['Source'] = $x.Source
        if ($dt.Columns.Contains('Available')) { $r['Available'] = $x.Available }
        [void]$dt.Rows.Add($r)
        $count++
    }
    if ($count -eq 0) {
        if ($mode -eq 'upgrade') { Show-Verdict 'ok' 'Доступных обновлений нет — все программы актуальны.' '' }
        else { Show-Verdict 'warn' 'Список пуст или не удалось разобрать вывод winget. Смотрите журнал ниже.' '' }
    }
    else { Show-Verdict 'ok' ('Найдено: ' + $count + '. Отметьте нужные галочкой.') '' }
}

function Build-InstallStep([string]$id, [string]$source) {
    $silent = [bool]$script:UI.ChkSilent.IsChecked
    $scopeIdx = [int]$script:UI.CmbScope.SelectedIndex
    $a = Build-InstallArgs -Id $id -Source $source -Silent $silent -ScopeIndex $scopeIdx
    return (S-Exe 'winget.exe' ([string[]]$a) 'utf8')
}

function Summarize-Install([string]$t, $exits, [string]$word) {
    $s = Get-InstallSummary -Text $t -Exits $exits -Word $word
    Show-Verdict $s.Level $s.Text $s.Hints
}

function Get-CheckedRows($dt, $grid) {
    $grid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true) | Out-Null
    return @($dt.Rows | Where-Object { $_['Sel'] -eq $true })
}



function Install-Checked($dt, $grid, [bool]$download) {
    if (-not (Need-Winget)) { return }
    $sel = Get-CheckedRows $dt $grid
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте галочками программы.'; return }
    $names = ($sel | ForEach-Object { [string]$_['Id'] }) -join "`r`n"
    $steps = @()
    if ($download) {
        $fd = New-Object System.Windows.Forms.FolderBrowserDialog
        $fd.Description = 'Куда сохранить установщики?'
        if ($fd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $dir = $fd.SelectedPath
        foreach ($r in $sel) {
            $id = [string]$r['Id']
            if (Test-IsStoreId $id) { continue }
            $steps += (S-Exe 'winget.exe' @('download', '--id', $id, '-e', '-d', $dir, '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') 'utf8')
        }
        if ($steps.Count -eq 0) { Show-Msg 'Для приложений Microsoft Store скачивание установщика недоступно.'; return }
        Start-WorkJob -Title ('Скачивание установщиков (' + $steps.Count + ')') -Steps $steps -SkipVerdict $true -OnDone { param($t, $x) Summarize-Install $t $x 'Скачивание' }
    } else {
        foreach ($r in $sel) {
            $src = ''; if ($r.Table.Columns.Contains('Source')) { $src = [string]$r['Source'] }
            $steps += (Build-InstallStep ([string]$r['Id']) $src)
        }
        Start-WorkJob -Title ('Установка программ (' + $steps.Count + ')') -Steps $steps -Risk 'medium' -Warn ('Будут установлены:' + "`r`n" + $names) -NoRestore $true -SkipVerdict $true -OnDone { param($t, $x) Summarize-Install $t $x 'Установка' }
    }
}

function Do-Search {
    $q = $script:UI.TbSearch.Text.Trim()
    if (-not $q) { Show-Msg 'Введите название программы, например: 7zip, firefox, vlc.'; return }
    if (-not (Need-Winget)) { return }
    Start-WorkJob -Title ('Поиск: ' + $q) -Steps @( (S-Exe 'winget.exe' @('search', $q, '--accept-source-agreements', '--disable-interactivity') 'utf8') ) -SkipVerdict $true -OnDone { param($t, $x) Fill-WingetGrid $t $script:dtSearch 'search' }
}

$script:UI.BtnWgCheck.Add_Click({
    Start-WorkJob -Title 'Проверка и починка winget' -Steps @( (S-Fn 'Invoke-WingetFix') ) -ActionId 'winget-fix' -OnDone { Update-WingetState }
})
$script:UI.BtnWgUpgradeAll.Add_Click({ Start-UpgradeAll })
$script:UI.BtnSearch.Add_Click({ Do-Search })
$script:UI.TbSearch.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Do-Search } })
$script:UI.BtnInstallSel.Add_Click({ Install-Checked $script:dtSearch $script:UI.GridSearch $false })
$script:UI.BtnDownloadSel.Add_Click({ Install-Checked $script:dtSearch $script:UI.GridSearch $true })
$script:UI.BtnShowInfo.Add_Click({
    if (-not (Need-Winget)) { return }
    $r = $script:UI.GridSearch.SelectedItem
    if ($null -eq $r) { Show-Msg 'Выберите программу в таблице (щелчок по строке).'; return }
    Start-WorkJob -Title ('Сведения: ' + $r['Id']) -Steps @( (S-Exe 'winget.exe' @('show', '--id', [string]$r['Id'], '-e', '--accept-source-agreements', '--disable-interactivity') 'utf8') ) -SkipVerdict $true
})

# --- Каталог ---
function Apply-CatFilter {
    $q = Escape-Like $script:UI.TbCatFilter.Text.Trim()
    $cat = [string]$script:UI.CmbCat.SelectedItem
    $f = @()
    if ($q) { $f += ("([Id] LIKE '%" + $q + "%' OR [Name] LIKE '%" + $q + "%' OR [Category] LIKE '%" + $q + "%')") }
    if ($cat -and $cat -ne 'Все категории') { $f += ("[Category] = '" + $cat.Replace("'", "''") + "'") }
    $script:dtCatalog.DefaultView.RowFilter = ($f -join ' AND ')
}
function Update-CatCount {
    $n = @($script:dtCatalog.Rows | Where-Object { $_['Sel'] -eq $true }).Count
    $script:UI.TbCatCount.Text = 'Отмечено: ' + $n + ' из ' + $script:dtCatalog.Rows.Count
}
function Set-Preset([string[]]$ids) {
    $script:UI.TbCatFilter.Text = ''
    $script:UI.CmbCat.SelectedIndex = 0
    foreach ($r in $script:dtCatalog.Rows) { $r['Sel'] = $false }
    $known = @{ 'smartmontools.smartmontools' = 'smartmontools: SMART из командной строки'; 'Insecure.Nmap' = 'Nmap: сканер сети и портов' }
    foreach ($id in $ids) {
        $row = $script:dtCatalog.Select("[Id] = '" + $id.Replace("'", "''") + "'") | Select-Object -First 1
        if ($null -eq $row) {
            $row = $script:dtCatalog.NewRow()
            $nm = $id; if ($known.ContainsKey($id)) { $nm = $known[$id] }
            $row['Sel'] = $false; $row['Category'] = 'Из готовых наборов'; $row['Id'] = $id; $row['Name'] = $nm
            [void]$script:dtCatalog.Rows.Add($row)
        }
        $row['Sel'] = $true
    }
    Update-CatCount
    Show-Verdict 'info' ('Набор выбран: отмечено программ ' + $ids.Count + '. Нажмите «Установить отмеченные» или посмотрите список, прокрутив таблицу.') ''
}
$script:UI.TbCatFilter.Add_TextChanged({ Apply-CatFilter })
$script:UI.CmbCat.Add_SelectionChanged({ Apply-CatFilter })
$script:dtCatalog.Add_ColumnChanged({ Update-CatCount })
$script:UI.BtnPresetAdmin.Add_Click({ Set-Preset @('7zip.7zip', 'Notepad++.Notepad++', 'Microsoft.PowerShell', 'Microsoft.WindowsTerminal', 'Microsoft.Sysinternals.Suite', 'Microsoft.Sysinternals.PsTools', 'WinSCP.WinSCP', 'PuTTY.PuTTY', 'WiresharkFoundation.Wireshark', 'Famatech.AdvancedIPScanner', 'Rufus.Rufus', 'Insecure.Nmap') })
$script:UI.BtnPresetDiag.Add_Click({ Set-Preset @('REALiX.HWiNFO', 'CrystalDewWorld.CrystalDiskInfo', 'CrystalDewWorld.CrystalDiskMark', 'CPUID.CPU-Z', 'TechPowerUp.GPU-Z', 'smartmontools.smartmontools') })
$script:UI.BtnPresetNet.Add_Click({ Set-Preset @('WinSCP.WinSCP', 'PuTTY.PuTTY', 'WiresharkFoundation.Wireshark', 'Famatech.AdvancedIPScanner', 'Insecure.Nmap') })
$script:UI.BtnPresetLibs.Add_Click({ Set-Preset @('Microsoft.VCRedist.2015+.x64', 'Microsoft.VCRedist.2015+.x86', 'Microsoft.DotNet.DesktopRuntime.8', 'Microsoft.DirectX') })
$script:UI.BtnPresetDev.Add_Click({ Set-Preset @('Git.Git', 'Microsoft.VisualStudioCode', 'Python.Python.3.12', 'OpenJS.NodeJS.LTS') })
$script:UI.BtnCatClear.Add_Click({ foreach ($r in $script:dtCatalog.Rows) { $r['Sel'] = $false }; Update-CatCount })
$script:UI.BtnCatInstall.Add_Click({ Install-Checked $script:dtCatalog $script:UI.GridCatalog $false })
$script:UI.BtnCatDownload.Add_Click({ Install-Checked $script:dtCatalog $script:UI.GridCatalog $true })

# --- Установленные и обновления ---
$script:UI.BtnListInst.Add_Click({
    if (-not (Need-Winget)) { return }
    Start-WorkJob -Title 'Список установленных программ' -Steps @( (S-Exe 'winget.exe' @('list', '--accept-source-agreements', '--disable-interactivity') 'utf8') ) -SkipVerdict $true -OnDone { param($t, $x) Fill-WingetGrid $t $script:dtInst 'list' }
})
$script:UI.BtnListUpg.Add_Click({
    if (-not (Need-Winget)) { return }
    Start-WorkJob -Title 'Доступные обновления' -Steps @( (S-Exe 'winget.exe' @('upgrade', '--accept-source-agreements', '--disable-interactivity') 'utf8') ) -SkipVerdict $true -OnDone { param($t, $x) Fill-WingetGrid $t $script:dtInst 'upgrade' }
})
$script:UI.BtnUpgSel.Add_Click({
    if (-not (Need-Winget)) { return }
    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }
    $steps = @()
    foreach ($r in $sel) {
        $a = @('upgrade', '--id', [string]$r['Id'], '-e', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        if ($script:UI.ChkSilent.IsChecked) { $a += '--silent' }
        $steps += (S-Exe 'winget.exe' ([string[]]$a) 'utf8')
    }
    Start-WorkJob -Title ('Обновление программ (' + $steps.Count + ')') -Steps $steps -Risk 'medium' -Warn 'Выбранные программы будут обновлены.' -NoRestore $true -SkipVerdict $true -OnDone { param($t, $x) Summarize-Install $t $x 'Обновление' }
})
# Полный список установленных программ из реестра (как в «Приложения» Windows): для удаления без winget.
$script:RegUninst = @{}
function Show-RegApps {
    $script:RegUninst = @{}
    $script:dtInst.Rows.Clear()
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $apps = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName -and ($_.QuietUninstallString -or $_.UninstallString) } | Sort-Object DisplayName -Unique)
    foreach ($a in $apps) {
        $cmd = if ($a.QuietUninstallString) { [string]$a.QuietUninstallString } else { [string]$a.UninstallString }
        $cmd = $cmd -replace '(?i)msiexec(\.exe)?\s+/I', 'msiexec.exe /X'
        $id = 'reg:' + $a.PSChildName
        $script:RegUninst[$id] = $cmd
        $row = $script:dtInst.NewRow()
        $row['Sel'] = $false; $row['Name'] = [string]$a.DisplayName; $row['Id'] = $id
        $row['Version'] = [string]$a.DisplayVersion; $row['Available'] = ''; $row['Source'] = 'Windows'
        [void]$script:dtInst.Rows.Add($row)
    }
    Show-Verdict 'info' ((T 'Найдено программ:') + ' ' + $apps.Count + '. ' + (T 'Отметьте ненужные галочками и нажмите «Удалить отмеченные».')) ''
}
$script:UI.BtnListReg.Add_Click({ Show-RegApps })
# Из меню «Программы»: открыть список всех программ для удаления.
function Open-Uninstall {
    Set-NavTo 'Winget'
    try { $script:UI.TabWg.SelectedIndex = 2 } catch {}
    Show-RegApps
}
$script:UI.BtnUninstSel.Add_Click({
    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }
    if (@($sel | Where-Object { -not ([string]$_['Id']).StartsWith('reg:') }).Count -gt 0 -and -not (Need-Winget)) { return }
    $names = ($sel | ForEach-Object { [string]$_['Name'] }) -join "`r`n"
    $steps = @()
    foreach ($r in $sel) {
        $id = [string]$r['Id']
        if ($id.StartsWith('reg:')) { $steps += (S-Exe 'cmd.exe' @('/c', [string]$script:RegUninst[$id]) 'oem'); continue }
        $a = @('uninstall', '--id', [string]$r['Id'], '-e', '--accept-source-agreements', '--disable-interactivity')
        if ($script:UI.ChkSilent.IsChecked) { $a += '--silent' }
        $steps += (S-Exe 'winget.exe' ([string[]]$a) 'utf8')
    }
    Start-WorkJob -Title ('Удаление программ (' + $steps.Count + ')') -Steps $steps -Risk 'high' -Warn ('Будут УДАЛЕНЫ:' + "`r`n" + $names) -NoRestore $true -SkipVerdict $true -OnDone { param($t, $x) Summarize-Install $t $x 'Удаление' }
})
$script:UI.BtnPinAdd.Add_Click({
    if (-not (Need-Winget)) { return }
    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }
    $names = ($sel | ForEach-Object { [string]$_['Name'] }) -join "`r`n"
    $steps = @($sel | ForEach-Object { S-Exe 'winget.exe' @('pin', 'add', '--id', [string]$_['Id'], '-e') 'utf8' })
    Start-WorkJob -Title ('Закрепление версий (' + $steps.Count + ')') -Steps $steps -Risk 'medium' -Warn ('Отмеченные программы перестанут предлагаться к обновлению, пока вы сами не снимете закрепление:' + "`r`n" + $names) -NoRestore $true -SkipVerdict $true -OnDone {
        param($t, $x)
        $ok = @($x | Where-Object { [int]$_.Code -eq 0 }).Count
        if ($ok -eq $x.Count) { Show-Verdict 'ok' ('Закреплено: ' + $ok + '. Эти программы больше не будут обновляться автоматически, пока вы не снимете закрепление.') '' }
        else { Show-Verdict 'warn' ('Закреплено ' + $ok + ' из ' + $x.Count + '. Подробности - в журнале.') '' }
    }
})
$script:UI.BtnPinRemove.Add_Click({
    if (-not (Need-Winget)) { return }
    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }
    $steps = @($sel | ForEach-Object { S-Exe 'winget.exe' @('pin', 'remove', '--id', [string]$_['Id'], '-e') 'utf8' })
    Start-WorkJob -Title ('Снятие закрепления (' + $steps.Count + ')') -Steps $steps -SkipVerdict $true -OnDone {
        param($t, $x)
        $ok = @($x | Where-Object { [int]$_.Code -eq 0 }).Count
        Show-Verdict 'ok' ('Снято закреплений: ' + $ok + ' из ' + $x.Count + '. Если версии не было закреплено - это не ошибка.') ''
    }
})
$script:UI.BtnExport.Add_Click({
    if (-not (Need-Winget)) { return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'Список программ winget (*.json)|*.json'; $dlg.FileName = 'apps.json'
    if ($dlg.ShowDialog() -ne $true) { return }
    Start-WorkJob -Title 'Сохранение списка программ' -Steps @( (S-Exe 'winget.exe' @('export', '-o', $dlg.FileName, '--accept-source-agreements', '--disable-interactivity') 'utf8') )
})
$script:UI.BtnImport.Add_Click({
    if (-not (Need-Winget)) { return }
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Список программ winget (*.json)|*.json'
    if ($dlg.ShowDialog() -ne $true) { return }
    Start-WorkJob -Title 'Установка программ из файла' -Steps @( (S-Exe 'winget.exe' @('import', '-i', $dlg.FileName, '--ignore-unavailable', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') 'utf8') ) -Risk 'medium' -Warn 'Будут установлены все программы из выбранного файла.' -NoRestore $true
})

# ------------------------------------------------------------------------------------
#  Вкладка «Справочник ошибок»
# ------------------------------------------------------------------------------------
$script:UI.GridErr.ItemsSource = $script:dtErr.DefaultView
function Apply-ErrFilter {
    $q = Escape-Like $script:UI.TbErrFilter.Text.Trim()
    $g = [string]$script:UI.CmbErrGroup.SelectedItem
    $f = @()
    if ($q) { $f += ("([Code] LIKE '%" + $q + "%' OR [Meaning] LIKE '%" + $q + "%' OR [Action] LIKE '%" + $q + "%')") }
    if ($g -and $g -ne 'Все группы') { $f += ("[Group] = '" + $g.Replace("'", "''") + "'") }
    $script:dtErr.DefaultView.RowFilter = ($f -join ' AND ')
}
$script:UI.TbErrFilter.Add_TextChanged({ Apply-ErrFilter })
$script:UI.CmbErrGroup.Add_SelectionChanged({ Apply-ErrFilter })
$script:UI.BtnErrParse.Add_Click({
    $t = $script:UI.TbErrPaste.Text
    if (-not $t.Trim()) { Show-Msg 'Вставьте текст ошибки в поле выше.'; return }
    $h = @(Find-ErrorHints $t 8)
    if ($h.Count -eq 0) { $script:UI.TbErrResult.Text = 'Известных кодов в тексте не найдено. Введите слово из сообщения в строку поиска вверху.' }
    else { $script:UI.TbErrResult.Text = ($h -join "`r`n`r`n") }
})

# ------------------------------------------------------------------------------------
#  Вкладка «Команды Win+R»
# ------------------------------------------------------------------------------------
$script:UI.GridWinR.ItemsSource = $script:dtWinR.DefaultView
function Apply-RFilter {
    $q = Escape-Like $script:UI.TbRFilter.Text.Trim()
    $g = [string]$script:UI.CmbRGroup.SelectedItem
    $f = @()
    if ($q) { $f += ("([Command] LIKE '%" + $q + "%' OR [Description] LIKE '%" + $q + "%')") }
    if ($g -and $g -ne 'Все разделы') { $f += ("[Group] = '" + $g.Replace("'", "''") + "'") }
    $script:dtWinR.DefaultView.RowFilter = ($f -join ' AND ')
}
function Invoke-RunCommand([string]$cmd, [bool]$admin) {
    $c = $cmd.Trim()
    if ($c -match '^(shutdown|logoff|tsdiscon)\b' -or $c -match 'LockWorkStation') {
        if (-not (Confirm-Msg ('Команда «' + $c + '» завершит или заблокирует сеанс/компьютер. Сохраните работу. Продолжить?'))) { return }
    }
    try {
        $arg = '--headless cmd.exe /c start "" ' + $c
        if ($admin) { Start-Process -FilePath 'conhost.exe' -ArgumentList $arg -Verb RunAs -WindowStyle Hidden }
        else { Start-Process -FilePath 'conhost.exe' -ArgumentList $arg -WindowStyle Hidden -WorkingDirectory $env:USERPROFILE }
        Append-Log ('Запущено: ' + $c)
    } catch { Append-Log ('Не удалось запустить: ' + $c + ' - ' + $_.Exception.Message) }
}
function Get-SelR {
    $r = $script:UI.GridWinR.SelectedItem
    if ($null -eq $r) { Show-Msg 'Выберите команду в списке.'; return $null }
    return $r
}
$script:UI.TbRFilter.Add_TextChanged({ Apply-RFilter })
$script:UI.CmbRGroup.Add_SelectionChanged({ Apply-RFilter })
$script:UI.BtnRRun.Add_Click({
    $r = Get-SelR; if ($null -eq $r) { return }
    if ([string]$r['Can'] -ne 'Y') { Show-Msg 'Эту команду нужно сначала дополнить своими значениями (в ней есть <...>) или она состоит из нескольких команд. Нажмите «Копировать команду».' '' 'Information'; return }
    Invoke-RunCommand ([string]$r['Command']) $false
})
$script:UI.BtnRAdmin.Add_Click({
    $r = Get-SelR; if ($null -eq $r) { return }
    if ([string]$r['Can'] -ne 'Y') { Show-Msg 'Эту команду нужно сначала дополнить своими значениями. Нажмите «Копировать команду».' '' 'Information'; return }
    Invoke-RunCommand ([string]$r['Command']) $true
})
$script:UI.BtnRCopy.Add_Click({
    $r = Get-SelR; if ($null -eq $r) { return }
    [System.Windows.Clipboard]::SetText([string]$r['Command'])
    Set-Status 'Команда скопирована в буфер обмена.'
})

# ------------------------------------------------------------------------------------
#  Журнал
# ------------------------------------------------------------------------------------
$script:UI.BtnStop.Add_Click({
    $j = $script:Job
    if ($null -eq $j -or $j.Done) { return }
    if (-not (Confirm-Msg 'Остановить задачу? Запущенные проверки (DISM, SFC, CHKDSK) будут прерваны. Это безопасно: их можно запустить ещё раз позже.')) { return }
    Request-JobStop
})
$script:UI.BtnLogClear.Add_Click({ $script:UI.TbLog.Clear(); if ($script:WebView) { try { $script:WebView.Clear() } catch {} } })
$script:UI.BtnLogCopy.Add_Click({ [System.Windows.Clipboard]::SetText($script:UI.TbLog.Text); Set-Status 'Журнал скопирован.' })
$script:UI.BtnLogFolder.Add_Click({ try { Start-Process explorer.exe -ArgumentList ('"' + $script:LogDir + '"') } catch {} })


# ------------------------------------------------------------------------------------
#  Отчёт об ошибке (для отправки разработчику)
# ------------------------------------------------------------------------------------
function New-BugReport {
    try {
        $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
        $tmp = Join-Path $env:TEMP ('Supernova_report_' + $ts)
        [void](New-Item -ItemType Directory -Force -Path $tmp)
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add('Supernova ' + $script:AppVersion)
        [void]$lines.Add('Date: ' + (Get-Date).ToString('s'))
        try {
            $os = Get-CimInstance Win32_OperatingSystem
            [void]$lines.Add('OS: ' + $os.Caption + ' ' + $os.Version + ' build ' + $os.BuildNumber + ' ' + $os.OSArchitecture)
        } catch {}
        [void]$lines.Add('Culture: ' + (Get-Culture).Name + '; UI culture: ' + (Get-UICulture).Name)
        [void]$lines.Add('PowerShell: ' + $PSVersionTable.PSVersion + '; CLR: ' + $PSVersionTable.CLRVersion)
        [void]$lines.Add('Admin: ' + $script:IsAdmin)
        $wgv = ''
        if (Get-WingetPath) { try { $wgv = ((& winget --version 2>$null) | Out-String).Trim() } catch {} }
        [void]$lines.Add('winget: ' + $wgv)
        if ($null -ne $script:Job) {
            [void]$lines.Add('Last task: ' + $script:Job.Title + ' (id ' + $script:Job.ActionId + ')')
            $codes = @($script:Job.Exits | ForEach-Object { [string]$_.Code }) -join ', '
            [void]$lines.Add('Exit codes: ' + $codes)
        }
        Set-Content -Path (Join-Path $tmp 'info.txt') -Value (Protect-Text ($lines -join "`r`n")) -Encoding UTF8
        $log = ''
        Flush-LogFile
        if (Test-Path $script:LogFile) { $log = (Get-Content -Path $script:LogFile -Tail 500 -Encoding UTF8) -join "`r`n" }
        Set-Content -Path (Join-Path $tmp 'log_tail.txt') -Value (Protect-Text $log) -Encoding UTF8
        if ($null -ne $script:Job) {
            Set-Content -Path (Join-Path $tmp 'last_task_output.txt') -Value (Protect-Text $script:Job.Text.ToString()) -Encoding UTF8
        }
        $desk = [Environment]::GetFolderPath('Desktop')
        $zip = Join-Path $desk ('Supernova_report_' + $ts + '.zip')
        Compress-Archive -Path (Join-Path $tmp '*') -DestinationPath $zip -Force
        Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
        Append-Log ('Отчёт об ошибке сохранён: ' + $zip)
        Show-Msg ('Отчёт сохранён на рабочем столе:' + "`r`n" + $zip + "`r`n`r`nВ нём: версия программы, сведения о системе, последние строки журнала и вывод последней задачи. Имя пользователя, имя ПК, IP- и MAC-адреса заменены. Откройте архив и проверьте содержимое перед отправкой.")
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $zip + '"')
    } catch {
        Show-Msg ('Не удалось создать отчёт: ' + $_.Exception.Message) '' 'Warning'
    }
}
$script:UI.BtnReport.Add_Click({ New-BugReport })

# ------------------------------------------------------------------------------------
#  Переключение разделов
# ------------------------------------------------------------------------------------
$script:Panels = @{
    Simple = $script:UI.P_Simple; Home = $script:UI.P_Home; Fix = $script:UI.P_Fix; Disks = $script:UI.P_Disks; Print = $script:UI.P_Print
    Winget = $script:UI.P_Winget; Err = $script:UI.P_Err; WinR = $script:UI.P_WinR; Net = $script:UI.P_Net
    Overview = $script:UI.P_Overview; Tools = $script:UI.P_Tools; Log = $script:UI.P_Log
}
$script:Loaded = @{}
$script:PrevNav = 'Overview'
# Повторное нажатие на «Журнал» закрывает журнал: возврат на страницу, где был пользователь.
function Switch-LogPage {
    $cur = $null; try { $cur = [string]$script:UI.Nav.SelectedItem.Tag } catch {}
    if ($cur -eq 'Log') { $back = [string]$script:PrevNav; if (-not $back -or $back -eq 'Log') { $back = 'Overview' }; Set-NavTo $back } else { Set-NavTo 'Log' }
}
$script:UI.Nav.Add_PreviewMouseLeftButtonDown({
    param($s, $e)
    try {
        $it = [System.Windows.Controls.ItemsControl]::ContainerFromElement($s, $e.OriginalSource)
        if ($it -and $it.IsSelected -and [string]$it.Tag -eq 'Log') { $e.Handled = $true; Switch-LogPage }
    } catch {}
})
$script:UI.Nav.Add_SelectionChanged({
    param($s, $e)
    try { foreach ($r in $e.RemovedItems) { if ([string]$r.Tag -and [string]$r.Tag -ne 'Log') { $script:PrevNav = [string]$r.Tag } } } catch {}
    $sel = $script:UI.Nav.SelectedItem
    if ($null -eq $sel) { return }
    $tag = [string]$sel.Tag
    # «Диагностика» в меню: в простом режиме это простой помощник, в Pro - главная Pro со всеми плитками.
    if ($tag -eq 'Diag') { if ($script:Mode -eq 'pro') { $tag = 'Home' } else { $tag = 'Simple' } }
    foreach ($k in @($script:Panels.Keys)) {
        if ($k -eq $tag) { $script:Panels[$k].Visibility = 'Visible' } else { $script:Panels[$k].Visibility = 'Collapsed' }
    }
    try { Update-Greeting } catch {}
    if (-not $script:Loaded.ContainsKey($tag)) {
        $script:Loaded[$tag] = $true
        try {
            switch ($tag) {
                'Disks'  { Refresh-Disks }
                'Print'  { Refresh-Printers; Refresh-Drivers }
                'Winget' { Update-WingetState; Update-CatCount }
                'Home'   { if ($script:StartupDone -and -not $script:HomeReady) { $script:HomeReady = $true; Update-HomeInfo } }
                'Overview' { try { Update-Overview } catch {} }
                'Fix'    { if (-not $script:FixReady) { $script:FixReady = $true; Build-FixList } }
                'Net'    { try { Update-NetSchedText } catch {}; if (-not $script:NetAutoRun -and -not $script:UI.TbNetIps.Text.Trim() -and -not ($script:Job -and -not $script:Job.Done)) { Start-NetAutoScan } }
            }
        } catch { Append-Log ('Ошибка загрузки раздела: ' + $_.Exception.Message) }
    }
})

function Set-NavTo([string]$key) {
    if ($script:Mode -eq 'simple' -and $key -notin @('Simple', 'Overview', 'Diag', 'Tools', 'Log')) {
        Set-AppMode 'pro'
    }
    foreach ($item in $script:UI.Nav.Items) {
        if ([string]$item.Tag -eq $key) { $script:UI.Nav.SelectedItem = $item; return }
    }
}

# Кнопки "Исправить"/"Перейти" в списке быстрой диагностики создаются динамически для каждой
# строки (через шаблон данных), поэтому у них нет уникальных имён и нельзя подписаться на клик
# каждой кнопки по отдельности. Вместо этого один обработчик ставится на сам список и ловит
# всплывающее (bubbling) событие клика от любой кнопки внутри него - это обычный приём WPF.
$script:ChecksClick = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    $btn = $e.OriginalSource
    if ($btn -isnot [System.Windows.Controls.Button]) { return }
    $aid = [string]$btn.Tag
    if (-not $aid) { return }
    $title = ''; try { $title = [string]$btn.DataContext['Title'] } catch {}
    Invoke-NextStep $aid $title
}
$script:UI.LbChecks.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:ChecksClick)
$script:UI.LbChecksSimple.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:ChecksClick)
$script:UI.IcProblems.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:ChecksClick)
Mark-Boot '63'
