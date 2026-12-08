# =====================================================================================
#  ЯДРО (без интерфейса): чистые функции, которые можно тестировать отдельно
#  Зависимости: переменные $script:IsAdmin и $script:ErrorDb/$script:ErrHex/$script:ErrDec
#  (их задаёт вызывающий код или функция Initialize-ErrorIndex).
# =====================================================================================

# Разбор баз (ошибки/Win+R/каталог) запускаем в фоне КАК МОЖНО РАНЬШЕ, чтобы он
# успел закончиться к первому использованию (Wait-SwData в 63_ui_tabs). Забирает
# результат там же. Ускоряет запуск: разбор идёт параллельно построению интерфейса.
$script:SwDataLoad = {
    param($jErr, $jWinR, $jApp)
    $o = @{ ErrorDb = @(); WinRDb = @(); AppDb = @() }
    # Без @(...): в Windows PowerShell 5.1 ConvertFrom-Json отдаёт массив одним объектом.
    if ($jErr) { $o.ErrorDb = $jErr | ConvertFrom-Json }
    if ($jWinR) { $o.WinRDb = $jWinR | ConvertFrom-Json }
    if ($jApp) { $o.AppDb = $jApp | ConvertFrom-Json }
    # Строки добавляются массивом значений (порядок колонок как ниже) - это в разы быстрее, чем NewRow по полям.
    $t = New-Object System.Data.DataTable
    foreach ($n in 'Group', 'Code', 'Meaning', 'Action') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.ErrorDb) { [void]$t.Rows.Add([object[]]@([string]$r.g, [string]$r.c, [string]$r.m, [string]$r.a)) }
    $t.EndLoadData(); $o.dtErr = $t

    $t = New-Object System.Data.DataTable
    foreach ($n in 'Group', 'Command', 'Description', 'Can') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.WinRDb) {
        $cmd = [string]$r.c
        $can = 'Y'
        if ($cmd -match '<' -or $cmd -match ',\s' -or $cmd -match '^verifier' -or $cmd -match '\$') { $can = 'N' }
        if ($cmd -match '^(calc|msdt)' -and $cmd -match ',') { $can = 'N' }
        [void]$t.Rows.Add([object[]]@([string]$r.g, $cmd, [string]$r.d, $can))
    }
    $t.EndLoadData(); $o.dtWinR = $t

    $t = New-Object System.Data.DataTable
    [void]$t.Columns.Add('Sel', [bool])
    foreach ($n in 'Category', 'Id', 'Name') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.AppDb) { [void]$t.Rows.Add([object[]]@($false, [string]$r.k, [string]$r.i, [string]$r.n)) }
    $t.EndLoadData(); $o.dtCatalog = $t
    return $o
}
$script:ErrorDb = @(); $script:WinRDb = @(); $script:AppDb = @()
$script:SwDataPs = $null; $script:SwDataH = $null; $script:SwDataReady = $false
# Фоновые режимы (сетевое задание, значок у часов, проверка по расписанию, удаление) окна не строят: им поток не нужен.
if (-not ($RemoteJob -or $ScheduledCheck -or $Tray -or $Uninstall)) {
    try {
        $script:SwDataPs = [powershell]::Create()
        [void]$script:SwDataPs.AddScript([string]$script:SwDataLoad).AddArgument((Get-SwAsset 'ErrorDb')).AddArgument((Get-SwAsset 'WinRDb')).AddArgument((Get-SwAsset 'AppDb'))
        $script:SwDataH = $script:SwDataPs.BeginInvoke()
    } catch { $script:SwDataPs = $null }
}

function New-DT {
    param([string[]]$Names, [string[]]$Bools = @())
    $dt = New-Object System.Data.DataTable
    foreach ($n in $Names) {
        if ($Bools -contains $n) { [void]$dt.Columns.Add($n, [bool]) } else { [void]$dt.Columns.Add($n, [string]) }
    }
    # Запятая здесь ОБЯЗАТЕЛЬНА: DataTable сам по себе перечисляемый (как набор строк),
    # и без запятой PowerShell при возврате richt попытался бы разложить его на отдельные строки.
    # Это единственное место в проекте, где комма-оператор нужен; в остальных функциях,
    # возвращающих массив из нескольких строк текста, запятая, наоборот, вредна (см. CHANGELOG).
    return ,$dt
}

function SB { param([scriptblock]$Block) return $Block.ToString() }

function S-Exe { param([string]$File, [string[]]$ArgList = @(), [string]$Enc = 'oem') return @{ Type = 'exe'; File = $File; Args = $ArgList; Enc = $Enc } }

function S-Ps  { param([string]$Text) return @{ Type = 'ps'; Text = $Text } }

function S-Fn  { param([string]$Name, [object[]]$FnArgs = @()) return @{ Type = 'fn'; Text = $Name; Args = $FnArgs } }

function Q     { param([string]$s) return ("'" + $s.Replace("'", "''") + "'") }

function Escape-Like([string]$s) {
    return $s.Replace('[', '[[]').Replace('%', '[%]').Replace('*', '[*]').Replace("'", "''")
}

function Format-Hint($r) {
    $s = [string]$r.c + ': ' + [string]$r.m
    if ($r.a) { $s += ' -> ' + [string]$r.a }
    if ($s.Length -gt 380) { $s = $s.Substring(0, 380) + '...' }
    return $s
}

function Find-ErrorHints([string]$text, [int]$max = 5) {
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    if ([string]::IsNullOrEmpty($text)) { return @() }
    foreach ($m in [regex]::Matches($text, '0x[0-9A-Fa-f]{4,8}')) {
        try {
            $k = [Convert]::ToInt64($m.Value.Substring(2), 16)
            if ($script:ErrHex.ContainsKey($k) -and -not $seen.ContainsKey('h' + $k)) { $seen['h' + $k] = 1; [void]$out.Add((Format-Hint $script:ErrHex[$k])) }
        } catch {}
    }
    # десятичные коды возврата (например, winget: -1978335189 = 0x8A15002B)
    foreach ($m in [regex]::Matches($text, '(?<![\w.])-?\d{9,10}(?![\w.])')) {
        try {
            $n = [int64]$m.Value
            if ($n -lt 0) { $n += 4294967296 }
            if ($script:ErrHex.ContainsKey($n) -and -not $seen.ContainsKey('h' + $n)) { $seen['h' + $n] = 1; [void]$out.Add((Format-Hint $script:ErrHex[$n])) }
        } catch {}
    }
    foreach ($m in [regex]::Matches($text, '(?i)(?:error|ошибка|код ошибки|error code|system error)[^0-9\r\n]{0,14}(\d{2,5})\b')) {
        $k = [int]$m.Groups[1].Value
        if ($script:ErrDec.ContainsKey($k) -and -not $seen.ContainsKey('d' + $k)) { $seen['d' + $k] = 1; [void]$out.Add((Format-Hint $script:ErrDec[$k])) }
    }
    foreach ($r in $script:ErrorDb) {
        $c = [string]$r.c
        if ($c.Length -gt 14 -and $c -notmatch '^0x' -and $text.IndexOf($c, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and -not $seen.ContainsKey('t' + $c)) {
            $seen['t' + $c] = 1; [void]$out.Add((Format-Hint $r))
        }
    }
    $res = @($out | Select-Object -First $max)
    return $res
}

function Get-Verdict([string]$id, [string]$text, $exits, [bool]$IsAdmin = $true) {
    $t = $text
    $nonZero = @()
    foreach ($e in $exits) { if ([int]$e.Code -ne 0) { $nonZero += $e } }
    if ($t -match '(?i)Access is denied|Отказано в доступе|requires elevation|требует повышения|требуется повышение|must be an administrator|должны быть администратором|необходимо быть администратором') {
        if (-not $IsAdmin) { return @{ Level = 'bad'; Text = 'Не хватает прав. Запустите программу от имени администратора (кнопка вверху).' } }
    }
    switch ($id) {
        'sfc' {
            if ($t -match '(?i)system repair pending|ожидается восстановление системы') { return @{ Level = 'warn'; Text = 'Ждёт перезагрузки: перезагрузите ПК и запустите проверку ещё раз.' } }
            if ($t -match '(?i)could not perform the requested operation|не удается выполнить запрошенную операцию|не удалось выполнить запрошенную операцию') { return @{ Level = 'bad'; Text = 'Проверка не началась. Попробуйте в безопасном режиме или выполните «Проверить файловую систему диска».' } }
            if ($t -match '(?i)unable to fix some of them|не может восстановить некоторые|не удалось восстановить') { return @{ Level = 'bad'; Text = 'Часть файлов исправить не удалось. Запустите «Полное восстановление системных файлов (DISM + SFC)».' } }
            if ($t -match '(?i)successfully repaired|успешно их восстановила|успешно восстановила') { return @{ Level = 'ok'; Text = 'Повреждённые файлы найдены и восстановлены. Перезагрузите ПК.' } }
            if ($t -match '(?i)did not find any integrity violations|не обнаружила нарушений целостности') { return @{ Level = 'ok'; Text = 'Системные файлы в порядке.' } }
        }
        'dism-restore' {
            if ($t -match '(?i)0x800f081f|source files could not be found|не удалось найти исходные файлы') { return @{ Level = 'bad'; Text = 'DISM не нашёл источник восстановления. Подключите ISO вашей версии Windows и используйте параметр /Source (см. документ, раздел E.5).' } }
            if ($t -match '(?i)unable to fix some of them|не может восстановить некоторые') { return @{ Level = 'bad'; Text = 'После DISM часть файлов всё ещё не исправлена. Остаётся обновление Windows «поверх» (запуск setup.exe с ISO, «Сохранить файлы и приложения»).' } }
            if ($t -match '(?i)restore operation completed successfully|операция восстановления успешно завершена') { return @{ Level = 'ok'; Text = 'Хранилище компонентов восстановлено, системные файлы проверены. Перезагрузите ПК.' } }
        }
        'dism-check' {
            if ($t -match '(?i)not repairable|не подлежит восстановлению') { return @{ Level = 'bad'; Text = 'Хранилище не подлежит простому восстановлению: нужен источник (ISO) или обновление Windows «поверх».' } }
            if ($t -match '(?i)is repairable|подлежит восстановлению') { return @{ Level = 'warn'; Text = 'Есть повреждения, их можно исправить: запустите «Полное восстановление (DISM + SFC)».' } }
            if ($t -match '(?i)No component store corruption detected|Повреждение хранилища компонентов не обнаружено') { return @{ Level = 'ok'; Text = 'Хранилище компонентов в порядке.' } }
        }
        'chkdsk-scan' {
            if ($t -match '(?i)type of the file system is RAW|тип файловой системы.*RAW') { return @{ Level = 'bad'; Text = 'Файловая система не распознана (RAW). НЕ форматируйте диск, если данные нужны: сначала восстановление данных.' } }
            if ($t -match '(?i)found no problems|не обнаружила проблем|не обнаружено проблем') { return @{ Level = 'ok'; Text = 'Ошибок файловой системы не найдено.' } }
            if ($t -match '(?i)found problems|found errors|errors found|run chkdsk with the /f|обнаружил[аи] (проблемы|ошибки)|обнаружены (проблемы|ошибки)|нашла проблемы') { return @{ Level = 'warn'; Text = 'Найдены ошибки. Выполните chkdsk /f (для системного диска - при перезагрузке) и сделайте резервную копию.' } }
        }
        'wmi-verify' {
            if ($t -match '(?i)inconsistent|несогласован|не согласован') { return @{ Level = 'bad'; Text = 'Репозиторий WMI повреждён. Выполните winmgmt /salvagerepository (см. документ, раздел 2.5).' } }
            if ($t -match '(?i)consistent|согласован') { return @{ Level = 'ok'; Text = 'База WMI в порядке.' } }
        }
        'trimq' {
            if ($t -match 'DisableDeleteNotify\s*=\s*0') { return @{ Level = 'ok'; Text = 'TRIM включён - так и должно быть для SSD.' } }
            if ($t -match 'DisableDeleteNotify\s*=\s*1') { return @{ Level = 'warn'; Text = 'TRIM выключен. Включить: fsutil behavior set DisableDeleteNotify 0.' } }
            if ($t -match '(?i)not currently set|не задан') { return @{ Level = 'ok'; Text = 'Значение не задано вручную: действует настройка по умолчанию (для SSD TRIM включён).' } }
        }
        'time-sync' {
            if ($t -match '(?i)completed successfully|выполнена успешно|успешно') { return @{ Level = 'ok'; Text = 'Время синхронизировано.' } }
            return @{ Level = 'warn'; Text = 'Синхронизация не удалась. Проверьте интернет и службу времени.' }
        }
        'wu-reset' { return @{ Level = 'warn'; Text = 'Сброс выполнен. Перезагрузите ПК и проверьте обновления (первая проверка может идти долго).' } }
        'net-reset' { return @{ Level = 'warn'; Text = 'Сброс выполнен. Перезагрузите ПК, чтобы изменения вступили в силу.' } }
        'reregister-apps' { return @{ Level = 'warn'; Text = 'Готово. Перезагрузите ПК и проверьте, заработали ли «Пуск», «Параметры», Магазин.' } }
    }
    if ($nonZero.Count -gt 0) {
        return @{ Level = 'warn'; Text = ('Команда завершилась с кодом ' + $nonZero[0].Code + ' (' + $nonZero[0].File + '). Подробности - в журнале ниже.') }
    }
    if ($t -match '(?im)^(ОШИБКА|Не удалось|Ошибка:|Error:)') {
        return @{ Level = 'warn'; Text = 'Выполнено с замечаниями: прочитайте журнал ниже.' }
    }
    return @{ Level = 'ok'; Text = 'Выполнено.' }
}

# Похоже ли значение на Id пакета winget: Publisher.App (точка с символами после)
# или 12-символьный код магазина. Так строка-итог («10 upgrades available.») не
# принимается за пакет, а заголовок находится по первой строке данных.
function Test-WingetId([string]$id) {
    return ($id -match '^[\w\-+]+(\.[\w\-+]+)+$' -or $id -match '^9[A-Z0-9]{11}$')
}
# Разбивает строку winget на ячейки по позициям столбцов заголовка.
function Split-WingetLine([string]$ln, $starts) {
    $cells = @()
    for ($c = 0; $c -lt $starts.Count; $c++) {
        $s = $starts[$c]
        if ($s -ge $ln.Length) { $cells += ''; continue }
        if ($c -lt $starts.Count - 1) {
            $e = $starts[$c + 1]; if ($e -gt $ln.Length) { $e = $ln.Length }
            $cells += $ln.Substring($s, $e - $s).Trim()
        } else { $cells += $ln.Substring($s).Trim() }
    }
    return [string[]]$cells
}
function ConvertFrom-WingetTable([string]$text) {
    # Чистим вывод: BOM, управляющие символы и строки-спиннеры прогресса (- \ | /).
    $clean = $text.TrimStart([char]0xFEFF)
    $lines = @(($clean -replace "`r", "`n") -split "`n" | ForEach-Object {
            ($_ -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
        } | Where-Object { $_.Trim().Length -gt 0 -and $_.Trim() -notmatch '^[-\\/|]$' })
    if ($lines.Count -lt 2) { return @() }
    # Разделитель из дефисов есть не всегда: новый winget при выводе в трубу его не печатает.
    $sep = -1
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^[-─]{8,}\s*$') { $sep = $i; break } }
    if ($sep -ge 1) {
        $hdrIdx = $sep - 1; $dataStart = $sep + 1
    } else {
        # Без разделителя: заголовок - первая строка, за которой следующая разбирается как данные.
        $hdrIdx = -1
        for ($i = 0; $i -lt $lines.Count - 1; $i++) {
            $st = @([regex]::Matches($lines[$i], '\S+(?:\s\S+)*') | ForEach-Object { $_.Index })
            if ($st.Count -lt 3) { continue }
            $probe = Split-WingetLine $lines[$i + 1] $st
            if ($probe.Count -ge 2 -and (Test-WingetId ([string]$probe[1]))) { $hdrIdx = $i; break }
        }
        if ($hdrIdx -lt 0) { return @() }
        $dataStart = $hdrIdx + 1
    }
    $starts = @([regex]::Matches($lines[$hdrIdx], '\S+(?:\s\S+)*') | ForEach-Object { $_.Index })
    if ($starts.Count -lt 3) { return @() }
    $rows = New-Object System.Collections.ArrayList
    for ($i = $dataStart; $i -lt $lines.Count; $i++) {
        $cells = Split-WingetLine $lines[$i] $starts
        if (Test-WingetId ([string]$cells[1])) { [void]$rows.Add($cells) }
    }
    return $rows.ToArray()
}

function Test-IsStoreId([string]$id) { return ($id -match '^9[A-Z0-9]{11}$') }

# Быстрое заполнение выпадающего списка уникальными значениями поля (без медленного
# конвейера ForEach-Object | Select-Object -Unique: заметно экономит время запуска).
function Add-UniqueItems($combo, $rows, [string]$field, [string]$allLabel) {
    [void]$combo.Items.Add($allLabel)
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($r in @($rows)) { $v = [string]$r.$field; if ($v -and $set.Add($v)) { [void]$combo.Items.Add($v) } }
    $combo.SelectedIndex = 0
}

function PsWith([hashtable]$Vars, [string]$Body) {
    $pre = ''
    foreach ($k in $Vars.Keys) { $pre += ('$' + $k + ' = ' + (Q ([string]$Vars[$k])) + "`n") }
    return $pre + $Body
}

function ConvertTo-WingetRows {
    param([string]$Text, [string]$Mode)
    $result = New-Object System.Collections.ArrayList
    foreach ($c in @(ConvertFrom-WingetTable $Text)) {
        $last = [string]$c[$c.Count - 1]
        $row = @{ Name = [string]$c[0]; Id = [string]$c[1]; Version = [string]$c[2]; Available = ''; Source = '' }
        if ($Mode -eq 'search') { $row.Source = $last }
        elseif ($last -eq 'winget' -or $last -eq 'msstore') {
            $row.Source = $last
            if ($c.Count -ge 5) { $row.Available = [string]$c[3] }
        }
        else { $row.Available = $last }
        [void]$result.Add($row)
    }
    return $result.ToArray()
}

function Initialize-ErrorIndex {
    param($ErrorDb)
    $script:ErrorDb = $ErrorDb
    $script:ErrHex = @{}
    $script:ErrDec = @{}
    foreach ($r in @($ErrorDb)) {
        $c = [string]$r.c
        if ($c -match '^0x([0-9A-Fa-f]{1,8})$') {
            $k = [Convert]::ToInt64($Matches[1], 16)
            if (-not $script:ErrHex.ContainsKey($k)) { $script:ErrHex[$k] = $r }
        } elseif ($c -match '^(?:Error|MSI) (\d+)$') {
            $k = [int]$Matches[1]
            if (-not $script:ErrDec.ContainsKey($k)) { $script:ErrDec[$k] = $r }
        }
    }
}

function Build-InstallArgs {
    param([string]$Id, [string]$Source = '', [bool]$Silent = $true, [int]$ScopeIndex = 0)
    $a = New-Object System.Collections.ArrayList
    [void]$a.Add('install')
    if ($Id -match '\.' -or (Test-IsStoreId $Id)) { [void]$a.AddRange(@('--id', $Id, '-e')) } else { [void]$a.Add($Id) }
    if ($Source -eq 'msstore' -or (Test-IsStoreId $Id)) { [void]$a.AddRange(@('--source', 'msstore')) }
    [void]$a.AddRange(@('--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'))
    if ($Silent) { [void]$a.Add('--silent') }
    if ($ScopeIndex -eq 1) { [void]$a.AddRange(@('--scope', 'user')) }
    elseif ($ScopeIndex -eq 2) { [void]$a.AddRange(@('--scope', 'machine')) }
    return [string[]]$a.ToArray()
}

function Get-InstallSummary {
    param([string]$Text, $Exits, [string]$Word)
    # 0 - успех; -1978335189 (0x8A15002B) - обновлять нечего; -1978335153 (0x8A15004F) - версия не новее
    $okCodes = @(0, -1978335189, -1978335153)
    $ok = 0; $fail = 0
    foreach ($e in @($Exits)) {
        if ($okCodes -contains [int]$e.Code) { $ok++ } else { $fail++ }
    }
    if ($fail -eq 0) {
        return @{ Level = 'ok'; Text = ($Word + ': успешно (' + $ok + '). Если программа не появилась в меню «Пуск» - перезапустите консоль или сеанс.'); Hints = '' }
    }
    $h = @(Find-ErrorHints $Text 3)
    $hints = ''
    if ($h.Count -gt 0) { $hints = 'Подсказки:' + "`r`n" + ($h -join "`r`n") }
    return @{ Level = 'warn'; Text = ($Word + ': успешно ' + $ok + ', с ошибками ' + $fail + '. Смотрите журнал; частые причины: нет интернета, нужны права админа, пакет закрыт разработчиком.'); Hints = $hints }
}

function Protect-Text {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $t = $Text
    $pairs = @(
        @($env:USERPROFILE, '<USERPROFILE>'),
        @($env:USERNAME, '<USER>'),
        @($env:COMPUTERNAME, '<PC>'),
        @($env:USERDOMAIN, '<DOMAIN>')
    )
    foreach ($pair in $pairs) {
        $v = [string]$pair[0]
        if ($v.Length -ge 2) { $t = [regex]::Replace($t, [regex]::Escape($v), [string]$pair[1], 'IgnoreCase') }
    }
    $t = [regex]::Replace($t, '\b(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b', '$1.$2.x.x')
    $t = [regex]::Replace($t, '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', 'xx:xx:xx:xx:xx:xx')
    return $t
}

function Test-AppIntegrity {
    param($Actions, [string]$WorkerCode, $ErrorDb, $WinRDb, $AppDb, $Wizards = @())
    $problems = New-Object System.Collections.ArrayList
    $tok = $null; $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($WorkerCode, [ref]$tok, [ref]$err)
    foreach ($e in @($err)) { [void]$problems.Add('Worker: ' + $e.Message + ' (line ' + $e.Extent.StartLineNumber + ')') }
    $workerFns = @([regex]::Matches($WorkerCode, '(?m)^function\s+([\w-]+)') | ForEach-Object { $_.Groups[1].Value })
    $ids = @{}
    foreach ($a in @($Actions)) {
        $id = [string]$a.Id
        if (-not $id) { [void]$problems.Add('Action without Id'); continue }
        if ($ids.ContainsKey($id)) { [void]$problems.Add('Duplicate action id: ' + $id) }
        $ids[$id] = 1
        foreach ($f in 'Group', 'Title', 'Desc', 'Risk', 'Time') {
            if (-not [string]$a[$f]) { [void]$problems.Add('Action ' + $id + ': empty ' + $f) }
        }
        if (@('low', 'medium', 'high') -notcontains [string]$a.Risk) { [void]$problems.Add('Action ' + $id + ': bad risk') }
        $steps = @($a.Steps)
        if ($steps.Count -eq 0) { [void]$problems.Add('Action ' + $id + ': no steps'); continue }
        $i = 0
        foreach ($st in $steps) {
            $i++
            switch ([string]$st.Type) {
                'exe' { if (-not [string]$st.File) { [void]$problems.Add('Action ' + $id + ' step ' + $i + ': empty file') } }
                'ps'  {
                    $t2 = $null; $e2 = $null
                    [void][System.Management.Automation.Language.Parser]::ParseInput([string]$st.Text, [ref]$t2, [ref]$e2)
                    foreach ($x in @($e2)) { [void]$problems.Add('Action ' + $id + ' step ' + $i + ': ' + $x.Message + ' (line ' + $x.Extent.StartLineNumber + ')') }
                }
                'fn'  { if ($workerFns -notcontains [string]$st.Text) { [void]$problems.Add('Action ' + $id + ' step ' + $i + ': worker function not found: ' + $st.Text) } }
                default { [void]$problems.Add('Action ' + $id + ' step ' + $i + ': unknown step type') }
            }
        }
    }
    foreach ($w in @($Wizards)) {
        $wid = [string]$w.Id
        if (-not $wid) { [void]$problems.Add('Wizard without Id'); continue }
        foreach ($f in 'Title', 'Desc') {
            if (-not [string]$w[$f]) { [void]$problems.Add('Wizard ' + $wid + ': empty ' + $f) }
        }
        $wsteps = @($w.Steps)
        if ($wsteps.Count -eq 0) { [void]$problems.Add('Wizard ' + $wid + ': no steps'); continue }
        $i = 0
        foreach ($ws in $wsteps) {
            $i++
            $said = [string]$ws.ActionId
            if (-not $said) { [void]$problems.Add('Wizard ' + $wid + ' step ' + $i + ': empty ActionId') }
            elseif (-not $ids.ContainsKey($said)) { [void]$problems.Add('Wizard ' + $wid + ' step ' + $i + ': unknown action id ' + $said) }
        }
    }
    if (@($ErrorDb).Count -lt 50) { [void]$problems.Add('Error database looks empty') }
    if (@($WinRDb).Count -lt 50) { [void]$problems.Add('Win+R database looks empty') }
    if (@($AppDb).Count -lt 50) { [void]$problems.Add('App catalog looks empty') }
    $seenApp = @{}
    foreach ($x in @($AppDb)) {
        $k = [string]$x.i
        if ($seenApp.ContainsKey($k)) { [void]$problems.Add('Duplicate catalog id: ' + $k) }
        $seenApp[$k] = 1
    }
    return @($problems)
}

function Format-StepsPreview {
    # Человекочитаемое описание шагов действия - "что будет выполнено", без запуска чего-либо.
    # Используется и в раскрывающемся предпросмотре на карточке действия, и в режиме "Пробный прогон".
    param($Steps)
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($st in @($Steps)) {
        switch ([string]$st.Type) {
            'exe' {
                $argText = ''
                if ($st.Args) {
                    $parts = @($st.Args | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } })
                    $argText = ' ' + ($parts -join ' ')
                }
                $lines.Add(([string]$st.File) + $argText)
            }
            'ps' {
                $t = [string]$st.Text
                $rows = @($t -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^(try|}\s*catch|catch)\s*\{?$' })
                if ($rows.Count -eq 0) { $rows = @('(пустой сценарий)') }
                $first = $rows[0]
                if ($rows.Count -gt 1) { $lines.Add('PowerShell: ' + $first + ' ... (ещё ' + ($rows.Count - 1) + ' строк)') }
                else { $lines.Add('PowerShell: ' + $first) }
            }
            'fn' { $lines.Add('Встроенная диагностика: ' + [string]$st.Text) }
            default { $lines.Add('(неизвестный тип шага)') }
        }
    }
    return $lines.ToArray()
}

function ConvertTo-DryRunSteps {
    # Превращает обычные шаги действия в один безопасный шаг, который ТОЛЬКО печатает предпросмотр
    # (через Format-StepsPreview) и ничего не меняет в системе. Используется режимом "Пробный прогон".
    param($Steps)
    $preview = @(Format-StepsPreview -Steps $Steps)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("'Пробный прогон: ничего не изменялось. Вот что должно было выполниться:'")
    foreach ($line in $preview) {
        $escaped = $line.Replace("'", "''")
        [void]$sb.AppendLine("'  -> " + $escaped + "'")
    }
    [void]$sb.AppendLine("'Чтобы выполнить по-настоящему, снимите галочку «Пробный прогон» и запустите действие ещё раз.'")
    return @(@{ Type = 'ps'; Text = $sb.ToString() })
}

function ConvertTo-HotfixRows {
    # Разбирает вывод действия 'updates-list' (строки, разделённые табуляцией: KB, описание,
    # дата, кем установлено). Табуляция выбрана специально - в этих полях она практически
    # никогда не встречается, в отличие от "|" или запятой, так что разбор надёжный и простой.
    param([string]$Text)
    $rows = New-Object System.Collections.Generic.List[hashtable]
    foreach ($line in ($Text -split "`r?`n")) {
        if (-not $line.Trim()) { continue }
        $cells = $line -split "`t"
        if ($cells.Count -lt 4) { continue }
        $rows.Add(@{ KB = $cells[0].Trim(); Description = $cells[1].Trim(); InstalledOn = $cells[2].Trim(); InstalledBy = $cells[3].Trim() })
    }
    return $rows.ToArray()
}

function ConvertTo-ReportHtml {
    # Собирает простой самостоятельный HTML-отчёт из результатов диагностики - чтобы сохранить
    # или передать кому-то (например, "акт работ"). Все значения экранируются (HtmlEncode), чтобы
    # текст заголовков/подробностей не мог случайно сломать разметку или выполнить скрипт в браузере.
    param([array]$Checks, [System.Collections.Specialized.OrderedDictionary]$Meta)
    $rows = New-Object System.Text.StringBuilder
    foreach ($c in @($Checks)) {
        $lvl = [string]$c.Level
        switch ($lvl) {
            'ok'   { $color = '#2E7D32'; $icon = [string][char]0x2714 }
            'warn' { $color = '#C55A11'; $icon = [string][char]0x26A0 }
            'bad'  { $color = '#C62828'; $icon = [string][char]0x2716 }
            default { $color = '#6B7488'; $icon = [string][char]0x2139 }
        }
        $title = [System.Net.WebUtility]::HtmlEncode([string]$c.Title)
        $details = [System.Net.WebUtility]::HtmlEncode([string]$c.Details)
        [void]$rows.AppendLine('<tr><td class="t" style="color:' + $color + '">' + $icon + ' ' + $title + '</td><td class="d">' + $details + '</td></tr>')
    }
    $metaRows = New-Object System.Text.StringBuilder
    if ($null -ne $Meta) {
        foreach ($k in $Meta.Keys) {
            $kk = [System.Net.WebUtility]::HtmlEncode([string]$k)
            $vv = [System.Net.WebUtility]::HtmlEncode([string]$Meta[$k])
            [void]$metaRows.AppendLine('<tr><td class="mk">' + $kk + '</td><td>' + $vv + '</td></tr>')
        }
    }
    $rowsText = $rows.ToString()
    $metaText = $metaRows.ToString()
    $html = @"
<!doctype html>
<html lang="ru"><head><meta charset="utf-8">
<title>Отчёт Supernova</title>
<style>
body { font-family: Segoe UI, Arial, sans-serif; background:#F3F5F9; color:#1F2A44; margin:0; padding:24px; }
.card { background:#fff; border:1px solid #DDE3EE; border-radius:8px; padding:18px 22px; max-width:900px; margin:0 auto 16px auto; }
h1 { font-size:20px; margin:0 0 4px 0; }
.sub { color:#6B7488; font-size:13px; margin-bottom:14px; }
table { border-collapse:collapse; width:100%; }
td { padding:7px 10px; border-bottom:1px solid #EEF1F6; vertical-align:top; font-size:13px; }
td.t { white-space:nowrap; font-weight:600; width:1%; }
td.mk { color:#6B7488; width:220px; }
</style></head>
<body>
<div class="card">
<h1>Отчёт Supernova</h1>
<div class="sub">Этот файл можно открыть в любом браузере, сохранить или отправить.</div>
<table>$($metaText)</table>
</div>
<div class="card">
<h1>Результаты диагностики</h1>
<table>$($rowsText)</table>
</div>
</body></html>
"@
    return $html
}
if (Get-Command Mark-Boot -ErrorAction SilentlyContinue) { Mark-Boot '10' }
