# ------------------------------------------------------------------------------------
#  Запуск окна. Этот файл склеивается последним (после 69z_ui_groups.ps1),
#  поэтому к самопроверке и показу окна все функции и обработчики уже загружены.
# ------------------------------------------------------------------------------------

if ($SelfTest) {
    Build-FixList
    Update-HomeInfo
    $problems = New-Object System.Collections.ArrayList
    foreach ($pr0 in @(Test-AppIntegrity -Actions $script:Actions -WorkerCode $script:WorkerCode -ErrorDb $script:ErrorDb -WinRDb $script:WinRDb -AppDb $script:AppDb -Wizards $script:Wizards)) { [void]$problems.Add($pr0) }
    # Проверки интерфейса на настоящем Windows: окна, анимация, журнал, переводы.
    $uiRes = New-Object System.Collections.ArrayList
    try { $script:WebPs.EndInvoke($script:WebH) | Out-Null } catch { [void]$problems.Add('анимация не скомпилировалась: ' + $_.Exception.Message) }
    if (-not ('SupernovaUi.WebView' -as [type])) { [void]$problems.Add('нет типа SupernovaUi.WebView') }
    elseif (-not $script:AnimOn) { [void]$uiRes.Add('журнал-паутина: выключен (настройка или высокая контрастность)') }
    else {
        try { Enable-WebLog; if (-not $script:WebView) { throw 'журнал-паутина не создан' }; [void]$uiRes.Add('журнал-паутина: ok') } catch { [void]$problems.Add('журнал-паутина: ' + $_) }
        try {
            $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
            for ($i = 0; $i -lt 5000; $i++) { $script:WebView.AddNode('Нагрузочная строка ' + $i + ' ' + ('x' * ($i % 300))) }
            $script:WebView.AddNode("строка1`r`nстрока2`r`n`r`n"); $script:WebView.AddNode(''); $script:WebView.AddNode($null); $script:WebView.AddNode('=====')
            $script:WebView.Clear()
            [void]$uiRes.Add('журнал: 5000 строк за ' + $sw2.ElapsedMilliseconds + ' мс')
            if ($sw2.ElapsedMilliseconds -gt 5000) { [void]$problems.Add('журнал слишком медленный: ' + $sw2.ElapsedMilliseconds + ' мс на 5000 строк') }
        } catch { [void]$problems.Add('нагрузка журнала: ' + $_.Exception.Message) }
    }
    try { $dw = [Windows.Markup.XamlReader]::Parse($script:SwDlgXaml); if (-not $dw.FindName('TbDlgText')) { throw 'нет поля текста' }; [void]$uiRes.Add('окно-вопрос: ok') } catch { [void]$problems.Add('окно-вопрос: ' + $_) }
    foreach ($n in 'BtnSettingsSide', 'BtnLangRu', 'BtnLangKk', 'BtnLangEn', 'WebHost', 'TbLog', 'VerdictActions', 'ExpLog') { if ($null -eq $script:UI[$n]) { [void]$problems.Add('нет элемента ' + $n) } }
    # Плитки-группы режима Pro: сами группы, их скрытые плитки, помощники и мастера должны быть на месте.
    foreach ($g in 'BtnGrpSettings', 'BtnGrpReports', 'BtnGrpBackup', 'BtnGrpRestore', 'BtnGrpApps', 'BtnGrpInfo', 'BtnGrpWizards', 'BtnGrpRecovery') { if ($null -eq $script:UI[$g]) { [void]$problems.Add('нет плитки-группы ' + $g) } }
    foreach ($m in 'BtnTheme', 'BtnSimpleAutoCheck', 'BtnSimpleUpdate', 'BtnTray', 'BtnInstallSelf', 'BtnCopyChecks', 'BtnSaveReport', 'BtnTelegram', 'BtnSimpleBackup', 'BtnSimpleDrivers', 'BtnMove', 'BtnRestorePoint', 'BtnProUndo', 'BtnSimpleApps', 'BtnSimpleUpdateApps', 'BtnSimpleHardware', 'BtnPassport', 'BtnRecovery', 'BtnPxe') { if ($null -eq $script:UI[$m]) { [void]$problems.Add('нет скрытой плитки для группы: ' + $m) } }
    foreach ($fn in 'Show-TileMenu', 'Invoke-TileClick') { if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) { [void]$problems.Add('нет функции ' + $fn) } }
    foreach ($wz in 'wiz-slow', 'wiz-noinet', 'wiz-noprint', 'wiz-noupdate', 'wiz-nostart', 'wiz-nospace', 'wiz-bsod') { if (-not @($script:Wizards | Where-Object { $_.Id -eq $wz })) { [void]$problems.Add('нет мастера для группы: ' + $wz) } }
    # Команды Telegram-бота вынесены в данные (Supernova.dat) против ложного антивируса:
    # проверяем, что текст разбирается и все функции определяются.
    try {
        Import-BotHandlers
        foreach ($bf in 'Invoke-BotCommand', 'Request-BotAction', 'Invoke-BotAction', 'Invoke-BotUpdate') { if (-not (Get-Command $bf -ErrorAction SilentlyContinue)) { [void]$problems.Add('бот-команды не загрузились: нет ' + $bf) } }
        if (-not [ScriptBlock]::Create($script:BotCode)) { [void]$problems.Add('код опроса Telegram не разбирается') }
        [void]$uiRes.Add('бот-команды из данных: ok')
    } catch { [void]$problems.Add('бот-команды из данных: ' + $_.Exception.Message) }
    # «Парк ПК»: история, жалобы и список «Сеть» сводятся правильно, окно строится.
    try {
        $now0 = [datetime]'2026-12-08 12:00'
        $hist0 = @{
            'PC-01' = @([pscustomobject]@{ d = '2026-11-01 10:00'; s = '90'; ip = '10.9.9.11'; g = 'Кабинет 12'; disk = 'ok' }, [pscustomobject]@{ d = '2026-12-01 10:00'; s = '55'; ip = '10.9.9.11'; g = 'Кабинет 12'; disk = 'ok'; p = @('Мало места на диске C:', 'Временные файлы') })
            'PC-02' = @([pscustomobject]@{ d = '2026-12-02 10:00'; s = '92'; ip = '10.9.9.12'; g = 'Кабинет 12'; disk = 'bad: Disk0 Warning'; p = @('Мало места на диске C:') })
        }
        $inbox0 = New-Object System.Collections.ArrayList
        [void]$inbox0.Add(@($null, [pscustomobject]@{ pc = 'PC-02'; ip = '10.9.9.12'; time = '2026-12-05 09:00:00'; text = 'Не печатает принтер' }))
        [void]$inbox0.Add(@($null, [pscustomobject]@{ pc = 'PC-09'; ip = ''; time = '2026-10-01 09:00:00'; text = 'старая жалоба' }))
        $fd0 = Get-FleetData $hist0 $inbox0 'Кабинет 12: 10.9.9.11-13' $now0
        $r1 = @($fd0.Rows | Where-Object { $_.Name -eq 'PC-01' })[0]; $r2 = @($fd0.Rows | Where-Object { $_.Name -eq 'PC-02' })[0]
        if (@($fd0.Rows).Count -ne 2) { [void]$problems.Add('парк ПК: строк ' + @($fd0.Rows).Count + ' вместо 2') }
        elseif ($r1.DeltaN -ne -35 -or $r1.Weight -lt 40) { [void]$problems.Add('парк ПК: ухудшение оценки не распознано') }
        elseif (-not $r2.DiskBad -or $r2.Complaints -ne 1) { [void]$problems.Add('парк ПК: диск или жалоба не распознаны') }
        elseif ([int]$fd0.ProbFreq['Мало места на диске C:'] -ne 2 -or [int]$fd0.Cats['Принтер и печать'] -ne 1 -or $fd0.Cats.ContainsKey('Другое')) { [void]$problems.Add('парк ПК: частые проблемы посчитаны неверно') }
        Set-FleetOnline $fd0 @{ '10.9.9.11' = $true; '10.9.9.12' = $false; '10.9.9.13' = $true }
        if (@($fd0.Rows).Count -ne 3 -or $r1.Online -ne $true -or $r2.Online -ne $false) { [void]$problems.Add('парк ПК: опрос «кто в сети» применён неверно') }
        $fw0 = New-FleetWindow $fd0 $true
        if ($script:Fleet.Dt.Rows.Count -ne 3) { [void]$problems.Add('парк ПК: в таблице ' + $script:Fleet.Dt.Rows.Count + ' строк') }
        $script:Fleet = $null; try { $fw0.Close() } catch {}
        [void]$uiRes.Add('парк ПК: ok')
    } catch { [void]$problems.Add('парк ПК: ' + $_.Exception.Message) }
    # «Что ломается чаще всего»: подсчёт по проверкам (во временном файле) и окно.
    try {
        $ps0 = $script:ProbStatsPath; $script:ProbStatsPath = Join-Path $env:TEMP ('sn_probstats_' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            Add-ProblemStats @(@{ Level = 'bad'; Title = 'Мало места'; ActionId = 'temp-clean' }, @{ Level = 'ok'; Title = 'Диски в порядке'; ActionId = '' })
            Add-ProblemStats @(@{ Level = 'bad'; Title = 'Мало места'; ActionId = 'temp-clean' }, @{ Level = 'warn'; Title = 'Автозагрузка'; ActionId = '' }, @{ Level = 'warn'; Title = 'Автозагрузка'; ActionId = '' })
            $st0 = Get-ProblemStats
            if ($st0.runs -ne 2 -or [int]$st0.items['Мало места'].n -ne 2 -or [int]$st0.items['Автозагрузка'].n -ne 1 -or $st0.items.ContainsKey('Диски в порядке') -or [string]$st0.items['Мало места'].a -ne 'temp-clean') { [void]$problems.Add('статистика проблем: подсчёт неверный') }
            $sw0 = New-ProblemStatsWindow $st0; try { $sw0.Close() } catch {}
            [void]$uiRes.Add('что ломается чаще всего: ok')
        } finally { Remove-Item -LiteralPath $script:ProbStatsPath -Force -ErrorAction SilentlyContinue; $script:ProbStatsPath = $ps0 }
    } catch { [void]$problems.Add('статистика проблем: ' + $_.Exception.Message) }
    # Выбор программ по каталогам: отмеченные из строки, свои id сохраняются, «Готово» собирает строку.
    try {
        Wait-SwData
        $aw0 = New-AppPickWindow 'Google.Chrome My.Own.App'
        $p0 = $script:AppPick
        $on0 = @($p0.Boxes | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag.Id })
        if ($on0.Count -ne 2 -or $on0 -notcontains 'My.Own.App' -or $p0.Cats.Items.Count -lt 5) { [void]$problems.Add('выбор программ: отмечено ' + $on0.Count + ', разделов ' + $p0.Cats.Items.Count) }
        foreach ($cb0 in $p0.Boxes) { if ($cb0.Tag.Id -eq '7zip.7zip') { $cb0.IsChecked = $true } }
        $p0.Search.Text = '7zip'; Update-AppPick
        if (-not @($p0.Boxes | Where-Object { $_.Visibility -eq 'Visible' }).Count) { [void]$problems.Add('выбор программ: поиск ничего не нашёл') }
        $bOk0 = $null; foreach ($c0 in $aw0.Content.Children) { if ($c0 -is [System.Windows.Controls.DockPanel]) { foreach ($b0 in $c0.Children) { if ($b0 -is [System.Windows.Controls.Button] -and [string]$b0.Content -eq (T 'Готово')) { $bOk0 = $b0 } } } }
        $bOk0.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ([string]$p0.Result -ne 'Google.Chrome My.Own.App 7zip.7zip') { [void]$problems.Add('выбор программ: результат «' + $p0.Result + '»') }
        $script:AppPick = $null
        if (-not $script:UI['BtnNetAppPick']) { [void]$problems.Add('выбор программ: нет кнопки на странице «Сеть»') }
        [void]$uiRes.Add('выбор программ: ok')
    } catch { [void]$problems.Add('выбор программ: ' + $_.Exception.Message) }
    # Нажимаем каждую плитку-группу по-настоящему: должно открыться её меню (без показа окна).
    try {
        $script:TileMenuProbe = New-Object System.Collections.ArrayList
        foreach ($g in 'BtnGrpSettings', 'BtnGrpReports', 'BtnGrpBackup', 'BtnGrpRestore', 'BtnGrpApps', 'BtnGrpInfo', 'BtnGrpWizards', 'BtnGrpRecovery') {
            $n0 = $script:TileMenuProbe.Count; Invoke-TileClick $script:UI[$g]
            if ($script:TileMenuProbe.Count -eq $n0) { [void]$problems.Add('плитка-группа не открывает меню: ' + $g) }
        }
        [void]$uiRes.Add('плитки-группы: нажато 8, открылось меню: ' + $script:TileMenuProbe.Count + ' (' + ($script:TileMenuProbe -join ', ') + ')')
    } catch { [void]$problems.Add('плитки-группы, нажатие: ' + $_.Exception.Message) } finally { $script:TileMenuProbe = $null }
    $lj = $script:LangJson | ConvertFrom-Json
    foreach ($lg in 'en', 'kk') { foreach ($k in 'Да', 'Нет', 'Отмена', 'Настройки', 'Что нового', 'Supernova обновлена') { if (-not $lj.$lg.$k) { [void]$problems.Add('нет перевода ' + $lg + ': ' + $k) } } }
    if (-not $script:WhatsNew) { [void]$problems.Add('нет текста «Что нового»') }
    try {
        $wnAll = Get-WhatsNewText ''; $wnNew = Get-WhatsNewText '2.0.8'
        if ($wnAll -notmatch '2\.0\.4' -or $wnAll -notmatch [regex]::Escape($script:AppVersion)) { [void]$problems.Add('«Что нового»: нет истории версий') }
        if ($wnNew -match '2\.0\.7' -or $wnNew -notmatch [regex]::Escape($script:AppVersion)) { [void]$problems.Add('«Что нового» после 2.0.8 показывает не те версии') }
        [void]$uiRes.Add('что нового: строк ' + @($wnAll -split "`n").Count)
    } catch { [void]$problems.Add('«Что нового»: ' + $_.Exception.Message) }
    try { Set-VerdictActions 'Есть следы сбоев: проверьте диск, память (mdsched). Освободите место.' ''; [void]$uiRes.Add('кнопки действий: ' + $script:UI.VerdictActions.Children.Count) ; if ($script:UI.VerdictActions.Children.Count -lt 3) { [void]$problems.Add('кнопок действий меньше 3') } } catch { [void]$problems.Add('кнопки действий: ' + $_) }
    # UI-кейсы: окна-вопросы нажимаются автоматически, как пользователем.
    $cases = @(
        @('YesNo', 'Yes', 'Yes'), @('YesNo', 'No', 'No'), @('YesNo', 'close', 'No'),
        @('OK', 'OK', 'OK'), @('OK', 'close', 'OK'), @('OKCancel', 'Cancel', 'Cancel'), @('OKCancel', 'OK', 'OK')
    )
    foreach ($cs in $cases) {
        try {
            $script:DlgAutoClick = $cs[1]
            $r = Show-SwDialog $null ('Самопроверка: ' + $cs[0] + ' / ' + $cs[1]) 'Supernova самопроверка' $cs[0] 'Question'
            if ($r -ne $cs[2]) { [void]$problems.Add('окно ' + $cs[0] + ', действие ' + $cs[1] + ': ждали ' + $cs[2] + ', получили ' + $r) }
        } catch { [void]$problems.Add('окно ' + $cs[0] + ': ' + $_.Exception.Message) }
    }
    try { $script:DlgAutoClick = 'OK'; $r = Show-SwDialog $null ('Очень длинный текст. ' * 3000) '' 'OK' 'Warning'; if ($r -ne 'OK') { [void]$problems.Add('длинный текст: ' + $r) } else { [void]$uiRes.Add('окно с длинным текстом: ok') } } catch { [void]$problems.Add('длинный текст: ' + $_.Exception.Message) }
    $script:DlgAutoClick = $null
    [void]$uiRes.Add('окна-вопросы: ' + $cases.Count + ' кейсов')
    foreach ($md in 'pro', 'simple', 'pro', 'simple') { try { Set-AppMode $md } catch { [void]$problems.Add('режим ' + $md + ': ' + $_.Exception.Message) } }
    [void]$uiRes.Add('переключение режимов: ok')
    try { Hide-Verdict; if ($script:UI.VerdictActions.Children.Count -ne 0) { [void]$problems.Add('кнопки действий не очистились') } } catch { [void]$problems.Add('Hide-Verdict: ' + $_) }
    try { for ($i = 0; $i -lt 1000; $i++) { Append-Log ('Строка журнала ' + $i) }; [void]$uiRes.Add('Append-Log 1000 строк: ok, длина текста ' + $script:UI.TbLog.Text.Length) } catch { [void]$problems.Add('Append-Log: ' + $_.Exception.Message) }
    # Все действия: программы (exe) и команды PowerShell в шагах должны существовать на этом Windows.
    $missCmd = New-Object System.Collections.ArrayList
    $wfns = @([regex]::Matches($script:WorkerCode, '(?m)^function\s+([\w-]+)') | ForEach-Object { $_.Groups[1].Value })
    $known = @{}
    foreach ($a in @($script:Actions)) {
        foreach ($st in @($a.Steps)) {
            if ([string]$st.Type -eq 'exe') {
                $f = [Environment]::ExpandEnvironmentVariables([string]$st.File)
                if (-not $known.ContainsKey($f)) { $known[$f] = [bool](Get-Command $f -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $f) }
                if (-not $known[$f]) { [void]$missCmd.Add($a.Id + ': ' + $f) }
            } elseif ([string]$st.Type -eq 'ps') {
                $ast = [System.Management.Automation.Language.Parser]::ParseInput([string]$st.Text, [ref]$null, [ref]$null)
                $defs = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
                foreach ($c in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
                    $cn = $c.GetCommandName()
                    if (-not $cn -or $cn -notmatch '^[A-Za-z]+-[A-Za-z]+$' -or $defs -contains $cn -or $wfns -contains $cn) { continue }
                    if (-not $known.ContainsKey($cn)) { $known[$cn] = [bool](Get-Command $cn -ErrorAction SilentlyContinue) }
                    if (-not $known[$cn]) { [void]$missCmd.Add($a.Id + ': ' + $cn) }
                }
            }
        }
    }
    [void]$uiRes.Add('действий: ' + @($script:Actions).Count + ', проверено команд: ' + $known.Count + ', не найдено: ' + $missCmd.Count)
    foreach ($m in @($missCmd | Select-Object -Unique)) { [void]$uiRes.Add('нет команды на этом ПК: ' + $m) }
    try {
        Initialize-RegDrives
        foreach ($pair in @(@('HKEY_LOCAL_MACHINE\SOFTWARE', 'HKLM:\SOFTWARE'), @('Компьютер\HKEY_CURRENT_USER\Software\', 'HKCU:\Software'), @('HKCU\Software', 'HKCU:\Software'), @('"HKLM:\SYSTEM"', 'HKLM:\SYSTEM'), @('HKEY_CLASSES_ROOT', 'HKCR:'))) {
            $got = ConvertFrom-RegInput $pair[0]; if ($got -ne $pair[1]) { [void]$problems.Add('путь реестра ' + $pair[0] + ' -> ' + $got) }
        }
        if (-not (Test-Path -LiteralPath 'HKCR:\.txt')) { [void]$problems.Add('реестр: HKCR недоступен') }
        $bk = Backup-RegKey 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if (-not $bk) { [void]$problems.Add('реестр: резервная копия не создана') } else { Remove-Item -LiteralPath $bk -Force; [void]$uiRes.Add('реестр: пути, HKCR и резервная копия ok') }
    } catch { [void]$problems.Add('реестр: ' + $_.Exception.Message) }

    # Переезд и паспорт: окно (функции интерфейса) и сама работа (код фоновой задачи, запуск как у настоящей задачи).
    try {
        $tg = @(Get-MoveTargets); if ($tg.Count -eq 0) { [void]$problems.Add('переезд: не найдено ни одного диска') }
        $uf = @(Get-UiMoveFolders); if (-not (Test-Path -LiteralPath $uf[0][2])) { [void]$problems.Add('переезд: нет папки Рабочий стол ' + $uf[0][2]) }
        [void](Find-MoveCopies)
        [void]$uiRes.Add('переезд, окно: дисков ' + $tg.Count + ', первый: ' + $tg[0].Label)
    } catch { [void]$problems.Add('переезд, окно: ' + $_.Exception.Message) }
    # Мгновенная смена языка: туда и обратно, тексты возвращаются к исходным.
    try {
        $l0 = $script:Lang; $nav0 = [string]$script:UI.BtnMode.Content
        $sw5 = [System.Diagnostics.Stopwatch]::StartNew()
        foreach ($lg in 'en', 'kk', 'ru') { Set-AppLang $lg }
        $tx = ($script:UI.Nav.Items | Where-Object { [string]$_.Tag -eq 'Home' } | Select-Object -First 1).Content
        if ([string]$tx -ne 'Главная') { [void]$problems.Add('смена языка: после возврата на русский пункт меню «' + $tx + '»') }
        if ($l0 -ne 'ru') { Set-AppLang $l0 }
        $cfgL = (Get-Cfg)['Lang']; if ($cfgL -ne $l0) { Set-CfgValue 'Lang' $l0 }
        [void]$uiRes.Add('смена языка: ok, три переключения за ' + $sw5.ElapsedMilliseconds + ' мс')
    } catch { [void]$problems.Add('смена языка: ' + $_.Exception.Message) }
    # Мастера: шаги собираются, и каждый текстовый шаг PowerShell разбирается без синтаксических ошибок.
    try {
        $nw = 0
        foreach ($wz in $script:Wizards) {
            $acts = @(); foreach ($ws in @($wz.Steps)) { $a = $script:Actions | Where-Object { $_.Id -eq [string]$ws.ActionId } | Select-Object -First 1; if ($a) { $acts += ,$a } }
            foreach ($st in @(Get-WizardSteps $acts)) { if ($st.Type -eq 'ps') { try { [void][scriptblock]::Create([string]$st.Text) } catch { [void]$problems.Add('мастер ' + $wz.Id + ': шаг не разбирается: ' + $_.Exception.Message) } } }
            $nw++
        }
        [void]$uiRes.Add('мастера: ' + $nw + ' ok')
    } catch { [void]$problems.Add('мастера: ' + $_.Exception.Message) }
    # «Вернуть удалённый файл»: разбор записей Корзины, настоящее удаление в Корзину и возврат, окно строится.
    try {
        $mkI = {
            param([int64]$ver, [string]$pth)
            $ms = New-Object IO.MemoryStream; $bw = New-Object IO.BinaryWriter($ms)
            $bw.Write([int64]$ver); $bw.Write([int64]12345); $bw.Write((New-Object DateTime(2026, 12, 1, 10, 0, 0)).ToFileTime())
            if ($ver -eq 2) { $bw.Write([int32]($pth.Length + 1)); $bw.Write([Text.Encoding]::Unicode.GetBytes($pth + [char]0)) }
            else { $pb = New-Object byte[] 520; $raw = [Text.Encoding]::Unicode.GetBytes($pth); [Array]::Copy($raw, $pb, $raw.Length); $bw.Write($pb) }
            $bw.Flush(); return ,$ms.ToArray()
        }
        foreach ($v0 in 1, 2) {
            $ri = ConvertFrom-RecycleInfo (& $mkI $v0 'C:\Папка\Отчёт 1.docx')
            if (-not $ri -or $ri.Path -ne 'C:\Папка\Отчёт 1.docx' -or $ri.Size -ne 12345 -or $ri.Deleted.Year -ne 2026) { [void]$problems.Add('Корзина: запись версии ' + $v0 + ' разобрана неверно') }
        }
        $rbDir = Join-Path $env:SUPERNOVA_ROOT 'Supernova\selftest'; [void](New-Item -ItemType Directory -Force -Path $rbDir)
        $rbF = Join-Path $rbDir ('rb_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
        [IO.File]::WriteAllText($rbF, 'тест Корзины')
        Add-Type -AssemblyName Microsoft.VisualBasic
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($rbF, [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
        $rbIt = @(Get-RecycleBinItems | Where-Object { $_.Orig -eq $rbF })
        if (Test-Path -LiteralPath $rbF) { [void]$problems.Add('Корзина: тестовый файл не удалился в Корзину') }
        elseif (-not $rbIt.Count) { [void]$problems.Add('Корзина: удалённый файл не найден') }
        else {
            $to0 = Restore-RecycleItem $rbIt[0]
            if ($to0 -ne $rbF -or [IO.File]::ReadAllText($rbF) -ne 'тест Корзины') { [void]$problems.Add('Корзина: файл вернулся не туда: ' + $to0) }
            Remove-Item -LiteralPath $rbF -Force -ErrorAction SilentlyContinue
        }
        $frw = New-FileRestoreWindow; $frn = @($script:FileRestore.Items).Count; $frw.Close(); $script:FileRestore = $null
        [void]$uiRes.Add('вернуть удалённый файл: Корзина ok, записей в Корзине ' + $frn)
    } catch { [void]$problems.Add('вернуть удалённый файл: ' + $_.Exception.Message) }
    # Настройки: каждый раздел строится без ошибок; обучение проходит все шаги.
    try {
        foreach ($n in 'BtnGearTop', 'BtnHelpTop', 'TbAppVersionFooter', 'BtnSimpleCheck', 'BtnSimpleProblem', 'BtnMode') { if ($null -eq $script:UI[$n]) { [void]$problems.Add('нет элемента ' + $n) } }
        $sw4 = New-SettingsWindow 'general'
        foreach ($sec in $script:SetSections) { Select-SetSection $sec[0]; if ($script:SetW.Cur -ne $sec[0] -or $script:SetW.Host.Content.Children.Count -lt 2) { [void]$problems.Add('настройки: раздел ' + $sec[0] + ' пустой') } }
        $sw4.Close(); $script:SetW = $null
        [void]$uiRes.Add('настройки: разделов ' + $script:SetSections.Count + ' ok')
        $td0 = (Get-Cfg)['TourDone3']; $md0 = $script:Mode
        Start-Tour $true
        if (-not $script:Tour) { throw 'обучение не запустилось' }
        $nst = $script:Tour.Steps.Count
        for ($i = 0; $i -lt $nst; $i++) { Show-TourStep $i; if (-not $script:Tour.Title.Text) { [void]$problems.Add('обучение: пустой шаг ' + ($i + 1)) } }
        if ($nst -ne $script:TourSteps.Count) { [void]$problems.Add('обучение: шагов ' + $nst + ' из ' + $script:TourSteps.Count) }
        Show-TourStep ($nst - 1); Stop-Tour
        if ($script:Mode -ne $md0) { [void]$problems.Add('обучение не вернуло режим ' + $md0) }
        if ($script:Tour) { [void]$problems.Add('обучение не закрылось') }
        if ((Get-Cfg)['TourDone3'] -ne $td0) { [void]$problems.Add('обучение при самопроверке изменило настройку') }
        [void]$uiRes.Add('обучение: шагов ' + $nst + ' ok')
        foreach ($lg in 'en', 'kk') { foreach ($q in $script:Faq) { foreach ($k in $q) { if (-not $lj.$lg.$k) { [void]$problems.Add('нет перевода ' + $lg + ': ' + $k.Substring(0, [math]::Min(40, $k.Length))) } } }; foreach ($st in $script:TourSteps) { foreach ($k in $st[1], $st[2]) { if (-not $lj.$lg.$k) { [void]$problems.Add('нет перевода ' + $lg + ': ' + $k.Substring(0, [math]::Min(40, $k.Length))) } } } }
    } catch { [void]$problems.Add('настройки/обучение: ' + $_.Exception.Message) }
    try {
        $sw3 = [System.Diagnostics.Stopwatch]::StartNew()
        $q3 = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'; $c3 = [hashtable]::Synchronized(@{ Stop = $false })
        $rs3 = [runspacefactory]::CreateRunspace(); $rs3.ApartmentState = [System.Threading.ApartmentState]::MTA; $rs3.Open()
        $rs3.SessionStateProxy.SetVariable('IsAdmin', $script:IsAdmin); $rs3.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
        $ps3 = [powershell]::Create(); $ps3.Runspace = $rs3
        [void]$ps3.AddScript($script:WorkerCode).AddArgument(@((S-Fn 'Test-NewFeatures'))).AddArgument($q3).AddArgument($c3)
        [void]$ps3.Invoke(); $ps3.Dispose(); $rs3.Close()
        $l3 = $null
        while ($q3.TryDequeue([ref]$l3)) {
            if ($l3.StartsWith('ST|')) { [void]$uiRes.Add($l3.Substring(3)) }
            elseif ($l3.StartsWith('STBAD|')) { [void]$problems.Add($l3.Substring(6)) }
            elseif ($l3.StartsWith('ОШИБКА')) { [void]$problems.Add('новые функции: ' + $l3) }
        }
        [void]$uiRes.Add('новые функции проверены за ' + $sw3.ElapsedMilliseconds + ' мс')
    } catch { [void]$problems.Add('новые функции: ' + $_.Exception.Message) }
    try { $f22 = Test-Features22Ui; foreach ($x in $f22.Ok) { [void]$uiRes.Add($x) }; foreach ($x in $f22.Bad) { [void]$problems.Add($x) } } catch { [void]$problems.Add('функции 2.2: ' + $_.Exception.Message) }

    # Ускорение 2.2: базы из фонового потока, быстрый разбор переводов, заранее открытый поток для задач.
    try {
        if ($script:dtErr.Rows.Count -ne @($script:ErrorDb).Count -or $script:dtWinR.Rows.Count -ne @($script:WinRDb).Count -or $script:dtCatalog.Rows.Count -ne @($script:AppDb).Count) { [void]$problems.Add('базы: таблицы не совпадают с данными') }
        else { [void]$uiRes.Add('базы из фона: ошибок ' + $script:dtErr.Rows.Count + ', команд ' + $script:dtWinR.Rows.Count + ', программ ' + $script:dtCatalog.Rows.Count) }
        $kk = New-Object 'System.Collections.Generic.Dictionary[string,object]'; Copy-LangSection 'kk' $kk
        if ($kk.Count -lt 100) { [void]$problems.Add('переводы kk: мало строк (' + $kk.Count + ')') }
        $fast = 'обычный'; if ($script:LangDict -is [System.Collections.IDictionary]) { $fast = 'быстрый' }
        [void]$uiRes.Add('переводы: ' + $fast + ' разбор, строк kk ' + $kk.Count)
        $sw6 = [System.Diagnostics.Stopwatch]::StartNew(); Open-SpareRunspace
        while ($script:SpareRs -and $script:SpareRs.RunspaceStateInfo.State -eq 'Opening' -and $sw6.ElapsedMilliseconds -lt 15000) { Start-Sleep -Milliseconds 50 }
        if (-not $script:SpareRs -or $script:SpareRs.RunspaceStateInfo.State -ne 'Opened') { [void]$problems.Add('запасной поток для задач не открылся') }
        else { [void]$uiRes.Add('запасной поток для задач: открыт за ' + $sw6.ElapsedMilliseconds + ' мс') }
        Append-Log 'проверка журнала'; Flush-LogFile
        if (-not ((Get-Content -LiteralPath $script:LogFile -Tail 3 -Encoding UTF8) -match 'проверка журнала')) { [void]$problems.Add('журнал: строка не записалась в файл') } else { [void]$uiRes.Add('журнал в файл: ok') }
    } catch { [void]$problems.Add('ускорение 2.2: ' + $_.Exception.Message) }
    $rep = Join-Path $env:SUPERNOVA_ROOT 'Supernova\selftest.txt'
    $txt = @('Supernova ' + $script:AppVersion + ' самопроверка ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) + @($uiRes) + @($problems | ForEach-Object { 'PROBLEM: ' + $_ }) + @($(if ($problems.Count -eq 0) { 'ИТОГ: OK' } else { 'ИТОГ: ОШИБОК ' + $problems.Count }))
    try { [System.IO.File]::WriteAllLines($rep, [string[]]$txt) } catch {}
    Flush-LogFile
    Write-Host ('Supernova ' + $script:AppVersion + ' SelfTest')
    Write-Host ('Actions: ' + $script:Actions.Count + ', wizards: ' + $script:Wizards.Count + ', error-db rows: ' + $script:ErrorDb.Count + ', WinR commands: ' + $script:WinRDb.Count + ', catalog apps: ' + $script:AppDb.Count)
    Write-Host ('Admin: ' + $script:IsAdmin + '; winget: ' + [bool](Get-Command winget -ErrorAction SilentlyContinue) + '; Windows build: ' + $script:OsBuild)
    Write-Host ('BootMarks: ' + ($script:BootMarks -join ', '))
    foreach ($pr in $problems) { Write-Host ('PROBLEM: ' + $pr) }
    if ($problems.Count -eq 0) { Write-Host 'SelfTest OK'; exit 0 }
    Write-Host ('SelfTest FAILED: ' + $problems.Count + ' problem(s)')
    exit 1
}

if ($NetAuto -and $script:IsAdmin) {
    $script:NetAutoRun = $true
    Set-AppMode 'pro'
    Set-NavTo 'Net'
    $script:Window.Add_ContentRendered({ if ($script:NetAutoRun) { $script:NetAutoRun = $false; Start-NetRun } })
}
# После смены темы: снова открыть настройки, как будто окно не закрывалось.
if ($Then -eq 'settings' -and -not $SelfTest -and -not $Shot) {
    $Then = ''
    $script:Window.Add_ContentRendered({ [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action] { try { Show-SettingsWindow 'general' } catch {} }) })
}
# Перезапуск с правами администратора: продолжаем то, что пользователь нажал до перезапуска.
if ($Then -and $script:IsAdmin -and -not $SelfTest -and -not $NetAuto) {
    $script:ThenAct = $Then
    $script:Window.Add_ContentRendered({
        if (-not $script:ThenAct) { return }
        [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action] {
            $t = $script:ThenAct; $script:ThenAct = $null
            if (-not $t) { return }
            try {
                Append-Log 'Права администратора получены, продолжаю начатое действие.'
                if ($t -eq 'care-full') { Start-Care $true }
                elseif ($t -eq 'care') { Start-Care $false }
                elseif ($t -eq 'file-restore') { Show-FileRestore }
                elseif ($t -match '^act:([a-z0-9-]+)$') { Invoke-FixAction $Matches[1] }
            } catch { Append-Log ('Не удалось продолжить действие: ' + $_.Exception.Message) }
        })
    })
}
# Снимки окна для сверки дизайна (-Shot "Simple,Home,..." -ShotOut папка): открывает разделы по очереди,
# сохраняет каждый в PNG и закрывает программу. Нужен для проверки внешнего вида на Windows без человека.
function Save-WindowShot([string]$path, $w = $null) {
    if (-not $w) { $w = $script:Window }; $el = $w.Content
    # SUPERNOVA_SHOT_SCALE=2: снимок в двойном разрешении (для видео и презентаций).
    $sc = 1.0; try { if ($env:SUPERNOVA_SHOT_SCALE) { $sc = [double]$env:SUPERNOVA_SHOT_SCALE } } catch {}
    $wd = [int][Math]::Ceiling($el.ActualWidth); $ht = [int][Math]::Ceiling($el.ActualHeight)
    $dv = New-Object System.Windows.Media.DrawingVisual
    $dc = $dv.RenderOpen()
    $r = New-Object System.Windows.Rect 0, 0, $wd, $ht
    if (-not $script:ShotClear) { $dc.DrawRectangle($w.Background, $null, $r) }
    $dc.DrawRectangle((New-Object System.Windows.Media.VisualBrush $el), $null, $r)
    $dc.Close()
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ([int]($wd * $sc)), ([int]($ht * $sc)), (96 * $sc), (96 * $sc), ([System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($dv)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [System.IO.File]::Create($path); try { $enc.Save($fs) } finally { $fs.Close() }
}
if ($Shot) {
    if (-not $ShotOut) { $ShotOut = Join-Path $env:SUPERNOVA_ROOT 'Supernova\shots' }
    [void](New-Item -ItemType Directory -Force -Path $ShotOut)
    $script:Window.WindowStartupLocation = 'Manual'; $script:Window.Left = 0; $script:Window.Top = 0
    $script:Window.Width = 1320; $script:Window.Height = 860
    # Для проверки на сборочном сервере: как программа масштабируется под монитор.
    $script:Window.Add_ContentRendered({
        $info = 'dpimode=' + $script:DpiMode
        try { $info += ' theme=' + $script:Theme + ' ' + ((@('#34F08E', '#13A85A', '#22E07A', '#040A09', '#B8102521') | ForEach-Object { $_ + '>' + (Get-ThemeColor $_) }) -join ' ') } catch {}
        try {
            $ht = [System.Windows.Interop.HwndTarget]; $bf = [System.Reflection.BindingFlags]'NonPublic,Static,Public'
            foreach ($pn in 'IsPerMonitorDpiScalingEnabled', 'IsProcessPerMonitorDpiAware') { $pi = $ht.GetProperty($pn, $bf); if ($pi) { $info += ' ' + $pn + '=' + $pi.GetValue($null, $null) } }
            $info += ' dpi=' + [System.Windows.Media.VisualTreeHelper]::GetDpi($script:Window).PixelsPerDip
        } catch { $info += ' err=' + $_.Exception.Message }
        try { [System.IO.File]::WriteAllText((Join-Path $ShotOut 'dpi.txt'), $info) } catch {}
    })
    $script:ShotQ = New-Object System.Collections.ArrayList
    foreach ($s0 in ($Shot -split ',')) { if ($s0.Trim()) { [void]$script:ShotQ.Add($s0.Trim()) } }
    $script:ShotCur = $null; $script:ShotWin = $null; $script:ShotClear = $false
    $script:ShotTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ShotTimer.Interval = [TimeSpan]::FromMilliseconds(2500)
    $script:ShotTimer.Add_Tick({
        try {
            if ($script:ShotCur) { Save-WindowShot (Join-Path $ShotOut ($script:ShotCur.Replace('+', '_') + '.png')) $script:ShotWin; Write-Host ('shot ' + $script:ShotCur) }
            if ($script:ShotWin) { $script:ShotWin.Close(); $script:ShotWin = $null }
            if ($script:ShotClear) { $script:ShotClear = $false; foreach ($c in $script:UI.RootGrid.Children) { if ($c -is [System.Windows.Shapes.Rectangle] -or $c -eq $script:UI.AuroraHost) { $c.Visibility = 'Visible' } } }
        } catch { Write-Host ('shot failed ' + $script:ShotCur + ': ' + $_.Exception.Message) }
        if ($script:ShotQ.Count -eq 0) { $script:ShotTimer.Stop(); try { Flush-LogFile } catch {}; [System.Environment]::Exit(0) }
        $script:ShotCur = [string]$script:ShotQ[0]; $script:ShotQ.RemoveAt(0)
        try {
            $sp0 = $script:ShotCur.Split('+')
            # set+раздел: окно настроек на этом разделе.
            # ui+раздел: окно без фона (прозрачный PNG), чтобы примерить другие фоны.
            # tour+N: шаг N обучения поверх главного окна.
            if ($sp0[0] -ne 'tour' -and $script:Tour) { Stop-Tour }
            if ($sp0[0] -eq 'diagdemo') {
                # Пример результатов проверки для снимка (простой режим).
                Set-AppMode 'simple'; Set-NavTo 'Diag'
                try { $script:dtChecks.Clear() } catch {}
                foreach ($r in @(@('ok', 'Защитник Windows работает', 'Базы обновлялись 0 дн. назад.', ''), @('warn', 'Временные файлы', 'Можно освободить 3.4 ГБ.', 'temp-clean'), @('ok', 'Диски в порядке', 'SMART: ошибок нет.', ''), @('bad', 'Мало места на диске C:', 'Свободно 6%.', 'temp-clean'), @('ok', 'Интернет работает', 'Ответ за 18 мс.', ''), @('warn', 'Автозагрузка', '12 программ запускаются вместе с Windows.', ''), @('ok', 'Обновления Windows', 'Установлены все важные.', ''), @('ok', 'Принтеры без проблем', 'Служба печати работает.', ''))) { try { Add-CheckRow $r[0] $r[1] $r[2] $r[3] } catch {} }
                try { [void](Update-Score) } catch {}
                $script:UI.SimpleResults.Visibility = 'Visible'
            }
            elseif ($sp0[0] -eq 'fixsum') {
                # Пример итога «Исправить всё» для снимка.
                try { Add-CheckRow 'warn' 'Обновления Windows' 'есть неустановленные обновления' } catch {}
                $script:LastScore = 91
                $script:FixSummary = @{ Score = 64; Problems = @('Временные файлы', 'Автозагрузка', 'Обновления Windows'); Free = ((Get-FreeBytesC) - 3.4GB); Boot = 48; At = (Get-Date) }
                $script:ShotNoModal = $true; try { Show-FixSummary } finally { $script:ShotNoModal = $false }
            }
            elseif ($sp0[0] -eq 'wgdemo') {
                # Пример списка программ с отмеченными галочками для снимка (проверка стиля GridCheck).
                Set-AppMode 'pro'; Set-NavTo 'Winget'
                try { $script:dtSearch.Clear() } catch {}
                foreach ($a in @(@($true, '7-Zip', '7zip.7zip', '23.01', 'winget'), @($false, 'Google Chrome', 'Google.Chrome', '120.0', 'winget'), @($true, 'VLC media player', 'VideoLAN.VLC', '3.0.20', 'winget'), @($false, 'Mozilla Firefox', 'Mozilla.Firefox', '121.0', 'winget'), @($true, 'Notepad++', 'Notepad++.Notepad++', '8.6', 'winget'), @($false, 'Telegram', 'Telegram.TelegramDesktop', '4.14', 'winget'))) {
                    try { $row = $script:dtSearch.NewRow(); $row['Sel'] = $a[0]; $row['Name'] = $a[1]; $row['Id'] = $a[2]; $row['Version'] = $a[3]; $row['Source'] = $a[4]; $script:dtSearch.Rows.Add($row) } catch {}
                }
            }
            elseif ($sp0[0] -eq 'fleetdemo') {
                # Пример «Парк ПК» для снимка: три кабинета, жалобы, один выключенный и один новый ПК.
                $n0 = Get-Date
                $e0 = { param($days, $s, $ip, $g, $disk, $p) $o = [ordered]@{ d = $n0.AddDays(-$days).ToString('yyyy-MM-dd HH:mm'); s = $s; ip = $ip; g = $g; disk = $disk }; if ($p) { $o['p'] = @($p) }; [pscustomobject]$o }
                $h0 = @{
                    'K12-PC01' = @((& $e0 3 '94' '192.168.1.11' 'Кабинет 12' 'ok' $null))
                    'K12-PC02' = @((& $e0 3 '88' '192.168.1.12' 'Кабинет 12' 'ok' $null))
                    'K12-PC03' = @((& $e0 40 '81' '192.168.1.13' 'Кабинет 12' 'ok' $null), (& $e0 3 '52' '192.168.1.13' 'Кабинет 12' 'ok' @('Мало места на диске C:', 'Много программ в автозагрузке')))
                    'K12-PC04' = @((& $e0 3 '90' '192.168.1.14' 'Кабинет 12' 'bad: WDC WD10 Warning' @('Диск: признаки износа')))
                    'K12-PC05' = @((& $e0 3 '79' '192.168.1.15' 'Кабинет 12' 'ok' @('Временные файлы', 'Мало места на диске C:')))
                    'K14-PC01' = @((& $e0 5 '91' '192.168.1.21' 'Кабинет 14' 'ok' $null))
                    'K14-PC02' = @((& $e0 5 '67' '192.168.1.22' 'Кабинет 14' 'ok' @('Мало места на диске C:', 'Не установлены обновления Windows')))
                    'K14-PC03' = @((& $e0 45 '85' '192.168.1.23' 'Кабинет 14' 'ok' @('Временные файлы')))
                    'K14-PC04' = @((& $e0 5 '93' '192.168.1.24' 'Кабинет 14' 'ok' $null))
                    'TEACHER-PC' = @((& $e0 2 '96' '192.168.1.30' 'Учительская' 'ok' $null))
                }
                $ib0 = New-Object System.Collections.ArrayList
                foreach ($c0 in @(@('K14-PC02', 'Очень медленно работает и зависает браузер'), @('K12-PC04', 'Не печатает принтер в кабинете'), @('TEACHER-PC', 'Проектор не показывает изображение'), @('K12-PC04', 'Компьютер долго включается'))) { [void]$ib0.Add(@($null, [pscustomobject]@{ pc = $c0[0]; ip = ''; time = $n0.AddDays(-2).ToString('yyyy-MM-dd HH:mm:ss'); text = $c0[1] })) }
                $fd1 = Get-FleetData $h0 $ib0 "Кабинет 12: 192.168.1.11-16`nКабинет 14: 192.168.1.21-24`nУчительская: 192.168.1.30" $n0
                $on0 = @{}; foreach ($i0 in (@(11..16) + @(21..24) + @(30))) { $on0['192.168.1.' + $i0] = ($i0 -ne 24) }
                Set-FleetOnline $fd1 $on0
                $script:ShotWin = New-FleetWindow $fd1 $true; $script:ShotWin.Show()
            }
            elseif ($sp0[0] -eq 'statsdemo') {
                # Пример «Что ломается чаще всего» для снимка.
                $st1 = @{ runs = 12; items = @{
                        'Мало места на диске C:' = @{ n = 9; first = '2026-10-01'; last = '2026-12-07'; lvl = 'bad'; a = 'ui:clean' }
                        'Много программ в автозагрузке' = @{ n = 7; first = '2026-10-03'; last = '2026-12-07'; lvl = 'warn'; a = '' }
                        'Временные файлы' = @{ n = 6; first = '2026-10-01'; last = '2026-12-05'; lvl = 'warn'; a = 'temp-clean' }
                        'Не установлены обновления Windows' = @{ n = 3; first = '2026-11-02'; last = '2026-11-28'; lvl = 'warn'; a = '' }
                        'Были внезапные перезагрузки' = @{ n = 2; first = '2026-11-10'; last = '2026-11-20'; lvl = 'warn'; a = 'bsod-trace' }
                        'DNS отвечает медленно' = @{ n = 1; first = '2026-11-15'; last = '2026-11-15'; lvl = 'bad'; a = '' }
                    } }
                $script:ShotWin = New-ProblemStatsWindow $st1; $script:ShotWin.Show()
            }
            elseif ($sp0[0] -eq 'pickdemo') {
                Wait-SwData
                $script:ShotWin = New-AppPickWindow 'Google.Chrome 7zip.7zip VideoLAN.VLC Adobe.Acrobat.Reader.64-bit'
                $script:AppPick.Cats.SelectedIndex = 1; $script:ShotWin.Show()
            }
            elseif ($sp0[0] -eq 'tour') { if (-not $script:Tour) { Start-Tour $true }; Show-TourStep ([int]$sp0[1] - 1) }
            elseif ($sp0[0] -eq 'ui') {
                Set-AppMode 'pro'; Set-NavTo $sp0[1]; $script:ShotClear = $true
                foreach ($c in $script:UI.RootGrid.Children) { if ($c -is [System.Windows.Shapes.Rectangle] -or $c -eq $script:UI.AuroraHost) { $c.Visibility = 'Hidden' } }
            }
            elseif ($sp0[0] -eq 'menu') { $script:ShotNoModal = $true; try { Invoke-TileClick $script:UI[('BtnGrp' + $sp0[1])] } finally { $script:ShotNoModal = $false } }
            elseif ($sp0[0] -eq 'set') { $script:ShotWin = New-SettingsWindow $sp0[1]; $script:ShotWin.Show() }
            elseif ($sp0.Count -gt 1) { Set-AppMode $sp0[0]; Set-NavTo $sp0[1] } else { Set-NavTo $sp0[0] }
        } catch { Write-Host ('nav failed ' + $script:ShotCur + ': ' + $_.Exception.Message) }
    })
    $script:Window.Add_ContentRendered({ $script:ShotTimer.Start() })
}
Mark-Boot 'ui'
[void]$script:Window.ShowDialog()
