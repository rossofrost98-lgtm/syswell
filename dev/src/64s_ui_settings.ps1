# ------------------------------------------------------------------------------------
#  Настройки (шестерёнка), помощь и FAQ, обучение при первом запуске
# ------------------------------------------------------------------------------------
$script:SetSections = @(
    @('general', [string][char]0xE771, 'Общие'),
    @('notify', [string][char]0xEA8F, 'Уведомления'),
    @('updates', [string][char]0xE895, 'Обновления'),
    @('security', [string][char]0xE72E, 'Безопасность'),
    @('data', [string][char]0xE8B7, 'Данные и журналы'),
    @('extra', [string][char]0xE90F, 'Дополнительно'),
    @('help', [string][char]0xE897, 'Помощь и FAQ'),
    @('about', [string][char]0xE946, 'О программе')
)
$script:Faq = @(
    @('С чего начать?', 'Нажмите большую зелёную кнопку «Проверить компьютер». За минуту Supernova проверит диски, память, интернет, обновления и службы и покажет оценку из 100. Проверка ничего не меняет.'),
    @('Что значат цвета?', 'Зелёный - всё в порядке. Оранжевый - замечание, стоит посмотреть. Красный - проблема. Рядом с проблемой есть кнопка, которая её исправляет, а «Исправить всё» исправит всё по очереди.'),
    @('Это безопасно? Можно ли отменить?', 'Перед изменениями Supernova создаёт точку восстановления Windows. Последнее действие можно отменить кнопкой «Отменить это действие», а все изменения за день - плиткой «Отменить изменения». Опасные действия (удаление программ, перезагрузка) Supernova сначала спрашивает.'),
    @('Что делать, если что-то не работает?', 'Нажмите «Что-то не работает» и выберите, что случилось: тормозит, нет интернета, не печатает, синий экран. Supernova пойдёт по шагам от простого к сложному и после каждого шага спросит, помогло ли.'),
    @('Чем простой режим отличается от Pro?', 'В простом режиме только большие кнопки и безопасные действия. Pro открывает все инструменты: диски, принтеры, сеть и обслуживание ПК, программы, реестр, «Переезд», паспорт компьютера. Переключаются они кнопкой внизу меню.'),
    @('Зачем права администратора?', 'Проверять компьютер можно без них. Исправления Windows (SFC, DISM, сброс сети и обновлений) требуют прав администратора: Supernova сама попросит их, когда они понадобятся.'),
    @('Как обновляется программа?', 'Supernova проверяет обновления при запуске и ставит их сам. Каждое обновление подписано, поэтому подменить его нельзя. Если новая версия не запустится, Supernova вернёт прошлую.'),
    @('Как переустановить Windows и ничего не потерять?', 'В режиме Pro откройте «Переезд», нажмите «Сохранить» и выберите флешку или другой диск. После переустановки запустите Supernova и нажмите «Вернуть всё».'),
    @('Где журнал и как сообщить об ошибке?', 'Внизу окна - журнал. Кнопка «Сообщить об ошибке» соберёт сведения для мастера, «Папка журналов» откроет все журналы.'),
    @('Кто сделал эту программу?', 'Supernova создала Альберт Краснов: программа для проверки и ремонта Windows 10 и 11, чтобы обычный человек мог сам решить частые проблемы, а мастер - обслуживать много компьютеров сразу.')
)

# «Что нового» по версиям: whatsnew.txt разбит заголовками «## 2.1.0».
# $since - версия, которая стояла раньше: показываем только то, что вышло после неё (пусто - всё).
function Get-WhatsNewText([string]$since = '') {
    $sv = $null; if ($since) { try { $sv = [version]$since } catch {} }
    $cv = $null; try { $cv = [version]$script:AppVersion } catch {}
    $out = New-Object System.Collections.ArrayList; $take = $true; $any = $false
    foreach ($ln in ([string]$script:WhatsNew -split "`r?`n")) {
        $t = $ln.Trim(); if (-not $t) { continue }
        if ($t -match '^##\s*([0-9.]+)') {
            $v = $null; try { $v = [version]$Matches[1] } catch {}
            $take = ($null -eq $v) -or ((-not $sv -or $v -gt $sv) -and (-not $cv -or $v -le $cv))
            if ($take) { if ($out.Count) { [void]$out.Add('') }; [void]$out.Add((T 'Версия') + ' ' + $Matches[1] + ':'); $any = $true }
            continue
        }
        if ($take) { [void]$out.Add([string][char]0x2022 + ' ' + (T $t)) }
    }
    return ($out -join "`r`n")
}
function New-SetRow([string]$title, [string]$sub, $control) {
    $row = New-Object System.Windows.Controls.Border; $row.BorderBrush = Br '#14FFFFFF'; $row.BorderThickness = '0,0,0,1'; $row.Padding = '0,14'
    $dp = New-Object System.Windows.Controls.DockPanel
    if ($control) { [System.Windows.Controls.DockPanel]::SetDock($control, 'Right'); $control.VerticalAlignment = 'Center'; $control.Margin = '16,0,0,0'; [void]$dp.Children.Add($control) }
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.VerticalAlignment = 'Center'
    [void]$sp.Children.Add((New-Tb (T $title) 14 '#E6EFEA'))
    if ($sub) { $s = New-Tb (T $sub) 12 '#7F9A8B'; $s.Margin = '0,2,0,0'; [void]$sp.Children.Add($s) }
    [void]$dp.Children.Add($sp); $row.Child = $dp
    return $row
}
function New-SetCheck([string]$key, [bool]$on) {
    $cb = New-Object System.Windows.Controls.CheckBox; $cb.IsChecked = $on; $cb.Tag = $key
    $cb.Add_Click({ Set-SetOption ([string]$this.Tag) ([bool]$this.IsChecked) })
    return $cb
}
function New-SetChoice([string]$key, [object[]]$opts, [string]$cur) {
    # Выбор из нескольких вариантов: кнопки, выбранная зелёная.
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    foreach ($o in $opts) {
        $b = New-DlgButton (T $o[1]); $b.Margin = '4,0,0,0'; $b.Padding = '12,5'; $b.Tag = $key + '|' + $o[0]
        if ($o[0] -eq $cur) { try { $b.Style = $script:Window.FindResource('BtnGreen') } catch {} }
        $b.Add_Click({
            $kv = ([string]$this.Tag).Split('|')
            foreach ($x in $this.Parent.Children) { try { $x.Style = $script:Window.FindResource($(if ($x -eq $this) { 'BtnGreen' } else { 'BtnGhost' })) } catch {} }
            Set-SetOption $kv[0] $kv[1]
        })
        [void]$sp.Children.Add($b)
    }
    return $sp
}
function New-SetButton([string]$text, [string]$tag, [string]$style = 'BtnGhost') {
    $b = New-DlgButton (T $text) $style; $b.Margin = '0,0,8,8'; $b.Tag = $tag
    $b.Add_Click({ Invoke-SetButton ([string]$this.Tag) })
    return $b
}
function Test-TrayOn {
    # Значок включён у этого человека (HKCU) или для всех (HKLM), и человек его не выключал (флажок TrayOff).
    try { if ((Get-ItemProperty -Path 'HKCU:\Software\Supernova' -Name 'TrayOff' -ErrorAction Stop).TrayOff -eq 1) { return $false } } catch {}
    foreach ($k in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run') {
        try { if ((Get-ItemProperty -Path $k -Name 'Supernova tray' -ErrorAction Stop).'Supernova tray') { return $true } } catch {}
    }
    return $false
}
function Test-WeeklyOn { try { return [bool](Get-ScheduledTask -TaskName 'Supernova weekly check' -ErrorAction Stop) } catch { return $false } }

function Set-SetOption([string]$key, $val) {
    # Всё применяется сразу; тема, шрифт и анимация - после перезапуска (появляется кнопка).
    switch ($key) {
        'Theme' {
            $prevTh = [string](Get-Cfg)['Theme']; if (-not $prevTh) { $prevTh = 'dark' }
            if ($prevTh -eq [string]$val) { return }
            Set-CfgValue 'Theme' $val
            # Тема меняется сразу: Supernova быстро перезапускается и снова открывает настройки.
            if ($script:Job -and -not $script:Job.Done) { Show-SetRestart; return }
            if ($script:SetW) { try { $script:SetW.Win.Close() } catch {} }
            Restart-Self 'settings'
        }
        'Icons' { Set-CfgValue 'Icons' $val; try { Set-IconStyle ([string]$val -eq 'plain') } catch {} }
        'Bg' { Set-CfgValue 'Bg' $val; $script:Bg = [string]$val; $script:BgPlain = $script:HighContrast -or $val -eq 'plain'; try { Show-Nebula } catch {} }
        'BigFont' { Set-CfgValue 'BigFont' $val; Show-SetRestart }
        'Anim' { Set-CfgValue 'Anim' $val; Show-SetRestart }
        'Voice' { Set-CfgValue 'Voice' $val; $script:Voice = [bool]$val }
        'StartMode' { Set-CfgValue 'StartMode' $val }
        'Tray' { if ([bool]$val -ne (Test-TrayOn)) { try { Switch-Tray } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } } }
        'TrayTg' { Set-CfgValue 'TrayTg' $val }
        'Weekly' { if ([bool]$val -ne (Test-WeeklyOn)) { try { Switch-AutoCheck } catch {} } }
        'AutoUpdate' { Set-CfgValue 'AutoUpdate' $val }
        'RestorePoint' { Set-CfgValue 'RestorePoint' $val; try { $script:UI.ChkRestore.IsChecked = [bool]$val } catch {} }
    }
}
function Show-SetRestart {
    $s = $script:SetW; if (-not $s) { return }
    $s.Restart.Visibility = 'Visible'
}
function Invoke-SetButton([string]$tag) {
    $s = $script:SetW
    switch ($tag) {
        'telegram' { try { Show-TelegramDialog } catch {} }
        'checkupd' { if ($s) { $s.Win.Close() }; try { Start-UpdateCheck } catch {} }
        'whatsnew' { Show-SwDialog $null ('Supernova ' + $script:AppVersion + "`r`n`r`n" + (Get-WhatsNewText '')) (T 'Что нового') 'OK' 'Information' | Out-Null }
        'undo' { if ($s) { $s.Win.Close() }; try { Invoke-FixAction 'undo-today' } catch {} }
        'logs' { try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:LogDir + '"') } catch {} }
        'regbak' { $d = Join-Path $env:SUPERNOVA_ROOT 'Supernova\reg-backup'; [void](New-Item -ItemType Directory -Force -Path $d); try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $d + '"') } catch {} }
        'cfgdir' { $d = Join-Path $env:SUPERNOVA_ROOT 'Supernova'; try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $d + '"') } catch {} }
        'reset' {
            if ((Show-SwDialog $null (T 'Сбросить все настройки Supernova (тема, уведомления, Telegram, сеть)? Программа перезапустится.') (T 'Сброс настроек') 'YesNo' 'Warning') -ne 'Yes') { return }
            try { Remove-Item -LiteralPath $script:CfgPath -Force -ErrorAction Stop } catch {}
            if ($s) { $s.Win.Close() }; Restart-Self
        }
        'stress' { if ($s) { $s.Win.Close() }; try { Show-StressTest } catch {} }
        'sign' { if ($s) { $s.Win.Close() }; try { Open-SignTool } catch {} }
        'tour' { if ($s) { $s.Win.Close() }; [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { try { Start-Tour } catch {} }) }
        'page' { try { Start-Process -FilePath 'https://github.com/rossofrost98-lgtm/syswell' } catch {} }
        # Сайт программы (GitHub Pages, папка site/ в репозитории); язык сайта как у интерфейса.
        'site' { try { Start-Process -FilePath ('https://rossofrost98-lgtm.github.io/syswell/?lang=' + $(if ($script:Lang -in 'en', 'kk') { $script:Lang } else { 'ru' })) } catch {} }
        { $_ -in 'legal-eula', 'legal-privacy', 'legal-3p' } {
            # Юридические документы лежат в репозитории (docs/legal); английская версия для интерфейса на английском.
            $sfx = $(if ($script:Lang -eq 'en') { '.en.md' } else { '.ru.md' })
            $doc = @{ 'legal-eula' = 'EULA' + $sfx; 'legal-privacy' = 'PRIVACY' + $sfx; 'legal-3p' = 'THIRD_PARTY_NOTICES.md' }[$tag]
            try { Start-Process -FilePath ('https://github.com/rossofrost98-lgtm/syswell/blob/main/docs/legal/' + $doc) } catch {}
        }
        'restart' { if ($s) { $s.Win.Close() }; if ($script:Job -and -not $script:Job.Done) { Show-Msg (T 'Дождитесь окончания текущей задачи, потом перезапустите программу.'); return }; Restart-Self }
    }
}

function Build-SetSection([string]$id) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $title = ($script:SetSections | Where-Object { $_[0] -eq $id } | Select-Object -First 1)[2]
    $h = New-Tb (T $title) 22 '#F2FBF6' $true; $h.Margin = '0,0,0,12'; [void]$sp.Children.Add($h)
    $c = Get-Cfg
    switch ($id) {
        'general' {
            [void]$sp.Children.Add((New-SetRow 'Тема' 'меняется сразу, Supernova перезапустится за пару секунд' (New-SetChoice 'Theme' @(@('dark', 'Тёмная'), @('light', 'Светлая'), @('system', 'Как в Windows')) $(if ([string](Get-Cfg)['Theme'] -eq 'system') { 'system' } elseif ($script:Theme -eq 'light') { 'light' } else { 'dark' }))))
            $bgOpts = @(@('nebula', 'Туманность'), @('plain', 'Строгий'))
            $bgCur = $script:Bg; if ($bgCur -ne 'plain') { $bgCur = 'nebula' }
            [void]$sp.Children.Add((New-SetRow 'Фон' 'живая туманность или строгий неподвижный фон' (New-SetChoice 'Bg' $bgOpts $bgCur)))
            [void]$sp.Children.Add((New-SetRow 'Значки' 'цветные по смыслу или обычные, одного цвета' (New-SetChoice 'Icons' @(@('color', 'Цветные'), @('plain', 'Обычные')) $(if ($script:IconsPlain) { 'plain' } else { 'color' }))))
            [void]$sp.Children.Add((New-SetRow 'Крупный шрифт' 'для тех, кому мелко' (New-SetCheck 'BigFont' ([bool]$c['BigFont']))))
            [void]$sp.Children.Add((New-SetRow 'Анимация «паутина»' 'журнал и окна-вопросы с живым фоном' (New-SetCheck 'Anim' ($c['Anim'] -ne $false))))
            [void]$sp.Children.Add((New-SetRow 'Озвучивать результаты' 'Supernova прочитает итог вслух' (New-SetCheck 'Voice' ([bool]$c['Voice']))))
            $sm = [string]$c['StartMode']; if (-not $sm) { $sm = 'last' }
            [void]$sp.Children.Add((New-SetRow 'При запуске открывать' 'простой режим, Pro или как в прошлый раз' (New-SetChoice 'StartMode' @(@('simple', 'Простой'), @('pro', 'Pro'), @('last', 'Как в прошлый раз')) $sm)))
            $n = New-Tb (T 'Язык меняется кнопками RU / KZ / EN внизу меню.') 12 '#7F9A8B'; $n.Margin = '0,12,0,0'; [void]$sp.Children.Add($n)
        }
        'notify' {
            [void]$sp.Children.Add((New-SetRow 'Предупреждать заранее' 'значок у часов: диск портится, кончается место, перегрев, мало памяти' (New-SetCheck 'Tray' (Test-TrayOn))))
            [void]$sp.Children.Add((New-SetRow 'Дублировать предупреждения в Telegram' 'если Telegram настроен ниже' (New-SetCheck 'TrayTg' ($c['TrayTg'] -ne $false))))
            [void]$sp.Children.Add((New-SetRow 'Проверка раз в неделю' 'по понедельникам в 12:00 придёт уведомление с оценкой' (New-SetCheck 'Weekly' (Test-WeeklyOn))))
            $tgOn = [bool]([string]$c['TgChat'])
            [void]$sp.Children.Add((New-SetRow 'Telegram' $(if ($tgOn) { 'настроен' } else { 'не настроен: предупреждения и управление ПК через бота' }) (New-SetButton 'Настроить...' 'telegram')))
        }
        'updates' {
            [void]$sp.Children.Add((New-SetRow 'Ставить обновления автоматически' 'проверка при запуске, каждое обновление подписано' (New-SetCheck 'AutoUpdate' ($c['AutoUpdate'] -ne $false))))
            [void]$sp.Children.Add((New-SetRow ((T 'Версия') + ' ' + $script:AppVersion) 'если новая версия не запустится, Supernova вернёт прошлую' (New-SetButton 'Проверить сейчас' 'checkupd')))
            [void]$sp.Children.Add((New-SetRow 'Что нового в этой версии' '' (New-SetButton 'Показать' 'whatsnew')))
        }
        'security' {
            [void]$sp.Children.Add((New-SetRow 'Точка восстановления перед изменениями' 'в простом режиме создаётся всегда' (New-SetCheck 'RestorePoint' ($c['RestorePoint'] -ne $false))))
            [void]$sp.Children.Add((New-SetRow 'Отменить все изменения Supernova за сегодня' 'вернёт настройки, которые программа меняла сегодня' (New-SetButton 'Отменить' 'undo')))
            $n = New-Tb (T 'Опасные действия (удаление программ, перезагрузка) Supernova всегда сначала спрашивает.') 12 '#7F9A8B'; $n.Margin = '0,12,0,0'; [void]$sp.Children.Add($n)
        }
        'data' {
            $wp = New-Object System.Windows.Controls.WrapPanel; $wp.Margin = '0,6,0,0'
            [void]$wp.Children.Add((New-SetButton 'Папка журналов' 'logs')); [void]$wp.Children.Add((New-SetButton 'Резервные копии реестра' 'regbak')); [void]$wp.Children.Add((New-SetButton 'Папка настроек Supernova' 'cfgdir'))
            [void]$sp.Children.Add($wp)
            [void]$sp.Children.Add((New-SetRow 'Сбросить все настройки' 'тема, уведомления, Telegram и сеть вернутся к начальным' (New-SetButton 'Сбросить...' 'reset' 'BtnWarn')))
        }
        'extra' {
            [void]$sp.Children.Add((New-SetRow 'Стресс-тест' 'нагрузка на процессор, память, видеокарту и диск с наблюдением за температурой' (New-SetButton 'Открыть' 'stress')))
            [void]$sp.Children.Add((New-SetRow 'Подпись программы' 'чтобы Windows и антивирусы доверяли Supernova в вашей сети' (New-SetButton 'Открыть' 'sign')))
        }
        'help' {
            $bt = New-SetButton 'Пройти обучение снова' 'tour' 'BtnGreen'; $bt.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bt)
            foreach ($q in $script:Faq) {
                $qt = New-Tb (T $q[0]) 14 '#3DDC84' $true; $qt.Margin = '0,12,0,3'; [void]$sp.Children.Add($qt)
                [void]$sp.Children.Add((New-Tb (T $q[1]) 13 '#C9D6CF'))
            }
        }
        'about' {
            $lg = New-Tb 'SUPERNOVA ENGINE' 28 '#3DDC84' $true; [void]$sp.Children.Add($lg)
            $tl = New-Tb 'Advanced System Optimization & Repair' 14 '#B58CFF'; $tl.Margin = '0,2,0,8'; [void]$sp.Children.Add($tl)
            [void]$sp.Children.Add((New-Tb ((T 'Версия') + ' ' + $script:AppVersion) 14 '#E6EFEA'))
            $d = New-Tb (T 'Проверка и ремонт Windows 10 и 11: для обычных пользователей и для мастеров, которые обслуживают много компьютеров.') 13 '#9FB5A8'; $d.Margin = '0,10,0,10'; [void]$sp.Children.Add($d)
            [void]$sp.Children.Add((New-Tb (T 'Автор: Альберт Краснов') 14 '#E6EFEA' $true))
            $bw = New-Object System.Windows.Controls.WrapPanel; $bw.Margin = '0,14,0,0'
            [void]$bw.Children.Add((New-SetButton 'Сайт программы' 'site' 'BtnGreen')); [void]$bw.Children.Add((New-SetButton 'Страница программы' 'page')); [void]$sp.Children.Add($bw)
            $pv = New-Tb (T 'Supernova не собирает и не отправляет разработчику ваши данные. Всё, что программа узнаёт о компьютере, остаётся на нём, пока вы сами не отправите отчёт или не включите Telegram и обслуживание по сети.') 13 '#9FB5A8'; $pv.Margin = '0,14,0,8'; [void]$sp.Children.Add($pv)
            $lw = New-Object System.Windows.Controls.WrapPanel
            foreach ($l in @(@('Пользовательское соглашение', 'legal-eula'), @('Конфиденциальность', 'legal-privacy'), @('Лицензии сторонних компонентов', 'legal-3p'))) { [void]$lw.Children.Add((New-SetButton $l[0] $l[1])) }
            [void]$sp.Children.Add($lw)
        }
    }
    return $sp
}
function Select-SetSection([string]$id) {
    $s = $script:SetW; if (-not $s) { return }
    $s.Host.Content = (Build-SetSection $id); $s.Host.ScrollToTop()
    # Выбранный пункт меню отмечается Tag='sel' (стиль NavBtn подсвечивает его, как в главном окне).
    foreach ($b in $s.Nav.Children) { if ($b -is [System.Windows.Controls.Button]) { if ([string]$b.Uid -eq $id) { $b.Tag = 'sel' } else { $b.Tag = '' } } }
    $s.Cur = $id
}
function New-SettingsWindow([string]$section = 'general') {
    $win = New-DarkWindow (T 'настройки') 960 680
    $g = New-Object System.Windows.Controls.Grid; $g.Tag = 'noglass'
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = '244'; $c1 = New-Object System.Windows.Controls.ColumnDefinition
    [void]$g.ColumnDefinitions.Add($c0); [void]$g.ColumnDefinitions.Add($c1)
    # Левое меню: стеклянная панель, как в главном окне.
    $nb = New-Object System.Windows.Controls.Border; $nb.Margin = '14,14,0,14'; $nb.CornerRadius = '22'; $nb.BorderThickness = '1'
    try { $nb.BorderBrush = $script:Window.FindResource('GlassBorder'); $nb.Background = $script:Window.FindResource('GlassBg') } catch { $nb.Background = Br '#C80C1A17' }
    $nav = New-Object System.Windows.Controls.StackPanel; $nav.Margin = '14,20,14,14'
    $hd = New-Object System.Windows.Controls.StackPanel; $hd.Orientation = 'Horizontal'; $hd.Margin = '6,0,0,22'
    $gb = New-Object System.Windows.Controls.Border; $gb.Width = 40; $gb.Height = 40; $gb.CornerRadius = '12'; $gb.Margin = '0,0,12,0'
    try { $gb.Background = $script:Window.FindResource('AccentGrad'); $gb.Effect = $script:Window.FindResource('GlowSoft') } catch { $gb.Background = Br '#22C55E' }
    $gi = New-Tb ([string][char]0xE713) 18 '#04150C' $true; $gi.FontFamily = 'Segoe Fluent Icons, Segoe MDL2 Assets'; $gi.HorizontalAlignment = 'Center'; $gi.VerticalAlignment = 'Center'
    $gb.Child = $gi; [void]$hd.Children.Add($gb)
    $ht = New-Tb (T 'Настройки') 20 '#F2FBF6' $true; $ht.VerticalAlignment = 'Center'; [void]$hd.Children.Add($ht)
    [void]$nav.Children.Add($hd)
    foreach ($sec in $script:SetSections) {
        $b = New-Object System.Windows.Controls.Button; try { $b.Style = $script:Window.FindResource('NavBtn') } catch {}
        $b.Margin = '0,0,0,4'; $b.Uid = $sec[0]
        $bp = New-Object System.Windows.Controls.StackPanel; $bp.Orientation = 'Horizontal'
        $ic = New-Object System.Windows.Controls.TextBlock; $ic.Text = $sec[1]; $ic.FontFamily = 'Segoe Fluent Icons, Segoe MDL2 Assets'; $ic.FontSize = 15; $ic.Width = 30; $ic.VerticalAlignment = 'Center'
        $tx = New-Object System.Windows.Controls.TextBlock; $tx.Text = (T $sec[2]); $tx.VerticalAlignment = 'Center'
        [void]$bp.Children.Add($ic); [void]$bp.Children.Add($tx); $b.Content = $bp
        $b.Add_Click({ Select-SetSection ([string]$this.Uid) })
        [void]$nav.Children.Add($b)
    }
    $nb.Child = $nav; [void]$g.Children.Add($nb)
    $right = New-Object System.Windows.Controls.DockPanel; [System.Windows.Controls.Grid]::SetColumn($right, 1); $right.Margin = '14,14,14,14'
    $rb = New-Object System.Windows.Controls.Border; $rb.CornerRadius = '16'; $rb.Margin = '0,12,0,0'; $rb.Padding = '18,10'; $rb.Visibility = 'Collapsed'
    $rb.Background = Br '#B8123826'; $rb.BorderBrush = Br '#5534D399'; $rb.BorderThickness = '1'
    [System.Windows.Controls.DockPanel]::SetDock($rb, 'Bottom')
    $rdp = New-Object System.Windows.Controls.DockPanel
    $rbtn = New-SetButton 'Перезапустить сейчас' 'restart' 'BtnGreen'; $rbtn.Margin = '12,0,0,0'; [System.Windows.Controls.DockPanel]::SetDock($rbtn, 'Right')
    $rtx = New-Tb (T 'Тема, шрифт и анимация применятся после перезапуска программы.') 13 '#4BE38A'; $rtx.VerticalAlignment = 'Center'
    [void]$rdp.Children.Add($rbtn); [void]$rdp.Children.Add($rtx); $rb.Child = $rdp
    [void]$right.Children.Add($rb)
    # Содержимое раздела - в стеклянной карточке.
    $card = New-Object System.Windows.Controls.Border; $card.CornerRadius = '22'; $card.BorderThickness = '1'; $card.Padding = '6'
    try { $card.BorderBrush = $script:Window.FindResource('GlassBorder'); $card.Background = $script:Window.FindResource('GlassBg') } catch { $card.Background = Br '#B8102521' }
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Padding = '22,18,22,18'
    $card.Child = $sv
    [void]$right.Children.Add($card); [void]$g.Children.Add($right)
    $win.Content = $g
    $script:SetW = @{ Win = $win; Host = $sv; Nav = $nav; Restart = $rb; Cur = '' }
    $win.Add_Closed({ $script:SetW = $null })
    Select-SetSection $section
    return $win
}
function Show-SettingsWindow([string]$section = 'general') {
    $w = New-SettingsWindow $section
    [void]$w.ShowDialog()
}
$script:UI.BtnGearTop.Add_Click({ try { Show-SettingsWindow 'general' } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnHelpTop.Add_Click({ try { Show-SettingsWindow 'help' } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })

# ------------------------------------------------------------------------------------
#  Обучение: затемнение всего окна, кроме одного элемента, и подсказка рядом
# ------------------------------------------------------------------------------------
$script:TourSteps = @(
    @('', 'Добро пожаловать в Supernova', 'Supernova проверяет и чинит Windows простыми кнопками. Сначала выберите режим. Простой: большие кнопки и только безопасные действия. Pro: все инструменты для мастера. Режим можно поменять в любой момент.'),
    @('BtnHeroCheck', 'Проверить компьютер', 'Главная кнопка. За минуту Supernova проверит диски, память, интернет и обновления и покажет оценку из 100. Проверка ничего не меняет.'),
    @('Nav', 'Главное меню', 'Слева четыре раздела: Обзор, Диагностика, Инструменты и Журнал. Если открыть Журнал и нажать на него ещё раз, вы вернётесь туда, где были.'),
    @('OvTools', 'Быстрые действия', 'Частые дела в один клик: очистка диска, проверка сети, обновления и восстановление. Перед изменениями Supernova сохраняет копию, чтобы всё можно было вернуть.'),
    @('SearchBox', 'Поиск', 'Не знаете, где нужная кнопка? Напишите слово, например «принтер» или «интернет». Поиск открывается и сочетанием Ctrl+K.'),
    @('ModeCard', 'Простой режим и Pro', 'В простом режиме только большие кнопки и безопасные действия. Pro открывает все инструменты: диски, принтеры, сеть, реестр, «Переезд».'),
    @('BtnGearTop', 'Настройки', 'Шестерёнка справа вверху открывает настройки: тема, фон, цветные или обычные значки, уведомления, обновления и безопасность.'),
    @('LangPanel', 'Язык программы', 'Здесь можно переключить язык: русский, казахский или английский. Язык меняется сразу.'),
    @('StatusBar', 'Что происходит сейчас', 'Внизу видно, что Supernova делает прямо сейчас. Программа обновляется сама, а обучение можно пройти снова в «Помощь и FAQ».')
)
function Get-TourElement([string]$name) {
    if (-not $name) { return $null }
    if ($name -eq 'LangPanel') { try { return $script:UI.BtnLangRu.Parent } catch { return $null } }
    if ($name -eq 'NavNet') { foreach ($it in $script:UI.Nav.Items) { if ([string]$it.Tag -eq 'Tools') { return $it } }; return $null }
    return $script:UI[$name]
}
function Start-Tour([bool]$NoSave = $false) {
    if ($script:Tour) { Stop-Tour }
    $w = $script:Window; $root = $w.Content
    if (-not ($root -is [System.Windows.Controls.Grid])) { return }
    $prevMode = $script:Mode
    # Обучение всегда идёт по главной странице «Обзор».
    try { Set-NavTo 'Overview' } catch {}
    $cv = New-Object System.Windows.Controls.Canvas; $cv.Background = [System.Windows.Media.Brushes]::Transparent
    [System.Windows.Controls.Panel]::SetZIndex($cv, 1000)
    if ($root.ColumnDefinitions.Count -gt 0) { [System.Windows.Controls.Grid]::SetColumnSpan($cv, $root.ColumnDefinitions.Count) }
    if ($root.RowDefinitions.Count -gt 0) { [System.Windows.Controls.Grid]::SetRowSpan($cv, $root.RowDefinitions.Count) }
    # Стекло Supernova: мягкое затемнение, светящаяся рамка (зелёный -> фиолетовый), полупрозрачная карточка.
    $lt = ($script:Theme -eq 'light'); $cs = { param($h) $script:BC.ConvertFromString($h) }
    $dim = New-Object System.Windows.Shapes.Path
    $dim.Fill = New-Object System.Windows.Media.SolidColorBrush ($(if ($lt) { [System.Windows.Media.Color]::FromArgb(120, 24, 44, 38) } else { [System.Windows.Media.Color]::FromArgb(175, 2, 8, 7) }))
    $rg = New-Object System.Windows.Media.LinearGradientBrush; $rg.StartPoint = '0,0'; $rg.EndPoint = '1,1'
    [void]$rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString('#34F08E')), 0))
    [void]$rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString('#8B7CFF')), 1))
    $ring = New-Object System.Windows.Controls.Border; $ring.BorderBrush = $rg; $ring.BorderThickness = '2'; $ring.CornerRadius = '14'; $ring.IsHitTestVisible = $false
    $ring.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{ BlurRadius = 22; ShadowDepth = 0; Opacity = 0.85; Color = [System.Windows.Media.ColorConverter]::ConvertFromString('#22E07A') }
    $bg = New-Object System.Windows.Media.LinearGradientBrush; $bg.StartPoint = '0,0'; $bg.EndPoint = '1,1'
    [void]$bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString($(if ($lt) { '#F5FFFFFF' } else { '#EC132A24' }))), 0))
    [void]$bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString($(if ($lt) { '#E8F3FAF7' } else { '#E60A1714' }))), 1))
    $box = New-Object System.Windows.Controls.Border; $box.Background = $bg; $box.BorderThickness = '1'; $box.CornerRadius = '18'; $box.Padding = '22,18'; $box.Width = 400
    $box.BorderBrush = $(if ($lt) { & $cs '#FFFFFFFF' } else { $script:Window.FindResource('GlassBorder') })
    $box.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{ BlurRadius = 30; ShadowDepth = 6; Opacity = $(if ($lt) { 0.25 } else { 0.6 }); Color = [System.Windows.Media.Colors]::Black }
    $bsp = New-Object System.Windows.Controls.StackPanel
    # Верх карточки: искра, «Шаг N из M» и точки прогресса.
    $head = New-Object System.Windows.Controls.DockPanel
    $spk = New-Object System.Windows.Shapes.Path; $spk.Data = [System.Windows.Media.Geometry]::Parse('M 50,0 L 57,43 L 100,50 L 57,57 L 50,100 L 43,57 L 0,50 L 43,43 Z'); $spk.Stretch = 'Uniform'; $spk.Width = 14; $spk.Height = 14; $spk.Fill = $rg; $spk.Margin = '0,0,8,0'; $spk.VerticalAlignment = 'Center'
    [System.Windows.Controls.DockPanel]::SetDock($spk, 'Left')
    $tStep = New-Tb '' 12 '#7F9A8B'; $tStep.VerticalAlignment = 'Center'; [System.Windows.Controls.DockPanel]::SetDock($tStep, 'Left')
    $dots = New-Object System.Windows.Controls.StackPanel; $dots.Orientation = 'Horizontal'; $dots.HorizontalAlignment = 'Right'; $dots.VerticalAlignment = 'Center'
    [void]$head.Children.Add($spk); [void]$head.Children.Add($tStep); [void]$head.Children.Add($dots)
    $tTitle = New-Tb '' 19 '#3DDC84' $true; $tTitle.Margin = '0,10,0,6'; $tText = New-Tb '' 13.5 '#E6EFEA'; $tText.LineHeight = 20
    $btns = New-Object System.Windows.Controls.DockPanel; $btns.Margin = '0,14,0,0'
    $bSkip = New-DlgButton (T 'Пропустить'); $bSkip.Margin = '0'; [System.Windows.Controls.DockPanel]::SetDock($bSkip, 'Left')
    $bNext = New-DlgButton (T 'Далее') 'BtnGreen'; [System.Windows.Controls.DockPanel]::SetDock($bNext, 'Right')
    $bBack = New-DlgButton (T 'Назад'); [System.Windows.Controls.DockPanel]::SetDock($bBack, 'Right')
    $fill = New-Object System.Windows.Controls.Border
    [void]$btns.Children.Add($bSkip); [void]$btns.Children.Add($bNext); [void]$btns.Children.Add($bBack); [void]$btns.Children.Add($fill)
    # Выбор режима (первый шаг): две большие кнопки.
    $choice = New-Object System.Windows.Controls.Primitives.UniformGrid; $choice.Columns = 2; $choice.Margin = '0,12,0,0'
    foreach ($o in @(@('simple', 'Простой'), @('pro', 'Pro'))) {
        $cb = New-DlgButton (T $o[1]) 'BtnGhost'; $cb.Tag = $o[0]; $cb.Margin = '0,0,8,0'; $cb.Padding = '10,10'; $cb.FontSize = 15
        $cb.Add_Click({
            $t = $script:Tour; if (-not $t) { return }
            $m = [string]$this.Tag; $t.Chosen = $m
            # Выбранный режим запоминается: по умолчанию Supernova открывается так же, как в прошлый раз.
            foreach ($x in $this.Parent.Children) { try { $x.Style = $script:Window.FindResource($(if ($x -eq $this) { 'BtnGreen' } else { 'BtnGhost' })) } catch {} }
            Show-TourStep ($t.I + 1)
        })
        [void]$choice.Children.Add($cb)
    }
    [void]$bsp.Children.Add($head); [void]$bsp.Children.Add($tTitle); [void]$bsp.Children.Add($tText); [void]$bsp.Children.Add($choice); [void]$bsp.Children.Add($btns)
    $box.Child = $bsp
    [void]$cv.Children.Add($dim); [void]$cv.Children.Add($ring); [void]$cv.Children.Add($box)
    [void]$root.Children.Add($cv)
    $steps = @($script:TourSteps | Where-Object { -not $_[0] -or $null -ne (Get-TourElement $_[0]) })
    $script:Tour = @{ Canvas = $cv; Dim = $dim; Ring = $ring; Box = $box; Step = $tStep; Dots = $dots; Grad = $rg; Title = $tTitle; Text = $tText; Next = $bNext; Back = $bBack; Choice = $choice; I = 0; Steps = $steps; NoSave = $NoSave; PrevMode = $prevMode; Chosen = '' }
    $bSkip.Add_Click({ Stop-Tour })
    $bNext.Add_Click({ $t = $script:Tour; if ($t.I -ge $t.Steps.Count - 1) { Stop-Tour } else { Show-TourStep ($t.I + 1) } })
    $bBack.Add_Click({ $t = $script:Tour; if ($t.I -gt 0) { Show-TourStep ($t.I - 1) } })
    $script:TourKey = [System.Windows.Input.KeyEventHandler] {
        param($s, $e)
        $t = $script:Tour; if (-not $t) { return }
        if ($e.Key -eq 'Escape') { $e.Handled = $true; Stop-Tour }
        elseif ($e.Key -eq 'Right' -or $e.Key -eq 'Enter') { $e.Handled = $true; if ($t.I -ge $t.Steps.Count - 1) { Stop-Tour } else { Show-TourStep ($t.I + 1) } }
        elseif ($e.Key -eq 'Left') { $e.Handled = $true; if ($t.I -gt 0) { Show-TourStep ($t.I - 1) } }
    }
    $script:TourSize = [System.Windows.SizeChangedEventHandler] { param($s, $e) if ($script:Tour) { Show-TourStep $script:Tour.I } }
    $w.Add_PreviewKeyDown($script:TourKey); $w.Add_SizeChanged($script:TourSize)
    $w.UpdateLayout()
    Show-TourStep 0
}
function Show-TourStep([int]$i) {
    $t = $script:Tour; if (-not $t -or $i -lt 0 -or $i -ge $t.Steps.Count) { return }
    $t.I = $i
    $st = $t.Steps[$i]
    # Каждый шаг показывается в своём режиме (сеть есть только в Pro).
    $need = 'simple'; if ($st.Count -gt 3 -and $st[3]) { $need = [string]$st[3] }
    if ($script:Mode -ne $need) { Set-AppMode $need; try { $script:Window.UpdateLayout() } catch {} }
    $root = $script:Window.Content
    $W = [double]$root.ActualWidth; $H = [double]$root.ActualHeight
    if (-not ($W -gt 0) -or -not ($H -gt 0)) { $W = 1200.0; $H = 800.0 }
    $el = Get-TourElement $st[0]
    $x = 0.0; $y = 0.0; $ew = 0.0; $eh = 0.0
    $noEl = ($null -eq $el)
    if (-not $noEl) { try { if (-not $el.IsVisible) { $noEl = $true } } catch { $noEl = $true } }
    if (-not $noEl) { try { $el.BringIntoView() } catch {} }
    if (-not $noEl) { try {
        $p = $el.TransformToAncestor($root).Transform((New-Object System.Windows.Point 0, 0))
        $x = $p.X; $y = $p.Y; $ew = [double]$el.ActualWidth; $eh = [double]$el.ActualHeight
    } catch { $noEl = $true } }
    $pad = 8
    $hx = [math]::Max(0, $x - $pad); $hy = [math]::Max(0, $y - $pad); $hw = $ew + 2 * $pad; $hh = $eh + 2 * $pad
    # Огромные элементы (журнал) подсвечиваем не выше 160 px.
    if ($hh -gt 300 -and $st[0] -eq 'ExpLog') { $hh = 160 }
    $full = New-Object System.Windows.Media.RectangleGeometry (New-Object System.Windows.Rect 0, 0, $W, $H)
    if ($noEl) { $t.Dim.Data = $full; $t.Ring.Visibility = 'Collapsed' }
    else {
        $hole = New-Object System.Windows.Media.RectangleGeometry ((New-Object System.Windows.Rect $hx, $hy, $hw, $hh), 14, 14)
        $t.Dim.Data = New-Object System.Windows.Media.CombinedGeometry ([System.Windows.Media.GeometryCombineMode]::Exclude, $full, $hole)
        $t.Ring.Visibility = 'Visible'
    }
    $t.Ring.Width = $hw; $t.Ring.Height = $hh
    [System.Windows.Controls.Canvas]::SetLeft($t.Ring, $hx); [System.Windows.Controls.Canvas]::SetTop($t.Ring, $hy)
    $t.Step.Text = (T 'Шаг') + ' ' + ($i + 1) + ' ' + (T 'из') + ' ' + $t.Steps.Count
    $t.Title.Text = (T $st[1]); $t.Text.Text = (T $st[2])
    $t.Dots.Children.Clear()
    for ($d = 0; $d -lt $t.Steps.Count; $d++) {
        $e = New-Object System.Windows.Controls.Border; $e.Height = 6; $e.CornerRadius = '3'; $e.Margin = '3,0,0,0'
        if ($d -eq $i) { $e.Width = 18; $e.Background = $t.Grad } else { $e.Width = 6; $e.Background = $script:BC.ConvertFromString($(if ($d -lt $i) { '#9934F08E' } elseif ($script:Theme -eq 'light') { '#33000000' } else { '#40FFFFFF' })) }
        [void]$t.Dots.Children.Add($e)
    }
    $t.Back.Visibility = $(if ($i -gt 0) { 'Visible' } else { 'Hidden' })
    $t.Next.Content = $(if ($i -ge $t.Steps.Count - 1) { (T 'Готово') } else { (T 'Далее') })
    $t.Choice.Visibility = $(if (-not $st[0]) { 'Visible' } else { 'Collapsed' })
    if (-not $st[0]) {
        $cur = $t.Chosen; if (-not $cur) { $cur = $t.PrevMode }
        foreach ($x2 in $t.Choice.Children) { try { $x2.Style = $script:Window.FindResource($(if ([string]$x2.Tag -eq $cur) { 'BtnGreen' } else { 'BtnGhost' })) } catch {} }
    }
    # Подсказка: ниже элемента, если помещается, иначе выше; по горизонтали - в пределах окна.
    $t.Box.Measure((New-Object System.Windows.Size 400, ([double]::PositiveInfinity)))
    $bh = [double]$t.Box.DesiredSize.Height; if ($bh -le 0) { $bh = 190 }
    if ($noEl) { $bx = ($W - 400) / 2; $by = ($H - $bh) / 2 }
    else {
        $by = $hy + $hh + 14
        if ($by + $bh -gt $H - 8) { $by = $hy - $bh - 14 }
        if ($by -lt 8) { $by = [math]::Max(8, [math]::Min($H - $bh - 8, $hy + 20)); $bx = $hx + $hw + 16 } else { $bx = $hx }
    }
    if ($bx + 400 -gt $W - 8) { $bx = $W - 408 }
    if ($bx -lt 8) { $bx = 8 }
    [System.Windows.Controls.Canvas]::SetLeft($t.Box, $bx); [System.Windows.Controls.Canvas]::SetTop($t.Box, $by)
    try { [void]$t.Next.Focus() } catch {}
}
function Stop-Tour {
    $t = $script:Tour; if (-not $t) { return }
    $script:Tour = $null
    $w = $script:Window
    try { $w.Remove_PreviewKeyDown($script:TourKey) } catch {}
    try { $w.Remove_SizeChanged($script:TourSize) } catch {}
    try { [void]$w.Content.Children.Remove($t.Canvas) } catch {}
    $end = $t.PrevMode; if ($t.Chosen) { $end = $t.Chosen }
    if ($end -and $end -ne $script:Mode) { Set-AppMode $end }
    if (-not $t.NoSave) { Set-CfgValue 'TourDone3' $true; try { Set-CfgValue 'LastMode' $script:Mode } catch {} }
}
