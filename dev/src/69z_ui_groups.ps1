# ------------------------------------------------------------------------------------
#  Плитки-группы режима Pro
# ------------------------------------------------------------------------------------
#  Чтобы в режиме Pro не было слишком много плиток, близкие по смыслу собраны в 8 групп.
#  Плитка-группа открывает небольшое меню, а пункты меню запускают те же действия, что и
#  прежние отдельные плитки. Сами прежние плитки остаются в разметке (скрыты), поэтому их
#  обработчики не меняются: пункт меню просто «нажимает» нужную скрытую кнопку.

# Программно нажать существующую (возможно, скрытую) плитку - выполняется её обычный обработчик.
function Invoke-TileClick($btn) {
    if ($null -eq $btn) { return }
    try { $btn.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent, $btn))) } catch {}
}

# Показать меню группы: $items - массив @{ Label; Sub; Act = { ... } }.
function Show-TileMenu([string]$title, $items) {
    # Самопроверка: запоминаем, что меню открылось бы, но окно не показываем.
    if ($null -ne $script:TileMenuProbe) { [void]$script:TileMenuProbe.Add($title + ':' + @($items).Count); return }
    $items = @($items)
    $h = 150 + $items.Count * 70
    if ($h -gt 760) { $h = 760 }
    $win = New-DarkWindow $title 470 $h
    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Margin = '20'
    $sp = New-Object System.Windows.Controls.StackPanel
    $tt = New-Tb $title 18 '#3DDC84' $true; $tt.HorizontalAlignment = 'Center'; $tt.TextAlignment = 'Center'; [void]$sp.Children.Add($tt)
    $hint = New-Tb 'Выберите действие:' 12 '#8C9A93'; $hint.Margin = '0,4,0,4'; $hint.HorizontalAlignment = 'Center'; $hint.TextAlignment = 'Center'; [void]$sp.Children.Add($hint)
    foreach ($it in $items) {
        $b = New-Object System.Windows.Controls.Button
        try { $b.Style = $script:Window.FindResource('BtnGhost') } catch {}
        $b.HorizontalContentAlignment = 'Center'; $b.HorizontalAlignment = 'Stretch'
        $b.Padding = '14,10'; $b.Margin = '0,8,0,0'
        $inner = New-Object System.Windows.Controls.StackPanel; $inner.HorizontalAlignment = 'Center'
        $lb = New-Tb ([string]$it.Label) 15 '#E6EFEA' $true; $lb.HorizontalAlignment = 'Center'; $lb.TextAlignment = 'Center'; [void]$inner.Children.Add($lb)
        if ($it.Sub) { $sub = New-Tb ([string]$it.Sub) 12 '#8C9A93'; $sub.Margin = '0,2,0,0'; $sub.HorizontalAlignment = 'Center'; $sub.TextAlignment = 'Center'; [void]$inner.Children.Add($sub) }
        $b.Content = $inner
        $b.Tag = $it.Act
        $b.Add_Click({
            param($s, $e)
            $act = $s.Tag; $s.Tag = $null
            try { $script:TileMenuWin.Close() } catch {}
            if ($act) { & $act }
        })
        [void]$sp.Children.Add($b)
    }
    $sv.Content = $sp; $win.Content = $sv
    $script:TileMenuWin = $win
    [void]$win.ShowDialog()
}

# --- Обработчики плиток-групп -------------------------------------------------------

$script:UI.BtnGrpSettings.Add_Click({
    Show-TileMenu 'Настройки' @(
        @{ Label = 'Настройки'; Sub = 'тема оформления и прочее'; Act = { Invoke-TileClick $script:UI.BtnTheme } }
        @{ Label = 'Проверка раз в неделю'; Sub = 'автопроверка по расписанию'; Act = { Invoke-TileClick $script:UI.BtnSimpleAutoCheck } }
        @{ Label = 'Обновление Supernova'; Sub = 'проверить новую версию'; Act = { Invoke-TileClick $script:UI.BtnSimpleUpdate } }
        @{ Label = 'Значок у часов'; Sub = 'сворачивать в область уведомлений'; Act = { Invoke-TileClick $script:UI.BtnTray } }
        @{ Label = 'Установить на этот ПК'; Sub = 'добавить в меню «Пуск»'; Act = { Invoke-TileClick $script:UI.BtnInstallSelf } }
    )
})

$script:UI.BtnGrpReports.Add_Click({
    Show-TileMenu 'Отчёты' @(
        @{ Label = 'Копировать отчёт'; Sub = 'результаты проверки в буфер обмена'; Act = { Invoke-TileClick $script:UI.BtnCopyChecks } }
        @{ Label = 'Сохранить отчёт'; Sub = 'в файл на рабочий стол'; Act = { Invoke-TileClick $script:UI.BtnSaveReport } }
        @{ Label = 'Отчёты в Telegram'; Sub = 'присылать оценку ПК в чат'; Act = { Invoke-TileClick $script:UI.BtnTelegram } }
    )
})

$script:UI.BtnGrpBackup.Add_Click({
    Show-TileMenu 'Резервные копии' @(
        @{ Label = 'Копия моих файлов'; Sub = 'документы, фото, рабочий стол'; Act = { Invoke-TileClick $script:UI.BtnSimpleBackup } }
        @{ Label = 'Копия драйверов'; Sub = 'сохранить драйверы этого ПК'; Act = { Invoke-TileClick $script:UI.BtnSimpleDrivers } }
        @{ Label = 'Переезд'; Sub = 'перенос данных на другой ПК'; Act = { Invoke-TileClick $script:UI.BtnMove } }
    )
})

$script:UI.BtnGrpRestore.Add_Click({
    Show-TileMenu 'Откат изменений' @(
        @{ Label = 'Точка восстановления'; Sub = 'сохранить текущее состояние системы'; Act = { Invoke-TileClick $script:UI.BtnRestorePoint } }
        @{ Label = 'Отменить изменения'; Sub = 'вернуть ПК к состоянию до изменений'; Act = { Invoke-TileClick $script:UI.BtnProUndo } }
    )
})

$script:UI.BtnGrpApps.Add_Click({
    Show-TileMenu 'Программы' @(
        @{ Label = 'Базовые программы'; Sub = 'установить нужный набор'; Act = { Invoke-TileClick $script:UI.BtnSimpleApps } }
        @{ Label = 'Обновить программы'; Sub = 'обновить всё установленное'; Act = { Invoke-TileClick $script:UI.BtnSimpleUpdateApps } }
        @{ Label = 'Удалить программы'; Sub = 'список всех программ, отметить и удалить'; Act = { Open-Uninstall } }
        @{ Label = 'Чистый реестр'; Sub = 'убрать записи уже удалённых программ, с копией'; Act = { Invoke-FixAction 'clean-registry' } }
    )
})

$script:UI.BtnGrpInfo.Add_Click({
    Show-TileMenu 'Сведения о ПК' @(
        @{ Label = 'Сведения о ПК'; Sub = 'характеристики компьютера'; Act = { Invoke-TileClick $script:UI.BtnSimpleHardware } }
        @{ Label = 'Паспорт компьютера'; Sub = 'карточка ПК для учёта'; Act = { Invoke-TileClick $script:UI.BtnPassport } }
    )
})

$script:UI.BtnGrpWizards.Add_Click({
    Show-TileMenu 'Мастера: решение проблем' @(
        @{ Label = 'ПК тормозит'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-slow' } }
        @{ Label = 'Нет интернета'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-noinet' } }
        @{ Label = 'Не печатает'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-noprint' } }
        @{ Label = 'Не обновляется Windows'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-noupdate' } }
        @{ Label = 'Не работает «Пуск»'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-nostart' } }
        @{ Label = 'Мало места'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-nospace' } }
        @{ Label = 'Синий экран'; Sub = 'мастер по шагам'; Act = { Start-Wizard 'wiz-bsod' } }
    )
})

$script:UI.BtnGrpRecovery.Add_Click({
    Show-TileMenu 'Восстановление' @(
        @{ Label = 'Восстановление при загрузке'; Sub = 'меню восстановления Windows'; Act = { Invoke-TileClick $script:UI.BtnRecovery } }
        @{ Label = 'Сетевая загрузка'; Sub = 'переустановка Windows по сети'; Act = { Invoke-TileClick $script:UI.BtnPxe } }
    )
})
