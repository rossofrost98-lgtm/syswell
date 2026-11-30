<#
=====================================================================================
  SYSWELL 2.0 beta (файл WinHelper.ps1)
  Исправление ошибок Windows 10/11, диагностика дисков, принтеры, установка
  программ через winget. Интерфейс: WPF (встроен в Windows, ничего ставить не нужно).

  Запуск:  Start.bat  (или Start_as_Admin.bat для полного набора функций)
  Файл сохранён в UTF-8 с BOM - не пересохраняйте его в ANSI, иначе русские буквы испортятся.
=====================================================================================
#>

param([switch]$SelfTest, [switch]$ScheduledCheck, [string]$ExePath = '', [switch]$StartPro, [switch]$RemoteJob, [string]$Opts = 'dpr', [switch]$RemoteView, [switch]$NetAuto, [switch]$Tray, [switch]$Uninstall)


$ErrorActionPreference = 'Continue'

# WPF требует STA-режима потока; при необходимости перезапускаемся.
if (-not $RemoteJob -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    # conhost.exe --headless запускает PowerShell без окна консоли (в Windows 11 иначе висит окно Терминала).
    $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
    if ($ScheduledCheck) { $argLine += ' -ScheduledCheck' }
    if ($StartPro) { $argLine += ' -StartPro' }
    if ($RemoteView) { $argLine += ' -RemoteView' }
    if ($NetAuto) { $argLine += ' -NetAuto' }
    if ($Tray) { $argLine += ' -Tray' }
    if ($Uninstall) { $argLine += ' -Uninstall' }
    if ($ExePath) { $argLine += ' -ExePath "' + $ExePath + '"' }
    Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Data, System.Drawing

# ------------------------------------------------------------------------------------
#  Глобальные значения
# ------------------------------------------------------------------------------------
$script:AppTitle   = 'Syswell'
$script:AppVersion = '2.0.3'
# Адрес файла с описанием последней версии (JSON: {"version":"2.1","url":"https://...","notes":"..."}).
# Пусто, пока у программы нет страницы для скачивания (например, на GitHub).
$script:UpdateUrl  = 'https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json'
# Путь к Syswell.exe, если программа запущена через него (exe передаёт -ExePath).
$script:ExePath    = $ExePath
$script:LogDir     = Join-Path $env:LOCALAPPDATA 'WinHelper\logs'
try { [void](New-Item -ItemType Directory -Force -Path $script:LogDir -ErrorAction Stop) } catch { $script:LogDir = $env:TEMP }
$script:LogFile    = Join-Path $script:LogDir ((Get-Date).ToString('yyyy-MM-dd') + '.log')
$script:IsAdmin    = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$script:OsBuild    = [Environment]::OSVersion.Version.Build
$script:IsWin11    = ($script:OsBuild -ge 22000)
$script:Job        = $null
$script:Timer      = $null

# ------------------------------------------------------------------------------------
#  Настройки программы (%LOCALAPPDATA%\Syswell\settings.json): тема, язык, сеть, Telegram.
#  Пароль хранится зашифрованным средствами Windows (DPAPI): расшифровать его может только этот пользователь на этом ПК.
# ------------------------------------------------------------------------------------
$script:CfgPath = Join-Path $env:LOCALAPPDATA 'Syswell\settings.json'
function Get-Cfg {
    $h = @{}
    try {
        if (Test-Path -LiteralPath $script:CfgPath) {
            $o = [System.IO.File]::ReadAllText($script:CfgPath) | ConvertFrom-Json
            foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value }
        }
    } catch {}
    return $h
}
function Save-Cfg($h) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:CfgPath))
        [System.IO.File]::WriteAllText($script:CfgPath, ($h | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))
    } catch {}
}
function Set-CfgValue([string]$k, $v) { $c = Get-Cfg; $c[$k] = $v; Save-Cfg $c }
function Protect-Secret([string]$t) { if (-not $t) { return '' }; try { return (ConvertTo-SecureString $t -AsPlainText -Force | ConvertFrom-SecureString) } catch { return '' } }
function Send-TgMain([string]$text) {
    $c = Get-Cfg; $tok = Unprotect-Secret ([string]$c['TgToken']); $chat = [string]$c['TgChat']
    if (-not $tok -or -not $chat) { return 'nocfg' }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/sendMessage') -Method Post -Body @{ chat_id = $chat; text = $text } -TimeoutSec 20)
        return 'ok'
    } catch { return $_.Exception.Message }
}
function Unprotect-Secret([string]$t) {
    if (-not $t) { return '' }
    try { $ss = ConvertTo-SecureString $t -ErrorAction Stop; return [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)) } catch {
        # В 2.0 beta секреты по ошибке сохранялись открытым текстом (Protect-Text из ядра затирал шифрование).
        # Такое значение возвращаем как есть, чтобы старые токены и пароли продолжали работать; при следующем
        # сохранении они зашифруются. Строку DPAPI другого пользователя/ПК (длинный hex) не отдаём.
        if ($t -match '^[0-9a-fA-F]{64,}$') { return '' }
        return $t
    }
}

# =====================================================================================
#  ЯДРО (без интерфейса): чистые функции, которые можно тестировать отдельно
#  Зависимости: переменные $script:IsAdmin и $script:ErrorDb/$script:ErrHex/$script:ErrDec
#  (их задаёт вызывающий код или функция Initialize-ErrorIndex).
# =====================================================================================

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

function ConvertFrom-WingetTable([string]$text) {
    $lines = $text -split "`r?`n"
    $sep = -1
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^-{8,}\s*$') { $sep = $i; break } }
    if ($sep -lt 1) { return @() }
    $hdr = $lines[$sep - 1]
    $starts = @([regex]::Matches($hdr, '\S+(?:\s\S+)*') | ForEach-Object { $_.Index })
    if ($starts.Count -lt 3) { return @() }
    $rows = New-Object System.Collections.ArrayList
    for ($i = $sep + 1; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i]
        if ($ln.Trim().Length -eq 0) { continue }
        $cells = @()
        for ($c = 0; $c -lt $starts.Count; $c++) {
            $s = $starts[$c]
            if ($s -ge $ln.Length) { $cells += ''; continue }
            if ($c -lt $starts.Count - 1) {
                $e = $starts[$c + 1]; if ($e -gt $ln.Length) { $e = $ln.Length }
                $cells += $ln.Substring($s, $e - $s).Trim()
            } else { $cells += $ln.Substring($s).Trim() }
        }
        if ($cells[1] -match '^[\w.\-+]+$') { [void]$rows.Add($cells) }
    }
    return $rows.ToArray()
}

function Test-IsStoreId([string]$id) { return ($id -match '^9[A-Z0-9]{11}$') }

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
<title>Отчёт Syswell</title>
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
<h1>Отчёт Syswell</h1>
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

# Иконка программы (PNG 256x256, base64)
$script:IconB64 = 'iVBORw0KGgoAAAANSUhEUgAAAQAAAAEACAYAAABccqhmAAAWfmNhQlgAABZ+anVtYgAAAB5qdW1kYzJwYQARABCAAACqADibcQNjMnBhAAAAFlhqdW1iAAAAR2p1bWRjMm1hABEAEIAAAKoAOJtxA3VybjpjMnBhOmM0ZjI0N2Y4LWEyN2YtNDRlNS1iYThlLWVkZjQ2ODQ5ODY5YQAAAAOTanVtYgAAAClqdW1kYzJhcwARABCAAACqADibcQNjMnBhLmFzc2VydGlvbnMAAAAAuGp1bWIAAABEanVtZGNib3IAEQAQgAAAqgA4m3ETYzJwYS5pbmdyZWRpZW50LnYzAAAAABhjMnNo3ei+LiI8m+5xl2ctYLP6UQAAAGxjYm9yo2lkYzpmb3JtYXRpaW1hZ2UvcG5namluc3RhbmNlSUR4LHhtcDppaWQ6YTBlMjIxZDUtNDE4Zi00Yjk5LTg0MmMtNzUwNjAwMDdjODc3bHJlbGF0aW9uc2hpcGhwYXJlbnRPZgAAAeJqdW1iAAAAQWp1bWRjYm9yABEAEIAAAKoAOJtxE2MycGEuYWN0aW9ucy52MgAAAAAYYzJzaENXBDjQh/CppceU27lCOe0AAAGZY2JvcqJnYWN0aW9uc4KiZmFjdGlvbmtjMnBhLm9wZW5lZGpwYXJhbWV0ZXJzoWtpbmdyZWRpZW50c4GiY3VybHgtc2VsZiNqdW1iZj1jMnBhLmFzc2VydGlvbnMvYzJwYS5pbmdyZWRpZW50LnYzZGhhc2hYIITlRjZeqSFQYWMPlcwfh4VReBBBa85kyCOavdk/7acYpGZhY3Rpb254HWNvbS5hbnRocm9waWMuY2xhdWRlLnByb3ZpZGVkanBhcmFtZXRlcnOheB9jb20uYW50aHJvcGljLm9yaWdpbi1jb25maWRlbmNlZ3Vua25vd25rZGVzY3JpcHRpb254ZkNsYXVkZSBwcm92aWRlZCB0aGlzIGZpbGUgYXQgdGhlIHJlcXVlc3Qgb2YgYSB1c2VyIGFuZCBtYXkgaGF2ZSBjcmVhdGVkIG9yIG1vZGlmaWVkIHRoZSBmaWxlIGNvbnRlbnRzLm1zb2Z0d2FyZUFnZW50oWRuYW1lZkNsYXVkZXJhbGxBY3Rpb25zSW5jbHVkZWT1AAAAyGp1bWIAAABAanVtZGNib3IAEQAQgAAAqgA4m3ETYzJwYS5oYXNoLmRhdGEAAAAAGGMyc2iUpNimcUJFIFL6s5Wxj4SeAAAAgGNib3KlY2FsZ2ZzaGEyNTZjcGFkTQAAAAAAAAAAAAAAAABkaGFzaFgg3j0Ay5J1S7DKQyyMPyVj6f1M2vQewnuxm2zcJBBSpBVkbmFtZW5qdW1iZiBtYW5pZmVzdGpleGNsdXNpb25zgaJlc3RhcnQYIWZsZW5ndGgZFooAAAI+anVtYgAAACdqdW1kYzJjbAARABCAAACqADibcQNjMnBhLmNsYWltLnYyAAAAAg9jYm9ypWNhbGdmc2hhMjU2aXNpZ25hdHVyZXhNc2VsZiNqdW1iZj0vYzJwYS91cm46YzJwYTpjNGYyNDdmOC1hMjdmLTQ0ZTUtYmE4ZS1lZGY0Njg0OTg2OWEvYzJwYS5zaWduYXR1cmVqaW5zdGFuY2VJRHgseG1wOmlpZDo5MTA1YjcyMy01MzA3LTRiZmMtOGY3YS03ODc1MGUyMDcyMDhyY3JlYXRlZF9hc3NlcnRpb25zg6JjdXJseC1zZWxmI2p1bWJmPWMycGEuYXNzZXJ0aW9ucy9jMnBhLmluZ3JlZGllbnQudjNkaGFzaFgghOVGNl6pIVBhYw+VzB+HhVF4EEFrzmTII5q92T/tpxiiY3VybHgqc2VsZiNqdW1iZj1jMnBhLmFzc2VydGlvbnMvYzJwYS5hY3Rpb25zLnYyZGhhc2hYIJViokE1GwHZZAzXsDAQQcAMRdhYEVP+o5r4ofHdc3atomN1cmx4KXNlbGYjanVtYmY9YzJwYS5hc3NlcnRpb25zL2MycGEuaGFzaC5kYXRhZGhhc2hYIJyidjXoPD1zRItfj1WppPavERc28n3bhyCZ4PkIzw9tdGNsYWltX2dlbmVyYXRvcl9pbmZvo2RuYW1lb0FudGhyb3BpYyBGaWxlc2d2ZXJzaW9uZTEuMC4wa3NwZWNWZXJzaW9uZTIuNC4wAAAQOGp1bWIAAAAoanVtZGMyY3MAEQAQgAAAqgA4m3EDYzJwYS5zaWduYXR1cmUAAAAQCGNib3LShFkCEqIBJhghWQIKMIICBjCCAY2gAwIBAgIUQOWgCu7COdC+uIP6BkIFPWdVEwAwCgYIKoZIzj0EAwMwSTEXMBUGA1UEChMOQW50aHJvcGljLCBQQkMxLjAsBgNVBAMTJUFudGhyb3BpYyBDb250ZW50IENyZWRlbnRpYWxzIFJvb3QgQ0EwHhcNMjYwODA3MTg0MzU2WhcNMjgwODA2MTk0MzU2WjBEMRcwFQYDVQQKEw5BbnRocm9waWMsIFBCQzEpMCcGA1UEAxMgQW50aHJvcGljIENsYXVkZSBDb250ZW50IFNpZ25pbmcwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASYegpry1AYBRTVNL1CpTlbROnY3dey+UrsF9C3phYrATN3ZHf93Mo8RQN0KOUuOn19P4oWNFWe5n2/She9N7eTo1gwVjAOBgNVHQ8BAf8EBAMCB4AwFQYDVR0lBA4wDAYKKwYBBAGD6F4CATAMBgNVHRMBAf8EAjAAMB8GA1UdIwQYMBaAFM5R4gSBTmRbI/jjxM+aPpzB11zCMAoGCCqGSM49BAMDA2cAMGQCMDFzHRSeAXrSy1WOzkbhPZ6Km2wGTmZ/2gK18k8BQGXyqz88Rdrz6CTX9flAnYNVxgIwcF9c3fVhqmJKpi+UhasNUMko69cyX6STPfta3Q8EjyzDjzoyrol46FP6VFHhvUcJoWNwYWRZDZ4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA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'

# ------------------------------------------------------------------------------------
#  Данные из документа (справочник ошибок, команды Win+R, каталог winget)
# ------------------------------------------------------------------------------------
$script:ErrorDb = @'
[{"g":"Общие","c":"0x80070005","m":"Доступ запрещён","a":"права администратора (B-1), антивирус, права на файл (C-1)."},{"g":"Общие","c":"0x80070002","m":"Файл не найден","a":"путь/имя, для обновлений: сброс Центра обновлений (раздел 2.3)."},{"g":"Общие","c":"0x80070003","m":"Путь не найден","a":"то же."},{"g":"Общие","c":"0x80070057","m":"Неверный параметр","a":"опечатка в команде (C-4); в обновлениях: сброс Центра обновлений + chkdsk."},{"g":"Общие","c":"0x80004005","m":"«Неопознанная ошибка»","a":"общий код. Смотрите журнал программы, проверьте антивирус, права, место на диске."},{"g":"Общие","c":"0x80004002","m":"«Интерфейс не поддерживается»","a":"сломана регистрация компонента: регистрируйте DLL (regsvr32), переустановите программу, для приложений Windows - перерегистрация AppX (раздел 3.5)."},{"g":"Общие","c":"0x8007007E","m":"Модуль не найден","a":"не хватает DLL: установите Visual C++/.NET (раздел 6.8) или переустановите программу."},{"g":"Общие","c":"0x80070522","m":"Не хватает привилегий","a":"от администратора."},{"g":"Общие","c":"0x80070020","m":"Файл занят","a":"C-6."},{"g":"Общие","c":"0x80070070","m":"Нет места","a":"C-7."},{"g":"Общие","c":"0x8007000D","m":"Данные недопустимы (повреждён скачанный файл или кэш)","a":"сброс кэша обновлений (2.3) или скачать заново."},{"g":"Общие","c":"0x80070570","m":"Файл или каталог повреждён","a":"chkdsk /f, затем DISM + sfc."},{"g":"Общие","c":"0x80070091","m":"Папка не пуста (при удалении)","a":"удалите содержимое, снимите блокировки (C-6)."},{"g":"Общие","c":"0x80070035","m":"Сетевой путь не найден","a":"проверьте имя ПК/IP, ping, DNS, брандмауэр, служба «Сервер»/SMB."},{"g":"Общие","c":"0x800704CF","m":"Сетевое расположение недоступно","a":"сетевой адаптер/DNS/Wi-Fi: ipconfig /all, ping шлюза."},{"g":"Общие","c":"0x800706BA","m":"Сервер RPC недоступен","a":"C-10."},{"g":"Общие","c":"0x800706BE","m":"Сбой удалённого вызова процедуры","a":"перезапуск служб WMI/RPC, sfc /scannow."},{"g":"Диск и ввод-вывод","c":"0x8007045D","m":"Ошибка устройства ввода-вывода (I/O device error)","a":"ЖЕЛЕЗО: плохой кабель/порт, умирающий диск, флешка. Попробуйте другой кабель, порт, ПК. Смотрите SMART (раздел 5.2)."},{"g":"Диск и ввод-вывод","c":"0x80070017","m":"Ошибка в данных (CRC)","a":"плохой сектор или битый файл/архив. Проверьте диск (chkdsk /r на HDD, SMART); если это архив с сайта - скачайте заново."},{"g":"Диск и ввод-вывод","c":"0x80070015","m":"Устройство не готово","a":"нет диска в картридере, диск «засыпает», отошёл кабель."},{"g":"Диск и ввод-вывод","c":"0x80070079","m":"Истёк таймаут семафора","a":"медленный/отваливающийся сетевой диск или USB-устройство."},{"g":"Центр обновления Windows","c":"0x80070422","m":"Служба отключена","a":"sc config wuauserv start= demand, net start wuauserv (также bits, cryptsvc, UsoSvc). Иногда её отключил «оптимизатор» системы."},{"g":"Центр обновления Windows","c":"0x80070426","m":"Служба не запущена","a":"net start <служба> (для времени: net start w32time)."},{"g":"Центр обновления Windows","c":"0x80070490","m":"Элемент не найден","a":"повреждено хранилище компонентов: DISM RestoreHealth, sfc, затем сброс обновлений. Для Microsoft Store: wsreset, перерегистрация AppX."},{"g":"Центр обновления Windows","c":"0x80070643","m":"Фатальная ошибка установки (чаще у .NET, Defender, MSI)","a":"перезагрузка; восстановление .NET (Приложения и возможности -> .NET -> Изменить -> Восстановить); msiexec /unregister + /regserver; журнал установки (см. 6.1, шаг 8)."},{"g":"Центр обновления Windows","c":"0x80070BC2","m":"Установка успешна, нужна перезагрузка","a":"просто перезагрузитесь."},{"g":"Центр обновления Windows","c":"0x800705B4","m":"Тайм-аут","a":"время/дата (w32tm /resync), DNS, прокси, сброс обновлений (2.3)."},{"g":"Центр обновления Windows","c":"0x80072EE2","m":"Тайм-аут Интернета","a":"сеть/DNS/прокси/антивирус или брандмауэр блокирует."},{"g":"Центр обновления Windows","c":"0x80072EE7","m":"Не удалось разрешить имя (DNS)","a":"ipconfig /flushdns, смените DNS на 8.8.8.8/1.1.1.1."},{"g":"Центр обновления Windows","c":"0x80072EFD","m":"Нет соединения / соединение разорвано","a":"брандмауэр, прокси, VPN, антивирус; netsh winhttp reset proxy."},{"g":"Центр обновления Windows","c":"0x80072EFE","m":"Нет соединения / соединение разорвано","a":"брандмауэр, прокси, VPN, антивирус; netsh winhttp reset proxy."},{"g":"Центр обновления Windows","c":"0x80072F8F","m":"Ошибка проверки сертификата/времени","a":"СРАЗУ проверьте дату и время (w32tm /resync)."},{"g":"Центр обновления Windows","c":"0x8024402C","m":"Не удалось разрешить имя сервера обновлений","a":"DNS, прокси, настройки WSUS в GPO."},{"g":"Центр обновления Windows","c":"0x80240FFF","m":"Неожиданная ошибка обновления","a":"перезагрузка, сброс Центра обновления (2.3)."},{"g":"Центр обновления Windows","c":"0x80073712","m":"Повреждено хранилище компонентов (нужный файл потерян)","a":"DISM RestoreHealth + sfc, затем сброс обновлений."},{"g":"Центр обновления Windows","c":"0x80073701","m":"Не найден нужный компонент (то же семейство)","a":"то же самое."},{"g":"Центр обновления Windows","c":"0x800F0831","m":"Нет предыдущего пакета/манифеста","a":"DISM RestoreHealth; установите предыдущие накопительные обновления вручную из каталога Microsoft Update Catalog; крайний вариант - обновление «поверх»."},{"g":"Центр обновления Windows","c":"0x800F0922","m":"Не удалось подключиться/мало места в системном разделе","a":"отключите VPN; освободите место на C:; если ошибка при установке .NET или обновления: проверьте раздел восстановления/EFI (мало места)."},{"g":"Центр обновления Windows","c":"0xC1900101","m":"Ошибка драйвера при обновлении Windows (с хвостом вида -0x20017, -0x30018, -0x4000D)","a":"отключите всё лишнее (флешки, принтеры, док-станции), обновите драйверы (видео, чипсет, диски, Wi-Fi), удалите сторонний антивирус на время обновления, освободите место, проверьте диск (chkdsk, SMART)."},{"g":"DISM / восстановление хранилища компонентов","c":"0x800F081F","m":"Источник восстановления не найден (CBS_E_SOURCE_MISSING)","a":"укажите источник: install.wim/esd из ISO ТОЙ ЖЕ версии и сборки Windows (раздел 2.1, /Source и /LimitAccess)."},{"g":"DISM / восстановление хранилища компонентов","c":"0x800F0906","m":"Не удалось скачать исходные файлы","a":"проверьте Интернет, прокси; в домене - политика GPO «Задать параметры установки дополнительных компонентов и восстановления компонентов» (Computer Configuration -> Administrative Templates -> System): включить и поставить галку «Скачивать содержимое для восстановления напрямую из Центра обновления Windows»; либо используйте /Source."},{"g":"DISM / восстановление хранилища компонентов","c":"0x800F0907","m":"Групповая политика запрещает скачивание","a":"то же самое, что и выше."},{"g":"DISM / восстановление хранилища компонентов","c":"0x800F0950","m":"Не устанавливается компонент (часто .NET 3.5): в домене/WSUS блокируется скачивание","a":"используйте /Source:D:\\sources\\sxs /LimitAccess с ISO Windows, либо исправьте GPO (см. выше)."},{"g":"DISM / восстановление хранилища компонентов","c":"0x800F0954","m":"Не устанавливается компонент (часто .NET 3.5): в домене/WSUS блокируется скачивание","a":"используйте /Source:D:\\sources\\sxs /LimitAccess с ISO Windows, либо исправьте GPO (см. выше)."},{"g":"DISM / восстановление хранилища компонентов","c":"Error 87","m":"Неверная команда DISM","a":"пропущен пробел, опечатка, нет прав. Проверьте синтаксис."},{"g":"DISM / восстановление хранилища компонентов","c":"Error 50","m":"Операция не поддерживается (бывает в WinPE/на офлайн-образе без нужных компонентов)","a":"выполняйте в полноценной Windows или с правильным путём /Image."},{"g":"DISM / восстановление хранилища компонентов","c":"Error 1726","m":"Сбой удалённого вызова","a":"перезагрузка, проверка WMI (2.5), sfc."},{"g":"Установка программ","c":"MSI 1603","m":"Фатальная ошибка при установке","a":"универсальная ошибка. Причины: остатки старой версии, антивирус, нет"},{"g":"Установка программ","c":"MSI 1618","m":"Уже идёт другая установка","a":"подождите; Диспетчер задач -> завершите лишний msiexec.exe; перезагрузка."},{"g":"Установка программ","c":"MSI 1619","m":"Не удаётся открыть пакет","a":"файл скачан не до конца или повреждён; перекачайте, проверьте хэш."},{"g":"Установка программ","c":"MSI 1625","m":"Установка запрещена политикой системы","a":"политика (GPO/SRP) блокирует; нужен администратор домена."},{"g":"Установка программ","c":"MSI 1638","m":"Другая версия уже установлена","a":"удалите старую версию (Приложения и возможности) или используйте обновление."},{"g":"Установка программ","c":"MSI 1639","m":"Неверная командная строка","a":"опечатка в параметрах msiexec, кавычки."},{"g":"Установка программ","c":"MSI 1719","m":"Служба установщика Windows недоступна","a":"msiexec /unregister, msiexec /regserver, net start msiserver. (двойной щелчок иногда не получает прав на временные папки)."},{"g":"Установка программ","c":"MSI 3010","m":"Успех, требуется перезагрузка","a":"перезагрузитесь."},{"g":"Установка программ","c":"MSI 1641","m":"Успех, перезагрузка уже запущена.","a":"Ничего делать не нужно: установка завершена, система сама перезагружается."},{"g":"Принтеры","c":"0x0000011b","m":"«Windows cannot connect to the printer. Operation failed with error 0x0000011b»","a":"появилась после обновлений безопасности (с сентября 2021, KB5005565 и аналогичные), которые повысили уровень проверки подлинности RPC для печати -> ЧТО ДЕЛАТЬ: на компьютере-ХОСТЕ (где принтер общий) выполните от админа: reg add \"HKLM\\SYSTEM\\CurrentControlSet\\Control\\Print\" /v RpcAuthnLevelPrivacyEnabled /t REG_DWORD /d 0 /f и перезапустите службу печати: net stop spooler && net start spooler. ВНИМАНИЕ: это отключает защиту от уязвимости CVE-2021-1678 (подмена спулера); используйте как временную меру в доверенной сети. Правильнее - использовать подключение по IP-порту (локальный драйвер) вместо подключения к общему принтеру."},{"g":"Принтеры","c":"0x00000709","m":"«Operation could not be completed (error 0x00000709). Double check the printer name and make sure that the printer is connected to the network»","a":"код 1801 = «неверное имя принтера». Бывает при подключении общего принтера (особенно после обновлений) и при установке принтера по умолчанию -> ЧТО ДЕЛАТЬ: проверьте точное имя принтера и сервера (\\\\сервер\\имя); подключитесь по IP; для проблем с «принтер по умолчанию» выполните reg add \"HKCU\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Windows\" /v LegacyDefaultPrinterMode /t REG_DWORD /d 1 /f и назначьте принтер по умолчанию вручную; если ошибка появилась после обновления - проверьте на хосте и клиенте последние обновления, установите актуальные накопительные, затем перезапустите службу печати."},{"g":"Принтеры","c":"0x00000bcb","m":"«Windows cannot connect to the printer» (код 3019 = «нужно загрузить драйвер принтера»)","a":"клиент не может автоматически скачать драйвер с сервера: после обновлений безопасности (KB5005652) обычным пользователям запрещена установка драйверов при подключении к общему принтеру (Point and Print) -> ЧТО ДЕЛАТЬ: установите драйвер на клиенте заранее ВЫ (от администратора): pnputil /add-driver \"<папка>\\*.inf\" /subdirs /install, затем подключите принтер. Не рекомендуется «лечить» отключением защиты (параметр RestrictDriverInstallationToAdministrators в политике Point and Print): это снижает безопасность (уязвимость PrintNightmare)."},{"g":"Принтеры","c":"0x0000052e","m":"Ошибка входа: неизвестное имя или неверный пароль (1326)","a":"добавьте правильные учётные данные в «Диспетчер учётных данных» (control /name Microsoft.CredentialManager), проверьте, что пользователь существует на сервере печати."},{"g":"Принтеры","c":"0x00000040","m":"«Указанное сетевое имя больше не доступно» (64)","a":"обрыв связи с сервером: сеть, имя сервера, SMB, брандмауэр; повторите подключение."},{"g":"Принтеры","c":"0x00000771","m":"«Указанный принтер был удалён» (1905)","a":"очередь повреждена или принтер удалён на сервере: удалите принтер на клиенте и добавьте заново."},{"g":"Принтеры","c":"0x000006ba","m":"«Сервер RPC недоступен» (1722)","a":"служба печати/RPC не работает на сервере или заблокирована брандмауэром: Get-Service Spooler, правила «Общий доступ к файлам и принтерам», ping/Test-NetConnection -Port 445."},{"g":"Принтеры","c":"0x00000005","m":"Отказано в доступе","a":"нет прав на сервере печати/в драйвере; от администратора, проверьте права на принтер и политику Point and Print."},{"g":"Принтеры","c":"0x00000002","m":"«Не найден файл»","a":"отсутствуют файлы драйвера: удалите драйвер и пакет (printui /s /t2) и установите заново."},{"g":"Принтеры","c":"0x00000057","m":"«Параметр задан неверно» (87)","a":"неверный параметр/устаревший драйвер: установите другой драйвер той же модели."},{"g":"Принтеры","c":"0x0000007c","m":"«Уровень системного вызова указан неверно» (124)","a":"часто встречается при несовместимости архитектур/версий драйверов (например, драйвер 32-битный на сервере, 64-битный на клиенте): установите драйвер подходящей версии."},{"g":"Принтеры","c":"0x0000007e","m":"«Не найден указанный модуль» (126)","a":"не удаётся загрузить DLL драйвера или монитора порта: переустановите драйвер, проверьте стороннее ПО печати (мониторы портов)."},{"g":"Принтеры","c":"0x000003eb","m":"«Операция не может быть завершена» (1003)","a":"типичное лечение: остановить службу печати, очистить PRINTERS, удалить драйвер и пакет драйвера, перезапустить службу и установить принтер заново."},{"g":"Принтеры","c":"PrintService 808","m":"«failed to load a plug-in module»","a":"см. P-6 (код 0x7e / поврежденная DLL драйвера/монитора)."},{"g":"BSOD и загрузка","c":"CRITICAL_PROCESS_DIED (0xEF)","m":"Упал важный системный процесс","a":"повреждённые системные файлы/драйвер/диск: sfc + DISM + проверка диска + откат драйвера."},{"g":"BSOD и загрузка","c":"INACCESSIBLE_BOOT_DEVICE (0x7B)","m":"Windows не видит системный диск при загрузке","a":"сменён режим SATA (IDE/AHCI/RAID) (раздел 5.8), нет драйвера контроллера, повреждена ФС, мёртвый диск/кабель."},{"g":"BSOD и загрузка","c":"UNMOUNTABLE_BOOT_VOLUME (0xED)","m":"Не удаётся смонтировать загрузочный том","a":"chkdsk /f из среды восстановления."},{"g":"BSOD и загрузка","c":"NTFS_FILE_SYSTEM (0x24)","m":"Проблемы NTFS","a":"chkdsk /f, SMART, кабель."},{"g":"BSOD и загрузка","c":"KERNEL_DATA_INPAGE_ERROR (0x7A)","m":"Не удалось прочитать данные с диска в память","a":"диск/кабель/контроллер или ОЗУ."},{"g":"BSOD и загрузка","c":"MEMORY_MANAGEMENT (0x1A)","m":"Ошибки памяти","a":"проверка ОЗУ, снять разгон/XMP, драйверы."},{"g":"BSOD и загрузка","c":"PAGE_FAULT_IN_NONPAGED_AREA (0x50)","m":"Обращение к недопустимой памяти","a":"драйвер, антивирус, ОЗУ, диск."},{"g":"BSOD и загрузка","c":"IRQL_NOT_LESS_OR_EQUAL (0xA) / DRIVER_IRQL_NOT_LESS_OR_EQUAL (0xD1)","m":"Драйвер обратился к памяти не вовремя","a":"имя сбойного .sys укажет драйвер: обновить/откатить. Драйвер обратился к памяти не вовремя -> имя сбойного .sys укажет драйвер: обновить/откатить."},{"g":"BSOD и загрузка","c":"SYSTEM_SERVICE_EXCEPTION (0x3B)","m":"Исключение системной службы","a":"драйвер/графика/антивирус; обновить драйверы."},{"g":"BSOD и загрузка","c":"WHEA_UNCORRECTABLE_ERROR (0x124)","m":"Аппаратная ошибка (CPU, память, шина, питание)","a":"перегрев, разгон, питание, БП, CPU/RAM."},{"g":"BSOD и загрузка","c":"DPC_WATCHDOG_VIOLATION (0x133)","m":"Драйвер завис","a":"обновить прошивку SSD, драйверы чипсета/SATA/NVMe, отключить агрессивное энергосбережение."},{"g":"BSOD и загрузка","c":"CLOCK_WATCHDOG_TIMEOUT (0x101)","m":"Ядро CPU не отвечает","a":"разгон, перегрев, BIOS, питание."},{"g":"BSOD и загрузка","c":"VIDEO_TDR_FAILURE (0x116)","m":"Видеодрайвер не отвечает","a":"обновить/откатить драйвер видеокарты, температура, блок питания, разгон."},{"g":"BSOD и загрузка","c":"BAD_POOL_HEADER (0x19)","m":"Повреждена память драйвера","a":"драйвер/ОЗУ."},{"g":"BSOD и загрузка","c":"BAD_SYSTEM_CONFIG_INFO (0x74)","m":"Повреждён реестр","a":"восстановление из RegBack/точки восстановления."},{"g":"BSOD и загрузка","c":"0xc000000e","m":"«Не найдено устройство/boot device inaccessible»","a":"BCD/диск: проверьте BIOS (виден ли диск), bcdboot, кабель."},{"g":"BSOD и загрузка","c":"0xc000000f","m":"«Не удалось прочитать данные конфигурации загрузки»","a":"повреждён BCD: bcdboot (раздел 2.4)."},{"g":"BSOD и загрузка","c":"0xc0000098","m":"«Нет допустимой записи операционной системы в BCD»","a":"пересоздайте BCD: bcdboot."},{"g":"BSOD и загрузка","c":"0xc0000225","m":"«Не найдено устройство/загрузочный файл»","a":"повреждён загрузчик: bcdboot; проверьте BIOS-режим."},{"g":"BSOD и загрузка","c":"0xc0000185","m":"«Конфигурация загрузки повреждена/устройство недоступно»","a":"BCD, кабель, диск."},{"g":"BSOD и загрузка","c":"0xc0000001","m":"«Требуемое устройство не подключено»","a":"диск/кабель/ФС."},{"g":"BSOD и загрузка","c":"0xc000021a","m":"Критический процесс (Winlogon/Csrss) завершился","a":"повреждены системные файлы: sfc /offline, откат обновления."},{"g":"BSOD и загрузка","c":"0xc0000034","m":"«Не найден файл BCD»","a":"bcdboot."},{"g":"Диспетчер устройств","c":"Код 1","m":"Устройство неправильно настроено","a":"переустановить драйвер."},{"g":"Диспетчер устройств","c":"Код 10","m":"Запуск устройства невозможен","a":"обновить/переустановить драйвер, проверить кабель/порт, обновить BIOS/прошивку."},{"g":"Диспетчер устройств","c":"Код 12","m":"Недостаточно ресурсов (конфликт IRQ/памяти)","a":"отключить неиспользуемые устройства, сброс BIOS."},{"g":"Диспетчер устройств","c":"Код 14","m":"Нужна перезагрузка","a":"перезагрузитесь."},{"g":"Диспетчер устройств","c":"Код 18","m":"Переустановите драйвер","a":"удалить устройство и драйвер, установить заново."},{"g":"Диспетчер устройств","c":"Код 19","m":"Реестр повреждён (конфигурация)","a":"удалить и переустановить драйвер; для USB - переустановить контроллеры."},{"g":"Диспетчер устройств","c":"Код 21","m":"Windows удаляет устройство","a":"подождите/перезагрузка."},{"g":"Диспетчер устройств","c":"Код 22","m":"Устройство отключено","a":"включить в Диспетчере устройств (ПКМ -> «Включить устройство»)."},{"g":"Диспетчер устройств","c":"Код 24","m":"Устройство отсутствует/работает неправильно","a":"проверка подключения, драйвер."},{"g":"Диспетчер устройств","c":"Код 28","m":"Драйверы для устройства не установлены","a":"установить драйвер с сайта производителя."},{"g":"Диспетчер устройств","c":"Код 31","m":"Устройство работает неправильно","a":"переустановить драйвер, обновить Windows."},{"g":"Диспетчер устройств","c":"Код 32","m":"Драйвер отключён","a":"включить службу драйвера (реестр: Services\\<имя>, Start != 4)."},{"g":"Диспетчер устройств","c":"Код 33","m":"Windows не может определить ресурсы","a":"BIOS/драйвер."},{"g":"Диспетчер устройств","c":"Код 34","m":"Windows не может определить настройки","a":"настроить вручную / драйвер."},{"g":"Диспетчер устройств","c":"Код 35","m":"Прошивка/BIOS не предоставляет таблицу","a":"обновить BIOS."},{"g":"Диспетчер устройств","c":"Код 36","m":"Устройство запрашивает прерывание PCI","a":"BIOS/слот."},{"g":"Диспетчер устройств","c":"Код 37","m":"Драйвер вернул ошибку при инициализации","a":"переустановить/обновить драйвер."},{"g":"Диспетчер устройств","c":"Код 38","m":"Предыдущий экземпляр драйвера ещё в памяти","a":"перезагрузка."},{"g":"Диспетчер устройств","c":"Код 39","m":"Драйвер повреждён или отсутствует","a":"переустановить; sfc /scannow."},{"g":"Диспетчер устройств","c":"Код 40","m":"Драйвер повреждён в реестре","a":"удалить устройство, переустановить драйвер."},{"g":"Диспетчер устройств","c":"Код 41","m":"Драйвер загружен, но устройство не найдено","a":"устройство не подключено/неисправно; драйвер от другой модели."},{"g":"Диспетчер устройств","c":"Код 42","m":"Устройство с таким именем уже есть","a":"перезагрузка."},{"g":"Диспетчер устройств","c":"Код 43","m":"Windows остановила устройство - оно сообщило о проблемах","a":"чаще всего: GPU/USB-устройство неисправно, плохой"},{"g":"Диспетчер устройств","c":"Код 44","m":"Приложение/служба остановила устройство","a":"перезагрузка."},{"g":"Диспетчер устройств","c":"Код 45","m":"Устройство не подключено","a":"подключить."},{"g":"Диспетчер устройств","c":"Код 47","m":"Устройство подготовлено к извлечению","a":"отсоединить и подсоединить снова."},{"g":"Диспетчер устройств","c":"Код 48","m":"Драйвер заблокирован из-за проблем совместимости","a":"обновить драйвер до версии, поддерживающей вашу Windows."},{"g":"Диспетчер устройств","c":"Код 49","m":"Превышен лимит размера реестра","a":"редкий случай, очистка устройств-«призраков»."},{"g":"Диспетчер устройств","c":"Код 52","m":"Windows не может проверить цифровую подпись драйвера","a":"установить подписанный драйвер; проверить Secure Boot,"},{"g":"Диспетчер устройств","c":"Код 54","m":"Устройство выполняет сброс (прошивка)","a":"подождать/перезагрузка."},{"g":"Системные файлы (SFC)","c":"Windows Resource Protection did not find any integrity violations","m":"Защита ресурсов Windows не обнаружила нарушений целостности: системные файлы в порядке.","a":"Ничего делать не нужно."},{"g":"Системные файлы (SFC)","c":"Windows Resource Protection found corrupt files and successfully repaired them","m":"Повреждённые файлы найдены и восстановлены.","a":"Перезагрузите ПК."},{"g":"Системные файлы (SFC)","c":"Windows Resource Protection found corrupt files but was unable to fix some of them","m":"Часть повреждений исправить не удалось.","a":"Запустите «Полное восстановление (DISM + SFC)», затем снова SFC; если не помогло - SFC в безопасном режиме или обновление Windows «поверх»."},{"g":"Системные файлы (SFC)","c":"Windows Resource Protection could not perform the requested operation","m":"Проверка не началась.","a":"Запустите от администратора и/или в безопасном режиме; проверьте службу TrustedInstaller; выполните chkdsk."},{"g":"Системные файлы (SFC)","c":"There is a system repair pending which requires reboot to complete","m":"Ожидается перезагрузка для завершения ремонта.","a":"Перезагрузите ПК и повторите."},{"g":"Сеть","c":"Request timed out","m":"Узел не ответил на ping.","a":"Узел выключен, нет маршрута или ping запрещён (это не всегда ошибка). Проверьте другой адрес, например 8.8.8.8."},{"g":"Сеть","c":"Destination host unreachable","m":"Нет маршрута к узлу.","a":"Проверьте кабель/Wi-Fi, IP, маску и шлюз (ipconfig /all)."},{"g":"Сеть","c":"Ping request could not find host","m":"Имя не превращается в адрес: проблема DNS.","a":"Проверьте ping 8.8.8.8; если он идёт - смените DNS (действие «Задать публичный DNS»)."},{"g":"Сеть","c":"IP-адрес 169.254.x.x","m":"ПК не получил адрес от роутера (DHCP не отвечает).","a":"Перезагрузите роутер, проверьте кабель, ipconfig /release и /renew, перезапустите адаптер."},{"g":"robocopy","c":"Код завершения 0-7","m":"Это НЕ ошибки: 0 - нечего копировать, 1 - скопировано, 2 - есть лишние файлы, 4 - несовпадения.","a":"Только коды 8 и выше означают ошибки копирования."},{"g":"robocopy","c":"Код завершения 8 и больше","m":"Часть файлов не скопирована.","a":"Смотрите журнал: ERROR 5 - нет прав, ERROR 32 - файл занят, ERROR 112 - нет места."},{"g":"chkdsk","c":"The type of the file system is RAW","m":"Windows не распознаёт файловую систему диска.","a":"НЕ форматируйте, если данные нужны: проверьте кабель, SMART, используйте утилиты восстановления (TestDisk и др.)."},{"g":"winget","c":"Failed in attempting to update the source: winget","m":"Не удалось обновить источник пакетов.","a":"Проверьте интернет, время и прокси; выполните «Исправить winget» (сброс источников)."},{"g":"winget","c":"No package found matching input criteria","m":"Пакет с таким ID/именем не найден.","a":"Выполните поиск (winget search), возьмите точный ID; обновите источники."},{"g":"winget","c":"Installer hash does not match","m":"Хэш скачанного файла не совпал с каталогом.","a":"Подождите обновления каталога или скачайте программу с сайта разработчика; не отключайте проверку хэша без необходимости."},{"g":"winget","c":"0x8A15000F","m":"Данные, нужные источнику, отсутствуют (SOURCE_DATA_MISSING).","a":"Сбросьте и обновите источники: winget source reset --force (от админа), затем winget source update; проверьте интернет, время, прокси."},{"g":"winget","c":"0x8A150010","m":"Ни один установщик пакета не подходит для этой системы (NO_APPLICABLE_INSTALLER).","a":"Пакет не для вашей архитектуры или версии Windows. Проверьте winget show --id <ID>, попробуйте --architecture x64 или другой пакет."},{"g":"winget","c":"0x8A150011","m":"Хэш скачанного установщика не совпал с манифестом (INSTALLER_HASH_MISMATCH).","a":"Файл на сервере изменился или повреждён при скачивании: подождите обновления каталога или скачайте программу с сайта разработчика; проверку хэша не отключайте без необходимости."},{"g":"winget","c":"0x8A150014","m":"Пакеты не найдены (NO_APPLICATIONS_FOUND).","a":"Проверьте запрос и ID: winget search <название>; обновите источники."},{"g":"winget","c":"0x8A15001C","m":"Приложение Microsoft Store заблокировано политикой (MSSTORE_APP_BLOCKED_BY_POLICY).","a":"Политика организации блокирует Store: обратитесь к администратору или используйте источник winget."},{"g":"winget","c":"0x8A15001E","m":"Не удалось установить приложение Microsoft Store (MSSTORE_INSTALL_FAILED).","a":"Проверьте вход в Microsoft Store, сбросьте кэш (wsreset), повторите; либо ставьте через источник winget."},{"g":"winget","c":"0x8A15002A","m":"Манифест пакета недействителен (INVALID_MANIFEST).","a":"Проблема в описании пакета в каталоге: подождите исправления или установите программу с сайта разработчика."},{"g":"winget","c":"0x8A15002B","m":"Подходящее обновление не найдено (UPDATE_NOT_APPLICABLE).","a":"Это не ошибка: установлена последняя версия (или версия закреплена командой pin)."},{"g":"winget","c":"0x8A15002C","m":"winget upgrade --all завершился с ошибками (UPDATE_ALL_HAS_FAILURE).","a":"Часть программ не обновилась: смотрите журнал по каждому пакету, обновите проблемные по одному."},{"g":"winget","c":"0x8A15002D","m":"Установщик не прошёл проверку безопасности (INSTALLER_SECURITY_CHECK_FAILED).","a":"Не запускайте этот установщик: получите программу с официального сайта и сверьте хэш."},{"g":"winget","c":"0x8A15004F","m":"Версия для обновления не новее установленной (UPGRADE_VERSION_NOT_NEWER).","a":"Не ошибка: обновлять нечего."},{"g":"winget","c":"0x8A15008E","m":"Доступное обновление использует другую технологию установки (UPDATE_INSTALL_TECHNOLOGY_MISMATCH).","a":"Удалите старую версию и установите заново, либо обновите программу её собственным обновлятором."},{"g":"winget","c":"0x8A150101","m":"Приложение сейчас запущено (INSTALL_PACKAGE_IN_USE).","a":"Закройте программу и повторите установку или обновление."},{"g":"Универсальные ошибки","c":"«Access is denied» / «Отказано в доступе» / Error 5 / 0x80070005","m":"Windows не разрешает операцию: нет прав администратора, объект защищён или занят.","a":"Откройте консоль от администратора; закройте программу, использующую файл; возьмите файл во владение (takeown /f \"<путь>\" /a и icacls \"<путь>\" /grant *S-1-5-32-544:F); для защищённых системных ключей - безопасный режим или PsExec -s; в домене - обратитесь к администратору."},{"g":"Универсальные ошибки","c":"«is not recognized as an internal or external command» / «не является внутренней или внешней командой»","m":"Консоль не знает такую команду.","a":"Проверьте опечатку; установите программу и перезапустите консоль (PATH обновляется только в новой консоли); запустите по полному пути в кавычках. wmic удалён из Windows 11 24H2+, а gpedit.msc нет в Home. В PowerShell для файлов из текущей папки пишите .\\xxx.exe."},{"g":"Универсальные ошибки","c":"«The requested operation requires elevation» / Error 740 / «требуется повышение»","m":"Нужна консоль с правами администратора.","a":"Запустите CMD или PowerShell от имени администратора (Пуск, поиск, Ctrl+Shift+Enter)."},{"g":"Универсальные ошибки","c":"«The parameter is incorrect» / «Параметр задан неверно» / Error 87 / 0x80070057","m":"В команде есть ошибка.","a":"Проверьте пробелы и дефисы (длинное тире из Word ломает ключи), кавычки, для sc - пробел после «=» (start= demand); справка: команда /? или Get-Help."},{"g":"Универсальные ошибки","c":"«The system cannot find the file specified» / Error 2 / 0x80070002 / «path specified» / Error 3 / 0x80070003","m":"Файла или пути нет там, где указано.","a":"Проверьте путь и кавычки вокруг путей с пробелами, букву диска (в среде восстановления буквы другие), создайте папку заранее."},{"g":"Универсальные ошибки","c":"«used by another process» / Error 32 / 0x80070020","m":"Файл занят другой программой.","a":"Закройте программу (найдите её в Process Explorer: Ctrl+F по имени файла), перезагрузитесь или удалите файл в безопасном режиме; проверьте, не держит ли его антивирус."},{"g":"Универсальные ошибки","c":"«There is not enough space on the disk» / Error 112 / 0x80070070","m":"Нет места на диске.","a":"Освободите место (очистка диска, DISM /StartComponentCleanup, WizTree); для обновлений Windows нужно 20+ ГБ свободного места."},{"g":"Универсальные ошибки","c":"«Running scripts is disabled on this system» (PSSecurityException)","m":"PowerShell запрещает запуск файлов .ps1.","a":"Set-ExecutionPolicy RemoteSigned -Scope CurrentUser; если политика задана через GPO (MachinePolicy/UserPolicy в Get-ExecutionPolicy -List) - нужен администратор домена; разово: powershell -ExecutionPolicy Bypass -File \"скрипт.ps1\"."},{"g":"Универсальные ошибки","c":"«The filename, directory name, or volume label syntax is incorrect»","m":"В пути недопустимый символ или сломанные кавычки.","a":"Перепечатайте кавычки, уберите лишние символы; путь, заканчивающийся на \\ перед закрывающей кавычкой (\"D:\\\"), экранирует кавычку - пишите \"D:\\\\\" или D:\\. ."},{"g":"Универсальные ошибки","c":"«The RPC server is unavailable» / Error 1722 / 0x800706BA","m":"Не работает RPC/WMI либо нет связи с удалённым ПК.","a":"Проверьте службы RpcSs и Winmgmt, затем winmgmt /verifyrepository; для удалённых ПК - имя и DNS, брандмауэр (WMI, удалённое управление службами), службы на той стороне."},{"g":"Универсальные ошибки","c":"«A required privilege is not held by the client» / Error 1314","m":"Нужны права администратора (reg load, shutdown /o).","a":"Запустите консоль от имени администратора."},{"g":"Универсальные ошибки","c":"«the file contains a virus or potentially unwanted software» / 0x800700E1","m":"Защитник Windows заблокировал файл.","a":"Проверьте источник и контрольную сумму (certutil -hashfile); скачивайте только с официального сайта; журнал: Get-MpThreatDetection; исключения добавляйте только осознанно."},{"g":"Службы","c":"Error 1058","m":"Служба отключена или нет связанных с ней устройств.","a":"sc config <служба> start= demand, затем net start <служба> (или действие «Включить отключённые важные службы»)."},{"g":"Службы","c":"Error 1060","m":"Такой службы нет (опечатка в имени).","a":"Имена смотрите командой sc query state= all; нужно «Имя службы», а не отображаемое."},{"g":"Службы","c":"Error 1068","m":"Не запустилась зависимая служба.","a":"sc qc <служба> (строка DEPENDENCIES), запустите зависимости по очереди."},{"g":"Службы","c":"Error 1053","m":"Служба не ответила на запуск вовремя.","a":"Перезагрузка, затем sfc /scannow: возможно, повреждён файл службы."},{"g":"Службы","c":"Error 1056","m":"Служба уже запущена.","a":"Это не ошибка, ничего делать не нужно."},{"g":"Общие","c":"Error 740","m":"Операция требует повышения прав.","a":"Запустите консоль от имени администратора."},{"g":"Общие","c":"Error 1314","m":"Требуемая привилегия не предоставлена клиенту.","a":"Запустите консоль от имени администратора."},{"g":"Общие","c":"Error 32","m":"Файл занят другим процессом.","a":"Закройте программу, держащую файл, или перезагрузитесь."},{"g":"Общие","c":"Error 112","m":"Недостаточно места на диске.","a":"Освободите место на диске."},{"g":"Общие","c":"Error 1722","m":"Сервер RPC недоступен.","a":"Проверьте службы RpcSs и Winmgmt, брандмауэр, имя и DNS удалённого ПК."},{"g":"BSOD и загрузка","c":"«Reboot and Select proper Boot device or Insert Boot Media in selected Boot device and press a key»","m":"BIOS/UEFI не нашёл загрузочный диск или раздел.","a":"Проверьте порядок загрузки и режим UEFI/Legacy (GPT - UEFI, MBR - Legacy), виден ли диск в BIOS (если нет - диск или кабель), затем bootrec/bcdboot из среды восстановления."},{"g":"BSOD и загрузка","c":"«Operating System not found» / «No bootable device»","m":"Загрузчик или загрузочный диск не найден.","a":"То же, что выше: порядок загрузки, режим UEFI/Legacy, виден ли диск, затем bcdboot."},{"g":"BSOD и загрузка","c":"«A disk read error occurred. Press Ctrl+Alt+Del to restart»","m":"При загрузке не удалось прочитать диск.","a":"Проверьте диск и кабель (SMART), затем bootrec /fixmbr (для MBR) или bcdboot."},{"g":"BSOD и загрузка","c":"«Your PC/Device needs to be repaired»","m":"Экран восстановления: Windows не смогла загрузиться (код вида 0xc000...).","a":"Нажмите Enter/F1, «Устранение неполадок», «Командная строка», затем bcdboot и chkdsk; см. сценарий «Не загружается Windows» в документе."}]
'@ | ConvertFrom-Json

$script:WinRDb = @'
[{"g":"Консоли управления (.msc)","c":"devmgmt.msc","d":"Диспетчер устройств: драйверы, устройства с ошибками, очереди печати"},{"g":"Консоли управления (.msc)","c":"diskmgmt.msc","d":"Управление дисками: разделы, инициализация, буквы дисков"},{"g":"Консоли управления (.msc)","c":"services.msc","d":"Службы (в том числе «Диспетчер печати»)"},{"g":"Консоли управления (.msc)","c":"eventvwr.msc","d":"Просмотр событий: журналы System, Application, PrintService и др."},{"g":"Консоли управления (.msc)","c":"compmgmt.msc","d":"Управление компьютером: диски, службы, пользователи, события в одном окне"},{"g":"Консоли управления (.msc)","c":"taskschd.msc","d":"Планировщик заданий"},{"g":"Консоли управления (.msc)","c":"perfmon.msc","d":"Системный монитор: счётчики производительности, отчёты"},{"g":"Консоли управления (.msc)","c":"fsmgmt.msc","d":"Общие папки: кто подключён к ПК, открытые файлы, сеансы"},{"g":"Консоли управления (.msc)","c":"wmimgmt.msc","d":"Управление WMI (проверка и настройка инструментария)"},{"g":"Консоли управления (.msc)","c":"comexp.msc","d":"Службы компонентов (COM+, DCOM) - используется для ошибок DCOM/приложений"},{"g":"Консоли управления (.msc)","c":"certlm.msc","d":"Сертификаты компьютера (корневые, личные)"},{"g":"Консоли управления (.msc)","c":"certmgr.msc","d":"Сертификаты текущего пользователя"},{"g":"Консоли управления (.msc)","c":"tpm.msc","d":"Управление доверенным платформенным модулем (TPM)"},{"g":"Консоли управления (.msc)","c":"wf.msc","d":"Брандмауэр Защитника Windows в режиме повышенной безопасности"},{"g":"Консоли управления (.msc)","c":"gpedit.msc","d":"Редактор локальной групповой политики [Pro+]"},{"g":"Консоли управления (.msc)","c":"secpol.msc","d":"Локальная политика безопасности [Pro+]"},{"g":"Консоли управления (.msc)","c":"lusrmgr.msc","d":"Локальные пользователи и группы [Pro+]"},{"g":"Консоли управления (.msc)","c":"rsop.msc","d":"Результирующая политика: какие настройки GPO реально применены [Pro+]"},{"g":"Консоли управления (.msc)","c":"printmanagement.msc","d":"Управление печатью: сервер печати, драйверы, порты, очереди [Pro+; может требовать установки компонента, см. ниже]"},{"g":"Панель управления (.cpl и control)","c":"control","d":"Классическая панель управления"},{"g":"Панель управления (.cpl и control)","c":"appwiz.cpl","d":"Программы и компоненты (удаление программ, включение компонентов Windows)"},{"g":"Панель управления (.cpl и control)","c":"ncpa.cpl","d":"Сетевые подключения (адаптеры, свойства IP/DNS)"},{"g":"Панель управления (.cpl и control)","c":"sysdm.cpl","d":"Свойства системы (имя ПК, домен, защита системы, быстродействие, переменные среды)"},{"g":"Панель управления (.cpl и control)","c":"inetcpl.cpl","d":"Свойства обозревателя (прокси, сертификаты, безопасность, старые настройки)"},{"g":"Панель управления (.cpl и control)","c":"intl.cpl","d":"Региональные параметры (формат даты, язык, кодировка для программ без Unicode)"},{"g":"Панель управления (.cpl и control)","c":"main.cpl","d":"Мышь"},{"g":"Панель управления (.cpl и control)","c":"mmsys.cpl","d":"Звук (устройства воспроизведения/записи)"},{"g":"Панель управления (.cpl и control)","c":"powercfg.cpl","d":"Электропитание (схемы, USB selective suspend, поведение кнопок)"},{"g":"Панель управления (.cpl и control)","c":"timedate.cpl","d":"Дата и время (синхронизация с интернет-временем)"},{"g":"Панель управления (.cpl и control)","c":"firewall.cpl","d":"Брандмауэр Windows (простое окно)"},{"g":"Панель управления (.cpl и control)","c":"hdwwiz.cpl","d":"Мастер установки старого оборудования"},{"g":"Панель управления (.cpl и control)","c":"access.cpl","d":"Центр специальных возможностей"},{"g":"Панель управления (.cpl и control)","c":"bthprops.cpl","d":"Устройства Bluetooth"},{"g":"Панель управления (.cpl и control)","c":"telephon.cpl","d":"Телефон и модем"},{"g":"Панель управления (.cpl и control)","c":"joy.cpl","d":"Игровые устройства (геймпады)"},{"g":"Панель управления (.cpl и control)","c":"wscui.cpl","d":"Безопасность и обслуживание"},{"g":"Панель управления (.cpl и control)","c":"desk.cpl","d":"Параметры экрана (в Win10/11 открывает «Параметры -> Дисплей»)"},{"g":"Панель управления (.cpl и control)","c":"control printers","d":"Устройства и принтеры"},{"g":"Панель управления (.cpl и control)","c":"control admintools","d":"Инструменты администрирования / Инструменты Windows (в Win11)"},{"g":"Панель управления (.cpl и control)","c":"control folders","d":"Параметры Проводника (показ скрытых файлов и расширений)"},{"g":"Панель управления (.cpl и control)","c":"control fonts","d":"Шрифты"},{"g":"Панель управления (.cpl и control)","c":"control keyboard","d":"Свойства клавиатуры"},{"g":"Панель управления (.cpl и control)","c":"control mouse","d":"Свойства мыши"},{"g":"Панель управления (.cpl и control)","c":"control schedtasks","d":"Планировщик заданий"},{"g":"Панель управления (.cpl и control)","c":"control netconnections","d":"Сетевые подключения"},{"g":"Панель управления (.cpl и control)","c":"control userpasswords2","d":"Учётные записи пользователей (автовход и т.д.); то же: netplwiz"},{"g":"Панель управления (.cpl и control)","c":"control /name Microsoft.NetworkAndSharingCenter","d":"Центр управления сетями и общим доступом"},{"g":"Панель управления (.cpl и control)","c":"control /name Microsoft.CredentialManager","d":"Диспетчер учётных данных (сохранённые пароли для сетевых ресурсов и принтеров)"},{"g":"Панель управления (.cpl и control)","c":"control /name Microsoft.DevicesAndPrinters","d":"Устройства и принтеры (каноническое имя)"},{"g":"Панель управления (.cpl и control)","c":"rundll32 sysdm.cpl,EditEnvironmentVariables","d":"Окно переменных среды (PATH, TEMP и т.д.)"},{"g":"Панель управления (.cpl и control)","c":"rundll32.exe keymgr.dll,KRShowKeyMgr","d":"Сохранённые имена пользователей и пароли"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesAdvanced","d":"Свойства системы, вкладка «Дополнительно»"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesPerformance","d":"Параметры быстродействия (визуальные эффекты, файл подкачки)"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesProtection","d":"Защита системы (точки восстановления)"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesComputerName","d":"Имя компьютера и домен/рабочая группа"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesRemote","d":"Удалённый рабочий стол и удалённый помощник"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesHardware","d":"Оборудование (установка драйверов)"},{"g":"Панель управления (.cpl и control)","c":"SystemPropertiesDataExecutionPrevention","d":"Предотвращение выполнения данных (DEP)"},{"g":"Панель управления (.cpl и control)","c":"UserAccountControlSettings","d":"Параметры контроля учётных записей (UAC)"},{"g":"Системные программы и диагностика","c":"cmd","d":"Командная строка"},{"g":"Системные программы и диагностика","c":"powershell","d":"Windows PowerShell 5.1"},{"g":"Системные программы и диагностика","c":"pwsh","d":"PowerShell 7 (если установлен: winget install --id Microsoft.PowerShell)"},{"g":"Системные программы и диагностика","c":"wt","d":"Windows Terminal (по умолчанию в Win11; в Win10 ставится из Store)"},{"g":"Системные программы и диагностика","c":"regedit","d":"Редактор реестра"},{"g":"Системные программы и диагностика","c":"taskmgr","d":"Диспетчер задач"},{"g":"Системные программы и диагностика","c":"msconfig","d":"Конфигурация системы (безопасный режим, службы, загрузка)"},{"g":"Системные программы и диагностика","c":"msinfo32","d":"Сведения о системе (оборудование, драйверы, конфликты, переменные среды)"},{"g":"Системные программы и диагностика","c":"dxdiag","d":"Диагностика DirectX (видео, звук, драйверы) с сохранением отчёта в файл"},{"g":"Системные программы и диагностика","c":"resmon","d":"Монитор ресурсов (кто грузит диск, сеть, память)"},{"g":"Системные программы и диагностика","c":"perfmon /rel","d":"Монитор стабильности: хронология сбоев, ошибок обновлений и приложений"},{"g":"Системные программы и диагностика","c":"perfmon /res","d":"Монитор ресурсов (то же, что resmon)"},{"g":"Системные программы и диагностика","c":"perfmon /report","d":"60-секундная диагностика с отчётом [админ]"},{"g":"Системные программы и диагностика","c":"mdsched","d":"Средство проверки памяти (перезагрузка и тест ОЗУ) [админ]"},{"g":"Системные программы и диагностика","c":"cleanmgr","d":"Очистка диска"},{"g":"Системные программы и диагностика","c":"dfrgui","d":"Оптимизация дисков (TRIM для SSD, дефрагментация HDD)"},{"g":"Системные программы и диагностика","c":"rstrui","d":"Восстановление системы (точки восстановления)"},{"g":"Системные программы и диагностика","c":"sdclt","d":"Архивация и восстановление (Windows 7)"},{"g":"Системные программы и диагностика","c":"recdisc","d":"Создание диска восстановления системы"},{"g":"Системные программы и диагностика","c":"msra","d":"Удалённый помощник"},{"g":"Системные программы и диагностика","c":"mstsc","d":"Подключение к удалённому рабочему столу (RDP)"},{"g":"Системные программы и диагностика","c":"winver","d":"Версия и сборка Windows"},{"g":"Системные программы и диагностика","c":"sigverif","d":"Проверка цифровых подписей системных файлов и драйверов"},{"g":"Системные программы и диагностика","c":"mrt","d":"Средство удаления вредоносных программ Microsoft (разовая проверка)"},{"g":"Системные программы и диагностика","c":"optionalfeatures","d":"Включение/отключение компонентов Windows (.NET 3.5, Hyper-V, SMB1, Print Management и т.д.)"},{"g":"Системные программы и диагностика","c":"slui","d":"Окно активации Windows (slui 3 - ввод ключа продукта)"},{"g":"Системные программы и диагностика","c":"netplwiz","d":"Учётные записи, автоматический вход в систему"},{"g":"Системные программы и диагностика","c":"wsreset","d":"Сброс кэша Microsoft Store"},{"g":"Системные программы и диагностика","c":"ms-windows-store:","d":"Открыть Microsoft Store"},{"g":"Системные программы и диагностика","c":"odbcad32","d":"Администратор источников данных ODBC"},{"g":"Системные программы и диагностика","c":"iscsicpl","d":"Инициатор iSCSI"},{"g":"Системные программы и диагностика","c":"lpksetup","d":"Установка/удаление языковых пакетов"},{"g":"Системные программы и диагностика","c":"charmap","d":"Таблица символов"},{"g":"Системные программы и диагностика","c":"calc, notepad, mspaint, osk, magnify, narrator","d":"Калькулятор, Блокнот, Paint, экранная клавиатура, экранная лупа, экранный диктор"},{"g":"Системные программы и диагностика","c":"snippingtool","d":"Ножницы / Набросок на фрагменте экрана"},{"g":"Системные программы и диагностика","c":"gethelp","d":"Приложение «Техническая поддержка» (Get Help), если установлено: в новых сборках Windows в нём живёт часть встроенных средств устранения неполадок"},{"g":"Системные программы и диагностика","c":"verifier","d":"Диспетчер проверки драйверов. ОСТОРОЖНО: включённая проверка может вызывать «синие экраны». Используйте только осознанно; отключить: verifier /reset"},{"g":"Папки и переменные среды","c":".","d":"Ваша папка пользователя (C:\\Users\\<имя>)"},{"g":"Папки и переменные среды","c":"..","d":"Папка C:\\Users"},{"g":"Папки и переменные среды","c":"\\","d":"Корень диска C:\\"},{"g":"Папки и переменные среды","c":"%userprofile%","d":"Папка пользователя"},{"g":"Папки и переменные среды","c":"%temp%","d":"Временные файлы пользователя (можно чистить, занятые файлы пропускаются)"},{"g":"Папки и переменные среды","c":"temp","d":"Папка C:\\Windows\\Temp (нужны права админа)"},{"g":"Папки и переменные среды","c":"%appdata%","d":"Roaming-данные приложений (настройки программ)"},{"g":"Папки и переменные среды","c":"%localappdata%","d":"Локальные данные приложений (кэши, профили браузеров)"},{"g":"Папки и переменные среды","c":"%programdata%","d":"Общие данные программ"},{"g":"Папки и переменные среды","c":"%windir%","d":"Папка Windows"},{"g":"Папки и переменные среды","c":"%windir%\\System32","d":"Системные программы (cmd.exe, printui.exe и др.)"},{"g":"Папки и переменные среды","c":"%windir%\\System32\\drivers","d":"Драйверы режима ядра (.sys)"},{"g":"Папки и переменные среды","c":"%windir%\\Logs\\CBS","d":"Журналы обслуживания (CBS.log - для DISM/sfc)"},{"g":"Папки и переменные среды","c":"%windir%\\Minidump","d":"Дампы «синих экранов» (если есть)"},{"g":"Папки и переменные среды","c":"%windir%\\System32\\spool\\PRINTERS","d":"Очередь печати (файлы .SPL и .SHD) [админ]"},{"g":"Папки и переменные среды","c":"%windir%\\System32\\spool\\drivers","d":"Драйверы принтеров [админ]"},{"g":"Папки и переменные среды","c":"%programfiles%","d":"C:\\Program Files"},{"g":"Папки и переменные среды","c":"%programfiles(x86)%","d":"C:\\Program Files (x86)"},{"g":"Папки и переменные среды","c":"shell:startup","d":"Автозагрузка текущего пользователя"},{"g":"Папки и переменные среды","c":"shell:common startup","d":"Автозагрузка для всех пользователей"},{"g":"Папки и переменные среды","c":"shell:downloads","d":"Загрузки"},{"g":"Папки и переменные среды","c":"shell:desktop","d":"Рабочий стол"},{"g":"Папки и переменные среды","c":"shell:recent","d":"Недавние файлы"},{"g":"Папки и переменные среды","c":"shell:sendto","d":"Меню «Отправить» (сюда добавляют свои пункты)"},{"g":"Папки и переменные среды","c":"shell:fonts","d":"Шрифты"},{"g":"Папки и переменные среды","c":"shell:PrintersFolder","d":"Папка «Принтеры»"},{"g":"Папки и переменные среды","c":"shell:ConnectionsFolder","d":"Сетевые подключения"},{"g":"Папки и переменные среды","c":"shell:AppsFolder","d":"Список всех приложений (в том числе приложений Store)"},{"g":"Папки и переменные среды","c":"shell:RecycleBinFolder","d":"Корзина"},{"g":"Папки и переменные среды","c":"shell:programs","d":"Меню «Пуск» -> Программы текущего пользователя"},{"g":"Папки и переменные среды","c":"\\\\<имя ПК>\\c$","d":"Административная общая папка диска C: на другом компьютере (нужны права администратора на нём)"},{"g":"Папки и переменные среды","c":"\\\\<имя ПК или IP>","d":"Просмотр общих ресурсов другого компьютера (в том числе общих принтеров)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:","d":"Главная страница «Параметры»"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:about","d":"Сведения о системе (редакция, сборка, имя ПК)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:windowsupdate","d":"Центр обновления Windows"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:windowsupdate-history","d":"Журнал обновлений"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:windowsupdate-action","d":"Проверить наличие обновлений"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:delivery-optimization","d":"Оптимизация доставки"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:troubleshoot","d":"Устранение неполадок"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:recovery","d":"Восстановление (сброс ПК, расширенный запуск)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:backup","d":"Резервное копирование [Win10; в Win11 раздел находится в «Учётные записи»]"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:activation","d":"Активация"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:appsfeatures","d":"Приложения и возможности (удаление программ)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:defaultapps","d":"Приложения по умолчанию"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:startupapps","d":"Автозагрузка приложений"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:optionalfeatures","d":"Дополнительные компоненты Windows"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:printers","d":"Принтеры и сканеры"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:bluetooth","d":"Bluetooth и устройства"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:usb","d":"Параметры USB"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:mousetouchpad","d":"Мышь и сенсорная панель"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:typing","d":"Ввод текста"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:display","d":"Дисплей"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:sound","d":"Звук"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:powersleep","d":"Питание и спящий режим"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:batterysaver","d":"Экономия заряда / батарея"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:storagesense","d":"Память (хранилище, очистка)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:network-status","d":"Состояние сети"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:network-wifi","d":"Wi-Fi"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:network-ethernet","d":"Ethernet"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:network-vpn","d":"VPN"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:network-proxy","d":"Прокси-сервер"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:otherusers","d":"Семья и другие пользователи / Другие пользователи"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:signinoptions","d":"Параметры входа"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:yourinfo","d":"Ваши данные (учётная запись)"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:emailandaccounts","d":"Электронная почта и учётные записи"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:regionlanguage","d":"Язык и регион"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:dateandtime","d":"Дата и время"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:remotedesktop","d":"Удалённый рабочий стол"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:privacy","d":"Конфиденциальность"},{"g":"Параметры Windows (ms-settings:)","c":"ms-settings:windowsdefender","d":"Безопасность Windows (в Win10 и как переадресация в Win11)"},{"g":"Параметры Windows (ms-settings:)","c":"windowsdefender:","d":"Приложение «Безопасность Windows»"},{"g":"Питание, выключение, завершение сеанса","c":"shutdown /s /t 0","d":"Выключить компьютер немедленно"},{"g":"Питание, выключение, завершение сеанса","c":"shutdown /r /t 0","d":"Перезагрузить немедленно"},{"g":"Питание, выключение, завершение сеанса","c":"shutdown /r /o /f /t 0","d":"Перезагрузка в дополнительные параметры загрузки (меню восстановления)"},{"g":"Питание, выключение, завершение сеанса","c":"shutdown /a","d":"Отменить запланированное выключение (если ещё идёт обратный отсчёт)"},{"g":"Питание, выключение, завершение сеанса","c":"shutdown /i","d":"Окно удалённого выключения компьютеров"},{"g":"Питание, выключение, завершение сеанса","c":"logoff","d":"Завершить сеанс пользователя"},{"g":"Питание, выключение, завершение сеанса","c":"tsdiscon","d":"Отключить сеанс (используется в RDP)"},{"g":"Питание, выключение, завершение сеанса","c":"rundll32.exe user32.dll,LockWorkStation","d":"Заблокировать компьютер (аналог Win+L)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"control printers","d":"Устройства и принтеры: ПКМ по принтеру -> «Свойства принтера», «Настройка печати», «Просмотр очереди печати»"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"ms-settings:printers","d":"Параметры -> «Принтеры и сканеры»: добавление принтера, переключатель «Разрешить Windows управлять принтером по умолчанию»"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"shell:PrintersFolder","d":"Папка «Принтеры» (список установленных очередей)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"printui /s /t2","d":"Свойства сервера печати, вкладка «Драйверы» (здесь удаляют драйвер вместе с пакетом драйвера)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"printui /s /t1","d":"Свойства сервера печати, вкладка «Порты» (добавление и проверка портов)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"printui /il","d":"Мастер добавления принтера (локальная установка)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"rundll32 printui.dll,PrintUIEntry /o /n \"<Имя принтера>\"","d":"Открыть очередь печати конкретного принтера"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"rundll32 printui.dll,PrintUIEntry /p /n \"<Имя принтера>\"","d":"Свойства принтера"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"rundll32 printui.dll,PrintUIEntry /e /n \"<Имя принтера>\"","d":"Настройка печати (размер бумаги, двусторонняя печать, цветность)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"rundll32 printui.dll,PrintUIEntry /k /n \"<Имя принтера>\"","d":"Напечатать пробную страницу"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"rundll32 printui.dll,PrintUIEntry /y /n \"<Имя принтера>\"","d":"Назначить принтером по умолчанию"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"printmanagement.msc","d":"Управление печатью [Pro+]"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"services.msc","d":"Найдите «Диспетчер печати» (Print Spooler): перезапуск и тип запуска"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"devmgmt.msc","d":"Раздел «Очереди печати» и «Принтеры»: драйверы и ошибки"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"eventvwr.msc","d":"Журналы: «Приложения и службы -> Microsoft -> Windows -> PrintService -> Admin» (ошибки печати)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"%windir%\\System32\\spool\\PRINTERS","d":"Очередь печати: файлы .SPL/.SHD (для очистки остановите службу печати)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"%windir%\\System32\\spool\\drivers","d":"Каталог драйверов принтеров"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"printbrmui","d":"Миграция принтеров: экспорт и импорт очередей и драйверов (доступна не во всех редакциях и сборках)"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"ms-settings:troubleshoot","d":"Устранение неполадок: в Win11 «Другие средства устранения неполадок» -> «Принтер»"},{"g":"ПРИНТЕРЫ: окна и консоли через Win+R","c":"msdt.exe /id PrinterDiagnostic","d":"Старый мастер диагностики печати. МОЖЕТ НЕ РАБОТАТЬ: Microsoft убрала «Устройства и принтеры» из мастеров MSDT, а часть остальных перенаправила в Get Help. В Windows 10 обычно запускается."}]
'@ | ConvertFrom-Json

$script:AppDb = @'
[{"k":"браузеры","i":"Brave.Brave","n":"Brave: браузер с блокировкой рекламы и трекеров"},{"k":"браузеры","i":"Hibbiki.Chromium","n":"Chromium (сборка Hibbiki, открытая основа Chrome)"},{"k":"браузеры","i":"KDE.Falkon","n":"Falkon: лёгкий браузер от KDE"},{"k":"браузеры","i":"Mozilla.Firefox.DeveloperEdition","n":"Firefox Developer Edition: версия для разработчиков"},{"k":"браузеры","i":"Mozilla.Firefox.ESR","n":"Firefox ESR: версия с расширенной поддержкой (для организаций)"},{"k":"браузеры","i":"Ablaze.Floorp","n":"Floorp: браузер на основе Firefox"},{"k":"браузеры","i":"Google.Chrome","n":"Google Chrome"},{"k":"браузеры","i":"LibreWolf.LibreWolf","n":"LibreWolf: Firefox с упором на приватность"},{"k":"браузеры","i":"Microsoft.Edge","n":"Microsoft Edge"},{"k":"браузеры","i":"Mozilla.Firefox","n":"Mozilla Firefox"},{"k":"браузеры","i":"MullvadVPN.MullvadBrowser","n":"Mullvad Browser: приватный браузер (совместно с Tor Project)"},{"k":"браузеры","i":"Opera.Opera","n":"Opera"},{"k":"браузеры","i":"Opera.OperaGX","n":"Opera GX: браузер для геймеров"},{"k":"браузеры","i":"Alex313031.Thorium.AVX2","n":"Thorium: оптимизированный Chromium (нужен процессор с AVX2)"},{"k":"браузеры","i":"TorProject.TorBrowser","n":"Tor Browser: анонимный просмотр через сеть Tor"},{"k":"браузеры","i":"eloston.ungoogled-chromium","n":"Ungoogled Chromium: Chromium без интеграции с Google"},{"k":"браузеры","i":"VivaldiTechnologies.Vivaldi","n":"Vivaldi: настраиваемый браузер"},{"k":"браузеры","i":"Waterfox.Waterfox","n":"Waterfox: браузер на основе Firefox"},{"k":"браузеры","i":"Zen-Team.Zen-Browser","n":"Zen Browser: минималистичный браузер на основе Firefox"},{"k":"браузеры","i":"Yandex.Browser","n":"Яндекс Браузер"},{"k":"документы, заметки, офис","i":"Adobe.Acrobat.Reader.32-bit","n":"Adobe Acrobat Reader (32-бит)"},{"k":"документы, заметки, офис","i":"Adobe.Acrobat.Reader.64-bit","n":"Adobe Acrobat Reader (64-бит)"},{"k":"документы, заметки, офис","i":"Anki.Anki","n":"Anki: карточки для запоминания"},{"k":"документы, заметки, офис","i":"Anytype.Anytype","n":"Anytype: заметки и задачи без облака"},{"k":"документы, заметки, офис","i":"Apache.OpenOffice","n":"Apache OpenOffice"},{"k":"документы, заметки, офис","i":"AppFlowy.AppFlowy","n":"AppFlowy: открытая замена Notion"},{"k":"документы, заметки, офис","i":"calibre.calibre","n":"Calibre: электронные книги"},{"k":"документы, заметки, офис","i":"JGraph.Draw","n":"draw.io: схемы и диаграммы"},{"k":"документы, заметки, офис","i":"Evernote.Evernote","n":"Evernote: заметки"},{"k":"документы, заметки, офис","i":"Foxit.PhantomPDF","n":"Foxit PDF Editor (платный)"},{"k":"документы, заметки, офис","i":"Foxit.FoxitReader","n":"Foxit PDF Reader"},{"k":"документы, заметки, офис","i":"Joplin.Joplin","n":"Joplin: заметки с синхронизацией"},{"k":"документы, заметки, офис","i":"TheDocumentFoundation.LibreOffice","n":"LibreOffice: бесплатный офисный пакет"},{"k":"документы, заметки, офис","i":"Logseq.Logseq","n":"Logseq: база знаний"},{"k":"документы, заметки, офис","i":"antonreshetov.massCode","n":"massCode: менеджер фрагментов кода"},{"k":"документы, заметки, офис","i":"Cyanfish.NAPS2","n":"NAPS2: сканирование документов"},{"k":"документы, заметки, офис","i":"Notepad++.Notepad++","n":"Notepad++"},{"k":"документы, заметки, офис","i":"Notion.Notion","n":"Notion: заметки и базы знаний"},{"k":"документы, заметки, офис","i":"Obsidian.Obsidian","n":"Obsidian: заметки"},{"k":"документы, заметки, офис","i":"KDE.Okular","n":"Okular: просмотрщик документов"},{"k":"документы, заметки, офис","i":"ONLYOFFICE.DesktopEditors","n":"ONLYOFFICE Desktop Editors"},{"k":"документы, заметки, офис","i":"geeksoftwareGmbH.PDF24Creator","n":"PDF24 Creator: инструменты PDF"},{"k":"документы, заметки, офис","i":"PDFgear.PDFgear","n":"PDFgear: бесплатный набор для PDF"},{"k":"документы, заметки, офис","i":"PDFsam.PDFsam","n":"PDFsam Basic: разделение и объединение PDF"},{"k":"документы, заметки, офис","i":"Automattic.Simplenote","n":"Simplenote"},{"k":"документы, заметки, офис","i":"StandardNotes.StandardNotes","n":"Standard Notes: зашифрованные заметки"},{"k":"документы, заметки, офис","i":"SumatraPDF.SumatraPDF","n":"SumatraPDF: лёгкий просмотрщик PDF"},{"k":"документы, заметки, офис","i":"Doist.Todoist","n":"Todoist: список задач"},{"k":"документы, заметки, офис","i":"Typora.Typora","n":"Typora: редактор Markdown"},{"k":"документы, заметки, офис","i":"WinMerge.WinMerge","n":"WinMerge: сравнение файлов и папок"},{"k":"документы, заметки, офис","i":"Kingsoft.WPSOffice","n":"WPS Office: офисный пакет"},{"k":"документы, заметки, офис","i":"Xmind.Xmind","n":"Xmind: интеллект-карты"},{"k":"документы, заметки, офис","i":"Xournal++.Xournal++","n":"Xournal++: рукописные заметки и аннотации PDF"},{"k":"документы, заметки, офис","i":"Zettlr.Zettlr","n":"Zettlr: заметки и тексты в Markdown"},{"k":"документы, заметки, офис","i":"Zimwiki.Zim","n":"Zim: настольная вики"},{"k":"документы, заметки, офис","i":"alagrede.znote","n":"Znote: заметки"},{"k":"документы, заметки, офис","i":"DigitalScholar.Zotero","n":"Zotero: управление научными источниками"},{"k":"игры и игровые сервисы","i":"Amazon.Games","n":"Amazon Games"},{"k":"игры и игровые сервисы","i":"ATLauncher.ATLauncher","n":"ATLauncher (Minecraft)"},{"k":"игры и игровые сервисы","i":"Blizzard.BattleNet","n":"Battle.net: игры Blizzard"},{"k":"игры и игровые сервисы","i":"BlueStack.BlueStacks","n":"BlueStacks: эмулятор Android"},{"k":"игры и игровые сервисы","i":"Cemu.Cemu","n":"Cemu: эмулятор Wii U"},{"k":"игры и игровые сервисы","i":"CloneHeroTeam.CloneHero","n":"Clone Hero: ритм-игра"},{"k":"игры и игровые сервисы","i":"Ryochan7.DS4Windows","n":"DS4Windows: геймпад PlayStation на ПК"},{"k":"игры и игровые сервисы","i":"ElectronicArts.EADesktop","n":"EA app"},{"k":"игры и игровые сервисы","i":"Emulationstation.Emulationstation","n":"EmulationStation: оболочка для эмуляторов"},{"k":"игры и игровые сервисы","i":"EpicGames.EpicGamesLauncher","n":"Epic Games Launcher"},{"k":"игры и игровые сервисы","i":"Nvidia.GeForceNow","n":"GeForce NOW: облачный гейминг"},{"k":"игры и игровые сервисы","i":"GOG.Galaxy","n":"GOG Galaxy"},{"k":"игры и игровые сервисы","i":"HeroicGamesLauncher.HeroicGamesLauncher","n":"Heroic Games Launcher: альтернативный клиент Epic/GOG"},{"k":"игры и игровые сервисы","i":"ItchIo.Itch","n":"itch.io: независимые игры"},{"k":"игры и игровые сервисы","i":"Logitech.GHUB","n":"Logitech G HUB: мыши и клавиатуры Logitech"},{"k":"игры и игровые сервисы","i":"Mojang.MinecraftLauncher","n":"Minecraft Launcher"},{"k":"игры и игровые сервисы","i":"MoonlightGameStreamingProject.Moonlight","n":"Moonlight: клиент потоковой передачи игр"},{"k":"игры и игровые сервисы","i":"Nvidia.GeForceExperience","n":"NVIDIA GeForce Experience"},{"k":"игры и игровые сервисы","i":"Nvidia.PhysX","n":"NVIDIA PhysX: нужен старым играм"},{"k":"игры и игровые сервисы","i":"Playnite.Playnite","n":"Playnite: единая библиотека игр"},{"k":"игры и игровые сервисы","i":"PrismLauncher.PrismLauncher","n":"Prism Launcher (Minecraft)"},{"k":"игры и игровые сервисы","i":"PlayStation.PSRemotePlay","n":"PS Remote Play"},{"k":"игры и игровые сервисы","i":"Libretro.RetroArch","n":"RetroArch: эмуляторы старых консолей"},{"k":"игры и игровые сервисы","i":"Guru3D.RTSS","n":"RivaTuner Statistics Server: FPS в играх"},{"k":"игры и игровые сервисы","i":"SideQuestVR.SideQuest","n":"SideQuest: контент для Oculus Quest"},{"k":"игры и игровые сервисы","i":"Valve.Steam","n":"Steam"},{"k":"игры и игровые сервисы","i":"SteelSeries.GG","n":"SteelSeries GG"},{"k":"игры и игровые сервисы","i":"LizardByte.Sunshine","n":"Sunshine: сервер потоковой передачи игр"},{"k":"игры и игровые сервисы","i":"TechNobo.TcNoAccountSwitcher","n":"TCNO Account Switcher: смена аккаунтов игровых платформ"},{"k":"игры и игровые сервисы","i":"Ubisoft.Connect","n":"Ubisoft Connect"},{"k":"игры и игровые сервисы","i":"ViGEm.ViGEmBus","n":"ViGEmBus: драйвер виртуального геймпада"},{"k":"игры и игровые сервисы","i":"VirtualDesktop.Streamer","n":"Virtual Desktop Streamer (VR)"},{"k":"игры и игровые сервисы","i":"xemu-project.xemu","n":"xemu: эмулятор Xbox"},{"k":"инструменты Microsoft","i":"Microsoft.DotNet.DesktopRuntime.3_1","n":".NET Core Desktop Runtime 3.1 (срок поддержки истёк)"},{"k":"инструменты Microsoft","i":"Microsoft.DotNet.DesktopRuntime.5","n":".NET Desktop Runtime 5 (срок поддержки истёк)"},{"k":"инструменты Microsoft","i":"Microsoft.DotNet.DesktopRuntime.6","n":".NET Desktop Runtime 6 (срок поддержки истёк; нужен только старым программам)"},{"k":"инструменты Microsoft","i":"Microsoft.DotNet.DesktopRuntime.7","n":".NET Desktop Runtime 7 (срок поддержки истёк)"},{"k":"инструменты Microsoft","i":"Microsoft.DotNet.DesktopRuntime.8","n":".NET Desktop Runtime 8"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.Autoruns","n":"Autoruns: автозагрузка"},{"k":"инструменты Microsoft","i":"Microsoft.DirectX","n":"DirectX End-User Runtime (старые библиотеки D3DX9/10/11, XInput 1.3, XAudio 2.7)"},{"k":"инструменты Microsoft","i":"Microsoft.Office","n":"Microsoft 365 Apps (Word, Excel, PowerPoint, Outlook и др.), нужна лицензия"},{"k":"инструменты Microsoft","i":"Microsoft.NuGet","n":"NuGet"},{"k":"инструменты Microsoft","i":"Microsoft.OfficeDeploymentTool","n":"Office Deployment Tool (ODT): настройка и развёртывание Office"},{"k":"инструменты Microsoft","i":"Microsoft.OneDrive","n":"OneDrive"},{"k":"инструменты Microsoft","i":"Microsoft.PowerAutomateDesktop","n":"Power Automate для рабочего стола"},{"k":"инструменты Microsoft","i":"Microsoft.PowerBI","n":"Power BI Desktop"},{"k":"инструменты Microsoft","i":"Microsoft.PowerShell","n":"PowerShell 7"},{"k":"инструменты Microsoft","i":"Microsoft.PowerToys","n":"PowerToys"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.ProcessExplorer","n":"Process Explorer"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.ProcessMonitor","n":"Process Monitor"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.PsTools","n":"PsTools: PsExec и другие"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.Suite","n":"Sysinternals Suite: полный набор утилит"},{"k":"инструменты Microsoft","i":"Microsoft.Sysinternals.TCPView","n":"TCPView: сетевые соединения"},{"k":"инструменты Microsoft","i":"Microsoft.VCRedist.2015+.x86","n":"Visual C++ 2015-2022 (32-бит)"},{"k":"инструменты Microsoft","i":"Microsoft.VCRedist.2015+.x64","n":"Visual C++ 2015-2022 (64-бит)"},{"k":"инструменты Microsoft","i":"Microsoft.WindowsTerminal","n":"Windows Terminal"},{"k":"инструменты Microsoft","i":"Microsoft.WindowsPCHealthCheck","n":"Проверка работоспособности ПК (совместимость с Windows 11)"},{"k":"мультимедиа","i":"AIMP.AIMP","n":"AIMP: аудиоплеер"},{"k":"мультимедиа","i":"Audacity.Audacity","n":"Audacity: редактор звука"},{"k":"мультимедиа","i":"Bambulab.Bambustudio","n":"Bambu Studio: слайсер для 3D-печати"},{"k":"мультимедиа","i":"BlenderFoundation.Blender","n":"Blender: 3D"},{"k":"мультимедиа","i":"Clementine.Clementine","n":"Clementine: аудиоплеер"},{"k":"мультимедиа","i":"darktable.darktable","n":"darktable: обработка RAW-фото"},{"k":"мультимедиа","i":"KDE.digikam","n":"digiKam: менеджер фото"},{"k":"мультимедиа","i":"File-New-Project.EarTrumpet","n":"EarTrumpet: громкость по приложениям"},{"k":"мультимедиа","i":"Gyan.FFmpeg","n":"FFmpeg (полная сборка): обработка аудио и видео из командной строки"},{"k":"мультимедиа","i":"Figma.Figma","n":"Figma: дизайн интерфейсов"},{"k":"мультимедиа","i":"FireAlpaca.FireAlpaca","n":"FireAlpaca: рисование"},{"k":"мультимедиа","i":"Flameshot.Flameshot","n":"Flameshot: скриншоты с аннотациями"},{"k":"мультимедиа","i":"PeterPawlowski.foobar2000","n":"foobar2000: аудиоплеер"},{"k":"мультимедиа","i":"FreeCAD.FreeCAD","n":"FreeCAD: параметрическое 3D-моделирование (САПР)"},{"k":"мультимедиа","i":"FxSoundLLC.FxSound","n":"FxSound: улучшение звука"},{"k":"мультимедиа","i":"GIMP.GIMP","n":"GIMP: растровый редактор"},{"k":"мультимедиа","i":"Greenshot.Greenshot","n":"Greenshot: скриншоты"},{"k":"мультимедиа","i":"HandBrake.HandBrake","n":"HandBrake: перекодирование видео"},{"k":"мультимедиа","i":"Harmonoid.Harmonoid","n":"Harmonoid: музыкальный плеер"},{"k":"мультимедиа","i":"DuongDieuPhap.ImageGlass","n":"ImageGlass: просмотр изображений"},{"k":"мультимедиа","i":"LIGHTNINGUK.ImgBurn","n":"ImgBurn: запись дисков"},{"k":"мультимедиа","i":"Inkscape.Inkscape","n":"Inkscape: векторная графика"},{"k":"мультимедиа","i":"IrfanSkiljan.IrfanView","n":"IrfanView: быстрый просмотр картинок"},{"k":"мультимедиа","i":"Apple.iTunes","n":"iTunes"},{"k":"мультимедиа","i":"Jellyfin.JellyfinMediaPlayer","n":"Jellyfin Media Player"},{"k":"мультимедиа","i":"Jellyfin.Server","n":"Jellyfin Server"},{"k":"мультимедиа","i":"CodecGuide.K-LiteCodecPack.Standard","n":"K-Lite Codec Pack: кодеки"},{"k":"мультимедиа","i":"KDE.Kdenlive","n":"Kdenlive: видеоредактор"},{"k":"мультимедиа","i":"XBMCFoundation.Kodi","n":"Kodi: медиацентр"},{"k":"мультимедиа","i":"KDE.Krita","n":"Krita: рисование"},{"k":"мультимедиа","i":"Skillbrains.Lightshot","n":"Lightshot: скриншоты"},{"k":"мультимедиа","i":"LMMS.LMMS","n":"LMMS: создание музыки"},{"k":"мультимедиа","i":"Icons8.Lunacy","n":"Lunacy: графический редактор для дизайна"},{"k":"мультимедиа","i":"clsid2.mpc-hc","n":"Media Player Classic (MPC-HC)"},{"k":"мультимедиа","i":"MediaArea.MediaInfo.GUI","n":"MediaInfo: сведения о видео и аудиофайлах"},{"k":"мультимедиа","i":"MoritzBunkus.MKVToolNix","n":"MKVToolNix: работа с файлами MKV"},{"k":"мультимедиа","i":"FlorianHeidenreich.Mp3tag","n":"Mp3tag: редактор тегов музыки"},{"k":"мультимедиа","i":"Musescore.Musescore","n":"MuseScore: нотный редактор"},{"k":"мультимедиа","i":"MusicBee.MusicBee","n":"MusicBee: аудиоплеер"},{"k":"мультимедиа","i":"MusicBrainz.Picard","n":"MusicBrainz Picard: автоматические теги для музыки"},{"k":"мультимедиа","i":"ZeusSoftware.nGlide","n":"nGlide: обёртка Glide (3dfx)"},{"k":"мультимедиа","i":"nomacs.nomacs","n":"nomacs: просмотр изображений"},{"k":"мультимедиа","i":"OBSProject.OBSStudio","n":"OBS Studio: запись и трансляция экрана"},{"k":"мультимедиа","i":"OpenSCAD.OpenSCAD","n":"OpenSCAD: 3D-моделирование скриптами"},{"k":"мультимедиа","i":"OpenShot.OpenShot","n":"OpenShot: простой видеоредактор"},{"k":"мультимедиа","i":"SoftFever.OrcaSlicer","n":"OrcaSlicer: слайсер для 3D-принтеров"},{"k":"мультимедиа","i":"dotPDN.PaintDotNet","n":"Paint.NET"},{"k":"мультимедиа","i":"Plex.PlexMediaServer","n":"Plex Media Server"},{"k":"мультимедиа","i":"Plex.Plex","n":"Plex: просмотр медиатеки"},{"k":"мультимедиа","i":"Plex.Plexamp","n":"Plexamp: музыкальный плеер Plex"},{"k":"мультимедиа","i":"Daum.PotPlayer","n":"PotPlayer: видеоплеер с множеством настроек"},{"k":"мультимедиа","i":"RawTherapee.RawTherapee","n":"RawTherapee: обработка RAW-фотографий"},{"k":"мультимедиа","i":"Cockos.REAPER","n":"REAPER: запись и сведение звука"},{"k":"мультимедиа","i":"NickeManarin.ScreenToGif","n":"ScreenToGif: запись экрана в GIF"},{"k":"мультимедиа","i":"ShareX.ShareX","n":"ShareX: скриншоты и запись экрана"},{"k":"мультимедиа","i":"Meltytech.Shotcut","n":"Shotcut: бесплатный видеоредактор"},{"k":"мультимедиа","i":"SMPlayer.SMPlayer","n":"SMPlayer: видеоплеер на основе MPlayer/mpv"},{"k":"мультимедиа","i":"Spotify.Spotify","n":"Spotify: музыка онлайн"},{"k":"мультимедиа","i":"StrawberryMusicPlayer.Strawberry","n":"Strawberry: аудиоплеер"},{"k":"мультимедиа","i":"Streamlabs.Streamlabs","n":"Streamlabs: программа для стримов"},{"k":"мультимедиа","i":"Stremio.Stremio","n":"Stremio"},{"k":"мультимедиа","i":"Nikse.SubtitleEdit","n":"Subtitle Edit: редактор субтитров"},{"k":"мультимедиа","i":"eTeks.SweetHome3D","n":"Sweet Home 3D: планировка квартиры"},{"k":"мультимедиа","i":"9NNCB5BS59PH","n":"Tidal (источник msstore: winget install 9NNCB5BS59PH -s msstore)"},{"k":"мультимедиа","i":"Ultimaker.Cura","n":"UltiMaker Cura: слайсер для 3D-печати"},{"k":"мультимедиа","i":"Upscayl.Upscayl","n":"Upscayl: увеличение картинок нейросетью"},{"k":"мультимедиа","i":"GianlucaPernigotto.Videomass","n":"Videomass: графическая оболочка для FFmpeg"},{"k":"мультимедиа","i":"VideoLAN.VLC","n":"VLC: видеоплеер"},{"k":"мультимедиа","i":"VB-Audio.Voicemeeter","n":"Voicemeeter: виртуальный микшер"},{"k":"мультимедиа","i":"XnSoft.XnConvert","n":"XnConvert: пакетное преобразование картинок"},{"k":"мультимедиа","i":"yt-dlp.yt-dlp","n":"yt-dlp: скачивание видео с поддерживаемых сайтов (командная строка)"},{"k":"общение и почта","i":"Betterbird.Betterbird","n":"Betterbird: улучшенная сборка Thunderbird"},{"k":"общение и почта","i":"ChatterinoTeam.Chatterino","n":"Chatterino: клиент чата Twitch"},{"k":"общение и почта","i":"Discord.Discord","n":"Discord: голосовой, видео- и текстовый чат"},{"k":"общение и почта","i":"Element.Element","n":"Element: клиент сети Matrix"},{"k":"общение и почта","i":"eMClient.eMClient","n":"eM Client: почта, календарь и контакты"},{"k":"общение и почта","i":"Ferdium.Ferdium","n":"Ferdium: объединяет много мессенджеров в одном окне"},{"k":"общение и почта","i":"HexChat.HexChat","n":"HexChat: IRC-клиент"},{"k":"общение и почта","i":"SFLinux.Jami","n":"Jami: приватные звонки и сообщения"},{"k":"общение и почта","i":"BelledonneCommunications.Linphone","n":"Linphone: открытый VoIP-клиент (SIP)"},{"k":"общение и почта","i":"Mattermost.MattermostDesktop","n":"Mattermost: рабочий чат (свой сервер)"},{"k":"общение и почта","i":"Microsoft.Teams","n":"Microsoft Teams"},{"k":"общение и почта","i":"Mumble.Mumble","n":"Mumble: голосовой чат с низкой задержкой"},{"k":"общение и почта","i":"Tox.qTox","n":"qTox: клиент протокола Tox"},{"k":"общение и почта","i":"RocketChat.RocketChat","n":"Rocket.Chat: корпоративный мессенджер"},{"k":"общение и почта","i":"Oxen.Session","n":"Session: приватный мессенджер без номера телефона"},{"k":"общение и почта","i":"OpenWhisperSystems.Signal","n":"Signal: мессенджер со сквозным шифрованием"},{"k":"общение и почта","i":"Microsoft.Skype","n":"Skype. ВНИМАНИЕ: Microsoft прекратила работу Skype в 2025 году, пакет может быть недоступен"},{"k":"общение и почта","i":"SlackTechnologies.Slack","n":"Slack"},{"k":"общение и почта","i":"TeamSpeakSystems.TeamSpeakClient","n":"TeamSpeak: голосовая связь для игр"},{"k":"общение и почта","i":"Telegram.TelegramDesktop","n":"Telegram Desktop"},{"k":"общение и почта","i":"Mozilla.Thunderbird","n":"Thunderbird: почтовый клиент"},{"k":"общение и почта","i":"Telegram.Unigram","n":"Unigram: клиент Telegram для Windows"},{"k":"общение и почта","i":"Vendicated.Vencord","n":"Vencord: модификация клиента Discord (плагины и темы)"},{"k":"общение и почта","i":"Vencord.Vesktop","n":"Vesktop: клиент Discord со встроенным Vencord"},{"k":"общение и почта","i":"Viber.Viber","n":"Viber"},{"k":"общение и почта","i":"WhatsApp.WhatsApp","n":"WhatsApp для Windows"},{"k":"общение и почта","i":"Zoom.Zoom","n":"Zoom: видеоконференции"},{"k":"общение и почта","i":"Zulip.Zulip","n":"Zulip: командный чат с потоками"},{"k":"профессиональные и сетевые инструменты","i":"Famatech.AdvancedIPScanner","n":"Advanced IP Scanner"},{"k":"профессиональные и сетевые инструменты","i":"angryziber.AngryIPScanner","n":"Angry IP Scanner"},{"k":"профессиональные и сетевые инструменты","i":"EFIBootEditor.EFIBootEditor","n":"EFI Boot Editor: записи загрузки UEFI"},{"k":"профессиональные и сетевые инструменты","i":"HeidiSQL.HeidiSQL","n":"HeidiSQL: клиент MySQL, MariaDB, MS SQL, PostgreSQL"},{"k":"профессиональные и сетевые инструменты","i":"mRemoteNG.mRemoteNG","n":"mRemoteNG: менеджер удалённых подключений"},{"k":"профессиональные и сетевые инструменты","i":"Insecure.Nmap","n":"Nmap: сканер сети и портов"},{"k":"профессиональные и сетевые инструменты","i":"OpenVPNTechnologies.OpenVPNConnect","n":"OpenVPN Connect"},{"k":"профессиональные и сетевые инструменты","i":"Safing.Portmaster","n":"Portmaster: контроль сетевых соединений"},{"k":"профессиональные и сетевые инструменты","i":"PuTTY.PuTTY","n":"PuTTY: SSH/Telnet/Serial"},{"k":"профессиональные и сетевые инструменты","i":"RustDesk.RustDesk","n":"RustDesk: удалённый доступ"},{"k":"профессиональные и сетевые инструменты","i":"Henry++.simplewall","n":"simplewall: фильтрация трафика приложений"},{"k":"профессиональные и сетевые инструменты","i":"Ventoy.Ventoy","n":"Ventoy: мультизагрузочная флешка (портативный архив)"},{"k":"профессиональные и сетевые инструменты","i":"WinSCP.WinSCP","n":"WinSCP: SFTP/SCP/FTP"},{"k":"профессиональные и сетевые инструменты","i":"WireGuard.WireGuard","n":"WireGuard: VPN"},{"k":"профессиональные и сетевые инструменты","i":"WiresharkFoundation.Wireshark","n":"Wireshark: анализ сетевого трафика"},{"k":"профессиональные и сетевые инструменты","i":"xpipe-io.xpipe","n":"XPipe: подключения к серверам и контейнерам"},{"k":"разработка","i":"Microsoft.DotNet.SDK.8","n":".NET 8 SDK"},{"k":"разработка","i":"Anaconda.Anaconda3","n":"Anaconda: дистрибутив Python для научных вычислений"},{"k":"разработка","i":"Google.AndroidStudio","n":"Android Studio"},{"k":"разработка","i":"ArduinoSA.IDE.stable","n":"Arduino IDE"},{"k":"разработка","i":"Amazon.AWSCLI","n":"AWS CLI"},{"k":"разработка","i":"Azul.Zulu.21.JDK","n":"Azul Zulu JDK 21"},{"k":"разработка","i":"Microsoft.AzureCLI","n":"Azure CLI"},{"k":"разработка","i":"Microsoft.AzureDataStudio","n":"Azure Data Studio. ВНИМАНИЕ: Microsoft объявила о прекращении поддержки; ID может быть неактуален"},{"k":"разработка","i":"Bruno.Bruno","n":"Bruno: тестирование API"},{"k":"разработка","i":"chrisant996.Clink","n":"Clink: улучшение командной строки CMD"},{"k":"разработка","i":"Kitware.CMake","n":"CMake"},{"k":"разработка","i":"Anysphere.Cursor","n":"Cursor: редактор кода с ИИ"},{"k":"разработка","i":"DaxStudio.DaxStudio","n":"DaxStudio: запросы DAX к табличным моделям"},{"k":"разработка","i":"DBBrowserForSQLite.DBBrowserForSQLite","n":"DB Browser for SQLite"},{"k":"разработка","i":"DBeaver.DBeaver","n":"DBeaver: универсальный клиент баз данных"},{"k":"разработка","i":"Docker.DockerDesktop","n":"Docker Desktop"},{"k":"разработка","i":"EclipseAdoptium.Temurin.21.JDK","n":"Eclipse Temurin JDK 21 (другие версии: .17.JDK, .11.JDK, .8.JDK и JRE-варианты)"},{"k":"разработка","i":"TimKosse.FileZilla.Client","n":"FileZilla: FTP-клиент"},{"k":"разработка","i":"GitExtensionsTeam.GitExtensions","n":"Git Extensions: графическая оболочка для Git"},{"k":"разработка","i":"Git.Git","n":"Git: система контроля версий"},{"k":"разработка","i":"GitHub.cli","n":"GitHub CLI (команда gh)"},{"k":"разработка","i":"GitHub.GitHubDesktop","n":"GitHub Desktop"},{"k":"разработка","i":"Axosoft.GitKraken","n":"GitKraken: графический клиент Git"},{"k":"разработка","i":"GoLang.Go","n":"Go (язык программирования)"},{"k":"разработка","i":"GodotEngine.GodotEngine","n":"Godot: игровой движок"},{"k":"разработка","i":"Google.CloudSDK","n":"Google Cloud SDK"},{"k":"разработка","i":"Helix.Helix","n":"Helix: редактор в терминале"},{"k":"разработка","i":"Helm.Helm","n":"Helm: пакеты для Kubernetes"},{"k":"разработка","i":"Kong.Insomnia","n":"Insomnia: тестирование API"},{"k":"разработка","i":"JetBrains.IntelliJIDEA.Community","n":"IntelliJ IDEA Community: среда для Java"},{"k":"разработка","i":"Oracle.JavaRuntimeEnvironment","n":"Java (JRE) от Oracle"},{"k":"разработка","i":"EclipseAdoptium.Temurin.17.JDK","n":"Java 17 JDK (Temurin)"},{"k":"разработка","i":"EclipseAdoptium.Temurin.8.JRE","n":"Java 8 JRE (Temurin): для старых программ и Minecraft-серверов"},{"k":"разработка","i":"JetBrains.Toolbox","n":"JetBrains Toolbox: установка IDE JetBrains (IntelliJ, PyCharm и др.)"},{"k":"разработка","i":"Kubernetes.kubectl","n":"kubectl: управление Kubernetes"},{"k":"разработка","i":"JesseDuffield.lazygit","n":"lazygit: интерфейс Git в терминале"},{"k":"разработка","i":"LLVM.LLVM","n":"LLVM и Clang"},{"k":"разработка","i":"Anaconda.Miniconda3","n":"Miniconda: минимальная установка conda"},{"k":"разработка","i":"MongoDB.Compass.Full","n":"MongoDB Compass"},{"k":"разработка","i":"MSYS2.MSYS2","n":"MSYS2: среда сборки Linux-программ"},{"k":"разработка","i":"Neovim.Neovim","n":"Neovim"},{"k":"разработка","i":"OpenJS.NodeJS","n":"Node.js (текущая версия)"},{"k":"разработка","i":"OpenJS.NodeJS.LTS","n":"Node.js LTS (версия с долгой поддержкой)"},{"k":"разработка","i":"CoreyButler.NVMforWindows","n":"nvm-windows: переключение версий Node.js"},{"k":"разработка","i":"JanDeDobbeleer.OhMyPosh","n":"Oh My Posh: оформление приглашения командной строки"},{"k":"разработка","i":"PostgreSQL.pgAdmin","n":"pgAdmin: клиент PostgreSQL"},{"k":"разработка","i":"RedHat.Podman-Desktop","n":"Podman Desktop: контейнеры без Docker"},{"k":"разработка","i":"Postman.Postman","n":"Postman: работа с API"},{"k":"разработка","i":"JetBrains.PyCharm.Community","n":"PyCharm Community: среда для Python"},{"k":"разработка","i":"Python.Python.3.11","n":"Python 3.11"},{"k":"разработка","i":"Python.Python.3.12","n":"Python 3.12 (другие версии: Python.Python.3.11, Python.Python.3.13 и т.д.)"},{"k":"разработка","i":"Python.Python.3.13","n":"Python 3.13"},{"k":"разработка","i":"Rustlang.Rust.MSVC","n":"Rust (инструментарий для MSVC)"},{"k":"разработка","i":"Rustlang.Rustup","n":"Rustup: установщик Rust"},{"k":"разработка","i":"Atlassian.Sourcetree","n":"Sourcetree: графический клиент Git"},{"k":"разработка","i":"Microsoft.SQLServerManagementStudio","n":"SQL Server Management Studio (SSMS)"},{"k":"разработка","i":"starship","n":"Starship: приглашение командной строки (в источнике указан moniker «starship»; проверьте winget search starship)"},{"k":"разработка","i":"StrawberryPerl.StrawberryPerl","n":"Strawberry Perl"},{"k":"разработка","i":"SublimeHQ.SublimeMerge","n":"Sublime Merge: клиент Git"},{"k":"разработка","i":"SublimeHQ.SublimeText.4","n":"Sublime Text 4"},{"k":"разработка","i":"Hashicorp.Terraform","n":"Terraform"},{"k":"разработка","i":"AivarAnnamaa.Thonny","n":"Thonny: среда Python для начинающих"},{"k":"разработка","i":"TortoiseGit.TortoiseGit","n":"TortoiseGit: Git в проводнике"},{"k":"разработка","i":"TortoiseSVN.TortoiseSVN","n":"TortoiseSVN: SVN в проводнике"},{"k":"разработка","i":"Canonical.Ubuntu.2204","n":"Ubuntu 22.04 для WSL"},{"k":"разработка","i":"Unity.UnityHub","n":"Unity Hub: движок Unity"},{"k":"разработка","i":"Hashicorp.Vagrant","n":"Vagrant: виртуальные среды разработки"},{"k":"разработка","i":"Microsoft.VisualStudio.2022.BuildTools","n":"Visual Studio 2022 Build Tools: компиляторы C++"},{"k":"разработка","i":"Microsoft.VisualStudio.2022.Community","n":"Visual Studio 2022 Community"},{"k":"разработка","i":"Microsoft.VisualStudioCode","n":"Visual Studio Code"},{"k":"разработка","i":"Microsoft.VisualStudioCode.Insiders","n":"VS Code Insiders: пробная версия"},{"k":"разработка","i":"VSCodium.VSCodium","n":"VSCodium: сборка VS Code без телеметрии Microsoft"},{"k":"разработка","i":"wez.wezterm","n":"WezTerm: эмулятор терминала"},{"k":"разработка","i":"Yarn.Yarn","n":"Yarn: менеджер зависимостей JavaScript"},{"k":"разработка","i":"Swift.Toolchain","n":"Инструментарий Swift"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"AgileBits.1Password","n":"1Password: менеджер паролей"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"AnyDeskSoftwareGmbH.AnyDesk","n":"AnyDesk (проверьте актуальный ID: winget search anydesk)"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Twilio.Authy","n":"Authy: двухфакторная аутентификация"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"DebaucheeOpenSourceGroup.Barrier","n":"Barrier: общая клавиатура и мышь для нескольких ПК"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Bitwarden.Bitwarden","n":"Bitwarden: менеджер паролей"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"code52.Carnac","n":"Carnac: показ нажатых клавиш на экране"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Cloudflare.Warp","n":"Cloudflare WARP: быстрый DNS и VPN"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Cryptomator.Cryptomator","n":"Cryptomator: шифрование файлов в облаке"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"9PGCV4V3BK4W","n":"DevToys (msstore: winget install 9PGCV4V3BK4W -s msstore)"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Dropbox.Dropbox","n":"Dropbox"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"GNE.DualMonitorTools","n":"Dual Monitor Tools: работа с несколькими мониторами"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"flux.flux","n":"f.lux: тёплый цвет экрана вечером"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Google.Drive","n":"Google Drive для компьютера"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"KDE.KDEConnect","n":"KDE Connect: связь компьютера и телефона"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"DominikReichl.KeePass","n":"KeePass: менеджер паролей"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"KeePassXCTeam.KeePassXC","n":"KeePassXC: локальный менеджер паролей"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"HermannSchinagl.LinkShellExtension","n":"Link Shell Extension: жёсткие и символические ссылки"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"rocksdanister.LivelyWallpaper","n":"Lively Wallpaper: живые обои"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"LocalSend.LocalSend","n":"LocalSend: передача файлов по локальной сети"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Mega.MEGASync","n":"MEGA: облачное хранилище"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"emoacht.Monitorian","n":"Monitorian: яркость мониторов"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Nextcloud.NextcloudDesktop","n":"Nextcloud: клиент синхронизации"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Nilesoft.Shell","n":"Nilesoft Shell: расширенное контекстное меню"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"NordSecurity.NordVPN","n":"NordVPN"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Open-Shell.Open-Shell-Menu","n":"Open-Shell: классическое меню «Пуск»"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"CalcProgrammer1.OpenRGB","n":"OpenRGB: управление RGB-подсветкой"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Oracle.VirtualBox","n":"Oracle VirtualBox: виртуальные машины"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"ownCloud.ownCloudDesktop","n":"ownCloud: клиент синхронизации"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Parsec.Parsec","n":"Parsec: удалённый рабочий стол с низкой задержкой"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Proton.ProtonVPN","n":"Proton VPN"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Prusa3d.PrusaSlicer","n":"PrusaSlicer: слайсер для 3D-принтеров"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Rainmeter.Rainmeter","n":"Rainmeter: виджеты рабочего стола"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"WhirlwindFX.SignalRgb","n":"SignalRGB: управление RGB-подсветкой"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"startallback","n":"StartAllBack: настройка вида Windows 11 (в источнике moniker; платная программа)"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Martchus.syncthingtray","n":"Syncthingtray: трей-утилита Syncthing"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"SyncTrayzor.SyncTrayzor","n":"SyncTrayzor: оболочка Syncthing"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"tailscale.tailscale","n":"Tailscale: простая VPN-сеть между устройствами"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"TeamViewer.TeamViewer","n":"TeamViewer"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"GlavSoft.TightVNC","n":"TightVNC"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"9PF4KZ2VN4W9","n":"TranslucentTB (msstore: winget install 9PF4KZ2VN4W9 -s msstore)"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"xanderfrangos.twinkletray","n":"Twinkle Tray: яркость мониторов"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"uvncbvba.UltraVnc","n":"UltraVNC"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"IDRIX.VeraCrypt","n":"VeraCrypt: шифрование дисков"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"BiniSoft.WindowsFirewallControl","n":"Windows Firewall Control: расширение управления брандмауэром"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"SomePythonThings.WingetUIStore","n":"WingetUI: графическая оболочка для winget (проект переименован в UniGetUI; проверьте winget search unigetui)"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Abdelrhman-AK.WinPaletter","n":"WinPaletter: цвета интерфейса Windows"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"WiseCleaner.WiseToys","n":"WiseToys: набор настроек Windows"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"ZeroTier.ZeroTierOne","n":"ZeroTier One: виртуальные сети"},{"k":"удалённый доступ, пароли, облако, синхронизация, прочее","i":"Microsoft.RemoteDesktopClient","n":"Удалённый рабочий стол Microsoft (новый клиент)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"7zip.7zip","n":"7-Zip: архиватор"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Malwarebytes.AdwCleaner","n":"AdwCleaner: удаление рекламных программ"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"FinalWire.AIDA64.Extreme","n":"AIDA64 Extreme: диагностика и тесты (платная, есть пробный период)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Alacritty.Alacritty","n":"Alacritty: быстрый терминал"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"RamonUnch.AltSnap","n":"AltSnap: перемещение окон с Alt"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"AutoHotkey.AutoHotkey","n":"AutoHotkey: скрипты и макросы"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Bandisoft.Bandizip","n":"Bandizip: архиватор"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"sharkdp.bat","n":"bat: cat с подсветкой синтаксиса"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CometNetwork.BitComet","n":"BitComet: торрент-клиент"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"BleachBit.BleachBit","n":"BleachBit: очистка мусора и кэшей"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Klocman.BulkCrapUninstaller","n":"Bulk Crap Uninstaller: массовое удаление программ"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"TGRMNSoftware.BulkRenameUtility","n":"Bulk Rename Utility: массовое переименование файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CXWorld.CapFrameX","n":"CapFrameX: измерение кадров в играх"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Piriform.CCleaner","n":"CCleaner: очистка (реестр не чистить)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Chocolatey.Chocolatey","n":"Chocolatey: ещё один менеджер программ"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"hluk.CopyQ","n":"CopyQ: менеджер буфера обмена"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"ALCPU.CoreTemp","n":"Core Temp: температура процессора"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CPUID.CPU-Z","n":"CPU-Z: сведения о процессоре, памяти, плате"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CrystalDewWorld.CrystalDiskInfo","n":"CrystalDiskInfo: состояние дисков (SMART)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CrystalDewWorld.CrystalDiskMark","n":"CrystalDiskMark: скорость дисков"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Piriform.Defraggler","n":"Defraggler: дефрагментация"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Dell.CommandUpdate","n":"Dell Command Update: драйверы для Dell"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"DelugeTeam.Deluge","n":"Deluge: торрент-клиент"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"GPSoftware.DirectoryOpus","n":"Directory Opus: файловый менеджер (платный)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"ddu","n":"Display Driver Uninstaller (в источнике moniker «ddu»; проверьте winget search ddu)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Ditto.Ditto","n":"Ditto: история буфера обмена"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"alexx2000.DoubleCommander","n":"Double Commander: двухпанельный файловый менеджер"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Duplicati.Duplicati","n":"Duplicati: шифрованное резервное копирование"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Henry++.ErrorLookup","n":"ErrorLookup: расшифровка кодов ошибок Windows"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Espanso.Espanso","n":"Espanso: расширитель текста"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Balena.Etcher","n":"Etcher: запись образов на флешки"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"voidtools.Everything","n":"Everything: мгновенный поиск файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"valinet.ExplorerPatcher","n":"ExplorerPatcher: вернуть привычную панель задач"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"AdrienAllard.FileConverter","n":"File Converter: конвертация через контекстное меню"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Flow-Launcher.Flow-Launcher","n":"Flow Launcher: быстрый запуск и поиск"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Geeks3D.FurMark","n":"FurMark: стресс-тест видеокарты"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"junegunn.fzf","n":"fzf: нечёткий поиск в командной строке"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Glarysoft.GlaryUtilities","n":"Glary Utilities: набор утилит обслуживания"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"TechPowerUp.GPU-Z","n":"GPU-Z: видеокарта"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"gerardog.gsudo","n":"gsudo: аналог sudo для Windows"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"REALiX.HWiNFO","n":"HWiNFO: подробная диагностика и датчики"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CPUID.HWMonitor","n":"HWMonitor: температуры и напряжения"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"MHNexus.HxD","n":"HxD: шестнадцатеричный редактор"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Intel.IntelDriverAndSupportAssistant","n":"Intel Driver & Support Assistant: драйверы Intel"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Intel.PresentMon.Beta","n":"Intel PresentMon: оверлей производительности"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"AppWork.JDownloader","n":"JDownloader: загрузчик файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"sylikc.JPEGView","n":"JPEGView: просмотрщик изображений"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Lenovo.SystemUpdate","n":"Lenovo System Update: драйверы для Lenovo"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"LibreHardwareMonitor.LibreHardwareMonitor","n":"Libre Hardware Monitor: датчики и температуры"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Listary.Listary","n":"Listary: быстрый поиск файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CrystalRich.LockHunter","n":"LockHunter: удаление занятых файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Malwarebytes.Malwarebytes","n":"Malwarebytes: сканер вредоносных программ (ID не удалось подтвердить поиском)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Meld.Meld","n":"Meld: сравнение и слияние файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"agalwood.Motrix","n":"Motrix: менеджер загрузок"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Guru3D.Afterburner","n":"MSI Afterburner: разгон и мониторинг видеокарты"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"M2Team.NanaZip","n":"NanaZip: архиватор на базе 7-Zip"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"nepnep.neofetch-win","n":"neofetch: сведения о системе в консоли"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Nushell.Nushell","n":"Nushell: современная оболочка"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"TechPowerUp.NVCleanstall","n":"NVCleanstall: настройка установки драйверов NVIDIA"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"OO-Software.ShutUp10","n":"O&O ShutUp10++: настройки приватности Windows"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"OCBase.OCCT.Personal","n":"OCCT: стресс-тест процессора, памяти и видеокарты"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"OPAutoClicker.OPAutoClicker","n":"OPAutoClicker: автокликер"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"namazso.OpenHashTab","n":"OpenHashTab: контрольные суммы файлов во вкладке «Свойства»"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Giorgiotani.Peazip","n":"PeaZip: архиватор"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"BitSum.ProcessLasso","n":"Process Lasso: приоритеты процессов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"qBittorrent.qBittorrent","n":"qBittorrent: торрент-клиент"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"QL-Win.QuickLook","n":"QuickLook: быстрый просмотр файлов по пробелу"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"RaspberryPiFoundation.RaspberryPiImager","n":"Raspberry Pi Imager"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Piriform.Recuva","n":"Recuva: восстановление удалённых файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"RevoUninstaller.RevoUninstaller","n":"Revo Uninstaller: глубокое удаление программ"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"BurntSushi.ripgrep.MSVC","n":"ripgrep: быстрый поиск по файлам"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Rufus.Rufus","n":"Rufus: загрузочные флешки"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Samsung.SamsungMagician","n":"Samsung Magician: обслуживание SSD Samsung"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Sandboxie.Plus","n":"Sandboxie Plus: изоляция программ"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"GlennDelahoy.SnappyDriverInstallerOrigin","n":"Snappy Driver Installer Origin: поиск и установка драйверов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"spacedrive.Spacedrive","n":"Spacedrive: файловый менеджер"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"UderzoSoftware.SpaceSniffer","n":"SpaceSniffer: визуализация места на диске"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Piriform.Speccy","n":"Speccy: сведения о компьютере"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Ookla.Speedtest.CLI","n":"Speedtest CLI: скорость интернета в командной строке"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Ookla.Speedtest.Desktop","n":"Speedtest: скорость интернета"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"StefanSundin.Superf4","n":"SuperF4: быстрое завершение программ по горячей клавише"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Eugeny.Tabby","n":"Tabby: терминал, SSH и последовательный порт"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Tixati.Tixati.Portable","n":"Tixati (портативная версия): торрент-клиент"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Ghisler.TotalCommander","n":"Total Commander: файловый менеджер"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"CharlesMilette.TranslucentTB","n":"TranslucentTB: прозрачная панель задач"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"JAMSoftware.TreeSize.Free","n":"TreeSize Free: анализ места на дисках"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Unigine.HeavenBenchmark","n":"Unigine Heaven: тест видеокарты"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Unigine.SuperpositionBenchmark","n":"Unigine Superposition: тест видеокарты"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"RamenSoftware.Windhawk","n":"Windhawk: моды для Windows"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"WinDirStat.WinDirStat","n":"WinDirStat: карта занятого места"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"RARLab.WinRAR","n":"WinRAR: архиватор (платный, пробный период 40 дней)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"WiseCleaner.WiseDiskCleaner","n":"Wise Disk Cleaner: очистка диска"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"AntibodySoftware.WizFile","n":"WizFile: мгновенный поиск файлов"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"AntibodySoftware.WizTree","n":"WizTree: анализ занятого места"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"Microsoft.WSL","n":"WSL: Linux внутри Windows"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"XnSoft.XnView.Classic","n":"XnView Classic: просмотрщик и конвертер изображений"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"subhra74.XtremeDownloadManager","n":"Xtreme Download Manager: менеджер загрузок (интеграция с браузерами устарела)"},{"k":"утилиты (системные, диски, архиваторы, диагностика)","i":"ajeetdsouza.zoxide","n":"zoxide: быстрая смена каталога"}]
'@ | ConvertFrom-Json


$script:dtErr = New-DT -Names @('Group', 'Code', 'Meaning', 'Action')
# Строки добавляются массивом значений (порядок как в New-DT) - это в разы быстрее, чем NewRow по полям.
$script:dtErr.BeginLoadData()
foreach ($r in $script:ErrorDb) {
    [void]$script:dtErr.Rows.Add([object[]]@([string]$r.g, [string]$r.c, [string]$r.m, [string]$r.a))
}
$script:dtErr.EndLoadData()

$script:dtWinR = New-DT -Names @('Group', 'Command', 'Description', 'Can')
$script:dtWinR.BeginLoadData()
foreach ($r in $script:WinRDb) {
    $cmd = [string]$r.c
    $can = 'Y'
    if ($cmd -match '<' -or $cmd -match ',\s' -or $cmd -match '^verifier' -or $cmd -match '\$') { $can = 'N' }
    if ($cmd -match '^(calc|msdt)' -and $cmd -match ',') { $can = 'N' }
    [void]$script:dtWinR.Rows.Add([object[]]@([string]$r.g, $cmd, [string]$r.d, $can))
}
$script:dtWinR.EndLoadData()

$script:dtCatalog = New-DT -Names @('Sel', 'Category', 'Id', 'Name') -Bools @('Sel')
$script:dtCatalog.BeginLoadData()
foreach ($r in $script:AppDb) {
    [void]$script:dtCatalog.Rows.Add([object[]]@($false, [string]$r.k, [string]$r.i, [string]$r.n))
}
$script:dtCatalog.EndLoadData()


Initialize-ErrorIndex -ErrorDb $script:ErrorDb

$script:LangJson = @'
{
 "en": {
  "Режим: простой": "Mode: simple",
  "Перейти в режим Pro": "Switch to Pro mode",
  "Простой режим: большие кнопки и только безопасные действия. Режим Pro: все инструменты программы.": "Simple mode: big buttons and only safe actions. Pro mode: all tools of the program.",
  "Простой помощник": "Simple helper",
  "Главная": "Home",
  "Исправление Windows": "Windows repair",
  "Диски (SSD / HDD)": "Disks (SSD / HDD)",
  "Принтеры": "Printers",
  "Сеть (обслуживание ПК)": "Network (PC maintenance)",
  "Программы (winget)": "Programs (winget)",
  "Справочник ошибок": "Error reference",
  "Команды Win+R": "Win+R commands",
  "Перезапустить от администратора": "Restart as administrator",
  "Перед изменениями создаётся точка восстановления": "A restore point is created before changes",
  "Здравствуйте!": "Hello!",
  "Выберите, что нужно сделать. Если не знаете, начните с большой зелёной кнопки.": "Choose what you need to do. If you are not sure, start with the big green button.",
  "Исправить всё": "Fix everything",
  "Запустить все предложенные исправления по очереди (перед этим создаётся точка восстановления)": "Run all suggested fixes one by one (a restore point is created first)",
  "из 100": "of 100",
  "Результаты проверки": "Check results",
  "Зелёный пункт значит, что всё в порядке. Оранжевый означает замечание, красный - проблему. Рядом с проблемой есть кнопка «Исправить».": "Green means everything is fine. Orange is a remark, red is a problem. Next to a problem there is a «Fix» button.",
  "Проверить компьютер": "Check the computer",
  "Около минуты. Программа только смотрит и ничего не меняет.": "About a minute. The program only looks and changes nothing.",
  "Быстрое обслуживание": "Quick maintenance",
  "очистка и проверка, 5-15 мин": "cleanup and check, 5-15 min",
  "Очистка диска": "Disk cleanup",
  "сначала покажет, сколько освободится": "shows first how much will be freed",
  "Безопасность": "Security",
  "вирусы и подозрительные настройки": "viruses and suspicious settings",
  "Автозагрузка": "Startup",
  "что запускается вместе с Windows": "what starts with Windows",
  "Тормозит": "Slow PC",
  "долго включается, всё медленно": "takes long to start, everything is slow",
  "Нет интернета": "No internet",
  "сайты не открываются": "websites do not open",
  "Принтер": "Printer",
  "не печатает, задания висят": "does not print, jobs are stuck",
  "Пуск и Магазин": "Start and Store",
  "меню не открывается": "the menu does not open",
  "Отчёт для мастера": "Report for a technician",
  "всё о компьютере в одном файле": "everything about the PC in one file",
  "Отменить изменения": "Undo changes",
  "всё, что Syswell сделал сегодня": "everything Syswell did today",
  "Перезагрузить": "Restart",
  "решает много мелких проблем": "solves many small problems",
  "Режим Pro": "Pro mode",
  "Все инструменты Syswell. Нажмите «Быстрая диагностика», чтобы проверить систему: результаты появятся ниже.": "All Syswell tools. Press «Quick diagnostics» to check the system: results will appear below.",
  "Система": "System",
  "Процессор и память": "CPU and memory",
  "Системный диск": "System disk",
  "Время работы без перезагрузки": "Uptime without restart",
  "Права программы": "Program rights",
  "winget / служба печати": "winget / print service",
  "Результаты диагностики": "Diagnostics results",
  "Инструменты": "Tools",
  "Быстрая диагностика": "Quick diagnostics",
  "только проверка, ничего не меняет": "check only, changes nothing",
  "Полное обслуживание": "Full maintenance",
  "SFC, DISM, проверка диска": "SFC, DISM, disk check",
  "Отчёты в Telegram": "Reports in Telegram",
  "оценка ПК и итоги сети в телефон": "PC score and network results to your phone",
  "вернуть ПК к утреннему состоянию": "return the PC to this morning's state",
  "Тема и язык": "Theme and language",
  "светлая или тёмная, RU / KZ / EN": "light or dark, RU / KZ / EN",
  "Сетевое обслуживание": "Network maintenance",
  "починить все ПК в сети по IP": "fix all PCs on the network by IP",
  "Стресс-тест": "Stress test",
  "процессор, память, видеокарта, диск": "CPU, memory, graphics card, disk",
  "Монитор": "Monitor",
  "нагрузка и температура": "load and temperature",
  "Проверить интернет": "Check internet",
  "DNS, шлюз, прокси": "DNS, gateway, proxy",
  "Точка восстановления": "Restore point",
  "создать сейчас": "create now",
  "Активация": "Activation",
  "Windows и Office": "Windows and Office",
  "Устройства": "Devices",
  "ошибки драйверов": "driver errors",
  "Сведения о ПК": "PC information",
  "серийный номер, гарантия": "serial number, warranty",
  "Копия драйверов": "Driver backup",
  "на Рабочий стол": "to the Desktop",
  "Базовые программы": "Basic programs",
  "7-Zip, VLC, PDF и библиотеки": "7-Zip, VLC, PDF and libraries",
  "Обновить программы": "Update programs",
  "все через winget": "all via winget",
  "Проверка раз в неделю": "Weekly check",
  "включить или выключить": "turn on or off",
  "Обновление Syswell": "Syswell update",
  "есть ли новая версия": "is there a new version",
  "Копировать отчёт": "Copy report",
  "результаты в буфер обмена": "results to the clipboard",
  "Сохранить отчёт": "Save report",
  "результаты в файл": "results to a file",
  "Мастера: шаг за шагом под частую жалобу": "Wizards: step by step for a common complaint",
  "ПК тормозит": "PC is slow",
  "мастер по шагам": "step-by-step wizard",
  "Не печатает": "Does not print",
  "Не обновляется Windows": "Windows does not update",
  "Не работает «Пуск»": "«Start» does not work",
  "Мало места": "Low disk space",
  "Синий экран": "Blue screen",
  "Выберите действие и нажмите «Запустить». Под каждым действием написано простыми словами, что оно делает, нужны ли права администратора и насколько оно рискованно. Результат появится в журнале внизу.": "Choose an action and press «Run». Under each action it says in plain words what it does, whether administrator rights are needed and how risky it is. The result appears in the log below.",
  "Обновления Windows": "Windows updates",
  "Показать список обновлений": "Show the list of updates",
  "Описание": "Description",
  "Установлено": "Installed",
  "Кем": "By",
  "Номер обновления для удаления (например, KB5034441 или просто 5034441):": "Update number to remove (for example, KB5034441 or just 5034441):",
  "Удалить это обновление": "Remove this update",
  "Создавать точку восстановления перед рискованными действиями": "Create a restore point before risky actions",
  "Пробный прогон (только показать, не выполнять)": "Dry run (only show, do not execute)",
  "Ничего не изменит в системе: только покажет в журнале, какие команды были бы выполнены.": "Changes nothing in the system: only shows in the log which commands would be run.",
  "Поиск по названию или описанию": "Search by name or description",
  "Здесь видно, здоровы ли диски. «Healthy» - всё хорошо; «Warning» или «Unhealthy» - срочно сделайте резервную копию. Большинство проверок только читают данные.": "Here you can see whether the disks are healthy. «Healthy» means all is well; «Warning» or «Unhealthy» means make a backup urgently. Most checks only read data.",
  "Обновить список": "Refresh list",
  "Подробное здоровье дисков": "Detailed disk health",
  "Ошибки дисков за 14 дней": "Disk errors for 14 days",
  "TRIM включён?": "Is TRIM on?",
  "Физические диски": "Physical disks",
  "Диск": "Disk",
  "Тип": "Type",
  "Шина": "Bus",
  "Размер, ГБ": "Size, GB",
  "Здоровье": "Health",
  "Статус": "Status",
  "Разделы (выберите строку для действий ниже)": "Partitions (select a row for the actions below)",
  "Буква": "Letter",
  "Метка": "Label",
  "Файловая система": "File system",
  "Свободно, ГБ": "Free, GB",
  "Свободно, %": "Free, %",
  "Проверить раздел (chkdsk /scan)": "Check partition (chkdsk /scan)",
  "TRIM для SSD (оптимизация)": "TRIM for SSD (optimization)",
  "Анализ фрагментации": "Fragmentation analysis",
  "Для SSD полная дефрагментация не нужна и вредна: используйте только TRIM. Для HDD полезен «Анализ фрагментации». Команда chkdsk /scan безопасна, она ничего не удаляет.": "Full defragmentation is not needed and harmful for SSD: use only TRIM. For HDD «Fragmentation analysis» is useful. The chkdsk /scan command is safe, it deletes nothing.",
  "Выберите принтер в списке и нажмите нужную кнопку. Самые частые проблемы: зависшая очередь (кнопка «Очистить очередь») и статус «Не в сети» (кнопка «Проверить принтер»).": "Select a printer in the list and press the button you need. The most common problems: a stuck queue («Clear queue» button) and the «Offline» status («Check printer» button).",
  "Обновить список принтеров": "Refresh printer list",
  "Проверить принтер (диагностика)": "Check printer (diagnostics)",
  "По умолчанию": "Default",
  "Состояние": "State",
  "Порт": "Port",
  "IP-адрес": "IP address",
  "Драйвер": "Driver",
  "Быстрые действия с выбранным принтером": "Quick actions with the selected printer",
  "Перезапустить службу печати": "Restart print service",
  "Очистить очередь (все принтеры)": "Clear queue (all printers)",
  "Показать задания": "Show jobs",
  "Удалить задания этого принтера": "Delete this printer's jobs",
  "Пробная страница": "Test page",
  "Сделать принтером по умолчанию": "Set as default printer",
  "Удалить принтер": "Remove printer",
  "Окна Windows для выбранного принтера": "Windows windows for the selected printer",
  "Открыть очередь печати": "Open print queue",
  "Свойства принтера": "Printer properties",
  "Настройка печати": "Printing preferences",
  "Принтер часто «Не в сети»? Замените порт WSD на обычный TCP/IP": "Printer often «Offline»? Replace the WSD port with a normal TCP/IP port",
  "Порты WSD автоматически обнаруживают принтер и часто «слетают». Укажите IP-адрес принтера (посмотрите на экране принтера или в настройках роутера) и нажмите кнопку. Нужны права администратора.": "WSD ports find the printer automatically and often break. Enter the printer's IP address (see the printer screen or router settings) and press the button. Administrator rights are needed.",
  "IP-адрес принтера:": "Printer IP address:",
  "Заменить порт на TCP/IP": "Replace port with TCP/IP",
  "Добавить сетевой принтер по IP-адресу": "Add a network printer by IP address",
  "Драйвер должен быть уже установлен в системе (список ниже). Если его нет - сначала нажмите «Установить драйвер из папки» и укажите распакованный драйвер производителя. Нужны права администратора.": "The driver must already be installed in the system (list below). If it is not, first press «Install driver from folder» and choose the unpacked manufacturer driver. Administrator rights are needed.",
  "Имя принтера:": "Printer name:",
  "IP-адрес:": "IP address:",
  "Драйвер:": "Driver:",
  "Добавить принтер": "Add printer",
  "Установить драйвер из папки...": "Install driver from folder...",
  "Обновить список драйверов": "Refresh driver list",
  "Окна Windows для печати": "Windows windows for printing",
  "Устройства и принтеры": "Devices and printers",
  "Параметры: принтеры и сканеры": "Settings: printers and scanners",
  "Драйверы принтеров (удаление)": "Printer drivers (removal)",
  "Порты принтеров": "Printer ports",
  "Управление печатью (Pro)": "Print management (Pro)",
  "Службы (Диспетчер печати)": "Services (Print spooler)",
  "Справочник кодов ошибок печати": "Print error code reference",
  "Проверяю winget...": "Checking winget...",
  "Проверить / починить winget": "Check / repair winget",
  "Обновить все программы": "Update all programs",
  "Тихая установка (без окон)": "Silent install (no windows)",
  "Для кого:": "For whom:",
  "Только для меня": "Only for me",
  "Для всех (нужен админ)": "For everyone (admin needed)",
  "  Поиск  ": "  Search  ",
  "Найти": "Find",
  "Название программы, например: 7zip, firefox, vlc": "Program name, for example: 7zip, firefox, vlc",
  "Программа": "Program",
  "ID (для установки)": "ID (for install)",
  "Версия": "Version",
  "Источник": "Source",
  "Установить отмеченные": "Install checked",
  "Только скачать установщики...": "Only download installers...",
  "Подробнее о выбранной": "More about the selected",
  "  Каталог (готовые списки)  ": "  Catalog (ready lists)  ",
  "Поиск по названию, ID или описанию": "Search by name, ID or description",
  "Готовые наборы:": "Ready sets:",
  "Сисадмин": "Sysadmin",
  "Диагностика железа": "Hardware diagnostics",
  "Сеть": "Network",
  "Библиотеки (VC++, .NET, DirectX)": "Libraries (VC++, .NET, DirectX)",
  "Разработка": "Development",
  "Снять все отметки": "Uncheck all",
  "Категория": "Category",
  "Программа и назначение": "Program and purpose",
  "  Установленные и обновления  ": "  Installed and updates  ",
  "Показать установленные": "Show installed",
  "Показать доступные обновления": "Show available updates",
  "Доступно": "Available",
  "Обновить отмеченные": "Update checked",
  "Удалить отмеченные": "Remove checked",
  "Закрепить версию (не обновлять)": "Pin version (do not update)",
  "Отмеченные программы не будут предлагаться к обновлению, пока вы сами не снимете закрепление.": "Checked programs will not be offered for updates until you remove the pin yourself.",
  "Снять закрепление": "Remove pin",
  "Сохранить список в файл...": "Save list to file...",
  "Установить всё из файла...": "Install everything from file...",
  "Введите код (например, 0x80070005 или 1603) или слово из сообщения. Можно вставить весь текст ошибки в поле внизу - программа найдёт в нём коды.": "Enter a code (for example, 0x80070005 or 1603) or a word from the message. You can paste the whole error text into the field below and the program will find the codes in it.",
  "Код или слово": "Code or word",
  "Группа": "Group",
  "Код / сообщение": "Code / message",
  "Что значит": "What it means",
  "Что делать": "What to do",
  "Вставьте сюда текст ошибки или вывод команды:": "Paste the error text or command output here:",
  "Найти коды и подсказки": "Find codes and hints",
  "Этот компьютер становится главным. На каждом ПК Syswell установится сам, проверит систему, исправит найденное, поставит драйверы и программы, починит печать, проверит диски и пришлёт отчёт сюда. Подходит для класса, офиса или всей школы (сотни ПК, по очереди партиями).": "This computer becomes the main one. On every PC Syswell installs itself, checks the system, fixes what it finds, installs drivers and programs, repairs printing, checks disks and sends the report here. Suits a classroom, an office or a whole school (hundreds of PCs, in batches).",
  "1. Компьютеры находятся автоматически при открытии раздела. Чтобы разделить их по кабинетам, напишите в начале строки название группы с двоеточием, например: «Кабинет 12: 192.168.1.10-40».": "1. Computers are found automatically when the section opens. To split them by rooms, write a group name with a colon at the start of a line, for example: «Room 12: 192.168.1.10-40».",
  "Обслужить:": "Service:",
  "Искать снова": "Search again",
  "Повторить поиск компьютеров в сети этого ПК.": "Search for computers on this PC's network again.",
  "Как подготовить ПК": "How to prepare PCs",
  "2. Учётная запись администратора, которая подходит ко всем ПК (доменная, например SCHOOL\\admin, или одинаковая локальная, например .\\Администратор). Пустое поле: вход под текущим пользователем. Пароль запоминается в зашифрованном виде.": "2. An administrator account valid on all PCs (domain, for example SCHOOL\\admin, or the same local one, for example .\\Administrator). Empty field: sign in as the current user. The password is stored encrypted.",
  "Логин:": "Login:",
  "Пароль:": "Password:",
  "3. Что сделать на каждом ПК (диагностика, проверка дисков, инвентаризация и отчёт выполняются всегда)": "3. What to do on each PC (diagnostics, disk check, inventory and report are always done)",
  "Исправить Windows (очистка, время, DNS, Защитник, DISM + SFC)": "Repair Windows (cleanup, time, DNS, Defender, DISM + SFC)",
  "Установить драйверы из интернета": "Install drivers from the internet",
  "Починить печать": "Repair printing",
  "Обновить все программы (winget)": "Update all programs (winget)",
  "Установить программы:": "Install programs:",
  "Идентификаторы winget через пробел (их видно в разделе «Программы (winget)»).": "winget IDs separated by spaces (see them in the «Programs (winget)» section).",
  "Сначала включить выключенные ПК (Wake-on-LAN)": "First turn on PCs that are off (Wake-on-LAN)",
  "Выключить ПК после обслуживания": "Shut down PCs after maintenance",
  "Обслуживать одновременно не больше": "Service at the same time no more than",
  "ПК (остальные ждут своей очереди)": "PCs (the rest wait in the queue)",
  "Запустить обслуживание": "Start maintenance",
  "Установить / обновить Syswell на всех ПК": "Install / update Syswell on all PCs",
  "Копирует этот Syswell.exe в C:\\Program Files\\Syswell на каждом ПК и добавляет ярлык в меню «Пуск».": "Copies this Syswell.exe to C:\\Program Files\\Syswell on each PC and adds a Start menu shortcut.",
  "Папка с отчётами": "Reports folder",
  "Сводка": "Summary",
  "Инвентаризация (Excel)": "Inventory (Excel)",
  "4. Расписание: Syswell сам откроется на этом ПК и обслужит компьютеры с этими настройками (этот ПК должен быть включён, вход в Windows выполнен).": "4. Schedule: Syswell opens on this PC by itself and services the computers with these settings (this PC must be on and signed in to Windows).",
  "Понедельник": "Monday",
  "Вторник": "Tuesday",
  "Среда": "Wednesday",
  "Четверг": "Thursday",
  "Пятница": "Friday",
  "Суббота": "Saturday",
  "Воскресенье": "Sunday",
  "Каждый день": "Every day",
  "в": "at",
  "Включить расписание": "Turn on schedule",
  "Компьютер": "Computer",
  "Ход": "Progress",
  "Закончит": "Finishes",
  "Оценка": "Score",
  "Отчёт": "Report",
  "Двойной щелчок по строке открывает отчёт этого ПК. На каждом обслуживаемом ПК в углу экрана видно окно Syswell с этапом и оставшимся временем, пользователь может продолжать работу. Полное обслуживание одного ПК занимает 20-60 минут.": "Double-click a row to open that PC's report. On each serviced PC a Syswell window in the screen corner shows the stage and the time left, and the user can keep working. Full maintenance of one PC takes 20-60 minutes.",
  "Выберите команду в списке и нажмите «Запустить» - она откроется так же, как из окна «Выполнить». Команды со значками &lt;...&gt; требуют подстановки своих значений: их можно только скопировать.": "Choose a command in the list and press «Run»: it opens the same way as from the «Run» window. Commands with &lt;...&gt; need your own values: they can only be copied.",
  "Команда или описание": "Command or description",
  "Команда": "Command",
  "Что открывает": "What it opens",
  "Раздел": "Section",
  "Запустить": "Run",
  "Запустить от администратора": "Run as administrator",
  "Копировать команду": "Copy command",
  "Отменить это действие": "Undo this action",
  "Журнал выполнения": "Execution log",
  "Остановить": "Stop",
  "Папка журналов": "Logs folder",
  "Копировать": "Copy",
  "Сообщить об ошибке": "Report a bug",
  "Очистить": "Clear",
  "Готово к работе.": "Ready.",
  "Режим: простой. Большие кнопки и только безопасные действия.": "Mode: simple. Big buttons and only safe actions.",
  "Перейти в режим Pro (администратор)": "Switch to Pro mode (administrator)",
  "Режим: Pro. Доступны все инструменты.": "Mode: Pro. All tools are available.",
  "Перейти в простой режим": "Switch to simple mode",
  "Диагностика (только чтение, ничего не меняет)": "Diagnostics (read only, changes nothing)",
  "Системные файлы и обновления Windows": "System files and Windows updates",
  "Сеть и скачивание": "Network and downloads",
  "Очистка и ускорение": "Cleanup and speed-up",
  "Настройки Windows": "Windows settings",
  "Перезагрузка и завершение работы": "Restart and shutdown",
  "Скорость интернета": "Internet speed",
  "Wi-Fi, скорость и где проблема": "Wi-Fi, speed and where the problem is",
  "Копия моих файлов": "Back up my files",
  "документы и фото на флешку": "documents and photos to a USB drive",
  "Подпись программы": "Program signature",
  "чтобы Windows и антивирус доверяли": "so Windows and antivirus trust it",
  "Значок у часов": "Tray icon",
  "следить за ПК в фоне": "watch the PC in the background",
  "Установить на этот ПК": "Install on this PC",
  "ярлыки и автообновление": "shortcuts and auto-update",
  "Ученический режим: убрать с рабочего стола и из загрузок учётных записей": "Student mode: clear the desktop and downloads of accounts",
  "ученик*, student*": "ученик*, student*",
  "Имена учётных записей через запятую, можно со звёздочкой. Файлы не удаляются сразу: 14 дней они хранятся в C:\\ProgramData\\Syswell\\cleaned на каждом ПК.": "Account names separated by commas, wildcards allowed. Files are not deleted at once: they are kept for 14 days in C:\\ProgramData\\Syswell\\cleaned on each PC.",
  "Поставить принтер своего кабинета (строки «Группа = IP принтера» или «Группа = \\\\сервер\\принтер», «* = ...» для всех)": "Install the room's printer (lines «Group = printer IP» or «Group = \\\\server\\printer», «* = ...» for all)",
  "Кабинет 12 = 192.168.1.200": "Room 12 = 192.168.1.200",
  "Быстрые команды (выделенные в таблице ПК, иначе выбранная группа):": "Quick commands (PCs selected in the table, otherwise the chosen group):",
  "Выключить": "Shut down",
  "Отменить выключение": "Cancel shutdown",
  "Урок окончен, сохраните работу": "The lesson is over, save your work",
  "Отправить сообщение на экран": "Send a message to the screen",
  "История обслуживания": "Maintenance history",
  "Включить веб-панель (смотреть с телефона)": "Turn on web panel (view from a phone)",
  "Отчёт для руководства (PDF)": "Management report (PDF)",
  "Одна страница для директора: сколько ПК в порядке, что сломано и что нужно купить или заменить.": "One page for the principal: how many PCs are fine, what is broken and what to buy or replace.",
  "Принимать сообщения о проблемах от ПК": "Receive problem reports from PCs",
  "На каждом ПК в значке Syswell у часов появится «Сообщить о проблеме». Сообщение со снимком экрана придёт сюда и в Telegram.": "Each PC gets “Report a problem” in the Syswell tray icon. The report with a screenshot arrives here and in Telegram.",
  "Сообщения о проблемах": "Problem reports",
  "Восстановление при загрузке": "Boot recovery",
  "если Windows не запускается": "when Windows won't start",
  "Сетевая загрузка": "Network boot",
  "Recovery и переустановка по сети": "Recovery and reinstall over LAN",
  "ЭЦП, eGov и школа": "Digital signature, eGov, school",
  "NCALayer, сертификаты НУЦ, Kundelik": "NCALayer, NCA certificates, Kundelik",
  "Что-то не работает": "Something is wrong",
  "тормозит, нет интернета, принтер...": "slow, no internet, printer...",
  "Настройки": "Settings",
  "тема, язык, стресс-тест, подпись": "theme, language, stress test, signing",
  "Выберите, что случилось. Syswell пойдёт по шагам от простого к сложному и после каждого шага спросит, помогло ли.": "Pick what happened. Syswell goes step by step from simple to complex and asks after each step whether it helped.",
  "Просто перезагрузить компьютер": "Just restart the computer",
  "Дополнительно": "More",
  "Не работает «Пуск» или Магазин": "Start menu or Store not working",
  "Мало места на диске": "Low disk space",
  "Синий экран или внезапные перезагрузки": "Blue screen or sudden restarts",
  "Да": "Yes",
  "Нет": "No",
  "Отмена": "Cancel",
  "Тема, язык, анимация, крупный шрифт": "Theme, language, animation, large text"
 },
 "kk": {
  "Режим: простой": "Режим: қарапайым",
  "Перейти в режим Pro": "Pro режиміне өту",
  "Простой режим: большие кнопки и только безопасные действия. Режим Pro: все инструменты программы.": "Қарапайым режим: үлкен түймелер және тек қауіпсіз әрекеттер. Pro режимі: бағдарламаның барлық құралдары.",
  "Простой помощник": "Қарапайым көмекші",
  "Главная": "Басты бет",
  "Исправление Windows": "Windows жөндеу",
  "Диски (SSD / HDD)": "Дискілер (SSD / HDD)",
  "Принтеры": "Принтерлер",
  "Сеть (обслуживание ПК)": "Желі (ДК қызмет көрсету)",
  "Программы (winget)": "Бағдарламалар (winget)",
  "Справочник ошибок": "Қателер анықтамалығы",
  "Команды Win+R": "Win+R командалары",
  "Перезапустить от администратора": "Әкімші ретінде қайта іске қосу",
  "Перед изменениями создаётся точка восстановления": "Өзгерістер алдында қалпына келтіру нүктесі жасалады",
  "Здравствуйте!": "Сәлеметсіз бе!",
  "Выберите, что нужно сделать. Если не знаете, начните с большой зелёной кнопки.": "Не істеу керектігін таңдаңыз. Білмесеңіз, үлкен жасыл түймеден бастаңыз.",
  "Исправить всё": "Барлығын түзету",
  "Запустить все предложенные исправления по очереди (перед этим создаётся точка восстановления)": "Ұсынылған түзетулердің барлығын кезекпен іске қосу (алдымен қалпына келтіру нүктесі жасалады)",
  "из 100": "/ 100",
  "Результаты проверки": "Тексеру нәтижелері",
  "Зелёный пункт значит, что всё в порядке. Оранжевый означает замечание, красный - проблему. Рядом с проблемой есть кнопка «Исправить».": "Жасыл - бәрі дұрыс. Қызғылт сары - ескерту, қызыл - мәселе. Мәселенің жанында «Түзету» түймесі бар.",
  "Проверить компьютер": "Компьютерді тексеру",
  "Около минуты. Программа только смотрит и ничего не меняет.": "Шамамен бір минут. Бағдарлама тек қарайды, ештеңе өзгертпейді.",
  "Быстрое обслуживание": "Жылдам қызмет көрсету",
  "очистка и проверка, 5-15 мин": "тазалау және тексеру, 5-15 мин",
  "Очистка диска": "Дискіні тазалау",
  "сначала покажет, сколько освободится": "алдымен қанша босайтынын көрсетеді",
  "Безопасность": "Қауіпсіздік",
  "вирусы и подозрительные настройки": "вирустар және күдікті баптаулар",
  "Автозагрузка": "Автожүктеу",
  "что запускается вместе с Windows": "Windows-пен бірге не іске қосылады",
  "Тормозит": "Баяу жұмыс",
  "долго включается, всё медленно": "ұзақ қосылады, бәрі баяу",
  "Нет интернета": "Интернет жоқ",
  "сайты не открываются": "сайттар ашылмайды",
  "Принтер": "Принтер",
  "не печатает, задания висят": "басып шығармайды, тапсырмалар тұрып қалды",
  "Пуск и Магазин": "Бастау және Дүкен",
  "меню не открывается": "мәзір ашылмайды",
  "Отчёт для мастера": "Шеберге арналған есеп",
  "всё о компьютере в одном файле": "компьютер туралы бәрі бір файлда",
  "Отменить изменения": "Өзгерістерді болдырмау",
  "всё, что Syswell сделал сегодня": "Syswell бүгін жасағанның бәрі",
  "Перезагрузить": "Қайта жүктеу",
  "решает много мелких проблем": "көптеген ұсақ мәселелерді шешеді",
  "Режим Pro": "Pro режимі",
  "Все инструменты Syswell. Нажмите «Быстрая диагностика», чтобы проверить систему: результаты появятся ниже.": "Syswell-дің барлық құралдары. Жүйені тексеру үшін «Жылдам диагностика» түймесін басыңыз: нәтижелер төменде шығады.",
  "Система": "Жүйе",
  "Процессор и память": "Процессор және жад",
  "Системный диск": "Жүйелік диск",
  "Время работы без перезагрузки": "Қайта жүктеусіз жұмыс уақыты",
  "Права программы": "Бағдарлама құқықтары",
  "winget / служба печати": "winget / басып шығару қызметі",
  "Результаты диагностики": "Диагностика нәтижелері",
  "Инструменты": "Құралдар",
  "Быстрая диагностика": "Жылдам диагностика",
  "только проверка, ничего не меняет": "тек тексеру, ештеңе өзгертпейді",
  "Полное обслуживание": "Толық қызмет көрсету",
  "SFC, DISM, проверка диска": "SFC, DISM, дискіні тексеру",
  "Отчёты в Telegram": "Telegram-ға есептер",
  "оценка ПК и итоги сети в телефон": "ДК бағасы мен желі қорытындысы телефонға",
  "вернуть ПК к утреннему состоянию": "ДК-ны таңғы күйіне қайтару",
  "Тема и язык": "Тақырып және тіл",
  "светлая или тёмная, RU / KZ / EN": "ашық немесе қараңғы, RU / KZ / EN",
  "Сетевое обслуживание": "Желілік қызмет көрсету",
  "починить все ПК в сети по IP": "желідегі барлық ДК-ны IP бойынша жөндеу",
  "Стресс-тест": "Стресс-тест",
  "процессор, память, видеокарта, диск": "процессор, жад, бейнекарта, диск",
  "Монитор": "Монитор",
  "нагрузка и температура": "жүктеме және температура",
  "Проверить интернет": "Интернетті тексеру",
  "DNS, шлюз, прокси": "DNS, шлюз, прокси",
  "Точка восстановления": "Қалпына келтіру нүктесі",
  "создать сейчас": "қазір жасау",
  "Активация": "Белсендіру",
  "Windows и Office": "Windows және Office",
  "Устройства": "Құрылғылар",
  "ошибки драйверов": "драйвер қателері",
  "Сведения о ПК": "ДК туралы мәлімет",
  "серийный номер, гарантия": "сериялық нөмір, кепілдік",
  "Копия драйверов": "Драйверлер көшірмесі",
  "на Рабочий стол": "Жұмыс үстеліне",
  "Базовые программы": "Негізгі бағдарламалар",
  "7-Zip, VLC, PDF и библиотеки": "7-Zip, VLC, PDF және кітапханалар",
  "Обновить программы": "Бағдарламаларды жаңарту",
  "все через winget": "барлығы winget арқылы",
  "Проверка раз в неделю": "Аптасына бір рет тексеру",
  "включить или выключить": "қосу немесе өшіру",
  "Обновление Syswell": "Syswell жаңартуы",
  "есть ли новая версия": "жаңа нұсқа бар ма",
  "Копировать отчёт": "Есепті көшіру",
  "результаты в буфер обмена": "нәтижелер алмасу буферіне",
  "Сохранить отчёт": "Есепті сақтау",
  "результаты в файл": "нәтижелер файлға",
  "Мастера: шаг за шагом под частую жалобу": "Шеберлер: жиі шағым бойынша қадаммен",
  "ПК тормозит": "ДК баяу",
  "мастер по шагам": "қадамдық шебер",
  "Не печатает": "Басып шығармайды",
  "Не обновляется Windows": "Windows жаңармайды",
  "Не работает «Пуск»": "«Бастау» жұмыс істемейді",
  "Мало места": "Орын аз",
  "Синий экран": "Көк экран",
  "Выберите действие и нажмите «Запустить». Под каждым действием написано простыми словами, что оно делает, нужны ли права администратора и насколько оно рискованно. Результат появится в журнале внизу.": "Әрекетті таңдап, «Іске қосу» түймесін басыңыз. Әр әрекеттің астында оның не істейтіні, әкімші құқығы керек пе және қаншалықты қауіпті екені қарапайым тілмен жазылған. Нәтиже төмендегі журналда шығады.",
  "Обновления Windows": "Windows жаңартулары",
  "Показать список обновлений": "Жаңартулар тізімін көрсету",
  "Описание": "Сипаттама",
  "Установлено": "Орнатылған",
  "Кем": "Кім",
  "Номер обновления для удаления (например, KB5034441 или просто 5034441):": "Жою үшін жаңарту нөмірі (мысалы, KB5034441 немесе жай 5034441):",
  "Удалить это обновление": "Осы жаңартуды жою",
  "Создавать точку восстановления перед рискованными действиями": "Қауіпті әрекеттер алдында қалпына келтіру нүктесін жасау",
  "Пробный прогон (только показать, не выполнять)": "Сынақ (тек көрсету, орындамау)",
  "Ничего не изменит в системе: только покажет в журнале, какие команды были бы выполнены.": "Жүйеде ештеңе өзгертпейді: тек қандай командалар орындалатынын журналда көрсетеді.",
  "Поиск по названию или описанию": "Атауы немесе сипаттамасы бойынша іздеу",
  "Здесь видно, здоровы ли диски. «Healthy» - всё хорошо; «Warning» или «Unhealthy» - срочно сделайте резервную копию. Большинство проверок только читают данные.": "Мұнда дискілердің сау екенін көруге болады. «Healthy» - бәрі жақсы; «Warning» немесе «Unhealthy» - шұғыл түрде сақтық көшірме жасаңыз. Тексерулердің көбі деректерді тек оқиды.",
  "Обновить список": "Тізімді жаңарту",
  "Подробное здоровье дисков": "Дискілердің толық күйі",
  "Ошибки дисков за 14 дней": "14 күндегі диск қателері",
  "TRIM включён?": "TRIM қосулы ма?",
  "Физические диски": "Физикалық дискілер",
  "Диск": "Диск",
  "Тип": "Түрі",
  "Шина": "Шина",
  "Размер, ГБ": "Көлемі, ГБ",
  "Здоровье": "Күйі",
  "Статус": "Мәртебесі",
  "Разделы (выберите строку для действий ниже)": "Бөлімдер (төмендегі әрекеттер үшін жолды таңдаңыз)",
  "Буква": "Әріп",
  "Метка": "Белгі",
  "Файловая система": "Файлдық жүйе",
  "Свободно, ГБ": "Бос, ГБ",
  "Свободно, %": "Бос, %",
  "Проверить раздел (chkdsk /scan)": "Бөлімді тексеру (chkdsk /scan)",
  "TRIM для SSD (оптимизация)": "SSD үшін TRIM (оңтайландыру)",
  "Анализ фрагментации": "Фрагментацияны талдау",
  "Для SSD полная дефрагментация не нужна и вредна: используйте только TRIM. Для HDD полезен «Анализ фрагментации». Команда chkdsk /scan безопасна, она ничего не удаляет.": "SSD үшін толық дефрагментация қажет емес және зиянды: тек TRIM қолданыңыз. HDD үшін «Фрагментацияны талдау» пайдалы. chkdsk /scan командасы қауіпсіз, ештеңе жоймайды.",
  "Выберите принтер в списке и нажмите нужную кнопку. Самые частые проблемы: зависшая очередь (кнопка «Очистить очередь») и статус «Не в сети» (кнопка «Проверить принтер»).": "Тізімнен принтерді таңдап, қажетті түймені басыңыз. Ең жиі мәселелер: тұрып қалған кезек («Кезекті тазалау» түймесі) және «Желіде жоқ» күйі («Принтерді тексеру» түймесі).",
  "Обновить список принтеров": "Принтерлер тізімін жаңарту",
  "Проверить принтер (диагностика)": "Принтерді тексеру (диагностика)",
  "По умолчанию": "Әдепкі",
  "Состояние": "Күйі",
  "Порт": "Порт",
  "IP-адрес": "IP мекенжайы",
  "Драйвер": "Драйвер",
  "Быстрые действия с выбранным принтером": "Таңдалған принтермен жылдам әрекеттер",
  "Перезапустить службу печати": "Басып шығару қызметін қайта іске қосу",
  "Очистить очередь (все принтеры)": "Кезекті тазалау (барлық принтерлер)",
  "Показать задания": "Тапсырмаларды көрсету",
  "Удалить задания этого принтера": "Осы принтердің тапсырмаларын жою",
  "Пробная страница": "Сынақ беті",
  "Сделать принтером по умолчанию": "Әдепкі принтер ету",
  "Удалить принтер": "Принтерді жою",
  "Окна Windows для выбранного принтера": "Таңдалған принтерге арналған Windows терезелері",
  "Открыть очередь печати": "Басып шығару кезегін ашу",
  "Свойства принтера": "Принтер қасиеттері",
  "Настройка печати": "Басып шығару баптаулары",
  "Принтер часто «Не в сети»? Замените порт WSD на обычный TCP/IP": "Принтер жиі «Желіде жоқ» па? WSD портын қарапайым TCP/IP портына ауыстырыңыз",
  "Порты WSD автоматически обнаруживают принтер и часто «слетают». Укажите IP-адрес принтера (посмотрите на экране принтера или в настройках роутера) и нажмите кнопку. Нужны права администратора.": "WSD порттары принтерді өздігінен табады және жиі ажырайды. Принтердің IP мекенжайын көрсетіп (принтер экранынан немесе роутер баптауларынан қараңыз), түймені басыңыз. Әкімші құқығы қажет.",
  "IP-адрес принтера:": "Принтердің IP мекенжайы:",
  "Заменить порт на TCP/IP": "Портты TCP/IP-ге ауыстыру",
  "Добавить сетевой принтер по IP-адресу": "IP мекенжайы бойынша желілік принтер қосу",
  "Драйвер должен быть уже установлен в системе (список ниже). Если его нет - сначала нажмите «Установить драйвер из папки» и укажите распакованный драйвер производителя. Нужны права администратора.": "Драйвер жүйеде орнатылған болуы керек (төмендегі тізім). Жоқ болса, алдымен «Драйверді қалтадан орнату» түймесін басып, өндірушінің ашылған драйверін көрсетіңіз. Әкімші құқығы қажет.",
  "Имя принтера:": "Принтер атауы:",
  "IP-адрес:": "IP мекенжайы:",
  "Драйвер:": "Драйвер:",
  "Добавить принтер": "Принтер қосу",
  "Установить драйвер из папки...": "Драйверді қалтадан орнату...",
  "Обновить список драйверов": "Драйверлер тізімін жаңарту",
  "Окна Windows для печати": "Басып шығаруға арналған Windows терезелері",
  "Устройства и принтеры": "Құрылғылар мен принтерлер",
  "Параметры: принтеры и сканеры": "Параметрлер: принтерлер мен сканерлер",
  "Драйверы принтеров (удаление)": "Принтер драйверлері (жою)",
  "Порты принтеров": "Принтер порттары",
  "Управление печатью (Pro)": "Басып шығаруды басқару (Pro)",
  "Службы (Диспетчер печати)": "Қызметтер (Басып шығару диспетчері)",
  "Справочник кодов ошибок печати": "Басып шығару қате кодтарының анықтамалығы",
  "Проверяю winget...": "winget тексерілуде...",
  "Проверить / починить winget": "winget тексеру / жөндеу",
  "Обновить все программы": "Барлық бағдарламаларды жаңарту",
  "Тихая установка (без окон)": "Үнсіз орнату (терезелерсіз)",
  "Для кого:": "Кім үшін:",
  "Только для меня": "Тек мен үшін",
  "Для всех (нужен админ)": "Барлығы үшін (әкімші керек)",
  "  Поиск  ": "  Іздеу  ",
  "Найти": "Табу",
  "Название программы, например: 7zip, firefox, vlc": "Бағдарлама атауы, мысалы: 7zip, firefox, vlc",
  "Программа": "Бағдарлама",
  "ID (для установки)": "ID (орнату үшін)",
  "Версия": "Нұсқа",
  "Источник": "Дереккөз",
  "Установить отмеченные": "Белгіленгендерді орнату",
  "Только скачать установщики...": "Тек орнатқыштарды жүктеу...",
  "Подробнее о выбранной": "Таңдалған туралы толығырақ",
  "  Каталог (готовые списки)  ": "  Каталог (дайын тізімдер)  ",
  "Поиск по названию, ID или описанию": "Атауы, ID немесе сипаттамасы бойынша іздеу",
  "Готовые наборы:": "Дайын жиынтықтар:",
  "Сисадмин": "Жүйелік әкімші",
  "Диагностика железа": "Жабдық диагностикасы",
  "Сеть": "Желі",
  "Библиотеки (VC++, .NET, DirectX)": "Кітапханалар (VC++, .NET, DirectX)",
  "Разработка": "Әзірлеу",
  "Снять все отметки": "Барлық белгілерді алу",
  "Категория": "Санат",
  "Программа и назначение": "Бағдарлама және мақсаты",
  "  Установленные и обновления  ": "  Орнатылғандар және жаңартулар  ",
  "Показать установленные": "Орнатылғандарды көрсету",
  "Показать доступные обновления": "Қолжетімді жаңартуларды көрсету",
  "Доступно": "Қолжетімді",
  "Обновить отмеченные": "Белгіленгендерді жаңарту",
  "Удалить отмеченные": "Белгіленгендерді жою",
  "Закрепить версию (не обновлять)": "Нұсқаны бекіту (жаңартпау)",
  "Отмеченные программы не будут предлагаться к обновлению, пока вы сами не снимете закрепление.": "Белгіленген бағдарламалар бекітуді өзіңіз алмайынша жаңартуға ұсынылмайды.",
  "Снять закрепление": "Бекітуді алу",
  "Сохранить список в файл...": "Тізімді файлға сақтау...",
  "Установить всё из файла...": "Файлдан барлығын орнату...",
  "Введите код (например, 0x80070005 или 1603) или слово из сообщения. Можно вставить весь текст ошибки в поле внизу - программа найдёт в нём коды.": "Кодты (мысалы, 0x80070005 немесе 1603) немесе хабардағы сөзді енгізіңіз. Қатенің бүкіл мәтінін төмендегі өріске қоюға болады - бағдарлама ондағы кодтарды табады.",
  "Код или слово": "Код немесе сөз",
  "Группа": "Топ",
  "Код / сообщение": "Код / хабар",
  "Что значит": "Нені білдіреді",
  "Что делать": "Не істеу керек",
  "Вставьте сюда текст ошибки или вывод команды:": "Қате мәтінін немесе команда нәтижесін осында қойыңыз:",
  "Найти коды и подсказки": "Кодтар мен кеңестерді табу",
  "Этот компьютер становится главным. На каждом ПК Syswell установится сам, проверит систему, исправит найденное, поставит драйверы и программы, починит печать, проверит диски и пришлёт отчёт сюда. Подходит для класса, офиса или всей школы (сотни ПК, по очереди партиями).": "Бұл компьютер басты болады. Әр ДК-да Syswell өзі орнатылып, жүйені тексереді, табылғанды түзетеді, драйверлер мен бағдарламаларды орнатады, басып шығаруды жөндейді, дискілерді тексеріп, есепті осында жібереді. Сыныпқа, кеңсеге немесе бүкіл мектепке (жүздеген ДК, топтап кезекпен) жарайды.",
  "1. Компьютеры находятся автоматически при открытии раздела. Чтобы разделить их по кабинетам, напишите в начале строки название группы с двоеточием, например: «Кабинет 12: 192.168.1.10-40».": "1. Бөлім ашылғанда компьютерлер өздігінен табылады. Оларды кабинеттерге бөлу үшін жол басына топ атауын қос нүктемен жазыңыз, мысалы: «Кабинет 12: 192.168.1.10-40».",
  "Обслужить:": "Қызмет көрсету:",
  "Искать снова": "Қайта іздеу",
  "Повторить поиск компьютеров в сети этого ПК.": "Осы ДК желісіндегі компьютерлерді қайта іздеу.",
  "Как подготовить ПК": "ДК-ны қалай дайындау керек",
  "2. Учётная запись администратора, которая подходит ко всем ПК (доменная, например SCHOOL\\admin, или одинаковая локальная, например .\\Администратор). Пустое поле: вход под текущим пользователем. Пароль запоминается в зашифрованном виде.": "2. Барлық ДК-ға жарайтын әкімші тіркелгісі (домендік, мысалы SCHOOL\\admin, немесе бірдей жергілікті, мысалы .\\Әкімші). Бос өріс: ағымдағы пайдаланушымен кіру. Құпиясөз шифрланған түрде сақталады.",
  "Логин:": "Логин:",
  "Пароль:": "Құпиясөз:",
  "3. Что сделать на каждом ПК (диагностика, проверка дисков, инвентаризация и отчёт выполняются всегда)": "3. Әр ДК-да не істеу керек (диагностика, дискілерді тексеру, түгендеу және есеп әрқашан орындалады)",
  "Исправить Windows (очистка, время, DNS, Защитник, DISM + SFC)": "Windows жөндеу (тазалау, уақыт, DNS, Defender, DISM + SFC)",
  "Установить драйверы из интернета": "Драйверлерді интернеттен орнату",
  "Починить печать": "Басып шығаруды жөндеу",
  "Обновить все программы (winget)": "Барлық бағдарламаларды жаңарту (winget)",
  "Установить программы:": "Бағдарламаларды орнату:",
  "Идентификаторы winget через пробел (их видно в разделе «Программы (winget)»).": "winget идентификаторлары бос орын арқылы («Бағдарламалар (winget)» бөлімінде көрінеді).",
  "Сначала включить выключенные ПК (Wake-on-LAN)": "Алдымен өшірулі ДК-ны қосу (Wake-on-LAN)",
  "Выключить ПК после обслуживания": "Қызмет көрсеткеннен кейін ДК-ны өшіру",
  "Обслуживать одновременно не больше": "Бір уақытта ең көбі",
  "ПК (остальные ждут своей очереди)": "ДК қызмет көрсету (қалғандары кезек күтеді)",
  "Запустить обслуживание": "Қызмет көрсетуді бастау",
  "Установить / обновить Syswell на всех ПК": "Барлық ДК-ға Syswell орнату / жаңарту",
  "Копирует этот Syswell.exe в C:\\Program Files\\Syswell на каждом ПК и добавляет ярлык в меню «Пуск».": "Осы Syswell.exe файлын әр ДК-дағы C:\\Program Files\\Syswell қалтасына көшіріп, «Бастау» мәзіріне белгіше қосады.",
  "Папка с отчётами": "Есептер қалтасы",
  "Сводка": "Жиынтық",
  "Инвентаризация (Excel)": "Түгендеу (Excel)",
  "4. Расписание: Syswell сам откроется на этом ПК и обслужит компьютеры с этими настройками (этот ПК должен быть включён, вход в Windows выполнен).": "4. Кесте: Syswell осы ДК-да өзі ашылып, компьютерлерге осы баптаулармен қызмет көрсетеді (бұл ДК қосулы және Windows-қа кіру орындалған болуы керек).",
  "Понедельник": "Дүйсенбі",
  "Вторник": "Сейсенбі",
  "Среда": "Сәрсенбі",
  "Четверг": "Бейсенбі",
  "Пятница": "Жұма",
  "Суббота": "Сенбі",
  "Воскресенье": "Жексенбі",
  "Каждый день": "Күн сайын",
  "в": "сағат",
  "Включить расписание": "Кестені қосу",
  "Компьютер": "Компьютер",
  "Ход": "Барысы",
  "Закончит": "Аяқталады",
  "Оценка": "Баға",
  "Отчёт": "Есеп",
  "Двойной щелчок по строке открывает отчёт этого ПК. На каждом обслуживаемом ПК в углу экрана видно окно Syswell с этапом и оставшимся временем, пользователь может продолжать работу. Полное обслуживание одного ПК занимает 20-60 минут.": "Жолды екі рет басу сол ДК есебін ашады. Әр ДК-да экран бұрышында Syswell терезесі кезең мен қалған уақытты көрсетеді, пайдаланушы жұмысын жалғастыра алады. Бір ДК-ға толық қызмет көрсету 20-60 минут алады.",
  "Выберите команду в списке и нажмите «Запустить» - она откроется так же, как из окна «Выполнить». Команды со значками &lt;...&gt; требуют подстановки своих значений: их можно только скопировать.": "Тізімнен команданы таңдап, «Іске қосу» түймесін басыңыз - ол «Орындау» терезесіндегідей ашылады. &lt;...&gt; белгілері бар командаларға өз мәндеріңізді қою керек: оларды тек көшіруге болады.",
  "Команда или описание": "Команда немесе сипаттама",
  "Команда": "Команда",
  "Что открывает": "Нені ашады",
  "Раздел": "Бөлім",
  "Запустить": "Іске қосу",
  "Запустить от администратора": "Әкімші ретінде іске қосу",
  "Копировать команду": "Команданы көшіру",
  "Отменить это действие": "Осы әрекетті болдырмау",
  "Журнал выполнения": "Орындау журналы",
  "Остановить": "Тоқтату",
  "Папка журналов": "Журналдар қалтасы",
  "Копировать": "Көшіру",
  "Сообщить об ошибке": "Қате туралы хабарлау",
  "Очистить": "Тазалау",
  "Готово к работе.": "Жұмысқа дайын.",
  "Режим: простой. Большие кнопки и только безопасные действия.": "Режим: қарапайым. Үлкен түймелер және тек қауіпсіз әрекеттер.",
  "Перейти в режим Pro (администратор)": "Pro режиміне өту (әкімші)",
  "Режим: Pro. Доступны все инструменты.": "Режим: Pro. Барлық құралдар қолжетімді.",
  "Перейти в простой режим": "Қарапайым режимге өту",
  "Диагностика (только чтение, ничего не меняет)": "Диагностика (тек оқу, ештеңе өзгертпейді)",
  "Системные файлы и обновления Windows": "Жүйелік файлдар және Windows жаңартулары",
  "Сеть и скачивание": "Желі және жүктеу",
  "Очистка и ускорение": "Тазалау және жеделдету",
  "Настройки Windows": "Windows баптаулары",
  "Перезагрузка и завершение работы": "Қайта жүктеу және жұмысты аяқтау",
  "Скорость интернета": "Интернет жылдамдығы",
  "Wi-Fi, скорость и где проблема": "Wi-Fi, жылдамдық және мәселе қайда",
  "Копия моих файлов": "Файлдарымның көшірмесі",
  "документы и фото на флешку": "құжаттар мен фото флешкаға",
  "Подпись программы": "Бағдарлама қолтаңбасы",
  "чтобы Windows и антивирус доверяли": "Windows пен антивирус сенуі үшін",
  "Значок у часов": "Сағат жанындағы белгіше",
  "следить за ПК в фоне": "ДК-ны фонда бақылау",
  "Установить на этот ПК": "Осы ДК-ға орнату",
  "ярлыки и автообновление": "белгішелер және автожаңарту",
  "Ученический режим: убрать с рабочего стола и из загрузок учётных записей": "Оқушы режимі: тіркелгілердің жұмыс үстелі мен жүктеулерін тазалау",
  "ученик*, student*": "ученик*, student*",
  "Имена учётных записей через запятую, можно со звёздочкой. Файлы не удаляются сразу: 14 дней они хранятся в C:\\ProgramData\\Syswell\\cleaned на каждом ПК.": "Тіркелгі атаулары үтір арқылы, жұлдызшамен болады. Файлдар бірден жойылмайды: әр ДК-да 14 күн C:\\ProgramData\\Syswell\\cleaned қалтасында сақталады.",
  "Поставить принтер своего кабинета (строки «Группа = IP принтера» или «Группа = \\\\сервер\\принтер», «* = ...» для всех)": "Өз кабинетінің принтерін орнату (жолдар «Топ = принтер IP» немесе «Топ = \\\\сервер\\принтер», барлығына «* = ...»)",
  "Кабинет 12 = 192.168.1.200": "Кабинет 12 = 192.168.1.200",
  "Быстрые команды (выделенные в таблице ПК, иначе выбранная группа):": "Жылдам командалар (кестеде белгіленген ДК, әйтпесе таңдалған топ):",
  "Выключить": "Өшіру",
  "Отменить выключение": "Өшіруді болдырмау",
  "Урок окончен, сохраните работу": "Сабақ аяқталды, жұмысыңызды сақтаңыз",
  "Отправить сообщение на экран": "Экранға хабар жіберу",
  "История обслуживания": "Қызмет көрсету тарихы",
  "Включить веб-панель (смотреть с телефона)": "Веб-панельді қосу (телефоннан көру)",
  "Отчёт для руководства (PDF)": "Басшылыққа есеп (PDF)",
  "Одна страница для директора: сколько ПК в порядке, что сломано и что нужно купить или заменить.": "Директорға бір бет: қанша ДК жақсы, не бұзылған және нені сатып алу не ауыстыру керек.",
  "Принимать сообщения о проблемах от ПК": "ДК-дан ақаулар туралы хабарларды қабылдау",
  "На каждом ПК в значке Syswell у часов появится «Сообщить о проблеме». Сообщение со снимком экрана придёт сюда и в Telegram.": "Әр ДК-да сағат жанындағы Syswell белгісінде «Ақау туралы хабарлау» пайда болады. Скриншоты бар хабар осында және Telegram-ға келеді.",
  "Сообщения о проблемах": "Ақаулар туралы хабарлар",
  "Восстановление при загрузке": "Жүктелу кезінде қалпына келтіру",
  "если Windows не запускается": "Windows іске қосылмаса",
  "Сетевая загрузка": "Желі арқылы жүктеу",
  "Recovery и переустановка по сети": "Желі арқылы қалпына келтіру және қайта орнату",
  "ЭЦП, eGov и школа": "ЭЦҚ, eGov және мектеп",
  "NCALayer, сертификаты НУЦ, Kundelik": "NCALayer, ҰКО сертификаттары, Kundelik",
  "Что-то не работает": "Бірдеңе істемейді",
  "тормозит, нет интернета, принтер...": "баяу, интернет жоқ, принтер...",
  "Настройки": "Баптаулар",
  "тема, язык, стресс-тест, подпись": "тақырып, тіл, стресс-тест, қолтаңба",
  "Выберите, что случилось. Syswell пойдёт по шагам от простого к сложному и после каждого шага спросит, помогло ли.": "Не болғанын таңдаңыз. Syswell қарапайымнан күрделіге қарай қадаммен жүріп, әр қадамнан кейін көмектесті ме деп сұрайды.",
  "Просто перезагрузить компьютер": "Компьютерді қайта іске қосу",
  "Дополнительно": "Қосымша",
  "Не работает «Пуск» или Магазин": "«Бастау» немесе Дүкен істемейді",
  "Мало места на диске": "Дискіде орын аз",
  "Синий экран или внезапные перезагрузки": "Көк экран немесе кенет қайта жүктелу",
  "Да": "Иә",
  "Нет": "Жоқ",
  "Отмена": "Болдырмау",
  "Тема, язык, анимация, крупный шрифт": "Тақырып, тіл, анимация, ірі қаріп"
 },
 "actions_en": {
  "net-diag": [
   "Check internet and DNS",
   "Checks step by step: network adapter, link to the router, internet, DNS and the HTTPS port. At the end it says in plain words where the problem is."
  ],
  "events-errors": [
   "Show recent Windows errors",
   "Shows serious errors from the «System» log for 3 days. The source name and code make it easier to find the cause."
  ],
  "bsod-trace": [
   "Find traces of blue screens and sudden restarts",
   "Looks for Kernel-Power 41 events (sudden restart) and dump files for 30 days. The BSOD code can then be looked up in the «Error reference»."
  ],
  "services-health": [
   "Check key Windows services",
   "Shows the state of services needed for updates, network, printing and installing programs."
  ],
  "startup-list": [
   "Show what starts with Windows",
   "List of startup programs. Unneeded programs slow down sign-in."
  ],
  "big-files": [
   "Find the largest files in the user profile",
   "Shows the 20 largest files in your user folder: helps understand where the space went."
  ],
  "proxy-show": [
   "Show proxy settings",
   "A wrong proxy is a common reason for «nothing downloads» and «no updates». Shows the system and user proxy."
  ],
  "devices-problems": [
   "Find devices with driver errors",
   "Shows hardware with a problem: no driver, broken driver or a disabled device. A common reason for «no sound / Wi-Fi / camera»."
  ],
  "net-connections": [
   "Show which programs are using the internet now",
   "Active network connections and the programs that opened them. Helps find what «eats» the internet or spot a suspicious program."
  ],
  "battery-report": [
   "Laptop battery report",
   "Creates the Windows battery report: design and current capacity (wear) and charge history. It opens in the browser and is saved on the Desktop. Empty on a desktop PC without a battery."
  ],
  "license-check": [
   "Check Windows and Office activation (genuine or pirated)",
   "Shows whether Windows and Microsoft Office are activated and how: OEM, retail or digital license, Microsoft 365 subscription or corporate KMS. Looks for traces of activators (KMSAuto, KMSpico, AAct and similar), which often contain viruses. Changes nothing."
  ],
  "virus-quick": [
   "Quick virus scan (Windows Defender)",
   "Runs a quick scan with the built-in antivirus: memory, startup and system folders. Defender neutralizes threats itself. Takes 2-10 minutes."
  ],
  "suspicious-check": [
   "Find suspicious settings (hosts, proxy, browsers, startup)",
   "Checks places that viruses and adware change: hosts file, proxy, DNS, forced browser extensions and start pages, unsigned startup programs, scheduled tasks and antivirus exclusions. Read only."
  ],
  "hardware-info": [
   "PC information (model, serial number, components)",
   "Shows the model and serial number, CPU, memory, graphics card, disks, network and battery, plus a link to check the manufacturer warranty."
  ],
  "clean-scan": [
   "Count how much space can be freed",
   "Counts temporary files, update cache, error reports, browser cache and the Recycle Bin. Deletes nothing."
  ],
  "drivers-backup": [
   "Save a copy of all drivers to the Desktop",
   "Copies installed third-party drivers (graphics, sound, Wi-Fi, printers) to a folder on the Desktop. Useful after reinstalling Windows: the folder contains instructions on how to restore them."
  ],
  "memtest": [
   "Check memory (RAM) on restart",
   "Opens the built-in Windows Memory Diagnostic. It offers to restart and checks memory before Windows starts (10-20 minutes). Helps with blue screens and random freezes."
  ],
  "sfc": [
   "Check and repair system files (SFC)",
   "Checks protected Windows files and replaces damaged ones. Safe. Run it for strange errors and slowness."
  ],
  "dism-check": [
   "Check the component store (DISM)",
   "Check only (changes nothing): whether the store Windows uses to repair files is damaged."
  ],
  "dism-restore": [
   "Full system file repair (DISM + SFC)",
   "First repairs the component store (downloads reference files from the internet), then runs SFC. Helps when plain SFC could not fix it. Needs internet."
  ],
  "chkdsk-scan": [
   "Check the C: drive file system (CHKDSK /scan)",
   "Online check of file system errors without stopping work. Deletes nothing."
  ],
  "wmi-verify": [
   "Check the WMI database",
   "Checks the WMI repository. «RPC server unavailable» errors and empty system data are often related to it."
  ],
  "wu-reset": [
   "Reset Windows Update",
   "Stops update services, renames the update cache (SoftwareDistribution and catroot2) and starts the services again. Fixes «update stuck», errors 0x80070002, 0x8024xxxx. Restart the PC afterwards."
  ],
  "services-fix": [
   "Turn on disabled important services",
   "If important services (updates, BITS, installer, printing, WMI) are disabled, nothing works. Returns their normal start type and tries to start them. Services protected by Windows may not change."
  ],
  "component-cleanup": [
   "Clean up the Windows component store (old updates)",
   "Removes old versions of system files left after updates (WinSxS folder). Frees from hundreds of megabytes to several gigabytes. Safe, but installed updates can no longer be removed afterwards."
  ],
  "netfx3": [
   "Install .NET Framework 3.5",
   "Needed by many old programs. Windows downloads the component from the internet."
  ],
  "reregister-apps": [
   "Re-register built-in Windows apps",
   "Fixes broken Start, Settings, Store, Calculator. Red errors for some system packages are normal. Takes a while."
  ],
  "gpupdate": [
   "Update group policies",
   "Forces group policies to apply (useful on domain computers)."
  ],
  "updates-list": [
   "Show installed Windows updates",
   "List of installed updates (KB) with install date, newest first. Useful before removing a problem update («Windows updates» section above on this tab)."
  ],
  "defender-update": [
   "Update Defender signatures and run a quick scan",
   "Updates Microsoft Defender signatures and starts a quick scan. If a third-party antivirus is installed, Defender may be turned off."
  ],
  "winget-fix": [
   "Fix downloading programs via winget",
   "Checks that winget is installed, registers it if needed, resets and updates package sources. Fixes «Failed to update source», 0x8a15000f."
  ],
  "dns-flush": [
   "Clear DNS cache",
   "Helps when a website «does not open» after an address or DNS change."
  ],
  "time-sync": [
   "Synchronize time",
   "Wrong date and time break HTTPS, certificates, downloads and updates."
  ],
  "net-prepare": [
   "Prepare this PC for network maintenance",
   "Once on each PC that will be serviced from the main computer: allows file sharing in the firewall, turns on server and remote task services, allows administrator sign-in over the network (LocalAccountTokenFilterPolicy)."
  ],
  "net-reset": [
   "Reset network (Winsock, IP, WinHTTP proxy, DNS)",
   "Fixes «network is there but no internet», consequences of VPN and viruses. Restart required. Saved adapter IP settings may be reset."
  ],
  "dns-public": [
   "Set public DNS (8.8.8.8 and 1.1.1.1)",
   "If the provider DNS does not resolve addresses, websites do not open but ping 8.8.8.8 works, this helps. You can undo it with «Undo this action» right after: it returns exactly the previous addresses."
  ],
  "dns-auto": [
   "Return automatic DNS",
   "Returns automatic DNS (from the router or provider)."
  ],
  "proxy-user-off": [
   "Turn off the user proxy",
   "Turns off the proxy in internet settings for your user. On work PCs with a corporate proxy this may cut internet access. Can be undone with «Undo this action»."
  ],
  "unblock-downloads": [
   "Remove the «file from the internet» block from Downloads",
   "Installers marked «from the internet» trigger SmartScreen windows and blocks. Removes the mark from ALL files in Downloads and subfolders. Warning: Windows and Office will stop warning about dangerous files from this folder. Run only if you trust all downloaded files."
  ],
  "firewall-reset": [
   "Reset Windows Firewall to defaults",
   "Removes all firewall rules added by programs and you and restores the defaults. Fixes «program cannot reach the network». The current rules are saved to a file first; undo with «Undo this action». Some programs will ask for network access again."
  ],
  "temp-clean": [
   "Clean temporary files",
   "Deletes the user's temporary files (and system ones when run as administrator). Busy files are skipped. Frees space."
  ],
  "clean-registry": [
   "Clean registry (with rollback)",
   "Removes broken uninstall entries from the registry after exporting a .reg backup to the Desktop. Needs administrator rights for HKLM."
  ],
  "icon-cache": [
   "Reset icon cache",
   "Fixes blank or wrong icons. Explorer restarts (the taskbar disappears for a second)."
  ],
  "explorer-restart": [
   "Restart Explorer",
   "Helps when the desktop or taskbar freezes. If the taskbar does not return: Ctrl+Shift+Esc, «File», «Run new task», explorer.exe."
  ],
  "store-reset": [
   "Reset Microsoft Store cache",
   "If the Store does not open or download apps. An empty window opens, then the Store. This is normal."
  ],
  "highperf": [
   "Turn on the «High performance» power plan",
   "Maximum speed at the cost of more power use. On laptops it shortens battery life. Undo with «Undo this action»."
  ],
  "hibernate-off": [
   "Turn off hibernation (frees several GB)",
   "Deletes hiberfil.sys. Also turns off «fast startup». Undo with «Undo this action» (runs powercfg -h on)."
  ],
  "restore-point": [
   "Create a restore point",
   "Do it before risky changes. By default Windows creates a point no more than once a day."
  ],
  "show-ext": [
   "Show file extensions and hidden files",
   "Extensions (.exe, .pdf) protect against fake files. Explorer restarts. Undo with «Undo this action»."
  ],
  "classic-menu": [
   "Windows 11: classic context menu",
   "Removes «Show more options» from the right-click menu. Windows 11 only. Undo is the next action."
  ],
  "classic-menu-undo": [
   "Windows 11: new context menu",
   "Undoes the previous action: returns the new Windows 11 context menu with «Show more options»."
  ],
  "unlock-tools": [
   "Unlock regedit, Task Manager and command prompt",
   "Resets the DisableRegistryTools, DisableTaskMgr, DisableCMD bans (left by viruses or policies). If the ban comes back, look for malware or a group policy."
  ],
  "printer-restart-spooler": [
   "Restart the print service",
   "Stops and starts the print service (Spooler). Often fixes stuck printing without deleting jobs."
  ],
  "printer-clear-queue": [
   "Clear the print queue (all printers)",
   "Stops the print service, deletes stuck jobs of all printers and starts the service again. Deleted documents must be printed again."
  ],
  "undo-today": [
   "Undo all Syswell changes made today",
   "Returns Windows to the state before the first change Syswell made today (by a restore point). The PC restarts. Documents, photos and other personal files are not affected, but programs installed today may disappear."
  ],
  "reboot-now": [
   "Restart the computer now",
   "Restarts the computer in 30 seconds: enough time to change your mind. Save your work first. Can be cancelled with «Undo this action» before 30 seconds pass."
  ]
 },
 "actions_kk": {
  "net-diag": [
   "Интернет пен DNS-ті тексеру",
   "Қадаммен тексереді: желі адаптері, роутермен байланыс, интернет, DNS және HTTPS порты. Соңында мәселенің қайда екенін қарапайым тілмен айтады."
  ],
  "events-errors": [
   "Windows-тың соңғы қателерін көрсету",
   "«Жүйе» журналындағы соңғы 3 күндегі елеулі қателерді көрсетеді. Дереккөз атауы мен коды бойынша себепті табу оңай."
  ],
  "bsod-trace": [
   "«Көк экран» және кенет қайта жүктелу іздерін табу",
   "30 күндегі Kernel-Power 41 оқиғаларын (ДК кенет қайта жүктелді) және дамп файлдарын іздейді. BSOD кодын кейін «Қателер анықтамалығынан» табуға болады."
  ],
  "services-health": [
   "Windows-тың негізгі қызметтерін тексеру",
   "Жаңартулар, желі, басып шығару және бағдарлама орнату үшін қажет қызметтердің күйін көрсетеді."
  ],
  "startup-list": [
   "Windows-пен бірге не іске қосылатынын көрсету",
   "Автожүктеу бағдарламаларының тізімі. Артық бағдарламалар жүйеге кіруді баяулатады."
  ],
  "big-files": [
   "Пайдаланушы профиліндегі ең үлкен файлдарды табу",
   "Сіздің қалтаңыздағы ең үлкен 20 файлды көрсетеді: орынның қайда кеткенін түсінуге көмектеседі."
  ],
  "proxy-show": [
   "Прокси баптауларын көрсету",
   "Қате прокси - «жүктелмейді» және «жаңармайды» мәселесінің жиі себебі. Жүйелік және пайдаланушы проксиін көрсетеді."
  ],
  "devices-problems": [
   "Драйвер қателері бар құрылғыларды табу",
   "Windows мәселе көріп тұрған жабдықты көрсетеді: драйвер жоқ, бұзылған немесе құрылғы өшірулі. «Дыбыс / Wi-Fi / камера жұмыс істемейді» жағдайының жиі себебі."
  ],
  "net-connections": [
   "Қазір интернетке шығып жатқан бағдарламаларды көрсету",
   "Белсенді желі қосылымдары және оларды ашқан бағдарламалар. Интернетті не «жейтінін» немесе күдікті бағдарламаны табуға көмектеседі."
  ],
  "battery-report": [
   "Ноутбук батареясы туралы есеп",
   "Windows батарея есебін жасайды: зауыттық және ағымдағы сыйымдылық (тозу), зарядтау тарихы. Есеп браузерде ашылып, Жұмыс үстеліне сақталады. Батареясыз ДК-да бос болады."
  ],
  "license-check": [
   "Windows және Office белсендіруін тексеру (лицензия немесе пираттық)",
   "Windows пен Microsoft Office белсендірілген бе және қалай: OEM, бөлшек немесе цифрлық лицензия, Microsoft 365 жазылымы немесе корпоративтік KMS. Жиі вирус болатын активаторлардың (KMSAuto, KMSpico, AAct т.б.) іздерін іздейді. Ештеңе өзгертпейді."
  ],
  "virus-quick": [
   "Вирустарға жылдам тексеру (Windows Defender)",
   "Кірістірілген антивируспен жылдам тексеру: жад, автожүктеу және жүйелік қалталар. Табылған қауіптерді Defender өзі залалсыздандырады. 2-10 минут."
  ],
  "suspicious-check": [
   "Күдікті баптауларды табу (hosts, прокси, браузерлер, автожүктеу)",
   "Вирустар мен жарнамалық бағдарламалар өзгертетін жерлерді тексереді: hosts файлы, прокси, DNS, браузерлердің мәжбүрлі кеңейтімдері мен бастапқы беттері, қолтаңбасыз автожүктеу, жоспарлағыш тапсырмалары және антивирус ерекшеліктері. Тек оқу."
  ],
  "hardware-info": [
   "Компьютер туралы мәлімет (модель, сериялық нөмір, жабдық)",
   "Модель мен сериялық нөмірді, процессорды, жадты, бейнекартаны, дискілерді, желі мен батареяны, сондай-ақ өндірушінің кепілдігін тексеру сілтемесін көрсетеді."
  ],
  "clean-scan": [
   "Қанша орын босатуға болатынын есептеу",
   "Уақытша файлдарды, жаңарту кэшін, қате есептерін, браузер кэшін және себетті есептейді. Ештеңе жоймайды."
  ],
  "drivers-backup": [
   "Барлық драйверлердің көшірмесін Жұмыс үстеліне сақтау",
   "Орнатылған бөгде драйверлерді (бейнекарта, дыбыс, Wi-Fi, принтерлер) Жұмыс үстеліндегі қалтаға көшіреді. Windows қайта орнатылғаннан кейін пайдалы: қалтада драйверлерді қайтару нұсқаулығы бар."
  ],
  "memtest": [
   "Жедел жадты тексеру (қайта жүктегенде)",
   "Windows жадын тексерудің кірістірілген құралын ашады. Ол ДК-ны қайта жүктеуді ұсынып, жадты Windows іске қосылғанға дейін тексереді (10-20 минут). Көк экран мен кездейсоқ қатып қалуда көмектеседі."
  ],
  "sfc": [
   "Жүйелік файлдарды тексеру және қалпына келтіру (SFC)",
   "Windows-тың қорғалған файлдарын тексеріп, бүлінгендерін ауыстырады. Қауіпсіз. Біртүрлі қателер мен баяулауда іске қосуға болады."
  ],
  "dism-check": [
   "Құрамдас бөліктер қоймасын тексеру (DISM)",
   "Тек тексеру (ештеңе өзгертпейді): Windows файлдарды қалпына келтіретін қоймада зақым бар ма."
  ],
  "dism-restore": [
   "Жүйелік файлдарды толық қалпына келтіру (DISM + SFC)",
   "Алдымен құрамдас бөліктер қоймасын қалпына келтіреді (эталондық файлдарды интернеттен жүктейді), содан кейін SFC іске қосады. Қарапайым SFC көмектеспегенде пайдалы. Интернет қажет."
  ],
  "chkdsk-scan": [
   "C: дискінің файлдық жүйесін тексеру (CHKDSK /scan)",
   "Жұмысты тоқтатпай файлдық жүйе қателерін онлайн тексеру. Ештеңе жоймайды."
  ],
  "wmi-verify": [
   "WMI дерекқорын тексеру",
   "WMI қоймасын тексереді. «RPC сервері қолжетімсіз» қателері мен жүйе туралы бос деректер жиі осыған байланысты."
  ],
  "wu-reset": [
   "Windows жаңарту орталығын қалпына келтіру",
   "Жаңарту қызметтерін тоқтатып, жаңарту кэшінің атын өзгертеді (SoftwareDistribution және catroot2) және қызметтерді қайта іске қосады. «Жаңарту тұрып қалды», 0x80070002, 0x8024xxxx қателерін емдейді. Кейін ДК-ны қайта жүктеңіз."
  ],
  "services-fix": [
   "Өшірілген маңызды қызметтерді қосу",
   "Маңызды қызметтер (жаңартулар, BITS, орнатқыш, басып шығару, WMI) өшірулі болса, ештеңе жұмыс істемейді. Олардың қалыпты іске қосылу түрін қайтарып, іске қосуға тырысады. Windows қорғайтын қызметтер өзгермеуі мүмкін."
  ],
  "component-cleanup": [
   "Windows құрамдас бөліктер қоймасын тазалау (ескі жаңартулар)",
   "Жаңартулардан кейін қалған жүйелік файлдардың ескі нұсқаларын жояды (WinSxS қалтасы). Жүздеген мегабайттан бірнеше гигабайтқа дейін босатады. Қауіпсіз, бірақ кейін орнатылған жаңартуларды жою мүмкін болмайды."
  ],
  "netfx3": [
   ".NET Framework 3.5 орнату",
   "Көптеген ескі бағдарламаларға қажет. Windows құрамдас бөлікті интернеттен жүктейді."
  ],
  "reregister-apps": [
   "Windows-тың кірістірілген қолданбаларын қайта тіркеу",
   "Жұмыс істемейтін «Бастау», «Параметрлер», Дүкен, Калькуляторды емдейді. Кейбір жүйелік пакеттерге қызыл қателер - қалыпты жағдай. Ұзақ."
  ],
  "gpupdate": [
   "Топтық саясаттарды жаңарту",
   "Топтық саясаттарды мәжбүрлі түрде қолданады (домендегі компьютерлерде мағынасы бар)."
  ],
  "updates-list": [
   "Орнатылған Windows жаңартуларын көрсету",
   "Орнатылған жаңартулар (KB) тізімі орнату күнімен, жаңадан ескіге қарай. Мәселелі жаңартуды жою алдында пайдалы (осы қойындыдағы «Windows жаңартулары» бөлімі)."
  ],
  "defender-update": [
   "Defender базасын жаңартып, жылдам тексеру жүргізу",
   "Microsoft Defender сигнатураларын жаңартып, жылдам сканерлеуді бастайды. Бөгде антивирус орнатылса, Defender өшірулі болуы мүмкін."
  ],
  "winget-fix": [
   "winget арқылы бағдарлама жүктеуді түзету",
   "winget орнатылғанын тексереді, қажет болса тіркейді, пакет дереккөздерін қалпына келтіріп жаңартады. «Failed to update source», 0x8a15000f қателерін емдейді."
  ],
  "dns-flush": [
   "DNS кэшін тазалау",
   "Мекенжай немесе DNS өзгергеннен кейін сайт «ашылмағанда» көмектеседі."
  ],
  "time-sync": [
   "Уақытты синхрондау",
   "Қате күн мен уақыт HTTPS, сертификаттар, жүктеу мен жаңартуларды бұзады."
  ],
  "net-prepare": [
   "Осы ДК-ны желі арқылы қызмет көрсетуге дайындау",
   "Басты компьютерден қызмет көрсетілетін әр ДК-да бір рет: брандмауэрде файлдарға ортақ қолжетімділікті, сервер және тапсырмаларды қашықтан басқару қызметтерін қосады, әкімшінің желі арқылы кіруіне рұқсат береді (LocalAccountTokenFilterPolicy)."
  ],
  "net-reset": [
   "Желіні қалпына келтіру (Winsock, IP, WinHTTP прокси, DNS)",
   "«Желі бар, интернет жоқ», VPN мен вирустардың салдарын емдейді. Қайта жүктеу қажет. Адаптерлердің сақталған IP баптаулары тасталуы мүмкін."
  ],
  "dns-public": [
   "Жалпыға ортақ DNS орнату (8.8.8.8 және 1.1.1.1)",
   "Провайдер DNS-і мекенжай бермесе, сайттар ашылмайды, ал ping 8.8.8.8 жұмыс істесе - бұл көмектеседі. Бірден кейін «Осы әрекетті болдырмау» түймесімен бұрынғы мекенжайларды қайтаруға болады."
  ],
  "dns-auto": [
   "Автоматты DNS қайтару",
   "DNS мекенжайларын автоматты түрде алуды қайтарады (роутерден немесе провайдерден)."
  ],
  "proxy-user-off": [
   "Пайдаланушы проксиін өшіру",
   "Сіздің пайдаланушыңыз үшін интернет баптауларындағы проксиді өшіреді. Корпоративтік проксиі бар жұмыс ДК-ларында интернетке қолжетімділік жоғалуы мүмкін. «Осы әрекетті болдырмау» түймесімен қайтаруға болады."
  ],
  "unblock-downloads": [
   "Жүктеулер қалтасынан «интернеттен келген файл» бұғатын алу",
   "«Интернеттен» белгісі бар орнатқыштар SmartScreen терезелері мен бұғаттарды тудырады. «Жүктеулер» қалтасы мен ішкі қалталардағы БАРЛЫҚ файлдардан белгіні алады. Назар аударыңыз: осыдан кейін Windows пен Office осы қалтадағы зиянды файлдар туралы ескертпейді. Барлық жүктелген файлдарға сенімді болсаңыз ғана іске қосыңыз."
  ],
  "firewall-reset": [
   "Windows брандмауэрін зауыттық баптауларға қайтару",
   "Бағдарламалар мен сіз қосқан барлық брандмауэр ережелерін жойып, стандарттыларын қайтарады. «Бағдарлама желіге шыға алмайды» мәселесін емдейді. Алдымен ағымдағы ережелер файлға сақталады, «Осы әрекетті болдырмау» түймесімен қайтаруға болады. Кейбір бағдарламалар желіге рұқсатты қайта сұрайды."
  ],
  "temp-clean": [
   "Уақытша файлдарды тазалау",
   "Пайдаланушының уақытша файлдарын (әкімші ретінде іске қосылса, жүйеліктерін де) жояды. Бос емес файлдар өткізіліп жіберіледі. Орын босатады."
  ],
  "clean-registry": [
   "Тізбені тазалау (кері қайтарумен)",
   "Бұзылған жою жазбаларын тізбеден жояды, алдымен жұмыс үстеліне .reg көшірмесін сақтайды. HKLM үшін әкімші құқығы керек."
  ],
  "icon-cache": [
   "Белгішелер кэшін тастау",
   "Бос немесе қате белгішелерді емдейді. Explorer қайта іске қосылады (тапсырмалар тақтасы бір секундқа жоғалады)."
  ],
  "explorer-restart": [
   "Explorer-ді қайта іске қосу",
   "Жұмыс үстелі немесе тапсырмалар тақтасы «қатып қалғанда» көмектеседі. Тақта қайтпаса: Ctrl+Shift+Esc, «Файл», «Жаңа тапсырманы іске қосу», explorer.exe."
  ],
  "store-reset": [
   "Microsoft Store кэшін тастау",
   "Дүкен ашылмаса немесе қолданбаларды жүктемесе. Бос терезе ашылады, содан кейін Дүкен. Бұл қалыпты."
  ],
  "highperf": [
   "«Жоғары өнімділік» қуат сұлбасын қосу",
   "Көбірек қуат жұмсау есебінен ең жоғары жылдамдық. Ноутбуктарда батареядан жұмыс уақытын азайтады. «Осы әрекетті болдырмау» түймесімен қайтаруға болады."
  ],
  "hibernate-off": [
   "Гибернацияны өшіру (бірнеше ГБ босатады)",
   "hiberfil.sys файлын жояды. Сонымен бірге «жылдам іске қосуды» өшіреді. «Осы әрекетті болдырмау» түймесімен қайтаруға болады (powercfg -h on)."
  ],
  "restore-point": [
   "Қалпына келтіру нүктесін жасау",
   "Қауіпті өзгерістер алдында жасаңыз. Windows әдепкі бойынша нүктені тәулігіне бір реттен жиі жасамайды."
  ],
  "show-ext": [
   "Файл кеңейтімдері мен жасырын файлдарды көрсету",
   "Кеңейтімдер (.exe, .pdf) файлдарды алмастырудан қорғайды. Explorer қайта іске қосылады. «Осы әрекетті болдырмау» түймесімен қайтаруға болады."
  ],
  "classic-menu": [
   "Windows 11: классикалық контекстік мәзірді қайтару",
   "Оң жақ түйме мәзіріндегі «Қосымша параметрлерді көрсету» тармағын алып тастайды. Тек Windows 11. Кері қайтару - келесі әрекет."
  ],
  "classic-menu-undo": [
   "Windows 11: жаңа контекстік мәзірді қайтару",
   "Алдыңғы әрекетті кері қайтарады: «Қосымша параметрлерді көрсету» тармағы бар Windows 11 жаңа мәзірін қайтарады."
  ],
  "unlock-tools": [
   "regedit, Тапсырмалар диспетчері және командалық жолды бұғаттан шығару",
   "DisableRegistryTools, DisableTaskMgr, DisableCMD тыйымдарын алады (вирустардан немесе саясаттардан кейін болады). Тыйым қайтса - зиянды бағдарламаны немесе топтық саясатты іздеңіз."
  ],
  "printer-restart-spooler": [
   "Басып шығару қызметін қайта іске қосу",
   "Басып шығару қызметін (Spooler) тоқтатып, қайта іске қосады. Тапсырмаларды жоймай-ақ «тұрып қалған» басып шығаруды жиі түзетеді."
  ],
  "printer-clear-queue": [
   "Басып шығару кезегін тазалау (барлық принтерлер)",
   "Басып шығару қызметін тоқтатып, барлық принтерлердің тұрып қалған тапсырмаларын жойып, қызметті қайта іске қосады. Жойылған құжаттарды қайта басып шығару керек."
  ],
  "undo-today": [
   "Syswell бүгін жасаған барлық өзгерістерді болдырмау",
   "Windows-ты Syswell бүгін жасаған алғашқы өзгеріске дейінгі күйге қайтарады (қалпына келтіру нүктесі бойынша). Компьютер қайта жүктеледі. Құжаттар, фото және басқа жеке файлдар өзгермейді, бірақ бүгін орнатылған бағдарламалар жоғалуы мүмкін."
  ],
  "reboot-now": [
   "Компьютерді қазір қайта жүктеу",
   "Компьютерді 30 секундтан кейін қайта жүктейді - ойыңызды өзгертуге уақыт жетеді. Алдымен жұмысыңызды сақтаңыз. 30 секунд өткенше «Осы әрекетті болдырмау» түймесімен болдырмауға болады."
  ]
 }
}
'@
# Меню восстановления и сборщик флешки (CP866, base64)
$script:RecoveryCmdB64 = 'QGVjaG8gb2ZmDQpyZW0gU3lzd2VsbDogoq7h4eKgra6iq6WtqKUgV2luZG93cyCopyDh4KWk6yCiruHh4qCtrqKrpa2o7yAoV2luUkUsIFdpblBFLCDj4eKgra6iruetoO8g5Kul6KqgIFdpbmRvd3MpLg0KcmVtIJCgoa7ioKXiIKGlpyBQb3dlclNoZWxsIKggLk5FVDog4q6r7KquIOHioK2koODireulIKqurKCtpOsgV2luZG93cy4NCnJlbSCI4eWupK2oqiCiIFVURi04OyCv4Kgg4aGu4KqlIOSgqasgr6XgpaqupKjg46Xi4e8goiBDUDg2NiAoqq6kqOCuoqqgIODj4eGqrqkgqq6t4a6rqCkuDQpjaGNwIDg2NiA+bnVsDQpzZXRsb2NhbCBFbmFibGVFeHRlbnNpb25zIEVuYWJsZURlbGF5ZWRFeHBhbnNpb24NCnRpdGxlIFN5c3dlbGw6IKKu4eHioK2uoqulrailIFdpbmRvd3MNCnNldCAiTUU9JX5kcDAiDQpzZXQgIlNUQU1QPSVkYXRlJV8ldGltZTp+MCw1JSINCnNldCAiU1RBTVA9JVNUQU1QOi89LSUiDQpzZXQgIlNUQU1QPSVTVEFNUDouPS0lIg0Kc2V0ICJTVEFNUD0lU1RBTVA6ID0lIg0Kc2V0ICJTVEFNUD0lU1RBTVA6Oj0tJSINCnJlbSCHoK/j4aogqKcgrqqtoCBTeXN3ZWxsIFJlY292ZXJ5OiByZWNvdmVyeS5jbWQgL2RvIISFiZGSgoiFIC93aW4gQzogL291dCAiRDpcU3lzd2VsbCIgWy9mdWxsXQ0Kc2V0ICJETz0iICYgc2V0ICJBUkdXSU49IiAmIHNldCAiT1VUPSIgJiBzZXQgIkNIS0ZVTEw9Ig0KOmFyZ3MNCmlmICIlfjEiPT0iIiBnb3RvIGFyZ3Nkb25lDQppZiAvaSAiJX4xIj09Ii9kbyIgKHNldCAiRE89JX4yIiAmIHNoaWZ0ICYgc2hpZnQgJiBnb3RvIGFyZ3MpDQppZiAvaSAiJX4xIj09Ii93aW4iIChzZXQgIkFSR1dJTj0lfjIiICYgc2hpZnQgJiBzaGlmdCAmIGdvdG8gYXJncykNCmlmIC9pICIlfjEiPT0iL291dCIgKHNldCAiT1VUPSV+MiIgJiBzaGlmdCAmIHNoaWZ0ICYgZ290byBhcmdzKQ0KaWYgL2kgIiV+MSI9PSIvZnVsbCIgKHNldCAiQ0hLRlVMTD0xIiAmIHNoaWZ0ICYgZ290byBhcmdzKQ0Kc2hpZnQgJiBnb3RvIGFyZ3MNCjphcmdzZG9uZQ0KcmVtIIbj4K2gqywgqq6vqO8gQkNEIKgg4a+g4fGtreulIOSgqavrOiDg76SurCDhIKylre4gqKuoIKIgr6CvqqUgL291dA0Kc2V0ICJCQVNFPSVNRSUiDQppZiBkZWZpbmVkIE9VVCAoDQogIG1kICIlT1VUJSIgMj5udWwNCiAgaWYgZXhpc3QgIiVPVVQlXCIgc2V0ICJCQVNFPSVPVVQlXCINCikNCnNldCAiTE9HPSVCQVNFJVN5c3dlbGxfcmVjb3ZlcnlfbG9nLnR4dCINCihlY2hvLik+PiIlTE9HJSIgMj5udWwgfHwgc2V0ICJMT0c9JVRFTVAlXFN5c3dlbGxfcmVjb3ZlcnlfbG9nLnR4dCINCnNldCAiVE1QRD0lVEVNUCUiDQppZiBub3QgZGVmaW5lZCBUTVBEIHNldCAiVE1QRD1YOlxXaW5kb3dzXFRlbXAiDQpjYWxsIDpsb2cgIj09PT09IFN5c3dlbGwgcmVjb3Zlcnk6ICVkYXRlJSAldGltZSUgPT09PT0iDQoNCnJlbSAtLS0gkqivIKego+Djp6qoOiBVRUZJIKirqCBCSU9TIC0tLQ0Kc2V0ICJGVz1CSU9TIg0KZm9yIC9mICJ0b2tlbnM9MyIgJSVBIGluICgncmVnIHF1ZXJ5IEhLTE1cU3lzdGVtXEN1cnJlbnRDb250cm9sU2V0XENvbnRyb2wgL3YgUEVGaXJtd2FyZVR5cGUgMl4+bnVsIF58IGZpbmQgIlBFRmlybXdhcmVUeXBlIicpIGRvIGlmICIlJUEiPT0iMHgyIiBzZXQgIkZXPVVFRkkiDQppZiAiJUZXJSI9PSJCSU9TIiAoYmNkZWRpdCAyPm51bCB8IGZpbmQgL2kgIndpbmxvYWQuZWZpIiA+bnVsICYmIHNldCAiRlc9VUVGSSIpDQpjYWxsIDpsb2cgIpKoryCnoKPg46eqqDogJUZXJSINCg0KY2FsbCA6ZmluZHdpbg0KaWYgbm90IGRlZmluZWQgV0lOIGdvdG8gbm93aW4NCmlmIGRlZmluZWQgRE8gZ290byBkb29uZQ0KDQo6bWVudQ0KY2xzDQplY2hvLg0KZWNobyAgID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0KZWNobyAgICBTWVNXRUxMOiCCjpGRkoCNjoKLhY2IhSBXSU5ET1dTDQplY2hvICAgPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQplY2hvICAgIFdpbmRvd3M6ICVXSU4lICAlV0lOTkFNRSUNCmVjaG8gICAgh6Cj4OOnqqA6ICVGVyUgICAgIIbj4K2gqzogJUxPRyUNCmVjaG8gICAtLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0NCmVjaG8gICAgMS4ghKigo62u4eKoqqA6IOfiriDhq66soK2uIF4orajnpaOuIK2lIKylre+l4l4pDQplY2hvICAgIDIuIIjhr+Cgoqji7CCnoKPg46eq4yBXaW5kb3dzIF4op6Cj4OOn56iqIKggQkNEXikNCmVjaG8gICAgMy4gj+CuoqXgqOLsIKggqOGv4KCiqOLsIKSo4aogXihDSEtEU0teKQ0KZWNobyAgICA0LiCP4K6ipeCo4uwg4ajh4qWsreulIOSgqavrIF4oU0ZDXikNCmVjaG8gICAgNS4ggq7h4eKgra6iqOLsIKqurK+uraWt4usgV2luZG93cyBeKERJU01eKQ0KZWNobyAgICA2LiCO4qylraji7CCnoKKo4eiopSCuoa2uoqulrajvDQplY2hvICAgIDcuIIGlp66voOGt66kg4KWmqKwgr+CoIOGrpaTj7umlqSCnoKPg46eqpTogoqqr7ueo4uwgqKuoIKLrqqvu56ji7A0KZWNobyAgICA4LiCO4qqg4qji7CCqIOKu56qlIKKu4eHioK2uoqulrajvDQplY2hvICAgIDkuIJGvoOHiqCCrqOet66Ug5KCpq+sgraAg5Kul6KrjDQplY2hvICAgLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tDQplY2hvICAgIFIuII+uq63rqSDgpayureIgr64gr67g76Sq4zogMiwgMywgNCwgNSBeKOClqq6spa2k46Xi4e9eKQ0KZWNobyAgICBXLiCC66HgoOLsIKTg46Pj7iBXaW5kb3dzICAgICBDLiCKrqygraStoO8g4eLgrqqgICAgICBRLiCC6+WupA0KZWNobyAgID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0Kc2V0ICJDSD0iDQpzZXQgL3AgIkNIPSAgIIKg6CCi66Gu4DogIg0KaWYgL2kgIiVDSCUiPT0iMSIgY2FsbCA6ZGlhZyAmIGdvdG8gcGF1c2UNCmlmIC9pICIlQ0glIj09IjIiIGNhbGwgOmZpeGJvb3QgJiBnb3RvIHBhdXNlDQppZiAvaSAiJUNIJSI9PSIzIiBjYWxsIDpjaGsgJiBnb3RvIHBhdXNlDQppZiAvaSAiJUNIJSI9PSI0IiBjYWxsIDpzZmMgJiBnb3RvIHBhdXNlDQppZiAvaSAiJUNIJSI9PSI1IiBjYWxsIDpkaXNtICYgZ290byBwYXVzZQ0KaWYgL2kgIiVDSCUiPT0iNiIgY2FsbCA6cGVuZGluZyAmIGdvdG8gcGF1c2UNCmlmIC9pICIlQ0glIj09IjciIGNhbGwgOnNhZmVtb2RlICYgZ290byBwYXVzZQ0KaWYgL2kgIiVDSCUiPT0iOCIgY2FsbCA6cmVzdG9yZSAmIGdvdG8gcGF1c2UNCmlmIC9pICIlQ0glIj09IjkiIGNhbGwgOnJlc2N1ZSAmIGdvdG8gcGF1c2UNCmlmIC9pICIlQ0glIj09IlIiIGNhbGwgOmZ1bGxyZXBhaXIgJiBnb3RvIHBhdXNlDQppZiAvaSAiJUNIJSI9PSJXIiBzZXQgIldJTj0iICYgY2FsbCA6ZmluZHdpbiAmIGdvdG8gbWVudQ0KaWYgL2kgIiVDSCUiPT0iQyIgZWNobyCX4q6h6yCipeCt4+Ls4e8goiCspa3uLCCioqWkqOKlIGV4aXQuICYgY21kIC9rICYgZ290byBtZW51DQppZiAvaSAiJUNIJSI9PSJRIiBnb3RvIHF1aXQNCmdvdG8gbWVudQ0KDQo6cGF1c2UNCmVjaG8uDQplY2hvICAgg67irqKuLiCPrqTgrqGtruHiqCCiIKbj4K2gq6U6ICVMT0clDQpwYXVzZQ0KZ290byBtZW51DQoNCjpxdWl0DQplY2hvLg0Kc2V0ICJSQj0iDQpzZXQgL3AgIlJCPSAgII+l4KWnoKPg46eo4uwgqq6sr+zu4qXgIOGlqeeg4T8gKIQvjSwgWS9OKTogIg0KY2FsbCA6bG9nICKC6+WupCINCmNhbGwgOnllcyAiJVJCJSIgJiYgZ290byByZWJvb3QNCmVuZGxvY2FsICYgZXhpdCAvYiAwDQo6cmVib290DQppZiBleGlzdCAiJVN5c3RlbVJvb3QlXFN5c3RlbTMyXHdwZXV0aWwuZXhlIiAod3BldXRpbCByZWJvb3QpIGVsc2UgKHNodXRkb3duIC9yIC90IDApDQpleGl0IC9iIDANCg0KcmVtID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCnJlbSAgjqStriCkpanh4qKopSCvriCqrqygraSlIKinIK6qraAgU3lzd2VsbCBSZWNvdmVyeQ0KOmRvb25lDQppZiAvaSAiJURPJSI9PSJuYW1lIiBnb3RvIGRvbmFtZQ0Kc2V0ICJPS0RPPSINCmZvciAlJUEgaW4gKGRpYWcgZml4Ym9vdCBjaGsgc2ZjIGRpc20gcGVuZGluZyBzYWZlbW9kZSByZXN0b3JlIHJlc2N1ZSBmdWxscmVwYWlyKSBkbyBpZiAvaSAiJURPJSI9PSIlJUEiIHNldCAiT0tETz0xIg0KaWYgbm90IGRlZmluZWQgT0tETyAoZWNobyCNpainoqXh4q2upSCkpanh4qKopTogJURPJSAmIGVuZGxvY2FsICYgZXhpdCAvYiAyKQ0KY2FsbCA6bG9nICKIpyCuqq2gIFN5c3dlbGw6ICVETyUiDQpjYWxsIDolRE8lDQpzZXQgIlJDRE89JWVycm9ybGV2ZWwlIg0KZWNoby4NCmVjaG8gICCDruKuoq4uIIbj4K2gqzogJUxPRyUNCmVjaG8gICCNoKasqOKlIKvuoePuIKqroKKo6OMsIOfirqHrIKKl4K3j4uzh7yCiIK6qra4gU3lzd2VsbC4NCnBhdXNlID5udWwNCmVuZGxvY2FsICYgZXhpdCAvYiAlUkNETyUNCg0KcmVtICCNoKeioK2opSBXaW5kb3dzIKSr7yCuqq2gICiroOKorajmoCwgoaWnIK+l4KWirqSgIOHi4K6qqCCiIKqureGuq6gpDQo6ZG9uYW1lDQplY2hvIEZXPSVGVyUNCnJlZyBsb2FkIEhLTE1cU1dfT0ZGICIlV0lOJVxXaW5kb3dzXFN5c3RlbTMyXGNvbmZpZ1xTT0ZUV0FSRSIgPm51bCAyPiYxIHx8IChlbmRsb2NhbCAmIGV4aXQgL2IgMCkNCmZvciAvZiAidG9rZW5zPTIsKiIgJSVBIGluICgncmVnIHF1ZXJ5ICJIS0xNXFNXX09GRlxNaWNyb3NvZnRcV2luZG93cyBOVFxDdXJyZW50VmVyc2lvbiIgL3YgUHJvZHVjdE5hbWUgMl4+bnVsIF58IGZpbmQgIlByb2R1Y3ROYW1lIicpIGRvIGVjaG8gUE49JSVCDQpmb3IgL2YgInRva2Vucz0yLCoiICUlQSBpbiAoJ3JlZyBxdWVyeSAiSEtMTVxTV19PRkZcTWljcm9zb2Z0XFdpbmRvd3MgTlRcQ3VycmVudFZlcnNpb24iIC92IERpc3BsYXlWZXJzaW9uIDJePm51bCBefCBmaW5kICJEaXNwbGF5VmVyc2lvbiInKSBkbyBlY2hvIERWPSUlQg0KZm9yIC9mICJ0b2tlbnM9MiwqIiAlJUEgaW4gKCdyZWcgcXVlcnkgIkhLTE1cU1dfT0ZGXE1pY3Jvc29mdFxXaW5kb3dzIE5UXEN1cnJlbnRWZXJzaW9uIiAvdiBDdXJyZW50QnVpbGQgMl4+bnVsIF58IGZpbmQgIkN1cnJlbnRCdWlsZCInKSBkbyBlY2hvIENCPSUlQg0KcmVnIHVubG9hZCBIS0xNXFNXX09GRiA+bnVsIDI+JjENCmVuZGxvY2FsICYgZXhpdCAvYiAwDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQo6bm93aW4NCmVjaG8uDQplY2hvICAgjaUgraCppKWtIKSo4aog4SBXaW5kb3dzLg0KZWNoby4NCmVjaG8gICCCrqesrqat66Ugr+Co56it6zoNCmVjaG8gICAgLSCkqOGqIKeg6Kjk4K6ioK0gQml0TG9ja2VyLiCQoKehq66qqODjqeKlIKWjriCqrqygraSuqQ0KZWNobyAgICAgIG1hbmFnZS1iZGUgLXVubG9jayBDOiAtUmVjb3ZlcnlQYXNzd29yZCCCgJgtiouelw0KZWNobyAgICAgIF4oqqvu5yCl4eLsIK2gIGFjY291bnQubWljcm9zb2Z0LmNvbS9kZXZpY2VyZWNvdmVyeWtleV4pLCCnoOKlrCDhra6ioCCnoK/j4eKo4qUgcmVjb3ZlcnkuY21kDQplY2hvICAgIC0gV2luZG93cyCtpSCiqKSo4iCkqOGqOiCt46alrSCk4KCpoqXgIKSo4aquoq6jriCqrq3i4K6rq6XgoCBeKFJBSUQsIEludGVsIFJTVCwgVk1EXikNCmVjaG8gICAgLSCkqOGqIK2lqOGv4KCipa06IK/grqKl4OzipSClo64goiBCSU9TL1VFRkkNCmVjaG8uDQppZiBleGlzdCAiJVN5c3RlbVJvb3QlXFN5c3RlbTMyXG1hbmFnZS1iZGUuZXhlIiBtYW5hZ2UtYmRlIC1zdGF0dXMNCmNhbGwgOmxvZyAiV2luZG93cyCtpSCtoKmkpa2gIg0KcGF1c2UNCmVuZGxvY2FsICYgZXhpdCAvYiAxDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQpyZW0gII+uqOGqIOPh4qCtrqKrpa2trqkgV2luZG93cyCtoCCi4aXlIKSo4aqg5SwgquCurKUgpKjhqqAg4eClpOsgoq7h4eKgra6iq6WtqO8NCjpmaW5kd2luDQppZiBkZWZpbmVkIEFSR1dJTiBpZiBleGlzdCAiJUFSR1dJTiVcV2luZG93c1xTeXN0ZW0zMlxjb25maWdcU1lTVEVNIiAoDQogIHNldCAiV0lOPSVBUkdXSU4lIiAmIHNldCAiQVJHV0lOPSINCiAgZ290byB3aW5uYW1lDQopDQpzZXQgIkFSR1dJTj0iDQpzZXQgIk49MCINCmZvciAlJUQgaW4gKEMgRCBFIEYgRyBIIEkgSiBLIEwgTSBOIE8gUCBSIFMgVCBVIFYgVyBZIFopIGRvICgNCiAgaWYgZXhpc3QgIiUlRDpcV2luZG93c1xTeXN0ZW0zMlxjb25maWdcU1lTVEVNIiBpZiAvaSBub3QgIiUlRDoiPT0iJVN5c3RlbURyaXZlJSIgKA0KICAgIHNldCAvYSBOKz0xDQogICAgc2V0ICJXRCFOIT0lJUQ6Ig0KICApDQopDQppZiAlTiU9PTAgKHNldCAiV0lOPSIgJiBleGl0IC9iIDEpDQppZiAlTiU9PTEgKHNldCAiV0lOPSVXRDElIiAmIGdvdG8gd2lubmFtZSkNCmVjaG8uDQplY2hvICAgjaCppKWtriCtpeGqrqvsqq4gV2luZG93czoNCmZvciAvbCAlJUkgaW4gKDEsMSwlTiUpIGRvICgNCiAgY2FsbCA6cmVhZG5hbWUgIVdEJSVJIQ0KICBlY2hvICAgICUlSS4gIVdEJSVJISAgIVJOIQ0KKQ0Kc2V0ICJQSz0iDQpzZXQgL3AgIlBLPSAgII2urKXgIK3jpq2uqSBXaW5kb3dzOiAiDQppZiBub3QgZGVmaW5lZCBXRCVQSyUgZ290byBmaW5kd2luDQpzZXQgIldJTj0hV0QlUEslISINCjp3aW5uYW1lDQpjYWxsIDpyZWFkbmFtZSAlV0lOJQ0Kc2V0ICJXSU5OQU1FPSVSTiUiDQpjYWxsIDpsb2cgIldpbmRvd3M6ICVXSU4lICVXSU5OQU1FJSINCmV4aXQgL2IgMA0KDQpyZW0gII2gp6KgrailIKggoqXg4ajvIFdpbmRvd3MgqKcg4KWl4eLgoCCu4qqr7ufxra2uqSDhqOHipazrDQo6cmVhZG5hbWUNCnNldCAiUk49Ig0KcmVnIGxvYWQgSEtMTVxTV19PRkYgIiV+MVxXaW5kb3dzXFN5c3RlbTMyXGNvbmZpZ1xTT0ZUV0FSRSIgPm51bCAyPiYxIHx8IGV4aXQgL2IgMA0KZm9yIC9mICJ0b2tlbnM9MiwqIiAlJUEgaW4gKCdyZWcgcXVlcnkgIkhLTE1cU1dfT0ZGXE1pY3Jvc29mdFxXaW5kb3dzIE5UXEN1cnJlbnRWZXJzaW9uIiAvdiBQcm9kdWN0TmFtZSAyXj5udWwgXnwgZmluZCAiUHJvZHVjdE5hbWUiJykgZG8gc2V0ICJSTj0lJUIiDQpmb3IgL2YgInRva2Vucz0yLCoiICUlQSBpbiAoJ3JlZyBxdWVyeSAiSEtMTVxTV19PRkZcTWljcm9zb2Z0XFdpbmRvd3MgTlRcQ3VycmVudFZlcnNpb24iIC92IERpc3BsYXlWZXJzaW9uIDJePm51bCBefCBmaW5kICJEaXNwbGF5VmVyc2lvbiInKSBkbyBzZXQgIlJOPSFSTiEgJSVCIg0KZm9yIC9mICJ0b2tlbnM9MiwqIiAlJUEgaW4gKCdyZWcgcXVlcnkgIkhLTE1cU1dfT0ZGXE1pY3Jvc29mdFxXaW5kb3dzIE5UXEN1cnJlbnRWZXJzaW9uIiAvdiBDdXJyZW50QnVpbGQgMl4+bnVsIF58IGZpbmQgIkN1cnJlbnRCdWlsZCInKSBkbyBzZXQgIlJOPSFSTiEgKOGhruCqoCAlJUIpIg0KcmVnIHVubG9hZCBIS0xNXFNXX09GRiA+bnVsIDI+JjENCmV4aXQgL2IgMA0KDQpyZW0gPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0KcmVtICCRoq6hrqStoO8goeOqoqAgpKjhqqANCjpmcmVlbGV0dGVyDQpzZXQgIiV+MT0iDQpmb3IgJSVMIGluIChTIFQgVSBWIFIgUSBQIE8gTiBNKSBkbyAoDQogIGlmIG5vdCBkZWZpbmVkICV+MSBpZiBub3QgZXhpc3QgIiUlTDpcIiBzZXQgIiV+MT0lJUw6Ig0KKQ0KZXhpdCAvYiAwDQoNCnJlbSAgj66kqqvu56ji7CDhqOHipayt66kg4KCnpKWrIChFRkkgqKuoICeHoOClp6XgoqjgrqKgra4g4ajh4qWsrqknKSCoIK2gqeKoIOXgoK2oq6jppSBCQ0QNCjptb3VudHN5cw0Kc2V0ICJTWVM9IiAmIHNldCAiU1RPUkU9IiAmIHNldCAiU1lTTU9VTlRFRD0iDQppZiAiJUZXJSI9PSJVRUZJIiAoDQogIGNhbGwgOmZyZWVsZXR0ZXIgU1lTDQogIG1vdW50dm9sICFTWVMhIC9TID5udWwgMj4mMSAmJiBzZXQgIlNZU01PVU5URUQ9MSINCiAgaWYgbm90IGRlZmluZWQgU1lTTU9VTlRFRCAoDQogICAgcmVtIJCgp6SlqyBFRkkg46alIKyupqXiIKHr4uwgr66kqqvu5/GtIK+upCCqoKquqS3iriCh46qirqkNCiAgICBzZXQgIlNZUz0iDQogICAgZm9yICUlTCBpbiAoQyBEIEUgRiBHIEggSSBKIEsgTCBNIE4gTyBQIFEgUiBTIFQgVSBWIFcgWSBaKSBkbyBpZiBub3QgZGVmaW5lZCBTWVMgaWYgZXhpc3QgIiUlTDpcRUZJXE1pY3Jvc29mdFxCb290XCIgc2V0ICJTWVM9JSVMOiINCiAgKQ0KICBpZiBkZWZpbmVkIFNZUyBzZXQgIlNUT1JFPSFTWVMhXEVGSVxNaWNyb3NvZnRcQm9vdFxCQ0QiDQopIGVsc2UgKA0KICBmb3IgJSVMIGluIChDIEQgRSBGIEcgSCBJIEogSyBMIE0gTiBPIFAgUSBSIFMgVCBVIFYgVyBZIFopIGRvIGlmIG5vdCBkZWZpbmVkIFNZUyBpZiBleGlzdCAiJSVMOlxCb290XEJDRCIgc2V0ICJTWVM9JSVMOiINCiAgaWYgbm90IGRlZmluZWQgU1lTIGZvciAlJUwgaW4gKEMgRCBFIEYgRyBIIEkgSiBLIEwgTSBOIE8gUCBRIFIgUyBUIFUgViBXIFkgWikgZG8gaWYgbm90IGRlZmluZWQgU1lTIGlmIGV4aXN0ICIlJUw6XGJvb3RtZ3IiIHNldCAiU1lTPSUlTDoiDQogIGlmIG5vdCBkZWZpbmVkIFNZUyBzZXQgIlNZUz0lV0lOJSINCiAgc2V0ICJTVE9SRT0hU1lTIVxCb290XEJDRCINCikNCmV4aXQgL2IgMA0KOnVtb3VudHN5cw0KaWYgZGVmaW5lZCBTWVNNT1VOVEVEIG1vdW50dm9sICVTWVMlIC9EID5udWwgMj4mMQ0Kc2V0ICJTWVNNT1VOVEVEPSINCmV4aXQgL2IgMA0KDQpyZW0gPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0KOmRpYWcNCmNhbGwgOmxvZyAiLS0tIISooKOtruHiqKqgIC0tLSINCnNldCAiUj0lVE1QRCVcc3dfZGlhZy50eHQiDQooDQplY2hvIISIgIONjpGSiIqAIFNZU1dFTEwgICVkYXRlJSAldGltZSUNCmVjaG8gV2luZG93czogJVdJTiUgIVdJTk5BTUUhDQplY2hvIJKoryCnoKPg46eqqDogJUZXJQ0KZWNoby4NCmVjaG8gW5GirqGupK2upSCspeHiriCtoCAlV0lOJV0NCmZzdXRpbCB2b2x1bWUgZGlza2ZyZWUgJVdJTiUNCmVjaG8uDQplY2hvIFuEqOGqqCCoIOCgp6Slq+tdDQopID4gIiVSJSIgMj4mMQ0KKGVjaG8gbGlzdCBkaXNrJiBlY2hvIGxpc3Qgdm9sdW1lKSA+ICIlVE1QRCVcc3dfZHAudHh0Ig0KZGlza3BhcnQgL3MgIiVUTVBEJVxzd19kcC50eHQiID4+ICIlUiUiIDI+JjENCmVjaG8uPj4gIiVSJSINCmVjaG8gW5Gu4eKu762opSCkqOGqrqIgr64gU01BUlRdPj4gIiVSJSINCndtaWMgZGlza2RyaXZlIGdldCBtb2RlbCxzdGF0dXMsc2l6ZSA+PiAiJVIlIiAyPiYxDQppZiBleGlzdCAiJVN5c3RlbVJvb3QlXFN5c3RlbTMyXG1hbmFnZS1iZGUuZXhlIiAoZWNobyBbQml0TG9ja2VyXT4+ICIlUiUiICYgbWFuYWdlLWJkZSAtc3RhdHVzICVXSU4lID4+ICIlUiUiIDI+JjEpDQplY2hvLj4+ICIlUiUiDQplY2hvIFuHoKPg46fnqKogqCBCQ0RdPj4gIiVSJSINCmNhbGwgOm1vdW50c3lzDQppZiBkZWZpbmVkIFNUT1JFIGlmIGV4aXN0ICIhU1RPUkUhIiAoDQogIGVjaG8gleCgrairqOmlOiAhU1RPUkUhPj4gIiVSJSINCiAgYmNkZWRpdCAvc3RvcmUgIiFTVE9SRSEiIC9lbnVtID4+ICIlUiUiIDI+JjENCiAgYmNkZWRpdCAvc3RvcmUgIiFTVE9SRSEiIC9lbnVtIHtkZWZhdWx0fSAyPm51bCB8IGZpbmQgL2kgInNhZmVib290IiA+bnVsICYmIGVjaG8ggo2IjICNiIU6IKKqq+7n8a0goaWnrq+g4a3rqSDgpaaorCBeKHNhZmVib290Xik+PiAiJVIlIg0KKSBlbHNlICgNCiAgZWNobyCPkI6Bi4WMgDog5eCgrairqOmlIKego+Djp6qoIEJDRCCtpSCtoKmkpa2uLiCPrqyupqXiIK/jrariIDIuPj4gIiVSJSINCikNCmNhbGwgOnVtb3VudHN5cw0KZWNoby4+PiAiJVIlIg0KZWNobyBbjaWnoKKl4Ojxra3rpSCuoa2uoqulrajvXT4+ICIlUiUiDQppZiBleGlzdCAiJVdJTiVcV2luZG93c1xXaW5TeFNccGVuZGluZy54bWwiIChlY2hvII+QjoGLhYyAOiCl4eLsIK2lp6CipeDo8a2t66UgrqGtrqKrpa2o7yBeKHBlbmRpbmcueG1sXikuII+urK6mpeIgr+OtquIgNi4+PiAiJVIlIikgZWxzZSAoZWNobyCNpeIuPj4gIiVSJSIpDQplY2hvLj4+ICIlUiUiDQplY2hvIFuPruGrpaStqKUg4aitqKUg7argoK3rIF4opKCsr+sgr6Cs7+KoXildPj4gIiVSJSINCmlmIGV4aXN0ICIlV0lOJVxXaW5kb3dzXE1pbmlkdW1wXCouZG1wIiAoZGlyIC9iIC9vLWQgIiVXSU4lXFdpbmRvd3NcTWluaWR1bXBcKi5kbXAiID4+ICIlUiUiKSBlbHNlIChlY2hvII2l4i4+PiAiJVIlIikNCmVjaG8uPj4gIiVSJSINCmVjaG8gW4bj4K2gqyCgouKurKDiqOel4aquo64goq7h4eKgra6iq6WtqO8gV2luZG93cyBeKFNydFRyYWlsXildPj4gIiVSJSINCnNldCAiU1JUPSVXSU4lXFdpbmRvd3NcU3lzdGVtMzJcTG9nRmlsZXNcU3J0XFNydFRyYWlsLnR4dCINCmlmIGV4aXN0ICIlU1JUJSIgKHR5cGUgIiVTUlQlIiB8IGZpbmRzdHIgL2kgL2M6IlJvb3QgY2F1c2UiIC9jOiKO4a2uoq2g7yCv4KjnqK2gIiAvYzoiUmVwYWlyIGFjdGlvbiIgL2M6IoSlqeHioqilIK+uIKKu4eHioK2uoqulrajuIiAvYzoiUmVzdWx0IiAvYzoikKWn46vs4qDiIiA+PiAiJVIlIikgZWxzZSAoZWNobyCNpeIgpuPgraCroC4+PiAiJVIlIikNCmVjaG8uPj4gIiVSJSINCmVjaG8gW5SgqauuoqDvIOGo4eKlrKAgJVdJTiUgXijirqvsqq4g5+KlrailLCChpacgqOGv4KCiq6WtqKleKV0+PiAiJVIlIg0KZWNobyAgII/grqKl4O/uIKSo4aogJVdJTiUsIO3iriCsrqal4iCnoK3v4uwgraXhqq6r7KquIKyorePiLi4uDQpjaGtkc2sgJVdJTiUgPj4gIiVSJSIgMj4mMQ0KaWYgZXJyb3JsZXZlbCAxIChlY2hvII+QjoGLhYyAOiBDSEtEU0sgraDo8asgruiooaqoLiCPrqyupqXiIK/jrariIDMuPj4gIiVSJSIpIGVsc2UgKGVjaG8gjuiooa6qIOSgqauuoq6pIOGo4eKlrOsgraXiLj4+ICIlUiUiKQ0KdHlwZSAiJVIlIg0KdHlwZSAiJVIlIiA+PiAiJUxPRyUiDQplY2hvLg0KZWNobyAgIJGuoqXiOiCl4auoIKego+Djp6qgIK2lIOCgoa7ioKXiIC0gr+OtquIgMiwgpeGrqCDhqK2oqSDtquCgrSCoq6ggruiooaqoIC0gr+OtquIgUi4NCmV4aXQgL2IgMA0KDQpyZW0gPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0KOmZpeGJvb3QNCmNhbGwgOmxvZyAiLS0tIIjhr+CgoqulrailIKego+Djp6qoIC0tLSINCmVjaG8uDQplY2hvICAggq7h4eKgraCiq6iioO4g5KCpq+sgp6Cj4OOnqqggV2luZG93cyAlV0lOJSBeKCVGVyVeKS4uLg0KY2FsbCA6bW91bnRzeXMNCmlmIG5vdCBkZWZpbmVkIFNZUyAoDQogIGVjaG8gICCNpSDjpKCrruHsIK2gqeKoIOGo4eKlrK3rqSDgoKekpasgRUZJLiCO4qrgrqnipSCqrqygraSt4+4g4eLgrqrjIF4oQ14pIKggr+CuoqXg7OKlIGRpc2twYXJ0OiBsaXN0IHZvbHVtZS4NCiAgY2FsbCA6bG9nICKRqOHipayt66kg4KCnpKWrIK2lIK2gqaSlrSINCiAgZXhpdCAvYiAxDQopDQpyZW0gkKWnpeCiraDvIKqur6jvIOHioOCuo64gQkNEIODvpK6sIOEgpuPgraCrrqwNCmlmIGV4aXN0ICIhU1RPUkUhIiBjb3B5IC95ICIhU1RPUkUhIiAiJUJBU0UlQkNEX2JhY2t1cF8lU1RBTVAlIiA+bnVsIDI+JjENCmlmICIlRlclIj09IlVFRkkiICgNCiAgYmNkYm9vdCAlV0lOJVxXaW5kb3dzIC9zICVTWVMlIC9mIFVFRkkNCiAgc2V0ICJSQz0hZXJyb3JsZXZlbCEiDQopIGVsc2UgKA0KICBiY2Rib290ICVXSU4lXFdpbmRvd3MgL3MgJVNZUyUgL2YgQklPUw0KICBzZXQgIlJDPSFlcnJvcmxldmVsISINCiAgaWYgZXhpc3QgIiVTeXN0ZW1Sb290JVxTeXN0ZW0zMlxib290cmVjLmV4ZSIgKGJvb3RyZWMgL2ZpeG1iciAmIGJvb3RyZWMgL2ZpeGJvb3QpDQopDQpjYWxsIDp1bW91bnRzeXMNCmlmICIhUkMhIj09IjAiIChlY2hvICAgh6Cj4OOn56iqIKKu4eHioK2uoqulrS4gJiBjYWxsIDpsb2cgImJjZGJvb3QgT0siKSBlbHNlIChlY2hvICAgYmNkYm9vdCCnoKKl4Oioq+HvIOEgruiooaquqSAhUkMhLiAmIGNhbGwgOmxvZyAiYmNkYm9vdCCu6KihqqAgIVJDISIpDQpleGl0IC9iIDANCg0KcmVtID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCjpjaGsNCmNhbGwgOmxvZyAiLS0tIENIS0RTSyAtLS0iDQplY2hvLg0KZWNobyAgII6h6+etoO8gr+CuoqXgqqA6IK2l4aquq+yqriCsqK3j4i4gj66rraDvIF4o4SCvrqjhqq6sIK+rruWo5SDhpariruCuol4pOiCsrqal4iCnoK3v4uwg56Dh6y4NCnNldCAiT1BUPS9mIg0KaWYgZGVmaW5lZCBETyAoDQogIGlmIGRlZmluZWQgQ0hLRlVMTCBzZXQgIk9QVD0vZiAvciINCikgZWxzZSAoDQogIHNldCAiRlVMTD0iDQogIHNldCAvcCAiRlVMTD0gICCRpKWroOLsIK+uq63j7iCv4K6ipeCq4z8gKIQvjSwgWS9OKTogIg0KICBjYWxsIDp5ZXMgIiFGVUxMISIgJiYgc2V0ICJPUFQ9L2YgL3IiDQopDQpjaGtkc2sgJVdJTiUgJU9QVCUgL3gNCmNhbGwgOmxvZyAiY2hrZHNrICVPUFQlIKqupCAhZXJyb3JsZXZlbCEiDQpleGl0IC9iIDANCg0KcmVtID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCjpzZmMNCmNhbGwgOmxvZyAiLS0tIFNGQyAtLS0iDQplY2hvLg0KZWNobyAgII/grqKl4O/uIOGo4eKlrK3rpSDkoKmr6yBXaW5kb3dzICVXSU4lLiCd4q4gp6CprPHiIDEwLTMwIKyorePiLi4uDQpzZmMgL3NjYW5ub3cgL29mZmJvb3RkaXI9JVdJTiVcIC9vZmZ3aW5kaXI9JVdJTiVcV2luZG93cw0KY2FsbCA6bG9nICJzZmMgqq6kICFlcnJvcmxldmVsISINCmV4aXQgL2IgMA0KDQpyZW0gPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PQ0KOmRpc20NCmNhbGwgOmxvZyAiLS0tIERJU00gLS0tIg0Kc2V0ICJTUkM9Ig0KZm9yICUlRCBpbiAoQyBEIEUgRiBHIEggSSBKIEsgTCBNIE4gTyBQIFEgUiBTIFQgVSBWIFcgWSBaKSBkbyAoDQogIGlmIG5vdCBkZWZpbmVkIFNSQyBpZiBleGlzdCAiJSVEOlxzb3VyY2VzXGluc3RhbGwud2ltIiBzZXQgIlNSQz0vU291cmNlOldJTTolJUQ6XHNvdXJjZXNcaW5zdGFsbC53aW06MSAvTGltaXRBY2Nlc3MiDQogIGlmIG5vdCBkZWZpbmVkIFNSQyBpZiBleGlzdCAiJSVEOlxzb3VyY2VzXGluc3RhbGwuZXNkIiBzZXQgIlNSQz0vU291cmNlOkVTRDolJUQ6XHNvdXJjZXNcaW5zdGFsbC5lc2Q6MSAvTGltaXRBY2Nlc3MiDQopDQppZiBkZWZpbmVkIFNSQyAoZWNobyAgIIjh4q7nraiqIOSgqauuojog4+HioK2uoq7nraDvIOSrpeiqoCBXaW5kb3dzLikgZWxzZSAoZWNobyAgIJPh4qCtrqKu562g7yDkq6XoqqAgV2luZG93cyCtpSCtoKmkpa2gOiBESVNNIK+ur+CuoeOl4iCuoa6p4qjh7CChpacgraXxLikNCm1kICIlV0lOJVxXaW5kb3dzXFRlbXBcU3lzd2VsbERpc20iIDI+bnVsDQplY2hvICAggq7h4eKgraCiq6iioO4gqq6sr66tpa3i6yBXaW5kb3dzLiCd4q4grK6mpeIgp6Ct7+LsIDE1LTQwIKyorePiLi4uDQpkaXNtIC9JbWFnZTolV0lOJVwgL0NsZWFudXAtSW1hZ2UgL1Jlc3RvcmVIZWFsdGggJVNSQyUgL1NjcmF0Y2hEaXI6JVdJTiVcV2luZG93c1xUZW1wXFN5c3dlbGxEaXNtDQpjYWxsIDpsb2cgImRpc20gcmVzdG9yZWhlYWx0aCCqrqQgIWVycm9ybGV2ZWwhIg0KZXhpdCAvYiAwDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQo6cGVuZGluZw0KY2FsbCA6bG9nICItLS0gjaWnoKKl4Ojxra3rpSCuoa2uoqulrajvIC0tLSINCmlmIG5vdCBleGlzdCAiJVdJTiVcV2luZG93c1xXaW5TeFNccGVuZGluZy54bWwiICgNCiAgZWNobyAgII2lp6CipeDo8a2t6+UgrqGtrqKrpa2oqSCtpeIuDQopDQptZCAiJVdJTiVcV2luZG93c1xUZW1wXFN5c3dlbGxEaXNtIiAyPm51bA0KZGlzbSAvSW1hZ2U6JVdJTiVcIC9DbGVhbnVwLUltYWdlIC9SZXZlcnRQZW5kaW5nQWN0aW9ucyAvU2NyYXRjaERpcjolV0lOJVxXaW5kb3dzXFRlbXBcU3lzd2VsbERpc20NCmNhbGwgOmxvZyAicmV2ZXJ0cGVuZGluZ2FjdGlvbnMgqq6kICFlcnJvcmxldmVsISINCmVjaG8gICCPruGrpSCnoKPg46eqqCBXaW5kb3dzIKyupqXiIK+uqqCnoOLsICeO4qylraAgqKespa2lraipJyAtIO3iriCtruCsoKvsra4sIKSupqSo4qXh7CCuqq6t56CtqO8uDQpleGl0IC9iIDANCg0KcmVtID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCjpzYWZlbW9kZQ0KY2FsbCA6bG9nICItLS0ggaWnrq+g4a3rqSDgpaaorCAtLS0iDQpjYWxsIDptb3VudHN5cw0KaWYgbm90IGRlZmluZWQgU1RPUkUgKGVjaG8gICCV4KCtqKuo6aUgp6Cj4OOnqqggraUgraCppKWtri4gka2g56CroCCv462q4iAyLiAmIGNhbGwgOnVtb3VudHN5cyAmIGV4aXQgL2IgMSkNCmlmIG5vdCBleGlzdCAiIVNUT1JFISIgKGVjaG8gICCV4KCtqKuo6aUgp6Cj4OOnqqggraUgraCppKWtri4gka2g56CroCCv462q4iAyLiAmIGNhbGwgOnVtb3VudHN5cyAmIGV4aXQgL2IgMSkNCmJjZGVkaXQgL3N0b3JlICIhU1RPUkUhIiAvZW51bSB7ZGVmYXVsdH0gfCBmaW5kIC9pICJzYWZlYm9vdCIgPm51bA0KaWYgZXJyb3JsZXZlbCAxICgNCiAgYmNkZWRpdCAvc3RvcmUgIiFTVE9SRSEiIC9zZXQge2RlZmF1bHR9IHNhZmVib290IG1pbmltYWwNCiAgZWNobyAgIJGrpaTj7umg7yCnoKPg46eqoCCh46Sl4iCiIKGlp66voOGtrqwg4KWmqKylLiCX4q6h6yCipeCt4+LsIK6h6+et66kgLSCi66Gl4KjipSCv462q4iA3IKXp8SDgoKcNCiAgZWNobyAgIKirqCCiIFdpbmRvd3Mgp6Cv4+HiqOKlIG1zY29uZmlnIKgg4a2orKjipSCjoKuu56rjICeBpaeur6DhreupIOClpqisJy4NCiAgY2FsbCA6bG9nICJzYWZlYm9vdCCiqqvu5/GtIg0KKSBlbHNlICgNCiAgYmNkZWRpdCAvc3RvcmUgIiFTVE9SRSEiIC9kZWxldGV2YWx1ZSB7ZGVmYXVsdH0gc2FmZWJvb3QNCiAgZWNobyAgIIGlp66voOGt66kg4KWmqKwgouuqq+7npa06IFdpbmRvd3Mgp6Cj4OOnqOLh7yCqoKogrqHr562uLg0KICBjYWxsIDpsb2cgInNhZmVib290IKLrqqvu56WtIg0KKQ0KY2FsbCA6dW1vdW50c3lzDQpleGl0IC9iIDANCg0KcmVtID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCjpyZXN0b3JlDQpjYWxsIDpsb2cgIi0tLSCSrueqoCCiruHh4qCtrqKrpa2o7yAtLS0iDQppZiBleGlzdCAiJVN5c3RlbVJvb3QlXFN5c3RlbTMyXHJzdHJ1aS5leGUiICgNCiAgZWNobyAgII7iquDroqDuIKKu4eHioK2uoqulrailIOGo4eKlrOsgpKvvICVXSU4lLi4uDQogIHJzdHJ1aS5leGUgL29mZmxpbmU6JVdJTiVcV2luZG93cw0KKSBlbHNlICgNCiAgZWNobyAgIIIg7eKuqSDh4KWkpSCtpeIgoq7h4eKgra6iq6WtqO8g4ajh4qWs6yBeKHJzdHJ1aV4pLiCOra4gpeHi7CCiIOHgpaSlIKKu4eHioK2uoqulrajvIOGgrK6pIFdpbmRvd3M6DQogIGVjaG8gICAnj66o4aogqCDj4eLgoK2lrailIK2lqOGv4KCira7h4qWpJyAtICeErq+uq62o4qWr7K3rpSCvoOCgrKXi4OsnIC0gJ4Ku4eHioK2uoqulrailIOGo4eKlrOsnLg0KKQ0KZXhpdCAvYiAwDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQo6cmVzY3VlDQpjYWxsIDpsb2cgIi0tLSCRr6Dhpa2opSDkoKmrrqIgLS0tIg0Kc2V0ICJERVNUPSVCQVNFJZGvoOHxra3rpV/koKmr618lU1RBTVAlIg0KZWNoby4NCmVjaG8gICCUoKmr6yCh46Tj4iDhqq6vqOCuoqCt6yCiOiAlREVTVCUNCmVjaG8gICBeKJCgoa7nqKkg4eKuqywghK6q46ylreLrLCCIp66h4KCmpa2o7ywgh6Cj4OOnqqgsIIKopKWuLCCM46frqqAgqqCmpK6jriCvrqvsp66ioOKlq+9eKQ0KaWYgbm90IGRlZmluZWQgRE8gKA0KICBzZXQgIk9LQz0iDQogIHNldCAvcCAiT0tDPSAgII2g56Di7D8gKIQvjSwgWS9OKTogIg0KICBjYWxsIDp5ZXMgIiFPS0MhIiB8fCBleGl0IC9iIDANCikNCmZvciAvZCAlJVUgaW4gKCIlV0lOJVxVc2Vyc1wqIikgZG8gKA0KICBpZiAvaSBub3QgIiUlfm54VSI9PSJQdWJsaWMiIGlmIC9pIG5vdCAiJSV+bnhVIj09IkRlZmF1bHQiIGlmIC9pIG5vdCAiJSV+bnhVIj09IkRlZmF1bHQgVXNlciIgaWYgL2kgbm90ICIlJX5ueFUiPT0iQWxsIFVzZXJzIiAoDQogICAgZm9yICUlRiBpbiAoRGVza3RvcCBEb2N1bWVudHMgUGljdHVyZXMgRG93bmxvYWRzIFZpZGVvcyBNdXNpYykgZG8gKA0KICAgICAgaWYgZXhpc3QgIiUlVVwlJUYiICgNCiAgICAgICAgZWNobyAgICUlfm54VVwlJUYNCiAgICAgICAgcm9ib2NvcHkgIiUlVVwlJUYiICIlREVTVCVcJSV+bnhVXCUlRiIgL0UgL1I6MSAvVzoxIC9YSiAvTkZMIC9OREwgL05QIC9OSkggPm51bA0KICAgICAgKQ0KICAgICkNCiAgKQ0KKQ0KZWNobyAgIIOu4q6irjogJURFU1QlDQpjYWxsIDpsb2cgIpSgqavrIOGqrq+o4K6ioK3rIKIgJURFU1QlIg0KZXhpdCAvYiAwDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQo6ZnVsbHJlcGFpcg0KY2FsbCA6bG9nICI9PT0gj66rreupIOClrK6t4iA9PT0iDQpjYWxsIDpmaXhib290DQpjYWxsIDpjaGsNCmNhbGwgOnNmYw0KY2FsbCA6ZGlzbQ0KZWNoby4NCmlmIGRlZmluZWQgRE8gKGVjaG8gICCPrqut66kg4KWsrq3iIKegqq6t56WtLiCPpeClp6Cj4OOnqOKlIKqurK/s7uKl4C4pIGVsc2UgKGVjaG8gICCPrqut66kg4KWsrq3iIKegqq6t56WtLiCC66mkqOKlIF4oUV4pIKggr6Xgpaego+Djp6jipSCqrqyv7O7ipeAuKQ0KZXhpdCAvYiAwDQoNCnJlbSA9PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQo6bG9nDQo+PiIlTE9HJSIgZWNobyBbJXRpbWU6fjAsOCVdICV+MQ0KZXhpdCAvYiAwDQoNCnJlbSAgjuKipeIgJ6SgJzoghCwgpCwgWSwgeQ0KOnllcw0KaWYgIiV+MSI9PSKEIiBleGl0IC9iIDANCmlmICIlfjEiPT0ipCIgZXhpdCAvYiAwDQppZiAvaSAiJX4xIj09IlkiIGV4aXQgL2IgMA0KZXhpdCAvYiAxDQo='
$script:MakeUsbB64 = 'QGVjaG8gb2ZmDQpyZW0gU3lzd2VsbCBSZWNvdmVyeTogp6Cj4OOnruet66kgSVNPIKirqCDkq6XoqqAg4SCuqq2urCBTeXN3ZWxsIFJlY292ZXJ5ICiu4a2uoqA6IFdpblBFIK7iIE1pY3Jvc29mdCkuDQpyZW0gjeOmres6IK/goKKgIKCkrKitqOHi4KDiruCgIKggV2luZG93cyBBREsg4SCtoKTh4uCuqaquqSBXaW5QRSAopeGrqCCo5SCtpeIsIOHioKLv4uHvIOGgrKgg56Xgpacgd2luZ2V0KS4NCnJlbSCI4eWupK2oqiCiIFVURi04OyCv4Kgg4aGu4KqlIOSgqasgr6XgpaqupKjg46Xi4e8goiBDUDg2Ni4NCmNoY3AgODY2ID5udWwNCnNldGxvY2FsIEVuYWJsZUV4dGVuc2lvbnMgRW5hYmxlRGVsYXllZEV4cGFuc2lvbg0KdGl0bGUgU3lzd2VsbCBSZWNvdmVyeTog4aGu4KqgIElTTyCoIOSrpeiqqA0Kc2V0ICJNRT0lfmRwMCINCnJlbSCBpacgoq6v4K7hrqI6IG1ha2VfdXNiLmNtZCAvaXNvIFsir+Pi7FyqXOSgqavjLmlzbyJdICAopKvvIKCi4q6soOKo56Xhqq6pIOGhruCqqCkNCnNldCAiUEFVU0U9cGF1c2UiICYgc2V0ICJBVVRPPSIgJiBzZXQgIklTTz0lVVNFUlBST0ZJTEUlXERlc2t0b3BcU3lzd2VsbF9SZWNvdmVyeS5pc28iDQppZiAvaSAiJX4xIj09Ii9pc28iICgNCiAgc2V0ICJBVVRPPTEiICYgc2V0ICJQQVVTRT1yZW0iDQogIGlmIG5vdCAiJX4yIj09IiIgc2V0ICJJU089JX5mMiINCikNCg0KbmV0IHNlc3Npb24gPm51bCAyPiYxDQppZiBlcnJvcmxldmVsIDEgKA0KICBlY2hvII3jpq3rIK/goKKgIKCkrKitqOHi4KDiruCgLiCNoKasqOKlIK2gIOSgqasgr+Cgoq6pIKqtrq+qrqkgLSAih6Cv4+GqIK7iIKispa2oIKCkrKitqOHi4KDiruCgIi4NCiAgJVBBVVNFJSAmIGV4aXQgL2IgMQ0KKQ0KDQpzZXQgIkFESz0lUHJvZ3JhbUZpbGVzKHg4NiklXFdpbmRvd3MgS2l0c1wxMFxBc3Nlc3NtZW50IGFuZCBEZXBsb3ltZW50IEtpdCINCmlmIG5vdCBleGlzdCAiJUFESyVcV2luZG93cyBQcmVpbnN0YWxsYXRpb24gRW52aXJvbm1lbnRcYW1kNjRcZW4tdXNcd2lucGUud2ltIiAoDQogIHdoZXJlIHdpbmdldCA+bnVsIDI+JjEgJiYgKA0KICAgIGVjaG8uDQogICAgZWNobyAgk+HioK2goquooqDuIFdpbmRvd3MgQURLIKggraCk4eLgrqmq4yBXaW5QRSCu4iBNaWNyb3NvZnQgXiiuqq6rriA0IIOBLCAxMC0zMCCsqK3j4l4pLi4uDQogICAgd2luZ2V0IGluc3RhbGwgLS1pZCBNaWNyb3NvZnQuV2luZG93c0FESyAtZSAtLXNpbGVudCAtLWFjY2VwdC1wYWNrYWdlLWFncmVlbWVudHMgLS1hY2NlcHQtc291cmNlLWFncmVlbWVudHMNCiAgICB3aW5nZXQgaW5zdGFsbCAtLWlkIE1pY3Jvc29mdC5BREtQRUFkZG9uIC1lIC0tc2lsZW50IC0tYWNjZXB0LXBhY2thZ2UtYWdyZWVtZW50cyAtLWFjY2VwdC1zb3VyY2UtYWdyZWVtZW50cw0KICApDQopDQppZiBub3QgZXhpc3QgIiVBREslXFdpbmRvd3MgUHJlaW5zdGFsbGF0aW9uIEVudmlyb25tZW50XGFtZDY0XGVuLXVzXHdpbnBlLndpbSIgKA0KICBlY2hvLg0KICBlY2hvICCNpSDjpKCrruHsIK2gqeKoIKirqCDj4eKgra6iqOLsIFdpbmRvd3MgQURLIOEgraCk4eLgrqmqrqkgV2luUEUuDQogIGVjaG8uDQogIGVjaG8gIDEuIJGqoOegqeKlIKgg4+HioK2uoqjipSAiV2luZG93cyBBREsiIF4opK7h4qDiruetriCqrqyvrq2lreKgICJEZXBsb3ltZW50IFRvb2xzIl4pOg0KICBlY2hvICAgICBodHRwczovL2xlYXJuLm1pY3Jvc29mdC5jb20vd2luZG93cy1oYXJkd2FyZS9nZXQtc3RhcnRlZC9hZGstaW5zdGFsbA0KICBlY2hvICAyLiCSoKwgpqUg4aqg56Cp4qUgqCDj4eKgra6iqOKlICKNoKTh4uCuqarjIFdpblBFIKSr7yBXaW5kb3dzIEFESyIuDQogIGVjaG8gIDMuIIegr+Ph4qjipSDt4q7iIOSgqasgpenxIOCgpy4NCiAgZWNoby4NCiAgc3RhcnQgIiIgImh0dHBzOi8vbGVhcm4ubWljcm9zb2Z0LmNvbS93aW5kb3dzLWhhcmR3YXJlL2dldC1zdGFydGVkL2Fkay1pbnN0YWxsIg0KICAlUEFVU0UlICYgZXhpdCAvYiAxDQopDQppZiBub3QgZXhpc3QgIiVNRSVyZWNvdmVyeS5jbWQiIChlY2hvIJDvpK6sIOEg7eKorCDkoKmrrqwgraXiIHJlY292ZXJ5LmNtZC4gJiAlUEFVU0UlICYgZXhpdCAvYiAxKQ0KaWYgbm90IGV4aXN0ICIlTUUlcmVjb3ZlcnkuaHRhIiAoZWNobyCQ76SurCDhIO3iqKwg5KCpq66sIK2l4iByZWNvdmVyeS5odGEuICYgJVBBVVNFJSAmIGV4aXQgL2IgMSkNCg0KY2FsbCAiJUFESyVcRGVwbG95bWVudCBUb29sc1xEYW5kSVNldEVudi5iYXQiID5udWwNCnNldCAiV09SSz0lU3lzdGVtRHJpdmUlXFN5c3dlbGxQRSINCnNldCAiT0M9JVdpblBFUm9vdCVcYW1kNjRcV2luUEVfT0NzIg0KDQplY2hvLg0KZWNobyAgPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0NCmVjaG8gICBTWVNXRUxMIFJFQ09WRVJZOiCHgIOQk4eOl42biSBJU08giCCUi4WYioANCmVjaG8gID09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09DQplY2hvICAgj67hq6Ugp6Cj4OOnqqgg4eCgp+MgruKq4OuioKXi4e8grqqtriBTeXN3ZWxsIFJlY292ZXJ5Og0KZWNobyAgIKego+Djp+eoqiwgQ0hLRFNLLCBTRkMsIERJU00sIKGlp66voOGt66kg4KWmqKwsIOGvoOGlrailIOSgqauuoi4NCmVjaG8gICCRoa7gqqAgp6CtqKygpeIgMTAtMjAgrKit4+IuDQplY2hvLg0KZWNobyAgIDEuIJGup6Sg4uwg5KCpqyBTeXN3ZWxsX1JlY292ZXJ5LmlzbyBeKKSr7yBWZW50b3ksIFJ1ZnVzLCCiqODi46Cr7K2uqSCsoOioreteKQ0KZWNobyAgIDIuIIegr6jhoOLsIOHgoKfjIK2gIOSrpeiq4yBeKOSrpeiqoCCh46Sl4iCOkpSOkIyAkoiQjoKAjYBeKQ0KZWNoby4NCnNldCAiTU9ERT0iDQppZiBkZWZpbmVkIEFVVE8gKHNldCAiTU9ERT0xIikgZWxzZSAoc2V0IC9wICJNT0RFPSAggqDoIKLroa7gICgxIKirqCAyKTogIikNCmlmIG5vdCAiJU1PREUlIj09IjEiIGlmIG5vdCAiJU1PREUlIj09IjIiIGV4aXQgL2IgMA0KaWYgIiVNT0RFJSI9PSIyIiAoDQogIGVjaG8uDQogIGVjaG8gII+upKqr7ufxra3rpSDh6vGsreulIKSo4aqoOg0KICBwb3dlcnNoZWxsIC1Ob1Byb2ZpbGUgLUNvbW1hbmQgIkdldC1Wb2x1bWUgfCBXaGVyZS1PYmplY3QgRHJpdmVUeXBlIC1lcSAnUmVtb3ZhYmxlJyB8IEZvcm1hdC1UYWJsZSBEcml2ZUxldHRlcixGaWxlU3lzdGVtTGFiZWwsQHtuPSdTaXplIEdCJztlPXtbbWF0aF06OlJvdW5kKCRfLlNpemUvMUdCLDEpfX0gLUF1dG9TaXplIg0KICBzZXQgIlVTQj0iDQogIHNldCAvcCAiVVNCPSAggeOqoqAg5Kul6KqoLCCtoK/gqKyl4CBGOiAiDQogIGlmIG5vdCBkZWZpbmVkIFVTQiBleGl0IC9iIDANCiAgc2V0ICJVU0I9IVVTQjo6PSE6Ig0KICBpZiAvaSAiIVVTQiEiPT0iJVN5c3RlbURyaXZlJSIgKGVjaG8gneKuIOGo4eKlrK3rqSCkqOGqLiAmICVQQVVTRSUgJiBleGl0IC9iIDEpDQogIGVjaG8uDQogIGVjaG8gIIKRhSCEgI2Nm4UgjYAgIVVTQiEggZOEk5Igk4SAi4WNmy4NCiAgc2V0ICJPS0Y9Ig0KICBzZXQgL3AgIk9LRj0gIISr7yCv4K6krqumpa2o7yCioqWkqOKlIKHjqqLjIOSrpeiqqCCl6fEg4KCnOiAiDQogIHNldCAiT0tGPSFPS0Y6Oj0hOiINCiAgaWYgL2kgbm90ICIhT0tGISI9PSIhVVNCISIgKGVjaG8gjuKspa2lra4uICYgJVBBVVNFJSAmIGV4aXQgL2IgMCkNCikNCg0KZWNoby4NCmVjaG8gIFsxLzVdIIOu4q6iq+4g5KCpq+sgV2luUEUuLi4NCmlmIGV4aXN0ICIlV09SSyUiICgNCiAgZGlzbSAvVW5tb3VudC1JbWFnZSAvTW91bnREaXI6IiVXT1JLJVxtb3VudCIgL0Rpc2NhcmQgPm51bCAyPiYxDQogIHJkIC9zIC9xICIlV09SSyUiDQopDQpjYWxsIGNvcHlwZSBhbWQ2NCAiJVdPUkslIiA+bnVsDQppZiBlcnJvcmxldmVsIDEgKGVjaG8gjuiooaqgIGNvcHlwZS4gJiAlUEFVU0UlICYgZXhpdCAvYiAxKQ0KDQplY2hvICBbMi81XSCPrqSqq+7noO4grqHgoKcuLi4NCmRpc20gL01vdW50LUltYWdlIC9JbWFnZUZpbGU6IiVXT1JLJVxtZWRpYVxzb3VyY2VzXGJvb3Qud2ltIiAvSW5kZXg6MSAvTW91bnREaXI6IiVXT1JLJVxtb3VudCIgPm51bA0KaWYgZXJyb3JsZXZlbCAxIChlY2hvII7oqKGqoCCvrqSqq+7npa2o7yCuoeCgp6AuICYgJVBBVVNFJSAmIGV4aXQgL2IgMSkNCg0KZWNobyAgWzMvNV0ghK6hoKKr7+4gqq6sr66tpa3i6zogrqqtriBIVEEsIFdNSSwg4ealraDgqKgsIFBvd2VyU2hlbGwsIERJU00sIODj4eGqqKkg76frqi4uLg0KZm9yICUlUCBpbiAoV2luUEUtSFRBIFdpblBFLVdNSSBXaW5QRS1TY3JpcHRpbmcgV2luUEUtTmV0RlggV2luUEUtUG93ZXJTaGVsbCBXaW5QRS1TdG9yYWdlV01JIFdpblBFLURpc21DbWRsZXRzIFdpblBFLUVuaGFuY2VkU3RvcmFnZSBXaW5QRS1TZWN1cmVCb290Q21kbGV0cykgZG8gKA0KICBpZiBleGlzdCAiJU9DJVwlJVAuY2FiIiBkaXNtIC9JbWFnZToiJVdPUkslXG1vdW50IiAvQWRkLVBhY2thZ2UgL1BhY2thZ2VQYXRoOiIlT0MlXCUlUC5jYWIiID5udWwNCiAgaWYgZXhpc3QgIiVPQyVccnUtcnVcJSVQX3J1LXJ1LmNhYiIgZGlzbSAvSW1hZ2U6IiVXT1JLJVxtb3VudCIgL0FkZC1QYWNrYWdlIC9QYWNrYWdlUGF0aDoiJU9DJVxydS1ydVwlJVBfcnUtcnUuY2FiIiA+bnVsDQopDQppZiBleGlzdCAiJU9DJVxydS1ydVxscC5jYWIiICgNCiAgZGlzbSAvSW1hZ2U6IiVXT1JLJVxtb3VudCIgL0FkZC1QYWNrYWdlIC9QYWNrYWdlUGF0aDoiJU9DJVxydS1ydVxscC5jYWIiID5udWwNCiAgZGlzbSAvSW1hZ2U6IiVXT1JLJVxtb3VudCIgL1NldC1BbGxJbnRsOnJ1LVJVID5udWwNCiAgZGlzbSAvSW1hZ2U6IiVXT1JLJVxtb3VudCIgL1NldC1JbnB1dExvY2FsZTowNDA5OjAwMDAwNDA5OzA0MTk6MDAwMDA0MTkgPm51bA0KKQ0KDQplY2hvICBbNC81XSCErqGgoqvv7iCuqq2uIFN5c3dlbGwgUmVjb3ZlcnkgqCCgouKup6Cv4+GqLi4uDQptZCAiJVdPUkslXG1vdW50XFN5c3dlbGwiIDI+bnVsDQpjb3B5IC95ICIlTUUlcmVjb3ZlcnkuY21kIiAiJVdPUkslXG1vdW50XFN5c3dlbGxccmVjb3ZlcnkuY21kIiA+bnVsDQpjb3B5IC95ICIlTUUlcmVjb3ZlcnkuaHRhIiAiJVdPUkslXG1vdW50XFN5c3dlbGxccmVjb3ZlcnkuaHRhIiA+bnVsDQpyZW0giq6soK2koCBzeXN3ZWxsOiCu4qrg6+LsIK6qra4uIIGl4PHi4e8gqq6vqO8g4SDkq6XoqqggXiil4auoIKXh4uxeKSwgqK2g56UgqKcgrqHgoKegLg0Kc2V0ICJTQz0lV09SSyVcbW91bnRcV2luZG93c1xTeXN0ZW0zMlxzeXN3ZWxsLmNtZCINCj4iJVNDJSIgZWNobyBAZWNobyBvZmYNCj4+IiVTQyUiIGVjaG8gc2V0ICJTV1I9Ig0KPj4iJVNDJSIgZWNobyBmb3IgJSUlJUQgaW4gXihDIEQgRSBGIEcgSCBJIEogSyBMIE0gTiBPIFAgUSBSIFMgVCBVIFYgVyBZIFpeKSBkbyBpZiBleGlzdCAlJSUlRDpcU3lzd2VsbFxyZWNvdmVyeS5odGEgaWYgZXhpc3QgJSUlJUQ6XFN5c3dlbGxccmVjb3ZlcnkuY21kIGlmIG5vdCBkZWZpbmVkIFNXUiBzZXQgIlNXUj0lJSUlRDpcU3lzd2VsbCINCj4+IiVTQyUiIGVjaG8gaWYgbm90IGRlZmluZWQgU1dSIHNldCAiU1dSPVg6XFN5c3dlbGwiDQo+PiIlU0MlIiBlY2hvIGlmIGV4aXN0ICIlJVN5c3RlbVJvb3QlJVxTeXN0ZW0zMlxtc2h0YS5leGUiIF4oc3RhcnQgIiIgbXNodGEuZXhlICIlJVNXUiUlXHJlY292ZXJ5Lmh0YSJeKSBlbHNlIF4oY2FsbCAiJSVTV1IlJVxyZWNvdmVyeS5jbWQiXikNCnNldCAiU049JVdPUkslXG1vdW50XFdpbmRvd3NcU3lzdGVtMzJcc3RhcnRuZXQuY21kIg0KPiIlU04lIiBlY2hvIHdwZWluaXQNCj4+IiVTTiUiIGVjaG8gd3BldXRpbCBVcGRhdGVCb290SW5mbw0KPj4iJVNOJSIgZWNobyBjYWxsIHN5c3dlbGwuY21kDQo+PiIlU04lIiBlY2hvIGVjaG8gU3lzd2VsbCBSZWNvdmVyeS4gT3BlbiB0aGUgd2luZG93IGFnYWluOiBzeXN3ZWxsDQptZCAiJVdPUkslXG1lZGlhXFN5c3dlbGwiIDI+bnVsDQpjb3B5IC95ICIlTUUlcmVjb3ZlcnkuY21kIiAiJVdPUkslXG1lZGlhXFN5c3dlbGxccmVjb3ZlcnkuY21kIiA+bnVsDQpjb3B5IC95ICIlTUUlcmVjb3ZlcnkuaHRhIiAiJVdPUkslXG1lZGlhXFN5c3dlbGxccmVjb3ZlcnkuaHRhIiA+bnVsDQoNCmRpc20gL1VubW91bnQtSW1hZ2UgL01vdW50RGlyOiIlV09SSyVcbW91bnQiIC9Db21taXQgPm51bA0KaWYgZXJyb3JsZXZlbCAxIChlY2hvII7oqKGqoCDhruXgoK2lrajvIK6h4KCnoC4gJiAlUEFVU0UlICYgZXhpdCAvYiAxKQ0KDQplY2hvICBbNS81XSCHoK+o4euioO4uLi4NCmlmICIlTU9ERSUiPT0iMiIgKA0KICBjYWxsIE1ha2VXaW5QRU1lZGlhIC9VRkQgL0YgIiVXT1JLJSIgJVVTQiUNCikgZWxzZSAoDQogIGNhbGwgTWFrZVdpblBFTWVkaWEgL0lTTyAvRiAiJVdPUkslIiAiJUlTTyUiDQopDQppZiBlcnJvcmxldmVsIDEgKGVjaG8gjuiooaqgIKegr6jhqC4gJiAlUEFVU0UlICYgZXhpdCAvYiAxKQ0KZWNoby4NCmlmICIlTU9ERSUiPT0iMiIgKGVjaG8gIIOu4q6iri4glKul6KqgICVVU0IlIKOu4q6ioC4pIGVsc2UgKGVjaG8gIIOu4q6iri4glKCpqzogJUlTTyUuIJGqrq+o4OOp4qUgpaOuIK2gIOSrpeiq4yBWZW50b3kuKQ0KZWNoby4NCmVjaG8gIIqgqiCvrqvsp66ioOLs4e86IKLh4qCi7OKlIOSrpeiq4yCiIOGrrqygra3rqSCPiiwgr+CoIKKqq+7npa2oqCCtoKasqOKlIKqroKKo6OMNCmVjaG8gIKLroa7goCCnoKPg46eqqCBeKK6h6+etriBGMTIsIEYxMSwgRjggqKuoIEVzY14pIKggouuhpeCo4qUg5Kul6KrjIF4ooiBWZW50b3k6IFN5c3dlbGxfUmVjb3ZlcnleKS4NCmVjaG8gII6qra4gU3lzd2VsbCBSZWNvdmVyeSCu4qrgrqXi4e8g4aCsri4ghuPgraCrIKgg4a+g4fGtreulIOSgqavrIK+o6OPi4e8goiCvoK+q4yBTeXN3ZWxsDQplY2hvICCtoCCkqOGqpSwgouuh4KCtra6sIKKtqKfjIK6qraAgXiivriDjrK6r56CtqO4graAg5Kul6KqlXikuDQpyZCAvcyAvcSAiJVdPUkslIiAyPm51bA0KJVBBVVNFJQ0KZXhpdCAvYiAwDQo='
$script:PxeCs = @'
// Syswell: сервер сетевой загрузки (proxyDHCP + TFTP + HTTP) для Syswell Recovery.
// Встраивается в WinHelper.ps1 и компилируется через Add-Type. Существующий DHCP-сервер (роутер)
// продолжает раздавать адреса: этот сервер только подсказывает PXE-клиентам, откуда загрузиться.
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class SyswellPxeServer
{
    public string Root;
    public IPAddress Ip;
    public int HttpPort;
    public bool DhcpOn = true;
    public volatile bool Running;
    public int Offers, Transfers, Active;
    public ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
    UdpClient dhcp67, dhcp4011, tftp;
    HttpListener http;

    public SyswellPxeServer(string root, string ip, int httpPort)
    {
        Root = Path.GetFullPath(root);
        Ip = IPAddress.Parse(ip);
        HttpPort = httpPort;
    }

    void Ev(string s)
    {
        Events.Enqueue(s);
        string x;
        while (Events.Count > 1000) Events.TryDequeue(out x);
    }

    static UdpClient Bind(int port)
    {
        var u = new UdpClient();
        u.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        u.Client.Bind(new IPEndPoint(IPAddress.Any, port));
        u.EnableBroadcast = true;
        return u;
    }

    static void Spawn(ThreadStart f)
    {
        var t = new Thread(f);
        t.IsBackground = true;
        t.Start();
    }

    // Пустая строка: запущено. Иначе: текст ошибки.
    public string Start()
    {
        Running = true;
        try { tftp = Bind(69); } catch (Exception e) { Stop(); return "TFTP (порт 69): " + e.Message; }
        if (DhcpOn)
        {
            try { dhcp67 = Bind(67); dhcp4011 = Bind(4011); }
            catch (Exception e) { Stop(); return "DHCP (порт 67/4011, возможно, занят другим DHCP-сервером): " + e.Message; }
        }
        if (HttpPort > 0)
        {
            try { http = new HttpListener(); http.Prefixes.Add("http://+:" + HttpPort + "/pxe/"); http.Start(); }
            catch (Exception e) { Stop(); return "HTTP (порт " + HttpPort + "): " + e.Message; }
        }
        Spawn(TftpLoop);
        if (DhcpOn) { Spawn(delegate { DhcpLoop(dhcp67, false); }); Spawn(delegate { DhcpLoop(dhcp4011, true); }); }
        if (http != null) Spawn(HttpLoop);
        Ev("INFO|Сервер сетевой загрузки запущен на " + Ip);
        return "";
    }

    public void Stop()
    {
        Running = false;
        foreach (var u in new[] { tftp, dhcp67, dhcp4011 }) { try { if (u != null) u.Close(); } catch { } }
        try { if (http != null) { http.Stop(); http.Close(); } } catch { }
        tftp = dhcp67 = dhcp4011 = null; http = null;
    }

    // ---------------- proxyDHCP ----------------
    static Dictionary<int, byte[]> ParseOpts(byte[] p)
    {
        var d = new Dictionary<int, byte[]>();
        int i = 240;
        while (i < p.Length)
        {
            int code = p[i];
            if (code == 255) break;
            if (code == 0) { i++; continue; }
            if (i + 1 >= p.Length) break;
            int len = p[i + 1];
            if (i + 2 + len > p.Length) break;
            var v = new byte[len];
            Array.Copy(p, i + 2, v, 0, len);
            if (!d.ContainsKey(code)) d[code] = v;
            i += 2 + len;
        }
        return d;
    }

    static void Opt(List<byte> o, int code, byte[] v) { o.Add((byte)code); o.Add((byte)v.Length); o.AddRange(v); }

    public static string MacOf(byte[] p, int off)
    {
        var sb = new StringBuilder();
        for (int i = 0; i < 6; i++) sb.Append(p[off + i].ToString("X2"));
        return sb.ToString();
    }

    public byte[] BuildReply(byte[] p, bool is4011)
    {
        if (p.Length < 240 || p[0] != 1) return null;
        if (p[236] != 99 || p[237] != 130 || p[238] != 83 || p[239] != 99) return null;
        var opt = ParseOpts(p);
        byte[] v;
        if (!opt.TryGetValue(60, out v) || !Encoding.ASCII.GetString(v).StartsWith("PXEClient")) return null;
        if (!opt.TryGetValue(53, out v) || v.Length < 1) return null;
        int type = v[0], reply;
        if (type == 1 && !is4011) reply = 2;
        else if (type == 3)
        {
            if (!is4011)
            {
                byte[] sid;
                if (!opt.TryGetValue(54, out sid) || sid.Length != 4 || !new IPAddress(sid).Equals(Ip)) return null;
            }
            reply = 5;
        }
        else return null;
        int arch = 0;
        if (opt.TryGetValue(93, out v) && v.Length >= 2) arch = (v[0] << 8) | v[1];
        bool uefi;
        if (arch == 0) uefi = false;
        else if (arch == 7 || arch == 9) uefi = true;
        else { Ev("INFO|ПК " + MacOf(p, 28) + ": тип загрузки " + arch + " не поддерживается (нужен 64-битный UEFI или BIOS)"); return null; }
        string file = uefi ? "bootmgfw.efi" : "pxeboot.n12";
        string bcd = uefi ? "\\Boot\\BCD" : "\\Boot\\BCDbios";
        var r = new byte[236];
        r[0] = 2; r[1] = p[1]; r[2] = p[2]; r[3] = 0;
        Array.Copy(p, 4, r, 4, 4);       // xid
        Array.Copy(p, 10, r, 10, 2);     // flags
        if (is4011) Array.Copy(p, 12, r, 12, 4); // ciaddr
        Array.Copy(Ip.GetAddressBytes(), 0, r, 20, 4); // siaddr
        Array.Copy(p, 24, r, 24, 4);     // giaddr
        Array.Copy(p, 28, r, 28, 16);    // chaddr
        var sn = Encoding.ASCII.GetBytes(Ip.ToString()); Array.Copy(sn, 0, r, 44, Math.Min(sn.Length, 63));
        var fn = Encoding.ASCII.GetBytes(file); Array.Copy(fn, 0, r, 108, fn.Length);
        var o = new List<byte>(r);
        o.AddRange(new byte[] { 99, 130, 83, 99 });
        Opt(o, 53, new[] { (byte)reply });
        Opt(o, 54, Ip.GetAddressBytes());
        Opt(o, 60, Encoding.ASCII.GetBytes("PXEClient"));
        Opt(o, 66, Encoding.ASCII.GetBytes(Ip.ToString()));
        Opt(o, 67, Encoding.ASCII.GetBytes(file));
        if (opt.TryGetValue(97, out v)) Opt(o, 97, v);
        Opt(o, 43, new byte[] { 6, 1, 8, 255 });
        Opt(o, 252, Encoding.ASCII.GetBytes(bcd));
        o.Add(255);
        while (o.Count < 300) o.Add(0);
        if (reply == 2) Interlocked.Increment(ref Offers);
        Ev("INFO|ПК " + MacOf(p, 28) + " загружается по сети (" + (uefi ? "UEFI" : "BIOS") + ")");
        return o.ToArray();
    }

    void DhcpLoop(UdpClient u, bool is4011)
    {
        while (Running)
        {
            var from = new IPEndPoint(IPAddress.Any, 0);
            byte[] p;
            try { p = u.Receive(ref from); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            try
            {
                var r = BuildReply(p, is4011);
                if (r == null) continue;
                if (is4011) u.Send(r, r.Length, from);
                else u.Send(r, r.Length, new IPEndPoint(IPAddress.Broadcast, 68));
            }
            catch (Exception e) { Ev("INFO|DHCP: " + e.Message); }
        }
    }

    // ---------------- TFTP (RFC 1350 + blksize, tsize, windowsize) ----------------
    public string Resolve(string name)
    {
        name = name.Replace('\\', '/').Trim('/');
        if (name.Length == 0 || name.Contains("..")) return null;
        string cur = Root;
        foreach (var part in name.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
        {
            string hit = null;
            try
            {
                foreach (var e in Directory.GetFileSystemEntries(cur))
                    if (string.Equals(Path.GetFileName(e), part, StringComparison.OrdinalIgnoreCase)) { hit = e; break; }
            }
            catch { return null; }
            if (hit == null) return null;
            cur = hit;
        }
        // Служебная папка http (ответы для переустановки) по TFTP не отдаётся.
        string rel = cur.Substring(Root.Length).TrimStart('/', '\\');
        if (rel.StartsWith("http", StringComparison.OrdinalIgnoreCase) && (rel.Length == 4 || rel[4] == '/' || rel[4] == '\\')) return null;
        return File.Exists(cur) ? cur : null;
    }

    void TftpLoop()
    {
        while (Running)
        {
            var from = new IPEndPoint(IPAddress.Any, 0);
            byte[] p;
            try { p = tftp.Receive(ref from); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            if (p.Length < 4 || p[0] != 0 || p[1] != 1) continue;
            var pk = p; var cl = from;
            ThreadPool.QueueUserWorkItem(delegate { try { Serve(pk, cl); } catch (Exception e) { Ev("INFO|TFTP: " + e.Message); } });
        }
    }

    static void SendErr(UdpClient u, IPEndPoint to, int code, string msg)
    {
        var m = Encoding.ASCII.GetBytes(msg);
        var b = new byte[5 + m.Length];
        b[1] = 5; b[3] = (byte)code; Array.Copy(m, 0, b, 4, m.Length);
        try { u.Send(b, b.Length, to); } catch { }
    }

    public static long Unwrap(int n, long acked)
    {
        long c = (acked & ~0xFFFFL) + n;
        if (c < acked - 32768) c += 65536; else if (c > acked + 32768) c -= 65536;
        return c;
    }

    void Serve(byte[] p, IPEndPoint client)
    {
        var parts = new List<string>();
        int s = 2;
        for (int i = 2; i < p.Length; i++) if (p[i] == 0) { parts.Add(Encoding.ASCII.GetString(p, s, i - s)); s = i + 1; }
        if (parts.Count < 2) return;
        string name = parts[0];
        using (var u = new UdpClient(new IPEndPoint(IPAddress.Any, 0)))
        {
            u.Client.ReceiveTimeout = 1000;
            string path = Resolve(name);
            if (path == null) { SendErr(u, client, 1, "File not found"); return; }
            long size = new FileInfo(path).Length;
            int blk = 512, win = 1;
            var ack = new List<string>();
            for (int i = 2; i + 1 < parts.Count; i += 2)
            {
                string k = parts[i].ToLowerInvariant(), val = parts[i + 1]; int n;
                if (k == "blksize" && int.TryParse(val, out n)) { blk = Math.Max(8, Math.Min(n, 1456)); ack.Add(k); ack.Add(blk.ToString()); }
                else if (k == "tsize") { ack.Add(k); ack.Add(size.ToString()); }
                else if (k == "windowsize" && int.TryParse(val, out n)) { win = Math.Max(1, Math.Min(n, 64)); ack.Add(k); ack.Add(win.ToString()); }
                else if (k == "timeout" && int.TryParse(val, out n)) { u.Client.ReceiveTimeout = Math.Max(1, Math.Min(n, 10)) * 1000; ack.Add(k); ack.Add(n.ToString()); }
            }
            Interlocked.Increment(ref Active);
            try
            {
                var buf = new byte[4 + blk];
                var from = new IPEndPoint(IPAddress.Any, 0);
                if (ack.Count > 0)
                {
                    var o = new List<byte> { 0, 6 };
                    foreach (var x in ack) { o.AddRange(Encoding.ASCII.GetBytes(x)); o.Add(0); }
                    var oa = o.ToArray();
                    bool got = false;
                    for (int t = 0; t < 5 && !got && Running; t++)
                    {
                        u.Send(oa, oa.Length, client);
                        try
                        {
                            var r = u.Receive(ref from);
                            if (r.Length >= 4 && r[1] == 4 && r[2] == 0 && r[3] == 0) got = true;
                            else if (r.Length >= 2 && r[1] == 5) return;
                        }
                        catch (SocketException) { }
                    }
                    if (!got) return;
                }
                long total = size / blk + 1;
                long acked = 0;
                int retries = 0;
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16))
                {
                    while (acked < total && Running)
                    {
                        long end = Math.Min(acked + win, total);
                        for (long b = acked + 1; b <= end; b++)
                        {
                            fs.Position = (b - 1) * blk;
                            int n = 0, rd;
                            while (n < blk && (rd = fs.Read(buf, 4 + n, blk - n)) > 0) n += rd;
                            buf[0] = 0; buf[1] = 3; buf[2] = (byte)((b >> 8) & 0xFF); buf[3] = (byte)(b & 0xFF);
                            u.Send(buf, 4 + n, client);
                        }
                        try
                        {
                            // Ждём подтверждение, затем забираем все накопившиеся и берём самое дальнее.
                            bool first = true;
                            while (first || u.Available > 0)
                            {
                                first = false;
                                var r = u.Receive(ref from);
                                if (r.Length >= 4 && r[1] == 4)
                                {
                                    long idx = Unwrap((r[2] << 8) | r[3], acked);
                                    if (idx > acked && idx <= end) { acked = idx; retries = 0; }
                                }
                                else if (r.Length >= 2 && r[1] == 5) return;
                            }
                        }
                        catch (SocketException) { if (++retries > 8) { Ev("INFO|TFTP: ПК " + client.Address + " перестал отвечать при загрузке " + name); return; } }
                    }
                }
                if (acked >= total)
                {
                    Interlocked.Increment(ref Transfers);
                    if (size > 50L * 1024 * 1024) Ev("INFO|ПК " + client.Address + " получил образ Syswell Recovery (" + (size >> 20) + " МБ)");
                }
            }
            finally { Interlocked.Decrement(ref Active); }
        }
    }

    // ---------------- HTTP: режим ПК, файлы переустановки, ход работы ----------------
    static string San(string m)
    {
        if (m == null) return "";
        var sb = new StringBuilder();
        foreach (char c in m.ToUpperInvariant()) if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F')) sb.Append(c);
        return sb.Length == 12 ? sb.ToString() : "";
    }

    void HttpLoop()
    {
        while (Running)
        {
            HttpListenerContext c;
            try { c = http.GetContext(); } catch { if (!Running) return; Thread.Sleep(50); continue; }
            try { Handle(c); } catch (Exception e) { Ev("INFO|HTTP: " + e.Message); try { c.Response.StatusCode = 500; } catch { } }
            try { c.Response.Close(); } catch { }
        }
    }

    void Reply(HttpListenerContext c, byte[] b, string type)
    {
        c.Response.ContentType = type;
        c.Response.ContentLength64 = b.Length;
        c.Response.OutputStream.Write(b, 0, b.Length);
    }

    void Handle(HttpListenerContext c)
    {
        var q = c.Request.QueryString;
        string mac = San(q["mac"]);
        string act = c.Request.Url.AbsolutePath.ToLowerInvariant().TrimEnd('/');
        act = act.Substring(act.LastIndexOf('/') + 1);
        string dir = Path.Combine(Path.Combine(Root, "http"), mac);
        string ip = c.Request.RemoteEndPoint.Address.ToString();
        if (mac.Length == 0) { c.Response.StatusCode = 400; return; }
        switch (act)
        {
            case "mode":
                bool re = File.Exists(Path.Combine(dir, "deploy.cmd"));
                Ev("MODE|" + mac + "|" + ip + "|" + (re ? "reinstall" : "recovery"));
                Reply(c, Encoding.ASCII.GetBytes(re ? "reinstall" : "recovery"), "text/plain");
                break;
            case "file":
                string n = q["n"] ?? "";
                if (n != "deploy.cmd" && n != "unattend.xml") { c.Response.StatusCode = 404; return; }
                string f = Path.Combine(dir, n);
                if (!File.Exists(f)) { c.Response.StatusCode = 404; return; }
                Reply(c, File.ReadAllBytes(f), "application/octet-stream");
                break;
            case "log":
                string m = (q["m"] ?? "").Replace('|', '/');
                if (m.Length > 300) m = m.Substring(0, 300);
                Ev("LOG|" + mac + "|" + ip + "|" + m);
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            case "done":
                string ok = Path.Combine(dir, "deploy.cmd");
                if (File.Exists(ok)) { try { File.Delete(Path.Combine(dir, "deploy.done")); } catch { } File.Move(ok, Path.Combine(dir, "deploy.done")); }
                try { File.Delete(Path.Combine(dir, "unattend.xml")); } catch { }
                string nip = q["ip"] ?? ip;
                Ev("DONE|" + mac + "|" + nip.Replace('|', '/'));
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            case "ready":
                Ev("READY|" + mac + "|" + (q["ip"] ?? ip).Replace('|', '/'));
                Reply(c, Encoding.ASCII.GetBytes("ok"), "text/plain");
                break;
            default:
                c.Response.StatusCode = 404;
                break;
        }
    }
}
'@
$script:WebCs = @'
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
}
'@
$script:RecoveryHtaB64 = '77u/PCFET0NUWVBFIGh0bWw+DQo8aHRtbD4NCjxoZWFkPg0KPG1ldGEgaHR0cC1lcXVpdj0iQ29udGVudC1UeXBlIiBjb250ZW50PSJ0ZXh0L2h0bWw7IGNoYXJzZXQ9dXRmLTgiPg0KPG1ldGEgaHR0cC1lcXVpdj0iWC1VQS1Db21wYXRpYmxlIiBjb250ZW50PSJJRT05Ij4NCjx0aXRsZT5TeXN3ZWxsIFJlY292ZXJ5PC90aXRsZT4NCjxodGE6YXBwbGljYXRpb24gaWQ9ImFwcCIgYXBwbGljYXRpb25uYW1lPSJTeXN3ZWxsIFJlY292ZXJ5IiBib3JkZXI9InRoaW4iIGNhcHRpb249InllcyINCiAgc2hvd2ludGFza2Jhcj0ieWVzIiBzaW5nbGVpbnN0YW5jZT0ieWVzIiBzeXNtZW51PSJ5ZXMiIHdpbmRvd3N0YXRlPSJtYXhpbWl6ZSIgc2Nyb2xsPSJubyIgY29udGV4dG1lbnU9Im5vIiBzZWxlY3Rpb249Im5vIj4NCjwhLS0NCiAgU3lzd2VsbCBSZWNvdmVyeTog0LPRgNCw0YTQuNGH0LXRgdC60L7QtSDQvtC60L3QviDQt9Cw0LPRgNGD0LfQvtGH0L3QvtC5INGB0YDQtdC00YsgU3lzd2VsbCAoV2luUEUpLg0KICDQoNCw0LHQvtGC0LDQtdGCINC90LAgbXNodGEgKNC60L7QvNC/0L7QvdC10L3RgiBXaW5QRS1IVEEpLiDQmtCw0LbQtNC+0LUg0LTQtdC50YHRgtCy0LjQtSDQstGL0L/QvtC70L3Rj9C10YIgcmVjb3ZlcnkuY21kIC9kbyAuLi4NCiAg0LIg0L7RgtC00LXQu9GM0L3QvtC8INC+0LrQvdC1INC60L7QvdGB0L7Qu9C4LCDRh9GC0L7QsdGLINCx0YvQuyDQstC40LTQtdC9INGF0L7QtCDRgNCw0LHQvtGC0YsuDQotLT4NCjxzdHlsZT4NCiAgaHRtbCwgYm9keSB7IG1hcmdpbjogMDsgcGFkZGluZzogMDsgaGVpZ2h0OiAxMDAlOyB9DQogIGJvZHkgeyBiYWNrZ3JvdW5kOiAjMEUxMzExOyBjb2xvcjogI0YzRjZGMjsgZm9udC1mYW1pbHk6ICdTZWdvZSBVSScsIEFyaWFsLCBzYW5zLXNlcmlmOyBmb250LXNpemU6IDE0cHg7IG92ZXJmbG93OiBoaWRkZW47IH0NCiAgI3dyYXAgeyBwYWRkaW5nOiAyMnB4IDI4cHg7IH0NCiAgI3RvcCB7IG92ZXJmbG93OiBoaWRkZW47IG1hcmdpbi1ib3R0b206IDE4cHg7IH0NCiAgI2JyYW5kIHsgZmxvYXQ6IGxlZnQ7IGZvbnQtc2l6ZTogMjZweDsgZm9udC13ZWlnaHQ6IGJvbGQ7IH0NCiAgI2RvdCB7IGRpc3BsYXk6IGlubGluZS1ibG9jazsgd2lkdGg6IDE0cHg7IGhlaWdodDogMTRweDsgYm9yZGVyLXJhZGl1czogN3B4OyBiYWNrZ3JvdW5kOiAjM0REQzg0OyBtYXJnaW4tcmlnaHQ6IDEwcHg7IH0NCiAgI2JyYW5kIHNwYW4uc3ViIHsgY29sb3I6ICMzRERDODQ7IGZvbnQtd2VpZ2h0OiBub3JtYWw7IH0NCiAgI3N5c2luZm8geyBmbG9hdDogcmlnaHQ7IHRleHQtYWxpZ246IHJpZ2h0OyBjb2xvcjogI0E5QjhCMDsgZm9udC1zaXplOiAxM3B4OyBsaW5lLWhlaWdodDogMS41OyB9DQogICNzeXNpbmZvIGIgeyBjb2xvcjogI0YzRjZGMjsgfQ0KICAuaGVybyB7IGJhY2tncm91bmQ6ICMxQTI0MjA7IGJvcmRlcjogMXB4IHNvbGlkICMyQTM3MzI7IGJvcmRlci1yYWRpdXM6IDE0cHg7IHBhZGRpbmc6IDE4cHggMjJweDsgbWFyZ2luLWJvdHRvbTogMTZweDsgb3ZlcmZsb3c6IGhpZGRlbjsgfQ0KICAuaGVybyAudCB7IGZvbnQtc2l6ZTogMjBweDsgZm9udC13ZWlnaHQ6IGJvbGQ7IH0NCiAgLmhlcm8gLmQgeyBjb2xvcjogI0E5QjhCMDsgbWFyZ2luLXRvcDogNHB4OyB9DQogIC5oZXJvIC5idG5zIHsgZmxvYXQ6IHJpZ2h0OyBtYXJnaW4tdG9wOiAycHg7IH0NCiAgLm1haW4geyBiYWNrZ3JvdW5kOiAjM0REQzg0OyBjb2xvcjogIzBFMTMxMTsgYm9yZGVyOiAwOyBib3JkZXItcmFkaXVzOiAxMHB4OyBwYWRkaW5nOiAxMnB4IDI2cHg7IGZvbnQtc2l6ZTogMTZweDsgZm9udC13ZWlnaHQ6IGJvbGQ7IGN1cnNvcjogcG9pbnRlcjsgZm9udC1mYW1pbHk6ICdTZWdvZSBVSScsIEFyaWFsLCBzYW5zLXNlcmlmOyB9DQogIC5tYWluOmhvdmVyIHsgYmFja2dyb3VuZDogIzVCRTg5QTsgfQ0KICAuZ2hvc3QgeyBiYWNrZ3JvdW5kOiAjMUEyNDIwOyBjb2xvcjogI0YzRjZGMjsgYm9yZGVyOiAxcHggc29saWQgIzNBNDg0MjsgYm9yZGVyLXJhZGl1czogMTBweDsgcGFkZGluZzogMTFweCAxOHB4OyBmb250LXNpemU6IDE0cHg7IGN1cnNvcjogcG9pbnRlcjsgZm9udC1mYW1pbHk6ICdTZWdvZSBVSScsIEFyaWFsLCBzYW5zLXNlcmlmOyBtYXJnaW4tbGVmdDogOHB4OyB9DQogIC5naG9zdDpob3ZlciB7IGJvcmRlci1jb2xvcjogIzNEREM4NDsgfQ0KICB0YWJsZS5ncmlkIHsgd2lkdGg6IDEwMCU7IGJvcmRlci1jb2xsYXBzZTogc2VwYXJhdGU7IGJvcmRlci1zcGFjaW5nOiAxMHB4OyBtYXJnaW46IC0xMHB4OyB9DQogIHRhYmxlLmdyaWQgdGQgeyB3aWR0aDogMzMlOyBiYWNrZ3JvdW5kOiAjMTUxQzE5OyBib3JkZXI6IDFweCBzb2xpZCAjMkEzNzMyOyBib3JkZXItcmFkaXVzOiAxMnB4OyBwYWRkaW5nOiAxNHB4IDE2cHg7IHZlcnRpY2FsLWFsaWduOiB0b3A7IGN1cnNvcjogcG9pbnRlcjsgfQ0KICB0YWJsZS5ncmlkIHRkOmhvdmVyIHsgYm9yZGVyLWNvbG9yOiAjM0REQzg0OyBiYWNrZ3JvdW5kOiAjMUEyNDIwOyB9DQogIHRhYmxlLmdyaWQgdGQgLnQgeyBmb250LXNpemU6IDE1cHg7IGZvbnQtd2VpZ2h0OiBib2xkOyBtYXJnaW4tYm90dG9tOiAzcHg7IH0NCiAgdGFibGUuZ3JpZCB0ZCAuZCB7IGNvbG9yOiAjQTlCOEIwOyBmb250LXNpemU6IDEyLjVweDsgbGluZS1oZWlnaHQ6IDEuMzU7IH0NCiAgdGFibGUuZ3JpZCB0ZCAubiB7IGNvbG9yOiAjM0REQzg0OyBmb250LXdlaWdodDogYm9sZDsgZm9udC1zaXplOiAxMnB4OyBtYXJnaW4tYm90dG9tOiA0cHg7IH0NCiAgI2JvdHRvbSB7IG1hcmdpbi10b3A6IDE4cHg7IG92ZXJmbG93OiBoaWRkZW47IH0NCiAgI2JvdHRvbSAubGVmdCB7IGZsb2F0OiBsZWZ0OyBjb2xvcjogI0E5QjhCMDsgbGluZS1oZWlnaHQ6IDM0cHg7IH0NCiAgI2JvdHRvbSAucmlnaHQgeyBmbG9hdDogcmlnaHQ7IH0NCiAgI291dFNlbCB7IHdpZHRoOiAyMzBweDsgfQ0KICBzZWxlY3QgeyBiYWNrZ3JvdW5kOiAjMTUxQzE5OyBjb2xvcjogI0YzRjZGMjsgYm9yZGVyOiAxcHggc29saWQgIzNBNDg0MjsgcGFkZGluZzogNnB4OyBmb250LXNpemU6IDEzcHg7IGZvbnQtZmFtaWx5OiAnU2Vnb2UgVUknLCBBcmlhbCwgc2Fucy1zZXJpZjsgbWFyZ2luLXJpZ2h0OiAxNHB4OyB9DQogICNzdGF0dXMgeyBtYXJnaW4tdG9wOiAxNHB4OyBwYWRkaW5nOiAxMHB4IDE0cHg7IGJvcmRlci1yYWRpdXM6IDEwcHg7IGJhY2tncm91bmQ6ICMxNTFDMTk7IGJvcmRlcjogMXB4IHNvbGlkICMyQTM3MzI7IGNvbG9yOiAjQTlCOEIwOyB9DQogICNzdGF0dXMub2sgeyBib3JkZXItY29sb3I6ICMzRERDODQ7IGNvbG9yOiAjRjNGNkYyOyB9DQogICNzdGF0dXMud2FybiB7IGJvcmRlci1jb2xvcjogI0Y1QTUyNDsgY29sb3I6ICNGM0Y2RjI7IH0NCiAgI25vd2luIHsgZGlzcGxheTogbm9uZTsgYmFja2dyb3VuZDogIzJBMUUxMDsgYm9yZGVyOiAxcHggc29saWQgI0Y1QTUyNDsgYm9yZGVyLXJhZGl1czogMTRweDsgcGFkZGluZzogMThweCAyMnB4OyBtYXJnaW4tYm90dG9tOiAxNnB4OyBsaW5lLWhlaWdodDogMS41OyB9DQogIGxhYmVsIHsgY29sb3I6ICNBOUI4QjA7IH0NCjwvc3R5bGU+DQo8c2NyaXB0IHR5cGU9InRleHQvamF2YXNjcmlwdCI+DQp2YXIgc2ggPSBuZXcgQWN0aXZlWE9iamVjdCgnV1NjcmlwdC5TaGVsbCcpOw0KdmFyIGZzbyA9IG5ldyBBY3RpdmVYT2JqZWN0KCdTY3JpcHRpbmcuRmlsZVN5c3RlbU9iamVjdCcpOw0KdmFyIEhFUkUgPSAnJywgQ01EID0gJycsIFdJTiA9ICcnLCBPVVQgPSAnJywgRlcgPSAnJywgQlVTWSA9IGZhbHNlOw0KDQpmdW5jdGlvbiBoZXJlKCkgew0KICB2YXIgcCA9IHVuZXNjYXBlKGRvY3VtZW50LmxvY2F0aW9uLnBhdGhuYW1lIHx8ICcnKTsNCiAgcCA9IHAucmVwbGFjZSgvXC8vZywgJ1xcJyk7DQogIGlmIChwLmNoYXJBdCgwKSA9PSAnXFwnICYmIHAuY2hhckF0KDIpID09ICc6JykgcCA9IHAuc3Vic3RyKDEpOw0KICByZXR1cm4gZnNvLkdldFBhcmVudEZvbGRlck5hbWUocCk7DQp9DQpmdW5jdGlvbiBlbChpZCkgeyByZXR1cm4gZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQoaWQpOyB9DQpmdW5jdGlvbiBzeXNEcml2ZSgpIHsgcmV0dXJuIHNoLkV4cGFuZEVudmlyb25tZW50U3RyaW5ncygnJVN5c3RlbURyaXZlJScpLnRvVXBwZXJDYXNlKCk7IH0NCg0KZnVuY3Rpb24gZHJpdmVzKCkgew0KICB2YXIgcmVzID0gW10sIGUgPSBuZXcgRW51bWVyYXRvcihmc28uRHJpdmVzKTsNCiAgZm9yICg7ICFlLmF0RW5kKCk7IGUubW92ZU5leHQoKSkgew0KICAgIHZhciBkID0gZS5pdGVtKCk7DQogICAgdHJ5IHsgaWYgKCFkLklzUmVhZHkpIGNvbnRpbnVlOyB9IGNhdGNoICh4KSB7IGNvbnRpbnVlOyB9DQogICAgcmVzLnB1c2goZCk7DQogIH0NCiAgcmV0dXJuIHJlczsNCn0NCmZ1bmN0aW9uIGZpbmRXaW5kb3dzKCkgew0KICB2YXIgcmVzID0gW10sIHNkID0gc3lzRHJpdmUoKSwgZHMgPSBkcml2ZXMoKTsNCiAgZm9yICh2YXIgaSA9IDA7IGkgPCBkcy5sZW5ndGg7IGkrKykgew0KICAgIHZhciBMID0gZHNbaV0uRHJpdmVMZXR0ZXIgKyAnOic7DQogICAgaWYgKEwudG9VcHBlckNhc2UoKSA9PSBzZCkgY29udGludWU7DQogICAgaWYgKGZzby5GaWxlRXhpc3RzKEwgKyAnXFxXaW5kb3dzXFxTeXN0ZW0zMlxcY29uZmlnXFxTWVNURU0nKSkgcmVzLnB1c2goTCk7DQogIH0NCiAgcmV0dXJuIHJlczsNCn0NCmZ1bmN0aW9uIHNpemVHYihkKSB7IHRyeSB7IHJldHVybiBNYXRoLnJvdW5kKGQuVG90YWxTaXplIC8gMTA3Mzc0MTgyNCkgKyAnINCT0JEnOyB9IGNhdGNoICh4KSB7IHJldHVybiAnJzsgfSB9DQoNCi8vINCa0YPQtNCwINC/0LjRgdCw0YLRjCDQttGD0YDQvdCw0Lsg0Lgg0YHQv9Cw0YHRkdC90L3Ri9C1INGE0LDQudC70Ys6INGE0LvQtdGI0LrQsCDRgSDQv9Cw0L/QutC+0LkgU3lzd2VsbCwg0LjQvdCw0YfQtSDRgdGK0ZHQvNC90YvQuSDQtNC40YHQuiwg0LjQvdCw0YfQtSDQtNGA0YPQs9C+0Lkg0LTQuNGB0LouDQpmdW5jdGlvbiBmaWxsT3V0KCkgew0KICB2YXIgc2VsID0gZWwoJ291dFNlbCcpLCBzZCA9IHN5c0RyaXZlKCksIGRzID0gZHJpdmVzKCksIGJlc3QgPSAnJywgcmVtID0gJycsIG90aGVyID0gJyc7DQogIHNlbC5vcHRpb25zLmxlbmd0aCA9IDA7DQogIGZvciAodmFyIGkgPSAwOyBpIDwgZHMubGVuZ3RoOyBpKyspIHsNCiAgICB2YXIgZCA9IGRzW2ldLCBMID0gZC5Ecml2ZUxldHRlciArICc6JzsNCiAgICBpZiAoTC50b1VwcGVyQ2FzZSgpID09IHNkIHx8IGQuRHJpdmVUeXBlID09IDQpIGNvbnRpbnVlOw0KICAgIHZhciBsYWIgPSAnJzsgdHJ5IHsgbGFiID0gZC5Wb2x1bWVOYW1lOyB9IGNhdGNoICh4KSB7fQ0KICAgIHZhciBvID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnb3B0aW9uJyk7DQogICAgby52YWx1ZSA9IEwgKyAnXFxTeXN3ZWxsJzsNCiAgICBvLnRleHQgPSBMICsgJyAnICsgKGxhYiA/IGxhYiArICcgJyA6ICcnKSArICcoJyArIHNpemVHYihkKSArICcpJyArIChMID09IFdJTiA/ICcgLSDQtNC40YHQuiBXaW5kb3dzJyA6ICcnKTsNCiAgICBzZWwub3B0aW9ucy5hZGQobyk7DQogICAgaWYgKCFiZXN0ICYmIGZzby5GaWxlRXhpc3RzKEwgKyAnXFxTeXN3ZWxsXFxyZWNvdmVyeS5odGEnKSkgYmVzdCA9IG8udmFsdWU7DQogICAgaWYgKCFyZW0gJiYgZC5Ecml2ZVR5cGUgPT0gMSkgcmVtID0gby52YWx1ZTsNCiAgICBpZiAoIW90aGVyICYmIEwgIT0gV0lOKSBvdGhlciA9IG8udmFsdWU7DQogIH0NCiAgdmFyIG8yID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnb3B0aW9uJyk7DQogIG8yLnZhbHVlID0gc2QgKyAnXFxTeXN3ZWxsJzsNCiAgbzIudGV4dCA9IHNkICsgJyAo0LIg0L/QsNC80Y/RgtC4LCDQv9GA0L7Qv9Cw0LTRkdGCINC/0L7RgdC70LUg0L/QtdGA0LXQt9Cw0LPRgNGD0LfQutC4KSc7DQogIHNlbC5vcHRpb25zLmFkZChvMik7DQogIHZhciB3YW50ID0gYmVzdCB8fCByZW0gfHwgb3RoZXIgfHwgbzIudmFsdWU7DQogIGZvciAodmFyIGogPSAwOyBqIDwgc2VsLm9wdGlvbnMubGVuZ3RoOyBqKyspIGlmIChzZWwub3B0aW9uc1tqXS52YWx1ZSA9PSB3YW50KSBzZWwuc2VsZWN0ZWRJbmRleCA9IGo7DQogIE9VVCA9IHdhbnQ7DQp9DQoNCmZ1bmN0aW9uIHJlYWROYW1lKEwpIHsNCiAgdmFyIHRtcCA9IHNoLkV4cGFuZEVudmlyb25tZW50U3RyaW5ncygnJVRFTVAlJykgKyAnXFxzd19uYW1lLnR4dCcsIGluZm8gPSB7fTsNCiAgdHJ5IHsNCiAgICBzaC5SdW4oJ2NtZCAvYyAiIicgKyBDTUQgKyAnIiAvZG8gbmFtZSAvd2luICcgKyBMICsgJyA+ICInICsgdG1wICsgJyIgMj5udWwiJywgMCwgdHJ1ZSk7DQogICAgdmFyIGYgPSBmc28uT3BlblRleHRGaWxlKHRtcCwgMSk7DQogICAgd2hpbGUgKCFmLkF0RW5kT2ZTdHJlYW0pIHsNCiAgICAgIHZhciBzID0gZi5SZWFkTGluZSgpLCBrID0gcy5pbmRleE9mKCc9Jyk7DQogICAgICBpZiAoayA+IDApIGluZm9bcy5zdWJzdHIoMCwgayldID0gcy5zdWJzdHIoayArIDEpOw0KICAgIH0NCiAgICBmLkNsb3NlKCk7DQogIH0gY2F0Y2ggKHgpIHt9DQogIHJldHVybiBpbmZvOw0KfQ0KDQpmdW5jdGlvbiBzaG93V2luKCkgew0KICBXSU4gPSBlbCgnd2luU2VsJykudmFsdWU7DQogIHZhciBpID0gcmVhZE5hbWUoV0lOKTsNCiAgRlcgPSBpLkZXIHx8IEZXOw0KICB2YXIgbmFtZSA9IChpLlBOIHx8ICdXaW5kb3dzJykgKyAoaS5EViA/ICcgJyArIGkuRFYgOiAnJykgKyAoaS5DQiA/ICcgKNGB0LHQvtGA0LrQsCAnICsgaS5DQiArICcpJyA6ICcnKTsNCiAgZWwoJ3N5c2luZm8nKS5pbm5lckhUTUwgPSAnPGI+JyArIG5hbWUgKyAnPC9iPiDQvdCwINC00LjRgdC60LUgPGI+JyArIFdJTiArICc8L2I+PGJyPtCX0LDQs9GA0YPQt9C60LA6ICcgKyAoRlcgfHwgJz8nKSArDQogICAgJyAmbmJzcDvCtyZuYnNwOyDQodGA0LXQtNCwOiAnICsgc3lzRHJpdmUoKTsNCiAgZmlsbE91dCgpOw0KfQ0KDQpmdW5jdGlvbiBpbml0KCkgew0KICBIRVJFID0gaGVyZSgpOw0KICBDTUQgPSBIRVJFICsgJ1xccmVjb3ZlcnkuY21kJzsNCiAgaWYgKCFmc28uRmlsZUV4aXN0cyhDTUQpKSB7IHNldFN0YXR1cygn0KDRj9C00L7QvCDRgSDQvtC60L3QvtC8INC90LXRgiByZWNvdmVyeS5jbWQ6ICcgKyBDTUQsICd3YXJuJyk7IH0NCiAgdmFyIHdzID0gZmluZFdpbmRvd3MoKSwgc2VsID0gZWwoJ3dpblNlbCcpOw0KICBzZWwub3B0aW9ucy5sZW5ndGggPSAwOw0KICBmb3IgKHZhciBpID0gMDsgaSA8IHdzLmxlbmd0aDsgaSsrKSB7DQogICAgdmFyIG8gPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdvcHRpb24nKTsgby52YWx1ZSA9IHdzW2ldOyBvLnRleHQgPSAnV2luZG93cyDQvdCwICcgKyB3c1tpXTsgc2VsLm9wdGlvbnMuYWRkKG8pOw0KICB9DQogIGlmICghd3MubGVuZ3RoKSB7DQogICAgZWwoJ25vd2luJykuc3R5bGUuZGlzcGxheSA9ICdibG9jayc7DQogICAgZWwoJ3dvcmsnKS5zdHlsZS5kaXNwbGF5ID0gJ25vbmUnOw0KICAgIGVsKCdzeXNpbmZvJykuaW5uZXJIVE1MID0gJ1dpbmRvd3Mg0L3QtSDQvdCw0LnQtNC10L3QsDxicj7QodGA0LXQtNCwOiAnICsgc3lzRHJpdmUoKTsNCiAgICBmaWxsT3V0KCk7DQogICAgcmV0dXJuOw0KICB9DQogIHNob3dXaW4oKTsNCn0NCg0KZnVuY3Rpb24gc2V0U3RhdHVzKHQsIGNscykgeyB2YXIgcyA9IGVsKCdzdGF0dXMnKTsgcy5pbm5lckhUTUwgPSB0OyBzLmNsYXNzTmFtZSA9IGNscyB8fCAnJzsgfQ0KDQp2YXIgTkFNRVMgPSB7IGRpYWc6ICfQlNC40LDQs9C90L7RgdGC0LjQutCwJywgZml4Ym9vdDogJ9CY0YHQv9GA0LDQstC70LXQvdC40LUg0LfQsNCz0YDRg9C30LrQuCcsIGNoazogJ9Cf0YDQvtCy0LXRgNC60LAg0LTQuNGB0LrQsCcsIHNmYzogJ9Cf0YDQvtCy0LXRgNC60LAg0YHQuNGB0YLQtdC80L3Ri9GFINGE0LDQudC70L7QsicsDQogIGRpc206ICfQktC+0YHRgdGC0LDQvdC+0LLQu9C10L3QuNC1INC60L7QvNC/0L7QvdC10L3RgtC+0LInLCBwZW5kaW5nOiAn0J7RgtC80LXQvdCwINC30LDQstC40YHRiNC40YUg0L7QsdC90L7QstC70LXQvdC40LknLCBzYWZlbW9kZTogJ9CR0LXQt9C+0L/QsNGB0L3Ri9C5INGA0LXQttC40LwnLA0KICByZXN0b3JlOiAn0KLQvtGH0LrQsCDQstC+0YHRgdGC0LDQvdC+0LLQu9C10L3QuNGPJywgcmVzY3VlOiAn0KHQv9Cw0YHQtdC90LjQtSDRhNCw0LnQu9C+0LInLCBmdWxscmVwYWlyOiAn0J/QvtC70L3Ri9C5INGA0LXQvNC+0L3RgicgfTsNCg0KZnVuY3Rpb24gcnVuKGEpIHsNCiAgaWYgKEJVU1kgfHwgIVdJTikgcmV0dXJuOw0KICBPVVQgPSBlbCgnb3V0U2VsJykudmFsdWU7DQogIHZhciBleHRyYSA9IChhID09ICdjaGsnICYmIGVsKCdjaGtGdWxsJykuY2hlY2tlZCkgPyAnIC9mdWxsJyA6ICcnOw0KICBCVVNZID0gdHJ1ZTsNCiAgc2V0U3RhdHVzKCfQktGL0L/QvtC70L3Rj9C10YLRgdGPOiA8Yj4nICsgTkFNRVNbYV0gKyAnPC9iPi4g0KXQvtC0INGA0LDQsdC+0YLRiyDQstC40LTQtdC9INCyINC+0LrQvdC1INC60L7QvdGB0L7Qu9C4LicsICd3YXJuJyk7DQogIHdpbmRvdy5zZXRUaW1lb3V0KGZ1bmN0aW9uICgpIHsNCiAgICB2YXIgcmMgPSAtMTsNCiAgICB0cnkgew0KICAgICAgcmMgPSBzaC5SdW4oJ2NtZCAvYyAiIicgKyBDTUQgKyAnIiAvZG8gJyArIGEgKyAnIC93aW4gJyArIFdJTiArICcgL291dCAiJyArIE9VVCArICciJyArIGV4dHJhICsgJyInLCAxLCB0cnVlKTsNCiAgICB9IGNhdGNoICh4KSB7IHNldFN0YXR1cygn0J3QtSDRg9C00LDQu9C+0YHRjCDQt9Cw0L/Rg9GB0YLQuNGC0Yw6ICcgKyB4Lm1lc3NhZ2UsICd3YXJuJyk7IEJVU1kgPSBmYWxzZTsgcmV0dXJuOyB9DQogICAgQlVTWSA9IGZhbHNlOw0KICAgIHZhciB3aGVyZSA9IE9VVCArICdcXFN5c3dlbGxfcmVjb3ZlcnlfbG9nLnR4dCc7DQogICAgaWYgKGEgPT0gJ3Jlc2N1ZScpIHdoZXJlID0gT1VUICsgJyAo0L/QsNC/0LrQsCDCq9Ch0L/QsNGB0ZHQvdC90YvQtV/RhNCw0LnQu9GLXy4uLsK7KSc7DQogICAgc2V0U3RhdHVzKCc8Yj4nICsgTkFNRVNbYV0gKyAnPC9iPjog0LPQvtGC0L7QstC+LiDQltGD0YDQvdCw0Lsg0Lgg0YDQtdC30YPQu9GM0YLQsNGC0Ys6ICcgKyB3aGVyZSArDQogICAgICAoYSA9PSAnZnVsbHJlcGFpcicgfHwgYSA9PSAnZml4Ym9vdCcgPyAnLiDQotC10L/QtdGA0Ywg0L/QtdGA0LXQt9Cw0LPRgNGD0LfQuNGC0LUg0LrQvtC80L/RjNGO0YLQtdGALicgOiAnJyksICdvaycpOw0KICB9LCA2MCk7DQp9DQoNCmZ1bmN0aW9uIGNtZExpbmUoKSB7IHNoLlJ1bignY21kIC9rIGNkIC9kICcgKyAoV0lOIHx8ICdYOicpICsgJ1xcJywgMSwgZmFsc2UpOyB9DQpmdW5jdGlvbiBjbGFzc2ljKCkgeyBzaC5SdW4oJ2NtZCAvYyAiIicgKyBDTUQgKyAnIicgKyAoT1VUID8gJyAvb3V0ICInICsgZWwoJ291dFNlbCcpLnZhbHVlICsgJyInIDogJycpICsgJyInLCAxLCBmYWxzZSk7IH0NCmZ1bmN0aW9uIGZpbGVzKCkgeyBzaC5SdW4oJ25vdGVwYWQuZXhlJywgMSwgZmFsc2UpOyBzZXRTdGF0dXMoJ9CSINCR0LvQvtC60L3QvtGC0LUg0L7RgtC60YDQvtC50YLQtSDCq9Ck0LDQudC7wrsgLSDCq9Ce0YLQutGA0YvRgtGMwrssINCy0YvQsdC10YDQuNGC0LUgwqvQktGB0LUg0YTQsNC50LvRi8K7OiDRgtCw0Lwg0LzQvtC20L3QviDRgdC80L7RgtGA0LXRgtGMLCDQutC+0L/QuNGA0L7QstCw0YLRjCDQuCDQstGB0YLQsNCy0LvRj9GC0Ywg0YTQsNC50LvRiy4nLCAnJyk7IH0NCmZ1bmN0aW9uIHBvd2VyKHIpIHsgc2guUnVuKCd3cGV1dGlsICcgKyAociA/ICdyZWJvb3QnIDogJ3NodXRkb3duJyksIDAsIGZhbHNlKTsgfQ0KPC9zY3JpcHQ+DQo8L2hlYWQ+DQo8Ym9keSBvbmxvYWQ9ImluaXQoKSI+DQo8ZGl2IGlkPSJ3cmFwIj4NCiAgPGRpdiBpZD0idG9wIj4NCiAgICA8ZGl2IGlkPSJicmFuZCI+PHNwYW4gaWQ9ImRvdCI+PC9zcGFuPlN5c3dlbGwgPHNwYW4gY2xhc3M9InN1YiI+UmVjb3Zlcnk8L3NwYW4+PC9kaXY+DQogICAgPGRpdiBpZD0ic3lzaW5mbyI+0JjRidGDIFdpbmRvd3MuLi48L2Rpdj4NCiAgPC9kaXY+DQoNCiAgPGRpdiBpZD0ibm93aW4iPg0KICAgIDxiPldpbmRvd3Mg0L3QsCDQtNC40YHQutCw0YUg0L3QtSDQvdCw0LnQtNC10L3QsC48L2I+PGJyPg0KICAgINCV0YHQu9C4INC00LjRgdC6INC30LDRiNC40YTRgNC+0LLQsNC9IEJpdExvY2tlciwg0L7RgtC60YDQvtC50YLQtSDQutC+0LzQsNC90LTQvdGD0Y4g0YHRgtGA0L7QutGDINC4INGA0LDQt9Cx0LvQvtC60LjRgNGD0LnRgtC1INC10LPQvjoNCiAgICBtYW5hZ2UtYmRlIC11bmxvY2sgQzogLVJlY292ZXJ5UGFzc3dvcmQg0JLQkNCoLdCa0JvQrtCnICjQutC70Y7RhyDQtdGB0YLRjCDQvdCwIGFjY291bnQubWljcm9zb2Z0LmNvbS9kZXZpY2VyZWNvdmVyeWtleSksDQogICAg0LfQsNGC0LXQvCDQvdCw0LbQvNC40YLQtSDCq9CY0YHQutCw0YLRjCDRgdC90L7QstCwwrsuPGJyPg0KICAgINCV0YHQu9C4INC00LjRgdC6INC90LUg0LLQuNC00LXQvSDRgdC+0LLRgdC10LwsIFdpbmRvd3Mg0L3Rg9C20LXQvSDQtNGA0LDQudCy0LXRgCDQutC+0L3RgtGA0L7Qu9C70LXRgNCwIChSQUlELCBJbnRlbCBSU1QsIFZNRCkg0LjQu9C4INC00LjRgdC6INC90LXQuNGB0L/RgNCw0LLQtdC9Ljxicj48YnI+DQogICAgPGJ1dHRvbiBjbGFzcz0ibWFpbiIgb25jbGljaz0iZWwoJ25vd2luJykuc3R5bGUuZGlzcGxheT0nbm9uZSc7ZWwoJ3dvcmsnKS5zdHlsZS5kaXNwbGF5PSdibG9jayc7aW5pdCgpIj7QmNGB0LrQsNGC0Ywg0YHQvdC+0LLQsDwvYnV0dG9uPg0KICAgIDxidXR0b24gY2xhc3M9Imdob3N0IiBvbmNsaWNrPSJjbWRMaW5lKCkiPtCa0L7QvNCw0L3QtNC90LDRjyDRgdGC0YDQvtC60LA8L2J1dHRvbj4NCiAgICA8YnV0dG9uIGNsYXNzPSJnaG9zdCIgb25jbGljaz0iZmlsZXMoKSI+0KTQsNC50LvRizwvYnV0dG9uPg0KICA8L2Rpdj4NCg0KICA8ZGl2IGlkPSJ3b3JrIj4NCiAgICA8ZGl2IGNsYXNzPSJoZXJvIj4NCiAgICAgIDxkaXYgY2xhc3M9ImJ0bnMiPg0KICAgICAgICA8YnV0dG9uIGNsYXNzPSJtYWluIiBvbmNsaWNrPSJydW4oJ2Z1bGxyZXBhaXInKSI+0J/QvtGH0LjQvdC40YLRjCDQsNCy0YLQvtC80LDRgtC40YfQtdGB0LrQuDwvYnV0dG9uPg0KICAgICAgICA8YnV0dG9uIGNsYXNzPSJnaG9zdCIgb25jbGljaz0icnVuKCdkaWFnJykiPtCh0L3QsNGH0LDQu9CwINC00LjQsNCz0L3QvtGB0YLQuNC60LA8L2J1dHRvbj4NCiAgICAgIDwvZGl2Pg0KICAgICAgPGRpdiBjbGFzcz0idCI+V2luZG93cyDQvdC1INC30LDQv9GD0YHQutCw0LXRgtGB0Y8g0LjQu9C4INGA0LDQsdC+0YLQsNC10YIg0YEg0L7RiNC40LHQutCw0LzQuD88L2Rpdj4NCiAgICAgIDxkaXYgY2xhc3M9ImQiPlN5c3dlbGwg0L/QviDQv9C+0YDRj9C00LrRgyDQuNGB0L/RgNCw0LLQuNGCINC30LDQs9GA0YPQt9GH0LjQuiwg0LTQuNGB0LosINGB0LjRgdGC0LXQvNC90YvQtSDRhNCw0LnQu9GLINC4INC60L7QvNC/0L7QvdC10L3RgtGLIFdpbmRvd3MuINCe0LHRi9GH0L3QviAzMC05MCDQvNC40L3Rg9GCLjwvZGl2Pg0KICAgIDwvZGl2Pg0KDQogICAgPHRhYmxlIGNsYXNzPSJncmlkIj4NCiAgICAgIDx0cj4NCiAgICAgICAgPHRkIG9uY2xpY2s9InJ1bignZGlhZycpIj48ZGl2IGNsYXNzPSJuIj4xPC9kaXY+PGRpdiBjbGFzcz0idCI+0JTQuNCw0LPQvdC+0YHRgtC40LrQsDwvZGl2PjxkaXYgY2xhc3M9ImQiPtCn0YLQviDRgdC70L7QvNCw0L3Qvjog0LfQsNCz0YDRg9C30LrQsCwg0LTQuNGB0LosINC+0LHQvdC+0LLQu9C10L3QuNGPLCDRgdC40L3QuNC1INGN0LrRgNCw0L3Riy4g0J3QuNGH0LXQs9C+INC90LUg0LzQtdC90Y/QtdGCLjwvZGl2PjwvdGQ+DQogICAgICAgIDx0ZCBvbmNsaWNrPSJydW4oJ2ZpeGJvb3QnKSI+PGRpdiBjbGFzcz0ibiI+MjwvZGl2PjxkaXYgY2xhc3M9InQiPtCY0YHQv9GA0LDQstC40YLRjCDQt9Cw0LPRgNGD0LfQutGDPC9kaXY+PGRpdiBjbGFzcz0iZCI+0JLQvtGB0YHRgtCw0L3QvtCy0LjRgiDQt9Cw0LPRgNGD0LfRh9C40Log0LggQkNELCDQtdGB0LvQuCBXaW5kb3dzINC90LUg0YHRgtCw0YDRgtGD0LXRgiDQuNC70Lgg0YfRkdGA0L3Ri9C5INGN0LrRgNCw0L0uPC9kaXY+PC90ZD4NCiAgICAgICAgPHRkIG9uY2xpY2s9ImlmKGV2ZW50LnNyY0VsZW1lbnQudGFnTmFtZSE9J0lOUFVUJylydW4oJ2NoaycpIj48ZGl2IGNsYXNzPSJuIj4zPC9kaXY+PGRpdiBjbGFzcz0idCI+0J/RgNC+0LLQtdGA0LjRgtGMINC00LjRgdC6PC9kaXY+PGRpdiBjbGFzcz0iZCI+Q0hLRFNLINGBINC40YHQv9GA0LDQstC70LXQvdC40LXQvCDQvtGI0LjQsdC+0LouIDxsYWJlbD48aW5wdXQgdHlwZT0iY2hlY2tib3giIGlkPSJjaGtGdWxsIj4g0L/QvtC70L3QsNGPINC/0YDQvtCy0LXRgNC60LAgKNGH0LDRgdGLKTwvbGFiZWw+PC9kaXY+PC90ZD4NCiAgICAgIDwvdHI+DQogICAgICA8dHI+DQogICAgICAgIDx0ZCBvbmNsaWNrPSJydW4oJ3NmYycpIj48ZGl2IGNsYXNzPSJuIj40PC9kaXY+PGRpdiBjbGFzcz0idCI+0KHQuNGB0YLQtdC80L3Ri9C1INGE0LDQudC70Ys8L2Rpdj48ZGl2IGNsYXNzPSJkIj5TRkMg0L/RgNC+0LLQtdGA0LjRgiDQuCDQt9Cw0LzQtdC90LjRgiDQv9C+0LLRgNC10LbQtNGR0L3QvdGL0LUg0YTQsNC50LvRiyBXaW5kb3dzLiAxMC0zMCDQvNC40L3Rg9GCLjwvZGl2PjwvdGQ+DQogICAgICAgIDx0ZCBvbmNsaWNrPSJydW4oJ2Rpc20nKSI+PGRpdiBjbGFzcz0ibiI+NTwvZGl2PjxkaXYgY2xhc3M9InQiPtCa0L7QvNC/0L7QvdC10L3RgtGLIFdpbmRvd3M8L2Rpdj48ZGl2IGNsYXNzPSJkIj5ESVNNINCy0L7RgdGB0YLQsNC90L7QstC40YIg0YXRgNCw0L3QuNC70LjRidC1INC60L7QvNC/0L7QvdC10L3RgtC+0LIuINCb0YPRh9GI0LUg0YEg0YPRgdGC0LDQvdC+0LLQvtGH0L3Ri9C8INC+0LHRgNCw0LfQvtC8INGA0Y/QtNC+0LwuPC9kaXY+PC90ZD4NCiAgICAgICAgPHRkIG9uY2xpY2s9InJ1bigncGVuZGluZycpIj48ZGl2IGNsYXNzPSJuIj42PC9kaXY+PGRpdiBjbGFzcz0idCI+0JfQsNCy0LjRgdGI0LjQtSDQvtCx0L3QvtCy0LvQtdC90LjRjzwvZGl2PjxkaXYgY2xhc3M9ImQiPtCe0YLQvNC10L3QuNGCINC+0LHQvdC+0LLQu9C10L3QuNC1LCDQv9C+0YHQu9C1INC60L7RgtC+0YDQvtCz0L4gV2luZG93cyDQvdC1INC30LDQs9GA0YPQttCw0LXRgtGB0Y8uPC9kaXY+PC90ZD4NCiAgICAgIDwvdHI+DQogICAgICA8dHI+DQogICAgICAgIDx0ZCBvbmNsaWNrPSJydW4oJ3NhZmVtb2RlJykiPjxkaXYgY2xhc3M9Im4iPjc8L2Rpdj48ZGl2IGNsYXNzPSJ0Ij7QkdC10LfQvtC/0LDRgdC90YvQuSDRgNC10LbQuNC8PC9kaXY+PGRpdiBjbGFzcz0iZCI+0JLQutC70Y7Rh9C40YLRjCDQuNC70Lgg0LLRi9C60LvRjtGH0LjRgtGMINC30LDQs9GA0YPQt9C60YMg0LIg0LHQtdC30L7Qv9Cw0YHQvdC+0Lwg0YDQtdC20LjQvNC1LjwvZGl2PjwvdGQ+DQogICAgICAgIDx0ZCBvbmNsaWNrPSJydW4oJ3Jlc3RvcmUnKSI+PGRpdiBjbGFzcz0ibiI+ODwvZGl2PjxkaXYgY2xhc3M9InQiPtCi0L7Rh9C60LAg0LLQvtGB0YHRgtCw0L3QvtCy0LvQtdC90LjRjzwvZGl2PjxkaXYgY2xhc3M9ImQiPtCe0YLQutCw0YLQuNGC0YwgV2luZG93cyDQuiDRgdC+0YHRgtC+0Y/QvdC40Y4sINC60L7Qs9C00LAg0LLRgdGRINGA0LDQsdC+0YLQsNC70L4uPC9kaXY+PC90ZD4NCiAgICAgICAgPHRkIG9uY2xpY2s9InJ1bigncmVzY3VlJykiPjxkaXYgY2xhc3M9Im4iPjk8L2Rpdj48ZGl2IGNsYXNzPSJ0Ij7QodC/0LDRgdGC0Lgg0LvQuNGH0L3Ri9C1INGE0LDQudC70Ys8L2Rpdj48ZGl2IGNsYXNzPSJkIj7QoNCw0LHQvtGH0LjQuSDRgdGC0L7Quywg0JTQvtC60YPQvNC10L3RgtGLLCDQpNC+0YLQviwg0JfQsNCz0YDRg9C30LrQuCDQstGB0LXRhSDQv9C+0LvRjNC30L7QstCw0YLQtdC70LXQuSDQsiDQv9Cw0L/QutGDINGB0L7RhdGA0LDQvdC10L3QuNGPLjwvZGl2PjwvdGQ+DQogICAgICA8L3RyPg0KICAgIDwvdGFibGU+DQogIDwvZGl2Pg0KDQogIDxkaXYgaWQ9ImJvdHRvbSI+DQogICAgPGRpdiBjbGFzcz0ibGVmdCI+DQogICAgICBXaW5kb3dzOiA8c2VsZWN0IGlkPSJ3aW5TZWwiIG9uY2hhbmdlPSJzaG93V2luKCkiPjwvc2VsZWN0Pg0KICAgICAg0KHQvtGF0YDQsNC90Y/RgtGMINC20YPRgNC90LDQuyDQuCDRhNCw0LnQu9GLOiA8c2VsZWN0IGlkPSJvdXRTZWwiPjwvc2VsZWN0Pg0KICAgIDwvZGl2Pg0KICAgIDxkaXYgY2xhc3M9InJpZ2h0Ij4NCiAgICAgIDxidXR0b24gY2xhc3M9Imdob3N0IiBvbmNsaWNrPSJmaWxlcygpIj7QpNCw0LnQu9GLPC9idXR0b24+DQogICAgICA8YnV0dG9uIGNsYXNzPSJnaG9zdCIgb25jbGljaz0iY21kTGluZSgpIj7QmtC+0LzQsNC90LTQvdCw0Y8g0YHRgtGA0L7QutCwPC9idXR0b24+DQogICAgICA8YnV0dG9uIGNsYXNzPSJnaG9zdCIgb25jbGljaz0iY2xhc3NpYygpIj7QotC10LrRgdGC0L7QstC+0LUg0LzQtdC90Y48L2J1dHRvbj4NCiAgICAgIDxidXR0b24gY2xhc3M9Imdob3N0IiBvbmNsaWNrPSJwb3dlcih0cnVlKSI+0J/QtdGA0LXQt9Cw0LPRgNGD0LfQuNGC0Yw8L2J1dHRvbj4NCiAgICAgIDxidXR0b24gY2xhc3M9Imdob3N0IiBvbmNsaWNrPSJwb3dlcihmYWxzZSkiPtCS0YvQutC70Y7Rh9C40YLRjDwvYnV0dG9uPg0KICAgIDwvZGl2Pg0KICA8L2Rpdj4NCiAgPGRpdiBpZD0ic3RhdHVzIj7QktGL0LHQtdGA0LjRgtC1INC00LXQudGB0YLQstC40LUuINCV0YHQu9C4INC90LUg0LfQvdCw0LXRgtC1LCDRh9GC0L4g0LLRi9Cx0YDQsNGC0YwsINC90LDQttC80LjRgtC1IMKr0J/QvtGH0LjQvdC40YLRjCDQsNCy0YLQvtC80LDRgtC40YfQtdGB0LrQuMK7LjwvZGl2Pg0KPC9kaXY+DQo8L2JvZHk+DQo8L2h0bWw+DQo='

# ------------------------------------------------------------------------------------
#  Шаги действий (что запускается в фоне)
# ------------------------------------------------------------------------------------

$script:RestoreStep = S-Ps (SB {
    # Защита системы нужна для точек восстановления; если она была выключена, Windows её включит.
    try { Enable-ComputerRestore -Drive ($env:SystemDrive + '\') -ErrorAction SilentlyContinue; 'Защита системы для диска ' + $env:SystemDrive + ' включена (нужна для точек восстановления).' } catch {}
    try {
        $before = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | Select-Object -Last 1)
        $beforeSeq = $null; if ($before.Count -gt 0) { $beforeSeq = $before[0].SequenceNumber }
        $wv = $null
        Checkpoint-Computer -Description 'Syswell' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction SilentlyContinue -WarningVariable wv
        $after = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | Select-Object -Last 1)
        $afterSeq = $null; if ($after.Count -gt 0) { $afterSeq = $after[0].SequenceNumber }
        if ($null -ne $afterSeq -and $afterSeq -ne $beforeSeq) { 'Точка восстановления создана.' }
        else {
            $why = 'Windows создаёт не больше одной точки в сутки, и сегодня точка уже есть.'
            if ($wv) { $why = [string]$wv[0] }
            'Новая точка восстановления НЕ создана (это не мешает работе): ' + $why
        }
    } catch {
        'Точку восстановления создать не удалось (это не мешает работе): ' + $_.Exception.Message
    }
})

$script:Actions = New-Object System.Collections.ArrayList
function Add-Action {
    param($Id, $Group, $Title, $Desc, $Admin, $Risk, $Time, $Steps)
    [void]$script:Actions.Add(@{ Id = $Id; Group = $Group; Title = $Title; Desc = $Desc; Admin = $Admin; Risk = $Risk; Time = $Time; Steps = $Steps })
}

$gDiag = 'Диагностика (только чтение, ничего не меняет)'
$gSys  = 'Системные файлы и обновления Windows'
$gNet  = 'Сеть и скачивание'
$gClean = 'Очистка и ускорение'
$gSet  = 'Настройки Windows'
$gPower = 'Перезагрузка и завершение работы'
$gPrint = 'Принтеры'

# ---------- Диагностика ----------
Add-Action 'net-diag' $gDiag 'Проверить интернет и DNS' 'Проверяет по шагам: есть ли сетевой адаптер, связь с роутером, интернет, DNS и порт HTTPS. В конце говорит простым языком, где проблема.' $false 'low' '10-20 сек' @( (S-Fn 'Invoke-NetDiag') )
Add-Action 'events-errors' $gDiag 'Показать последние ошибки Windows' 'Выводит серьёзные ошибки из журнала «Система» за 3 дня. По названию источника и коду проще найти причину сбоя.' $false 'low' '5-20 сек' @(
    (S-Ps (SB {
        try {
            $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-3) } -MaxEvents 40 -ErrorAction Stop
            foreach ($e in $ev) {
                $msg = ($e.Message -split "`r?`n")[0]
                if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + '...' }
                ('{0:dd.MM HH:mm}  {1,-30} #{2,-6} {3}' -f $e.TimeCreated, $e.ProviderName, $e.Id, $msg)
            }
        } catch {
            if ([string]$_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { 'Серьёзных ошибок за 3 дня не найдено (это хорошо).' }
            else { 'Не удалось прочитать журнал «Система»: ' + $_.Exception.Message }
        }
    })) )
Add-Action 'bsod-trace' $gDiag 'Найти следы «синих экранов» и внезапных перезагрузок' 'Ищет события Kernel-Power 41 (ПК перезагрузился внезапно) и файлы дампов за 30 дней. Код ошибки BSOD можно потом найти в «Справочнике ошибок».' $false 'low' '5-15 сек' @(
    (S-Ps (SB {
        $d = (Get-Date).AddDays(-30)
        $k = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41; StartTime = $d } -ErrorAction SilentlyContinue)
        'Внезапных перезагрузок (Kernel-Power 41) за 30 дней: ' + $k.Count
        foreach ($e in ($k | Select-Object -First 8)) { '  ' + $e.TimeCreated.ToString('dd.MM.yyyy HH:mm') }
        $dm = @()
        if ($IsAdmin) {
            $dm = @(Get-ChildItem (Join-Path $env:windir 'Minidump') -Filter *.dmp -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $d })
            'Файлов дампов (Minidump) за 30 дней: ' + $dm.Count
            foreach ($f in ($dm | Select-Object -First 8)) { '  ' + $f.Name + '  ' + $f.LastWriteTime.ToString('dd.MM.yyyy HH:mm') }
        } else {
            'Файлы дампов (Minidump) не проверены: папку можно прочитать только с правами администратора.'
        }
        if ($k.Count -eq 0 -and $dm.Count -eq 0 -and -not $IsAdmin) { 'Внезапных перезагрузок нет. Чтобы проверить и файлы дампов, запустите программу от имени администратора.' }
        elseif ($k.Count -eq 0 -and $dm.Count -eq 0) { 'Следов синих экранов не найдено.' } else { 'Есть следы сбоев: проверьте диск (раздел «Диски»), память (mdsched), драйверы и температуры.' }
    })) )
Add-Action 'services-health' $gDiag 'Проверить ключевые службы Windows' 'Показывает состояние служб, без которых не работают обновления, сеть, печать и установка программ.' $false 'low' '3-5 сек' @(
    (S-Ps (SB {
        $names = 'RpcSs', 'Winmgmt', 'EventLog', 'Dnscache', 'CryptSvc', 'BITS', 'wuauserv', 'Spooler', 'W32Time', 'msiserver', 'UsoSvc'
        Get-Service -Name $names -ErrorAction SilentlyContinue | Select-Object Name, Status, StartType | Format-Table -AutoSize
        'Подсказка: StartType = Disabled у RpcSs, Winmgmt, CryptSvc, BITS, wuauserv, msiserver - это проблема (служба отключена).'
    })) )
Add-Action 'startup-list' $gDiag 'Показать, что запускается вместе с Windows' 'Список программ автозагрузки. Лишние программы замедляют вход в систему.' $false 'low' '3-5 сек' @(
    (S-Ps (SB {
        # На новых сборках Windows (например, 26300) WMI отдаёт кавычки в Command как &#34; - раскодируем.
        Get-CimInstance Win32_StartupCommand |
            Select-Object Name, @{ N = 'Command'; E = { [System.Net.WebUtility]::HtmlDecode([string]$_.Command) } }, Location |
            Format-Table -AutoSize -Wrap
    })) )
Add-Action 'big-files' $gDiag 'Найти самые большие файлы в профиле пользователя' 'Показывает 20 самых больших файлов в вашей папке пользователя: помогает понять, куда делось место.' $false 'low' '1-5 мин' @(
    (S-Ps (SB {
        Get-ChildItem -Path $env:USERPROFILE -Recurse -File -Force -ErrorAction SilentlyContinue |
            Sort-Object Length -Descending | Select-Object -First 20 |
            ForEach-Object { '{0,9:N0} МБ  {1}' -f ($_.Length / 1MB), $_.FullName }
    })) )
Add-Action 'proxy-show' $gDiag 'Показать настройки прокси' 'Неправильный прокси - частая причина «не скачивается» и «не обновляется». Показывает системный прокси и прокси пользователя.' $false 'low' '2 сек' @(
    (S-Exe 'netsh.exe' @('winhttp', 'show', 'proxy')),
    (S-Ps (SB {
        $k = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        'Прокси пользователя включён (ProxyEnable): ' + $k.ProxyEnable
        'Адрес прокси (ProxyServer): ' + $k.ProxyServer
        'Файл автонастройки (AutoConfigURL): ' + $k.AutoConfigURL
    })) )
Add-Action 'devices-problems' $gDiag 'Найти устройства с ошибками драйверов' 'Показывает оборудование, у которого Windows видит проблему: нет драйвера, драйвер сломан или устройство отключено. Это частая причина «не работает звук / Wi-Fi / камера».' $false 'low' '3-10 сек' @(
    (S-Ps (SB {
        $bad = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.Status -and $_.Status -ne 'OK' -and $_.Status -ne 'Unknown' })
        if ($bad.Count -eq 0) { 'Устройств с ошибками не найдено (это хорошо).' }
        else {
            'Устройств с проблемами: ' + $bad.Count
            $bad | Sort-Object Class, FriendlyName | Select-Object Status, Class, FriendlyName, InstanceId | Format-Table -AutoSize -Wrap
            'Что делать: установите драйвер с сайта производителя ноутбука или материнской платы, либо обновите Windows (драйверы приходят через Центр обновления).'
        }
    })) )
Add-Action 'net-connections' $gDiag 'Показать, какие программы сейчас выходят в интернет' 'Список активных сетевых подключений и программ, которые их открыли. Помогает найти, что «съедает» интернет, или заметить подозрительную программу.' $false 'low' '3-10 сек' @(
    (S-Ps (SB {
        $procs = @{}
        foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue)) { $procs[[int]$pr.Id] = $pr.ProcessName }
        $c = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' })
        'Активных подключений: ' + $c.Count
        $c | Sort-Object OwningProcess | Select-Object @{ N = 'Программа'; E = { $procs[[int]$_.OwningProcess] } }, @{ N = 'PID'; E = { $_.OwningProcess } }, RemoteAddress, RemotePort, LocalPort | Format-Table -AutoSize
    })) )
Add-Action 'battery-report' $gDiag 'Отчёт о батарее ноутбука' 'Создаёт отчёт Windows о батарее: заводская и текущая ёмкость (износ), история зарядов. Отчёт откроется в браузере и сохранится на Рабочем столе. На обычном ПК без батареи отчёт будет пустым.' $false 'low' '5-10 сек' @(
    (S-Ps (SB {
        $out = Join-Path ([Environment]::GetFolderPath('Desktop')) 'battery-report.html'
        $r = (powercfg /batteryreport /output $out 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and (Test-Path $out)) { 'Отчёт сохранён: ' + $out; Start-Process $out }
        else { 'Не удалось создать отчёт (возможно, у компьютера нет батареи): ' + $r }
    })) )
Add-Action 'license-check' $gDiag 'Проверить активацию Windows и Office (лицензия или пиратская)' 'Показывает, активированы ли Windows и Microsoft Office и каким способом: OEM, розничная или цифровая лицензия, подписка Microsoft 365 или корпоративный KMS. Ищет следы активаторов (KMSAuto, KMSpico, AAct и подобных), которые часто содержат вирусы. Ничего не меняет.' $false 'low' '10-30 сек' @( (S-Fn 'Invoke-LicenseCheck') )
Add-Action 'virus-quick' $gDiag 'Быстрая проверка на вирусы (Защитник Windows)' 'Запускает быструю проверку встроенным антивирусом: память, автозагрузка и системные папки. Найденные угрозы Защитник обезвреживает сам. Занимает 2-10 минут.' $false 'low' '2-10 мин' @( (S-Fn 'Invoke-VirusScan') )
Add-Action 'suspicious-check' $gDiag 'Найти подозрительные настройки (hosts, прокси, браузеры, автозагрузка)' 'Проверяет места, которые меняют вирусы и рекламные программы: файл hosts, прокси, DNS, принудительные расширения и стартовые страницы браузеров, программы автозагрузки без подписи, задания планировщика и исключения антивируса. Только чтение.' $false 'low' '10-30 сек' @( (S-Fn 'Invoke-SuspiciousCheck') )
Add-Action 'hardware-info' $gDiag 'Сведения о компьютере (модель, серийный номер, комплектующие)' 'Показывает модель и серийный номер, процессор, память, видеокарту, диски, сеть и батарею, а также ссылку для проверки гарантии у производителя.' $false 'low' '3-10 сек' @( (S-Fn 'Invoke-HardwareInfo') )
Add-Action 'clean-scan' $gClean 'Посчитать, сколько места можно освободить' 'Считает временные файлы, кэш обновлений, отчёты об ошибках, кэш браузеров и корзину. Ничего не удаляет.' $false 'low' '10-60 сек' @( (S-Fn 'Invoke-CleanScan') )
Add-Action 'drivers-backup' $gSys 'Сохранить копию всех драйверов на Рабочий стол' 'Копирует установленные сторонние драйверы (видеокарта, звук, Wi-Fi, принтеры) в папку на Рабочем столе. Пригодится после переустановки Windows: в папке лежит инструкция, как вернуть драйверы.' $true 'low' '1-5 мин' @(
    (S-Ps (SB {
        $desk = [Environment]::GetFolderPath('Desktop')
        $dest = Join-Path $desk ('Syswell_drivers_' + (Get-Date -Format 'yyyy-MM-dd'))
        [void](New-Item -ItemType Directory -Force -Path $dest)
        'Копирую драйверы в ' + $dest + ' ...'
        $out = & pnputil.exe /export-driver * $dest 2>&1
        $n = @(Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.inf' -ErrorAction SilentlyContinue).Count
        $readme = @(
            'Копия драйверов, сделанная программой Syswell ' + (Get-Date).ToString('dd.MM.yyyy HH:mm'),
            'Компьютер: ' + $env:COMPUTERNAME,
            '',
            'Как вернуть драйверы после переустановки Windows:',
            '1. Скопируйте эту папку на новый Windows (например, через флешку).',
            '2. Нажмите правой кнопкой по кнопке «Пуск» и выберите «Терминал (администратор)».',
            '3. Выполните команду (путь замените на свой):',
            '   pnputil /add-driver "' + $dest + '\*.inf" /subdirs /install',
            '',
            'Либо через Syswell: режим Pro, вкладка «Принтеры», кнопка установки драйвера из папки.'
        )
        Set-Content -LiteralPath (Join-Path $dest 'КАК ВЕРНУТЬ ДРАЙВЕРЫ.txt') -Value $readme -Encoding UTF8
        if ($n -gt 0) {
            'Готово: сохранено драйверов: ' + $n + '. Папка: ' + $dest
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $dest + '"')
        } else {
            'Не удалось сохранить драйверы. Ответ pnputil:'
            $out | ForEach-Object { '  ' + $_ }
        }
    })) )
Add-Action 'memtest' $gDiag 'Проверить оперативную память (при перезагрузке)' 'Открывает встроенное средство проверки памяти Windows. Оно предложит перезагрузить компьютер и проверит память до запуска Windows (10-20 минут). Помогает при синих экранах и случайных зависаниях.' $true 'low' '10-20 мин после перезагрузки' @(
    (S-Ps (SB { Start-Process mdsched.exe; 'Открыто окно «Средство проверки памяти Windows». Выберите «Выполнить перезагрузку и проверку». Результат будет в журнале событий после загрузки.' })) )

# ---------- Системные файлы и обновления ----------
Add-Action 'sfc' $gSys 'Проверить и восстановить системные файлы (SFC)' 'Проверяет защищённые файлы Windows и заменяет повреждённые. Безопасно. Можно запускать при странных ошибках и тормозах.' $true 'low' '5-20 мин' @( (S-Exe 'sfc.exe' @('/scannow') 'unicode') )
Add-Action 'dism-check' $gSys 'Проверить хранилище компонентов (DISM)' 'Только проверка (ничего не меняет): есть ли повреждения в хранилище, из которого Windows восстанавливает файлы.' $true 'low' '3-15 мин' @(
    (S-Exe 'DISM.exe' @('/Online', '/Cleanup-Image', '/CheckHealth')),
    (S-Exe 'DISM.exe' @('/Online', '/Cleanup-Image', '/ScanHealth')) )
Add-Action 'dism-restore' $gSys 'Полное восстановление системных файлов (DISM + SFC)' 'Сначала восстанавливает хранилище компонентов (скачивает эталонные файлы через интернет), затем запускает SFC. Помогает, когда обычный SFC не справился. Нужен интернет.' $true 'low' '15-40 мин' @(
    (S-Exe 'DISM.exe' @('/Online', '/Cleanup-Image', '/RestoreHealth')),
    (S-Exe 'sfc.exe' @('/scannow') 'unicode') )
Add-Action 'chkdsk-scan' $gSys 'Проверить файловую систему диска C: (CHKDSK /scan)' 'Онлайн-проверка ошибок файловой системы без остановки работы. Ничего не удаляет.' $true 'low' '2-15 мин' @( (S-Exe 'chkdsk.exe' @($env:SystemDrive, '/scan')) )
Add-Action 'wmi-verify' $gSys 'Проверить базу WMI' 'Проверяет репозиторий WMI. Ошибки «Сервер RPC недоступен» и пустые данные о системе часто связаны с ним.' $true 'low' '10-30 сек' @( (S-Exe 'winmgmt.exe' @('/verifyrepository')) )
Add-Action 'wu-reset' $gSys 'Сбросить Центр обновления Windows' 'Останавливает службы обновления, переименовывает кэш обновлений (SoftwareDistribution и catroot2) и запускает службы заново. Лечит «обновление зависло», ошибки 0x80070002, 0x8024xxxx. После этого перезагрузите ПК.' $true 'medium' '1-3 мин' @(
    (S-Ps (SB {
        foreach ($s in 'wuauserv', 'cryptSvc', 'bits', 'msiserver', 'UsoSvc', 'DoSvc') {
            try { Stop-Service -Name $s -Force -ErrorAction Stop; 'Остановлена служба: ' + $s } catch { 'Служба ' + $s + ': ' + $_.Exception.Message }
        }
        $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
        foreach ($p in @((Join-Path $env:windir 'SoftwareDistribution'), (Join-Path $env:windir 'System32\catroot2'))) {
            if (Test-Path $p) {
                try { Rename-Item -Path $p -NewName ((Split-Path $p -Leaf) + '.old_' + $ts) -ErrorAction Stop; 'Переименовано: ' + $p }
                catch { 'Не удалось переименовать ' + $p + ' - ' + $_.Exception.Message }
            } else { 'Не найдено (пропущено): ' + $p }
        }
        foreach ($s in 'cryptSvc', 'bits', 'msiserver', 'wuauserv') {
            try { Start-Service -Name $s -ErrorAction Stop; 'Запущена служба: ' + $s } catch { 'Служба ' + $s + ': ' + $_.Exception.Message }
        }
        'Готово. Перезагрузите ПК и проверьте обновления. Первая проверка после сброса может идти долго.'
    })) )
Add-Action 'services-fix' $gSys 'Включить отключённые важные службы' 'Если важные службы (обновления, BITS, установщик, печать, WMI) отключены, то ничего не работает. Действие возвращает им нормальный тип запуска и пробует запустить. Службы, которые Windows защищает, могут не поддаваться.' $true 'medium' '5-20 сек' @(
    (S-Ps (SB {
        $want = @(
            @{ N = 'wuauserv'; T = 'Manual' }, @{ N = 'BITS'; T = 'Manual' }, @{ N = 'CryptSvc'; T = 'Automatic' },
            @{ N = 'msiserver'; T = 'Manual' }, @{ N = 'Winmgmt'; T = 'Automatic' }, @{ N = 'EventLog'; T = 'Automatic' },
            @{ N = 'Spooler'; T = 'Automatic' }, @{ N = 'W32Time'; T = 'Manual' }, @{ N = 'UsoSvc'; T = 'Manual' }, @{ N = 'Dnscache'; T = 'Automatic' }
        )
        foreach ($w in $want) {
            $svc = Get-Service -Name $w.N -ErrorAction SilentlyContinue
            if ($null -eq $svc) { $w.N + ': служба не найдена'; continue }
            if ($svc.StartType -eq 'Disabled') {
                try { Set-Service -Name $w.N -StartupType $w.T -ErrorAction Stop; $w.N + ': тип запуска изменён с Disabled на ' + $w.T }
                catch { $w.N + ': не удалось изменить - ' + $_.Exception.Message }
            }
            if ($w.T -eq 'Automatic') {
                $svc.Refresh()
                if ($svc.Status -ne 'Running') {
                    try { Start-Service -Name $w.N -ErrorAction Stop; $w.N + ': запущена' } catch { $w.N + ': не удалось запустить - ' + $_.Exception.Message }
                }
            }
        }
        'Готово. Если службы снова становятся Disabled - ищите причину в групповой политике или в «оптимизаторах» системы.'
    })) )
Add-Action 'component-cleanup' $gSys 'Очистить хранилище компонентов Windows (старые обновления)' 'Удаляет устаревшие версии системных файлов, оставшиеся после обновлений (папка WinSxS). Освобождает от сотен мегабайт до нескольких гигабайт. Безопасно, но после этого нельзя удалить уже установленные обновления.' $true 'low' '5-20 мин' @( (S-Exe 'DISM.exe' @('/Online', '/Cleanup-Image', '/StartComponentCleanup')) )
Add-Action 'netfx3' $gSys 'Установить .NET Framework 3.5' 'Нужен многим старым программам. Windows скачает компонент через интернет.' $true 'low' '2-10 мин' @( (S-Exe 'DISM.exe' @('/Online', '/Enable-Feature', '/FeatureName:NetFx3', '/All')) )
Add-Action 'reregister-apps' $gSys 'Перерегистрировать встроенные приложения Windows' 'Лечит неработающие «Пуск», «Параметры», Магазин, Калькулятор. Красные ошибки для части системных пакетов - это нормально. Долго.' $true 'medium' '3-15 мин' @(
    (S-Ps (SB {
        $pk = @(Get-AppxPackage -AllUsers | Where-Object { $_.InstallLocation -and (Test-Path ($_.InstallLocation + '\AppXManifest.xml')) })
        $i = 0; $ok = 0; $fail = 0
        foreach ($p in $pk) {
            $i++
            try { Add-AppxPackage -DisableDevelopmentMode -Register ($p.InstallLocation + '\AppXManifest.xml') -ErrorAction Stop; $ok++ } catch { $fail++ }
            if ($i % 25 -eq 0) { 'Обработано пакетов: ' + $i + ' из ' + $pk.Count }
        }
        'Готово. Успешно: ' + $ok + ', с ошибками: ' + $fail + '. Перезагрузите ПК.'
    })) )
Add-Action 'gpupdate' $gSys 'Обновить групповые политики' 'Принудительно применяет групповые политики (имеет смысл на компьютерах в домене).' $false 'low' '10-60 сек' @( (S-Exe 'gpupdate.exe' @('/force')) )
Add-Action 'updates-list' $gSys 'Показать установленные обновления Windows' 'Список установленных обновлений (KB) с датой установки, от новых к старым. Полезно перед удалением проблемного обновления (раздел выше в этой вкладке - «Обновления Windows»).' $false 'low' '5-15 сек' @(
    (S-Ps (SB {
        $items = @(Get-HotFix | Sort-Object InstalledOn -Descending)
        'Установленных обновлений: ' + $items.Count
        foreach ($h in $items) {
            $d = if ($h.InstalledOn) { $h.InstalledOn.ToString('dd.MM.yyyy') } else { '(дата неизвестна)' }
            $h.HotFixID + "`t" + $h.Description + "`t" + $d + "`t" + $h.InstalledBy
        }
    })) )
Add-Action 'defender-update' $gSys 'Обновить базы Защитника и запустить быструю проверку' 'Обновляет сигнатуры Microsoft Defender и запускает быстрое сканирование. Если стоит сторонний антивирус, Защитник может быть отключён.' $true 'low' '3-15 мин' @(
    (S-Ps (SB {
        try { Update-MpSignature -ErrorAction Stop; 'Базы обновлены.' } catch { 'Обновление баз не удалось: ' + $_.Exception.Message }
        try { Start-MpScan -ScanType QuickScan -ErrorAction Stop; 'Быстрая проверка завершена.' } catch { 'Проверка не запущена: ' + $_.Exception.Message }
    })) )

# ---------- Сеть и скачивание ----------
Add-Action 'winget-fix' $gNet 'Исправить скачивание программ через winget' 'Проверяет, установлен ли winget, при необходимости регистрирует его, сбрасывает и обновляет источники пакетов. Лечит ошибки «Failed to update source», 0x8a15000f.' $false 'low' '30-90 сек' @( (S-Fn 'Invoke-WingetFix') )
Add-Action 'dns-flush' $gNet 'Очистить кэш DNS' 'Помогает, когда сайт «не открывается» после смены адреса или DNS.' $true 'low' '1 сек' @( (S-Exe 'ipconfig.exe' @('/flushdns')) )
Add-Action 'time-sync' $gNet 'Синхронизировать время' 'Неправильные дата и время ломают HTTPS, сертификаты, скачивание и обновления.' $true 'low' '10 сек' @(
    (S-Ps (SB { try { Start-Service -Name w32time -ErrorAction Stop; 'Служба времени запущена.' } catch { 'Служба времени: ' + $_.Exception.Message } })),
    (S-Exe 'w32tm.exe' @('/resync', '/force')),
    (S-Exe 'w32tm.exe' @('/query', '/status')) )
Add-Action 'net-prepare' $gNet 'Подготовить этот ПК к обслуживанию по сети' 'Один раз на каждом ПК, который будут обслуживать с главного компьютера: включает общий доступ к файлам в брандмауэре, службы сервера и удалённого управления заданиями, разрешает вход администратора по сети (LocalAccountTokenFilterPolicy).' $true 'medium' '10 сек' @(
    (S-Ps (SB {
        try { Set-Service -Name LanmanServer -StartupType Automatic; Start-Service -Name LanmanServer -ErrorAction Stop; 'Служба «Сервер» (общий доступ) работает.' } catch { 'Служба «Сервер»: ' + $_.Exception.Message }
        try { Set-Service -Name Schedule -StartupType Automatic -ErrorAction SilentlyContinue } catch {}
        try { Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502' -ErrorAction Stop; 'Брандмауэр: общий доступ к файлам разрешён.' } catch { 'Брандмауэр (общий доступ): ' + $_.Exception.Message }
        try { Enable-NetFirewallRule -Group '@FirewallAPI.dll,-33252' -ErrorAction Stop; 'Брандмауэр: удалённое управление заданиями разрешено.' } catch { 'Брандмауэр (задания): ' + $_.Exception.Message }
        try { New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name LocalAccountTokenFilterPolicy -Value 1 -PropertyType DWord -Force | Out-Null; 'Вход локального администратора по сети разрешён.' } catch { 'Реестр: ' + $_.Exception.Message }
        try { $p = Get-NetConnectionProfile -ErrorAction Stop | Where-Object { $_.NetworkCategory -eq 'Public' }; foreach ($x in $p) { Set-NetConnectionProfile -InterfaceIndex $x.InterfaceIndex -NetworkCategory Private -ErrorAction Stop; 'Сеть «' + $x.Name + '» переведена в «Частная».' } } catch {}
        'Готово. Этот ПК можно обслуживать с главного компьютера по IP: ' + ((Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' } | ForEach-Object { $_.IPAddress }) -join ', ')
    }))
)
Add-Action 'net-reset' $gNet 'Сбросить сеть (Winsock, IP, прокси WinHTTP, DNS)' 'Лечит «сеть есть, а интернета нет», последствия VPN и вирусов. Нужна перезагрузка. Сохранённые IP-настройки адаптеров могут сброситься.' $true 'medium' '10-30 сек' @(
    (S-Exe 'netsh.exe' @('winsock', 'reset')),
    (S-Exe 'netsh.exe' @('int', 'ip', 'reset')),
    (S-Exe 'netsh.exe' @('winhttp', 'reset', 'proxy')),
    (S-Exe 'ipconfig.exe' @('/flushdns')) )
Add-Action 'dns-public' $gNet 'Задать публичные DNS (8.8.8.8 и 1.1.1.1)' 'Если DNS провайдера не отдаёт адреса, сайты не открываются, а ping 8.8.8.8 идёт - это поможет. Можно отменить кнопкой «Отменить это действие» сразу после выполнения - она вернёт именно те адреса, что были.' $true 'medium' '5 сек' @(
    (S-Ps (SB {
        $cs = $null; try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop } catch {}
        if ($cs -and $cs.PartOfDomain) {
            'Компьютер состоит в домене (' + $cs.Domain + '). Публичные DNS сломают вход в домен и доступ к сетевым ресурсам, поэтому DNS НЕ изменён. Обратитесь к администратору сети.'
            return
        }
        $undoLines = New-Object System.Collections.Generic.List[string]
        $upAll = @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })
        # Только физические адаптеры (Ethernet, Wi-Fi): VPN, Hyper-V и прочие виртуальные не трогаем.
        $up = @($upAll | Where-Object { $_.HardwareInterface })
        foreach ($v in @($upAll | Where-Object { -not $_.HardwareInterface })) { 'Пропущен виртуальный адаптер (VPN, Hyper-V и т. п.): ' + $v.Name }
        foreach ($a in $up) {
            # Были ли адреса DNS заданы вручную? Ручные адреса хранятся в NameServer, полученные от роутера - в DhcpNameServer.
            # Если вручную ничего не было задано, отмена вернёт автоматическое получение DNS, а не «заморозит» адреса роутера.
            $static = ''
            try { $static = [string](Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $a.InterfaceGuid) -Name NameServer -ErrorAction Stop).NameServer } catch {}
            $old = @()
            if ($static.Trim()) { $old = @($static -split '[,\s]+' | Where-Object { $_ }) }
            if ($old.Count -gt 0) { $undoLines.Add('Set-DnsClientServerAddress -InterfaceIndex ' + $a.ifIndex + " -ServerAddresses @('" + ($old -join "','") + "')") }
            else { $undoLines.Add('Set-DnsClientServerAddress -InterfaceIndex ' + $a.ifIndex + ' -ResetServerAddresses') }
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses ('8.8.8.8', '1.1.1.1') -ErrorAction Stop; 'DNS задан для адаптера: ' + $a.Name }
            catch { 'Адаптер ' + $a.Name + ': ' + $_.Exception.Message }
        }
        if ($up.Count -eq 0) { 'Нет активных физических сетевых адаптеров: DNS не изменён.' }
        if ($undoLines.Count -gt 0) { Undo ((@($undoLines) + "ipconfig /flushdns | Out-Null") -join "`n") }
        ipconfig /flushdns | Out-Null
        'Готово.'
    })) )
Add-Action 'dns-auto' $gNet 'Вернуть автоматический DNS' 'Возвращает получение адресов DNS автоматически (от роутера или провайдера).' $true 'low' '5 сек' @(
    (S-Ps (SB {
        foreach ($a in @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })) {
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction Stop; 'Автоматический DNS включён для адаптера: ' + $a.Name }
            catch { 'Адаптер ' + $a.Name + ': ' + $_.Exception.Message }
        }
        ipconfig /flushdns | Out-Null
        'Готово.'
    })) )
Add-Action 'proxy-user-off' $gNet 'Отключить прокси пользователя' 'Выключает прокси в настройках интернета для вашего пользователя. На рабочих ПК с корпоративным прокси это может отключить доступ в интернет. Можно отменить кнопкой «Отменить это действие» - вернёт прежнее состояние.' $false 'medium' '2 сек' @(
    (S-Ps (SB {
        $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $oldEnable = (Get-ItemProperty -Path $k -Name ProxyEnable -ErrorAction SilentlyContinue).ProxyEnable
        if ($null -eq $oldEnable) { $oldEnable = 0 }
        Undo ("Set-ItemProperty -Path '" + $k + "' -Name ProxyEnable -Value " + $oldEnable)
        Set-ItemProperty -Path $k -Name ProxyEnable -Value 0
        'Прокси пользователя выключен (ProxyEnable = 0). Значение адреса не удалено.'
    })) )
Add-Action 'unblock-downloads' $gNet 'Снять блокировку «файл из интернета» с папки Загрузки' 'Установщики с меткой «из интернета» вызывают окна SmartScreen и блокировки. Снимает метку со ВСЕХ файлов в папке «Загрузки» и её подпапках. Внимание: после этого Windows и Office перестанут предупреждать об опасности и для вредоносных файлов из этой папки. Запускайте, только если уверены во всех скачанных файлах.' $false 'high' '10-60 сек' @(
    (S-Ps (SB {
        $dir = Join-Path $env:USERPROFILE 'Downloads'
        $n = 0
        foreach ($f in @(Get-ChildItem -Path $dir -Recurse -File -ErrorAction SilentlyContinue)) {
            try { Unblock-File -Path $f.FullName -ErrorAction Stop; $n++ } catch {}
        }
        'Обработано файлов: ' + $n + ' (папка ' + $dir + ')'
    })) )
Add-Action 'firewall-reset' $gNet 'Сбросить брандмауэр Windows к заводским настройкам' 'Удаляет все правила брандмауэра, добавленные программами и вами, и возвращает стандартные. Лечит «программа не может выйти в сеть» и последствия неудачных настроек. Перед сбросом текущие правила сохраняются в файл, отменить можно кнопкой «Отменить это действие». Некоторые программы при следующем запуске снова спросят разрешение на доступ к сети.' $true 'medium' '5-10 сек' @(
    (S-Ps (SB {
        $dir = Join-Path $env:LOCALAPPDATA 'WinHelper'
        [void](New-Item -ItemType Directory -Force -Path $dir -ErrorAction SilentlyContinue)
        $bak = Join-Path $dir ('firewall-backup-' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.wfw')
        $e = (netsh advfirewall export $bak 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $bak)) { 'Не удалось сохранить текущие правила, сброс отменён: ' + $e; return }
        'Текущие правила сохранены: ' + $bak
        $r = (netsh advfirewall reset 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) { Undo ('netsh advfirewall import "' + $bak + '"'); 'Брандмауэр сброшен к стандартным настройкам.' }
        else { 'Не удалось сбросить брандмауэр: ' + $r }
    })) )

# ---------- Очистка и ускорение ----------
Add-Action 'temp-clean' $gClean 'Очистить временные файлы' 'Удаляет временные файлы пользователя (и системные, если запущено от администратора). Занятые файлы пропускаются. Освобождает место.' $false 'low' '10-60 сек' @(
    (S-Ps (SB {
        function Get-Sz([string]$p) {
            if (Test-Path $p) {
                $m = Get-ChildItem $p -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
                if ($m.Sum) { return [double]$m.Sum }
            }
            return [double]0
        }
        $paths = @($env:TEMP)
        if ($IsAdmin) { $paths += (Join-Path $env:windir 'Temp') }
        $before = 0; foreach ($p in $paths) { $before += (Get-Sz $p) }
        foreach ($p in $paths) {
            'Очистка: ' + $p
            Get-ChildItem $p -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        $after = 0; foreach ($p in $paths) { $after += (Get-Sz $p) }
        'Освобождено примерно: {0:N0} МБ (занятые файлы пропущены).' -f (($before - $after) / 1MB)
    })) )
Add-Action 'clean-registry' $gClean 'Чистый реестр (с откатом)' 'Находит в реестре «битые» записи удалённых программ (деинсталлятора уже нет на диске) и удаляет их. Перед этим сохраняет копию на рабочий стол - двойной щелчок по .reg файлу вернёт всё обратно.' $true 'medium' '10-40 сек' @(
    (S-Ps (SB {
        $roots = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall','HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
        if (-not $IsAdmin) { $roots = @($roots[2]); 'Нет прав администратора: проверяю только записи текущего пользователя.' }
        $bad = @()
        $i = 0
        foreach ($r in $roots) {
            $keys = @(Get-ChildItem $r -ErrorAction SilentlyContinue)
            foreach ($k in $keys) {
                $i++
                $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
                $u = [string]$p.UninstallString
                if (-not $p.DisplayName -or -not $u -or $u -match 'msiexec') { continue }
                $exe = if ($u -match '^\s*"([^"]+)"') { $matches[1] } else { ($u -split '\s+(?=/|-)')[0].Trim() }
                if ($exe -and $exe -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $exe)) {
                    $loc = [string]$p.InstallLocation
                    if (-not $loc -or -not (Test-Path -LiteralPath $loc)) { $bad += [pscustomobject]@{ Path = $k.PSPath; Name = [string]$p.DisplayName; Root = $r } }
                }
            }
        }
        'Проверено записей: ' + $i + '. Битых найдено: ' + $bad.Count
        if ($bad.Count -eq 0) { 'Реестр чист, удалять нечего.'; return }
        $bk = Join-Path ([Environment]::GetFolderPath('Desktop')) ('Syswell_registry_backup_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.reg')
        $tmp = @()
        $n = 0
        foreach ($r in ($bad | Select-Object -ExpandProperty Root -Unique)) {
            $n++; $f = $bk + '.' + $n + '.tmp'
            & reg.exe export ($r -replace '^HKLM:', 'HKLM' -replace '^HKCU:', 'HKCU') $f /y | Out-Null
            if (Test-Path $f) { $tmp += $f }
        }
        if ($tmp.Count -eq 0) { 'Не удалось сохранить копию реестра - очистку отменяю.'; return }
        '"Windows Registry Editor Version 5.00"' | Out-Null
        Get-Content $tmp[0] -Encoding Unicode -TotalCount 1 | Set-Content $bk -Encoding Unicode
        foreach ($f in $tmp) { Get-Content $f -Encoding Unicode | Select-Object -Skip 1 | Add-Content $bk -Encoding Unicode; Remove-Item $f -Force -ErrorAction SilentlyContinue }
        'Копия для отката: ' + $bk
        $k = 0
        foreach ($b in $bad) {
            $k++
            Remove-Item -LiteralPath $b.Path -Recurse -Force -ErrorAction SilentlyContinue
            'Прогресс: ' + [int](100 * $k / $bad.Count) + '% (0-100%) - удалена запись: ' + $b.Name
        }
        'Готово. Удалено записей: ' + $bad.Count + '. Откат: двойной щелчок по файлу копии.'
    })) )
Add-Action 'icon-cache' $gClean 'Сбросить кэш значков' 'Лечит «пустые» или неправильные значки. Проводник перезапустится (панель задач на секунду исчезнет).' $false 'low' '5-10 сек' @(
    (S-Ps (SB {
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        Remove-Item (Join-Path $env:LOCALAPPDATA 'IconCache.db') -Force -ErrorAction SilentlyContinue
        Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer') -Filter 'iconcache*' -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Start-Process explorer.exe
        'Кэш значков очищен, Проводник перезапущен.'
    })) )
Add-Action 'explorer-restart' $gClean 'Перезапустить Проводник' 'Помогает, когда «завис» рабочий стол или панель задач. Если панель не вернулась: Ctrl+Shift+Esc, «Файл», «Запустить новую задачу», explorer.exe.' $false 'low' '3 сек' @(
    (S-Ps (SB { Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Start-Process explorer.exe; 'Проводник перезапущен.' })) )
Add-Action 'store-reset' $gClean 'Сбросить кэш Microsoft Store' 'Если Магазин не открывается или не скачивает приложения. Откроется пустое окно, затем Магазин. Это нормально.' $false 'low' '10-60 сек' @( (S-Exe 'wsreset.exe') )
Add-Action 'highperf' $gClean 'Включить схему питания «Высокая производительность»' 'Максимальная скорость ценой большего энергопотребления. Для ноутбуков уменьшит время работы от батареи. Можно отменить кнопкой «Отменить это действие» - вернёт прежнюю схему.' $false 'low' '1 сек' @(
    (S-Ps (SB {
        $old = ((powercfg /getactivescheme) | Out-String)
        $oldGuid = $null
        if ($old -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { $oldGuid = $Matches[1] }
        $out = (powercfg /setactive SCHEME_MIN 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) {
            if ($oldGuid) { Undo ('powercfg /setactive ' + $oldGuid) }
            'Схема питания переключена на «Высокая производительность».'
        } else {
            'Не удалось включить схему «Высокая производительность»: на этом компьютере её, вероятно, нет (так бывает на ноутбуках с современным режимом ожидания). Схема питания не изменена. ' + $out
        }
    })) )
Add-Action 'hibernate-off' $gClean 'Отключить гибернацию (освободит несколько ГБ)' 'Удаляет файл hiberfil.sys. Заодно отключает «быстрый запуск». Можно отменить кнопкой «Отменить это действие» (выполнит powercfg -h on).' $true 'low' '2 сек' @(
    (S-Ps (SB {
        $out = (powercfg -h off 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) { Undo 'powercfg -h on'; 'Гибернация отключена.' }
        else { 'Не удалось отключить гибернацию: ' + $out }
    })) )

# ---------- Настройки Windows ----------
Add-Action 'restore-point' $gSet 'Создать точку восстановления' 'Делайте перед рискованными изменениями. Windows по умолчанию создаёт точку не чаще раза в сутки.' $true 'low' '10-60 сек' @( $script:RestoreStep )
Add-Action 'show-ext' $gSet 'Показать расширения файлов и скрытые файлы' 'Расширения (.exe, .pdf) защищают от подмены файлов. Проводник перезапустится. Можно отменить кнопкой «Отменить это действие» - вернёт прежний вид.' $false 'low' '5 сек' @(
    (S-Ps (SB {
        $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        $oldExt = (Get-ItemProperty -Path $k -Name HideFileExt -ErrorAction SilentlyContinue).HideFileExt
        $oldHid = (Get-ItemProperty -Path $k -Name Hidden -ErrorAction SilentlyContinue).Hidden
        if ($null -eq $oldExt) { $oldExt = 1 }
        if ($null -eq $oldHid) { $oldHid = 2 }
        Undo ("Set-ItemProperty -Path '" + $k + "' -Name HideFileExt -Value " + $oldExt + "; Set-ItemProperty -Path '" + $k + "' -Name Hidden -Value " + $oldHid + "; Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Start-Process explorer.exe")
        Set-ItemProperty -Path $k -Name HideFileExt -Value 0
        Set-ItemProperty -Path $k -Name Hidden -Value 1
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Start-Process explorer.exe
        'Расширения и скрытые файлы теперь показываются.'
    })) )
Add-Action 'classic-menu' $gSet 'Windows 11: вернуть классическое контекстное меню' 'Убирает «Показать дополнительные параметры» в меню правой кнопки. Только Windows 11. Откат - следующее действие.' $false 'low' '5 сек' @(
    (S-Ps (SB {
        if (-not $IsWin11) { 'Это действие только для Windows 11.'; return }
        & reg.exe add 'HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32' /f /ve | Out-Null
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Start-Process explorer.exe
        'Классическое меню включено.'
    })) )
Add-Action 'classic-menu-undo' $gSet 'Windows 11: вернуть новое контекстное меню' 'Откат предыдущего действия: возвращает новое контекстное меню Windows 11 с пунктом «Показать дополнительные параметры».' $false 'low' '5 сек' @(
    (S-Ps (SB {
        if (-not $IsWin11) { 'Это действие только для Windows 11.'; return }
        & reg.exe delete 'HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}' /f | Out-Null
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Start-Process explorer.exe
        'Новое меню возвращено.'
    })) )
Add-Action 'unlock-tools' $gSet 'Разблокировать regedit, Диспетчер задач и командную строку' 'Сбрасывает запреты DisableRegistryTools, DisableTaskMgr, DisableCMD (бывают после вирусов или политик). Если запрет возвращается - ищите вредоносную программу или групповую политику.' $false 'medium' '2-5 сек' @(
    (S-Ps (SB {
        $targets = @(
            @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System'; N = 'DisableRegistryTools' },
            @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System'; N = 'DisableTaskMgr' },
            @{ P = 'HKCU:\Software\Policies\Microsoft\Windows\System'; N = 'DisableCMD' }
        )
        if ($IsAdmin) {
            $targets += @{ P = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; N = 'DisableRegistryTools' }
            $targets += @{ P = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; N = 'DisableTaskMgr' }
        }
        $changed = 0
        foreach ($t in $targets) {
            $v = (Get-ItemProperty -Path $t.P -Name $t.N -ErrorAction SilentlyContinue).($t.N)
            if ($null -ne $v -and $v -ne 0) {
                try { Set-ItemProperty -Path $t.P -Name $t.N -Value 0 -ErrorAction Stop; 'Сброшено: ' + $t.P + '\' + $t.N + ' (было ' + $v + ')'; $changed++ }
                catch { 'Не удалось: ' + $t.P + '\' + $t.N + ' - ' + $_.Exception.Message }
            }
        }
        if ($changed -eq 0) { 'Запретов не найдено (значения не заданы или равны 0).' } else { 'Готово. Изменено значений: ' + $changed + '.' }
    })) )

# ---------- Принтеры (общие действия, без выбора конкретного принтера) ----------
Add-Action 'printer-restart-spooler' $gPrint 'Перезапустить службу печати' 'Останавливает и снова запускает службу печати (Spooler). Часто чинит «зависшую» печать без удаления заданий.' $true 'low' '5-10 сек' @(
    (S-Ps (SB {
        Restart-Service -Name Spooler -Force
        Get-Service -Name Spooler | Format-Table Name, Status -AutoSize
        'Служба печати перезапущена.'
    })) )
Add-Action 'printer-clear-queue' $gPrint 'Очистить очередь печати (все принтеры)' 'Останавливает службу печати, удаляет зависшие задания всех принтеров и запускает службу заново. Удалённые документы придётся напечатать заново.' $true 'medium' '10-20 сек' @(
    (S-Ps (SB {
        Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $dir = Join-Path $env:windir 'System32\spool\PRINTERS'
        $files = @(Get-ChildItem $dir -Force -ErrorAction SilentlyContinue)
        'Файлов в очереди: ' + $files.Count
        $files | Remove-Item -Force -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction SilentlyContinue
        Get-Service -Name Spooler | Format-Table Name, Status -AutoSize
        'Очередь очищена, служба печати запущена.'
    })) )

# ---------- Перезагрузка ----------
Add-Action 'undo-today' $gSys 'Отменить все изменения Syswell за сегодня' 'Возвращает Windows к состоянию до первого изменения, которое Syswell сделал сегодня (по точке восстановления). Компьютер перезагрузится. Документы, фото и другие личные файлы не затрагиваются, но программы, установленные сегодня, могут пропасть.' $true 'high' '10-20 мин с перезагрузкой' @( (S-Fn 'Invoke-UndoToday') )
Add-Action 'reboot-now' $gPower 'Перезагрузить компьютер сейчас' 'Перезапускает компьютер через 30 секунд - этого времени хватит, чтобы передумать. Сохраните работу перед нажатием. Можно отменить кнопкой «Отменить это действие», пока не истекли 30 секунд.' $false 'high' '30 сек + время загрузки' @(
    (S-Ps (SB {
        Undo 'shutdown /a'
        shutdown /r /t 30 /c 'Перезагрузка запущена программой Syswell. Отменить: кнопка «Отменить это действие» в программе, или команда shutdown /a.'
        'Перезагрузка запланирована через 30 секунд. Сохраните работу.'
    })) )

# ------------------------------------------------------------------------------------
#  Мастера сценариев: готовая последовательность шагов под частую жалобу. Каждый шаг - это
#  обычное действие из списка выше (по Id), выполняется через то же окно подтверждения, что и
#  вручную. После шага программа спрашивает "помогло?" - если нет, переходит к следующему шагу.
#  Если действие с таким Id почему-то не найдено, мастер просто пропускает шаг.
# ------------------------------------------------------------------------------------
$script:Wizards = New-Object System.Collections.ArrayList
function Add-Wizard {
    param($Id, $Title, $Desc, $Steps)
    [void]$script:Wizards.Add(@{ Id = $Id; Title = $Title; Desc = $Desc; Steps = $Steps })
}

Add-Wizard 'wiz-slow' 'ПК тормозит' 'Проверит, что запускается вместе с Windows, освободит место и очистит временные файлы, переключит на производительную схему питания и перезапустит Проводник.' @(
    @{ ActionId = 'startup-list' },
    @{ ActionId = 'temp-clean' },
    @{ ActionId = 'highperf' },
    @{ ActionId = 'explorer-restart' }
)
Add-Wizard 'wiz-noinet' 'Нет интернета' 'Проверит интернет и DNS по шагам, очистит кэш DNS, подставит публичные DNS-серверы и, если не поможет, сбросит сетевые настройки.' @(
    @{ ActionId = 'net-diag' },
    @{ ActionId = 'dns-flush' },
    @{ ActionId = 'dns-public' },
    @{ ActionId = 'net-reset' }
)
Add-Wizard 'wiz-noprint' 'Не печатает' 'Перезапустит службу печати, затем, если не поможет, очистит всю очередь печати (удалит зависшие задания).' @(
    @{ ActionId = 'printer-restart-spooler' },
    @{ ActionId = 'printer-clear-queue' }
)
Add-Wizard 'wiz-nostart' 'Не работает «Пуск» или Магазин' 'Перезапустит Проводник, сбросит кэш Магазина, проверит системные файлы и, если не поможет, перерегистрирует встроенные приложения Windows.' @(
    @{ ActionId = 'explorer-restart' },
    @{ ActionId = 'store-reset' },
    @{ ActionId = 'sfc' },
    @{ ActionId = 'reregister-apps' }
)
Add-Wizard 'wiz-nospace' 'Мало места на диске' 'Очистит временные файлы, удалит старые версии системных файлов после обновлений, покажет самые большие файлы в вашей папке и, если нужно, отключит гибернацию (освобождает несколько гигабайт).' @(
    @{ ActionId = 'temp-clean' },
    @{ ActionId = 'component-cleanup' },
    @{ ActionId = 'big-files' },
    @{ ActionId = 'hibernate-off' }
)
Add-Wizard 'wiz-bsod' 'Синий экран или внезапные перезагрузки' 'Найдёт следы сбоев, проверит устройства и драйверы, системные файлы, диск и, если не поможет, предложит проверить оперативную память.' @(
    @{ ActionId = 'bsod-trace' },
    @{ ActionId = 'devices-problems' },
    @{ ActionId = 'sfc' },
    @{ ActionId = 'chkdsk-scan' },
    @{ ActionId = 'memtest' }
)
Add-Wizard 'wiz-noupdate' 'Не обновляется Windows' 'Синхронизирует время (неправильные часы часто мешают обновлениям), сбросит Центр обновления и, если не поможет, восстановит системные файлы через DISM.' @(
    @{ ActionId = 'time-sync' },
    @{ ActionId = 'wu-reset' },
    @{ ActionId = 'dism-restore' }
)


# ------------------------------------------------------------------------------------
#  Фоновый исполнитель (отдельный поток)
# ------------------------------------------------------------------------------------
$script:WorkerCode = @'
param($Steps, $Queue, $Cancel)
$ErrorActionPreference = 'Continue'
$global:Worst = 0
$global:ChkList = New-Object System.Collections.ArrayList

function Emit([string]$s) { if ($null -ne $s) { $Queue.Enqueue($s) } }
function Chk([string]$lvl, [string]$title, [string]$details, [string]$actionId = '') {
    [void]$global:ChkList.Add(@{ L = $lvl; T = $title; D = $details })
    # actionId - необязательная подсказка интерфейсу, какую кнопку показать рядом с этой строкой:
    # id обычного действия из src/30_actions.ps1 (кнопка "Исправить") либо 'nav:<Раздел>'
    # (кнопка "Перейти", переключает левое меню на нужный раздел). Сам actionId не может содержать "|".
    $Queue.Enqueue('@@CHECK|' + $lvl + '|' + ($title -replace '\|', '/') + '|' + $actionId + '|' + ($details -replace '\|', '/'))
}
function Verdict([string]$lvl, [string]$text) { $Queue.Enqueue('@@VERDICT|' + $lvl + '|' + ($text -replace '\|', '/')) }
function Undo([string]$code) {
    # В отличие от @@CHECK/@@VERDICT/@@EXIT, здесь после первого "|" может быть сколько угодно
    # собственных "|" (это обычный код PowerShell, например Get-X | Where-Object), поэтому
    # разбирающая сторона (Process-Line в интерфейсе) берёт ВСЁ после первого "|" целиком,
    # без Split.
    if ($null -ne $code -and $code.Trim().Length -gt 0) { $Queue.Enqueue('@@UNDO|' + $code) }
}
function Mark([string]$lvl, [string]$text) {
    switch ($lvl) {
        'ok'   { Emit ('  [ОК]        ' + $text) }
        'warn' { Emit ('  [ВНИМАНИЕ]  ' + $text); if ($global:Worst -lt 1) { $global:Worst = 1 } }
        'bad'  { Emit ('  [ОШИБКА]    ' + $text); $global:Worst = 2 }
        default { Emit ('  [i]         ' + $text) }
    }
}
function Test-Tcp([string]$h, [int]$port, [int]$ms) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $iar = $c.BeginConnect($h, $port, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne($ms, $false)
        if ($ok -and $c.Connected) { $c.EndConnect($iar); $c.Close(); return $true }
        $c.Close(); return $false
    } catch { return $false }
}
function Test-Ping([string]$h) {
    try { $p = New-Object System.Net.NetworkInformation.Ping; $r = $p.Send($h, 2500); return ($r.Status -eq 'Success') } catch { return $false }
}

function Set-OemConsole {
    # Консольные утилиты Windows (netsh, chkdsk и др.) печатают текст в кодировке OEM консоли
    # (на русской Windows это обычно CP866), а не в ANSI/UTF-8. Если не выставить эту кодировку
    # перед чтением их вывода, русские буквы превращаются в "кракозябры". Эта функция вызывается
    # перед любым прямым вызовом внешней программы ВНЕ Run-Exe (который делает то же самое сам).
    try { [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch {}
}

function Run-Exe([string]$file, $argList, [string]$enc) {
    try {
        if ($enc -eq 'utf8') { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 }
        # sfc.exe пишет вывод в UTF-16 (Unicode), а не в OEM: без этого русский текст превращается в мусор.
        elseif ($enc -eq 'unicode') { [Console]::OutputEncoding = [System.Text.Encoding]::Unicode }
        else { [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) }
    } catch {}
    $show = $file
    if ($argList) { $show += ' ' + (($argList | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }) -join ' ') }
    Emit ('> ' + $show)
    $lastBucket = -1
    & $file @argList 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { $t = $_.Exception.Message } else { $t = [string]$_ }
        foreach ($part in ($t -split '[\r\n]+')) {
            $p = ($part -replace "`0", '').TrimEnd()
            if ($p.Length -eq 0) { continue }
            if ($p -match '^[\|/-]+$') { continue }
            if ($p -match '^[\s█▒░▓]+$') { continue }
            if ($p -match '(\d{1,3}(?:[.,]\d)?)\s*%') {
                $b = [int]([double]($Matches[1] -replace ',', '.') / 10)
                if ($b -eq $lastBucket) { continue }
                $lastBucket = $b
            }
            Emit $p
        }
    }
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    $Queue.Enqueue('@@EXIT|' + $code + '|' + $file)
    Emit ('[код завершения: ' + $code + ']')
}

function Run-Ps([string]$text) {
    $sb = [scriptblock]::Create($text)
    & $sb *>&1 | Out-String -Width 220 -Stream | ForEach-Object {
        if ($null -ne $_ -and $_.TrimEnd().Length -gt 0) { Emit $_.TrimEnd() }
    }
}

function Finish-Diag([string]$okText, [string]$warnText, [string]$badText) {
    if ($global:Worst -eq 0) { Verdict 'ok' $okText }
    elseif ($global:Worst -eq 1) { Verdict 'warn' $warnText }
    else { Verdict 'bad' $badText }
}

function Invoke-QuickDiag {
    Emit 'Быстрая диагностика: только чтение, ничего не меняется.'
    # Диски
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            $lvl = 'ok'
            if ([string]$d.HealthStatus -eq 'Warning') { $lvl = 'warn' } elseif ([string]$d.HealthStatus -eq 'Unhealthy') { $lvl = 'bad' }
            $gb = [math]::Round($d.Size / 1GB)
            Chk $lvl ('Диск: ' + $d.FriendlyName) ('Состояние: ' + $d.HealthStatus + ', тип: ' + $d.MediaType + ', ' + $gb + ' ГБ')
        }
    } catch { Chk 'info' 'Диски' 'Не удалось получить состояние дисков.' }
    # Свободное место
    try {
        $dl = $env:SystemDrive.TrimEnd(':')
        $vol = Get-Volume -DriveLetter $dl -ErrorAction Stop
        $pct = [math]::Round(($vol.SizeRemaining / $vol.Size) * 100)
        $free = [math]::Round($vol.SizeRemaining / 1GB, 1)
        $lvl = 'ok'; if ($pct -lt 10) { $lvl = 'warn' }; if ($pct -lt 5) { $lvl = 'bad' }
        $tip = ''; if ($lvl -ne 'ok') { $tip = ' Освободите место (раздел «Исправление Windows» - очистка).' }
        $fixId = ''; if ($lvl -ne 'ok') { $fixId = 'temp-clean' }
        Chk $lvl ('Свободное место на ' + $env:SystemDrive) ('Свободно ' + $free + ' ГБ (' + $pct + '%).' + $tip) $fixId
    } catch {}
    # Перезагрузка
    $pending = $false
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending = $true }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending = $true }
    if ($pending) { Chk 'warn' 'Ожидается перезагрузка' 'Windows ждёт перезагрузки для завершения обновлений или установки. Перезагрузите ПК.' 'reboot-now' }
    else { Chk 'ok' 'Перезагрузка не требуется' 'Ожидающих операций не найдено.' }
    # Время работы
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $days = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
        if ($days -gt 30) { Chk 'warn' 'ПК давно не перезагружали' ('Работает без перезагрузки ' + $days + ' дн. Перезагрузка лечит много мелких проблем.') 'reboot-now' }
        else { Chk 'ok' 'Время работы' ('С последней перезагрузки прошло ' + $days + ' дн.') }
    } catch {}
    # Службы
    try {
        $crit = @{ 'RpcSs' = 'RPC'; 'Winmgmt' = 'WMI'; 'EventLog' = 'Журнал событий'; 'Dnscache' = 'DNS-клиент'; 'CryptSvc' = 'Криптография'; 'BITS' = 'BITS (фоновая передача)'; 'wuauserv' = 'Центр обновления'; 'Spooler' = 'Диспетчер печати'; 'msiserver' = 'Установщик Windows' }
        $bad = @(); $warn = @()
        foreach ($s in @(Get-CimInstance Win32_Service | Where-Object { $crit.ContainsKey($_.Name) })) {
            if ($s.StartMode -eq 'Disabled') { $bad += $crit[$s.Name] }
            elseif ($s.StartMode -eq 'Auto' -and $s.State -ne 'Running') { $warn += $crit[$s.Name] }
        }
        if ($bad.Count -gt 0) { Chk 'bad' 'Отключены важные службы' (($bad -join ', ') + '. Включите их: sc config <служба> start= demand.') 'services-fix' }
        elseif ($warn.Count -gt 0) { Chk 'warn' 'Остановлены службы с автозапуском' ($warn -join ', ') 'services-fix' }
        else { Chk 'ok' 'Ключевые службы в порядке' 'RPC, WMI, DNS, обновления, печать, установщик.' }
    } catch {}
    # Интернет
    $pingOk = Test-Ping '8.8.8.8'
    $dnsOk = $false
    try { $ips = [System.Net.Dns]::GetHostAddresses('www.microsoft.com'); if ($ips.Count -gt 0) { $dnsOk = $true } } catch {}
    if ($pingOk -and $dnsOk) { Chk 'ok' 'Интернет и DNS работают' 'Связь с 8.8.8.8 есть, имена разрешаются.' }
    elseif ($pingOk -and -not $dnsOk) { Chk 'bad' 'Не работает DNS' 'Связь есть, но имена сайтов не разрешаются. Действие «Задать публичные DNS» может помочь.' 'dns-public' }
    elseif ((-not $pingOk) -and $dnsOk) { Chk 'info' 'Ping заблокирован, DNS работает' 'Интернет, вероятно, есть (ping мог быть запрещён).' }
    else { Chk 'bad' 'Нет интернета' 'Нет связи ни по IP, ни по DNS. Проверьте кабель/Wi-Fi/роутер (раздел «Исправление Windows» - проверка интернета).' 'net-reset' }
    # Прокси
    try {
        Set-OemConsole
        $px = (& netsh.exe winhttp show proxy 2>&1 | Out-String)
        if ($px -match 'Direct access|Прямой доступ') { Chk 'ok' 'Системный прокси не задан' 'WinHTTP: прямой доступ.' }
        else { Chk 'warn' 'Задан системный прокси WinHTTP' (($px -replace '\s+', ' ').Trim()) 'net-reset' }
    } catch {}
    # Defender
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        if (-not $mp.RealTimeProtectionEnabled) { Chk 'warn' 'Защита в реальном времени выключена' 'Если нет стороннего антивируса - включите её в «Безопасность Windows».' }
        else {
            $age = ((Get-Date) - $mp.AntivirusSignatureLastUpdated).Days
            if ($age -gt 7) { Chk 'warn' 'Базы Защитника устарели' ('Обновлялись ' + $age + ' дн. назад.') 'defender-update' }
            else { Chk 'ok' 'Защитник Windows работает' ('Базы обновлялись ' + $age + ' дн. назад.') }
        }
    } catch { Chk 'info' 'Защитник Windows недоступен' 'Возможно, установлен сторонний антивирус.' }
    # События
    try {
        $e24 = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-1) } -ErrorAction SilentlyContinue).Count
        if ($e24 -gt 50) { Chk 'warn' 'Много ошибок в журнале за сутки' ('Серьёзных ошибок: ' + $e24 + '. Откройте «Показать последние ошибки Windows».') 'events-errors' }
        else { Chk 'ok' 'Ошибок в журнале за сутки' ('Серьёзных ошибок: ' + $e24) }
    } catch {}
    try {
        $kp = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue).Count
        if ($kp -gt 0) { Chk 'warn' 'Были внезапные перезагрузки' ('За 7 дней: ' + $kp + '. Возможные причины: питание, перегрев, драйверы, диск.') 'bsod-trace' }
        else { Chk 'ok' 'Внезапных перезагрузок нет' 'За 7 дней событий Kernel-Power 41 нет.' }
    } catch {}
    try {
        $d1 = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'disk'; Id = 7, 11, 51, 153; StartTime = (Get-Date).AddDays(-14) } -ErrorAction SilentlyContinue).Count
        $d2 = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Ntfs'; Id = 55; StartTime = (Get-Date).AddDays(-14) } -ErrorAction SilentlyContinue).Count
        if (($d1 + $d2) -gt 0) { Chk 'bad' 'Есть ошибки дисков или файловой системы' ('За 14 дней: ' + ($d1 + $d2) + ' событий (disk 7/11/51/153, Ntfs 55). Сделайте резервную копию и проверьте диск в разделе «Диски».') 'nav:Disks' }
        else { Chk 'ok' 'Ошибок дисков в журнале нет' 'За 14 дней событий disk/Ntfs не найдено.' }
    } catch {}
    # Папку Minidump может читать только администратор: без прав результат был бы ложным «дампов нет».
    if ($IsAdmin) { try {
        $dm = @(Get-ChildItem (Join-Path $env:windir 'Minidump') -Filter *.dmp -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-30) }).Count
        if ($dm -gt 0) { Chk 'warn' 'Есть дампы синих экранов' ('За 30 дней файлов дампов: ' + $dm + '.') 'bsod-trace' }
    } catch {} }
    # Принтеры
    try {
        $sp = Get-Service -Name Spooler -ErrorAction Stop
        if ($sp.Status -ne 'Running') { Chk 'warn' 'Служба печати остановлена' 'Если нужна печать - запустите её в разделе «Принтеры».' }
        else {
            $badP = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { @('Offline', 'Error', 'PaperJam', 'PaperOut', 'NotAvailable', 'ServerUnknown', 'DoorOpen', 'NoToner', 'UserIntervention') -contains [string]$_.PrinterStatus })
            if ($badP.Count -gt 0) { Chk 'warn' 'Есть принтеры с проблемами' (($badP | ForEach-Object { $_.Name + ' (' + $_.PrinterStatus + ')' }) -join '; ') 'nav:Print' }
            else { Chk 'ok' 'Принтеры без проблем' 'Служба печати работает, проблемных принтеров не найдено.' }
        }
    } catch {}
    # winget
    if (Get-Command winget -ErrorAction SilentlyContinue) { Chk 'ok' 'winget установлен' 'Установка программ через раздел «Программы (winget)» доступна.' }
    else { Chk 'warn' 'winget не найден' 'Откройте «Программы (winget)» и нажмите «Проверить / починить winget».' 'winget-fix' }
    Emit 'Диагностика завершена.'
}

function Invoke-NetDiag {
    $global:Worst = 0
    Emit 'Проверка интернета и DNS (по шагам):'
    $up = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
    if ($up.Count -eq 0) { Mark 'bad' 'Нет активного сетевого адаптера (кабель/Wi-Fi отключён).'; Verdict 'bad' 'Нет активного сетевого подключения. Проверьте кабель или Wi-Fi.'; return }
    Mark 'ok' ('Активные адаптеры: ' + (($up | ForEach-Object { $_.Name }) -join ', '))
    $gw = $null
    try { $gw = (Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1).IPv4DefaultGateway.NextHop } catch {}
    $apipa = $false
    try { foreach ($a in @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)) { if ($a.IPAddress -like '169.254.*') { $apipa = $true } } } catch {}
    if ($apipa) { Mark 'warn' 'Есть адрес 169.254.x.x: ПК не получил адрес от роутера (DHCP).' }
    $gwOk = $true
    if ($gw) {
        $gwOk = Test-Ping $gw
        if ($gwOk) { Mark 'ok' ('Роутер (шлюз ' + $gw + ') отвечает.') } else { Mark 'bad' ('Роутер (шлюз ' + $gw + ') не отвечает на ping.') }
    } else { Mark 'bad' 'Не задан шлюз по умолчанию (нет маршрута в интернет).' ; $gwOk = $false }
    $ipOk = Test-Ping '8.8.8.8'
    if ($ipOk) { Mark 'ok' 'Связь с интернетом по IP (8.8.8.8) есть.' } else { Mark 'warn' 'Нет ответа от 8.8.8.8 (возможно, ping запрещён или нет интернета).' }
    $dnsOk = $false
    try { $ips = [System.Net.Dns]::GetHostAddresses('www.microsoft.com'); if ($ips.Count -gt 0) { $dnsOk = $true } } catch {}
    if ($dnsOk) { Mark 'ok' 'DNS работает: имена сайтов превращаются в адреса.' } else { Mark 'bad' 'DNS не работает: имена не разрешаются.' }
    $httpsOk = Test-Tcp 'www.microsoft.com' 443 4000
    if ($httpsOk) { Mark 'ok' 'Порт HTTPS (443) доступен.' } else { Mark 'warn' 'Порт HTTPS (443) недоступен: возможна блокировка брандмауэром, прокси или антивирусом.' }
    $wgOk = Test-Tcp 'cdn.winget.microsoft.com' 443 4000
    if ($wgOk) { Mark 'ok' 'Сервер каталога winget доступен.' } else { Mark 'warn' 'Сервер каталога winget (cdn.winget.microsoft.com) недоступен: winget может не работать.' }
    try {
        Set-OemConsole
        $px = (& netsh.exe winhttp show proxy 2>&1 | Out-String)
        if ($px -notmatch 'Direct access|Прямой доступ') { Mark 'warn' 'Задан системный прокси WinHTTP (он может мешать скачиванию и обновлению).' }
    } catch {}
    if (-not $gwOk) { Verdict 'bad' 'Нет связи с роутером. Проверьте кабель или Wi-Fi, перезагрузите роутер; если адрес вида 169.254.x.x - не работает DHCP.' }
    elseif ((-not $ipOk) -and (-not $dnsOk)) { Verdict 'bad' 'Роутер виден, но интернета нет: проблема у провайдера или в настройках роутера.' }
    elseif ($ipOk -and (-not $dnsOk)) { Verdict 'bad' 'Интернет есть, но не работает DNS. Нажмите «Задать публичные DNS (8.8.8.8 и 1.1.1.1)».' }
    elseif ($dnsOk -and (-not $httpsOk)) { Verdict 'warn' 'DNS работает, но HTTPS блокируется: проверьте прокси, брандмауэр, антивирус, VPN.' }
    elseif ($dnsOk -and (-not $wgOk)) { Verdict 'warn' 'Интернет в целом работает, но каталог winget недоступен: нажмите «Исправить скачивание через winget».' }
    elseif ($global:Worst -gt 0) { Verdict 'warn' 'Интернет работает, но есть замечания (см. журнал).' }
    else { Verdict 'ok' 'Интернет и DNS работают нормально.' }
}

function Invoke-PrinterDiag([string]$name) {
    $global:Worst = 0
    Emit ('Диагностика принтера: ' + $name)
    $sp = Get-Service -Name Spooler -ErrorAction SilentlyContinue
    if ($null -eq $sp -or $sp.Status -ne 'Running') { Mark 'bad' 'Служба печати (Spooler) не работает.'; Verdict 'bad' 'Служба печати не работает. Нажмите «Перезапустить службу печати».'; return }
    Mark 'ok' 'Служба печати работает.'
    $p = Get-Printer -Name $name -ErrorAction SilentlyContinue
    if ($null -eq $p) { Mark 'bad' 'Принтер с таким именем не найден.'; Verdict 'bad' 'Принтер не найден: обновите список.'; return }
    $st = [string]$p.PrinterStatus
    if ($st -eq 'Normal') { Mark 'ok' 'Состояние принтера: Normal (готов).' }
    elseif (@('Offline', 'NotAvailable', 'ServerUnknown') -contains $st) { Mark 'bad' ('Состояние принтера: ' + $st + ' (Windows считает его недоступным).') }
    elseif (@('Error', 'PaperJam', 'PaperOut', 'DoorOpen', 'NoToner', 'UserIntervention', 'TonerLow') -contains $st) { Mark 'warn' ('Состояние принтера: ' + $st + ' - проверьте сам принтер (бумага, замятие, тонер, крышка).') }
    elseif ($st -eq 'Paused') { Mark 'warn' 'Очередь на паузе: в окне очереди снимите «Приостановить печать».' }
    else { Mark 'info' ('Состояние принтера: ' + $st) }
    Emit ('Драйвер: ' + $p.DriverName + '; порт: ' + $p.PortName)
    $addr = $null
    try {
        $port = Get-PrinterPort -Name $p.PortName -ErrorAction SilentlyContinue
        if ($port -and $port.PrinterHostAddress) { $addr = [string]$port.PrinterHostAddress }
    } catch {}
    if (-not $addr -and $p.PortName -match '^IP_(.+)$') { $addr = $Matches[1] }
    $netBad = $false
    if ([string]$p.PortName -like 'WSD*') {
        Mark 'warn' 'Порт WSD: автоматическое обнаружение часто «слетает» и даёт статус Offline. Рекомендуется порт TCP/IP (кнопка «Заменить порт WSD на TCP/IP»).'
    }
    if ($addr) {
        Emit ('Адрес принтера: ' + $addr)
        if (Test-Ping $addr) { Mark 'ok' 'Принтер отвечает на ping.' } else { Mark 'warn' 'Принтер не отвечает на ping (выключен, другой адрес или ping запрещён).'; $netBad = $true }
        $open = @()
        foreach ($pt in 9100, 515, 631) { if (Test-Tcp $addr $pt 2000) { $open += $pt } }
        if ($open.Count -gt 0) { Mark 'ok' ('Открыты порты печати: ' + ($open -join ', ')) } else { Mark 'warn' 'Порты печати 9100/515/631 закрыты или недоступны.'; $netBad = $true }
    } elseif ([string]$p.PortName -notlike 'WSD*') {
        Mark 'info' 'Сетевой адрес не определён (USB/LPT/файл или общий принтер). Сетевые проверки пропущены.'
    }
    $jobs = @(Get-PrintJob -PrinterName $name -ErrorAction SilentlyContinue)
    if ($jobs.Count -eq 0) { Mark 'ok' 'Очередь печати пуста.' }
    else {
        $stuck = @($jobs | Where-Object { [string]$_.JobStatus -match 'Error|Paused|Offline|Blocked' })
        if ($stuck.Count -gt 0) { Mark 'warn' ('В очереди ' + $jobs.Count + ' заданий, из них с ошибкой/паузой: ' + $stuck.Count + '. Очистите очередь.') }
        else { Mark 'info' ('В очереди заданий: ' + $jobs.Count) }
    }
    try {
        $ev = @(Get-WinEvent -LogName 'Microsoft-Windows-PrintService/Admin' -MaxEvents 30 -ErrorAction SilentlyContinue | Where-Object { $_.Level -le 3 -and $_.TimeCreated -gt (Get-Date).AddDays(-7) })
        if ($ev.Count -gt 0) {
            Mark 'warn' ('Ошибок службы печати за 7 дней: ' + $ev.Count + '. Последние:')
            foreach ($e in ($ev | Select-Object -First 3)) {
                $m = ($e.Message -split "`r?`n")[0]; if ($m.Length -gt 150) { $m = $m.Substring(0, 150) + '...' }
                Emit ('      #' + $e.Id + ' ' + $m)
            }
        } else { Mark 'ok' 'Ошибок в журнале службы печати за 7 дней нет.' }
    } catch {}
    if (@('Offline', 'NotAvailable', 'ServerUnknown') -contains $st -and $netBad) { Verdict 'bad' 'Принтер недоступен по сети: проверьте питание, кабель/Wi-Fi и IP-адрес принтера.' }
    elseif (@('Offline', 'NotAvailable', 'ServerUnknown') -contains $st -and ([string]$p.PortName -like 'WSD*')) { Verdict 'warn' 'Принтер Offline на порту WSD: замените порт на TCP/IP (кнопка «Заменить порт WSD на TCP/IP»).' }
    elseif ($global:Worst -ge 2) { Verdict 'bad' 'Найдены проблемы: см. журнал ниже.' }
    elseif ($global:Worst -eq 1) { Verdict 'warn' 'Есть замечания: см. журнал.' }
    else { Verdict 'ok' 'Принтер выглядит исправным. Если печать всё равно не идёт - очистите очередь и напечатайте пробную страницу.' }
}

function Get-LicChannel([string]$desc) {
    if ($desc -match 'KMSCLIENT|KMS_Client') { return 'kms' }
    if ($desc -match 'MAK') { return 'mak' }
    if ($desc -match 'OEM') { return 'oem' }
    if ($desc -match 'RETAIL|Retail') { return 'retail' }
    if ($desc -match 'TIMEBASED|Subscription|SUB') { return 'sub' }
    return 'other'
}
function Get-LicStatusRu([int]$st) {
    switch ($st) {
        0 { 'не активирована' } 1 { 'активирована' } 2 { 'пробный период (OOB)' } 3 { 'пробный период (OOT)' }
        4 { 'не подлинная (пробный период)' } 5 { 'уведомление: требуется активация' } 6 { 'продлённый пробный период' }
        default { 'неизвестно (' + $st + ')' }
    }
}
function Invoke-LicenseCheck {
    Emit 'Проверка активации Windows и Microsoft Office: только чтение, ничего не меняется.'
    Emit 'Важно: программа ищет известные признаки неофициальной активации, но не может дать гарантию на 100%.'
    $domain = $false
    try { $domain = [bool](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch {}

    # ---- Следы известных «активаторов» (KMSAuto, KMSpico, AAct, ohook и т.п.) ----
    $traces = New-Object System.Collections.ArrayList
    $paths = @(
        (Join-Path $env:windir 'KMSAutoS'), (Join-Path $env:ProgramData 'KMSAutoS'), (Join-Path $env:ProgramData 'KMSAuto'),
        (Join-Path $env:ProgramFiles 'KMSpico'), (Join-Path $env:windir 'AAct_Tools'), (Join-Path $env:windir 'SECOH-QAD.exe'),
        (Join-Path $env:windir 'System32\SECOH-QAD.exe'), (Join-Path $env:windir 'System32\SECOH-QAD.dll'),
        (Join-Path $env:ProgramData 'Online_KMS_Activation'), (Join-Path $env:windir 'AutoKMS'), (Join-Path $env:windir 'System32\Tasks\AutoKMS')
    )
    if (${env:ProgramFiles(x86)}) { $paths += (Join-Path ${env:ProgramFiles(x86)} 'KMSpico') }
    foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { [void]$traces.Add('файл или папка ' + $p) } }
    $rx = '(?i)kms(auto|eldi|pico|emulator|_vl|tools)|autopico|autokms|aact|secoh|ohook|online_kms'
    try {
        foreach ($s in @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $rx -or $_.DisplayName -match $rx })) { [void]$traces.Add('служба ' + $s.DisplayName) }
    } catch {}
    try {
        foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { -not ([string]$_.TaskPath).StartsWith('\Microsoft\') -and (([string]$_.TaskName) -match $rx -or ([string]$_.TaskName) -match '(?i)activat') })) { [void]$traces.Add('задание планировщика ' + $t.TaskPath + $t.TaskName) }
    } catch {}
    $ohook = $false
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $pf) { continue }
        foreach ($sub in @('Microsoft Office\root\vfs\System\sppcs.dll', 'Microsoft Office\root\vfs\SystemX86\sppcs.dll')) {
            $f = Join-Path $pf $sub
            if (Test-Path -LiteralPath $f) { [void]$traces.Add('подменённая библиотека лицензий Office ' + $f); $ohook = $true }
        }
    }

    # ---- KMS-сервер ----
    $kmsHost = ''
    try {
        $sps = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SoftwareProtectionPlatform' -ErrorAction Stop
        if ($sps.KeyManagementServiceName) { $kmsHost = [string]$sps.KeyManagementServiceName }
    } catch {}
    $kmsLocal = ($kmsHost -match '^(127\.|localhost|0\.0\.0\.0|10\.\d+\.\d+\.\d+$|::1)')

    # ---- Windows ----
    Emit ''
    Emit '=== Windows ==='
    $winRes = 'unknown'
    $winText = ''
    $wp = $null
    try {
        $wp = @(Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" -ErrorAction Stop) |
            Sort-Object @{ Expression = { if ($_.LicenseStatus -eq 1) { 0 } else { 1 } } } | Select-Object -First 1
    } catch { Mark 'warn' ('Не удалось прочитать сведения о лицензии Windows: ' + $_.Exception.Message) }
    if ($null -eq $wp) {
        Mark 'bad' 'Ключ Windows не установлен: Windows не активирована.'
        $winRes = 'bad'; $winText = 'Windows не активирована.'
    } else {
        $ch = Get-LicChannel ([string]$wp.Description)
        Mark 'info' ('Издание: ' + [string]$wp.Name)
        Mark 'info' ('Тип лицензии: ' + [string]$wp.Description + ' (ключ ...' + [string]$wp.PartialProductKey + ')')
        Mark 'info' ('Состояние: ' + (Get-LicStatusRu ([int]$wp.LicenseStatus)))
        if ([int]$wp.LicenseStatus -ne 1) {
            Mark 'bad' 'Windows не активирована.'
            $winRes = 'bad'; $winText = 'Windows не активирована.'
        } elseif ($ch -eq 'kms') {
            $days = [math]::Round(([double]$wp.GracePeriodRemaining) / 1440)
            Mark 'info' ('Активация через KMS-сервер' + $(if ($kmsHost) { ' ' + $kmsHost } else { '' }) + ', до продления осталось дней: ' + $days)
            if ($domain -and -not $kmsLocal -and $traces.Count -eq 0) {
                Mark 'ok' 'Корпоративная активация (KMS). Компьютер в домене организации, это нормально.'
                $winRes = 'ok'; $winText = 'Windows: корпоративная лицензия организации.'
            } else {
                Mark 'bad' 'Корпоративная активация KMS на домашнем компьютере. Почти всегда это неофициальная (пиратская) активация.'
                $winRes = 'bad'; $winText = 'Windows: похоже на пиратскую активацию (KMS).'
            }
        } else {
            $kind = switch ($ch) { 'oem' { 'OEM, вшита производителем компьютера' } 'retail' { 'розничная или цифровая лицензия' } 'mak' { 'корпоративный ключ MAK' } default { 'лицензия' } }
            Mark 'ok' ('Windows активирована: ' + $kind + '.')
            $winRes = 'ok'; $winText = 'Windows: лицензия (' + $kind + ').'
        }
    }

    # ---- Office ----
    Emit ''
    Emit '=== Microsoft Office ==='
    $offRes = 'none'; $offText = ''
    $offList = @()
    try { $offList += @(Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='0ff1ce15-a989-479d-af46-f275c6370663' AND PartialProductKey IS NOT NULL" -ErrorAction Stop) } catch {}
    try { $offList += @(Get-CimInstance OfficeSoftwareProtectionProduct -Filter "PartialProductKey IS NOT NULL" -ErrorAction Stop) } catch {}
    $c2r = ''
    try { $c2r = [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction Stop).ProductReleaseIds } catch {}
    $subLic = Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\Office\Licenses')
    if ($c2r) { Mark 'info' ('Установлен Office: ' + $c2r) }
    if ($offList.Count -eq 0) {
        if ($c2r -match 'O365|M365' -or $subLic) {
            Mark 'ok' 'Office по подписке Microsoft 365: лицензия проверяется входом в учётную запись Microsoft.'
            $offRes = 'ok'; $offText = 'Office: подписка Microsoft 365.'
        } elseif ($c2r) {
            Mark 'warn' 'Office установлен, но ключ не найден: Office не активирован.'
            $offRes = 'warn'; $offText = 'Office не активирован.'
        } else {
            Mark 'info' 'Microsoft Office не найден.'
            $offText = 'Office не установлен.'
        }
    } else {
        $worstOff = 0
        foreach ($o in $offList) {
            $ch = Get-LicChannel ([string]$o.Description)
            $st = [int]$o.LicenseStatus
            Mark 'info' ([string]$o.Name + ': ' + (Get-LicStatusRu $st) + ' (ключ ...' + [string]$o.PartialProductKey + ')')
            if ($st -ne 1) { if ($worstOff -lt 1) { $worstOff = 1 } }
            elseif ($ch -eq 'kms' -and -not ($domain -and -not $kmsLocal)) { $worstOff = 2 }
        }
        if ($ohook) { $worstOff = 2 }
        if ($worstOff -eq 2) {
            Mark 'bad' 'Office активирован неофициально (KMS на домашнем компьютере или подмена библиотеки лицензий). Похоже на пиратскую версию.'
            $offRes = 'bad'; $offText = 'Office: похоже на пиратскую активацию.'
        } elseif ($worstOff -eq 1) {
            Mark 'warn' 'Office не активирован или работает в пробном режиме.'
            $offRes = 'warn'; $offText = 'Office не активирован.'
        } else {
            Mark 'ok' 'Office активирован официальной лицензией.'
            $offRes = 'ok'; $offText = 'Office: лицензия.'
        }
    }

    # ---- Итог ----
    Emit ''
    if ($traces.Count -gt 0) {
        Mark 'bad' 'Найдены следы программ-активаторов (KMSAuto, KMSpico и подобных). Такие программы часто содержат вирусы:'
        foreach ($t in $traces) { Emit ('      - ' + $t) }
        if ($winRes -eq 'ok') { $winRes = 'bad'; $winText = 'Windows: найдены следы пиратского активатора.' }
    }
    $all = @($winRes, $offRes)
    $text = ($winText + ' ' + $offText).Trim()
    if ($all -contains 'bad') { Verdict 'bad' ($text + ' Подробности в журнале ниже.') }
    elseif ($all -contains 'warn') { Verdict 'warn' $text }
    else { Verdict 'ok' $text }
}

function Invoke-WingetFix {
    $global:Worst = 0
    $w = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $w) {
        Emit 'winget не найден. Пробую зарегистрировать «Установщик приложений»...'
        try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop; Emit 'Регистрация выполнена.' }
        catch { Emit ('Не удалось: ' + $_.Exception.Message) }
        $w = Get-Command winget -ErrorAction SilentlyContinue
        if (-not $w) { Verdict 'bad' 'winget не найден. Обновите Windows или установите «Установщик приложений» из Microsoft Store (на LTSC/Server его нет по умолчанию). После этого перезапустите программу.'; return }
    }
    Run-Exe 'winget.exe' @('--version') 'utf8'
    if ($IsAdmin) { Run-Exe 'winget.exe' @('source', 'reset', '--force') 'utf8' }
    else { Emit 'Сброс источников требует прав администратора: пропущено (запустите программу от администратора).' }
    Run-Exe 'winget.exe' @('source', 'update') 'utf8'
    Run-Exe 'winget.exe' @('source', 'list') 'utf8'
    Verdict 'ok' 'Источники winget обновлены. Если поиск всё равно не работает - проверьте интернет и время (действие «Проверить интернет и DNS»).'
}

# =====================================================================================
#  Syswell 2.0: очистка с подсчётом, безопасность, железо, отчёт мастеру, обновления
# =====================================================================================
function Emit-Data([string]$s) { $Queue.Enqueue('@@DATA|' + $s) }
function Format-Size([double]$b) {
    if ($b -ge 1GB) { return ('{0:N1} ГБ' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} МБ' -f ($b / 1MB)) }
    return ('{0:N0} КБ' -f ($b / 1KB))
}
function Get-PathItems([string[]]$paths) {
    # Пути могут содержать * (профили браузеров), поэтому раскрываем их через Get-Item -Path.
    $out = @()
    foreach ($p in $paths) {
        if (-not $p) { continue }
        try { $out += @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer }) } catch {}
    }
    return $out
}
function Get-FolderBytes($dirs, [string]$filter = '*') {
    $sum = [double]0
    foreach ($d in @($dirs)) {
        $m = Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -File -Filter $filter -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
        if ($m.Sum) { $sum += [double]$m.Sum }
    }
    return $sum
}
function Get-RecycleBytes {
    $sum = [double]0
    try {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        foreach ($dr in [System.IO.DriveInfo]::GetDrives()) {
            if ($dr.DriveType -ne 'Fixed' -or -not $dr.IsReady) { continue }
            $p = Join-Path $dr.RootDirectory.FullName ('$Recycle.Bin\' + $sid)
            if (Test-Path -LiteralPath $p) {
                $m = Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
                if ($m.Sum) { $sum += [double]$m.Sum }
            }
        }
    } catch {}
    return $sum
}
function Get-CleanTargets {
    $la = $env:LOCALAPPDATA
    $ud = 'User Data\*\'
    return @(
        @{ Key = 'usertemp'; Label = 'Временные файлы программ'; Paths = @($env:TEMP); Admin = $false; Default = $true; Filter = '*' },
        @{ Key = 'wintemp'; Label = 'Временные файлы Windows'; Paths = @((Join-Path $env:windir 'Temp')); Admin = $true; Default = $true; Filter = '*' },
        @{ Key = 'wucache'; Label = 'Скачанные обновления Windows (уже установленные)'; Paths = @((Join-Path $env:windir 'SoftwareDistribution\Download')); Admin = $true; Default = $true; Filter = '*' },
        @{ Key = 'dodl'; Label = 'Кэш оптимизации доставки обновлений'; Paths = @((Join-Path $env:windir 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache')); Admin = $true; Default = $true; Filter = '*' },
        @{ Key = 'crash'; Label = 'Отчёты об ошибках и дампы программ'; Paths = @((Join-Path $la 'CrashDumps'), (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive'), (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue'), (Join-Path $la 'Microsoft\Windows\WER\ReportArchive')); Admin = $false; Default = $true; Filter = '*' },
        @{ Key = 'thumbs'; Label = 'Кэш эскизов картинок (создастся заново)'; Paths = @((Join-Path $la 'Microsoft\Windows\Explorer')); Admin = $false; Default = $false; Filter = 'thumbcache_*.db' },
        @{ Key = 'browsers'; Label = 'Кэш браузеров (Chrome, Edge, Яндекс, Opera, Firefox). Пароли и вкладки не трогаются'; Paths = @(
                (Join-Path $la ('Google\Chrome\' + $ud + 'Cache')), (Join-Path $la ('Google\Chrome\' + $ud + 'Code Cache')),
                (Join-Path $la ('Microsoft\Edge\' + $ud + 'Cache')), (Join-Path $la ('Microsoft\Edge\' + $ud + 'Code Cache')),
                (Join-Path $la ('Yandex\YandexBrowser\' + $ud + 'Cache')), (Join-Path $la 'Opera Software\Opera Stable\Cache'),
                (Join-Path $la 'Mozilla\Firefox\Profiles\*\cache2')); Admin = $false; Default = $false; Filter = '*' },
        @{ Key = 'recycle'; Label = 'Корзина (файлы удалятся насовсем)'; Paths = @(); Admin = $false; Default = $false; Filter = '*' }
    )
}
function Invoke-CleanScan {
    Emit 'Подсчёт: сколько места можно освободить. Ничего не удаляется.'
    $total = [double]0
    foreach ($t in Get-CleanTargets) {
        if ($t.Admin -and -not $IsAdmin) {
            Mark 'info' ($t.Label + ': нужны права администратора')
            Emit-Data ('CLEAN|' + $t.Key + '|-1|' + $t.Label + '|' + [int]$t.Default)
            continue
        }
        if ($t.Key -eq 'recycle') { $b = Get-RecycleBytes } else { $b = Get-FolderBytes (Get-PathItems $t.Paths) $t.Filter }
        $total += $b
        Mark 'info' ($t.Label + ': ' + (Format-Size $b))
        Emit-Data ('CLEAN|' + $t.Key + '|' + [int64]$b + '|' + $t.Label + '|' + [int]$t.Default)
    }
    try {
        $wo = Join-Path $env:SystemDrive 'Windows.old'
        if (Test-Path -LiteralPath $wo) { Mark 'info' 'Есть папка Windows.old (старая Windows после обновления). Её удаляет «Очистка диска» Windows: cleanmgr, кнопка «Очистить системные файлы».' }
    } catch {}
    Verdict 'info' ('Можно освободить примерно ' + (Format-Size $total) + '. Отметьте, что удалить, и нажмите «Очистить».')
}
function Remove-FolderContent($dirs, [string]$filter) {
    foreach ($d in @($dirs)) {
        if ($filter -and $filter -ne '*') {
            Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -File -Filter $filter -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        } else {
            Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
function Invoke-CleanSelected([string]$keys) {
    $want = @($keys -split ',' | Where-Object { $_ })
    $freed = [double]0
    foreach ($t in Get-CleanTargets) {
        if ($want -notcontains $t.Key) { continue }
        if ($t.Admin -and -not $IsAdmin) { Mark 'warn' ($t.Label + ': пропущено, нужны права администратора'); continue }
        if ($t.Key -eq 'recycle') {
            $before = Get-RecycleBytes
            try { Clear-RecycleBin -Force -ErrorAction Stop } catch { Emit ('Корзина: ' + $_.Exception.Message) }
            $after = Get-RecycleBytes
        } else {
            $dirs = Get-PathItems $t.Paths
            $before = Get-FolderBytes $dirs $t.Filter
            if ($t.Key -eq 'wucache') { foreach ($sv in 'wuauserv', 'bits') { try { Stop-Service -Name $sv -Force -ErrorAction Stop } catch {} } }
            Remove-FolderContent $dirs $t.Filter
            if ($t.Key -eq 'wucache') { foreach ($sv in 'bits', 'wuauserv') { try { Start-Service -Name $sv -ErrorAction Stop } catch {} } }
            $after = Get-FolderBytes $dirs $t.Filter
        }
        $d = [math]::Max(0, $before - $after)
        $freed += $d
        Mark 'ok' ($t.Label + ': освобождено ' + (Format-Size $d) + $(if ($after -gt 1MB) { ' (занятые файлы пропущены: ' + (Format-Size $after) + ')' } else { '' }))
    }
    Verdict 'ok' ('Готово: освобождено ' + (Format-Size $freed) + '. Файлы, которые сейчас заняты программами, пропущены: это нормально.')
}

function Invoke-VirusScan {
    $global:Worst = 0
    $mp = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
    if (-not (Test-Path -LiteralPath $mp)) { Verdict 'warn' 'Защитник Windows не найден. Скорее всего, установлен другой антивирус: запустите проверку в нём.'; return }
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        if (-not $st.AntivirusEnabled) { Verdict 'warn' 'Защитник Windows выключен, вероятно работает другой антивирус. Запустите быструю проверку в нём.'; return }
    } catch {}
    Emit 'Быстрая проверка на вирусы Защитником Windows. Обычно занимает 2-10 минут, можно пользоваться компьютером.'
    $start = Get-Date
    [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    & $mp -Scan -ScanType 1 2>&1 | ForEach-Object { $t = ([string]$_).Trim(); if ($t) { Emit ('  ' + $t) } }
    $code = $LASTEXITCODE
    $threats = @()
    try { $threats = @(Get-MpThreatDetection -ErrorAction Stop | Where-Object { $_.InitialDetectionTime -ge $start.AddMinutes(-2) }) } catch {}
    if ($threats.Count -gt 0) {
        foreach ($th in $threats) {
            $name = ''
            try { $name = (Get-MpThreat -ThreatID $th.ThreatID -ErrorAction Stop).ThreatName } catch {}
            Mark 'bad' ('Угроза: ' + $name + ' ' + (@($th.Resources) -join ', '))
        }
        Verdict 'bad' ('Найдены угрозы: ' + $threats.Count + '. Защитник уже обезвреживает их. Откройте «Безопасность Windows» > «Журнал защиты», чтобы убедиться, что всё удалено.')
    } elseif ($code -eq 2) {
        Verdict 'bad' 'Защитник нашёл угрозы. Откройте «Безопасность Windows» > «Журнал защиты» и посмотрите подробности.'
    } elseif ($code -eq 0) {
        Verdict 'ok' 'Быстрая проверка завершена: вирусов не найдено.'
    } else {
        Verdict 'warn' ('Проверка завершилась с кодом ' + $code + '. Запустите её ещё раз или проверьте через «Безопасность Windows».')
    }
}

function Get-CmdExe([string]$cmd) {
    $c = [Environment]::ExpandEnvironmentVariables([System.Net.WebUtility]::HtmlDecode($cmd)).Trim()
    if ($c.StartsWith('"')) { $i = $c.IndexOf('"', 1); if ($i -gt 1) { return $c.Substring(1, $i - 1) } }
    if ($c -match '^(.+?\.(exe|com|bat|cmd|vbs|js|scr|lnk))(\s|$)') { return $Matches[1] }
    return ($c -split '\s')[0]
}
function Invoke-SuspiciousCheck {
    $global:Worst = 0
    Emit 'Поиск подозрительных настроек: только чтение, ничего не меняется.'
    # hosts
    try {
        $hp = Join-Path $env:windir 'System32\drivers\etc\hosts'
        $lines = @(Get-Content -LiteralPath $hp -ErrorAction Stop | ForEach-Object { ($_ -replace '#.*$', '').Trim() } | Where-Object { $_ -and $_ -notmatch '^(127\.0\.0\.1|::1)\s+localhost$' })
        if ($lines.Count -eq 0) { Mark 'ok' 'Файл hosts чистый.' }
        else {
            $susp = @($lines | Where-Object { $_ -match '(?i)microsoft|windowsupdate|google|yandex|vk\.com|mail\.ru|kaspersky|eset|avast|drweb|bank|sber|tinkoff' -and $_ -notmatch '^(0\.0\.0\.0|127\.0\.0\.1)\s' })
            if ($susp.Count -gt 0) { Mark 'bad' ('Файл hosts перенаправляет известные сайты (так делают вирусы): ' + (($susp | Select-Object -First 5) -join '; ')) }
            else { Mark 'warn' ('В файле hosts есть записи (' + $lines.Count + '). Если вы их не добавляли, проверьте: ' + (($lines | Select-Object -First 5) -join '; ')) }
        }
    } catch { Mark 'info' 'Файл hosts не удалось прочитать.' }
    # Прокси
    try {
        $is = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        if ($is.ProxyEnable -eq 1 -and $is.ProxyServer) { Mark 'warn' ('Включён прокси-сервер для браузеров: ' + $is.ProxyServer + '. Если вы его не включали, это может быть вирус или рекламная программа.') }
        elseif ($is.AutoConfigURL) { Mark 'warn' ('Задан скрипт настройки прокси: ' + $is.AutoConfigURL) }
        else { Mark 'ok' 'Прокси-сервер для браузеров не включён.' }
    } catch {}
    # DNS
    try {
        $known = '^(8\.8\.8\.8|8\.8\.4\.4|1\.1\.1\.1|1\.0\.0\.1|9\.9\.9\.9|149\.112\.112\.112|77\.88\.8\.[0-9]+|208\.67\.22[0-9]\.22[0-9]|94\.140\.1[45]\.1[45]|10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|127\.)'
        $dns = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop | ForEach-Object { $_.ServerAddresses } | Select-Object -Unique)
        $odd = @($dns | Where-Object { $_ -notmatch $known })
        if ($odd.Count -gt 0) { Mark 'info' ('DNS-серверы: ' + ($dns -join ', ') + '. Адреса ' + ($odd -join ', ') + ' не из известных списков: убедитесь, что это DNS вашего провайдера.') }
        else { Mark 'ok' ('DNS-серверы обычные: ' + ($dns -join ', ')) }
    } catch {}
    # Политики браузеров (принудительные расширения и стартовые страницы)
    $pol = @(
        @{ N = 'Chrome'; P = 'SOFTWARE\Policies\Google\Chrome' }, @{ N = 'Edge'; P = 'SOFTWARE\Policies\Microsoft\Edge' },
        @{ N = 'Яндекс.Браузер'; P = 'SOFTWARE\Policies\YandexBrowser' }, @{ N = 'Firefox'; P = 'SOFTWARE\Policies\Mozilla\Firefox' }
    )
    $polFound = $false
    foreach ($b in $pol) {
        foreach ($root in 'HKLM:\', 'HKCU:\') {
            $k = $root + $b.P
            if (-not (Test-Path $k)) { continue }
            $fl = $k + '\ExtensionInstallForcelist'
            if (Test-Path $fl) {
                $vals = @((Get-Item $fl).GetValueNames() | ForEach-Object { (Get-Item $fl).GetValue($_) })
                if ($vals.Count -gt 0) { Mark 'warn' ($b.N + ': расширения установлены принудительно и не удаляются (' + $vals.Count + '). На домашнем ПК так часто делают рекламные программы: ' + (($vals | Select-Object -First 3) -join '; ')); $polFound = $true }
            }
            try {
                $pv = Get-ItemProperty -Path $k -ErrorAction Stop
                foreach ($nm in 'HomepageLocation', 'DefaultSearchProviderSearchURL', 'NewTabPageLocation') {
                    if ($pv.$nm) { Mark 'warn' ($b.N + ': стартовая страница или поиск закреплены настройкой: ' + $pv.$nm); $polFound = $true }
                }
            } catch {}
        }
    }
    if (-not $polFound) { Mark 'ok' 'Браузеры не заблокированы чужими настройками (расширения, стартовая страница).' }
    # Автозагрузка без цифровой подписи
    $runKeys = @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')
    $unsigned = @(); $scary = @()
    foreach ($rk in $runKeys) {
        try { $k = Get-Item -LiteralPath $rk -ErrorAction Stop } catch { continue }
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            $cmd = [string]$k.GetValue($n)
            if ($cmd -match '(?i)powershell.*-(e|en|enc|encodedcommand)\s|mshta|wscript|cscript|\\temp\\|\\appdata\\local\\temp\\') { $scary += ($n + ': ' + $cmd); continue }
            $exe = Get-CmdExe $cmd
            if ($exe -and (Test-Path -LiteralPath $exe)) {
                try { $sig = Get-AuthenticodeSignature -LiteralPath $exe -ErrorAction Stop; if ($sig.Status -ne 'Valid') { $unsigned += ($n + ' (' + $exe + ')') } } catch {}
            }
        }
    }
    if ($scary.Count -gt 0) { Mark 'bad' ('В автозагрузке есть подозрительные команды (скрипты, запуск из временной папки): ' + (($scary | Select-Object -First 5) -join ' | ')) }
    if ($unsigned.Count -gt 0) { Mark 'warn' ('Программы в автозагрузке без цифровой подписи (не обязательно вирус, но стоит проверить): ' + (($unsigned | Select-Object -First 8) -join '; ')) }
    if ($scary.Count -eq 0 -and $unsigned.Count -eq 0) { Mark 'ok' 'Программы в автозагрузке подписаны производителями.' }
    # Задания планировщика из временных папок и со скрытыми скриптами
    try {
        $bad = @()
        foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { -not ([string]$_.TaskPath).StartsWith('\Microsoft\') })) {
            foreach ($a in @($t.Actions)) {
                $line = ([string]$a.Execute + ' ' + [string]$a.Arguments)
                if ($line -match '(?i)-(e|en|enc|encodedcommand)\s+[A-Za-z0-9+/=]{20,}|mshta|\\appdata\\local\\temp\\|\\temp\\[^\\]+\.(exe|vbs|js|ps1)') { $bad += ($t.TaskPath + $t.TaskName) }
            }
        }
        if ($bad.Count -gt 0) { Mark 'bad' ('Подозрительные задания планировщика (скрытые скрипты или запуск из временной папки): ' + (($bad | Select-Object -Unique -First 5) -join '; ')) }
        else { Mark 'ok' 'Подозрительных заданий в планировщике нет.' }
    } catch {}
    # Исключения Защитника (вирусы любят добавлять себя в исключения)
    try {
        $mpp = Get-MpPreference -ErrorAction Stop
        $ex = @($mpp.ExclusionPath | Where-Object { $_ -and $_ -notmatch '^N/A' })
        $wide = @($ex | Where-Object { $_ -match '^[A-Za-z]:\\?$' -or $_ -match '(?i)\\temp\\?$|\\appdata\\?$|\\users\\?$|\\windows\\?$' })
        if ($wide.Count -gt 0) { Mark 'bad' ('Из проверки Защитника исключены целые папки или диски: ' + ($wide -join '; ') + '. Если это сделали не вы, удалите исключения в «Безопасность Windows».') }
        elseif ($ex.Count -gt 0) { Mark 'info' ('Исключения Защитника: ' + (($ex | Select-Object -First 5) -join '; ')) }
    } catch {}
    Finish-Diag 'Подозрительного не найдено.' 'Есть настройки, которые стоит проверить: смотрите пункты [ВНИМАНИЕ] в журнале.' 'Найдены признаки вредоносной программы: смотрите пункты [ОШИБКА] в журнале и запустите проверку на вирусы.'
}

function Get-HwPairs {
    $r = New-Object System.Collections.ArrayList
    function Add-P([string]$k, $v) { if ($null -ne $v -and [string]$v -ne '') { [void]$r.Add(@{ K = $k; V = [string]$v }) } }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem
        Add-P 'Производитель и модель' (([string]$cs.Manufacturer).Trim() + ' ' + ([string]$cs.Model).Trim())
    } catch {}
    try { $bios = Get-CimInstance Win32_BIOS; Add-P 'Серийный номер' ([string]$bios.SerialNumber).Trim(); Add-P 'BIOS' ([string]$bios.SMBIOSBIOSVersion + ' от ' + $(try { $bios.ReleaseDate.ToString('dd.MM.yyyy') } catch { '' })) } catch {}
    try { $bb = Get-CimInstance Win32_BaseBoard; Add-P 'Материнская плата' (([string]$bb.Manufacturer).Trim() + ' ' + ([string]$bb.Product).Trim()) } catch {}
    try {
        $cpu = @(Get-CimInstance Win32_Processor)[0]
        Add-P 'Процессор' (([string]$cpu.Name).Trim() + ', ядер: ' + $cpu.NumberOfCores + ', потоков: ' + $cpu.NumberOfLogicalProcessors)
    } catch {}
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory)
        $tot = ($mods | Measure-Object Capacity -Sum).Sum
        $desc = ($mods | ForEach-Object { [string]([math]::Round($_.Capacity / 1GB)) + ' ГБ ' + $(if ($_.ConfiguredClockSpeed) { [string]$_.ConfiguredClockSpeed + ' МГц' } else { '' }) }) -join ' + '
        Add-P 'Оперативная память' ([string]([math]::Round($tot / 1GB)) + ' ГБ (' + $desc + ')')
    } catch {}
    try {
        foreach ($g in @(Get-CimInstance Win32_VideoController)) {
            Add-P 'Видеокарта' ([string]$g.Name + ', драйвер ' + $g.DriverVersion + $(if ($g.CurrentHorizontalResolution) { ', экран ' + $g.CurrentHorizontalResolution + 'x' + $g.CurrentVerticalResolution } else { '' }))
        }
    } catch {}
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) { Add-P 'Диск' ([string]$d.FriendlyName + ', ' + $d.MediaType + ', ' + [math]::Round($d.Size / 1GB) + ' ГБ, состояние: ' + $d.HealthStatus) }
    } catch {}
    try {
        foreach ($n in @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })) { Add-P 'Сеть' ([string]$n.InterfaceDescription + ', ' + $n.LinkSpeed + ', MAC ' + $n.MacAddress) }
    } catch {}
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        Add-P 'Windows' ([string]$os.Caption + ', сборка ' + $os.BuildNumber + ', ' + $os.OSArchitecture)
        Add-P 'Windows установлена' ($os.InstallDate.ToString('dd.MM.yyyy'))
        Add-P 'Имя компьютера' $env:COMPUTERNAME
    } catch {}
    try {
        $bat = @(Get-CimInstance Win32_Battery)
        if ($bat.Count -gt 0) { Add-P 'Батарея' ('заряд ' + $bat[0].EstimatedChargeRemaining + '%. Подробный отчёт об износе: действие «Отчёт о батарее ноутбука».') }
    } catch {}
    return $r
}
function Get-WarrantyUrl([string]$vendor, [string]$serial) {
    switch -Regex ($vendor) {
        '(?i)dell' { return 'https://www.dell.com/support/home/ru-ru/product-support/servicetag/' + $serial }
        '(?i)hewlett|hp' { return 'https://support.hp.com/ru-ru/check-warranty' }
        '(?i)lenovo' { return 'https://pcsupport.lenovo.com/ru/ru/warranty-lookup' }
        '(?i)asus' { return 'https://www.asus.com/ru/support/warranty-status-inquiry/' }
        '(?i)acer' { return 'https://www.acer.com/ru-ru/support/warranty' }
        '(?i)msi|micro-star' { return 'https://www.msi.com/support' }
        '(?i)huawei' { return 'https://consumer.huawei.com/ru/support/warranty-query/' }
        default { return '' }
    }
}
function Invoke-HardwareInfo {
    Emit 'Сведения о компьютере:'
    $pairs = @(Get-HwPairs)
    foreach ($p in $pairs) { Emit ('  ' + $p.K.PadRight(26) + $p.V) }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem; $sn = ([string](Get-CimInstance Win32_BIOS).SerialNumber).Trim()
        $u = Get-WarrantyUrl ([string]$cs.Manufacturer) $sn
        if ($u) { Emit ''; Emit ('Проверить гарантию: ' + $u + ' (серийный номер: ' + $sn + ')'); Emit-Data ('WARRANTY|' + $u + '|' + $sn) }
    } catch {}
    Verdict 'info' 'Сведения о компьютере показаны в журнале ниже. Их можно скопировать кнопкой «Копировать».'
}

function ConvertTo-HtmlText([string]$s) { return [System.Net.WebUtility]::HtmlEncode($s) }
function Invoke-MasterReport([string]$version, [string]$outPath = '') {
    Emit 'Собираю отчёт для мастера...'
    $sb = New-Object System.Text.StringBuilder
    $css = 'body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;margin:0;padding:24px}.c{background:#111513;border:1px solid #1E2622;border-radius:12px;padding:18px 22px;max-width:960px;margin:0 auto 16px}h1{margin:0 0 4px;font-size:22px;color:#3DDC84}h2{font-size:16px;margin:0 0 10px}.s{color:#8C9A93;font-size:13px}table{border-collapse:collapse;width:100%}td{padding:6px 8px;border-bottom:1px solid #1A211D;vertical-align:top;font-size:13px}td.k{color:#8C9A93;width:230px}.ok{color:#3DDC84}.warn{color:#F5A524}.bad{color:#F87171}.info{color:#8C9A93}.score{font-size:40px;font-weight:700}@media print{body{background:#fff;color:#000}.c{border-color:#ccc;background:#fff}td.k,.s{color:#555}}'
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Отчёт Syswell</title><style>' + $css + '</style></head><body>')
    [void]$sb.Append('<div class="c"><h1>Отчёт Syswell ' + (ConvertTo-HtmlText $version) + '</h1><div class="s">Создан ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Этот файл можно отправить мастеру. Чтобы сохранить как PDF: Ctrl+P, принтер «Сохранить как PDF».</div></div>')
    # Оценка и результаты проверки (их собрал Invoke-QuickDiag в этом же запуске)
    $chk = @($global:ChkList)
    if ($chk.Count -gt 0) {
        $bad = @($chk | Where-Object { $_.L -eq 'bad' }).Count; $warn = @($chk | Where-Object { $_.L -eq 'warn' }).Count
        $score = [math]::Max(5, 100 - 15 * $bad - 6 * $warn)
        $cls = 'ok'; if ($score -lt 85) { $cls = 'warn' }; if ($score -lt 60) { $cls = 'bad' }
        [void]$sb.Append('<div class="c"><h2>Состояние компьютера</h2><div class="score ' + $cls + '">' + $score + ' <span class="s">из 100</span></div><div class="s">Проблем: ' + $bad + ', замечаний: ' + $warn + '</div><table>')
        foreach ($c in $chk) {
            $mk = switch ($c.L) { 'ok' { '✔' } 'warn' { '⚠' } 'bad' { '✖' } default { 'ℹ' } }
            [void]$sb.Append('<tr><td class="k ' + $c.L + '">' + $mk + ' ' + (ConvertTo-HtmlText $c.T) + '</td><td>' + (ConvertTo-HtmlText $c.D) + '</td></tr>')
        }
        [void]$sb.Append('</table></div>')
    }
    [void]$sb.Append('<div class="c"><h2>Компьютер</h2><table>')
    foreach ($p in @(Get-HwPairs)) { [void]$sb.Append('<tr><td class="k">' + (ConvertTo-HtmlText $p.K) + '</td><td>' + (ConvertTo-HtmlText $p.V) + '</td></tr>') }
    try {
        $v = Get-Volume -ErrorAction Stop | Where-Object { $_.DriveLetter -and $_.Size -gt 0 }
        foreach ($x in $v) { [void]$sb.Append('<tr><td class="k">Диск ' + $x.DriveLetter + ':</td><td>свободно ' + (Format-Size $x.SizeRemaining) + ' из ' + (Format-Size $x.Size) + '</td></tr>') }
    } catch {}
    try {
        $wp = @(Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" -ErrorAction Stop)[0]
        if ($wp) { [void]$sb.Append('<tr><td class="k">Активация Windows</td><td>' + (ConvertTo-HtmlText ((Get-LicStatusRu ([int]$wp.LicenseStatus)) + ', ' + [string]$wp.Description)) + '</td></tr>') }
    } catch {}
    $lic = Get-LicenseState
    [void]$sb.Append('<tr><td class="k">Office</td><td>' + (ConvertTo-HtmlText $lic.Office) + '</td></tr>')
    $bat = Get-BatteryHealth
    if ($bat.Text) { $bc = 'ok'; if ($bat.Pct -ge 0 -and $bat.Pct -lt 70) { $bc = 'warn' }; if ($bat.Pct -ge 0 -and $bat.Pct -lt 50) { $bc = 'bad' }; [void]$sb.Append('<tr><td class="k">Батарея (от новой)</td><td class="' + $bc + '">' + (ConvertTo-HtmlText $bat.Text) + '</td></tr>') }
    [void]$sb.Append('</table></div>')
    # Автозагрузка
    try {
        $st = @(Get-CimInstance Win32_StartupCommand -ErrorAction Stop)
        [void]$sb.Append('<div class="c"><h2>Автозагрузка (' + $st.Count + ')</h2><table>')
        foreach ($s in $st) { [void]$sb.Append('<tr><td class="k">' + (ConvertTo-HtmlText ([string]$s.Name)) + '</td><td>' + (ConvertTo-HtmlText ([System.Net.WebUtility]::HtmlDecode([string]$s.Command))) + '</td></tr>') }
        [void]$sb.Append('</table></div>')
    } catch {}
    # Установленные программы
    try {
        $apps = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and -not $_.SystemComponent } | Sort-Object DisplayName -Unique)
        [void]$sb.Append('<div class="c"><h2>Установленные программы (' + $apps.Count + ')</h2><table>')
        foreach ($a in $apps) { [void]$sb.Append('<tr><td class="k">' + (ConvertTo-HtmlText ([string]$a.DisplayName)) + '</td><td>' + (ConvertTo-HtmlText ([string]$a.DisplayVersion)) + '</td></tr>') }
        [void]$sb.Append('</table></div>')
    } catch {}
    # Последние ошибки
    try {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-7) } -MaxEvents 15 -ErrorAction Stop)
        [void]$sb.Append('<div class="c"><h2>Последние ошибки Windows за 7 дней</h2><table>')
        foreach ($e in $ev) { [void]$sb.Append('<tr><td class="k">' + $e.TimeCreated.ToString('dd.MM HH:mm') + ' ' + (ConvertTo-HtmlText ([string]$e.ProviderName)) + ' ' + $e.Id + '</td><td>' + (ConvertTo-HtmlText ((([string]$e.Message) -split "`n")[0])) + '</td></tr>') }
        [void]$sb.Append('</table></div>')
    } catch {}
    [void]$sb.Append('</body></html>')
    $desk = [Environment]::GetFolderPath('Desktop')
    if (-not $desk -or -not (Test-Path -LiteralPath $desk)) { $desk = $env:USERPROFILE }
    $path = Join-Path $desk ('Syswell_report_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.html')
    if ($outPath) { $path = $outPath }
    [System.IO.File]::WriteAllText($path, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true))
    Emit-Data ('REPORT|' + $path)
    Verdict 'ok' ('Отчёт сохранён на Рабочем столе: ' + (Split-Path $path -Leaf) + '. Отправьте этот файл мастеру.')
}

function Invoke-UpdateCheck([string]$url, [string]$current) {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    Emit ('Проверка обновлений: ' + $url)
    try {
        $j = Invoke-RestMethod -Uri $url -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
        if ($j -is [string]) { $j = $j.TrimStart([char]0xFEFF) | ConvertFrom-Json }   # GitHub raw отдаёт text/plain
        $nv = [string]$j.version; $dl = [string]$j.url; $notes = [string]$j.notes
        $cur = [version](($current -replace '[^0-9.]', '').Trim('.') + '.0')
        $new = [version](($nv -replace '[^0-9.]', '').Trim('.') + '.0')
        if ($new -gt $cur -or ($new -eq $cur -and $current -match 'beta' -and $nv -notmatch 'beta')) {
            Emit-Data ('UPDATE|' + $nv + '|' + $dl + '|' + ($notes -replace '\|', '/'))
            Verdict 'warn' ('Вышла новая версия Syswell ' + $nv + '.')
        } else { Verdict 'ok' ('У вас последняя версия Syswell (' + $current + ').') }
    } catch { Verdict 'warn' ('Не удалось проверить обновления: ' + $_.Exception.Message) }
}

# =====================================================================================
#  Syswell: драйверы, печать и сетевой режим (главный ПК обслуживает другие по IP)
# =====================================================================================
function Invoke-DriverUpdate {
    $global:Worst = 0
    $bad0 = @()
    try { $bad0 = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.Status -and $_.Status -ne 'OK' -and $_.Status -ne 'Unknown' }) } catch {}
    Emit ('Устройств с проблемами до установки: ' + $bad0.Count)
    Emit 'Поиск драйверов в Центре обновления Windows (из интернета)...'
    try {
        $ses = New-Object -ComObject Microsoft.Update.Session
        $ses.ClientApplicationID = 'Syswell'
        $res = $ses.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
    } catch { Mark 'warn' ('Центр обновления недоступен: ' + $_.Exception.Message); Finish-Diag '' 'Драйверы не проверены: Центр обновления недоступен.' ''; return }
    $n = $res.Updates.Count
    if ($n -eq 0) { Mark 'ok' 'Новых драйверов в Центре обновления нет.' }
    else {
        $col = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $res.Updates) { Emit ('  найден: ' + $u.Title); try { if (-not $u.EulaAccepted) { $u.AcceptEula() } } catch {}; [void]$col.Add($u) }
        Emit 'Скачивание драйверов...'
        $dl = $ses.CreateUpdateDownloader(); $dl.Updates = $col
        try { [void]$dl.Download() } catch { Mark 'warn' ('Ошибка скачивания: ' + $_.Exception.Message) }
        Emit 'Установка драйверов...'
        $ins = $ses.CreateUpdateInstaller(); $ins.Updates = $col
        try {
            $r = $ins.Install()
            for ($i = 0; $i -lt $col.Count; $i++) {
                $rc = $r.GetUpdateResult($i).ResultCode
                if ($rc -eq 2) { Mark 'ok' ('Установлен: ' + $col.Item($i).Title) } else { Mark 'warn' ('Не установлен (код ' + $rc + '): ' + $col.Item($i).Title) }
            }
            if ($r.RebootRequired) { Mark 'warn' 'Для завершения установки драйверов нужна перезагрузка.' }
        } catch { Mark 'warn' ('Ошибка установки: ' + $_.Exception.Message) }
    }
    try { [void](& pnputil.exe /scan-devices 2>&1) } catch {}
    Start-Sleep -Seconds 3
    $bad1 = @()
    try { $bad1 = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.Status -and $_.Status -ne 'OK' -and $_.Status -ne 'Unknown' }) } catch {}
    if ($bad1.Count -eq 0) { Mark 'ok' 'Все устройства работают.' }
    else { foreach ($d in $bad1) { Mark 'warn' ('Устройство без рабочего драйвера: ' + $d.FriendlyName + ' (' + $d.InstanceId + ')') } }
    Finish-Diag 'Драйверы в порядке.' 'Драйверы обновлены, но есть замечания.' 'Есть проблемы с драйверами.'
}

function Invoke-PrinterFix {
    $global:Worst = 0
    try {
        $sv = Get-Service -Name Spooler -ErrorAction Stop
        if ($sv.StartType -ne 'Automatic') { Set-Service -Name Spooler -StartupType Automatic; Mark 'ok' 'Служба печати переведена в автозапуск.' }
        if ($sv.Status -ne 'Running') { Start-Service -Name Spooler -ErrorAction Stop; Mark 'ok' 'Служба печати запущена.' }
    } catch { Mark 'bad' ('Служба печати: ' + $_.Exception.Message) }
    $stuck = @()
    try {
        foreach ($p in @(Get-Printer -ErrorAction Stop)) {
            foreach ($jb in @(Get-PrintJob -PrinterName $p.Name -ErrorAction SilentlyContinue)) {
                if (([string]$jb.JobStatus -match 'Error|Deleting|Blocked|Paused') -or ($jb.SubmittedTime -and $jb.SubmittedTime -lt (Get-Date).AddHours(-1))) { $stuck += $jb }
            }
        }
    } catch {}
    if ($stuck.Count -gt 0) {
        Emit ('Зависших заданий печати: ' + $stuck.Count + '. Очищаю очередь...')
        try {
            Stop-Service -Name Spooler -Force -ErrorAction Stop
            Get-ChildItem -LiteralPath (Join-Path $env:windir 'System32\spool\PRINTERS') -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            Start-Service -Name Spooler -ErrorAction Stop
            Mark 'ok' 'Очередь печати очищена, служба перезапущена.'
        } catch { Mark 'warn' ('Не удалось очистить очередь: ' + $_.Exception.Message) }
    } else { Mark 'ok' 'Зависших заданий печати нет.' }
    try {
        $prs = @(Get-Printer -ErrorAction Stop | Where-Object { $_.Name -notmatch '(?i)pdf|xps|onenote|fax|факс' })
        if ($prs.Count -eq 0) { Mark 'info' 'Принтеры не установлены.' }
        foreach ($p in $prs) {
            $st = [string]$p.PrinterStatus
            if ($st -match 'Normal|Idle|^0$') { Mark 'ok' ('Принтер «' + $p.Name + '» готов.') }
            else { Mark 'warn' ('Принтер «' + $p.Name + '»: ' + $st + ' (проверьте, включён ли он и подключён ли к сети).') }
        }
    } catch {}
    Finish-Diag 'Печать в порядке.' 'Печать исправлена, есть замечания по принтерам.' 'Есть проблемы с печатью.'
}

function Expand-IpList([string]$text) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($tok in @($text -split '[\s,;]+' | Where-Object { $_ })) {
        if ($tok -match '^(\d{1,3}\.\d{1,3}\.\d{1,3})\.(\d{1,3})-(\d{1,3})$') {
            $a = [int]$Matches[2]; $b = [int]$Matches[3]; $pre = $Matches[1]
            for ($i = [math]::Min($a, $b); $i -le [math]::Min(254, [math]::Max($a, $b)); $i++) { $out.Add($pre + '.' + $i) }
        } elseif ($tok -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}/(2[2-4])$') {
            $cnt = [int][math]::Pow(2, 24 - [int]$Matches[4]); $o3 = [int]([math]::Floor([int]$Matches[3] / $cnt) * $cnt)
            for ($k = 0; $k -lt $cnt; $k++) { for ($i = 1; $i -le 254; $i++) { $out.Add($Matches[1] + '.' + $Matches[2] + '.' + ($o3 + $k) + '.' + $i) } }
        } elseif ($tok -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$' -or $tok -match '^[A-Za-z0-9][A-Za-z0-9\-\.]*$') { $out.Add($tok) }
        else { Emit ('Пропущено непонятное значение: ' + $tok) }
    }
    return @($out | Select-Object -Unique)
}
# Список с группами: строка «Кабинет 12: 192.168.1.10-40» задаёт группу. Возвращает строки «ip|группа».
function Expand-IpGroups([string]$text) {
    $seen = @{}; $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($text -split '\r?\n')) {
        $g = ''; $body = $line
        if ($line -match '^\s*([^:\d][^:]*):(.*)$') { $g = $Matches[1].Trim(); $body = $Matches[2] }
        foreach ($ip in @(Expand-IpList $body)) { if (-not $seen.ContainsKey($ip)) { $seen[$ip] = 1; $out.Add($ip + '|' + ($g -replace '\|', '/')) } }
    }
    return @($out)
}
function Get-MyIps { try { return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | ForEach-Object { $_.IPAddress }) } catch { return @() } }
function Get-LocalRanges {
    $r = @()
    try {
        foreach ($a in @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' -and $_.PrefixOrigin -ne 'WellKnown' })) {
            $pl = [int]$a.PrefixLength; if ($pl -lt 22) { $pl = 24 }; if ($pl -gt 24) { $pl = 24 }
            $r += ($a.IPAddress + '/' + $pl)
        }
    } catch {}
    return $r
}
function Get-ArpMacs {
    $m = @{}
    try { foreach ($n in @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.LinkLayerAddress -and $_.LinkLayerAddress -notmatch '^(00-00-00-00-00-00|FF-FF-FF-FF-FF-FF)$' })) { $m[$n.IPAddress] = [string]$n.LinkLayerAddress } } catch {}
    return $m
}
function Find-NetHosts([string]$text) {
    $auto = -not $text.Trim()
    if ($auto) {
        $text = (Get-LocalRanges) -join ' '
        Emit ('Автоматический поиск. Сеть этого компьютера: ' + $text)
    }
    $ips = @(Expand-IpList $text)
    if ($auto) {
        # Соседи из ARP-таблицы: так находятся ПК и из других подсетей, с которыми уже была связь.
        try { $ips = @($ips + @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.State -ne 'Unreachable' -and $_.IPAddress -notmatch '^(127|169\.254|22[4-9]|23\d|255)\.' -and $_.IPAddress -notmatch '\.255$' } | ForEach-Object { $_.IPAddress }) | Select-Object -Unique) } catch {}
    }
    $me = @(Get-MyIps)
    Emit ('Проверяю адресов: ' + $ips.Count + ' (ищу компьютеры с общим доступом к файлам, порт 445)...')
    $alive = New-Object System.Collections.Generic.List[string]
    for ($b = 0; $b -lt $ips.Count; $b += 256) {
        if ($Cancel.Stop) { break }
        $chunk = @($ips[$b..([math]::Min($ips.Count, $b + 256) - 1)])
        $pairs = @()
        foreach ($ip in $chunk) {
            $c = New-Object System.Net.Sockets.TcpClient
            try { $pairs += , @($ip, $c, $c.ConnectAsync($ip, 445)) } catch { $c.Dispose() }
        }
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($pairs | ForEach-Object { $_[2] }), 1200) } catch {}
        foreach ($p in $pairs) { if ($p[2].Status -eq 'RanToCompletion' -and $p[1].Connected) { $alive.Add($p[0]) }; try { $p[1].Dispose() } catch {} }
        Emit ('  проверено ' + [math]::Min($ips.Count, $b + 256) + ' из ' + $ips.Count + ', найдено ' + $alive.Count)
    }
    $dn = @{}
    foreach ($ip in $alive) { try { $dn[$ip] = [System.Net.Dns]::GetHostEntryAsync($ip) } catch {} }
    try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($dn.Values), 3000) } catch {}
    $macs = Get-ArpMacs
    foreach ($ip in $alive) {
        $name = ''
        try { if ($dn[$ip].Status -eq 'RanToCompletion') { $name = ($dn[$ip].Result.HostName -split '\.')[0] } } catch {}
        $self = ''; if ($me -contains $ip) { $self = 'this' }
        $mac = ''; if ($macs.ContainsKey($ip)) { $mac = $macs[$ip] }
        Emit-Data ('HOST|' + $ip + '|' + $name + '|' + $self + '|' + $mac)
    }
    return @($alive)
}
function Invoke-NetScan([string]$text) {
    $alive = @(Find-NetHosts $text)
    if ($alive.Count -eq 0) { Verdict 'warn' 'Компьютеры с общим доступом не найдены. Проверьте, что ПК включены и на них разрешено удалённое обслуживание (кнопка «Как подготовить ПК»).' }
    else { Verdict 'ok' ('Найдено компьютеров: ' + $alive.Count + '. Их адреса добавлены в список.') }
}

# --- Wake-on-LAN: «волшебный пакет» включает выключенный ПК по MAC-адресу ---
function Send-Wol([string[]]$macs) {
    $n = 0
    $bcs = @('255.255.255.255')
    foreach ($r in @(Get-LocalRanges)) { $bcs += (($r -split '/')[0] -replace '\.\d+$', '.255') }
    $u = New-Object System.Net.Sockets.UdpClient; $u.EnableBroadcast = $true
    foreach ($m in $macs) {
        $hex = ($m -replace '[^0-9A-Fa-f]', '')
        if ($hex.Length -ne 12) { continue }
        $mb = New-Object byte[] 6; for ($i = 0; $i -lt 6; $i++) { $mb[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
        $pk = New-Object byte[] 102; for ($i = 0; $i -lt 6; $i++) { $pk[$i] = 255 }
        for ($k = 1; $k -le 16; $k++) { [Array]::Copy($mb, 0, $pk, $k * 6, 6) }
        foreach ($bc in ($bcs | Select-Object -Unique)) { foreach ($port in 7, 9) { try { [void]$u.Send($pk, $pk.Length, $bc, $port) } catch {} } }
        $n++
    }
    $u.Close()
    return $n
}

function Send-Telegram([string]$token, [string]$chat, [string]$text) {
    if (-not $token -or -not $chat) { return $false }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $body = @{ chat_id = $chat; text = $text; disable_web_page_preview = 'true' }
        [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $token + '/sendMessage') -Method Post -Body $body -TimeoutSec 20)
        return $true
    } catch { Emit ('Telegram: не удалось отправить (' + $_.Exception.Message + ')'); return $false }
}

$global:NetDeploySb = {
    param($ip, $user, $pass, $src, $exe, $opts, $extra, $cer, $cache)
    $share = '\\' + $ip + '\C$'
    if ($user) { $o = & net.exe use $share $pass ('/user:' + $user) 2>&1 } else { $o = & net.exe use $share 2>&1 }
    if (-not (Test-Path -LiteralPath ($share + '\Windows'))) { return ('ERR|Нет доступа к ПК: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $dir = $share + '\ProgramData\Syswell'
    try {
        [void](New-Item -ItemType Directory -Force -Path ($dir + '\reports') -ErrorAction Stop)
        Get-ChildItem -LiteralPath ($dir + '\reports') -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $src -Destination ($dir + '\WinHelper.ps1') -Force -ErrorAction Stop
        if ($exe -and (Test-Path -LiteralPath $exe)) { Copy-Item -LiteralPath $exe -Destination ($dir + '\Syswell.exe') -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($dir + '\extra.json', [string]$extra, (New-Object System.Text.UTF8Encoding $false))
        $ap = ''; try { $ap = [string]($extra | ConvertFrom-Json).apps } catch {}
        [System.IO.File]::WriteAllText($dir + '\apps.txt', $ap)
        if ($cer -and (Test-Path -LiteralPath $cer)) { Copy-Item -LiteralPath $cer -Destination ($dir + '\syswell.cer') -Force -ErrorAction SilentlyContinue }
        $rep = ''; try { $rep = [string]($extra | ConvertFrom-Json).rep } catch {}
        if ($rep) {
            # Куда кнопка «Сообщить о проблеме» на этом ПК отправляет сообщения: IP главного ПК из той же подсети.
            $rp = ([string]$rep).Split('|'); $mips = @($rp[2] -split ',' | Where-Object { $_ })
            $pre = ($ip -split '\.')[0..2] -join '.'; $mip = @($mips | Where-Object { $_.StartsWith($pre + '.') }) + $mips | Select-Object -First 1
            if ($mip) { [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Syswell')); [System.IO.File]::WriteAllText($share + '\ProgramData\Syswell\master.json', ([ordered]@{ url = ('http://' + $mip + ':' + $rp[0] + '/report/'); key = $rp[1] } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false)) }
        }
        if (Test-Path -LiteralPath ($dir + '\cache')) { Remove-Item -LiteralPath ($dir + '\cache') -Recurse -Force -ErrorAction SilentlyContinue }
        if ($cache -and (Test-Path -LiteralPath $cache)) {
            [void](New-Item -ItemType Directory -Force -Path ($dir + '\cache'))
            foreach ($cid in @($ap -split '[\s,;]+' | Where-Object { $_ -match '^[\w\.\-\+]+$' })) { $cs = Join-Path $cache $cid; if (Test-Path -LiteralPath $cs) { Copy-Item -LiteralPath $cs -Destination ($dir + '\cache') -Recurse -Force -ErrorAction SilentlyContinue } }
        }
    } catch { return ('ERR|Не удалось скопировать Syswell: ' + $_.Exception.Message) }
    $tr = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\Syswell\WinHelper.ps1 -RemoteJob -Opts ' + $opts
    $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
    $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Syswell remote', '/tr', $tr, '/rl', 'highest', '/f')
    $o = & schtasks.exe @ca 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|Не удалось создать задание: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $ra = @('/run', '/s', $ip, '/tn', 'Syswell remote'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
    $o = & schtasks.exe @ra 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|Не удалось запустить задание: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    return 'OK'
}
$global:NetPollSb = {
    param($ip)
    $p = '\\' + $ip + '\C$\ProgramData\Syswell\reports\status.json'
    try { if (Test-Path -LiteralPath $p) { return [System.IO.File]::ReadAllText($p) } } catch {}
    return ''
}
$global:NetFetchSb = {
    param($ip, $user, $pass, $dest)
    $src = '\\' + $ip + '\C$\ProgramData\Syswell\reports'
    try { [void](New-Item -ItemType Directory -Force -Path $dest); Copy-Item -Path ($src + '\*') -Destination $dest -Force -Recurse -ErrorAction Stop } catch { return ('ERR|' + $_.Exception.Message) }
    # Сообщения о проблемах, которые не дошли до главного ПК сразу (он был выключен): забираем и удаляем на месте.
    $ib = '\\' + $ip + '\C$\ProgramData\Syswell\inbox'
    try { if (Test-Path -LiteralPath $ib) { [void](New-Item -ItemType Directory -Force -Path ($dest + '\inbox')); Move-Item -Path ($ib + '\*.json') -Destination ($dest + '\inbox') -Force -ErrorAction SilentlyContinue } } catch {}
    $da = @('/delete', '/s', $ip, '/tn', 'Syswell remote', '/f'); if ($user) { $da += @('/u', $user, '/p', $pass) }
    [void](& schtasks.exe @da 2>&1)
    $da[4] = 'Syswell view'; [void](& schtasks.exe @da 2>&1)
    [void](& net.exe use ('\\' + $ip + '\C$') /delete /y 2>&1)
    return 'OK'
}
# Установка (обновление) самого Syswell на ПК: C:\Program Files\Syswell + ярлык в меню «Пуск» для всех пользователей.
$global:NetInstallSb = {
    param($ip, $user, $pass, $src, $exe, $ver, $cer, $rep)
    $share = '\\' + $ip + '\C$'
    if ($user) { $o = & net.exe use $share $pass ('/user:' + $user) 2>&1 } else { $o = & net.exe use $share 2>&1 }
    if (-not (Test-Path -LiteralPath ($share + '\Windows'))) { return ('ERR|Нет доступа к ПК: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    try {
        $pf = $share + '\Program Files\Syswell'
        [void](New-Item -ItemType Directory -Force -Path $pf -ErrorAction Stop)
        $old = ''; if (Test-Path -LiteralPath ($pf + '\version.txt')) { $old = ([System.IO.File]::ReadAllText($pf + '\version.txt')).Trim() }
        Copy-Item -LiteralPath $exe -Destination ($pf + '\Syswell.exe') -Force -ErrorAction Stop
        Copy-Item -LiteralPath $src -Destination ($pf + '\WinHelper.ps1') -Force -ErrorAction SilentlyContinue
        [System.IO.File]::WriteAllText($pf + '\version.txt', $ver)
        $sm = $share + '\ProgramData\Microsoft\Windows\Start Menu\Programs'
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut($sm + '\Syswell.lnk')
        $lnk.TargetPath = 'C:\Program Files\Syswell\Syswell.exe'; $lnk.WorkingDirectory = 'C:\Program Files\Syswell'; $lnk.IconLocation = 'C:\Program Files\Syswell\Syswell.exe,0'; $lnk.Description = 'Syswell'
        $lnk.Save()
        $pd = $share + '\Users\Public\Desktop'
        if (Test-Path -LiteralPath ($pd + '\Syswell.lnk')) { Copy-Item -LiteralPath ($sm + '\Syswell.lnk') -Destination ($pd + '\Syswell.lnk') -Force -ErrorAction SilentlyContinue }
        [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Syswell'))
        if ($rep) {
            # Куда кнопка «Сообщить о проблеме» на этом ПК отправляет сообщения: IP главного ПК из той же подсети.
            $rp = ([string]$rep).Split('|'); $mips = @($rp[2] -split ',' | Where-Object { $_ })
            $pre = ($ip -split '\.')[0..2] -join '.'; $mip = @($mips | Where-Object { $_.StartsWith($pre + '.') }) + $mips | Select-Object -First 1
            if ($mip) { [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Syswell')); [System.IO.File]::WriteAllText($share + '\ProgramData\Syswell\master.json', ([ordered]@{ url = ('http://' + $mip + ':' + $rp[0] + '/report/'); key = $rp[1] } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false)) }
        }
        # Настройка от имени SYSTEM: значок Syswell у часов для всех пользователей (там кнопка «Сообщить о проблеме»)
        # и сертификат подписи школы в «Доверенные корневые» и «Доверенные издатели».
        $cmd = 'reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" /v "Syswell tray" /t REG_SZ /d "\"C:\Program Files\Syswell\Syswell.exe\" --tray" /f' + "`r`n"
        if ($cer -and (Test-Path -LiteralPath $cer)) {
            Copy-Item -LiteralPath $cer -Destination ($share + '\ProgramData\Syswell\syswell.cer') -Force
            $cmd += "certutil -addstore -f Root C:\ProgramData\Syswell\syswell.cer`r`ncertutil -addstore -f TrustedPublisher C:\ProgramData\Syswell\syswell.cer`r`n"
        }
        [System.IO.File]::WriteAllText($share + '\ProgramData\Syswell\setup.cmd', $cmd)
        $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
        $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Syswell setup', '/tr', 'C:\ProgramData\Syswell\setup.cmd', '/rl', 'highest', '/f')
        [void](& schtasks.exe @ca 2>&1)
        $ra = @('/run', '/s', $ip, '/tn', 'Syswell setup'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
        [void](& schtasks.exe @ra 2>&1)
        Start-Sleep -Seconds 4
        $ra[0] = '/delete'; $ra += '/f'; [void](& schtasks.exe @ra 2>&1)
        [void](& net.exe use $share /delete /y 2>&1)
        if ($old) { return ('OK|обновлён с ' + $old + ' до ' + $ver) } else { return ('OK|установлен, версия ' + $ver) }
    } catch { return ('ERR|' + $_.Exception.Message) }
}
function Start-PoolJob($pool, $sb, [object[]]$argv) {
    $ps = [powershell]::Create(); $ps.RunspacePool = $pool
    [void]$ps.AddScript($sb.ToString())
    foreach ($a in $argv) { [void]$ps.AddArgument($a) }
    return @{ PS = $ps; H = $ps.BeginInvoke() }
}
function Get-PoolResult($j) {
    $r = ''
    try { $r = [string](@($j.PS.EndInvoke($j.H)) | Select-Object -First 1) } catch { $r = 'ERR|' + $_.Exception.Message }
    try { $j.PS.Dispose() } catch {}
    return $r
}
function Get-NetTargets($cfg) {
    # Возвращает строки «ip|группа». Пустой список: сначала Wake-on-LAN (если включён), потом поиск в сети.
    $txt = [string]$cfg.ips
    $list = @()
    if ($cfg.wol) {
        $macs = @()
        $want = @{}; foreach ($x in @(Expand-IpGroups $txt)) { $want[($x -split '\|')[0]] = 1 }
        if ($cfg.macs) { foreach ($p in $cfg.macs.PSObject.Properties) { if ($want.Count -eq 0 -or $want.ContainsKey($p.Name)) { $macs += [string]$p.Value } } }
        if ($macs.Count -gt 0) {
            $n = Send-Wol $macs
            Emit ('Wake-on-LAN: отправлен сигнал включения на ' + $n + ' ПК. Жду 2 минуты, пока они загрузятся...')
            for ($i = 0; $i -lt 24 -and -not $Cancel.Stop; $i++) { Start-Sleep -Seconds 5; if ($i % 6 -eq 5) { Send-Wol $macs | Out-Null } }
        } else { Emit 'Wake-on-LAN: MAC-адреса ещё неизвестны. Они запоминаются, когда ПК хотя бы раз был найден включённым.' }
    }
    if ($txt.Trim()) { $list = @(Expand-IpGroups $txt) } else { $list = @(Find-NetHosts '' | ForEach-Object { $_ + '|' }) }
    return $list
}
function Get-ScoreClass([string]$s) { if (-not $s) { return 'b' }; if ([int]$s -ge 85) { return 'g' }; if ([int]$s -ge 60) { return 'w' }; return 'b' }
function Write-NetSummary($results, [string]$outDir, [string]$histPath = '') {
    $enc = New-Object System.Text.UTF8Encoding $true
    $prev = Update-NetHistory $results $histPath
    # Инвентаризация: одна строка на ПК (для Excel, разделитель «;») и отдельный список программ.
    $inv = @(); $keys = New-Object System.Collections.Generic.List[string]
    $prog = New-Object System.Text.StringBuilder
    [void]$prog.AppendLine('Группа;Компьютер;IP;Программа;Версия;Издатель')
    $q = { param($v) '"' + ([string]$v -replace '"', '""') + '"' }
    foreach ($x in $results) {
        if (-not $x.Dest) { continue }
        $f = Join-Path $x.Dest 'inventory.json'
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $j = [System.IO.File]::ReadAllText($f) | ConvertFrom-Json
            $row = [ordered]@{}
            foreach ($p in @($j.hw)) { $row[[string]$p.K] = [string]$p.V; if (-not $keys.Contains([string]$p.K)) { $keys.Add([string]$p.K) } }
            $row['MAC'] = [string]$j.mac; $row['Диски (SMART)'] = [string]$j.disk; $row['Windows'] = [string]$j.win; $row['Office'] = [string]$j.office; $row['Батарея'] = [string]$j.bat; $row['Программ установлено'] = [string]@($j.apps).Count
            $x.Win = [string]$j.win; $x.Office = [string]$j.office; $x.Bat = [string]$j.bat; $x.BatPct = -1; if ($null -ne $j.batPct) { $x.BatPct = [int]$j.batPct }
            $inv += , @($x, $row)
            foreach ($a in @($j.apps)) { [void]$prog.AppendLine((& $q $x.Group) + ';' + (& $q $x.Name) + ';' + $x.Ip + ';' + (& $q $a.N) + ';' + (& $q $a.V) + ';' + (& $q $a.P)) }
        } catch {}
    }
    foreach ($k in 'MAC', 'Диски (SMART)', 'Windows', 'Office', 'Батарея', 'Программ установлено') { $keys.Add($k) }
    $csv = New-Object System.Text.StringBuilder
    [void]$csv.AppendLine('sep=;')
    [void]$csv.AppendLine('Группа;Компьютер;IP;Оценка;' + (($keys | ForEach-Object { & $q $_ }) -join ';'))
    foreach ($e in $inv) {
        $x = $e[0]; $row = $e[1]
        [void]$csv.AppendLine((& $q $x.Group) + ';' + (& $q $x.Name) + ';' + $x.Ip + ';' + $x.Score + ';' + (($keys | ForEach-Object { & $q $row[$_] }) -join ';'))
    }
    $invPath = Join-Path $outDir 'Инвентаризация.csv'
    [System.IO.File]::WriteAllText($invPath, $csv.ToString(), $enc)
    [System.IO.File]::WriteAllText((Join-Path $outDir 'Программы на ПК.csv'), $prog.ToString(), $enc)
    # Сводка HTML: предупреждения о дисках сверху, дальше по группам, внутри группы худшие ПК первыми.
    $h = [System.Net.WebUtility]
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Syswell: сводка по сети</title><style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;padding:24px}table{border-collapse:collapse;width:100%;max-width:1200px;margin-bottom:22px}td,th{padding:7px 10px;border-bottom:1px solid #1E2622;text-align:left}th{color:#8C9A93}a{color:#3DDC84}.b{color:#F87171}.w{color:#F5A524}.g{color:#3DDC84}h2{margin-top:26px}.box{border:1px solid #F87171;border-radius:10px;padding:10px 16px;max-width:1170px}</style></head><body>')
    $ok = @($results | Where-Object { $_.State -eq 'готово' }).Count
    [void]$sb.Append('<h1 style="color:#3DDC84">Syswell: сводка по сети</h1><p>' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Компьютеров: ' + $results.Count + ', обслужено: ' + $ok + '. Таблицы для Excel: <a href="Инвентаризация.csv">Инвентаризация.csv</a>, <a href="Программы на ПК.csv">Программы на ПК.csv</a>.</p>')
    $disks = @($results | Where-Object { $_.Disk -and $_.Disk -notlike 'ok*' })
    if ($disks.Count -gt 0) {
        [void]$sb.Append('<div class="box"><h2 class="b" style="margin-top:6px">Диски, которые могут скоро выйти из строя (' + $disks.Count + ')</h2><p>Сохраните важные файлы с этих ПК и замените диск.</p><ul>')
        foreach ($x in $disks) { [void]$sb.Append('<li>' + $h::HtmlEncode($x.Name + ' (' + $x.Ip + ')') + ': ' + $h::HtmlEncode(($x.Disk -replace '^\w+:\s*', '')) + '</li>') }
        [void]$sb.Append('</ul></div>')
    }
    $nolic = @($results | Where-Object { $_.Win -and $_.Win -notlike 'активирован*' })
    if ($nolic.Count -gt 0) {
        [void]$sb.Append('<div class="box" style="border-color:#F5A524;margin-top:12px"><h2 class="w" style="margin-top:6px">Windows не активирована (' + $nolic.Count + ')</h2><ul>')
        foreach ($x in $nolic) { [void]$sb.Append('<li>' + $h::HtmlEncode($x.Name + ' (' + $x.Ip + '): ' + $x.Win) + '</li>') }
        [void]$sb.Append('</ul></div>')
    }
    $weak = @($results | Where-Object { $null -ne $_.BatPct -and $_.BatPct -ge 0 -and $_.BatPct -lt 50 })
    if ($weak.Count -gt 0) {
        [void]$sb.Append('<div class="box" style="border-color:#F5A524;margin-top:12px"><h2 class="w" style="margin-top:6px">Батареи ноутбуков под замену (' + $weak.Count + ')</h2><ul>')
        foreach ($x in $weak) { [void]$sb.Append('<li>' + $h::HtmlEncode($x.Name + ' (' + $x.Ip + '): ' + $x.Bat) + '</li>') }
        [void]$sb.Append('</ul></div>')
    }
    foreach ($grp in @($results | Group-Object { $_.Group } | Sort-Object Name)) {
        $gn = $grp.Name; if (-not $gn) { $gn = 'Без группы' }
        $gs = @($grp.Group | Where-Object { $_.Score } | ForEach-Object { [int]$_.Score })
        $avg = ''; if ($gs.Count -gt 0) { $avg = ', средняя оценка ' + [int](($gs | Measure-Object -Average).Average) }
        [void]$sb.Append('<h2>' + $h::HtmlEncode($gn) + ' <span style="color:#8C9A93;font-size:14px">(' + $grp.Count + ' ПК' + $avg + ')</span></h2><table><tr><th>Оценка</th><th>Было</th><th>Компьютер</th><th>IP</th><th>Диски</th><th>Windows</th><th>Батарея</th><th>Состояние</th><th>Отчёт</th></tr>')
        foreach ($x in @($grp.Group | Sort-Object { if ($_.Score) { [int]$_.Score } else { -1 } })) {
            $link = ''; if ($x.Rep -and (Test-Path -LiteralPath $x.Rep)) { $link = '<a href="' + ([uri]$x.Rep).AbsoluteUri + '">открыть</a>' }
            $dk = ''; if ($x.Disk) { if ($x.Disk -like 'ok*') { $dk = '<span class="g">в порядке</span>' } else { $dk = '<span class="b">' + $h::HtmlEncode(($x.Disk -replace '^\w+:\s*', '')) + '</span>' } }
            $was = ''
            if ($prev.ContainsKey($x.Ip)) {
                $pv = $prev[$x.Ip]; $ps = [string]$pv.s
                if ($ps -and $x.Score) { $dlt = [int]$x.Score - [int]$ps; $arrow = ''; if ($dlt -gt 0) { $arrow = ' <span class="g">+' + $dlt + '</span>' } elseif ($dlt -lt 0) { $arrow = ' <span class="b">' + $dlt + '</span>' } }
                else { $arrow = '' }
                $was = $ps + $arrow + '<br><span style="color:#8C9A93;font-size:12px">' + [string]$pv.d + '</span>'
            }
            [void]$sb.Append('<tr><td class="' + (Get-ScoreClass $x.Score) + '">' + $x.Score + '</td><td>' + $was + '</td><td>' + $h::HtmlEncode($x.Name) + '</td><td>' + $x.Ip + '</td><td>' + $dk + '</td><td>' + $h::HtmlEncode([string]$x.Win) + '</td><td>' + $h::HtmlEncode([string]$x.Bat) + '</td><td>' + $h::HtmlEncode($x.State) + '</td><td>' + $link + '</td></tr>')
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('</body></html>')
    $idx = Join-Path $outDir 'Сводка.html'
    [System.IO.File]::WriteAllText($idx, $sb.ToString(), $enc)
    try { [void](Write-DirectorReport $results $outDir $prev) } catch { Emit ('Отчёт для руководства не создан: ' + $_.Exception.Message) }
    return $idx
}
# --- Отчёт для руководства: одна страница, светлая, для печати; сохраняется в PDF через Microsoft Edge ---
function ConvertTo-PdfFile([string]$html, [string]$pdf) {
    $br = ''
    foreach ($c in @((Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'), (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'), (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'))) { if ($c -and (Test-Path -LiteralPath $c)) { $br = $c; break } }
    if (-not $br) { return $false }
    $prof = Join-Path $env:TEMP 'syswell-pdf'
    try {
        if (Test-Path -LiteralPath $pdf) { Remove-Item -LiteralPath $pdf -Force -ErrorAction SilentlyContinue }
        $a = @('--headless', '--disable-gpu', '--no-first-run', '--no-pdf-header-footer', ('--user-data-dir=' + $prof), ('--print-to-pdf=' + $pdf), ([uri]$html).AbsoluteUri)
        $p = Start-Process -FilePath $br -ArgumentList ($a | ForEach-Object { '"' + $_ + '"' }) -WindowStyle Hidden -PassThru
        if (-not $p.WaitForExit(90000)) { try { $p.Kill() } catch {} }
    } catch { return $false }
    return (Test-Path -LiteralPath $pdf)
}
function Write-DirectorReport($results, [string]$outDir, $prev) {
    $h = [System.Net.WebUtility]
    $all = @($results); $done = @($all | Where-Object { $_.State -eq 'готово' })
    $sc = @($done | Where-Object { $_.Score } | ForEach-Object { [int]$_.Score })
    $avg = 0; if ($sc.Count -gt 0) { $avg = [int](($sc | Measure-Object -Average).Average) }
    $pv = @(); foreach ($x in $done) { if ($prev -and $prev.ContainsKey($x.Ip) -and [string]$prev[$x.Ip].s) { $pv += [int]$prev[$x.Ip].s } }
    $trend = ''
    if ($pv.Count -gt 0) {
        $d = $avg - [int](($pv | Measure-Object -Average).Average)
        if ($d -gt 0) { $trend = '<span class="g">+' + $d + ' к прошлому разу</span>' } elseif ($d -lt 0) { $trend = '<span class="b">' + $d + ' к прошлому разу</span>' } else { $trend = 'как в прошлый раз' }
    }
    $attn = @($done | Where-Object { $_.Score -and [int]$_.Score -lt 60 })
    $disks = @($all | Where-Object { $_.Disk -and $_.Disk -notlike 'ok*' })
    $nolic = @($all | Where-Object { $_.Win -and $_.Win -notlike 'активирован*' })
    $bats = @($all | Where-Object { $null -ne $_.BatPct -and $_.BatPct -ge 0 -and $_.BatPct -lt 50 })
    $fail = @($all | Where-Object { $_.State -ne 'готово' -and $_.State -notlike 'Это главный*' })
    $kpi = { param($v, $t, $cls) '<div class="k"><div class="v ' + $cls + '">' + $v + '</div><div class="t">' + $t + '</div></div>' }
    $avgCls = 'g'; if ($avg -lt 85) { $avgCls = 'w' }; if ($avg -lt 60) { $avgCls = 'b' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Состояние компьютеров</title><style>@page{size:A4;margin:14mm}body{font-family:Segoe UI,Arial,sans-serif;color:#13201A;margin:0;font-size:12.5px}h1{font-size:22px;margin:0}h2{font-size:15px;margin:18px 0 6px;border-bottom:2px solid #138A4A;padding-bottom:3px}.s{color:#56655E}.row{display:flex;gap:10px;margin-top:12px}.k{flex:1;border:1px solid #D2DCD6;border-radius:8px;padding:8px 10px}.v{font-size:24px;font-weight:700}.t{color:#56655E;font-size:11.5px}.g{color:#138A4A}.w{color:#A86400}.b{color:#C62828}table{border-collapse:collapse;width:100%}td,th{padding:4px 6px;border-bottom:1px solid #E3EBE6;text-align:left}th{color:#56655E;font-weight:600}ul{margin:4px 0;padding-left:18px}li{margin:2px 0}</style></head><body>')
    [void]$sb.Append('<h1>Состояние компьютеров</h1><div class="s">Отчёт Syswell от ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Проверено и обслужено автоматически.</div>')
    [void]$sb.Append('<div class="row">' + (& $kpi $all.Count 'компьютеров в сети' '') + (& $kpi $done.Count 'обслужено сейчас' 'g') + (& $kpi $avg ('средняя оценка из 100<br>' + $trend) $avgCls) + (& $kpi $attn.Count 'требуют внимания (оценка ниже 60)' $(if ($attn.Count) { 'b' } else { 'g' })) + '</div>')
    [void]$sb.Append('<div class="row">' + (& $kpi $disks.Count 'дисков под угрозой поломки' $(if ($disks.Count) { 'b' } else { 'g' })) + (& $kpi $nolic.Count 'Windows без активации' $(if ($nolic.Count) { 'w' } else { 'g' })) + (& $kpi $bats.Count 'батарей ноутбуков под замену' $(if ($bats.Count) { 'w' } else { 'g' })) + (& $kpi $fail.Count 'не удалось обслужить' $(if ($fail.Count) { 'w' } else { 'g' })) + '</div>')
    # Что нужно сделать (решения для руководства)
    $todo = @()
    if ($disks.Count) { $todo += ('Заменить диски на ' + $disks.Count + ' ПК, пока они не вышли из строя: ' + (($disks | Select-Object -First 8 | ForEach-Object { $h::HtmlEncode($_.Name) }) -join ', ') + $(if ($disks.Count -gt 8) { ' и другие' } else { '' }) + '.') }
    if ($bats.Count) { $todo += ('Купить батареи для ' + $bats.Count + ' ноутбуков (держат меньше половины заряда).') }
    if ($nolic.Count) { $todo += ('Активировать Windows на ' + $nolic.Count + ' ПК.') }
    if ($attn.Count) { $todo += ('Осмотреть ' + $attn.Count + ' ПК с низкой оценкой: возможно, нужен ремонт или замена.') }
    if ($fail.Count) { $todo += ('Проверить ' + $fail.Count + ' ПК, до которых Syswell не достучался (выключены или не подготовлены).') }
    [void]$sb.Append('<h2>Что нужно сделать</h2>')
    if ($todo.Count) { [void]$sb.Append('<ul>' + (($todo | ForEach-Object { '<li>' + $_ + '</li>' }) -join '') + '</ul>') } else { [void]$sb.Append('<p class="g">Серьёзных проблем не найдено. Дополнительных расходов не требуется.</p>') }
    # По кабинетам
    [void]$sb.Append('<h2>По кабинетам</h2><table><tr><th>Кабинет / группа</th><th>ПК</th><th>Обслужено</th><th>Средняя оценка</th><th>Требуют внимания</th></tr>')
    foreach ($grp in @($all | Group-Object { $_.Group } | Sort-Object Name)) {
        $gn = $grp.Name; if (-not $gn) { $gn = 'Без группы' }
        $gd = @($grp.Group | Where-Object { $_.State -eq 'готово' })
        $gs = @($gd | Where-Object { $_.Score } | ForEach-Object { [int]$_.Score })
        $ga = ''; $gc = ''; if ($gs.Count) { $ga = [int](($gs | Measure-Object -Average).Average); $gc = 'g'; if ($ga -lt 85) { $gc = 'w' }; if ($ga -lt 60) { $gc = 'b' } }
        $gb = @($gd | Where-Object { $_.Score -and [int]$_.Score -lt 60 }).Count
        [void]$sb.Append('<tr><td>' + $h::HtmlEncode($gn) + '</td><td>' + $grp.Count + '</td><td>' + $gd.Count + '</td><td class="' + $gc + '">' + $ga + '</td><td>' + $gb + '</td></tr>')
    }
    [void]$sb.Append('</table>')
    # Худшие ПК
    $worst = @($done | Where-Object { $_.Score -and [int]$_.Score -lt 85 } | Sort-Object { [int]$_.Score } | Select-Object -First 10)
    if ($worst.Count) {
        [void]$sb.Append('<h2>Компьютеры в худшем состоянии</h2><table><tr><th>Компьютер</th><th>Кабинет</th><th>Оценка</th><th>Причина</th></tr>')
        foreach ($x in $worst) {
            $why = @(); if ($x.Disk -and $x.Disk -notlike 'ok*') { $why += 'диск' }; if ($x.Win -and $x.Win -notlike 'активирован*') { $why += 'активация' }; if ($null -ne $x.BatPct -and $x.BatPct -ge 0 -and $x.BatPct -lt 50) { $why += 'батарея' }
            if (-not $why.Count) { $why += 'ошибки системы (подробно в отчёте ПК)' }
            [void]$sb.Append('<tr><td>' + $h::HtmlEncode($x.Name) + '</td><td>' + $h::HtmlEncode($x.Group) + '</td><td class="' + (Get-ScoreClass $x.Score) + '">' + $x.Score + '</td><td>' + ($why -join ', ') + '</td></tr>')
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('<p class="s" style="margin-top:16px">Оценка 85–100: в порядке; 60–84: есть замечания; ниже 60: нужен ремонт. Подробные отчёты по каждому ПК и таблица инвентаризации для Excel лежат в той же папке.</p></body></html>')
    $html = Join-Path $outDir 'Отчёт для руководства.html'
    [System.IO.File]::WriteAllText($html, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true))
    $pdf = Join-Path $outDir 'Отчёт для руководства.pdf'
    if (ConvertTo-PdfFile $html $pdf) { Emit 'Отчёт для руководства сохранён в PDF.'; return $pdf }
    Emit 'Отчёт для руководства сохранён в HTML (Microsoft Edge не найден, PDF не создан: откройте файл и нажмите Ctrl+P, «Сохранить как PDF»).'
    return $html
}
function Invoke-NetDeploy([string]$cfgJson) {
    $cfg = $cfgJson | ConvertFrom-Json
    $user = [string]$cfg.user; $pass = [string]$cfg.pass; $opts = [string]$cfg.opts; $src = [string]$cfg.src; $exe = [string]$cfg.exe
    $outDir = [string]$cfg.out; $maxPar = [int]$cfg.par; $apps = [string]$cfg.apps
    $prnMap = @{}; foreach ($line in @(([string]$cfg.printers) -split '\r?\n')) { if ($line -match '^\s*(.+?)\s*=\s*(.+?)\s*$') { $prnMap[$Matches[1]] = $Matches[2] } }
    $global:NetStart = Get-Date
    $targets = @(Get-NetTargets $cfg)
    $me = @(Get-MyIps)
    if ($targets.Count -eq 0) { Verdict 'warn' 'В сети не найдено компьютеров, готовых к обслуживанию. Проверьте, что ПК включены и подготовлены (кнопка «Как подготовить ПК»).'; return }
    if ($maxPar -lt 1) { $maxPar = 25 }
    [void](New-Item -ItemType Directory -Force -Path $outDir)
    Emit ('Компьютеров в списке: ' + $targets.Count + '. Одновременно обслуживается не больше ' + $maxPar + '. Отчёты: ' + $outDir)
    $cacheDir = ''
    if ($opts -match 'w' -and $apps.Trim()) { $cacheDir = Update-AppCache $apps }
    $pool = [runspacefactory]::CreateRunspacePool(1, 24); $pool.Open()
    $st = @{}
    $pending = New-Object System.Collections.Queue
    foreach ($t in $targets) {
        $ip = ($t -split '\|')[0]; $grp = ''; if ($t -match '\|(.*)$') { $grp = $Matches[1] }
        if ($me -contains $ip) { Emit-Data ('NET|' + $ip + '|Это главный ПК, пропущен||||||' + $grp); continue }
        $st[$ip] = @{ Ip = $ip; Group = $grp; Phase = 'wait'; Name = ''; Job = $null; NextPoll = [datetime]::MinValue; Start = $null; Score = ''; Pct = 0; Eta = 0; Disk = ''; Dest = '' }
        $pending.Enqueue($ip)
        Emit-Data ('NET|' + $ip + '|В очереди||||||' + $grp)
    }
    $results = @()
    $durs = New-Object System.Collections.Generic.List[double]
    $lastProg = [datetime]::MinValue
    while ($true) {
        if ($Cancel.Stop) { Emit 'Остановлено. Уже запущенные ПК закончат обслуживание сами, отчёты останутся у них в C:\ProgramData\Syswell\reports.'; break }
        $active = @($st.Values | Where-Object { $_.Phase -in 'deploy', 'run', 'fetch' }).Count
        while ($active -lt $maxPar -and $pending.Count -gt 0) {
            $ip = $pending.Dequeue(); $s = $st[$ip]
            $prn = ''; if ($prnMap.ContainsKey($s.Group)) { $prn = $prnMap[$s.Group] } elseif ($prnMap.ContainsKey('*')) { $prn = $prnMap['*'] }
            $extra = ([ordered]@{ apps = $apps; students = [string]$cfg.students; printer = $prn; group = $s.Group; rep = [string]$cfg.rep } | ConvertTo-Json -Compress)
            $s.Phase = 'deploy'; $s.Job = Start-PoolJob $pool $global:NetDeploySb @($ip, $user, $pass, $src, $exe, $opts, $extra, [string]$cfg.cer, $cacheDir)
            Emit-Data ('NET|' + $ip + '|Подключение и установка Syswell||'); $active++
        }
        foreach ($ip in @($st.Keys)) {
            $s = $st[$ip]
            if ($s.Job -and $s.Job.H.IsCompleted) {
                $r = Get-PoolResult $s.Job; $s.Job = $null
                switch ($s.Phase) {
                    'deploy' {
                        if ($r -eq 'OK') { $s.Phase = 'run'; $s.Start = Get-Date; $s.NextPoll = (Get-Date).AddSeconds(20); Emit-Data ('NET|' + $ip + '|Запущено, идёт обслуживание||') }
                        else { $s.Phase = 'fail'; Emit-Data ('NET|' + $ip + '|' + ($r -replace '^ERR\|', 'Ошибка: ') + '||'); $results += @{ Ip = $ip; Group = $s.Group; Name = ''; State = ($r -replace '^ERR\|', ''); Score = ''; Rep = ''; Disk = ''; Dest = '' } }
                    }
                    'run' {
                        if ($r) {
                            try {
                                $js = $r | ConvertFrom-Json
                                $s.Name = [string]$js.name; $s.Score = [string]$js.score
                                if ($js.mac) { Emit-Data ('MAC|' + $ip + '|' + [string]$js.mac) }
                                if ($js.done) {
                                    $s.Disk = [string]$js.disk
                                    $s.Phase = 'fetch'; $s.Dest = Join-Path $outDir ((($s.Group + ' ') -replace '^ $', '') + ($s.Name -replace '[\\/:*?"<>|]', '_') + '_' + $ip).Trim()
                                    $s.Job = Start-PoolJob $pool $global:NetFetchSb @($ip, $user, $pass, $s.Dest)
                                    Emit-Data ('NET|' + $ip + '|Получение отчёта|' + $s.Score + '||' + $s.Name)
                                } else {
                                    $s.Pct = [int]$js.pct; $s.Eta = [double]$js.eta
                                    $fin = (Get-Date).AddMinutes($s.Eta).ToString('HH:mm')
                                    Emit-Data ('NET|' + $ip + '|' + [string]$js.state + '|||' + $s.Name + '|' + $s.Pct + '%|' + $fin)
                                }
                            } catch {}
                        }
                        if ($s.Phase -eq 'run' -and $s.Start -and ((Get-Date) - $s.Start).TotalHours -gt 3) { $s.Phase = 'fail'; Emit-Data ('NET|' + $ip + '|Нет ответа больше 3 часов||'); $results += @{ Ip = $ip; Group = $s.Group; Name = $s.Name; State = 'нет ответа'; Score = ''; Rep = ''; Disk = ''; Dest = '' } }
                    }
                    'fetch' {
                        $s.Phase = 'done'
                        if ($s.Start) { $durs.Add(((Get-Date) - $s.Start).TotalMinutes) }
                        $rep = Join-Path $s.Dest 'report.html'
                        $dk = ''; if ($s.Disk -and $s.Disk -notlike 'ok*') { $dk = ' (ДИСК!)' }
                        if ($r -eq 'OK') { Emit-Data ('NET|' + $ip + '|Готово' + $dk + '|' + $s.Score + '|' + $rep + '|' + $s.Name) } else { Emit-Data ('NET|' + $ip + '|Готово, но отчёт не скопирован: ' + $r + '|' + $s.Score + '||' + $s.Name) }
                        $results += @{ Ip = $ip; Group = $s.Group; Name = $s.Name; State = 'готово'; Score = $s.Score; Rep = $rep; Disk = $s.Disk; Dest = $s.Dest }
                    }
                }
            }
            if ($s.Phase -eq 'run' -and -not $s.Job -and (Get-Date) -ge $s.NextPoll) { $s.NextPoll = (Get-Date).AddSeconds(30); $s.Job = Start-PoolJob $pool $global:NetPollSb @($ip) }
        }
        $left = @($st.Values | Where-Object { $_.Phase -notin 'done', 'fail' }).Count
        if (((Get-Date) - $lastProg).TotalSeconds -ge 5 -or $left -eq 0) {
            $lastProg = Get-Date
            $act = @($st.Values | Where-Object { $_.Phase -in 'deploy', 'run', 'fetch' })
            $avg = 40.0; if ($durs.Count -gt 0) { $avg = [double]($durs | Measure-Object -Average).Average }
            $maxAct = 0.0
            foreach ($a in $act) {
                $e = $avg
                if ($a.Phase -eq 'run' -and $a.Pct -gt 0) { $e = [double]$a.Eta } elseif ($a.Phase -eq 'fetch') { $e = 0.5 }
                if ($e -gt $maxAct) { $maxAct = $e }
            }
            $etaAll = $maxAct + [math]::Ceiling($pending.Count / [double]$maxPar) * $avg
            $now = (@($act | Sort-Object { $_.Pct } -Descending | Select-Object -First 8 | ForEach-Object { $nm = $_.Name; if (-not $nm) { $nm = $_.Ip }; $nm + ' ' + $_.Pct + '%' }) -join ', ') -replace '\|', '/'
            Emit-Data ('PROG|' + ($st.Count - $left) + '|' + $st.Count + '|' + $act.Count + '|' + [int][math]::Ceiling($etaAll) + '|' + $now)
        }
        if ($left -eq 0) { break }
        Start-Sleep -Milliseconds 1500
    }
    try { $pool.Close(); $pool.Dispose() } catch {}
    $idx = Write-NetSummary $results $outDir ([string]$cfg.hist)
    Emit-Data ('NETDONE|' + $outDir + '|' + $idx)
    $ok = @($results | Where-Object { $_.State -eq 'готово' }).Count
    $mins = [int]((Get-Date) - $global:NetStart).TotalMinutes
    $badDisks = @($results | Where-Object { $_.Disk -and $_.Disk -notlike 'ok*' }).Count
    $worst = @($results | Where-Object { $_.Score } | Sort-Object { [int]$_.Score } | Select-Object -First 5 | ForEach-Object { $_.Name + ' ' + $_.Score })
    $tg = 'Syswell: обслуживание сети завершено.' + "`n" + 'Обслужено ' + $ok + ' из ' + $results.Count + ' ПК за ' + $mins + ' мин.'
    if ($badDisks -gt 0) { $tg += "`n" + 'Внимание: диски скоро могут выйти из строя на ' + $badDisks + ' ПК.' }
    if ($worst.Count -gt 0) { $tg += "`n" + 'Худшие оценки: ' + ($worst -join ', ') }
    $fails = $results.Count - $ok; if ($fails -gt 0) { $tg += "`n" + 'Не удалось обслужить: ' + $fails + ' ПК.' }
    [void](Send-Telegram ([string]$cfg.tgToken) ([string]$cfg.tgChat) $tg)
    if ($ok -eq $results.Count -and $ok -gt 0) { Verdict 'ok' ('Готово: обслужено компьютеров ' + $ok + '. Сводка, отчёты и инвентаризация: ' + $outDir) }
    else { Verdict 'warn' ('Обслужено ' + $ok + ' из ' + $results.Count + ' компьютеров. Причины ошибок видны в таблице. Сводка: ' + $idx) }
}
function Invoke-NetInstall([string]$cfgJson) {
    $cfg = $cfgJson | ConvertFrom-Json
    $exe = [string]$cfg.exe
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { Verdict 'warn' 'Чтобы разнести Syswell по компьютерам, запустите программу через Syswell.exe (сейчас она запущена из файла .ps1).'; return }
    $global:SwVersion = [string]$cfg.ver
    $targets = @(Get-NetTargets $cfg)
    $me = @(Get-MyIps)
    $pool = [runspacefactory]::CreateRunspacePool(1, 24); $pool.Open()
    $jobs = @{}
    $okN = 0; $all = 0
    $queue = New-Object System.Collections.Queue
    foreach ($t in $targets) { $ip = ($t -split '\|')[0]; if ($me -contains $ip) { continue }; $queue.Enqueue($ip); $all++; Emit-Data ('NET|' + $ip + '|В очереди на установку Syswell||') }
    while ($queue.Count -gt 0 -or $jobs.Count -gt 0) {
        if ($Cancel.Stop) { break }
        while ($jobs.Count -lt 20 -and $queue.Count -gt 0) { $ip = $queue.Dequeue(); $jobs[$ip] = Start-PoolJob $pool $global:NetInstallSb @($ip, [string]$cfg.user, [string]$cfg.pass, [string]$cfg.src, $exe, $global:SwVersion, [string]$cfg.cer, [string]$cfg.rep); Emit-Data ('NET|' + $ip + '|Копирую Syswell||') }
        foreach ($ip in @($jobs.Keys)) {
            if ($jobs[$ip].H.IsCompleted) {
                $r = Get-PoolResult $jobs[$ip]; $jobs.Remove($ip)
                if ($r -like 'OK*') { $okN++; Emit-Data ('NET|' + $ip + '|Syswell ' + ($r -replace '^OK\|', '') + '||||100%|') } else { Emit-Data ('NET|' + $ip + '|' + ($r -replace '^ERR\|', 'Ошибка: ') + '||') }
            }
        }
        Emit-Data ('PROG|' + ($all - $queue.Count - $jobs.Count) + '|' + $all + '|' + $jobs.Count + '|1|')
        Start-Sleep -Milliseconds 700
    }
    try { $pool.Close(); $pool.Dispose() } catch {}
    if ($okN -eq $all -and $all -gt 0) { Verdict 'ok' ('Syswell ' + $global:SwVersion + ' установлен на ' + $okN + ' ПК: C:\Program Files\Syswell, ярлык в меню «Пуск».') }
    else { Verdict 'warn' ('Syswell установлен на ' + $okN + ' из ' + $all + ' ПК. Причины ошибок видны в таблице.') }
}

# ===== Функции, которые выполняются на обслуживаемом ПК =====
function Get-WingetExe {
    try {
        $c = @(Resolve-Path -Path (Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe') -ErrorAction Stop | Sort-Object { $_.Path } -Descending)
        if ($c.Count -gt 0) { return $c[0].Path }
    } catch {}
    $u = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    if (Test-Path -LiteralPath $u) { return $u }
    return ''
}
# --- Общий кэш установщиков: главный ПК скачивает программу один раз и раздаёт её по локальной сети ---
function Update-AppCache([string]$apps) {
    $ids = @($apps -split '[\s,;]+' | Where-Object { $_ -match '^[\w\.\-\+]+$' })
    if ($ids.Count -eq 0) { return '' }
    $wg = Get-WingetExe
    if (-not $wg) { Emit 'winget на главном ПК не найден: каждый ПК скачает программы сам.'; return '' }
    $root = Join-Path $env:LOCALAPPDATA 'Syswell\cache'
    [void](New-Item -ItemType Directory -Force -Path $root)
    $n = 0
    foreach ($id in $ids) {
        $n++
        $d = Join-Path $root $id
        $have = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -notin '.yaml', '.yml' })
        if ($have.Count -gt 0 -and ((Get-Date) - $have[0].LastWriteTime).TotalDays -lt 14) { Emit ('Кэш: ' + $id + ' уже скачан (' + $n + ' из ' + $ids.Count + ').'); continue }
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
        Emit ('Кэш: скачиваю ' + $id + ' один раз для всех ПК (' + $n + ' из ' + $ids.Count + ')...')
        $common = @('-e', '-d', $d, '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        Run-Exe $wg (@('download', '--id', $id, '--scope', 'machine') + $common) 'utf8'
        if ($LASTEXITCODE -ne 0) { Run-Exe $wg (@('download', '--id', $id) + $common) 'utf8' }
        $have = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -notin '.yaml', '.yml' })
        if ($have.Count -eq 0) { Emit ('Кэш: ' + $id + ' скачать не удалось, этот ПК скачает его из интернета сам.'); Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    return $root
}
# На обслуживаемом ПК: установка из кэша, который главный ПК положил в C:\ProgramData\Syswell\cache\<id>.
function Install-FromCache([string]$id) {
    $d = Join-Path $env:ProgramData ('Syswell\cache\' + $id)
    if (-not (Test-Path -LiteralPath $d)) { return $false }
    $inst = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.exe', '.msi', '.msix', '.msixbundle', '.appx', '.appxbundle' } | Sort-Object Length -Descending)[0]
    if (-not $inst) { return $false }
    $y = ''; foreach ($f in @(Get-ChildItem -LiteralPath $d -File -Filter '*.yaml' -ErrorAction SilentlyContinue)) { $y += [System.IO.File]::ReadAllText($f.FullName) + "`n" }
    $type = ''; if ($y -match '(?m)^\s*(?:-\s*)?InstallerType:\s*(\w+)') { $type = $Matches[1].ToLowerInvariant() }
    $silent = ''; if ($y -match '(?m)^\s*Silent:\s*(.+?)\s*$') { $silent = $Matches[1].Trim('"', "'") }
    $ext = $inst.Extension.ToLowerInvariant()
    if ($ext -in '.msix', '.msixbundle', '.appx', '.appxbundle' -or $type -in 'msix', 'appx') {
        try { [void](Add-AppxProvisionedPackage -Online -PackagePath $inst.FullName -SkipLicense -ErrorAction Stop); Mark 'ok' ('Установлено из кэша главного ПК: ' + $id); return $true } catch { return $false }
    }
    $file = $inst.FullName; $argLine = ''
    if ($ext -eq '.msi' -or $type -in 'msi', 'wix') { $argLine = '/i "' + $inst.FullName + '" /qn /norestart'; $file = 'msiexec.exe'; if ($silent) { $argLine += ' ' + $silent } }
    elseif ($silent) { $argLine = $silent }
    elseif ($type -eq 'inno') { $argLine = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-' }
    elseif ($type -eq 'nullsoft') { $argLine = '/S' }
    elseif ($type -eq 'burn') { $argLine = '/quiet /norestart' }
    else { return $false }
    Emit ('> ' + $inst.Name + ' ' + $argLine + '  (из кэша главного ПК)')
    try {
        $p = Start-Process -FilePath $file -ArgumentList $argLine -WindowStyle Hidden -PassThru -ErrorAction Stop
        if (-not $p.WaitForExit(1800000)) { try { $p.Kill() } catch {}; return $false }
        if ($p.ExitCode -in 0, 3010, 1641) { Mark 'ok' ('Установлено из кэша главного ПК: ' + $id); return $true }
        Emit ('Установщик из кэша вернул код ' + $p.ExitCode + ', пробую через winget.')
    } catch {}
    return $false
}
function Invoke-RemoteApps([string]$opts) {
    $global:Worst = 0
    $wg = Get-WingetExe
    if (-not $wg) { Mark 'warn' 'winget не найден на этом ПК (нужен «Установщик приложений» из Microsoft Store). Программы не установлены.'; Finish-Diag '' 'Программы не установлены: нет winget.' ''; return }
    $common = @('--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity', '--silent')
    $f = Join-Path $env:ProgramData 'Syswell\apps.txt'
    $ids = @(); if (Test-Path -LiteralPath $f) { $ids = @(([System.IO.File]::ReadAllText($f)) -split '[\s,;]+' | Where-Object { $_ -match '^[\w\.\-\+]+$' }) }
    if ($opts -match 'w') {
        foreach ($id in $ids) {
            if ($Cancel.Stop) { break }
            if (Install-FromCache $id) { continue }
            Run-Exe $wg (@('install', '--id', $id, '-e', '--scope', 'machine') + $common) 'utf8'
            $c = $LASTEXITCODE
            if ($c -ne 0 -and $c -ne -1978335189) { Run-Exe $wg (@('install', '--id', $id, '-e') + $common) 'utf8'; $c = $LASTEXITCODE }
            if ($c -eq 0) { Mark 'ok' ('Установлено: ' + $id) } elseif ($c -eq -1978335189 -or $c -eq -1978335135) { Mark 'ok' ('Уже установлено: ' + $id) } else { Mark 'warn' ('Не удалось установить ' + $id + ' (код ' + $c + ')') }
        }
    }
    if ($opts -match 'u') {
        Emit 'Обновляю все установленные программы...'
        Run-Exe $wg (@('upgrade', '--all', '--include-unknown') + $common) 'utf8'
        if ($LASTEXITCODE -eq 0) { Mark 'ok' 'Программы обновлены.' } else { Mark 'warn' ('Обновление программ завершилось с кодом ' + $LASTEXITCODE) }
    }
    Remove-Item -LiteralPath (Join-Path $env:ProgramData 'Syswell\cache') -Recurse -Force -ErrorAction SilentlyContinue
    Finish-Diag 'Программы установлены и обновлены.' 'Программы: есть замечания.' 'Программы: есть ошибки.'
}
function Invoke-DiskHealth {
    $global:Worst = 0
    $issues = @()
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            $nm = [string]$d.FriendlyName
            $rc = $null; try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
            $det = @()
            if ($rc) {
                if ($null -ne $rc.Wear -and [int]$rc.Wear -gt 0) { $det += ('износ ' + $rc.Wear + '%') }
                if ($null -ne $rc.Temperature -and [int]$rc.Temperature -gt 0) { $det += ('температура ' + $rc.Temperature + ' °C') }
                if ($null -ne $rc.ReadErrorsUncorrected -and [int]$rc.ReadErrorsUncorrected -gt 0) { $det += ('неисправимых ошибок чтения ' + $rc.ReadErrorsUncorrected) }
                if ($null -ne $rc.PowerOnHours -and [int]$rc.PowerOnHours -gt 0) { $det += ('наработка ' + $rc.PowerOnHours + ' ч') }
            }
            $txt = $nm + $(if ($det.Count) { ' (' + ($det -join ', ') + ')' } else { '' })
            $bad = ([string]$d.HealthStatus -ne 'Healthy' -and [string]$d.HealthStatus -ne '0')
            $wear = $rc -and $null -ne $rc.Wear -and [int]$rc.Wear -ge 90
            $rerr = $rc -and $null -ne $rc.ReadErrorsUncorrected -and [int]$rc.ReadErrorsUncorrected -gt 0
            if ($bad) { Mark 'bad' ('Диск неисправен (' + $d.HealthStatus + '): ' + $txt); Chk 'bad' 'Диск может скоро выйти из строя' ($txt + '. Сохраните важные файлы и замените диск.'); $issues += ($nm + ': ' + $d.HealthStatus) }
            elseif ($wear -or $rerr) { Mark 'warn' ('Диск изношен: ' + $txt); Chk 'warn' 'Диск сильно изношен' ($txt + '. Стоит заранее подготовить замену.'); $issues += ($nm + ': износ') }
            else { Mark 'ok' ('Диск в порядке: ' + $txt) }
        }
    } catch { Mark 'info' ('Состояние дисков недоступно: ' + $_.Exception.Message) }
    if ($issues.Count -gt 0) { Emit-Data ('DISK|bad: ' + ($issues -join '; ')) } else { Emit-Data 'DISK|ok' }
    Finish-Diag 'Диски в порядке.' 'Есть изношенные диски.' 'Есть неисправные диски.'
}
function Get-MainMac {
    try { return [string](@(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' } | Sort-Object { $_.ifIndex })[0].MacAddress) } catch { return '' }
}
# --- Активация Windows и Office (через службу лицензирования Windows, без запуска ospp.vbs) ---
function Get-LicenseState {
    $win = 'неизвестно'; $off = 'не установлен'
    $names = @{ 0 = 'не активирован'; 1 = 'активирован'; 2 = 'пробный период'; 3 = 'пробный период'; 4 = 'не подлинный'; 5 = 'не активирован (уведомления)'; 6 = 'пробный период' }
    try {
        $all = @(Get-CimInstance -ClassName SoftwareLicensingProduct -Filter 'PartialProductKey IS NOT NULL' -ErrorAction Stop)
        $w = @($all | Where-Object { [string]$_.ApplicationID -eq '55c92734-d682-4d71-983e-d6ec3f16059f' } | Sort-Object { [int]($_.LicenseStatus -ne 1) })
        if ($w.Count -gt 0) {
            $win = $names[[int]$w[0].LicenseStatus]; if (-not $win) { $win = 'состояние ' + $w[0].LicenseStatus }
            if ([int]$w[0].LicenseStatus -eq 1 -and [string]$w[0].Description -match 'KMS') { $win = 'активирован (KMS)' }
        } else { $win = 'нет ключа' }
        $o = @($all | Where-Object { [string]$_.Name -like '*Office*' } | Sort-Object { [int]($_.LicenseStatus -ne 1) })
        if ($o.Count -gt 0) {
            $st = $names[[int]$o[0].LicenseStatus]; if (-not $st) { $st = 'состояние ' + $o[0].LicenseStatus }
            $off = ([string]$o[0].Name -replace ',.*$', '') + ': ' + $st
        } else {
            # Office 365 / 2019+ с входом в учётную запись Microsoft не оставляет ключа в службе лицензирования.
            $c2r = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
            if (Test-Path -LiteralPath $c2r) { $pr = [string](Get-ItemProperty -LiteralPath $c2r -ErrorAction SilentlyContinue).ProductReleaseIds; $off = 'Office (' + $pr + '): по учётной записи Microsoft' }
        }
    } catch {}
    return @{ Win = $win; Office = $off }
}
# --- Батарея ноутбука: сколько осталось от заводской ёмкости ---
function Get-BatteryHealth {
    $r = @{ Text = ''; Pct = -1 }
    try { if (@(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop).Count -eq 0) { return $r } } catch { return $r }
    $design = 0; $full = 0
    try {
        $design = [long](@(Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData -ErrorAction Stop)[0].DesignedCapacity)
        $full = [long](@(Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop)[0].FullChargedCapacity)
    } catch {}
    if ($design -le 0 -or $full -le 0) {
        # Запасной путь: отчёт powercfg в XML.
        try {
            $x = Join-Path $env:TEMP 'syswell-battery.xml'
            [void](& powercfg.exe /batteryreport /xml /output $x 2>&1)
            if (Test-Path -LiteralPath $x) {
                [xml]$b = [System.IO.File]::ReadAllText($x)
                $bt = @($b.BatteryReport.Batteries.Battery)[0]
                $design = [long]$bt.DesignCapacity; $full = [long]$bt.FullChargeCapacity
                Remove-Item -LiteralPath $x -Force -ErrorAction SilentlyContinue
            }
        } catch {}
    }
    if ($design -gt 0 -and $full -gt 0) {
        $p = [int][math]::Min(100, [math]::Round($full * 100 / $design))
        $r.Pct = $p
        if ($p -lt 50) { $r.Text = [string]$p + '%: пора менять батарею' } elseif ($p -lt 70) { $r.Text = [string]$p + '%: заметно изношена' } else { $r.Text = [string]$p + '%: в порядке' }
    } else { $r.Text = 'есть, ёмкость не удалось узнать' }
    return $r
}
function Invoke-Inventory([string]$path) {
    Emit 'Собираю сведения для инвентаризации...'
    $apps = @()
    foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
        try {
            foreach ($a in @(Get-ItemProperty -Path $k -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName })) {
                $apps += [ordered]@{ N = [string]$a.DisplayName; V = [string]$a.DisplayVersion; P = [string]$a.Publisher }
            }
        } catch {}
    }
    $apps = @($apps | Sort-Object { $_.N } -Unique)
    $disk = 'ok'
    try {
        $bd = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.HealthStatus -ne 'Healthy' })
        if ($bd.Count -gt 0) { $disk = 'bad: ' + (($bd | ForEach-Object { $_.FriendlyName + ' ' + $_.HealthStatus }) -join '; ') }
    } catch { $disk = '' }
    $lic = Get-LicenseState
    $bat = Get-BatteryHealth
    $o = [ordered]@{ hw = @(Get-HwPairs | ForEach-Object { [ordered]@{ K = $_.K; V = $_.V } }); mac = (Get-MainMac); disk = $disk; win = $lic.Win; office = $lic.Office; bat = $bat.Text; batPct = $bat.Pct; apps = $apps }
    [System.IO.File]::WriteAllText($path, ($o | ConvertTo-Json -Depth 5 -Compress), (New-Object System.Text.UTF8Encoding $false))
    Emit ('Инвентаризация: программ ' + $apps.Count + '.')
}

# --- Отмена всех изменений Syswell за сегодня (откат к первой точке восстановления Syswell за день) ---
function Invoke-UndoToday {
    $pts = @()
    try { $pts = @(Get-ComputerRestorePoint -ErrorAction Stop) } catch { Verdict 'bad' ('Точки восстановления недоступны: ' + $_.Exception.Message); return }
    $today = (Get-Date).Date
    $mine = @()
    foreach ($p in $pts) {
        $t = $null; try { $t = [Management.ManagementDateTimeConverter]::ToDateTime($p.CreationTime) } catch {}
        if ($t -and $t.Date -eq $today -and ([string]$p.Description -like 'Syswell*' -or [string]$p.Description -like 'WinHelper*')) { $mine += @{ P = $p; T = $t } }
    }
    if ($mine.Count -eq 0) { Verdict 'info' 'Сегодня Syswell ничего не менял в системе (нет точки восстановления Syswell за сегодня). Отменять нечего.'; return }
    $first = @($mine | Sort-Object { $_.T })[0]
    Emit ('Возвращаю систему к состоянию на ' + $first.T.ToString('HH:mm') + ' (точка «' + $first.P.Description + '», № ' + $first.P.SequenceNumber + ').')
    Emit 'Компьютер сейчас перезагрузится и восстановит настройки. Ваши документы и фото не затрагиваются.'
    try { Restore-Computer -RestorePoint ([int]$first.P.SequenceNumber) -Confirm:$false -ErrorAction Stop; Verdict 'ok' 'Восстановление запущено, компьютер перезагружается.' }
    catch { Verdict 'bad' ('Не удалось запустить восстановление: ' + $_.Exception.Message + '. Откройте «Восстановление системы» (rstrui) вручную.') }
}

# --- Удалённые команды: перезагрузка, выключение, сообщение на экран ---
$global:NetCmdSb = {
    param($ip, $user, $pass, $cmdText)
    $share = '\\' + $ip + '\C$'
    if ($user) { $o = & net.exe use $share $pass ('/user:' + $user) 2>&1 } else { $o = & net.exe use $share 2>&1 }
    if (-not (Test-Path -LiteralPath ($share + '\Windows'))) { return ('ERR|Нет доступа к ПК: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    try {
        [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Syswell') -ErrorAction Stop)
        [System.IO.File]::WriteAllText($share + '\ProgramData\Syswell\cmd.cmd', ('@chcp 65001 >nul' + "`r`n" + $cmdText + "`r`n"), (New-Object System.Text.UTF8Encoding $false))
    } catch { return ('ERR|' + $_.Exception.Message) }
    $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
    $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Syswell cmd', '/tr', 'C:\ProgramData\Syswell\cmd.cmd', '/rl', 'highest', '/f')
    $o = & schtasks.exe @ca 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $ra = @('/run', '/s', $ip, '/tn', 'Syswell cmd'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
    $o = & schtasks.exe @ra 2>&1
    $rc = $LASTEXITCODE
    Start-Sleep -Seconds 3
    $da = @('/delete', '/s', $ip, '/tn', 'Syswell cmd', '/f'); if ($user) { $da += @('/u', $user, '/p', $pass) }
    [void](& schtasks.exe @da 2>&1)
    [void](& net.exe use $share /delete /y 2>&1)
    if ($rc -ne 0) { return ('ERR|' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    return 'OK'
}
function Invoke-NetCommand([string]$cfgJson, [string]$kind, [string]$text) {
    $cfg = $cfgJson | ConvertFrom-Json
    $me = @(Get-MyIps)
    $ips = @(@($cfg.only) | Where-Object { $_ })
    if ($ips.Count -eq 0) { $ips = @(Get-NetTargets $cfg | ForEach-Object { ($_ -split '\|')[0] }) }
    $ips = @($ips | Where-Object { $me -notcontains $_ })
    $clean = ($text -replace '[\r\n"&|<>^%]', ' ').Trim()
    switch ($kind) {
        'reboot' { $cmd = 'shutdown /r /t 60 /c "Syswell: компьютер перезагрузится через 1 минуту. Сохраните работу."'; $what = 'Перезагрузка через 1 мин' }
        'off'    { $cmd = 'shutdown /s /t 60 /c "Syswell: компьютер выключится через 1 минуту. Сохраните работу."'; $what = 'Выключение через 1 мин' }
        'cancel' { $cmd = 'shutdown /a'; $what = 'Перезагрузка/выключение отменены' }
        'pxe'    { $cmd = $text; $what = 'Перезагрузка в сетевую загрузку' }
        default  { $cmd = 'msg * /time:600 "' + $clean + '"'; $what = 'Сообщение показано' }
    }
    if ($ips.Count -eq 0) { Verdict 'warn' 'Нет компьютеров для команды.'; return }
    Emit ('Команда для ' + $ips.Count + ' ПК: ' + $what)
    $pool = [runspacefactory]::CreateRunspacePool(1, 24); $pool.Open()
    $jobs = @{}; $q = New-Object System.Collections.Queue; foreach ($ip in $ips) { $q.Enqueue($ip) }
    $ok = 0
    while ($q.Count -gt 0 -or $jobs.Count -gt 0) {
        if ($Cancel.Stop) { break }
        while ($jobs.Count -lt 24 -and $q.Count -gt 0) { $ip = $q.Dequeue(); $jobs[$ip] = Start-PoolJob $pool $global:NetCmdSb @($ip, [string]$cfg.user, [string]$cfg.pass, $cmd) }
        foreach ($ip in @($jobs.Keys)) {
            if ($jobs[$ip].H.IsCompleted) {
                $r = Get-PoolResult $jobs[$ip]; $jobs.Remove($ip)
                if ($r -eq 'OK') { $ok++; Emit-Data ('NET|' + $ip + '|' + $what + '||') } else { Emit-Data ('NET|' + $ip + '|' + ($r -replace '^ERR\|', 'Ошибка: ') + '||') }
            }
        }
        Start-Sleep -Milliseconds 400
    }
    try { $pool.Close(); $pool.Dispose() } catch {}
    if ($ok -eq $ips.Count) { Verdict 'ok' ($what + ': ' + $ok + ' ПК.') } else { Verdict 'warn' ($what + ': ' + $ok + ' из ' + $ips.Count + ' ПК. Причины видны в таблице.') }
}

# --- История обслуживания (хранится на главном ПК) ---
function Update-NetHistory($results, [string]$path) {
    $hist = @{}
    try { if ($path -and (Test-Path -LiteralPath $path)) { $o = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $hist[$p.Name] = @($p.Value) } } } catch {}
    $prev = @{}
    foreach ($x in $results) {
        if ($x.State -ne 'готово') { continue }
        $key = $x.Ip; if ($x.Name) { $key = $x.Name.ToUpper() }
        $list = @(); if ($hist.ContainsKey($key)) { $list = @($hist[$key]) }
        if ($list.Count -gt 0) { $prev[$x.Ip] = $list[$list.Count - 1] }
        $list += [ordered]@{ d = (Get-Date).ToString('yyyy-MM-dd HH:mm'); s = [string]$x.Score; ip = $x.Ip; g = $x.Group; disk = [string]$x.Disk }
        if ($list.Count -gt 30) { $list = @($list[($list.Count - 30)..($list.Count - 1)]) }
        $hist[$key] = $list
    }
    if ($path) {
        try {
            [void](New-Item -ItemType Directory -Force -Path (Split-Path $path))
            $o = [ordered]@{}; foreach ($k in ($hist.Keys | Sort-Object)) { $o[$k] = @($hist[$k]) }
            [System.IO.File]::WriteAllText($path, ($o | ConvertTo-Json -Depth 5 -Compress), (New-Object System.Text.UTF8Encoding $false))
        } catch {}
    }
    return $prev
}

# --- На обслуживаемом ПК: ученический режим и принтер кабинета ---
function Get-SwExtra {
    try { $f = Join-Path $env:ProgramData 'Syswell\extra.json'; if (Test-Path -LiteralPath $f) { return ([System.IO.File]::ReadAllText($f) | ConvertFrom-Json) } } catch {}
    return $null
}
function Invoke-StudentClean {
    $global:Worst = 0
    $x = Get-SwExtra
    $pats = @(); if ($x -and $x.students) { $pats = @(([string]$x.students) -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    if ($pats.Count -eq 0) { Mark 'info' 'Ученические учётные записи не указаны: очистка пропущена.'; Finish-Diag 'Очистка пропущена.' '' ''; return }
    $arch = Join-Path $env:ProgramData ('Syswell\cleaned\' + (Get-Date -Format 'yyyy-MM-dd_HH-mm'))
    $n = 0
    foreach ($pr in @(Get-CimInstance Win32_UserProfile -ErrorAction SilentlyContinue | Where-Object { -not $_.Special -and $_.LocalPath -like '*\Users\*' })) {
        $u = Split-Path $pr.LocalPath -Leaf
        $hit = $false; foreach ($p in $pats) { if ($u -like $p) { $hit = $true } }
        if (-not $hit) { continue }
        foreach ($sub in 'Desktop', 'Downloads', 'Рабочий стол') {
            $src = Join-Path $pr.LocalPath $sub
            if (-not (Test-Path -LiteralPath $src)) { continue }
            $items = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' -and -not ($sub -ne 'Downloads' -and $_.Extension -in '.lnk', '.url') })
            if ($items.Count -eq 0) { continue }
            $dst = Join-Path $arch ($u + '\' + $sub)
            [void](New-Item -ItemType Directory -Force -Path $dst)
            foreach ($it in $items) { try { Move-Item -LiteralPath $it.FullName -Destination $dst -Force -ErrorAction Stop; $n++ } catch {} }
        }
        try { Remove-Item -LiteralPath (Join-Path $pr.LocalPath 'AppData\Roaming\Microsoft\Windows\Themes\TranscodedWallpaper') -Force -ErrorAction SilentlyContinue } catch {}
        Mark 'ok' ('Очищены рабочий стол и загрузки: ' + $u)
    }
    # Старые архивы (старше 14 дней) удаляются.
    try { Get-ChildItem -LiteralPath (Join-Path $env:ProgramData 'Syswell\cleaned') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -lt (Get-Date).AddDays(-14) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    if ($n -gt 0) { Mark 'ok' ('Убрано файлов и папок: ' + $n + '. Они сохранены на 14 дней в ' + $arch) }
    Finish-Diag 'Ученические ПК очищены.' 'Очистка: есть замечания.' 'Очистка: есть ошибки.'
}
function Invoke-RoomPrinter {
    $global:Worst = 0
    $x = Get-SwExtra
    $pv = ''; if ($x -and $x.printer) { $pv = ([string]$x.printer).Trim() }
    if (-not $pv) { Mark 'info' 'Для кабинета этого ПК принтер не задан.'; Finish-Diag 'Принтер кабинета не задан.' '' ''; return }
    try {
        if ($pv.StartsWith('\\')) {
            Emit ('Подключаю общий принтер для всех пользователей: ' + $pv)
            Run-Exe 'rundll32.exe' @('printui.dll,PrintUIEntry', '/ga', ('/n' + $pv)) 'oem'
            Restart-Service -Name Spooler -Force -ErrorAction SilentlyContinue
            Mark 'ok' ('Принтер ' + $pv + ' подключён для всех пользователей (появится после входа в Windows).')
        } else {
            $parts = $pv -split ';'; $ip = $parts[0].Trim(); $drv = 'Microsoft PCL6 Class Driver'; if ($parts.Count -gt 1 -and $parts[1].Trim()) { $drv = $parts[1].Trim() }
            $name = 'Принтер кабинета (' + $ip + ')'
            if (Get-Printer -Name $name -ErrorAction SilentlyContinue) { Mark 'ok' ('Принтер уже установлен: ' + $name) }
            else {
                $port = 'IP_' + $ip
                if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $port -PrinterHostAddress $ip -ErrorAction Stop }
                if (-not (Get-PrinterDriver -Name $drv -ErrorAction SilentlyContinue)) { try { Add-PrinterDriver -Name $drv -ErrorAction Stop } catch { Mark 'warn' ('Драйвер «' + $drv + '» не найден, пробую универсальный.'); $drv = 'Microsoft PCL6 Class Driver'; Add-PrinterDriver -Name $drv -ErrorAction SilentlyContinue } }
                Add-Printer -Name $name -DriverName $drv -PortName $port -ErrorAction Stop
                Mark 'ok' ('Установлен ' + $name + ', драйвер: ' + $drv)
            }
        }
    } catch { Mark 'warn' ('Не удалось установить принтер кабинета: ' + $_.Exception.Message) }
    Finish-Diag 'Принтер кабинета установлен.' 'Принтер кабинета: есть замечания.' 'Принтер кабинета не установлен.'
}

# --- Проверка интернета: скорость, задержка, Wi-Fi, простой вывод ---
function Invoke-SpeedTest {
    $global:Worst = 0
    $wifi = $null
    try {
        $o = (& netsh.exe wlan show interfaces 2>&1 | Out-String)
        if ($o -match '(?m)^\s*(Signal|Сигнал)\s*:\s*(\d+)%') {
            $sig = [int]$Matches[2]; $wifi = $sig
            $ssid = ''; if ($o -match '(?m)^\s*SSID\s*:\s*(.+)$') { $ssid = $Matches[1].Trim() }
            $rate = ''; if ($o -match '(?m)^\s*(Receive rate \(Mbps\)|Скорость приема \(Мбит/с\)|Скорость приёма \(Мбит/с\))\s*:\s*([\d\.,]+)') { $rate = $Matches[2] }
            $t = 'Wi-Fi «' + $ssid + '»: сигнал ' + $sig + '%' + $(if ($rate) { ', скорость связи с роутером ' + $rate + ' Мбит/с' } else { '' })
            if ($sig -ge 60) { Mark 'ok' $t } elseif ($sig -ge 35) { Mark 'warn' ($t + '. Сигнал слабый: сядьте ближе к роутеру.') } else { Mark 'bad' ($t + '. Сигнал очень слабый: в этом причина медленного интернета.') }
        } else { Mark 'info' 'Подключение по кабелю (или Wi-Fi выключен).' }
    } catch {}
    $gw = ''; try { $gw = [string](@(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric)[0].NextHop) } catch {}
    $pg = New-Object System.Net.NetworkInformation.Ping
    $lat = { param($h) $v = @(); for ($i = 0; $i -lt 4; $i++) { try { $r = $pg.Send($h, 1500); if ($r.Status -eq 'Success') { $v += $r.RoundtripTime } } catch {} }; $v }
    $gwOk = $true
    if ($gw) {
        $v = @(& $lat $gw)
        if ($v.Count -eq 0) { $gwOk = $false; Mark 'bad' ('Роутер (' + $gw + ') не отвечает. Проблема в кабеле, Wi-Fi или самом роутере: перезагрузите роутер.') }
        else { $avg = [int](($v | Measure-Object -Average).Average); if ($avg -le 15) { Mark 'ok' ('Связь с роутером хорошая: ' + $avg + ' мс') } else { Mark 'warn' ('Связь с роутером медленная: ' + $avg + ' мс (норма до 15 мс). Скорее всего, мешает слабый Wi-Fi.') } }
    } else { Mark 'bad' 'Нет подключения к сети (не найден роутер).' }
    $v = @(& $lat '1.1.1.1')
    $netAvg = -1
    if ($v.Count -eq 0) { Mark 'bad' 'Интернет не отвечает (1.1.1.1). Если роутер отвечает, проблема у провайдера или в настройках роутера.' }
    else { $netAvg = [int](($v | Measure-Object -Average).Average); if ($netAvg -le 60) { Mark 'ok' ('Задержка до интернета: ' + $netAvg + ' мс') } else { Mark 'warn' ('Задержка до интернета большая: ' + $netAvg + ' мс. Видео и игры могут подтормаживать.') } }
    $mbps = -1
    if ($v.Count -gt 0) {
        Emit 'Измеряю скорость скачивания (около 10 секунд)...'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $urls = @('https://speed.cloudflare.com/__down?bytes=100000000', 'https://proof.ovh.net/files/100Mb.dat', 'http://speedtest.tele2.net/100MB.zip')
        $lastErr = ''
        foreach ($u in $urls) {
            $resp = $null; $st = $null
            try {
                $req = [System.Net.HttpWebRequest]::Create($u); $req.Timeout = 15000; $req.ReadWriteTimeout = 15000
                $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Syswell'
                $resp = $req.GetResponse(); $st = $resp.GetResponseStream()
                $buf = New-Object byte[] 65536; $tot = 0; $lastPct = -1; $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while ($sw.Elapsed.TotalSeconds -lt 10) {
                    $n = $st.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; $tot += $n
                    $pct = [int][math]::Min(100, $sw.Elapsed.TotalSeconds * 10)
                    if ($pct -ge $lastPct + 10) { $lastPct = $pct; Emit ('Скорость: ' + $pct + '% (0-100%)') }
                }
                $sec = $sw.Elapsed.TotalSeconds
                if ($sec -gt 0.5 -and $tot -gt 0) { $mbps = [math]::Round($tot * 8 / $sec / 1e6, 1); Emit 'Скорость: 100%'; break }
            } catch { $lastErr = $_.Exception.Message }
            finally { if ($st) { $st.Close() }; if ($resp) { $resp.Close() } }
        }
        if ($mbps -lt 0) { Mark 'warn' ('Скорость измерить не удалось (все серверы недоступны): ' + $lastErr) }
        if ($mbps -ge 0) {
            if ($mbps -ge 25) { Mark 'ok' ('Скорость скачивания: ' + $mbps + ' Мбит/с. Хватит для видео в хорошем качестве и уроков онлайн.') }
            elseif ($mbps -ge 5) { Mark 'warn' ('Скорость скачивания: ' + $mbps + ' Мбит/с. Для видео в HD может не хватать.') }
            else { Mark 'bad' ('Скорость скачивания: ' + $mbps + ' Мбит/с. Это очень медленно.') }
        }
    }
    # Вывод простыми словами: где проблема.
    if (-not $gw -or -not $gwOk) { Verdict 'bad' 'Проблема между компьютером и роутером: проверьте кабель или Wi-Fi, перезагрузите роутер.' }
    elseif ($netAvg -lt 0) { Verdict 'bad' 'Роутер работает, но интернета за ним нет: перезагрузите роутер, если не поможет - звоните провайдеру.' }
    elseif ($null -ne $wifi -and $wifi -lt 35) { Verdict 'warn' ('Интернет есть, но Wi-Fi очень слабый (' + $wifi + '%). Подойдите ближе к роутеру или подключите кабель.') }
    elseif ($mbps -ge 0 -and $mbps -lt 5) { Verdict 'warn' ('Интернет медленный (' + $mbps + ' Мбит/с). Если Wi-Fi хороший, причина у провайдера: проверьте тариф.') }
    elseif ($mbps -ge 0) { Verdict 'ok' ('Интернет в порядке: ' + $mbps + ' Мбит/с, задержка ' + $netAvg + ' мс.') }
    else { Finish-Diag 'Интернет в порядке.' 'Интернет работает, есть замечания.' 'Есть проблемы с интернетом.' }
}

# --- Резервная копия личных файлов ---
function Invoke-UserBackup([string]$dest) {
    $global:Worst = 0
    if (-not $dest -or -not (Test-Path -LiteralPath $dest)) { Verdict 'bad' 'Папка для копии не найдена. Вставьте флешку или выберите другую папку.'; return }
    $root = Join-Path $dest ('Syswell_копия_' + $env:COMPUTERNAME + '_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm'))
    [void](New-Item -ItemType Directory -Force -Path $root)
    $sets = @(
        @('Рабочий стол', [Environment]::GetFolderPath('Desktop')), @('Документы', [Environment]::GetFolderPath('MyDocuments')),
        @('Изображения', [Environment]::GetFolderPath('MyPictures')), @('Видео', [Environment]::GetFolderPath('MyVideos')),
        @('Музыка', [Environment]::GetFolderPath('MyMusic')), @('Загрузки', (Join-Path $env:USERPROFILE 'Downloads')))
    $tot = 0
    $n = @($sets | Where-Object { $_[1] -and (Test-Path -LiteralPath $_[1]) }).Count; $i = 0
    foreach ($s in $sets) {
        if ($Cancel.Stop) { break }
        if (-not $s[1] -or -not (Test-Path -LiteralPath $s[1])) { continue }
        Emit ('Прогресс: ' + [int](100 * $i / [Math]::Max(1, $n)) + '% (0-100%) - ' + $s[0]); $i++
        Emit ('Копирую: ' + $s[0] + '...')
        Run-Exe 'robocopy.exe' @($s[1], (Join-Path $root $s[0]), '/E', '/R:1', '/W:1', '/XJ', '/NP', '/NFL', '/NDL', '/MT:8') 'oem'
        $c = $LASTEXITCODE
        if ($c -lt 8) { Mark 'ok' ('Скопировано: ' + $s[0]) } else { Mark 'warn' ('Скопировано не всё: ' + $s[0] + ' (часть файлов занята или нет места)') }
    }
    Emit 'Прогресс: 100% (0-100%)'
    try { $tot = (Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } catch {}
    Emit-Data ('BACKUP|' + $root)
    Finish-Diag ('Копия готова: ' + (Format-Size $tot) + ' в папке ' + $root) ('Копия сделана, но не все файлы скопированы. Папка: ' + $root) 'Копия не удалась.'
}

# --- Проверка новой версии по version.json (ставит её Syswell.exe при запуске, см. exe/SyswellUpdate.cs) ---
function Invoke-SelfUpdate([string]$url, [string]$current, [string]$exePath) {
    Emit 'Прогресс: 10% (0-100%) - проверка обновлений'
    if ($url -notmatch '^https://') { Emit 'Проверка обновлений: нужен https-адрес'; Emit 'Прогресс: 100% (0-100%)'; return }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $j = Invoke-RestMethod -Uri $url -TimeoutSec 20 -UseBasicParsing
        if ($j -is [string]) { $j = $j.TrimStart([char]0xFEFF) | ConvertFrom-Json }
    } catch { Emit ('Проверка обновлений: ' + $_.Exception.Message); Emit 'Прогресс: 100% (0-100%)'; return }
    Emit 'Прогресс: 60% (0-100%) - сравнение версий'
    $nv = [string]$j.version
    $cmp = { param($v) $n = @(([string]$v -replace '[^\d\.]', '').Split('.') | Where-Object { $_ } | ForEach-Object { [int]$_ }); while ($n.Count -lt 4) { $n += 0 }; '{0:D5}{1:D5}{2:D5}{3:D5}' -f $n[0], $n[1], $n[2], $n[3] }
    if (-not $nv -or (& $cmp $nv) -le (& $cmp $current)) { Emit ('Установлена последняя версия Syswell (' + $current + ').'); Emit 'Прогресс: 100% (0-100%)'; return }
    Emit ('Доступна новая версия Syswell ' + $nv + '.')
    # Скачивает и ставит обновление сам Syswell.exe при запуске, после проверки подписи version.json
    # (exe/SyswellUpdate.cs). Здесь только сообщение, без скачивания неподписанного файла.
    Emit-Data ('UPDATE|' + $nv + '|' + $(if ([string]$j.url -match '^https://') { [string]$j.url } else { '' }) + '|' + ([string]$j.notes -replace '\|', '/'))
    Emit 'Новая версия установится сама при следующем запуске Syswell.'
    Emit 'Прогресс: 100% (0-100%)'
}

# --- ЭЦП, NCALayer и eGov (Казахстан) ---
$global:NcaCerts = @(
    @{ Name = 'Корневой НУЦ РК (RSA 2020)'; Url = 'https://pki.gov.kz/cert/root_rsa_2020.cer'; Store = 'Root' },
    @{ Name = 'Корневой НУЦ РК (ГОСТ 2022)'; Url = 'https://pki.gov.kz/cert/root_gost_2022.cer'; Store = 'Root' },
    @{ Name = 'НУЦ РК (RSA 2022)'; Url = 'https://pki.gov.kz/cert/nca_rsa_2022.cer'; Store = 'CA' },
    @{ Name = 'НУЦ РК (ГОСТ 2022)'; Url = 'https://pki.gov.kz/cert/nca_gost_2022.cer'; Store = 'CA' }
)
$global:NcaSubject = '(?i)ҰЛТТЫҚ КУӘЛАНДЫРУШЫ|НАЦИОНАЛЬНЫЙ УДОСТОВЕРЯЮЩИЙ|NATIONAL CERTIFICATION AUTHORITY|KISC|\bNCA\b'
function Find-NcaLayer {
    $paths = @()
    foreach ($u in @(Get-ChildItem -LiteralPath (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction SilentlyContinue)) {
        foreach ($n in 'NCALayer.exe', 'ncalayer.exe') { $p = Join-Path $u.FullName ('AppData\Roaming\NCALayer\' + $n); if (Test-Path -LiteralPath $p) { $paths += $p; break } }
    }
    foreach ($b in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) { if ($b) { $p = Join-Path $b 'NCALayer\NCALayer.exe'; if (Test-Path -LiteralPath $p) { $paths += $p } } }
    return @($paths | Select-Object -Unique)
}
function Get-NcaProcs { return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)ncalayer' -or ([string]$_.CommandLine -match '(?i)ncalayer') }) }
function Test-NcaPort { try { return [bool](Get-NetTCPConnection -LocalPort 13579 -State Listen -ErrorAction Stop) } catch { return $false } }
function Get-NcaInstalledCerts {
    $found = @()
    foreach ($st in 'Cert:\LocalMachine\Root', 'Cert:\LocalMachine\CA', 'Cert:\CurrentUser\Root', 'Cert:\CurrentUser\CA') {
        $found += @(Get-ChildItem -Path $st -ErrorAction SilentlyContinue | Where-Object { $_.Subject -match $global:NcaSubject })
    }
    return $found
}
function Test-Https([string]$url) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $r = Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 12 -MaximumRedirection 3 -ErrorAction Stop
        return @{ Ok = $true; Date = [string]$r.Headers['Date'] }
    } catch {
        $resp = $null; try { $resp = $_.Exception.Response } catch {}
        if ($resp) { return @{ Ok = $true; Date = [string]$resp.Headers['Date'] } }
        return @{ Ok = $false; Err = $_.Exception.Message }
    }
}
function Invoke-EdsCheck {
    $bad = 0
    Emit '--- NCALayer ---'
    $exe = @(Find-NcaLayer)
    if ($exe.Count) { Emit ('[OK] NCALayer установлен: ' + ($exe -join '; ')) } else { Emit '[!] NCALayer не найден. Без него не работает подпись на egov.kz, cabinet.salyk.kz, госзакупках.'; $bad++ }
    if (@(Get-NcaProcs).Count) { Emit '[OK] NCALayer запущен.' } elseif ($exe.Count) { Emit '[!] NCALayer установлен, но не запущен.'; $bad++ }
    if (Test-NcaPort) { Emit '[OK] NCALayer принимает запросы браузера (порт 13579).' } elseif ($exe.Count) { Emit '[!] Порт 13579 не слушается: сайты не увидят NCALayer.'; $bad++ }
    Emit '--- Сертификаты НУЦ РК ---'
    $c = @(Get-NcaInstalledCerts)
    $now = Get-Date
    if ($c.Count) {
        foreach ($x in $c) { $st = 'действует'; if ($x.NotAfter -lt $now) { $st = 'ИСТЁК'; $bad++ }; Emit ('[' + $(if ($x.NotAfter -lt $now) { '!' } else { 'OK' }) + '] ' + ($x.Subject -replace ',.*$', '') + ' - ' + $st + ' до ' + $x.NotAfter.ToString('dd.MM.yyyy')) }
        if (-not ($c | Where-Object { $_.PSParentPath -match 'Root' })) { Emit '[!] Нет корневого сертификата НУЦ РК в доверенных.'; $bad++ }
    } else { Emit '[!] Сертификаты НУЦ РК не установлены в Windows.'; $bad++ }
    Emit '--- Сайты и время ---'
    $date = ''
    foreach ($u in 'https://egov.kz', 'https://pki.gov.kz', 'https://idp.egov.kz') {
        $r = Test-Https $u
        if ($r.Ok) { Emit ('[OK] ' + $u + ' открывается.'); if (-not $date -and $r.Date) { $date = $r.Date } } else { Emit ('[!] ' + $u + ' не открывается: ' + $r.Err); $bad++ }
    }
    if ($date) {
        try {
            $diff = [math]::Abs(((Get-Date).ToUniversalTime() - ([datetime]::Parse($date)).ToUniversalTime()).TotalMinutes)
            if ($diff -gt 3) { Emit ('[!] Часы компьютера отстают или спешат на ' + [math]::Round($diff) + ' мин. Из-за этого ЭЦП и сайты выдают ошибку сертификата.'); $bad++ } else { Emit '[OK] Время на компьютере точное.' }
        } catch {}
    }
    Emit '--- Ключи ЭЦП на этом ПК ---'
    $keys = @()
    $roots = @()
    foreach ($u in @(Get-ChildItem -LiteralPath (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction SilentlyContinue)) { foreach ($f in 'Desktop', 'Documents', 'Downloads') { $roots += (Join-Path $u.FullName $f) } }
    foreach ($d in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction SilentlyContinue)) { $roots += ($d.DeviceID + '\') }
    foreach ($r in $roots) { if (Test-Path -LiteralPath $r) { $keys += @(Get-ChildItem -LiteralPath $r -Filter '*.p12' -Recurse -Depth 3 -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)^(AUTH|RSA|GOST)' }) } }
    if ($keys.Count) {
        foreach ($k in $keys | Select-Object -First 20) { Emit ('  ' + $k.FullName + '  (выпущен/изменён ' + $k.LastWriteTime.ToString('dd.MM.yyyy') + ')') }
        $old = @($keys | Where-Object { $_.LastWriteTime -lt $now.AddMonths(-11) })
        if ($old.Count) { Emit ('[!] ' + $old.Count + ' ключ(ей) старше 11 месяцев: ЭЦП НУЦ действует 1 год, проверьте срок и при необходимости перевыпустите на pki.gov.kz.') }
    } else { Emit '  Файлы ключей (AUTH_RSA...p12) на рабочем столе, в документах, загрузках и флешках не найдены. Это нормально, если ключ на токене (Казтокен) или в другой папке.' }
    if ($bad -eq 0) { Verdict 'ok' 'ЭЦП: всё в порядке. NCALayer работает, сертификаты НУЦ установлены, сайты открываются.' } else { Verdict 'warn' ('ЭЦП: найдено проблем: ' + $bad + '. Нажмите «Починить ЭЦП» - Syswell исправит всё, что можно исправить автоматически.') }
}
function Invoke-EdsFix {
    Emit '1. Сверяю часы с интернетом...'
    try {
        Set-Service -Name w32time -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service -Name w32time -ErrorAction SilentlyContinue
        [void](& w32tm.exe /config '/manualpeerlist:time.windows.com,0x9 pool.ntp.org,0x9' /syncfromflags:manual /update 2>&1)
        $o = & w32tm.exe /resync /force 2>&1
        Emit ('   ' + (($o | Out-String) -replace '\s+', ' ').Trim())
    } catch { Emit ('   не удалось: ' + $_.Exception.Message) }
    Emit '2. Устанавливаю сертификаты НУЦ РК (с pki.gov.kz)...'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $tmp = Join-Path $env:TEMP 'SyswellNca'; [void](New-Item -ItemType Directory -Force -Path $tmp)
    $okc = 0
    foreach ($c in $global:NcaCerts) {
        $f = Join-Path $tmp ([IO.Path]::GetFileName($c.Url))
        try {
            Invoke-WebRequest -Uri $c.Url -OutFile $f -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
            $x = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($f)
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($c.Store, 'LocalMachine')
            $store.Open('ReadWrite'); $store.Add($x); $store.Close()
            Emit ('   [OK] ' + $c.Name + ' (до ' + $x.NotAfter.ToString('dd.MM.yyyy') + ')'); $okc++
        } catch { Emit ('   [!] ' + $c.Name + ': ' + $_.Exception.Message) }
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Emit '3. Перезапускаю NCALayer...'
    $exe = @(Find-NcaLayer)
    foreach ($p in @(Get-NcaProcs)) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {} }
    Start-Sleep -Seconds 2
    if ($exe.Count) {
        # Запускаем от имени вошедшего пользователя (задание «при входе» не нужно: просто стартуем в его сеансе через explorer).
        $mine = @($exe | Where-Object { $_ -like ($env:USERPROFILE + '*') }); $run = $exe[0]; if ($mine.Count) { $run = $mine[0] }
        try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $run + '"'); Emit ('   Запущен: ' + $run) } catch { Emit ('   не удалось запустить: ' + $_.Exception.Message) }
        $ok = $false; for ($i = 0; $i -lt 20 -and -not $ok; $i++) { Start-Sleep -Seconds 2; $ok = Test-NcaPort }
        if ($ok) { Emit '   [OK] NCALayer отвечает на порту 13579.' } else { Emit '   [!] NCALayer не ответил за 40 секунд. Если появилось окно NCALayer с ошибкой, переустановите его с ncl.pki.gov.kz.' }
    } else { Emit '   NCALayer не установлен. Откройте ncl.pki.gov.kz, скачайте NCALayer для Windows и установите (кнопка «Скачать NCALayer» в этом окне).' }
    Emit '4. Очищаю кэш сертификатов Windows и DNS...'
    [void](& certutil.exe -urlcache * delete 2>&1)
    [void](& ipconfig.exe /flushdns 2>&1)
    Emit '   готово.'
    Emit ''
    Emit 'Если браузер был открыт, закройте его полностью и откройте снова.'
    if ($okc -eq $global:NcaCerts.Count -and $exe.Count) { Verdict 'ok' 'ЭЦП починена: время сверено, сертификаты НУЦ РК установлены, NCALayer перезапущен. Перезапустите браузер.' }
    elseif (-not $exe.Count) { Verdict 'warn' 'Сертификаты и время исправлены, но NCALayer не установлен: скачайте его с ncl.pki.gov.kz.' }
    else { Verdict 'warn' 'Часть исправлений не удалась (подробности в журнале). Чаще всего причина - нет доступа к pki.gov.kz.' }
}
# Набор для школ РК: программы через winget и ярлыки на сайты для всех пользователей.
$global:SchoolLinks = [ordered]@{
    'Kundelik' = 'https://kundelik.kz'; 'eGov' = 'https://egov.kz'; 'Bilimland' = 'https://bilimland.kz'
    'OnlineMektep' = 'https://onlinemektep.org'; 'NCALayer (скачать)' = 'https://ncl.pki.gov.kz'; 'e-Otinish' = 'https://eotinish.kz'
}
function Invoke-SchoolKit([string]$apps) {
    $pub = [Environment]::GetFolderPath('CommonDesktopDirectory')
    Emit 'Ярлыки на рабочем столе всех пользователей:'
    foreach ($k in $global:SchoolLinks.Keys) {
        try { [IO.File]::WriteAllText((Join-Path $pub ($k + '.url')), ('[InternetShortcut]' + "`r`n" + 'URL=' + $global:SchoolLinks[$k] + "`r`n"), [Text.Encoding]::ASCII); Emit ('  [OK] ' + $k) } catch { Emit ('  [!] ' + $k + ': ' + $_.Exception.Message) }
    }
    $ids = @($apps -split '[\s,;]+' | Where-Object { $_ })
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) { Verdict 'warn' 'Ярлыки созданы, но программы не установлены: на ПК нет winget (Установщик приложений из Microsoft Store).'; return }
    $fail = @()
    foreach ($id in $ids) {
        if ($Cancel.Stop) { break }
        Emit ('Устанавливаю ' + $id + '...')
        $o = & winget.exe install --id $id -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        $rc = $LASTEXITCODE
        if ($rc -eq 0 -or ($o | Out-String) -match '(?i)already installed|уже установлен|No newer|No available upgrade') { Emit '  готово.' } else { Emit ('  не удалось (код ' + $rc + ')'); $fail += $id }
    }
    if ($fail.Count) { Verdict 'warn' ('Набор для школы установлен, кроме: ' + ($fail -join ', ') + '.') } else { Verdict 'ok' ('Набор для школы готов: ' + $ids.Count + ' программ и ярлыки Kundelik, eGov, Bilimland, OnlineMektep на рабочем столе.') }
}

# --- Сетевая загрузка Syswell Recovery (PXE): подготовка файлов на главном ПК ---
function New-PxeBcd([string]$store, [string]$loader) {
    if (Test-Path -LiteralPath $store) { Remove-Item -LiteralPath $store -Force }
    $b = 'bcdedit.exe'
    $run = { param($a) $o = & $b @a 2>&1; if ($LASTEXITCODE -ne 0) { throw ('bcdedit ' + ($a -join ' ') + ': ' + (($o | Out-String).Trim())) }; return ($o | Out-String) }
    [void](& $run @('/createstore', $store))
    [void](& $run @('/store', $store, '/create', '{ramdiskoptions}', '/d', 'Syswell Recovery'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisksdidevice', 'boot'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisksdipath', '\Boot\boot.sdi'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisktftpblocksize', '1456'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisktftpwindowsize', '16'))
    $o = & $run @('/store', $store, '/create', '/d', 'Syswell Recovery', '/application', 'osloader')
    $g = [regex]::Match($o, '\{[0-9a-fA-F\-]{36}\}').Value
    if (-not $g) { throw ('bcdedit не вернул идентификатор: ' + $o) }
    foreach ($kv in @(@('device', 'ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}'), @('osdevice', 'ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}'),
            @('path', ('\windows\system32\boot\' + $loader)), @('systemroot', '\windows'), @('detecthal', 'yes'), @('winpe', 'yes'))) {
        [void](& $run @('/store', $store, '/set', $g, $kv[0], $kv[1]))
    }
    [void](& $run @('/store', $store, '/create', '{bootmgr}', '/d', 'Syswell'))
    [void](& $run @('/store', $store, '/set', '{bootmgr}', 'timeout', '1'))
    [void](& $run @('/store', $store, '/displayorder', $g))
    [void](& $run @('/store', $store, '/default', $g))
}
function Invoke-PxePrepare([string]$cfgJson) {
    $c = $cfgJson | ConvertFrom-Json
    $root = [string]$c.root; $dep = [string]$c.deploy
    if (-not (Test-Path -LiteralPath ([string]$c.recIso))) { Verdict 'bad' 'Не найден файл Syswell_Recovery.iso. Сначала соберите его: «Восстановление при загрузке» - «Создать Syswell Recovery».'; return }
    Emit '1/6 Открываю образ Syswell Recovery...'
    $img = Mount-DiskImage -ImagePath ([string]$c.recIso) -PassThru -ErrorAction Stop
    try {
        Start-Sleep -Seconds 2
        $m = ([string](($img | Get-Volume).DriveLetter)) + ':'
        if (-not (Test-Path -LiteralPath ($m + '\sources\boot.wim'))) { throw 'в образе нет sources\boot.wim: это не ISO Syswell Recovery' }
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Stop }
        foreach ($d in 'Boot\Fonts', 'sources', 'http') { [void](New-Item -ItemType Directory -Force -Path (Join-Path $root $d)) }
        Copy-Item -LiteralPath ($m + '\sources\boot.wim') -Destination (Join-Path $root 'sources\boot.wim') -Force
        Copy-Item -LiteralPath ($m + '\boot\boot.sdi') -Destination (Join-Path $root 'Boot\boot.sdi') -Force
        foreach ($fd in ($m + '\boot\fonts'), ($m + '\efi\microsoft\boot\fonts')) { if (Test-Path -LiteralPath $fd) { Copy-Item -Path ($fd + '\*') -Destination (Join-Path $root 'Boot\Fonts') -Force } }
        Set-ItemProperty -LiteralPath (Join-Path $root 'sources\boot.wim') -Name IsReadOnly -Value $false
    } finally { [void](Dismount-DiskImage -ImagePath ([string]$c.recIso) -ErrorAction SilentlyContinue) }
    Emit '2/6 Добавляю в образ сетевой режим Syswell (2-5 минут)...'
    $mnt = Join-Path $env:TEMP 'SyswellPxeMount'
    [void](& dism.exe /Unmount-Image ('/MountDir:' + $mnt) /Discard 2>&1)
    if (Test-Path -LiteralPath $mnt) { Remove-Item -LiteralPath $mnt -Recurse -Force -ErrorAction SilentlyContinue }
    [void](New-Item -ItemType Directory -Force -Path $mnt)
    $o = & dism.exe /Mount-Image ('/ImageFile:' + (Join-Path $root 'sources\boot.wim')) /Index:1 ('/MountDir:' + $mnt) 2>&1
    if ($LASTEXITCODE -ne 0) { Verdict 'bad' ('Не удалось открыть boot.wim: ' + (($o | Out-String) -replace '\s+', ' ').Trim()); return }
    $ok = $true
    try {
        foreach ($f in @(@('Windows\Boot\PXE\pxeboot.n12', 'pxeboot.n12'), @('Windows\Boot\PXE\bootmgr.exe', 'bootmgr.exe'), @('Windows\Boot\EFI\bootmgfw.efi', 'bootmgfw.efi'))) {
            $s = Join-Path $mnt $f[0]
            if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $root $f[1]) -Force } else { Emit ('   в образе нет ' + $f[0]) }
        }
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $mnt 'Syswell'))
        $ascii = New-Object System.Text.ASCIIEncoding
        [IO.File]::WriteAllText((Join-Path $mnt 'Syswell\pxe.ini'), ('server=' + $c.ip + "`r`nport=" + $c.port + "`r`n"), $ascii)
        [IO.File]::WriteAllText((Join-Path $mnt 'Syswell\pxe.ps1'), [string]$c.client, (New-Object System.Text.UTF8Encoding $true))
        [IO.File]::WriteAllText((Join-Path $mnt 'Windows\System32\startnet.cmd'), ("wpeinit`r`nwpeutil UpdateBootInfo`r`npowershell -NoProfile -ExecutionPolicy Bypass -File X:\Syswell\pxe.ps1`r`n"), $ascii)
        if (-not (Test-Path -LiteralPath (Join-Path $mnt 'Windows\System32\WindowsPowerShell\v1.0\powershell.exe'))) { Emit '   ВНИМАНИЕ: в образе нет PowerShell. Пересоберите Syswell_Recovery.iso свежей версией make_usb.cmd.'; $ok = $false }
    } catch { Emit ('   ошибка: ' + $_.Exception.Message); $ok = $false }
    $how = '/Commit'; if (-not $ok) { $how = '/Discard' }
    $o = & dism.exe /Unmount-Image ('/MountDir:' + $mnt) $how 2>&1
    if ($LASTEXITCODE -ne 0) { Verdict 'bad' ('Не удалось сохранить boot.wim: ' + (($o | Out-String) -replace '\s+', ' ').Trim()); return }
    if (-not $ok) { Verdict 'bad' 'Образ Syswell Recovery не подходит для сетевой загрузки (подробности в журнале).'; return }
    if (-not (Test-Path -LiteralPath (Join-Path $root 'bootmgfw.efi'))) { Verdict 'bad' 'В образе нет загрузчика bootmgfw.efi для сетевой загрузки.'; return }
    Emit '3/6 Создаю меню загрузки (BCD) для UEFI и BIOS...'
    try { New-PxeBcd (Join-Path $root 'Boot\BCD') 'winload.efi'; New-PxeBcd (Join-Path $root 'Boot\BCDbios') 'winload.exe' } catch { Verdict 'bad' ('BCD: ' + $_.Exception.Message); return }
    [void](New-Item -ItemType Directory -Force -Path $dep)
    if ([string]$c.winIso) {
        Emit '4/6 Копирую Windows для переустановки (5-15 минут)...'
        if (-not (Test-Path -LiteralPath ([string]$c.winIso))) { Verdict 'bad' 'Не найден ISO Windows.'; return }
        $wi = Mount-DiskImage -ImagePath ([string]$c.winIso) -PassThru -ErrorAction Stop
        try {
            Start-Sleep -Seconds 2
            $wm = ([string](($wi | Get-Volume).DriveLetter)) + ':'
            $src = @(($wm + '\sources\install.wim'), ($wm + '\sources\install.esd') | Where-Object { Test-Path -LiteralPath $_ }) | Select-Object -First 1
            if (-not $src) { throw 'в ISO нет sources\install.wim или install.esd' }
            Get-ChildItem -LiteralPath $dep -Filter 'install.*' -File -ErrorAction SilentlyContinue | Remove-Item -Force
            $dst = Join-Path $dep ([IO.Path]::GetFileName($src))
            Copy-Item -LiteralPath $src -Destination $dst -Force
            Set-ItemProperty -LiteralPath $dst -Name IsReadOnly -Value $false
        } finally { [void](Dismount-DiskImage -ImagePath ([string]$c.winIso) -ErrorAction SilentlyContinue) }
    } else { Emit '4/6 ISO Windows не указан: оставляю ранее скопированную Windows (если есть).' }
    $inst = @(Get-ChildItem -LiteralPath $dep -Filter 'install.*' -File -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($inst.Count) {
        $imgs = @(Get-WindowsImage -ImagePath $inst[0].FullName -ErrorAction SilentlyContinue)
        foreach ($x in $imgs) { Emit ('   ' + $x.ImageIndex + '. ' + $x.ImageName) }
        $want = [string]$c.edition; if (-not $want) { $want = 'Pro' }
        $pick = @($imgs | Where-Object { $_.ImageName -match ('(?i)\b' + [regex]::Escape($want) + '$') }) + @($imgs | Where-Object { $_.ImageName -match ('(?i)' + [regex]::Escape($want)) }) + @($imgs) | Select-Object -First 1
        if ($pick) {
            $dj = [ordered]@{ file = $inst[0].Name; index = $pick.ImageIndex; name = $pick.ImageName }
            [IO.File]::WriteAllText((Join-Path $dep 'deploy.json'), ($dj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))
            Emit ('   Для переустановки выбрана: ' + $pick.ImageName)
        }
    }
    Emit '5/6 Общая папка для переустановки...'
    try {
        $sec = ConvertTo-SecureString ([string]$c.depPass) -AsPlainText -Force
        $u = Get-LocalUser -Name ([string]$c.depUser) -ErrorAction SilentlyContinue
        if ($u) { Set-LocalUser -Name ([string]$c.depUser) -Password $sec -PasswordNeverExpires $true } else { [void](New-LocalUser -Name ([string]$c.depUser) -Password $sec -PasswordNeverExpires -UserMayNotChangePassword -Description 'Syswell: чтение файлов переустановки по сети') }
        $ul = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList'
        [void](New-Item -Path $ul -Force); [void](New-ItemProperty -Path $ul -Name ([string]$c.depUser) -Value 0 -PropertyType DWord -Force)
        [void](& icacls.exe $dep /grant ($c.depUser + ':(OI)(CI)RX') 2>&1)
        if (Get-SmbShare -Name 'SyswellDeploy$' -ErrorAction SilentlyContinue) { Remove-SmbShare -Name 'SyswellDeploy$' -Force }
        [void](New-SmbShare -Name 'SyswellDeploy$' -Path $dep -ReadAccess ($env:COMPUTERNAME + '\' + $c.depUser) -ErrorAction Stop)
        if ([string]$c.exe -and (Test-Path -LiteralPath ([string]$c.exe))) { Copy-Item -LiteralPath ([string]$c.exe) -Destination (Join-Path $dep 'Syswell.exe') -Force }
        [IO.File]::WriteAllText((Join-Path $dep 'SetupComplete.cmd'), [string]$c.setupComplete, (New-Object System.Text.ASCIIEncoding))
        [IO.File]::WriteAllText((Join-Path $dep 'ready.ps1'), [string]$c.readyPs, (New-Object System.Text.UTF8Encoding $true))
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $dep 'drivers'))
        Emit ('   \\' + $env:COMPUTERNAME + '\SyswellDeploy$ (только чтение). Драйверы для новых ПК можно положить в ' + (Join-Path $dep 'drivers'))
    } catch { Verdict 'bad' ('Общая папка: ' + $_.Exception.Message); return }
    Emit '6/6 Брандмауэр...'
    try {
        Get-NetFirewallRule -DisplayName 'Syswell PXE*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
        [void](New-NetFirewallRule -DisplayName 'Syswell PXE (DHCP, TFTP)' -Direction Inbound -Protocol UDP -LocalPort 67, 69, 4011 -Action Allow -Profile Domain, Private)
        [void](New-NetFirewallRule -DisplayName 'Syswell PXE (передача)' -Direction Inbound -Protocol UDP -Program ((Get-Process -Id $PID).Path) -Action Allow -Profile Domain, Private)
        [void](New-NetFirewallRule -DisplayName 'Syswell PXE (HTTP)' -Direction Inbound -Protocol TCP -LocalPort ([int]$c.port) -Action Allow -Profile Domain, Private)
        Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502' -ErrorAction SilentlyContinue
    } catch { Emit ('   ' + $_.Exception.Message) }
    $msg = 'Сетевая загрузка готова. Включите сервер, и ПК в этой сети смогут загружаться в Syswell Recovery по сети (F12 или «Network Boot»).'
    if (-not $inst.Count) { $msg += ' Для переустановки Windows укажите ISO Windows и нажмите «Подготовить» ещё раз.' }
    Verdict 'ok' $msg
}
# Включение ПК по сети (Wake-on-LAN) для команды из Telegram.
function Invoke-NetWake([string]$cfgJson) {
    $cfg = $cfgJson | ConvertFrom-Json
    $want = @{}; foreach ($x in @(Expand-IpGroups ([string]$cfg.ips))) { $want[($x -split '\|')[0]] = 1 }
    $macs = @(); if ($cfg.macs) { foreach ($p in $cfg.macs.PSObject.Properties) { if ($want.ContainsKey($p.Name)) { $macs += [string]$p.Value } } }
    if (-not $macs.Count) { Verdict 'warn' 'MAC-адреса этих ПК ещё неизвестны: они запоминаются, когда ПК хотя бы раз найден включённым.'; return }
    $n = Send-Wol $macs; Start-Sleep -Seconds 3; [void](Send-Wol $macs)
    Verdict 'ok' ('Сигнал включения отправлен на ' + $n + ' ПК из ' + $want.Count + '.')
}

function Invoke-Stage([string]$name, [int]$pct) { Emit-Data ('STAGE|' + $name + '|' + $pct); Emit ''; Emit ('===== ' + $name + ' =====') }
function Reset-ChkList { $global:ChkList.Clear(); Emit-Data 'RESETCHK' }

# ===== MAIN LOOP =====
foreach ($st in $Steps) {
    if ($Cancel.Stop) { Emit 'Остановлено пользователем.'; break }
    try {
        switch ($st.Type) {
            'exe' { Run-Exe $st.File $st.Args $st.Enc }
            'ps'  { Run-Ps $st.Text }
            'fn'  { $fa = @($st.Args); & $st.Text @fa }
        }
    } catch { Emit ('ОШИБКА: ' + $_.Exception.Message) }
}
'@


# ------------------------------------------------------------------------------------
#  Интерфейс (XAML)
# ------------------------------------------------------------------------------------
$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Syswell" Width="1220" Height="820" MinWidth="1000" MinHeight="660"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13" Background="#000000" Foreground="#E6EFEA">
  <Window.Resources>
    <Style x:Key="BtnBase" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#15803D"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="0,0,8,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="bd" Property="Opacity" Value="0.70"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.40"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="BtnGhost" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#16201B"/>
      <Setter Property="Foreground" Value="#CFE9DA"/>
    </Style>
    <Style x:Key="BtnWarn" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#C2410C"/>
    </Style>
    <Style x:Key="BtnGreen" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#22C55E"/>
      <Setter Property="Foreground" Value="#03140B"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#111513"/>
      <Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="14"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
      <Setter Property="BorderBrush" Value="#1E2622"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style x:Key="H1" TargetType="TextBlock">
      <Setter Property="FontSize" Value="22"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="Margin" Value="0,0,0,4"/>
    </Style>
    <Style x:Key="Sub" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#8C9A93"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
    <Style x:Key="Lbl" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#7E8C85"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>
    <Style x:Key="Wrap" TargetType="TextBlock">
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="Margin" Value="4,3"/>
    </Style>
    <Style x:Key="NavItem" TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="#A9B8B0"/>
      <Setter Property="Padding" Value="18,12"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="nb" Background="Transparent" Padding="{TemplateBinding Padding}" BorderThickness="3,0,0,0" BorderBrush="Transparent">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="nb" Property="Background" Value="#0F1A14"/></Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="nb" Property="Background" Value="#0F2A1B"/>
                <Setter TargetName="nb" Property="BorderBrush" Value="#3DDC84"/>
                <Setter Property="Foreground" Value="White"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="DG" TargetType="DataGrid">
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="CanUserDeleteRows" Value="False"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#1A211D"/>
      <Setter Property="Background" Value="#0B0E0D"/>
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="BorderBrush" Value="#1E2622"/>
      <Setter Property="RowBackground" Value="#0B0E0D"/>
      <Setter Property="AlternatingRowBackground" Value="#0D1210"/>
      <Setter Property="SelectionMode" Value="Single"/>
      <Setter Property="SelectionUnit" Value="FullRow"/>
      <Setter Property="MinRowHeight" Value="26"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="#111A15"/>
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="8,6"/>
      <Setter Property="BorderBrush" Value="#1E2622"/>
      <Setter Property="BorderThickness" Value="0,0,1,1"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#0B0E0D"/>
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="CaretBrush" Value="#3DDC84"/>
      <Setter Property="SelectionBrush" Value="#22C55E"/>
      <Setter Property="Padding" Value="6,5"/>
      <Setter Property="BorderBrush" Value="#2A3530"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Padding" Value="6,5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <!-- Крупная кнопка-плитка для простого режима -->
    <Style x:Key="BtnTile" TargetType="Button" BasedOn="{StaticResource BtnGhost}">
      <Setter Property="Width" Value="250"/>
      <Setter Property="MinHeight" Value="64"/>
      <Setter Property="Padding" Value="12,8"/>
      <Setter Property="Margin" Value="0,0,10,10"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
    </Style>
    <Style x:Key="BtnBig" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="Padding" Value="22,12"/>
      <Setter Property="Margin" Value="0,0,10,8"/>
    </Style>
    <!-- Строка результата диагностики (общая для «Главной» и «Простого помощника») -->
    <DataTemplate x:Key="CheckTpl">
      <Grid Margin="0,4">
        <Grid.ColumnDefinitions><ColumnDefinition Width="24"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <Ellipse Width="12" Height="12" Fill="{Binding Brush}" VerticalAlignment="Top" Margin="0,4,0,0"/>
        <StackPanel Grid.Column="1">
          <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextWrapping="Wrap"/>
          <TextBlock Text="{Binding Details}" Foreground="#8C9A93" TextWrapping="Wrap"/>
          <Button Content="{Binding ActionLabel}" Tag="{Binding ActionId}" Visibility="{Binding ActionVis}" Style="{StaticResource BtnGhost}" Padding="10,3" FontSize="11" Margin="0,5,0,0" HorizontalAlignment="Left"/>
        </StackPanel>
      </Grid>
    </DataTemplate>
    <!-- ===== Тёмная тема: стандартные элементы ===== -->
    <Style TargetType="ListBox">
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="Background" Value="Transparent"/>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border Background="Transparent" Padding="2,1"><ContentPresenter/></Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="CheckBox"><Setter Property="Foreground" Value="#E6EFEA"/></Style>
    <Style TargetType="RadioButton"><Setter Property="Foreground" Value="#E6EFEA"/></Style>
    <Style TargetType="Expander"><Setter Property="Foreground" Value="#E6EFEA"/></Style>
    <Style TargetType="Label"><Setter Property="Foreground" Value="#E6EFEA"/></Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#1D4A31"/>
          <Setter Property="Foreground" Value="#FFFFFF"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#A9B8B0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="tabbd" Background="#0B0E0D" BorderBrush="#1E2622" BorderThickness="1,1,1,0" CornerRadius="6,6,0,0" Padding="12,7" Margin="0,0,4,0">
              <ContentPresenter ContentSource="Header"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="tabbd" Property="Background" Value="#0F1A14"/></Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="tabbd" Property="Background" Value="#0F2A1B"/>
                <Setter TargetName="tabbd" Property="BorderBrush" Value="#3DDC84"/>
                <Setter Property="Foreground" Value="#3DDC84"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <!-- Плитка простого помощника -->
    <Style x:Key="Tile" TargetType="Button">
      <Setter Property="Foreground" Value="#E6EFEA"/>
      <Setter Property="Background" Value="#111513"/>
      <Setter Property="BorderBrush" Value="#1E2622"/>
      <Setter Property="Margin" Value="0,0,12,12"/>
      <Setter Property="Padding" Value="16,14"/>
      <Setter Property="MinHeight" Value="124"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="VerticalContentAlignment" Value="Stretch"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="tilebd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="16" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Stretch"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="tilebd" Property="BorderBrush" Value="#3DDC84"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="tilebd" Property="Opacity" Value="0.75"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="tilebd" Property="Opacity" Value="0.40"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="TileGreen" TargetType="Button" BasedOn="{StaticResource Tile}">
      <Setter Property="Background" Value="#0F2A1B"/>
      <Setter Property="BorderBrush" Value="#1D4A31"/>
    </Style>
    <Style x:Key="TileBig" TargetType="Button" BasedOn="{StaticResource Tile}">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="BorderBrush" Value="#1FBF64"/>
      <Setter Property="Padding" Value="22,20"/>
      <Setter Property="Background">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#1FBF64" Offset="0"/>
            <GradientStop Color="#0B7A3B" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="TileIcon" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="26"/>
      <Setter Property="Foreground" Value="#3DDC84"/>
    </Style>
    <Style x:Key="TileTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="TileSub" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Foreground" Value="#8C9A93"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="Margin" Value="0,2,0,0"/>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="220"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>

    <!-- Левое меню -->
    <Border Grid.Column="0" Background="#050706" BorderBrush="#1E2622" BorderThickness="0,0,1,0">
      <DockPanel>
        <StackPanel DockPanel.Dock="Top" Margin="18,20,18,16">
          <StackPanel Orientation="Horizontal">
            <Image x:Name="ImgLogo" Width="30" Height="30" Margin="0,0,10,0" VerticalAlignment="Center" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock Text="Syswell" Foreground="#3DDC84" FontSize="22" FontWeight="Bold" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock Text="Windows 10 / 11" Foreground="#6F8A7C" FontSize="12"/>
        </StackPanel>
        <DockPanel DockPanel.Dock="Bottom" Margin="18,10,18,14" LastChildFill="True">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnLangRu" Style="{StaticResource BtnGhost}" Padding="6,2" Margin="0" FontSize="11" Content="RU" ToolTip="Русский"/>
            <Button x:Name="BtnLangKk" Style="{StaticResource BtnGhost}" Padding="6,2" Margin="4,0,0,0" FontSize="11" Content="KZ" ToolTip="Қазақша"/>
            <Button x:Name="BtnLangEn" Style="{StaticResource BtnGhost}" Padding="6,2" Margin="4,0,0,0" FontSize="11" Content="EN" ToolTip="English"/>
          </StackPanel>
          <TextBlock x:Name="TbAppVersionFooter" Foreground="#5E6E66" FontSize="11" TextWrapping="Wrap" VerticalAlignment="Center" Text="Версия"/>
        </DockPanel>
        <StackPanel DockPanel.Dock="Bottom" Margin="18,10,18,0">
          <Button x:Name="BtnSettingsSide" Style="{StaticResource BtnGhost}" Margin="0,0,0,10" Padding="10,6" HorizontalAlignment="Stretch" Content="Настройки" ToolTip="Тема, язык, анимация, крупный шрифт"/>
          <TextBlock x:Name="TbModeName" Foreground="#A9B8B0" FontSize="12" TextWrapping="Wrap" Margin="0,0,0,6" Text="Режим: простой"/>
          <Button x:Name="BtnMode" Style="{StaticResource BtnGhost}" Margin="0" Padding="10,6" Content="Перейти в режим Pro" ToolTip="Простой режим: большие кнопки и только безопасные действия. Режим Pro: все инструменты программы."/>
        </StackPanel>
        <ListBox x:Name="Nav" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource NavItem}">
          <ListBoxItem Tag="Simple" Content="Простой помощник"/>
          <ListBoxItem Tag="Home" Content="Главная"/>
          <ListBoxItem Tag="Fix" Content="Исправление Windows"/>
          <ListBoxItem Tag="Disks" Content="Диски (SSD / HDD)"/>
          <ListBoxItem Tag="Print" Content="Принтеры"/>
          <ListBoxItem Tag="Net" Content="Сеть (обслуживание ПК)"/>
          <ListBoxItem Tag="Winget" Content="Программы (winget)"/>
          <ListBoxItem Tag="Err" Content="Справочник ошибок"/>
          <ListBoxItem Tag="WinR" Content="Команды Win+R"/>
        </ListBox>
      </DockPanel>
    </Border>

    <!-- Правая часть -->
    <Grid Grid.Column="1">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- Баннер про права администратора -->
      <Border x:Name="BannerAdmin" Grid.Row="0" Background="#241806" BorderBrush="#5C3A0E" BorderThickness="0,0,0,1" Padding="16,8" Visibility="Collapsed">
        <DockPanel>
          <Button x:Name="BtnElevate" DockPanel.Dock="Right" Style="{StaticResource BtnWarn}" Margin="12,0,0,0" Padding="12,5" Content="Перезапустить от администратора"/>
          <TextBlock x:Name="TbBanner" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="#F5C27A"/>
        </DockPanel>
      </Border>

      <Grid Grid.Row="1">
        <!-- ================= ПРОСТОЙ ПОМОЩНИК ================= -->
        <ScrollViewer x:Name="P_Simple" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="22,18,10,8">
            <DockPanel Margin="0,0,12,16">
              <Border DockPanel.Dock="Right" VerticalAlignment="Center" Background="#0C1A12" CornerRadius="14" Padding="14,6">
                <StackPanel Orientation="Horizontal">
                  <Ellipse Width="8" Height="8" Fill="#3DDC84" VerticalAlignment="Center" Margin="0,0,8,0"/>
                  <TextBlock Text="Перед изменениями создаётся точка восстановления" Foreground="#4BE38A" FontWeight="SemiBold"/>
                </StackPanel>
              </Border>
              <StackPanel>
                <TextBlock Text="Здравствуйте!" FontSize="26" FontWeight="Bold"/>
                <TextBlock Text="Выберите, что нужно сделать. Если не знаете, начните с большой зелёной кнопки." Foreground="#8C9A93" TextWrapping="Wrap"/>
              </StackPanel>
            </DockPanel>

            <Border x:Name="SimpleResults" Style="{StaticResource Card}" Margin="0,0,12,12" Visibility="Collapsed" BorderBrush="#1D4A31">
              <StackPanel>
                <DockPanel Margin="0,0,0,8">
                  <Button x:Name="BtnFixAll" DockPanel.Dock="Right" Style="{StaticResource BtnGreen}" VerticalAlignment="Center" Padding="18,9" Content="Исправить всё" ToolTip="Запустить все предложенные исправления по очереди (перед этим создаётся точка восстановления)"/>
                  <TextBlock x:Name="TbScore" Text="-" FontSize="40" FontWeight="Bold" VerticalAlignment="Center" Foreground="#3DDC84"/>
                  <StackPanel VerticalAlignment="Center" Margin="10,0,12,0">
                    <TextBlock Text="из 100" Foreground="#8C9A93"/>
                    <TextBlock x:Name="TbScoreText" Text="Результаты проверки" FontSize="15" FontWeight="SemiBold" TextWrapping="Wrap"/>
                  </StackPanel>
                </DockPanel>
                <TextBlock Style="{StaticResource Sub}" Margin="0,0,0,6" Text="Зелёный пункт значит, что всё в порядке. Оранжевый означает замечание, красный - проблему. Рядом с проблемой есть кнопка «Исправить»."/>
                <ListBox x:Name="LbChecksSimple" BorderThickness="0" MaxHeight="320" ScrollViewer.HorizontalScrollBarVisibility="Disabled" Background="Transparent" ItemTemplate="{StaticResource CheckTpl}"/>
              </StackPanel>
            </Border>

            <!-- Плитки. Клик по плитке с Tag="wiz-..." запускает мастер (обработчик на SimpleWizPanel). -->
            <Grid x:Name="SimpleWizPanel">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
              <Button x:Name="BtnSimpleCheck" Style="{StaticResource TileBig}" Grid.Row="0" Grid.Column="0" Grid.RowSpan="2" Grid.ColumnSpan="2">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" FontSize="44" Foreground="#FFFFFF" Text="&#xEA18;"/>
                  <StackPanel VerticalAlignment="Bottom">
                    <TextBlock Text="Проверить компьютер" FontSize="26" FontWeight="Bold" TextWrapping="Wrap"/>
                    <TextBlock Text="Около минуты. Программа только смотрит и ничего не меняет." FontSize="13" Foreground="#D9F7E5" TextWrapping="Wrap" Margin="0,4,0,0"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleProblem" Style="{StaticResource TileGreen}" Grid.Row="0" Grid.Column="2">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE9CE;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Что-то не работает"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="тормозит, нет интернета, принтер..."/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleClean" Style="{StaticResource Tile}" Grid.Row="0" Grid.Column="3">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE74D;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Очистка диска"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="сначала покажет, сколько освободится"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleReport" Style="{StaticResource Tile}" Grid.Row="1" Grid.Column="2">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8A5;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Отчёт для мастера"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="всё о компьютере в одном файле"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleUndo" Style="{StaticResource Tile}" Grid.Row="1" Grid.Column="3">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7A7;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Отменить изменения"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="всё, что Syswell сделал сегодня"/>
                  </StackPanel>
                </DockPanel>
              </Button>
            </Grid>
          </StackPanel>
        </ScrollViewer>

        <!-- ================= ГЛАВНАЯ ================= -->
        <ScrollViewer x:Name="P_Home" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="22,16,10,8">
            <StackPanel Margin="0,0,12,12">
              <TextBlock Text="Режим Pro" FontSize="26" FontWeight="Bold"/>
              <TextBlock Text="Все инструменты Syswell. Нажмите «Быстрая диагностика», чтобы проверить систему: результаты появятся ниже." Foreground="#8C9A93" TextWrapping="Wrap"/>
            </StackPanel>
          <Border Style="{StaticResource Card}" Margin="0,0,12,12">
            <UniformGrid Columns="2">
              <StackPanel Margin="0,0,16,8"><TextBlock Style="{StaticResource Lbl}" Text="Система"/><TextBlock x:Name="TbOS" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
              <StackPanel Margin="0,0,0,8"><TextBlock Style="{StaticResource Lbl}" Text="Процессор и память"/><TextBlock x:Name="TbCpuRam" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
              <StackPanel Margin="0,0,16,8"><TextBlock Style="{StaticResource Lbl}" Text="Системный диск"/><TextBlock x:Name="TbDisk" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
              <StackPanel Margin="0,0,0,8"><TextBlock Style="{StaticResource Lbl}" Text="Время работы без перезагрузки"/><TextBlock x:Name="TbUptime" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
              <StackPanel Margin="0,0,16,0"><TextBlock Style="{StaticResource Lbl}" Text="Права программы"/><TextBlock x:Name="TbAdmin" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
              <StackPanel><TextBlock Style="{StaticResource Lbl}" Text="winget / служба печати"/><TextBlock x:Name="TbTools" FontWeight="SemiBold" TextWrapping="Wrap"/></StackPanel>
            </UniformGrid>
          </Border>
            <Border Style="{StaticResource Card}" Margin="0,0,12,12">
              <StackPanel>
                <TextBlock Text="Результаты диагностики" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,6"/>
                <ListBox x:Name="LbChecks" BorderThickness="0" MaxHeight="340" ScrollViewer.HorizontalScrollBarVisibility="Disabled" Background="Transparent" ItemTemplate="{StaticResource CheckTpl}"/>
              </StackPanel>
            </Border>
            <TextBlock Text="Инструменты" FontSize="17" FontWeight="SemiBold" Margin="0,4,0,8"/>
            <UniformGrid Columns="4">
              <Button x:Name="BtnQuick" Style="{StaticResource TileGreen}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE9D9;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Быстрая диагностика"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="только проверка, ничего не меняет"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleCare" Style="{StaticResource TileGreen}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xEA99;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Быстрое обслуживание"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="очистка и проверка, 5-15 мин"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleCareFull" Style="{StaticResource TileGreen}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE90F;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Полное обслуживание"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="SFC, DISM, проверка диска"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleSecurity" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE72E;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Безопасность"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="вирусы и подозрительные настройки"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleStartup" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE768;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Автозагрузка"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="что запускается вместе с Windows"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleSpeed" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE701;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Скорость интернета"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="Wi-Fi, скорость и где проблема"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleBackup" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8F1;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Копия моих файлов"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="документы и фото на флешку"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnTray" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7F4;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Значок у часов"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="следить за ПК в фоне"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnInstallSelf" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE896;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Установить на этот ПК"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="ярлыки и автообновление"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnRecovery" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE777;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Восстановление при загрузке"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="если Windows не запускается"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnPxe" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE968;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Сетевая загрузка"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="Recovery и переустановка по сети"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnEds" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8D7;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="ЭЦП, eGov и школа"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="NCALayer, сертификаты НУЦ, Kundelik"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnTelegram" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE724;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Отчёты в Telegram"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="оценка ПК и итоги сети в телефон"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnProUndo" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7A7;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Отменить изменения"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="вернуть ПК к утреннему состоянию"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleReboot" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7E8;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Перезагрузить"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="решает много мелких проблем"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnTheme" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE790;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Настройки"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="тема, язык, стресс-тест, подпись"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnNetMode" Style="{StaticResource TileGreen}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE968;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Сетевое обслуживание"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="починить все ПК в сети по IP"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleMonitor" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7F4;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Монитор"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="нагрузка и температура"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnNetDiag" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE774;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Проверить интернет"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="DNS, шлюз, прокси"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnRestorePoint" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE81C;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Точка восстановления"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="создать сейчас"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleLicense" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8D7;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Активация"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="Windows и Office"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleDevices" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE772;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Устройства"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="ошибки драйверов"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleHardware" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7F8;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Сведения о ПК"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="серийный номер, гарантия"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleDrivers" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8B7;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Копия драйверов"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="на Рабочий стол"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleApps" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE719;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Базовые программы"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="7-Zip, VLC, PDF и библиотеки"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleUpdateApps" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE895;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Обновить программы"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="все через winget"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleAutoCheck" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE787;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Проверка раз в неделю"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="включить или выключить"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSimpleUpdate" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE72C;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Обновление Syswell"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="есть ли новая версия"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnCopyChecks" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE8C8;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Копировать отчёт"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="результаты в буфер обмена"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnSaveReport" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE74E;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Сохранить отчёт"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="результаты в файл"/>
                  </StackPanel>
                </DockPanel>
              </Button>
            </UniformGrid>
            <TextBlock Text="Мастера: шаг за шагом под частую жалобу" FontSize="17" FontWeight="SemiBold" Margin="0,12,0,8"/>
            <UniformGrid x:Name="HomeWizPanel" Columns="4">
              <Button x:Name="BtnWizSlow" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE916;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="ПК тормозит"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnWizNoInet" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE774;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Нет интернета"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnWizNoPrint" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE749;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Не печатает"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button x:Name="BtnWizNoUpdate" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE895;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Не обновляется Windows"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button Tag="wiz-nostart" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE700;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Не работает «Пуск»"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button Tag="wiz-nospace" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE74D;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Мало места"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
              <Button Tag="wiz-bsod" Style="{StaticResource Tile}">
                <DockPanel>
                  <TextBlock DockPanel.Dock="Top" Style="{StaticResource TileIcon}" Text="&#xE7BA;"/>
                  <StackPanel VerticalAlignment="Bottom" Margin="0,12,0,0">
                    <TextBlock Style="{StaticResource TileTitle}" Text="Синий экран"/>
                    <TextBlock Style="{StaticResource TileSub}" Text="мастер по шагам"/>
                  </StackPanel>
                </DockPanel>
              </Button>
            </UniformGrid>
          </StackPanel>
        </ScrollViewer>

        <!-- ================= ИСПРАВЛЕНИЕ WINDOWS ================= -->
        <Grid x:Name="P_Fix" Visibility="Collapsed" Margin="22,16,22,8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <StackPanel Grid.Row="0">
            <TextBlock Style="{StaticResource H1}" Text="Исправление Windows"/>
            <TextBlock Style="{StaticResource Sub}" Text="Выберите действие и нажмите «Запустить». Под каждым действием написано простыми словами, что оно делает, нужны ли права администратора и насколько оно рискованно. Результат появится в журнале внизу."/>
          </StackPanel>
          <Border Grid.Row="1" Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="Обновления Windows" FontWeight="SemiBold" Margin="0,0,0,8"/>
              <WrapPanel Margin="0,0,0,8">
                <Button x:Name="BtnUpdatesList" Style="{StaticResource BtnGhost}" Content="Показать список обновлений"/>
              </WrapPanel>
              <DataGrid x:Name="GridUpdates" Style="{StaticResource DG}" IsReadOnly="True" Height="140" Margin="0,0,0,10">
                <DataGrid.Columns>
                  <DataGridTextColumn Header="KB" Binding="{Binding KB}" Width="100"/>
                  <DataGridTextColumn Header="Описание" Binding="{Binding Description}" Width="*"/>
                  <DataGridTextColumn Header="Установлено" Binding="{Binding InstalledOn}" Width="110"/>
                  <DataGridTextColumn Header="Кем" Binding="{Binding InstalledBy}" Width="140"/>
                </DataGrid.Columns>
              </DataGrid>
              <StackPanel Orientation="Horizontal">
                <TextBlock Text="Номер обновления для удаления (например, KB5034441 или просто 5034441):" VerticalAlignment="Center" Margin="0,0,8,0"/>
                <TextBox x:Name="TbKbNumber" Width="140" Margin="0,0,10,0"/>
                <Button x:Name="BtnUpdateUninstall" Style="{StaticResource BtnWarn}" Content="Удалить это обновление"/>
              </StackPanel>
            </StackPanel>
          </Border>
          <DockPanel Grid.Row="2" Margin="0,0,0,8">
            <CheckBox x:Name="ChkRestore" DockPanel.Dock="Right" VerticalAlignment="Center" IsChecked="True" Content="Создавать точку восстановления перед рискованными действиями" Margin="12,0,0,0"/>
            <CheckBox x:Name="ChkDryRun" DockPanel.Dock="Right" VerticalAlignment="Center" Content="Пробный прогон (только показать, не выполнять)" Margin="12,0,0,0" ToolTip="Ничего не изменит в системе: только покажет в журнале, какие команды были бы выполнены."/>
            <TextBox x:Name="TbFixFilter" ToolTip="Поиск по названию или описанию"/>
          </DockPanel>
          <ScrollViewer Grid.Row="3" VerticalScrollBarVisibility="Auto">
            <StackPanel x:Name="FixList" Margin="0,0,8,0"/>
          </ScrollViewer>
        </Grid>

        <!-- ================= ДИСКИ ================= -->
        <ScrollViewer x:Name="P_Disks" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="22,16,22,8">
            <TextBlock Style="{StaticResource H1}" Text="Диски (SSD / HDD)"/>
            <TextBlock Style="{StaticResource Sub}" Text="Здесь видно, здоровы ли диски. «Healthy» - всё хорошо; «Warning» или «Unhealthy» - срочно сделайте резервную копию. Большинство проверок только читают данные."/>
            <WrapPanel>
              <Button x:Name="BtnDiskRefresh" Style="{StaticResource BtnBase}" Content="Обновить список"/>
              <Button x:Name="BtnDiskHealth" Style="{StaticResource BtnGhost}" Content="Подробное здоровье дисков"/>
              <Button x:Name="BtnDiskEvents" Style="{StaticResource BtnGhost}" Content="Ошибки дисков за 14 дней"/>
              <Button x:Name="BtnTrimQ" Style="{StaticResource BtnGhost}" Content="TRIM включён?"/>
              <Button x:Name="BtnSmart" Style="{StaticResource BtnGhost}" Content="SMART (smartctl)"/>
            </WrapPanel>
            <TextBlock Text="Физические диски" FontWeight="SemiBold" Margin="0,8,0,4"/>
            <DataGrid x:Name="GridDisks" Style="{StaticResource DG}" IsReadOnly="True" Height="150">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Диск" Binding="{Binding Name}" Width="2*"/>
                <DataGridTextColumn Header="Тип" Binding="{Binding Media}" Width="80"/>
                <DataGridTextColumn Header="Шина" Binding="{Binding Bus}" Width="80"/>
                <DataGridTextColumn Header="Размер, ГБ" Binding="{Binding SizeGB}" Width="90"/>
                <DataGridTextColumn Header="Здоровье" Binding="{Binding Health}" Width="110">
                  <DataGridTextColumn.ElementStyle>
                    <Style TargetType="TextBlock">
                      <Setter Property="Margin" Value="4,3"/>
                      <Style.Triggers>
                        <DataTrigger Binding="{Binding Health}" Value="Healthy"><Setter Property="Foreground" Value="#3DDC84"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                        <DataTrigger Binding="{Binding Health}" Value="Warning"><Setter Property="Foreground" Value="#F5A524"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                        <DataTrigger Binding="{Binding Health}" Value="Unhealthy"><Setter Property="Foreground" Value="#F87171"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                      </Style.Triggers>
                    </Style>
                  </DataGridTextColumn.ElementStyle>
                </DataGridTextColumn>
                <DataGridTextColumn Header="Статус" Binding="{Binding Oper}" Width="*"/>
              </DataGrid.Columns>
            </DataGrid>
            <TextBlock Text="Разделы (выберите строку для действий ниже)" FontWeight="SemiBold" Margin="0,12,0,4"/>
            <DataGrid x:Name="GridVols" Style="{StaticResource DG}" IsReadOnly="True" Height="170">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Буква" Binding="{Binding Letter}" Width="60"/>
                <DataGridTextColumn Header="Метка" Binding="{Binding Label}" Width="*"/>
                <DataGridTextColumn Header="Файловая система" Binding="{Binding FS}" Width="120"/>
                <DataGridTextColumn Header="Размер, ГБ" Binding="{Binding SizeGB}" Width="90"/>
                <DataGridTextColumn Header="Свободно, ГБ" Binding="{Binding FreeGB}" Width="100"/>
                <DataGridTextColumn Header="Свободно, %" Binding="{Binding FreePct}" Width="95"/>
                <DataGridTextColumn Header="Здоровье" Binding="{Binding Health}" Width="100"/>
              </DataGrid.Columns>
            </DataGrid>
            <WrapPanel Margin="0,10,0,0">
              <Button x:Name="BtnChkdsk" Style="{StaticResource BtnBase}" Content="Проверить раздел (chkdsk /scan)"/>
              <Button x:Name="BtnTrim" Style="{StaticResource BtnGhost}" Content="TRIM для SSD (оптимизация)"/>
              <Button x:Name="BtnDefragA" Style="{StaticResource BtnGhost}" Content="Анализ фрагментации"/>
            </WrapPanel>
            <TextBlock Style="{StaticResource Sub}" Text="Для SSD полная дефрагментация не нужна и вредна: используйте только TRIM. Для HDD полезен «Анализ фрагментации». Команда chkdsk /scan безопасна, она ничего не удаляет."/>
          </StackPanel>
        </ScrollViewer>

        <!-- ================= ПРИНТЕРЫ ================= -->
        <ScrollViewer x:Name="P_Print" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="22,16,22,8">
            <TextBlock Style="{StaticResource H1}" Text="Принтеры"/>
            <TextBlock Style="{StaticResource Sub}" Text="Выберите принтер в списке и нажмите нужную кнопку. Самые частые проблемы: зависшая очередь (кнопка «Очистить очередь») и статус «Не в сети» (кнопка «Проверить принтер»)."/>
            <WrapPanel>
              <Button x:Name="BtnPrnRefresh" Style="{StaticResource BtnBase}" Content="Обновить список принтеров"/>
              <Button x:Name="BtnPrnDiag" Style="{StaticResource BtnGreen}" Content="Проверить принтер (диагностика)"/>
            </WrapPanel>
            <DataGrid x:Name="GridPrinters" Style="{StaticResource DG}" IsReadOnly="True" Height="190" Margin="0,4,0,10">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Принтер" Binding="{Binding Name}" Width="2*"/>
                <DataGridTextColumn Header="По умолчанию" Binding="{Binding Def}" Width="105"/>
                <DataGridTextColumn Header="Состояние" Binding="{Binding Status}" Width="110">
                  <DataGridTextColumn.ElementStyle>
                    <Style TargetType="TextBlock">
                      <Setter Property="Margin" Value="4,3"/>
                      <Style.Triggers>
                        <DataTrigger Binding="{Binding Status}" Value="Normal"><Setter Property="Foreground" Value="#3DDC84"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                        <DataTrigger Binding="{Binding Status}" Value="Offline"><Setter Property="Foreground" Value="#F87171"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                        <DataTrigger Binding="{Binding Status}" Value="Error"><Setter Property="Foreground" Value="#F87171"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                        <DataTrigger Binding="{Binding Status}" Value="Paused"><Setter Property="Foreground" Value="#F5A524"/><Setter Property="FontWeight" Value="SemiBold"/></DataTrigger>
                      </Style.Triggers>
                    </Style>
                  </DataGridTextColumn.ElementStyle>
                </DataGridTextColumn>
                <DataGridTextColumn Header="Порт" Binding="{Binding Port}" Width="150"/>
                <DataGridTextColumn Header="IP-адрес" Binding="{Binding Addr}" Width="120"/>
                <DataGridTextColumn Header="Драйвер" Binding="{Binding Driver}" Width="2*"/>
              </DataGrid.Columns>
            </DataGrid>

            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Быстрые действия с выбранным принтером" FontWeight="SemiBold" Margin="0,0,0,8"/>
                <WrapPanel>
                  <Button x:Name="BtnPrnSpooler" Style="{StaticResource BtnBase}" Content="Перезапустить службу печати"/>
                  <Button x:Name="BtnPrnClear" Style="{StaticResource BtnWarn}" Content="Очистить очередь (все принтеры)"/>
                  <Button x:Name="BtnPrnJobs" Style="{StaticResource BtnGhost}" Content="Показать задания"/>
                  <Button x:Name="BtnPrnDelJobs" Style="{StaticResource BtnGhost}" Content="Удалить задания этого принтера"/>
                  <Button x:Name="BtnPrnTest" Style="{StaticResource BtnGhost}" Content="Пробная страница"/>
                  <Button x:Name="BtnPrnDefault" Style="{StaticResource BtnGhost}" Content="Сделать принтером по умолчанию"/>
                  <Button x:Name="BtnPrnRemove" Style="{StaticResource BtnWarn}" Content="Удалить принтер"/>
                </WrapPanel>
                <TextBlock Text="Окна Windows для выбранного принтера" FontWeight="SemiBold" Margin="0,8,0,8"/>
                <WrapPanel>
                  <Button x:Name="BtnPrnQueue" Style="{StaticResource BtnGhost}" Content="Открыть очередь печати"/>
                  <Button x:Name="BtnPrnProps" Style="{StaticResource BtnGhost}" Content="Свойства принтера"/>
                  <Button x:Name="BtnPrnPrefs" Style="{StaticResource BtnGhost}" Content="Настройка печати"/>
                </WrapPanel>
              </StackPanel>
            </Border>

            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Принтер часто «Не в сети»? Замените порт WSD на обычный TCP/IP" FontWeight="SemiBold"/>
                <TextBlock Style="{StaticResource Sub}" Margin="0,4,0,8" Text="Порты WSD автоматически обнаруживают принтер и часто «слетают». Укажите IP-адрес принтера (посмотрите на экране принтера или в настройках роутера) и нажмите кнопку. Нужны права администратора."/>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="IP-адрес принтера:" VerticalAlignment="Center" Margin="0,0,8,6"/>
                  <TextBox x:Name="TbPrnIp" Width="170" Margin="0,0,10,6"/>
                  <Button x:Name="BtnPrnWsd" Style="{StaticResource BtnBase}" Content="Заменить порт на TCP/IP"/>
                </StackPanel>
              </StackPanel>
            </Border>

            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Добавить сетевой принтер по IP-адресу" FontWeight="SemiBold"/>
                <TextBlock Style="{StaticResource Sub}" Margin="0,4,0,8" Text="Драйвер должен быть уже установлен в системе (список ниже). Если его нет - сначала нажмите «Установить драйвер из папки» и укажите распакованный драйвер производителя. Нужны права администратора."/>
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="170"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                  <TextBlock Grid.Row="0" Grid.Column="0" Text="Имя принтера:" VerticalAlignment="Center" Margin="0,0,8,8"/>
                  <TextBox Grid.Row="0" Grid.Column="1" x:Name="TbNewName" Margin="0,0,12,8"/>
                  <TextBlock Grid.Row="0" Grid.Column="2" Text="IP-адрес:" VerticalAlignment="Center" Margin="0,0,8,8"/>
                  <TextBox Grid.Row="0" Grid.Column="3" x:Name="TbNewIp" Margin="0,0,0,8"/>
                  <TextBlock Grid.Row="1" Grid.Column="0" Text="Драйвер:" VerticalAlignment="Center" Margin="0,0,8,0"/>
                  <ComboBox Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="3" x:Name="CmbDrivers" IsEditable="False"/>
                </Grid>
                <WrapPanel Margin="0,10,0,0">
                  <Button x:Name="BtnPrnAdd" Style="{StaticResource BtnBase}" Content="Добавить принтер"/>
                  <Button x:Name="BtnPrnDriverFolder" Style="{StaticResource BtnGhost}" Content="Установить драйвер из папки..."/>
                  <Button x:Name="BtnPrnDriversRefresh" Style="{StaticResource BtnGhost}" Content="Обновить список драйверов"/>
                </WrapPanel>
              </StackPanel>
            </Border>

            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Окна Windows для печати" FontWeight="SemiBold" Margin="0,0,0,8"/>
                <WrapPanel>
                  <Button x:Name="BtnWinPrnMenu" Style="{StaticResource BtnGhost}" Content="Открыть окно Windows ▾" ToolTip="Устройства и принтеры, параметры, драйверы, порты, управление печатью, службы"/>
                  <Button x:Name="BtnPrnErrCodes" Style="{StaticResource BtnGreen}" Content="Справочник кодов ошибок печати"/>
                </WrapPanel>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>

        <!-- ================= ПРОГРАММЫ (WINGET) ================= -->
        <Grid x:Name="P_Winget" Visibility="Collapsed" Margin="22,16,22,8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <StackPanel Grid.Row="0">
            <TextBlock Style="{StaticResource H1}" Text="Программы (winget)"/>
            <TextBlock x:Name="TbWingetState" Style="{StaticResource Sub}" Text="Проверяю winget..."/>
          </StackPanel>
          <Border Grid.Row="1" Style="{StaticResource Card}" Padding="12,8">
            <WrapPanel VerticalAlignment="Center">
              <Button x:Name="BtnWgCheck" Style="{StaticResource BtnGhost}" Content="Проверить / починить winget"/>
              <Button x:Name="BtnWgUpgradeAll" Style="{StaticResource BtnWarn}" Content="Обновить все программы"/>
              <CheckBox x:Name="ChkSilent" IsChecked="True" Content="Тихая установка (без окон)" VerticalAlignment="Center" Margin="10,0,16,6"/>
              <TextBlock Text="Для кого:" VerticalAlignment="Center" Margin="0,0,6,6"/>
              <ComboBox x:Name="CmbScope" Width="190" SelectedIndex="0" Margin="0,0,0,6">
                <ComboBoxItem Content="По умолчанию"/>
                <ComboBoxItem Content="Только для меня"/>
                <ComboBoxItem Content="Для всех (нужен админ)"/>
              </ComboBox>
            </WrapPanel>
          </Border>
          <TabControl x:Name="TabWg" Grid.Row="2" Background="#0B0E0D" BorderBrush="#1E2622">
            <TabItem Header="  Поиск  ">
              <Grid Margin="10">
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <DockPanel Margin="0,0,0,8">
                  <Button x:Name="BtnSearch" DockPanel.Dock="Right" Style="{StaticResource BtnBase}" Margin="8,0,0,0" Content="Найти"/>
                  <TextBox x:Name="TbSearch" ToolTip="Название программы, например: 7zip, firefox, vlc"/>
                </DockPanel>
                <DataGrid x:Name="GridSearch" Grid.Row="1" Style="{StaticResource DG}">
                  <DataGrid.Columns>
                    <DataGridCheckBoxColumn Header="" Binding="{Binding Sel, UpdateSourceTrigger=PropertyChanged}" Width="36"/>
                    <DataGridTextColumn Header="Программа" Binding="{Binding Name}" IsReadOnly="True" Width="2*"/>
                    <DataGridTextColumn Header="ID (для установки)" Binding="{Binding Id}" IsReadOnly="True" Width="2*"/>
                    <DataGridTextColumn Header="Версия" Binding="{Binding Version}" IsReadOnly="True" Width="110"/>
                    <DataGridTextColumn Header="Источник" Binding="{Binding Source}" IsReadOnly="True" Width="90"/>
                  </DataGrid.Columns>
                </DataGrid>
                <WrapPanel Grid.Row="2" Margin="0,10,0,0">
                  <Button x:Name="BtnInstallSel" Style="{StaticResource BtnGreen}" Content="Установить отмеченные"/>
                  <Button x:Name="BtnDownloadSel" Style="{StaticResource BtnGhost}" Content="Только скачать установщики..."/>
                  <Button x:Name="BtnShowInfo" Style="{StaticResource BtnGhost}" Content="Подробнее о выбранной"/>
                </WrapPanel>
              </Grid>
            </TabItem>
            <TabItem Header="  Каталог (готовые списки)  ">
              <Grid Margin="10">
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <DockPanel Margin="0,0,0,6">
                  <ComboBox x:Name="CmbCat" DockPanel.Dock="Right" Width="300" Margin="8,0,0,0"/>
                  <TextBox x:Name="TbCatFilter" ToolTip="Поиск по названию, ID или описанию"/>
                </DockPanel>
                <WrapPanel Grid.Row="1" Margin="0,0,0,6">
                  <TextBlock Text="Готовые наборы:" VerticalAlignment="Center" Margin="0,0,8,6" Foreground="#8C9A93"/>
                  <Button x:Name="BtnPresetAdmin" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Сисадмин"/>
                  <Button x:Name="BtnPresetDiag" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Диагностика железа"/>
                  <Button x:Name="BtnPresetNet" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Сеть"/>
                  <Button x:Name="BtnPresetLibs" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Библиотеки (VC++, .NET, DirectX)"/>
                  <Button x:Name="BtnPresetDev" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Разработка"/>
                  <Button x:Name="BtnCatClear" Style="{StaticResource BtnGhost}" Padding="10,5" Content="Снять все отметки"/>
                </WrapPanel>
                <DataGrid x:Name="GridCatalog" Grid.Row="2" Style="{StaticResource DG}">
                  <DataGrid.Columns>
                    <DataGridCheckBoxColumn Header="" Binding="{Binding Sel, UpdateSourceTrigger=PropertyChanged}" Width="36"/>
                    <DataGridTextColumn Header="Категория" Binding="{Binding Category}" IsReadOnly="True" Width="190" ElementStyle="{StaticResource Wrap}"/>
                    <DataGridTextColumn Header="ID" Binding="{Binding Id}" IsReadOnly="True" Width="2*" ElementStyle="{StaticResource Wrap}"/>
                    <DataGridTextColumn Header="Программа и назначение" Binding="{Binding Name}" IsReadOnly="True" Width="3*" ElementStyle="{StaticResource Wrap}"/>
                  </DataGrid.Columns>
                </DataGrid>
                <WrapPanel Grid.Row="3" Margin="0,10,0,0">
                  <Button x:Name="BtnCatInstall" Style="{StaticResource BtnGreen}" Content="Установить отмеченные"/>
                  <Button x:Name="BtnCatDownload" Style="{StaticResource BtnGhost}" Content="Только скачать установщики..."/>
                  <TextBlock x:Name="TbCatCount" VerticalAlignment="Center" Margin="8,0,0,6" Foreground="#8C9A93"/>
                </WrapPanel>
              </Grid>
            </TabItem>
            <TabItem Header="  Установленные и обновления  ">
              <Grid Margin="10">
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <WrapPanel Margin="0,0,0,8">
                  <Button x:Name="BtnListInst" Style="{StaticResource BtnBase}" Content="Показать установленные"/>
                  <Button x:Name="BtnListUpg" Style="{StaticResource BtnBase}" Content="Показать доступные обновления"/>
                  <Button x:Name="BtnListReg" Style="{StaticResource BtnBase}" Content="Все программы (из реестра)"/>
                </WrapPanel>
                <DataGrid x:Name="GridInst" Grid.Row="1" Style="{StaticResource DG}">
                  <DataGrid.Columns>
                    <DataGridCheckBoxColumn Header="" Binding="{Binding Sel, UpdateSourceTrigger=PropertyChanged}" Width="36"/>
                    <DataGridTextColumn Header="Программа" Binding="{Binding Name}" IsReadOnly="True" Width="2*"/>
                    <DataGridTextColumn Header="ID" Binding="{Binding Id}" IsReadOnly="True" Width="2*"/>
                    <DataGridTextColumn Header="Версия" Binding="{Binding Version}" IsReadOnly="True" Width="110"/>
                    <DataGridTextColumn Header="Доступно" Binding="{Binding Available}" IsReadOnly="True" Width="110"/>
                    <DataGridTextColumn Header="Источник" Binding="{Binding Source}" IsReadOnly="True" Width="90"/>
                  </DataGrid.Columns>
                </DataGrid>
                <WrapPanel Grid.Row="2" Margin="0,10,0,0">
                  <Button x:Name="BtnUpgSel" Style="{StaticResource BtnGreen}" Content="Обновить отмеченные"/>
                  <Button x:Name="BtnUninstSel" Style="{StaticResource BtnWarn}" Content="Удалить отмеченные"/>
                  <Button x:Name="BtnPinAdd" Style="{StaticResource BtnGhost}" Content="Закрепить версию (не обновлять)" ToolTip="Отмеченные программы не будут предлагаться к обновлению, пока вы сами не снимете закрепление."/>
                  <Button x:Name="BtnPinRemove" Style="{StaticResource BtnGhost}" Content="Снять закрепление"/>
                  <Button x:Name="BtnExport" Style="{StaticResource BtnGhost}" Content="Сохранить список в файл..."/>
                  <Button x:Name="BtnImport" Style="{StaticResource BtnGhost}" Content="Установить всё из файла..."/>
                </WrapPanel>
              </Grid>
            </TabItem>
          </TabControl>
        </Grid>

        <!-- ================= СПРАВОЧНИК ОШИБОК ================= -->
        <Grid x:Name="P_Err" Visibility="Collapsed" Margin="22,16,22,8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <StackPanel Grid.Row="0">
            <TextBlock Style="{StaticResource H1}" Text="Справочник ошибок"/>
            <TextBlock Style="{StaticResource Sub}" Text="Введите код (например, 0x80070005 или 1603) или слово из сообщения. Можно вставить весь текст ошибки в поле внизу - программа найдёт в нём коды."/>
          </StackPanel>
          <DockPanel Grid.Row="1" Margin="0,0,0,8">
            <ComboBox x:Name="CmbErrGroup" DockPanel.Dock="Right" Width="260" Margin="8,0,0,0"/>
            <TextBox x:Name="TbErrFilter" ToolTip="Код или слово"/>
          </DockPanel>
          <DataGrid x:Name="GridErr" Grid.Row="2" Style="{StaticResource DG}" IsReadOnly="True">
            <DataGrid.Columns>
              <DataGridTextColumn Header="Группа" Binding="{Binding Group}" Width="130" ElementStyle="{StaticResource Wrap}"/>
              <DataGridTextColumn Header="Код / сообщение" Binding="{Binding Code}" Width="190" ElementStyle="{StaticResource Wrap}"/>
              <DataGridTextColumn Header="Что значит" Binding="{Binding Meaning}" Width="2*" ElementStyle="{StaticResource Wrap}"/>
              <DataGridTextColumn Header="Что делать" Binding="{Binding Action}" Width="3*" ElementStyle="{StaticResource Wrap}"/>
            </DataGrid.Columns>
          </DataGrid>
          <Border Grid.Row="3" Style="{StaticResource Card}" Margin="0,10,0,0">
            <Grid>
              <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
              <TextBlock Text="Вставьте сюда текст ошибки или вывод команды:" FontWeight="SemiBold" Margin="0,0,0,4"/>
              <TextBox Grid.Row="1" x:Name="TbErrPaste" AcceptsReturn="True" TextWrapping="Wrap" Height="64" VerticalScrollBarVisibility="Auto"/>
              <DockPanel Grid.Row="2" Margin="0,8,0,0">
                <Button x:Name="BtnErrParse" DockPanel.Dock="Left" Style="{StaticResource BtnBase}" Content="Найти коды и подсказки"/>
                <TextBlock x:Name="TbErrResult" TextWrapping="Wrap" VerticalAlignment="Center" Foreground="#B5C2BB"/>
              </DockPanel>
            </Grid>
          </Border>
        </Grid>

        <!-- ================= СЕТЬ (обслуживание других ПК по IP) ================= -->
        <ScrollViewer x:Name="P_Net" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="22,16,22,8">
            <TextBlock Style="{StaticResource H1}" Text="Сетевое обслуживание"/>
            <TextBlock Style="{StaticResource Sub}" Text="Этот компьютер становится главным. На каждом ПК Syswell установится сам, проверит систему, исправит найденное, поставит драйверы и программы, починит печать, проверит диски и пришлёт отчёт сюда. Подходит для класса, офиса или всей школы (сотни ПК, по очереди партиями)."/>
            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Style="{StaticResource Lbl}" Text="1. Компьютеры находятся автоматически при открытии раздела. Чтобы разделить их по кабинетам, напишите в начале строки название группы с двоеточием, например: «Кабинет 12: 192.168.1.10-40»."/>
                <TextBox x:Name="TbNetIps" AcceptsReturn="True" TextWrapping="Wrap" Height="90" VerticalScrollBarVisibility="Auto" Margin="0,4,0,8"/>
                <WrapPanel>
                  <TextBlock Text="Обслужить:" VerticalAlignment="Center" Margin="0,0,8,6"/>
                  <ComboBox x:Name="CbNetGroup" Width="220" Margin="0,0,12,6"/>
                  <Button x:Name="BtnNetScan" Style="{StaticResource BtnBase}" Content="Искать снова" ToolTip="Повторить поиск компьютеров в сети этого ПК."/>
                  <Button x:Name="BtnNetHelp" Style="{StaticResource BtnGhost}" Content="Как подготовить ПК"/>
                </WrapPanel>
                <TextBlock Style="{StaticResource Lbl}" Margin="0,10,0,0" Text="2. Учётная запись администратора, которая подходит ко всем ПК (доменная, например SCHOOL\admin, или одинаковая локальная, например .\Администратор). Пустое поле: вход под текущим пользователем. Пароль запоминается в зашифрованном виде."/>
                <WrapPanel Margin="0,4,0,0">
                  <TextBlock Text="Логин:" VerticalAlignment="Center" Margin="0,0,6,6"/>
                  <TextBox x:Name="TbNetUser" Width="220" Margin="0,0,14,6"/>
                  <TextBlock Text="Пароль:" VerticalAlignment="Center" Margin="0,0,6,6"/>
                  <PasswordBox x:Name="PbNetPass" Width="200" Margin="0,0,0,6"/>
                </WrapPanel>
                <TextBlock Style="{StaticResource Lbl}" Margin="0,10,0,0" Text="3. Что сделать на каждом ПК (диагностика, проверка дисков, инвентаризация и отчёт выполняются всегда)"/>
                <WrapPanel Margin="0,4,0,0">
                  <CheckBox x:Name="ChkNetRepair" IsChecked="True" Margin="0,0,16,6" Content="Исправить Windows (очистка, время, DNS, Защитник, DISM + SFC)"/>
                  <CheckBox x:Name="ChkNetDrivers" IsChecked="True" Margin="0,0,16,6" Content="Установить драйверы из интернета"/>
                  <CheckBox x:Name="ChkNetPrint" IsChecked="True" Margin="0,0,16,6" Content="Починить печать"/>
                  <CheckBox x:Name="ChkNetUpg" IsChecked="False" Margin="0,0,16,6" Content="Обновить все программы (winget)"/>
                </WrapPanel>
                <DockPanel Margin="0,2,0,0">
                  <CheckBox x:Name="ChkNetApps" DockPanel.Dock="Left" VerticalAlignment="Center" IsChecked="False" Margin="0,0,10,6" Content="Установить программы:"/>
                  <TextBox x:Name="TbNetApps" Margin="0,0,0,6" Text="Google.Chrome 7zip.7zip VideoLAN.VLC Adobe.Acrobat.Reader.64-bit" ToolTip="Идентификаторы winget через пробел (их видно в разделе «Программы (winget)»)."/>
                </DockPanel>
                <WrapPanel Margin="0,2,0,0">
                  <CheckBox x:Name="ChkNetWol" IsChecked="False" Margin="0,0,16,6" Content="Сначала включить выключенные ПК (Wake-on-LAN)"/>
                  <CheckBox x:Name="ChkNetOff" IsChecked="False" Margin="0,0,16,6" Content="Выключить ПК после обслуживания"/>
                </WrapPanel>
                <DockPanel Margin="0,2,0,0">
                  <CheckBox x:Name="ChkNetStudent" DockPanel.Dock="Left" VerticalAlignment="Center" IsChecked="False" Margin="0,0,10,6" Content="Ученический режим: убрать с рабочего стола и из загрузок учётных записей"/>
                  <TextBox x:Name="TbNetStudents" Margin="0,0,0,6" Text="ученик*, student*" ToolTip="Имена учётных записей через запятую, можно со звёздочкой. Файлы не удаляются сразу: 14 дней они хранятся в C:\ProgramData\Syswell\cleaned на каждом ПК."/>
                </DockPanel>
                <CheckBox x:Name="ChkNetPrinters" IsChecked="False" Margin="0,4,0,4" Content="Поставить принтер своего кабинета (строки «Группа = IP принтера» или «Группа = \\сервер\принтер», «* = ...» для всех)"/>
                <TextBox x:Name="TbNetPrinters" AcceptsReturn="True" TextWrapping="Wrap" Height="54" VerticalScrollBarVisibility="Auto" Margin="0,0,0,8" Text="Кабинет 12 = 192.168.1.200"/>
                <WrapPanel Margin="0,4,0,0">
                  <TextBlock Text="Обслуживать одновременно не больше" VerticalAlignment="Center" Margin="0,0,8,0"/>
                  <TextBox x:Name="TbNetPar" Width="50" Text="25"/>
                  <TextBlock Text="ПК (остальные ждут своей очереди)" VerticalAlignment="Center" Margin="8,0,0,0"/>
                </WrapPanel>
                <WrapPanel Margin="0,12,0,0">
                  <Button x:Name="BtnNetStart" Style="{StaticResource BtnGreen}" Content="Запустить обслуживание"/>
                  <Button x:Name="BtnNetInstall" Style="{StaticResource BtnBase}" Content="Установить / обновить Syswell на всех ПК" ToolTip="Копирует этот Syswell.exe в C:\Program Files\Syswell на каждом ПК и добавляет ярлык в меню «Пуск»."/>
                  <Button x:Name="BtnNetOpen" Style="{StaticResource BtnGhost}" Content="Папка с отчётами" IsEnabled="False"/>
                  <Button x:Name="BtnNetSummary" Style="{StaticResource BtnGhost}" Content="Сводка" IsEnabled="False"/>
                  <Button x:Name="BtnNetPdf" Style="{StaticResource BtnGhost}" Content="Отчёт для руководства (PDF)" IsEnabled="False" ToolTip="Одна страница для директора: сколько ПК в порядке, что сломано и что нужно купить или заменить."/>
                  <Button x:Name="BtnNetInv" Style="{StaticResource BtnGhost}" Content="Инвентаризация (Excel)" IsEnabled="False"/>
                </WrapPanel>
                <TextBlock Style="{StaticResource Lbl}" Margin="0,14,0,0" Text="Быстрые команды (выделенные в таблице ПК, иначе выбранная группа):"/>
                <WrapPanel Margin="0,4,0,0">
                  <Button x:Name="BtnNetReboot" Style="{StaticResource BtnGhost}" Content="Перезагрузить"/>
                  <Button x:Name="BtnNetOff" Style="{StaticResource BtnGhost}" Content="Выключить"/>
                  <Button x:Name="BtnNetAbort" Style="{StaticResource BtnGhost}" Content="Отменить выключение"/>
                  <TextBox x:Name="TbNetMsg" Width="260" Margin="0,0,8,6" VerticalAlignment="Center" Text="Урок окончен, сохраните работу"/>
                  <Button x:Name="BtnNetMsg" Style="{StaticResource BtnGhost}" Content="Отправить сообщение на экран"/>
                </WrapPanel>
                <WrapPanel Margin="0,8,0,0">
                  <Button x:Name="BtnNetHistory" Style="{StaticResource BtnGhost}" Content="История обслуживания"/>
                  <Button x:Name="BtnNetWeb" Style="{StaticResource BtnGhost}" Content="Включить веб-панель (смотреть с телефона)"/>
                  <TextBlock x:Name="TbNetWeb" VerticalAlignment="Center" Margin="4,0,0,6" Foreground="#3DDC84" TextWrapping="Wrap" Text=""/>
                </WrapPanel>
                <WrapPanel Margin="0,8,0,0">
                  <CheckBox x:Name="ChkNetReports" Margin="0,0,16,6" VerticalAlignment="Center" Content="Принимать сообщения о проблемах от ПК" ToolTip="На каждом ПК в значке Syswell у часов появится «Сообщить о проблеме». Сообщение со снимком экрана придёт сюда и в Telegram."/>
                  <Button x:Name="BtnNetInbox" Style="{StaticResource BtnGhost}" Content="Сообщения о проблемах"/>
                  <TextBlock x:Name="TbNetInbox" VerticalAlignment="Center" Margin="4,0,0,6" Foreground="#F5A524" TextWrapping="Wrap" Text=""/>
                </WrapPanel>
                <TextBlock Style="{StaticResource Lbl}" Margin="0,14,0,0" Text="4. Расписание: Syswell сам откроется на этом ПК и обслужит компьютеры с этими настройками (этот ПК должен быть включён, вход в Windows выполнен)."/>
                <WrapPanel Margin="0,4,0,0">
                  <ComboBox x:Name="CbNetDay" Width="150" SelectedIndex="4" Margin="0,0,8,6">
                    <ComboBoxItem Content="Понедельник" Tag="Monday"/>
                    <ComboBoxItem Content="Вторник" Tag="Tuesday"/>
                    <ComboBoxItem Content="Среда" Tag="Wednesday"/>
                    <ComboBoxItem Content="Четверг" Tag="Thursday"/>
                    <ComboBoxItem Content="Пятница" Tag="Friday"/>
                    <ComboBoxItem Content="Суббота" Tag="Saturday"/>
                    <ComboBoxItem Content="Воскресенье" Tag="Sunday"/>
                    <ComboBoxItem Content="Каждый день" Tag="Daily"/>
                  </ComboBox>
                  <TextBlock Text="в" VerticalAlignment="Center" Margin="0,0,8,6"/>
                  <TextBox x:Name="TbNetTime" Width="60" Text="18:00" Margin="0,0,12,6"/>
                  <Button x:Name="BtnNetSchedule" Style="{StaticResource BtnBase}" Content="Включить расписание"/>
                </WrapPanel>
                <TextBlock x:Name="TbNetSched" Style="{StaticResource Sub}" Text=""/>
                <TextBlock x:Name="TbNetStat" Style="{StaticResource Sub}" Margin="0,8,0,0" Text=""/>
              </StackPanel>
            </Border>
            <Border x:Name="NetProgCard" Style="{StaticResource Card}" Visibility="Collapsed">
              <StackPanel>
                <TextBlock x:Name="TbNetBig" FontSize="22" FontWeight="SemiBold" Foreground="#3DDC84" Text=""/>
                <ProgressBar x:Name="ProgNet" Height="12" Minimum="0" Maximum="100" Margin="0,10,0,10" Foreground="#3DDC84" Background="#1E2622" BorderThickness="0"/>
                <TextBlock x:Name="TbNetNow" Style="{StaticResource Wrap}" Text=""/>
                <TextBlock x:Name="TbNetEta" Style="{StaticResource Wrap}" FontSize="15" Margin="0,6,0,0" Text=""/>
              </StackPanel>
            </Border>
            <DataGrid x:Name="GridNet" Style="{StaticResource DG}" IsReadOnly="True" SelectionMode="Extended" Height="340" Margin="0,4,0,10">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Группа" Binding="{Binding Group}" Width="110"/>
                <DataGridTextColumn Header="IP" Binding="{Binding Ip}" Width="115"/>
                <DataGridTextColumn Header="Компьютер" Binding="{Binding Name}" Width="140"/>
                <DataGridTextColumn Header="Состояние" Binding="{Binding State}" Width="3*"/>
                <DataGridTextColumn Header="Ход" Binding="{Binding Pct}" Width="55"/>
                <DataGridTextColumn Header="Закончит" Binding="{Binding Fin}" Width="75"/>
                <DataGridTextColumn Header="Оценка" Binding="{Binding Score}" Width="65"/>
                <DataGridTextColumn Header="Отчёт" Binding="{Binding Rep}" Width="2*"/>
              </DataGrid.Columns>
            </DataGrid>
            <TextBlock Style="{StaticResource Sub}" Text="Двойной щелчок по строке открывает отчёт этого ПК. На каждом обслуживаемом ПК в углу экрана видно окно Syswell с этапом и оставшимся временем, пользователь может продолжать работу. Полное обслуживание одного ПК занимает 20-60 минут."/>
          </StackPanel>
        </ScrollViewer>

        <!-- ================= WIN+R ================= -->
        <Grid x:Name="P_WinR" Visibility="Collapsed" Margin="22,16,22,8">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <StackPanel Grid.Row="0">
            <TextBlock Style="{StaticResource H1}" Text="Команды Win+R"/>
            <TextBlock Style="{StaticResource Sub}" Text="Выберите команду в списке и нажмите «Запустить» - она откроется так же, как из окна «Выполнить». Команды со значками &lt;...&gt; требуют подстановки своих значений: их можно только скопировать."/>
          </StackPanel>
          <DockPanel Grid.Row="1" Margin="0,0,0,8">
            <ComboBox x:Name="CmbRGroup" DockPanel.Dock="Right" Width="320" Margin="8,0,0,0"/>
            <TextBox x:Name="TbRFilter" ToolTip="Команда или описание"/>
          </DockPanel>
          <DataGrid x:Name="GridWinR" Grid.Row="2" Style="{StaticResource DG}" IsReadOnly="True">
            <DataGrid.Columns>
              <DataGridTextColumn Header="Команда" Binding="{Binding Command}" Width="3*" ElementStyle="{StaticResource Wrap}"/>
              <DataGridTextColumn Header="Что открывает" Binding="{Binding Description}" Width="4*" ElementStyle="{StaticResource Wrap}"/>
              <DataGridTextColumn Header="Раздел" Binding="{Binding Group}" Width="2*" ElementStyle="{StaticResource Wrap}"/>
            </DataGrid.Columns>
          </DataGrid>
          <WrapPanel Grid.Row="3" Margin="0,10,0,0">
            <Button x:Name="BtnRRun" Style="{StaticResource BtnGreen}" Content="Запустить"/>
            <Button x:Name="BtnRAdmin" Style="{StaticResource BtnBase}" Content="Запустить от администратора"/>
            <Button x:Name="BtnRCopy" Style="{StaticResource BtnGhost}" Content="Копировать команду"/>
          </WrapPanel>
        </Grid>
      </Grid>

      <!-- Итог задачи (паутина теперь живёт фоном журнала внизу) -->
      <StackPanel Grid.Row="2">
      <Border x:Name="BorderVerdict" Visibility="Collapsed" Margin="22,0,22,8" Padding="14,10" CornerRadius="8" BorderThickness="1" Background="#0D1A20" BorderBrush="#15803D">
        <StackPanel>
          <TextBlock x:Name="TbVerdict" FontSize="15" FontWeight="SemiBold" TextWrapping="Wrap"/>
          <TextBlock x:Name="TbHints" Margin="0,6,0,0" TextWrapping="Wrap" Foreground="#B5C2BB"/>
          <Button x:Name="BtnUndoLast" Style="{StaticResource BtnGhost}" HorizontalAlignment="Left" Margin="0,10,0,0" Padding="12,5" Visibility="Collapsed" Content="Отменить это действие"/>
        </StackPanel>
      </Border>
      </StackPanel>

      <!-- Журнал -->
      <Border Grid.Row="3" Background="#050706" BorderBrush="#1E2622" BorderThickness="0,1,0,0">
        <Expander x:Name="ExpLog" Header="Журнал выполнения" IsExpanded="True" Margin="14,4,14,6">
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <DockPanel Margin="0,0,0,6">
              <ProgressBar x:Name="Prog" DockPanel.Dock="Right" Width="120" Height="10" IsIndeterminate="False" Visibility="Hidden" Margin="10,0,0,0"/>
              <Button x:Name="BtnStop" DockPanel.Dock="Right" Style="{StaticResource BtnWarn}" Padding="10,3" Margin="10,0,0,0" IsEnabled="False" Content="Остановить"/>
              <Button x:Name="BtnLogFolder" DockPanel.Dock="Right" Style="{StaticResource BtnGhost}" Padding="10,3" Margin="6,0,0,0" Content="Папка журналов"/>
              <Button x:Name="BtnLogCopy" DockPanel.Dock="Right" Style="{StaticResource BtnGhost}" Padding="10,3" Margin="6,0,0,0" Content="Копировать"/>
              <Button x:Name="BtnReport" DockPanel.Dock="Right" Style="{StaticResource BtnGhost}" Padding="10,3" Margin="6,0,0,0" Content="Сообщить об ошибке"/>
              <Button x:Name="BtnLogClear" DockPanel.Dock="Right" Style="{StaticResource BtnGhost}" Padding="10,3" Margin="6,0,0,0" Content="Очистить"/>
              <TextBlock x:Name="TbStatus" VerticalAlignment="Center" Foreground="#8C9A93" Text="Готово к работе."/>
            </DockPanel>
            <!-- Журнал: когда анимация готова, строки показываются паутиной (WebHost), текстовое поле остаётся для копирования и как запасной вид -->
            <Grid Grid.Row="1" Background="#030504" ClipToBounds="True">
              <ContentControl x:Name="WebHost" Focusable="False" Visibility="Collapsed"/>
              <TextBox x:Name="TbLog" Height="200" IsReadOnly="True" FontFamily="Consolas" FontSize="12" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap" Background="Transparent" Foreground="#CFE9DA" BorderThickness="0" Padding="8"/>
            </Grid>
          </Grid>
        </Expander>
      </Border>
    </Grid>
  </Grid>
</Window>
'@

# ------------------------------------------------------------------------------------
#  Окна-сообщения и вопросы Syswell: чёрный фон с анимацией «паутина», «Да» зелёная, «Нет» красная.
#  Заменяют системные MessageBox. Возвращают 'OK', 'Cancel', 'Yes' или 'No' (как MessageBox).
#  Если анимация ещё не скомпилировалась (первые секунды после запуска) - то же окно без неё.
# ------------------------------------------------------------------------------------
$script:SwDlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        SizeToContent="Height" Width="480" ShowInTaskbar="False" FontFamily="Segoe UI">
  <Window.Resources>
    <Style x:Key="SwBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="MinWidth" Value="104"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Margin" Value="10,0,0,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="7" Padding="18,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.7"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#E6EFEA"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border x:Name="Frame" Background="#030504" BorderBrush="#1E3A2A" BorderThickness="1" CornerRadius="12" Margin="12">
    <Border.Effect><DropShadowEffect BlurRadius="18" ShadowDepth="0" Opacity="0.6" Color="Black"/></Border.Effect>
    <Grid ClipToBounds="True">
      <ContentControl x:Name="Web" Opacity="0.75"/>
      <StackPanel Margin="24,18,24,20">
        <TextBlock x:Name="TbDlgTitle" Foreground="#7F9A8B" FontSize="12" Margin="0,0,0,14" TextTrimming="CharacterEllipsis"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border x:Name="IconBd" Width="34" Height="34" CornerRadius="17" BorderThickness="1.5" VerticalAlignment="Top" Margin="0,0,14,0">
            <TextBlock x:Name="TbDlgIcon" FontSize="17" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <TextBlock x:Name="TbDlgText" Grid.Column="1" Foreground="#E6EFEA" FontSize="14" TextWrapping="Wrap" VerticalAlignment="Center" LineHeight="20"/>
        </Grid>
        <StackPanel x:Name="Buttons" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,22,0,0"/>
      </StackPanel>
    </Grid>
  </Border>
</Window>
'@

function Show-SwDialog($owner, [string]$text, [string]$title = '', [string]$buttons = 'OK', [string]$icon = 'Information') {
    if (-not $title) { $title = $script:AppTitle }
    if (-not $title) { $title = 'Syswell' }
    $w = $null; $web = $null
    try {
        $w = [Windows.Markup.XamlReader]::Parse($script:SwDlgXaml)
    } catch {
        # Запасной путь: системное окно, чтобы вопрос не потерялся.
        $r = [System.Windows.MessageBox]::Show($text, $title, $buttons, $icon)
        return [string]$r
    }
    $w.Title = $title
    $w.FindName('TbDlgTitle').Text = $title
    $w.FindName('TbDlgText').Text = $text
    switch ($icon) {
        'Question' { $g = '?'; $c = '#3DDC84' }
        'Warning'  { $g = '!'; $c = '#F5A524' }
        'Error'    { $g = [string][char]0x2716; $c = '#E5484D' }
        default    { $g = 'i'; $c = '#3DDC84' }
    }
    $bc = New-Object System.Windows.Media.BrushConverter
    $ib = $w.FindName('IconBd'); $ib.BorderBrush = $bc.ConvertFromString($c); $ib.Background = $bc.ConvertFromString('#14' + $c.Substring(1))
    $it = $w.FindName('TbDlgIcon'); $it.Text = $g; $it.Foreground = $bc.ConvertFromString($c)

    # Кнопки: положительная зелёная, отрицательная красная.
    $defs = New-Object System.Collections.ArrayList
    if ($buttons -like 'YesNo*') { [void]$defs.Add(@('Yes', 'Да', $true)); [void]$defs.Add(@('No', 'Нет', $false)) }
    elseif ($buttons -eq 'OKCancel') { [void]$defs.Add(@('OK', 'OK', $true)) }
    else { [void]$defs.Add(@('OK', 'OK', $true)) }
    if ($buttons -eq 'YesNoCancel' -or $buttons -eq 'OKCancel') { [void]$defs.Add(@('Cancel', 'Отмена', $false)) }
    $state = @{ Result = $null; Cancel = [string]$defs[$defs.Count - 1][0]; W = $w; Web = $null; First = $null }
    if ($buttons -eq 'OK' -or -not $buttons) { $state.Cancel = 'OK' }
    # Окно модальное; предыдущее состояние сохраняем на случай окна поверх окна.
    $prev = $script:SwDlg; $script:SwDlg = $state
    $panel = $w.FindName('Buttons')
    $style = $w.FindResource('SwBtn')
    foreach ($d in $defs) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $style
        $b.Content = $(if (Get-Command T -ErrorAction SilentlyContinue) { T $d[1] } else { $d[1] })
        $b.Tag = $d[0]
        if ($d[2]) { $b.Background = $bc.ConvertFromString('#1F9D55'); $b.BorderBrush = $bc.ConvertFromString('#2BB866'); $b.IsDefault = $true }
        else { $b.Background = $bc.ConvertFromString('#C0392B'); $b.BorderBrush = $bc.ConvertFromString('#D9534A') }
        if ([string]$d[0] -eq $state.Cancel) { $b.IsCancel = $true }
        $b.Add_Click({ param($s, $e) $script:SwDlg.Result = [string]$s.Tag; [System.Windows.Window]::GetWindow($s).Close() })
        [void]$panel.Children.Add($b)
        if ($null -eq $state.First) { $state.First = $b }
    }

    # Окно двигается мышью за любое место.
    $w.Add_MouseLeftButtonDown({ param($s, $e) try { $s.DragMove() } catch {} })

    # Паутина на фоне (если уже скомпилирована).
    try {
        if ($script:AnimOn -ne $false -and ('SyswellUi.WebView' -as [type])) {
            $web = New-Object SyswellUi.WebView
            $web.AmbientCount = 26
            $web.LinkDistance = 120
            $web.Accent = $bc.ConvertFromString('#3DDC84').Color
            $web.IsHitTestVisible = $false
            $w.FindName('Web').Content = $web
            $web.Start()
            $web.Height = [double]::NaN
            $web.Finish()
        }
    } catch { $web = $null }
    $state.Web = $web
    $w.Add_Closed({ param($s, $e) try { if ($s.Tag -and $s.Tag.Web) { $s.Tag.Web.Stop() } } catch {} })
    $w.Tag = $state
    $w.Add_ContentRendered({ param($s, $e) try { [void]$s.Tag.First.Focus() } catch {} })

    if ($null -eq $owner -and $script:Window -and $script:Window.IsVisible) { $owner = $script:Window }
    if ($owner -is [System.Windows.Window] -and $owner.IsVisible) { $w.Owner = $owner; $w.WindowStartupLocation = 'CenterOwner' }
    else { $w.WindowStartupLocation = 'CenterScreen'; $w.Topmost = $true; $w.ShowInTaskbar = $true }
    try { [void]$w.ShowDialog() } finally { $script:SwDlg = $prev }
    if ($null -eq $state.Result) { $state.Result = $state.Cancel }
    return $state.Result
}

# ------------------------------------------------------------------------------------
#  Загрузка окна
# ------------------------------------------------------------------------------------
$script:SelfPath = $PSCommandPath

# ------------------------------------------------------------------------------------
#  Проверка по расписанию (-ScheduledCheck): без окна, только уведомление с оценкой
# ------------------------------------------------------------------------------------
if ($ScheduledCheck) {
    $bad = 0; $warn = 0; $badTitles = @()
    try {
        $q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $c = [hashtable]::Synchronized(@{ Stop = $false })
        $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
        $rs.SessionStateProxy.SetVariable('IsAdmin', $script:IsAdmin)
        $rs.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        [void]$ps.AddScript($script:WorkerCode).AddArgument(@( (S-Fn 'Invoke-QuickDiag') )).AddArgument($q).AddArgument($c)
        [void]$ps.Invoke()
        $line = $null
        while ($q.TryDequeue([ref]$line)) {
            if (-not $line.StartsWith('@@CHECK|')) { continue }
            $p = $line.Split('|', 5)
            if ($p[1] -eq 'bad') { $bad++; $badTitles += $p[2] } elseif ($p[1] -eq 'warn') { $warn++ }
        }
    } catch {}
    $score = [math]::Max(5, 100 - 15 * $bad - 6 * $warn)
    try { Add-Content -Path $script:LogFile -Value ('[' + (Get-Date).ToString('HH:mm:ss') + '] Проверка по расписанию: ' + $score + ' из 100, проблем ' + $bad + ', замечаний ' + $warn) -Encoding UTF8 } catch {}
    $ni = New-Object System.Windows.Forms.NotifyIcon
    try {
        $bmp = New-Object System.Drawing.Bitmap (New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64)))
        $small = New-Object System.Drawing.Bitmap $bmp, 32, 32
        $ni.Icon = [System.Drawing.Icon]::FromHandle($small.GetHicon())
    } catch { $ni.Icon = [System.Drawing.SystemIcons]::Information }
    $ni.Text = 'Syswell'
    $ni.Visible = $true
    $tipIcon = 'Info'
    if ($bad -gt 0) { $text = 'Найдено проблем: ' + $bad + ' (' + (($badTitles | Select-Object -First 2) -join ', ') + '). Нажмите, чтобы открыть Syswell и исправить.'; $tipIcon = 'Warning' }
    elseif ($warn -gt 0) { $text = 'Серьёзных проблем нет, замечаний: ' + $warn + '. Нажмите, чтобы посмотреть.' }
    else { $text = 'Компьютер в порядке. Следующая проверка через неделю.' }
    try { [void](Send-TgMain ('Syswell, ' + $env:COMPUTERNAME + ': ' + $score + ' из 100. ' + ($text -replace ' Нажмите.*$', ''))) } catch {}
    $script:NiClicked = $false
    $ni.add_BalloonTipClicked({ $script:NiClicked = $true })
    $ni.add_Click({ $script:NiClicked = $true })
    $ni.ShowBalloonTip(15000, ('Syswell: ' + $score + ' из 100'), $text, $tipIcon)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 25 -and -not $script:NiClicked) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 150 }
    $ni.Visible = $false; $ni.Dispose()
    if ($script:NiClicked) {
        if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { Start-Process -FilePath $script:ExePath }
        else { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"') }
    }
    exit 0
}

# ------------------------------------------------------------------------------------
#  Окно хода обслуживания на удалённом ПК (-RemoteView): видно пользователю за этим ПК
# ------------------------------------------------------------------------------------
if ($RemoteView) {
    $stPath = Join-Path $env:ProgramData 'Syswell\reports\status.json'
    $bc = New-Object System.Windows.Media.BrushConverter
    $w = New-Object System.Windows.Window
    $w.Title = 'Syswell: обслуживание компьютера'; $w.WindowStyle = 'None'; $w.ResizeMode = 'NoResize'; $w.Topmost = $true
    $w.Width = 400; $w.SizeToContent = 'Height'; $w.Background = $bc.ConvertFromString('#0B0E0D')
    $w.BorderBrush = $bc.ConvertFromString('#3DDC84'); $w.BorderThickness = 1; $w.ShowInTaskbar = $true
    if ($script:IconB64) { try { $ms = New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64)); $im = New-Object System.Windows.Media.Imaging.BitmapImage; $im.BeginInit(); $im.CacheOption = 'OnLoad'; $im.StreamSource = $ms; $im.EndInit(); $w.Icon = $im } catch {} }
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '18,14,18,14'
    $mk = { param($t, $sz, $col, $wt) $x = New-Object System.Windows.Controls.TextBlock; $x.Text = $t; $x.FontSize = $sz; $x.Foreground = $bc.ConvertFromString($col); $x.TextWrapping = 'Wrap'; $x.FontFamily = 'Segoe UI'; if ($wt) { $x.FontWeight = 'SemiBold' }; $x.Margin = '0,0,0,6'; [void]$sp.Children.Add($x); $x }
    [void](& $mk 'Syswell обслуживает этот компьютер' 16 '#3DDC84' $true)
    $tStage = & $mk 'Подготовка...' 13 '#E6EFEA' $false
    $pb = New-Object System.Windows.Controls.ProgressBar; $pb.Height = 10; $pb.Minimum = 0; $pb.Maximum = 100; $pb.Margin = '0,2,0,8'
    $pb.Foreground = $bc.ConvertFromString('#3DDC84'); $pb.Background = $bc.ConvertFromString('#1E2622'); $pb.BorderThickness = 0; [void]$sp.Children.Add($pb)
    $tEta = & $mk '' 13 '#E6EFEA' $false
    [void](& $mk 'Можно продолжать работу. Пожалуйста, не выключайте компьютер до конца обслуживания.' 12 '#8C9A93' $false)
    $btn = New-Object System.Windows.Controls.Button; $btn.Content = 'Свернуть'; $btn.HorizontalAlignment = 'Right'; $btn.Padding = '12,4,12,4'
    $btn.Add_Click({ $w.WindowState = 'Minimized' }); [void]$sp.Children.Add($btn)
    $w.Content = $sp
    $w.Add_MouseLeftButtonDown({ try { $w.DragMove() } catch {} })
    $w.Add_Loaded({ $wa = [System.Windows.SystemParameters]::WorkArea; $w.Left = $wa.Right - $w.ActualWidth - 16; $w.Top = $wa.Bottom - $w.ActualHeight - 16 })
    $script:RvDoneAt = $null
    $tm = New-Object System.Windows.Threading.DispatcherTimer; $tm.Interval = [TimeSpan]::FromSeconds(3)
    $tm.Add_Tick({
        if ($script:RvDoneAt) { if (((Get-Date) - $script:RvDoneAt).TotalSeconds -gt 60) { $w.Close() }; return }
        try {
            $js = [System.IO.File]::ReadAllText($stPath) | ConvertFrom-Json
            $pb.Value = [double]$js.pct
            if ($js.done) {
                $tStage.Text = 'Обслуживание завершено. Оценка компьютера: ' + $js.score + ' из 100.'
                $tEta.Text = 'Окно закроется само через минуту.'; $script:RvDoneAt = Get-Date
                if ($js.off) { $tEta.Text = 'Компьютер выключится через 10 минут. Чтобы отменить: Win+R, команда shutdown /a.' }
            } else {
                $tStage.Text = 'Сейчас: ' + $js.state + ' (' + $js.pct + '%)'
                $m = [math]::Ceiling([double]$js.eta)
                $tEta.Text = 'Осталось примерно ' + $m + ' мин, закончится около ' + (Get-Date).AddMinutes($m).ToString('HH:mm') + '.'
            }
        } catch {}
    })
    $tm.Start()
    [void]$w.ShowDialog()
    exit 0
}

# ------------------------------------------------------------------------------------
#  Обслуживание по сети (-RemoteJob): запускается на удалённом ПК от имени SYSTEM,
#  без окна. Главный ПК читает C:\ProgramData\Syswell\reports\status.json и забирает отчёт.
# ------------------------------------------------------------------------------------
if ($RemoteJob) {
    $repDir = Join-Path $env:ProgramData 'Syswell\reports'
    [void](New-Item -ItemType Directory -Force -Path $repDir)
    $logPath = Join-Path $repDir 'log.txt'
    $stPath = Join-Path $repDir 'status.json'
    $mac = ''; try { $mac = [string](@(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' } | Sort-Object { $_.ifIndex })[0].MacAddress) } catch {}
    $script:RjState = @{ name = $env:COMPUTERNAME; state = 'Запуск'; pct = 0; score = ''; bad = 0; warn = 0; time = ''; eta = 40; disk = ''; mac = $mac; off = ($Opts -match 'o'); done = $false }
    $script:RjStart = Get-Date
    function Save-RjStatus {
        $script:RjState.time = (Get-Date).ToString('dd.MM.yyyy HH:mm:ss')
        # Оценка оставшегося времени (в минутах): по доле пройденных этапов и уже затраченному времени.
        $el = ((Get-Date) - $script:RjStart).TotalMinutes; $pc = [double]$script:RjState.pct
        if ($pc -ge 100) { $script:RjState.eta = 0 }
        elseif ($el -lt 3 -or $pc -lt 6) { $script:RjState.eta = [math]::Round(40 * (100 - $pc) / 100, 1) }
        else { $script:RjState.eta = [math]::Round([math]::Max(1, $el * (100 - $pc) / $pc), 1) }
        try { [System.IO.File]::WriteAllText($stPath, ($script:RjState | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false)) } catch {}
    }
    Save-RjStatus
    # Окно с ходом обслуживания для пользователя, который сейчас сидит за этим ПК.
    try {
        $va = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '" -RemoteView')
        $vp = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
        $vs = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 5)
        Register-ScheduledTask -TaskName 'Syswell view' -Action $va -Principal $vp -Settings $vs -Force | Out-Null
        Start-ScheduledTask -TaskName 'Syswell view'
    } catch {}
    $steps = @()
    $stepsFor = { param($ids) $r = @(); foreach ($id in $ids) { $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1; if ($a) { $r += @($a.Steps) } }; $r }
    # Сертификат подписи Syswell (если главный ПК его прислал): доверять подписанным файлам Syswell.
    $cerF = Join-Path $env:ProgramData 'Syswell\syswell.cer'
    if (Test-Path -LiteralPath $cerF) { try { [void](& certutil.exe -addstore -f Root $cerF 2>&1); [void](& certutil.exe -addstore -f TrustedPublisher $cerF 2>&1) } catch {} }
    $steps += S-Fn 'Invoke-Stage' @('Диагностика до обслуживания', 5)
    $steps += S-Fn 'Invoke-QuickDiag'
    if ($Opts -match 'r') {
        $steps += S-Fn 'Invoke-Stage' @('Точка восстановления', 12); $steps += $script:RestoreStep
        $steps += S-Fn 'Invoke-Stage' @('Очистка и сеть', 18); $steps += @(& $stepsFor @('temp-clean', 'dns-flush', 'time-sync'))
        $steps += S-Fn 'Invoke-Stage' @('Защитник Windows', 25); $steps += @(& $stepsFor @('defender-update'))
        $steps += S-Fn 'Invoke-Stage' @('Восстановление системных файлов (DISM + SFC)', 40); $steps += @(& $stepsFor @('dism-restore'))
    }
    $steps += S-Fn 'Reset-ChkList'
    if ($Opts -match 'd') { $steps += S-Fn 'Invoke-Stage' @('Драйверы из интернета', 70); $steps += S-Fn 'Invoke-DriverUpdate' }
    if ($Opts -match 'p') { $steps += S-Fn 'Invoke-Stage' @('Принтеры и печать', 80); $steps += S-Fn 'Invoke-PrinterFix' }
    if ($Opts -match 'l') { $steps += S-Fn 'Invoke-Stage' @('Принтер кабинета', 81); $steps += S-Fn 'Invoke-RoomPrinter' }
    if ($Opts -match 's') { $steps += S-Fn 'Invoke-Stage' @('Очистка ученического ПК', 82); $steps += S-Fn 'Invoke-StudentClean' }
    if ($Opts -match '[wu]') { $steps += S-Fn 'Invoke-Stage' @('Установка и обновление программ', 83); $steps += S-Fn 'Invoke-RemoteApps' @($Opts) }
    $steps += S-Fn 'Invoke-Stage' @('Состояние дисков (SMART)', 90); $steps += S-Fn 'Invoke-DiskHealth'
    $steps += S-Fn 'Invoke-Stage' @('Итоговая проверка', 92)
    $steps += S-Fn 'Invoke-QuickDiag'
    $steps += S-Fn 'Invoke-Stage' @('Инвентаризация и отчёт', 97)
    $steps += S-Fn 'Invoke-Inventory' @((Join-Path $repDir 'inventory.json'))
    $steps += S-Fn 'Invoke-MasterReport' @(('Syswell ' + $script:AppVersion), (Join-Path $repDir 'report.html'))
    $q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $c = [hashtable]::Synchronized(@{ Stop = $false })
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $rs.SessionStateProxy.SetVariable('IsAdmin', $true)
    $rs.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:WorkerCode).AddArgument($steps).AddArgument($q).AddArgument($c)
    $h = $ps.BeginInvoke()
    $sw = New-Object System.IO.StreamWriter($logPath, $false, (New-Object System.Text.UTF8Encoding $true))
    $sw.WriteLine('Syswell ' + $script:AppVersion + ': обслуживание ' + $env:COMPUTERNAME + ', начало ' + (Get-Date).ToString('dd.MM.yyyy HH:mm'))
    $lastSave = Get-Date
    $drain = {
        $line = $null
        while ($q.TryDequeue([ref]$line)) {
            if ($line.StartsWith('@@DATA|STAGE|')) { $p = $line.Split('|'); $script:RjState.state = $p[2]; $script:RjState.pct = [int]$p[3]; Save-RjStatus; continue }
            if ($line.StartsWith('@@DATA|DISK|')) { $script:RjState.disk = $line.Substring(12); continue }
            if ($line -eq '@@DATA|RESETCHK') { $script:RjState.bad = 0; $script:RjState.warn = 0; continue }
            if ($line.StartsWith('@@CHECK|')) {
                $p = $line.Split('|', 5)
                if ($p[1] -eq 'bad') { $script:RjState.bad++ } elseif ($p[1] -eq 'warn') { $script:RjState.warn++ }
                $sw.WriteLine('[' + $p[1] + '] ' + $p[2] + $(if ($p.Count -gt 4 -and $p[4]) { ': ' + $p[4] } else { '' }))
                continue
            }
            if ($line.StartsWith('@@VERDICT|')) { $sw.WriteLine('Итог: ' + $line.Substring(10)); continue }
            if ($line.StartsWith('@@')) { continue }
            $sw.WriteLine($line)
        }
    }
    while (-not $h.IsCompleted) {
        & $drain
        if (((Get-Date) - $lastSave).TotalSeconds -gt 20) { $sw.Flush(); Save-RjStatus; $lastSave = Get-Date }
        Start-Sleep -Milliseconds 500
    }
    try { [void]$ps.EndInvoke($h) } catch { $sw.WriteLine('Внутренняя ошибка: ' + $_.Exception.Message) }
    & $drain
    try { $ps.Dispose(); $rs.Close() } catch {}
    $sw.WriteLine('Конец: ' + (Get-Date).ToString('dd.MM.yyyy HH:mm')); $sw.Close()
    $script:RjState.score = [string]([math]::Max(5, 100 - 15 * $script:RjState.bad - 6 * $script:RjState.warn))
    $script:RjState.state = 'Готово'; $script:RjState.pct = 100; $script:RjState.done = $true
    Save-RjStatus
    if ($Opts -match 'o') { try { & shutdown.exe /s /t 600 /c 'Syswell закончил обслуживание. Компьютер выключится через 10 минут. Чтобы отменить: Win+R, shutdown /a' } catch {} }
    exit 0
}

# ------------------------------------------------------------------------------------
#  Удаление программы (-Uninstall, из «Параметры > Приложения»)
# ------------------------------------------------------------------------------------
if ($Uninstall) {
    $r = (Show-SwDialog $null 'Удалить Syswell с этого компьютера? Ярлыки, автозапуск и задания по расписанию тоже будут удалены.' 'Syswell' 'YesNo' 'Question')
    if ($r -ne 'Yes') { exit 0 }
    $inst = Join-Path $env:LOCALAPPDATA 'Programs\Syswell'
    foreach ($l in @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Syswell.lnk'), (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Syswell.lnk'))) { Remove-Item -LiteralPath $l -Force -ErrorAction SilentlyContinue }
    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Syswell tray' -ErrorAction SilentlyContinue
    Remove-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Syswell' -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($tn in 'Syswell weekly check', 'Syswell network') { try { Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction Stop } catch {} }
    Get-Process -Name Syswell -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c timeout /t 3 /nobreak >nul & rd /s /q "' + $inst + '" & rd /s /q "' + (Join-Path $env:LOCALAPPDATA 'Syswell\app') + '"') -WindowStyle Hidden
    [void](Show-SwDialog $null 'Syswell удалён. Настройки остались в %LOCALAPPDATA%\Syswell (их можно удалить вручную).' 'Syswell')
    exit 0
}

# ------------------------------------------------------------------------------------
#  Значок у часов (-Tray): тихо следит за ПК и предупреждает о проблемах
# ------------------------------------------------------------------------------------
if ($Tray) {
    $script:TrayMutex = New-Object System.Threading.Mutex($false, 'Local\SyswellTray')
    if (-not $script:TrayMutex.WaitOne(0)) { exit 0 }
    $ni = New-Object System.Windows.Forms.NotifyIcon
    try {
        $bmp = New-Object System.Drawing.Bitmap (New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64)))
        $ni.Icon = [System.Drawing.Icon]::FromHandle((New-Object System.Drawing.Bitmap $bmp, 32, 32).GetHicon())
    } catch { $ni.Icon = [System.Drawing.SystemIcons]::Information }
    $ni.Text = 'Syswell: слежу за компьютером'
    $script:TrayShown = @{}
    $openApp = {
        if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { Start-Process -FilePath $script:ExePath }
        else { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"') }
    }
    $warn = {
        param($key, $title, $text, $icon)
        $t = $script:TrayShown[$key]
        if ($t -and ((Get-Date) - $t).TotalHours -lt 12) { return }
        $script:TrayShown[$key] = Get-Date
        $ni.ShowBalloonTip(15000, $title, $text, $icon)
    }
    $check = {
        param([bool]$manual)
        $found = 0
        try {
            $sd = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop
            $tot = $sd.Used + $sd.Free
            if ($tot -gt 0 -and ($sd.Free -lt 5GB -or $sd.Free / $tot -lt 0.07)) { $found++; & $warn 'disk' 'Syswell: мало места' ('На диске ' + $env:SystemDrive + ' осталось ' + [math]::Round($sd.Free / 1GB, 1) + ' ГБ. Откройте Syswell и нажмите «Очистка диска».') 'Warning' }
        } catch {}
        try { foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.HealthStatus -ne 'Healthy' })) { $found++; & $warn ('pd' + $d.DeviceId) 'Syswell: диск неисправен' ('Диск «' + $d.FriendlyName + '» в состоянии ' + $d.HealthStatus + '. Срочно сохраните важные файлы (Syswell Pro, плитка «Копия моих файлов»).') 'Error' } } catch {}
        try {
            $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
            $used = 1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize
            if ($used -gt 0.93) { $found++; & $warn 'ram' 'Syswell: не хватает памяти' ('Занято ' + [int]($used * 100) + '% оперативной памяти. Закройте лишние программы или вкладки браузера.') 'Warning' }
            $up = (Get-Date) - $os.LastBootUpTime
            if ($up.TotalDays -gt 14) { $found++; & $warn 'up' 'Syswell: пора перезагрузить' ('Компьютер работает без перезагрузки ' + [int]$up.TotalDays + ' дней. Перезагрузка ускорит работу и установит обновления.') 'Info' }
        } catch {}
        try {
            $tz = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | ForEach-Object { ($_.CurrentTemperature / 10) - 273.15 })
            $mx = ($tz | Measure-Object -Maximum).Maximum
            if ($mx -gt 90 -and $mx -lt 130) { $found++; & $warn 'temp' 'Syswell: перегрев' ('Температура ' + [int]$mx + ' °C. Проверьте, что вентиляционные отверстия не закрыты, и почистите ПК от пыли.') 'Warning' }
        } catch {}
        if ($manual -and $found -eq 0) { $ni.ShowBalloonTip(6000, 'Syswell', 'Всё в порядке: места достаточно, диски здоровы, память и температура в норме.', 'Info') }
    }
    # «Сообщить о проблеме»: снимок экрана, короткая диагностика и текст уходят на главный ПК (и в Telegram, если он настроен).
    $snap = {
        try {
            $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
            $full = New-Object System.Drawing.Bitmap $vs.Width, $vs.Height
            $g = [System.Drawing.Graphics]::FromImage($full); $g.CopyFromScreen($vs.Left, $vs.Top, 0, 0, $full.Size); $g.Dispose()
            $w = [math]::Min(1280, $vs.Width); $hh = [int]($vs.Height * $w / $vs.Width)
            $sm = New-Object System.Drawing.Bitmap $full, $w, $hh; $full.Dispose()
            $jc = @([System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' })[0]
            $ep = New-Object System.Drawing.Imaging.EncoderParameters 1
            $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]60)
            $ms = New-Object System.IO.MemoryStream; $sm.Save($ms, $jc, $ep); $sm.Dispose()
            return [Convert]::ToBase64String($ms.ToArray())
        } catch { return '' }
    }
    $quickDiag = {
        $d = [ordered]@{}
        try { $sd = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop; $d['Свободно на ' + $env:SystemDrive] = [string][math]::Round($sd.Free / 1GB, 1) + ' ГБ' } catch {}
        try {
            $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
            $d['Память занята'] = [string][int]((1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize) * 100) + '%'
            $d['Без перезагрузки'] = [string][math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1) + ' ч'
        } catch {}
        try { $d['Процессор загружен'] = [string](@(Get-CimInstance Win32_Processor -ErrorAction Stop)[0].LoadPercentage) + '%' } catch {}
        try { $d['Больше всего памяти'] = (@(Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 3) | ForEach-Object { $_.ProcessName + ' ' + [int]($_.WorkingSet64 / 1MB) + ' МБ' }) -join ', ' } catch {}
        try { $d['Интернет'] = $(if (Test-Connection -ComputerName 1.1.1.1 -Count 1 -Quiet -ErrorAction Stop) { 'есть' } else { 'нет' }) } catch {}
        return $d
    }
    $sendReport = {
        param($o)
        $json = $o | ConvertTo-Json -Depth 4 -Compress
        $mf = Join-Path $env:ProgramData 'Syswell\master.json'
        if (Test-Path -LiteralPath $mf) {
            try {
                $m = [System.IO.File]::ReadAllText($mf) | ConvertFrom-Json
                $rq = [System.Net.HttpWebRequest]::Create([string]$m.url + '?k=' + [string]$m.key)
                $rq.Method = 'POST'; $rq.ContentType = 'application/json; charset=utf-8'; $rq.Timeout = 20000; $rq.Proxy = $null
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($json); $rq.ContentLength = $bytes.Length
                $st = $rq.GetRequestStream(); $st.Write($bytes, 0, $bytes.Length); $st.Close()
                $rp = $rq.GetResponse(); $rp.Close()
                return 'sent'
            } catch {}
        }
        if ((Send-TgMain ('Syswell: проблема на ПК ' + $o.pc + ' (' + $o.user + ')' + "`n" + $o.text)) -eq 'ok') { return 'tg' }
        # Не дошло: сохраняем, главный ПК заберёт сообщение при следующем обслуживании.
        foreach ($dir in @((Join-Path $env:ProgramData 'Syswell\inbox'), (Join-Path $env:LOCALAPPDATA 'Syswell\inbox'))) {
            try { [void](New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop); [System.IO.File]::WriteAllText((Join-Path $dir ((Get-Date).ToString('yyyyMMdd-HHmmss') + '_' + $o.pc + '.json')), $json, (New-Object System.Text.UTF8Encoding $false)); return 'saved' } catch {}
        }
        return 'fail'
    }
    $reportForm = {
        $img = & $snap
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Syswell: сообщить о проблеме'; $f.Width = 480; $f.Height = 340; $f.StartPosition = 'CenterScreen'; $f.TopMost = $true
        $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.Font = New-Object System.Drawing.Font('Segoe UI', 10)
        $l = New-Object System.Windows.Forms.Label; $l.Text = 'Что случилось? Например: «не печатает принтер», «нет интернета», «не открывается Word».'; $l.SetBounds(14, 12, 440, 42)
        $tb = New-Object System.Windows.Forms.TextBox; $tb.Multiline = $true; $tb.ScrollBars = 'Vertical'; $tb.SetBounds(14, 56, 436, 130)
        $cb = New-Object System.Windows.Forms.CheckBox; $cb.Text = 'Приложить снимок экрана (увидит только ответственный за компьютеры)'; $cb.Checked = [bool]$img; $cb.Enabled = [bool]$img; $cb.SetBounds(14, 194, 440, 40)
        $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Отправить'; $ok.SetBounds(246, 246, 100, 34)
        $no = New-Object System.Windows.Forms.Button; $no.Text = 'Отмена'; $no.SetBounds(352, 246, 98, 34); $no.DialogResult = 'Cancel'
        $ok.add_Click({ if (-not $tb.Text.Trim()) { $tb.Focus(); return }; $f.DialogResult = 'OK'; $f.Close() })
        $f.Controls.AddRange(@($l, $tb, $cb, $ok, $no)); $f.AcceptButton = $null; $f.CancelButton = $no
        if ($f.ShowDialog() -ne 'OK') { return }
        $o = [ordered]@{ pc = $env:COMPUTERNAME; user = $env:USERNAME; time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); text = $tb.Text.Trim(); diag = (& $quickDiag); img = $(if ($cb.Checked) { $img } else { '' }) }
        $r = & $sendReport $o
        switch ($r) {
            'sent' { $ni.ShowBalloonTip(8000, 'Syswell', 'Сообщение отправлено ответственному за компьютеры. Спасибо!', 'Info') }
            'tg' { $ni.ShowBalloonTip(8000, 'Syswell', 'Сообщение отправлено в Telegram. Спасибо!', 'Info') }
            'saved' { $ni.ShowBalloonTip(10000, 'Syswell', 'Главный компьютер сейчас недоступен. Сообщение сохранено и будет передано при следующем обслуживании.', 'Warning') }
            default { $ni.ShowBalloonTip(10000, 'Syswell', 'Не удалось отправить сообщение. Расскажите о проблеме ответственному за компьютеры.', 'Warning') }
        }
    }
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    [void]$menu.Items.Add('Сообщить о проблеме...', $null, { & $reportForm })
    [void]$menu.Items.Add('Открыть Syswell', $null, { & $openApp })
    [void]$menu.Items.Add('Проверить сейчас', $null, { $script:TrayShown = @{}; & $check $true })
    [void]$menu.Items.Add('Не следить (убрать значок)', $null, { Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Syswell tray' -ErrorAction SilentlyContinue; $ni.Visible = $false; [System.Windows.Forms.Application]::Exit() })
    [void]$menu.Items.Add('Выход', $null, { $ni.Visible = $false; [System.Windows.Forms.Application]::Exit() })
    $ni.ContextMenuStrip = $menu
    $ni.add_DoubleClick({ & $openApp })
    $ni.add_BalloonTipClicked({ & $openApp })
    $ni.Visible = $true
    $tm = New-Object System.Windows.Forms.Timer; $tm.Interval = 60000
    $script:TrayTicks = 0
    $tm.add_Tick({ $script:TrayTicks++; if ($script:TrayTicks -eq 1 -or $script:TrayTicks % 10 -eq 0) { & $check $false } })
    $tm.Start()
    [System.Windows.Forms.Application]::Run()
    $ni.Visible = $false; $ni.Dispose()
    exit 0
}
# ------------------------------------------------------------------------------------
#  Тема (тёмная / светлая) и язык интерфейса (RU / KZ / EN): применяются к окну до его загрузки
# ------------------------------------------------------------------------------------
$script:UiCfg = Get-Cfg
$script:Theme = [string]$script:UiCfg['Theme']; if ($script:Theme -ne 'light') { $script:Theme = 'dark' }
$script:Lang = [string]$script:UiCfg['Lang']; if ($script:Lang -notin 'en', 'kk') { $script:Lang = 'ru' }
$script:LightMap = New-Object 'System.Collections.Generic.Dictionary[string,string]'
foreach ($pair in @(
    '#000000=#F3F6F4', '#050706=#E8EEEA', '#0B0E0D=#F7FAF8', '#111513=#FFFFFF', '#0D1210=#F3F7F4', '#111A15=#FFFFFF',
    '#16201B=#E3EBE6', '#0F1A14=#E1EDE6', '#0F2A1B=#D3EFDF', '#1D4A31=#9AD3B1', '#1E2622=#D2DCD6', '#1A211D=#DAE3DD',
    '#2A3530=#C3CFC8', '#E6EFEA=#13201A', '#CFE9DA=#1B3427', '#8C9A93=#56655E', '#A9B8B0=#4A5952', '#B5C2BB=#47564F',
    '#C9D4CE=#3B4942', '#7E8C85=#65736C', '#6E7C75=#66746D', '#3DDC84=#138A4A', '#4BE38A=#17944F', '#F87171=#C62828',
    '#F5A524=#A86400', '#241806=#FFF2D9', '#5C3A0E=#E5C285', '#F5C27A=#7A4800', '#0D1A20=#E8F5EE', '#0C1A12=#E1F2E8',
    '#2A0F0F=#FDEAEA', '#0C1F14=#E1F2E8', '#A3E635=#5E8F0A', '#22D3EE=#0E8FA6', '#38BDF8=#0B7FB8', '#0EA5E9=#0B7FB8')) {
    $kv = $pair.Split('='); $script:LightMap[$kv[0]] = $kv[1]
}
function Get-ThemeColor([string]$hex) {
    if ($script:Theme -eq 'light') { $k = $hex.ToUpperInvariant(); if ($script:LightMap.ContainsKey($k)) { return $script:LightMap[$k] } }
    return $hex
}
if ($script:Theme -eq 'light') {
    $script:Xaml = [regex]::Replace($script:Xaml, '#[0-9A-Fa-f]{6}\b', [System.Text.RegularExpressions.MatchEvaluator] { param($m) Get-ThemeColor $m.Value })
}
$script:Tr = New-Object 'System.Collections.Generic.Dictionary[string,string]'
if ($script:Lang -ne 'ru') {
    try { $lj = $script:LangJson | ConvertFrom-Json; foreach ($p in $lj.($script:Lang).PSObject.Properties) { $script:Tr[$p.Name] = [string]$p.Value } } catch {}
    $script:Xaml = [regex]::Replace($script:Xaml, '\b(Text|Content|Header|Title|ToolTip)="([^"]*)"', [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        $v = $m.Groups[2].Value
        if ($script:Tr.ContainsKey($v)) { return ($m.Groups[1].Value + '="' + $script:Tr[$v] + '"') }
        return $m.Value
    })
}
function T([string]$s) { if ($script:Tr.ContainsKey($s)) { return $script:Tr[$s] }; return $s }
# Названия и описания действий (раздел «Исправление Windows» и кнопки «Исправить»).
if ($script:Lang -ne 'ru') {
    try {
        $at = ($script:LangJson | ConvertFrom-Json).('actions_' + $script:Lang)
        foreach ($a in $script:Actions) {
            $tt = $at.([string]$a.Id)
            if ($tt) { $a.Title = [string]$tt[0]; $a.Desc = [string]$tt[1] }
            if ($script:Tr.ContainsKey([string]$a.Group)) { $a.Group = $script:Tr[[string]$a.Group] }
        }
    } catch {}
}

[xml]$xamlDoc = $script:Xaml
$xmlReader = New-Object System.Xml.XmlNodeReader $xamlDoc
# Своя группа на панели задач: без этого Windows показывает значок powershell.exe, а не Syswell.
try {
    Add-Type -Namespace Syswell -Name Shell -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);' -ErrorAction Stop
    [void][Syswell.Shell]::SetCurrentProcessExplicitAppUserModelID('Syswell.App')
} catch {}
$script:Window = [Windows.Markup.XamlReader]::Load($xmlReader)
$script:UI = @{}
foreach ($m in [regex]::Matches($script:Xaml, 'x:Name="([^"]+)"')) {
    $nm = $m.Groups[1].Value
    $script:UI[$nm] = $script:Window.FindName($nm)
}
$script:BC = New-Object System.Windows.Media.BrushConverter

# Иконка окна и логотип в левом меню (картинка встроена в программу при сборке).
if ($script:IconB64) {
    try {
        $iconStream = New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64))
        $iconImg = New-Object System.Windows.Media.Imaging.BitmapImage
        $iconImg.BeginInit(); $iconImg.CacheOption = 'OnLoad'; $iconImg.StreamSource = $iconStream; $iconImg.EndInit(); $iconImg.Freeze()
        $script:Window.Icon = $iconImg
        $script:UI.ImgLogo.Source = $iconImg
    } catch {}
}
function Br([string]$hex) { return $script:BC.ConvertFromString((Get-ThemeColor $hex)) }

# ------------------------------------------------------------------------------------
#  Общие помощники интерфейса
# ------------------------------------------------------------------------------------
function Show-Msg([string]$text, [string]$title = '', [string]$icon = 'Information') {
    if (-not $title) { $title = $script:AppTitle }
    [void](Show-SwDialog $script:Window $text $title 'OK' $icon)
}
function Confirm-Msg([string]$text, [string]$title = '') {
    if (-not $title) { $title = $script:AppTitle }
    $r = (Show-SwDialog $script:Window $text $title 'OKCancel' 'Warning')
    return ($r -eq 'OK')
}
function Append-Log([string]$text) {
    $tb = $script:UI.TbLog
    $tb.AppendText($text + "`r`n")
    if ($tb.Text.Length -gt 400000) { $tb.Text = $tb.Text.Substring(200000) }
    $tb.ScrollToEnd()
    if ($script:WebView) { try { $script:WebView.AddNode($text) } catch {} }
    try { Add-Content -Path $script:LogFile -Value ('[' + (Get-Date).ToString('HH:mm:ss') + '] ' + $text) -Encoding UTF8 } catch {}
}
function Set-Status([string]$text) { $script:UI.TbStatus.Text = $text }
function Show-Verdict([string]$level, [string]$text, [string]$hints) {
    $ui = $script:UI
    if ($script:Voice) { try { Speak-Text $text } catch {} }
    switch ($level) {
        'ok'   { $bg = '#0C1F14'; $br = '#3DDC84'; $icon = [string][char]0x2714 + ' ' }
        'warn' { $bg = '#241806'; $br = '#F5A524'; $icon = [string][char]0x26A0 + ' ' }
        'bad'  { $bg = '#2A0F0F'; $br = '#F87171'; $icon = [string][char]0x2716 + ' ' }
        default { $bg = '#0D1A20'; $br = '#38BDF8'; $icon = [string][char]0x2139 + ' ' }
    }
    $ui.BorderVerdict.Background = Br $bg
    $ui.BorderVerdict.BorderBrush = Br $br
    $ui.TbVerdict.Text = $icon + $text
    $ui.TbVerdict.Foreground = Br $br
    $ui.TbHints.Text = $hints
    if ($hints) { $ui.TbHints.Visibility = 'Visible' } else { $ui.TbHints.Visibility = 'Collapsed' }
    $ui.BorderVerdict.Visibility = 'Visible'
}
function Hide-Verdict { $script:UI.BorderVerdict.Visibility = 'Collapsed' }

function Restart-AsAdmin([bool]$Pro = $false) {
    try {
        # conhost.exe --headless: без окна консоли (в Windows 11 иначе остаётся висеть окно Терминала).
        $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '"'
        if ($script:ExePath) { $argLine += ' -ExePath "' + $script:ExePath + '"' }
        # Режим Pro всегда работает с правами администратора; простой режим сохраняется, если перезапуск был из него.
        if ($Pro -or $script:Mode -eq 'pro') { $argLine += ' -StartPro' }
        Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine -Verb RunAs
        $script:Window.Close()
    } catch {
        Show-Msg 'Запуск от имени администратора отменён.' '' 'Warning'
    }
}

function Open-Win([string]$cmd) {
    try { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless cmd.exe /c start "" ' + $cmd) -WindowStyle Hidden -WorkingDirectory $env:USERPROFILE }
    catch { Show-Msg ('Не удалось открыть: ' + $cmd + "`r`n" + $_.Exception.Message) '' 'Warning' }
}

# ------------------------------------------------------------------------------------
#  Справочник ошибок: подсказки по найденным кодам
# ------------------------------------------------------------------------------------
#  Запуск задач в фоне
# ------------------------------------------------------------------------------------
$script:dtChecks = New-DT -Names @('Level', 'Title', 'Details', 'Brush', 'ActionId', 'ActionLabel', 'ActionVis')
$script:UI.LbChecks.ItemsSource = $script:dtChecks.DefaultView
$script:UI.LbChecksSimple.ItemsSource = $script:dtChecks.DefaultView

function Add-CheckRow([string]$lvl, [string]$title, [string]$details, [string]$actionId = '') {
    switch ($lvl) { 'ok' { $brush = '#3DDC84' } 'warn' { $brush = '#F5A524' } 'bad' { $brush = '#F87171' } default { $brush = '#7E8C85' } }
    $label = ''; $vis = 'Collapsed'
    if ($actionId) {
        $vis = 'Visible'
        $label = if ($actionId.StartsWith('nav:')) { 'Перейти' } else { 'Исправить' }
    }
    $r = $script:dtChecks.NewRow()
    $r['Level'] = $lvl; $r['Title'] = $title; $r['Details'] = $details; $r['Brush'] = $brush
    $r['ActionId'] = $actionId; $r['ActionLabel'] = $label; $r['ActionVis'] = $vis
    [void]$script:dtChecks.Rows.Add($r)
}

function Process-Line([string]$s) {
    $j = $script:Job
    if ($s.StartsWith('@@UNDO|')) {
        # У этого тега всё после первого "|" - произвольный код PowerShell, который может содержать
        # свои собственные "|" (например, Get-X | Where-Object), поэтому Split здесь не используется.
        $j.UndoCode = $s.Substring(7)
        return
    }
    if ($s.StartsWith('@@DATA|')) { [void]$j.Data.Add($s.Substring(7)); if ($script:DataHook) { try { & $script:DataHook $s.Substring(7); Update-WebState } catch {} }; return }
    if ($s.StartsWith('@@')) {
        $p = $s.Split('|', 5)
        switch ($p[0]) {
            '@@CHECK'   { $aid = ''; $d = ''; if ($p.Count -gt 3) { $aid = $p[3] }; if ($p.Count -gt 4) { $d = $p[4] }; Add-CheckRow $p[1] $p[2] $d $aid }
            '@@VERDICT' { $j.Verdict = @{ Level = $p[1]; Text = $p[2] } }
            '@@EXIT'    { [void]$j.Exits.Add(@{ Code = [int]$p[1]; File = $p[2] }) }
        }
        return
    }
    [void]$j.Text.AppendLine($s)
    Append-Log $s
}

# ------------------------------------------------------------------------------------
#  Анимация «паутина» (src/web/SyswellWeb.cs): компилируется в фоне, чтобы не тормозить запуск.
#  Если ещё не готова или не скомпилировалась - просто нет анимации, работа идёт как обычно.
# ------------------------------------------------------------------------------------
$script:WebView = $null
try {
    $script:WebRs = [runspacefactory]::CreateRunspace(); $script:WebRs.Open()
    $script:WebPs = [powershell]::Create(); $script:WebPs.Runspace = $script:WebRs
    [void]$script:WebPs.AddScript({ param($code) Add-Type -TypeDefinition $code -ReferencedAssemblies PresentationCore, PresentationFramework, WindowsBase, System.Xaml -ErrorAction Stop }).AddArgument($script:WebCs)
    $script:WebH = $script:WebPs.BeginInvoke()
} catch {}
# Журнал-паутина: создаётся, как только анимация скомпилировалась; уже написанные строки переносятся в неё.
$script:AnimOn = ($script:UiCfg['Anim'] -ne $false)
function Enable-WebLog {
    if ($null -ne $script:WebView -or -not $script:AnimOn) { return }
    if (-not ('SyswellUi.WebView' -as [type])) { return }
    try {
        $v = New-Object SyswellUi.WebView
        # Высота журнала растёт со строками: короткая проверка - низкая полоса, длинная задача - до 230 px, дальше прокрутка.
        $v.LogMode = $true; $v.Fill = $false; $v.MinH = 96; $v.MaxH = 230; $v.Height = 96
        $v.Top = 16; $v.MaxSteps = 3000
        $v.Accent = (Br '#3DDC84').Color
        $v.TextColor = (Br '#E6EFEA').Color
        $script:UI.WebHost.Content = $v
        foreach ($line in ($script:UI.TbLog.Text -split "`r?`n")) { $v.AddNode($line) }
        $v.Start(); $v.Finish()
        $script:WebView = $v
        $script:UI.WebHost.Visibility = 'Visible'
        $script:UI.TbLog.Visibility = 'Collapsed'
    } catch { $script:WebView = $null }
}
# Отдельный журнал-паутина для других окон (например, сетевая установка Windows).
# Возвращает @{ Host = элемент для окна; Add = { param($line) } }. Если анимация не готова - обычное текстовое поле.
function New-WebLogBox([double]$height, [string[]]$lines) {
    $g = New-Object System.Windows.Controls.Grid
    $g.Height = $height; $g.Background = Br '#030504'; $g.ClipToBounds = $true
    $box = @{ Host = $g; View = $null; Tb = $null }
    if ($script:AnimOn -and ('SyswellUi.WebView' -as [type])) {
        try {
            $v = New-Object SyswellUi.WebView
            $v.LogMode = $true; $v.Fill = $true; $v.Height = [double]::NaN; $v.Top = 16; $v.MaxSteps = 3000
            $v.Accent = (Br '#3DDC84').Color; $v.TextColor = (Br '#E6EFEA').Color
            foreach ($l in $lines) { $v.AddNode([string]$l) }
            [void]$g.Children.Add($v); $v.Start(); $v.Finish()
            $g.Add_Unloaded({ param($s, $e) foreach ($c in $s.Children) { try { $c.Stop() } catch {} } })
            $box.View = $v
            return $box
        } catch { $g.Children.Clear() }
    }
    $tb = New-Object System.Windows.Controls.TextBox
    $tb.IsReadOnly = $true; $tb.VerticalScrollBarVisibility = 'Auto'; $tb.TextWrapping = 'Wrap'; $tb.FontFamily = 'Consolas'; $tb.FontSize = 12
    $tb.Background = Br '#030504'; $tb.Foreground = Br '#CFE9DA'; $tb.BorderThickness = 0; $tb.Padding = 8
    $tb.Text = ($lines -join "`r`n"); if ($lines.Count) { $tb.AppendText("`r`n") }
    [void]$g.Children.Add($tb); $box.Tb = $tb
    return $box
}
function Add-WebLogLine($box, [string]$line) {
    if ($null -eq $box) { return }
    try {
        if ($box.View) { $box.View.AddNode($line) }
        elseif ($box.Tb) { $box.Tb.AppendText($line + "`r`n"); $box.Tb.ScrollToEnd() }
    } catch {}
}
function Start-WebAnim([string]$title) {
    Enable-WebLog
    try { if ($script:WebView) { $script:WebView.Start() } } catch {}
}
function Finish-WebAnim([string]$title) {
    try { if ($script:WebView) { $script:WebView.Finish() } } catch {}
}
function Stop-WebAnim {
    try { if ($script:WebView) { $script:WebView.Stop() } } catch {}
}
$script:WebBoot = New-Object System.Windows.Threading.DispatcherTimer
$script:WebBoot.Interval = [TimeSpan]::FromMilliseconds(500)
$script:WebBoot.Add_Tick({
    if ('SyswellUi.WebView' -as [type]) { $script:WebBoot.Stop(); Enable-WebLog }
    elseif ($script:WebH -and $script:WebH.IsCompleted) { $script:WebBoot.Stop() }
})
if ($script:AnimOn) { $script:WebBoot.Start() }
# Свёрнутое окно не рисует паутину.
$script:Window.Add_StateChanged({
    if (-not $script:WebView) { return }
    try { if ($script:Window.WindowState -eq 'Minimized') { $script:WebView.Pause() } else { $script:WebView.Resume() } } catch {}
})

function Complete-Job {
    $j = $script:Job
    $ui = $script:UI
    try { [void]$j.PS.EndInvoke($j.Handle) } catch { Append-Log ('Внутренняя ошибка: ' + $_.Exception.Message) }
    foreach ($er in $j.PS.Streams.Error) { Append-Log ('! ' + $er.ToString()) }
    try { $j.PS.Dispose(); $j.RS.Close(); $j.RS.Dispose() } catch {}
    $j.Done = $true
    $script:Timer.Stop()
    $ui.Prog.IsIndeterminate = $false
    $ui.Prog.Visibility = 'Hidden'
    Finish-WebAnim $j.Title
    $ui.BtnStop.IsEnabled = $false
    Set-Status 'Готово.'
    $text = $j.Text.ToString()
    $v = $j.Verdict
    if ($null -eq $v -and -not $j.SkipVerdict) { $v = Get-Verdict -id $j.ActionId -text $text -exits $j.Exits -IsAdmin $script:IsAdmin }
    if ($null -ne $v) {
        $hints = ''
        if ($v.Level -ne 'ok') {
            $h = @(Find-ErrorHints $text 4)
            if ($h.Count -gt 0) { $hints = 'Подсказки из справочника:' + "`r`n" + ($h -join "`r`n") }
        }
        Show-Verdict $v.Level $v.Text $hints
    }
    if ($j.UndoCode -and ($null -eq $v -or $v.Level -ne 'bad')) {
        $script:LastUndo = @{ Code = $j.UndoCode; Title = $j.Title; NeedAdmin = $j.NeedAdmin }
        $ui.BtnUndoLast.Content = 'Отменить это действие (' + $j.Title + ')'
        $ui.BtnUndoLast.Visibility = 'Visible'
    } else {
        $script:LastUndo = $null
        $ui.BtnUndoLast.Visibility = 'Collapsed'
    }
    Append-Log ('=== Завершено: ' + $j.Title + ' ===')
    if ($null -ne $j.OnDone) {
        try { & $j.OnDone $text $j.Exits } catch { Append-Log ('Ошибка обработки результата: ' + $_.Exception.Message) }
    }
}

function Tick-Job {
    try {
        $j = $script:Job
        if ($null -eq $j -or $j.Done) { return }
        $line = $null
        $n = 0
        while ($n -lt 500 -and $j.Queue.TryDequeue([ref]$line)) { $n++; Process-Line $line }
        if ($j.Handle.IsCompleted -and $j.Queue.IsEmpty) { Complete-Job }
    } catch {
        Append-Log ('Внутренняя ошибка: ' + $_.Exception.Message)
    }
}

$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(200)
$script:Timer.Add_Tick({ Tick-Job })

function Start-WorkJob {
    param(
        [string]$Title,
        [object[]]$Steps,
        [string]$ActionId = '',
        [bool]$NeedAdmin = $false,
        [string]$Risk = 'low',
        [string]$Warn = '',
        [bool]$SkipVerdict = $false,
        [bool]$NoRestore = $false,
        [scriptblock]$OnDone = $null,
        [bool]$IsDryRun = $false
    )
    # Возвращает $true, если задача запущена, и $false, если нет (занято, нет прав, пользователь отказался).
    $ui = $script:UI
    if ($script:Job -and -not $script:Job.Done) {
        Show-Msg 'Сейчас выполняется другая задача. Дождитесь её завершения или нажмите «Остановить» в журнале.' '' 'Information'
        return $false
    }
    # Режим «Пробный прогон» действует на ВСЕ задачи (кнопки любых вкладок, мастера, отмену):
    # вместо реальных шагов выполняется только печать предпросмотра, в системе ничего не меняется.
    if ((-not $IsDryRun) -and $ui.ChkDryRun.IsChecked) {
        $Steps = @(ConvertTo-DryRunSteps -Steps $Steps)
        $Title = 'Пробный прогон: ' + $Title
        $NeedAdmin = $false; $Risk = 'low'; $SkipVerdict = $true; $NoRestore = $true; $ActionId = ''
        $OnDone = { Show-Verdict 'info' 'Это был пробный прогон: ничего не изменялось в системе.' '' }
    }
    if ($NeedAdmin -and -not $script:IsAdmin) {
        # Без лишних вопросов: сразу перезапускаемся с правами администратора (Windows сама покажет запрос UAC).
        Restart-AsAdmin
        return $false
    }
    if ($Risk -ne 'low') {
        $riskRu = 'средний'; if ($Risk -eq 'high') { $riskRu = 'высокий' }
        # Подтверждение спрашиваем только для действий с высоким риском (удаление программ, перезагрузка):
        # остальное запускается сразу, перед изменениями создаётся точка восстановления.
        if ($Risk -eq 'high') {
            $msg = $Title + "`r`n`r`nРиск: " + $riskRu + ".`r`n" + $Warn + "`r`n`r`nПродолжить?"
            if (-not (Confirm-Msg $msg)) { return $false }
        }
        if ((-not $NoRestore) -and $ui.ChkRestore.IsChecked -and $script:IsAdmin -and $ActionId -ne 'restore-point') {
            $Steps = @($script:RestoreStep) + $Steps
        }
    }
    $queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $cancel = [hashtable]::Synchronized(@{ Stop = $false })
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::MTA
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('IsAdmin', $script:IsAdmin)
    $rs.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:WorkerCode).AddArgument($Steps).AddArgument($queue).AddArgument($cancel)
    $handle = $ps.BeginInvoke()
    $script:Job = @{
        PS = $ps; RS = $rs; Handle = $handle; Queue = $queue; Cancel = $cancel; Done = $false
        Text = (New-Object System.Text.StringBuilder); Exits = (New-Object System.Collections.ArrayList)
        Verdict = $null; ActionId = $ActionId; OnDone = $OnDone; Title = $Title; SkipVerdict = $SkipVerdict
        NeedAdmin = $NeedAdmin; UndoCode = $null; Data = (New-Object System.Collections.ArrayList)
    }
    Hide-Verdict
    $ui.BtnUndoLast.Visibility = 'Collapsed'
    $script:LastUndo = $null
    $ui.Prog.Visibility = 'Visible'
    $ui.Prog.IsIndeterminate = $true
    Start-WebAnim $Title
    $ui.BtnStop.IsEnabled = $true
    # Журнал-паутина раскрывается во всех режимах: видно, что и в каком порядке делается.
    $ui.ExpLog.IsExpanded = $true
    Set-Status ('Выполняется: ' + $Title)
    Append-Log ('=== ' + $Title + ' ===')
    $script:Timer.Start()
    return $true
}
# ------------------------------------------------------------------------------------
#  Вкладка «Главная»
# ------------------------------------------------------------------------------------
function Update-HomeInfo {
    $ui = $script:UI
    try {
        $os = Get-CimInstance Win32_OperatingSystem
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
    if ($script:IsAdmin) { $ui.TbAdmin.Text = 'Администратор: доступны все функции' } else { $ui.TbAdmin.Text = 'Обычный пользователь: часть функций недоступна' }
    $wg = 'winget не найден'
    if (Get-WingetPath) { $wg = 'winget есть' }
    $sp = 'печать: служба не найдена'
    try { $s = Get-Service Spooler -ErrorAction Stop; $sp = 'служба печати: ' + $s.Status } catch {}
    $ui.TbTools.Text = $wg + '; ' + $sp
    if (-not $script:IsAdmin) {
        $ui.TbBanner.Text = 'Программа запущена без прав администратора: проверки доступны, а многие исправления (SFC, DISM, сброс обновлений и сети) - нет. Нажмите кнопку справа.'
        $ui.BannerAdmin.Visibility = 'Visible'
    }
}

$script:UI.BtnElevate.Add_Click({ Restart-AsAdmin })

function Start-QuickDiag {
    $script:dtChecks.Rows.Clear()
    # В простом помощнике результаты показываются над плитками, чтобы их было сразу видно.
    $script:UI.SimpleResults.Visibility = 'Visible'
    $script:UI.P_Simple.ScrollToTop()
    Reset-Score
    [void](Start-WorkJob -Title 'Быстрая диагностика' -Steps @( (S-Fn 'Invoke-QuickDiag') ) -ActionId 'quick' -SkipVerdict $true -OnDone {
        param($t, $x)
        $bad = @($script:dtChecks.Select("Level='bad'")).Count
        $warn = @($script:dtChecks.Select("Level='warn'")).Count
        $sc = Update-Score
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
    $meta.Add('Syswell', 'версия ' + $script:AppVersion)
    try {
        $html = ConvertTo-ReportHtml -Checks $checks -Meta $meta
        $desk = [Environment]::GetFolderPath('Desktop')
        $path = Join-Path $desk ('Syswell_report_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.html')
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
function Start-WizardStep {
    param($Wizard, [int]$Index)
    if ($Index -ge $Wizard.Steps.Count) {
        Show-Msg ('Мастер «' + $Wizard.Title + '» перебрал все шаги. Если не помогло - откройте раздел «Исправление Windows» и попробуйте другие действия, или обратитесь к специалисту.')
        return
    }
    $stepId = [string]$Wizard.Steps[$Index].ActionId
    $a = $script:Actions | Where-Object { $_.Id -eq $stepId } | Select-Object -First 1
    if ($null -eq $a) { Start-WizardStep -Wizard $Wizard -Index ($Index + 1); return }
    Set-Status ('Мастер «' + $Wizard.Title + '»: шаг ' + ($Index + 1) + ' из ' + $Wizard.Steps.Count + ' - ' + $a.Title)
    # Состояние мастера хранится в $script:WizState, а не в замыкании GetNewClosure(): у такого
    # замыкания своя область $script:, и из него не видны ни $script:Window, ни функции программы.
    $script:WizState = @{ Wizard = $Wizard; Index = $Index }
    $started = Start-WorkJob -Title $a.Title -Steps $a.Steps -ActionId $a.Id -NeedAdmin ([bool]$a.Admin) -Risk $a.Risk -Warn $a.Desc -OnDone {
        param($t, $x)
        $ws = $script:WizState
        if ($null -eq $ws) { return }
        $wz = $ws.Wizard; $ix = [int]$ws.Index
        $ans = (Show-SwDialog $script:Window 'Проблема решена?' ('Мастер: ' + $wz.Title) 'YesNo' 'Question')
        if ($ans -eq 'Yes') { $script:WizState = $null; Show-Msg ('Отлично! Рад был помочь. (Шаг ' + ($ix + 1) + ' из ' + $wz.Steps.Count + ')') }
        else { Start-WizardStep -Wizard $wz -Index ($ix + 1) }
    }
    if (-not $started) {
        $script:WizState = $null
        Set-Status ('Мастер «' + $Wizard.Title + '» остановлен на шаге ' + ($Index + 1) + ' из ' + $Wizard.Steps.Count + '.')
        Append-Log ('Мастер «' + $Wizard.Title + '» остановлен на шаге ' + ($Index + 1) + ': шаг «' + $a.Title + '» не запущен.')
    }
}
function Start-Wizard([string]$id) {
    $w = $script:Wizards | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if ($null -eq $w) { return }
    if ($script:UI.ChkDryRun.IsChecked) {
        # Пробный прогон мастера: одним заходом показываем все его шаги, ничего не выполняя.
        $all = @()
        foreach ($ws in @($w.Steps)) {
            $a = $script:Actions | Where-Object { $_.Id -eq [string]$ws.ActionId } | Select-Object -First 1
            if ($null -ne $a) { $all += @($a.Steps) }
        }
        [void](Start-WorkJob -Title ('Пробный прогон мастера: ' + $w.Title) -Steps @(ConvertTo-DryRunSteps -Steps $all) -SkipVerdict $true -NoRestore $true -IsDryRun $true -OnDone {
            Show-Verdict 'info' 'Это был пробный прогон мастера: показаны все его шаги, в системе ничего не изменялось.' ''
        })
        return
    }
    Start-WizardStep -Wizard $w -Index 0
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
    if ($count -eq 0) { Show-Verdict 'warn' 'Список пуст или не удалось разобрать вывод winget. Смотрите журнал ниже.' '' }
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
$script:RegUninst = @{}
$script:UI.BtnListReg.Add_Click({
    $script:RegUninst = @{}
    $script:dtInst.Rows.Clear()
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $apps = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and ($_.QuietUninstallString -or $_.UninstallString) } | Sort-Object DisplayName -Unique)
    foreach ($a in $apps) {
        $cmd = if ($a.QuietUninstallString) { [string]$a.QuietUninstallString } else { [string]$a.UninstallString }
        $cmd = $cmd -replace '(?i)msiexec(\.exe)?\s+/I', 'msiexec.exe /X'
        $id = 'reg:' + $a.PSChildName
        $script:RegUninst[$id] = $cmd
        $row = $script:dtInst.NewRow()
        $row['Sel'] = $false; $row['Name'] = [string]$a.DisplayName; $row['Id'] = $id
        $row['Version'] = [string]$a.DisplayVersion; $row['Available'] = ''; $row['Source'] = 'реестр'
        $script:dtInst.Rows.Add($row)
    }
    Show-Msg ('Найдено программ: ' + $apps.Count + '. Отметьте и нажмите «Удалить отмеченные».')
})
$script:UI.BtnUninstSel.Add_Click({
    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst
    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }
    if (@($sel | Where-Object { -not ([string]$_['Id']).StartsWith('reg:') }).Count -gt 0 -and -not (Need-Winget)) { return }
    $names = ($sel | ForEach-Object { [string]$_['Name'] }) -join "`r`n"
    $steps = @()
    foreach ($r in $sel) {
        $id = [string]$r['Id']
        if ($id.StartsWith('reg:')) { $steps += (S-Exe 'cmd.exe' @('/c', [string]$script:RegUninst[$id]) 'oem'); continue }
        $a = @('uninstall', '--id', $id, '-e', '--accept-source-agreements', '--disable-interactivity')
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
    if (-not (Confirm-Msg 'Остановить задачу? Системные утилиты (SFC, DISM, CHKDSK) лучше не прерывать: если процесс уже запущен, он может продолжить работу в фоне.')) { return }
    $j.Cancel.Stop = $true
    try { $j.PS.Stop() } catch {}
    Append-Log 'Остановка запрошена...'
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
        $tmp = Join-Path $env:TEMP ('Syswell_report_' + $ts)
        [void](New-Item -ItemType Directory -Force -Path $tmp)
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add('Syswell ' + $script:AppVersion)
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
        if (Test-Path $script:LogFile) { $log = (Get-Content -Path $script:LogFile -Tail 500 -Encoding UTF8) -join "`r`n" }
        Set-Content -Path (Join-Path $tmp 'log_tail.txt') -Value (Protect-Text $log) -Encoding UTF8
        if ($null -ne $script:Job) {
            Set-Content -Path (Join-Path $tmp 'last_task_output.txt') -Value (Protect-Text $script:Job.Text.ToString()) -Encoding UTF8
        }
        $desk = [Environment]::GetFolderPath('Desktop')
        $zip = Join-Path $desk ('Syswell_report_' + $ts + '.zip')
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
}
$script:Loaded = @{}
$script:UI.Nav.Add_SelectionChanged({
    $sel = $script:UI.Nav.SelectedItem
    if ($null -eq $sel) { return }
    $tag = [string]$sel.Tag
    foreach ($k in @($script:Panels.Keys)) {
        if ($k -eq $tag) { $script:Panels[$k].Visibility = 'Visible' } else { $script:Panels[$k].Visibility = 'Collapsed' }
    }
    if (-not $script:Loaded.ContainsKey($tag)) {
        $script:Loaded[$tag] = $true
        try {
            switch ($tag) {
                'Disks'  { Refresh-Disks }
                'Print'  { Refresh-Printers; Refresh-Drivers }
                'Winget' { Update-WingetState; Update-CatCount }
                'Home'   { if ($script:StartupDone -and -not $script:HomeReady) { $script:HomeReady = $true; Update-HomeInfo } }
                'Fix'    { if (-not $script:FixReady) { $script:FixReady = $true; Build-FixList } }
                'Net'    { try { Update-NetSchedText } catch {}; if (-not $script:NetAutoRun -and -not $script:UI.TbNetIps.Text.Trim() -and -not ($script:Job -and -not $script:Job.Done)) { Start-NetAutoScan } }
            }
        } catch { Append-Log ('Ошибка загрузки раздела: ' + $_.Exception.Message) }
    }
})

function Set-NavTo([string]$key) {
    if ($script:Mode -eq 'simple' -and $key -ne 'Simple') {
        if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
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
    if ($aid.StartsWith('nav:')) { Set-NavTo ($aid.Substring(4)) }
    else { Invoke-FixAction $aid }
}
$script:UI.LbChecks.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:ChecksClick)
$script:UI.LbChecksSimple.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $script:ChecksClick)
# ------------------------------------------------------------------------------------
#  Два режима: «простой» (для тех, кто не разбирается в Windows) и «Pro» (все инструменты).
# ------------------------------------------------------------------------------------
$script:Mode = 'simple'
function Set-AppMode([string]$mode) {
    $ui = $script:UI
    if ($mode -ne 'pro') { $mode = 'simple' }
    $script:Mode = $mode
    foreach ($item in $ui.Nav.Items) {
        if (($mode -eq 'pro') -ne ([string]$item.Tag -eq 'Simple')) { $item.Visibility = 'Visible' } else { $item.Visibility = 'Collapsed' }
    }
    if ($mode -eq 'simple') {
        # В простом режиме нет пробного прогона, а точка восстановления перед изменениями создаётся всегда.
        $ui.ChkDryRun.IsChecked = $false
        $ui.ChkRestore.IsChecked = $true
        $ui.TbModeName.Text = (T 'Режим: простой. Большие кнопки и только безопасные действия.')
        $ui.BtnMode.Content = (T 'Перейти в режим Pro (администратор)')
        $ui.ExpLog.IsExpanded = $false
        # Сначала снимаем выбор, чтобы переключение раздела сработало даже при повторном выборе.
        $ui.Nav.SelectedItem = $null
        foreach ($item in $ui.Nav.Items) { if ([string]$item.Tag -eq 'Simple') { $ui.Nav.SelectedItem = $item } }
    } else {
        $ui.TbModeName.Text = (T 'Режим: Pro. Доступны все инструменты.')
        $ui.BtnMode.Content = (T 'Перейти в простой режим')
        $sel = $ui.Nav.SelectedItem
        if ($null -eq $sel -or [string]$sel.Tag -eq 'Simple') { foreach ($item in $ui.Nav.Items) { if ([string]$item.Tag -eq 'Home') { $ui.Nav.SelectedItem = $item } } }
    }
}
# Pro запускается с правами администратора, простой режим - без них.
function Switch-ToPro {
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    Set-AppMode 'pro'
}
function Switch-ToSimple {
    # Из процесса администратора обычные права можно получить только перезапуском через Проводник:
    # он запускает Syswell.exe от имени пользователя. Без Syswell.exe просто меняем режим.
    if ($script:IsAdmin -and $script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) {
        $j = $script:Job
        if ($null -ne $j -and -not $j.Done) { Show-Msg 'Дождитесь окончания текущей задачи, потом переключите режим.'; return }
        try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:ExePath + '"'); $script:Window.Close(); return } catch {}
    }
    Set-AppMode 'simple'
}
$script:UI.BtnMode.Add_Click({ if ($script:Mode -eq 'simple') { Switch-ToPro } else { Switch-ToSimple } })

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
        Restart-AsAdmin
        return
    }
    Append-Log ($title + ': ' + $what)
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
$script:UI.BtnSimpleReboot.Add_Click({ Invoke-FixAction 'reboot-now' })
$script:UI.BtnSimpleLicense.Add_Click({ Invoke-FixAction 'license-check' })
$script:UI.BtnSimpleDevices.Add_Click({ Invoke-FixAction 'devices-problems' })
$script:UI.BtnSimpleReport.Add_Click({ Start-MasterReport })
# ------------------------------------------------------------------------------------
#  Syswell 2.0: оценка, «Исправить всё», автозагрузка, очистка, монитор, безопасность,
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
    $win.Width = $w; $win.Height = $h
    $win.WindowStartupLocation = 'CenterOwner'
    $win.Owner = $script:Window
    $win.Background = Br '#0B0E0D'; $win.Foreground = Br '#E6EFEA'
    $win.FontFamily = $script:Window.FontFamily; $win.FontSize = $script:Window.FontSize
    try { $win.Icon = $script:Window.Icon } catch {}
    # Тёмные стили кнопок, галочек и списков берём из главного окна.
    try { foreach ($k in @($script:Window.Resources.Keys)) { $win.Resources[$k] = $script:Window.Resources[$k] } } catch {}
    return $win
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
        if (-not ($script:Actions | Where-Object { $_.Id -eq $a })) { continue }
        if (-not $ids.Contains($a)) { [void]$ids.Add($a) }
    }
    return $ids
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
    return $score
}
function Reset-Score {
    $script:UI.TbScore.Text = '...'
    $script:UI.TbScore.Foreground = Br '#8C9A93'
    $script:UI.TbScoreText.Text = 'Идёт проверка, подождите...'
    $script:UI.BtnFixAll.Visibility = 'Collapsed'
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
    [void](Start-WorkJob -Title 'Исправить всё' -Steps @(Get-ActionSteps $ids) -NeedAdmin $admin -Risk 'medium' -Warn ('По очереди будут выполнены исправления (' + $acts.Count + '):' + "`r`n" + $list) -SkipVerdict $true -OnDone {
        param($t, $x)
        $msg = 'Исправления выполнены. Сейчас Syswell проверит компьютер ещё раз.'
        if ($script:FixAllReboot) { $msg += ' После этого перезагрузите компьютер.' }
        Show-Msg $msg
        Start-QuickDiag
    })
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
        [void](Show-SwDialog $owner ('«' + $e.Name + '» запускается для всех пользователей компьютера. Чтобы изменить это, нужны права администратора: закройте окно и запустите Syswell от имени администратора.') $script:AppTitle 'OK' 'Information')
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
function Show-StartupManager {
    $entries = @(Get-StartupEntries)
    $win = New-DarkWindow 'автозагрузка' 820 640
    $dock = New-Object System.Windows.Controls.DockPanel
    $dock.Margin = '20'
    $head = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.DockPanel]::SetDock($head, 'Top')
    [void]$head.Children.Add((New-Tb 'Что запускается вместе с Windows' 20 '#E6EFEA' $true))
    $sub = New-Tb ('Найдено программ: ' + $entries.Count + '. Снимите галочку, чтобы программа не запускалась сама. Программа не удаляется, галочку можно вернуть в любой момент. Изменения заработают после перезагрузки.') 13 '#8C9A93'
    $sub.Margin = '0,4,0,12'
    [void]$head.Children.Add($sub)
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
    $rows = @($entries | ForEach-Object { $h = Get-StartupHint $_.Name $_.Command; @{ E = $_; H = $h; O = $order[$h[0]] } } | Sort-Object { $_.O }, { $_.E.Name })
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
    $sub.Margin = '0,4,0,12'
    [void]$head.Children.Add($sub)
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
        $n = New-Tb 'Чтобы очистить и системные папки, запустите Syswell от имени администратора.' 12 '#8C9A93'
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
$script:AutoTaskName = 'Syswell weekly check'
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
        [void](Register-ScheduledTask -TaskName $script:AutoTaskName -Action $act -Trigger $trg -Settings $set -Description 'Syswell: еженедельная проверка компьютера с уведомлением' -Force -ErrorAction Stop)
        Show-Verdict 'ok' 'Проверка раз в неделю включена: по понедельникам в 12:00 придёт уведомление с оценкой. Нажмите плитку ещё раз, чтобы выключить.' ''
    } catch { Show-Msg ('Не удалось включить: ' + $_.Exception.Message) '' 'Warning' }
}

# --- 9. Проверка обновлений Syswell ---
function Start-UpdateCheck {
    if (-not $script:UpdateUrl) {
        Show-Msg ('У вас Syswell ' + $script:AppVersion + '.' + "`r`n`r`n" + 'Автоматическая проверка обновлений заработает, когда у программы появится страница для скачивания (например, на GitHub). Тогда эта кнопка будет сама сообщать о новой версии.')
        return
    }
    [void](Start-WorkJob -Title 'Проверка обновлений Syswell' -Steps @( (S-Fn 'Invoke-UpdateCheck' @($script:UpdateUrl, $script:AppVersion)) ) -OnDone {
        param($t, $x)
        $u = @(Get-JobData 'UPDATE')
        if ($u.Count -gt 0) { $u = @(, $u[0].Split('|')) }
        if ($u.Count -gt 0) {
            $notes = ''; if ($u[0].Count -gt 3 -and $u[0][3]) { $notes = "`r`n`r`nЧто нового: " + $u[0][3] }
            # Обновление ставит сам Syswell.exe при запуске (с проверкой подписи): просто перезапускаем программу.
            if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) {
                $r = (Show-SwDialog $script:Window ('Вышла новая версия Syswell ' + $u[0][1] + ' (у вас ' + $script:AppVersion + ').' + $notes + "`r`n`r`nПерезапустить Syswell и обновить сейчас?") $script:AppTitle 'YesNo' 'Question')
                if ($r -eq 'Yes') { try { Start-Process -FilePath $script:ExePath; $script:Window.Close() } catch {} }
            } else {
                $r = (Show-SwDialog $script:Window ('Вышла новая версия Syswell ' + $u[0][1] + ' (у вас ' + $script:AppVersion + ').' + $notes + "`r`n`r`nОткрыть страницу скачивания?") $script:AppTitle 'YesNo' 'Question')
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
    $h = New-Tb (T 'Выберите, что случилось. Syswell пойдёт по шагам от простого к сложному и после каждого шага спросит, помогло ли.') 13 '#8C9A93'; $h.Margin = '0,6,0,12'; [void]$sp.Children.Add($h)
    $items = @($script:Wizards | ForEach-Object { ,@($_.Id, $_.Title) }) + ,@('reboot', 'Просто перезагрузить компьютер')
    foreach ($it in $items) {
        $b = New-DlgButton (T $it[1]); $b.Margin = '0,0,0,8'; $b.HorizontalAlignment = 'Stretch'; $b.HorizontalContentAlignment = 'Left'; $b.Tag = $it[0]
        $b.Add_Click({
            $id = [string]$this.Tag; $win.Close()
            if ($id -eq 'reboot') { Invoke-FixAction 'reboot-now' } else { Start-Wizard $id }
        })
        [void]$sp.Children.Add($b)
    }
    $sv.Content = $sp; $win.Content = $sv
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
    $w.Title = 'Syswell: нагрузка на видеокарту (закроется сама в конце теста)'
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
    $st.Btn.Content = 'Остановить'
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
#  Запуск
# ------------------------------------------------------------------------------------
$cats = @($script:AppDb | ForEach-Object { [string]$_.k } | Select-Object -Unique)
[void]$script:UI.CmbCat.Items.Add('Все категории')
foreach ($c in $cats) { [void]$script:UI.CmbCat.Items.Add($c) }
$script:UI.CmbCat.SelectedIndex = 0

$grpsE = @($script:ErrorDb | ForEach-Object { [string]$_.g } | Select-Object -Unique)
[void]$script:UI.CmbErrGroup.Items.Add('Все группы')
foreach ($g in $grpsE) { [void]$script:UI.CmbErrGroup.Items.Add($g) }
$script:UI.CmbErrGroup.SelectedIndex = 0

$grpsR = @($script:WinRDb | ForEach-Object { [string]$_.g } | Select-Object -Unique)
[void]$script:UI.CmbRGroup.Items.Add('Все разделы')
foreach ($g in $grpsR) { [void]$script:UI.CmbRGroup.Items.Add($g) }
$script:UI.CmbRGroup.SelectedIndex = 0

Update-CatCount
$script:Window.Title = $script:AppTitle + ' ' + $script:AppVersion
$script:UI.TbAppVersionFooter.Text = (T 'Версия') + ' ' + $script:AppVersion
# Сначала показываем окно, а сведения о системе и список исправлений Pro
# заполняем сразу после первой отрисовки: так окно появляется заметно быстрее.
$script:StartupDone = $false
$script:HomeReady = $false; $script:FixReady = $false
$script:Window.Add_ContentRendered({
    if ($script:StartupDone) { return }
    $script:StartupDone = $true
    $shownMs = -1
    try { $shownMs = [int]((Get-Date) - (Get-Process -Id $PID).StartTime).TotalMilliseconds } catch {}
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # Ускорение запуска: в простом режиме сведения о системе и список исправлений Pro не нужны сразу,
    # они готовятся при первом открытии раздела (или в свободное время после показа окна).
    if ($script:Mode -eq 'pro' -and -not $script:HomeReady) { $script:HomeReady = $true; try { Update-HomeInfo } catch { Append-Log ('Сведения о системе: ' + $_.Exception.Message) } }
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { if (-not $script:FixReady) { $script:FixReady = $true; try { Build-FixList } catch { Append-Log ('Список исправлений: ' + $_.Exception.Message) } } })
    try { Start-AutoUpdate } catch {}
    Append-Log ('Окно открылось через ' + $shownMs + ' мс после запуска, подготовка вкладок ' + $sw.ElapsedMilliseconds + ' мс.')
})

$script:Window.Add_Closing({
    param($s, $e)
    $j = $script:Job
    if ($null -ne $j -and -not $j.Done) {
        $r = (Show-SwDialog $script:Window 'Сейчас выполняется задача. Закрыть программу?' $script:AppTitle 'YesNo' 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true } else { try { $j.PS.Stop() } catch {} }
    }
})
$script:Window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    try { Append-Log ('Внутренняя ошибка интерфейса: ' + $e.Exception.ToString()) } catch {}
    $e.Handled = $true
})

$adminText = 'без прав администратора'; if ($script:IsAdmin) { $adminText = 'с правами администратора' }
Append-Log ($script:AppTitle + ' ' + $script:AppVersion + ' запущен ' + $adminText + '. Windows сборка ' + $script:OsBuild + '. Журнал: ' + $script:LogFile)

if ($SelfTest) {
    Build-FixList
    Update-HomeInfo
    $problems = @(Test-AppIntegrity -Actions $script:Actions -WorkerCode $script:WorkerCode -ErrorDb $script:ErrorDb -WinRDb $script:WinRDb -AppDb $script:AppDb -Wizards $script:Wizards)
    Write-Host ('Syswell ' + $script:AppVersion + ' SelfTest')
    Write-Host ('Actions: ' + $script:Actions.Count + ', wizards: ' + $script:Wizards.Count + ', error-db rows: ' + $script:ErrorDb.Count + ', WinR commands: ' + $script:WinRDb.Count + ', catalog apps: ' + $script:AppDb.Count)
    Write-Host ('Admin: ' + $script:IsAdmin + '; winget: ' + [bool](Get-Command winget -ErrorAction SilentlyContinue) + '; Windows build: ' + $script:OsBuild)
    foreach ($pr in $problems) { Write-Host ('PROBLEM: ' + $pr) }
    if ($problems.Count -eq 0) { Write-Host 'SelfTest OK'; exit 0 }
    Write-Host ('SelfTest FAILED: ' + $problems.Count + ' problem(s)')
    exit 1
}
# ------------------------------------------------------------------------------------
#  Сеть: обслуживание других ПК по IP (этот ПК главный, отчёты приходят сюда)
# ------------------------------------------------------------------------------------
$script:dtNet = New-DT -Names @('Group', 'Ip', 'Name', 'State', 'Pct', 'Fin', 'Score', 'Rep')
$script:UI.GridNet.ItemsSource = $script:dtNet.DefaultView
$script:NetOut = ''; $script:NetIdx = ''; $script:NetAutoRun = $false
$script:NetTask = 'Syswell network'
$script:MacCache = @{}
try { $mc = (Get-Cfg)['Macs']; if ($mc) { foreach ($p in $mc.PSObject.Properties) { $script:MacCache[$p.Name] = [string]$p.Value } } } catch {}
function Save-MacCache { $o = [ordered]@{}; foreach ($k in $script:MacCache.Keys) { $o[$k] = $script:MacCache[$k] }; Set-CfgValue 'Macs' $o }
function Format-Mins([int]$m) {
    if ($m -lt 60) { return ([string][math]::Max(1, $m) + ' мин') }
    return ([string][math]::Floor($m / 60) + ' ч ' + ($m % 60) + ' мин')
}
function Get-NetRow([string]$ip) {
    foreach ($r in $script:dtNet.Rows) { if ([string]$r['Ip'] -eq $ip) { return $r } }
    $r = $script:dtNet.NewRow(); $r['Ip'] = $ip; [void]$script:dtNet.Rows.Add($r)
    return $r
}
function Update-NetStat {
    $all = $script:dtNet.Rows.Count; $done = 0; $err = 0; $run = 0
    foreach ($r in $script:dtNet.Rows) {
        $s = [string]$r['State']
        if ($s -like 'Готово*' -or $s -like 'Syswell *') { $done++ } elseif ($s -like 'Ошибка*' -or $s -like 'Нет ответа*') { $err++ } elseif ($s -and $s -ne 'В очереди' -and $s -notlike 'Это главный*' -and $s -ne 'Найден') { $run++ }
    }
    $script:UI.TbNetStat.Text = 'Всего: ' + $all + '. Готово: ' + $done + '. В работе: ' + $run + '. С ошибкой: ' + $err + '.'
}
# Есть ли адрес в списке (одиночный адрес или диапазон 192.168.1.10-40).
function Test-IpInText([string]$ip, [string]$text) {
    if ($ip -notmatch '^(\d+\.\d+\.\d+)\.(\d+)$') { return ($text -match [regex]::Escape($ip)) }
    $pre = $Matches[1]; $last = [int]$Matches[2]
    foreach ($tok in @($text -split '[\s,;:]+')) {
        if ($tok -eq $ip) { return $true }
        if ($tok -match ('^' + [regex]::Escape($pre) + '\.(\d+)-(\d+)$') -and $last -ge [int]$Matches[1] -and $last -le [int]$Matches[2]) { return $true }
    }
    return $false
}
function Get-NetGroups {
    $g = @()
    foreach ($line in @($script:UI.TbNetIps.Text -split '\r?\n')) { if ($line -match '^\s*([^:\d][^:]*):') { $g += $Matches[1].Trim() } }
    return @($g | Select-Object -Unique)
}
function Update-NetGroups {
    $cb = $script:UI.CbNetGroup
    $sel = [string]$cb.SelectedItem
    $cb.Items.Clear(); [void]$cb.Items.Add('Все компьютеры')
    foreach ($g in @(Get-NetGroups)) { [void]$cb.Items.Add($g) }
    if ($sel -and $cb.Items.Contains($sel)) { $cb.SelectedItem = $sel } else { $cb.SelectedIndex = 0 }
}
function Get-NetIpText {
    $t = $script:UI.TbNetIps.Text
    $g = [string]$script:UI.CbNetGroup.SelectedItem
    if (-not $g -or $script:UI.CbNetGroup.SelectedIndex -le 0) { return $t }
    $out = @()
    foreach ($line in @($t -split '\r?\n')) { if ($line -match '^\s*([^:\d][^:]*):' -and $Matches[1].Trim() -eq $g) { $out += $line } }
    return ($out -join "`n")
}
function Save-NetUi {
    $ui = $script:UI; $c = Get-Cfg
    $c['NetIps'] = $ui.TbNetIps.Text; $c['NetUser'] = $ui.TbNetUser.Text.Trim(); $c['NetPass'] = Protect-Secret $ui.PbNetPass.Password
    $c['NetPar'] = $ui.TbNetPar.Text; $c['NetApps'] = $ui.TbNetApps.Text; $c['NetPrinters'] = $ui.TbNetPrinters.Text; $c['NetStudents'] = $ui.TbNetStudents.Text
    $f = [ordered]@{}; foreach ($n in 'ChkNetRepair', 'ChkNetDrivers', 'ChkNetPrint', 'ChkNetUpg', 'ChkNetApps', 'ChkNetWol', 'ChkNetOff', 'ChkNetPrinters', 'ChkNetStudent') { $f[$n] = [bool]$ui[$n].IsChecked }
    $c['NetFlags'] = $f; $c['NetGroup'] = [string]$ui.CbNetGroup.SelectedItem
    Save-Cfg $c
}
function Restore-NetUi {
    $ui = $script:UI; $c = Get-Cfg
    if ($c['NetIps']) { $ui.TbNetIps.Text = [string]$c['NetIps'] }
    if ($c['NetUser']) { $ui.TbNetUser.Text = [string]$c['NetUser'] }
    if ($c['NetPass']) { $ui.PbNetPass.Password = Unprotect-Secret ([string]$c['NetPass']) }
    if ($c['NetPar']) { $ui.TbNetPar.Text = [string]$c['NetPar'] }
    if ($c['NetApps']) { $ui.TbNetApps.Text = [string]$c['NetApps'] }
    if ($c['NetPrinters']) { $ui.TbNetPrinters.Text = [string]$c['NetPrinters'] }
    if ($c['NetStudents']) { $ui.TbNetStudents.Text = [string]$c['NetStudents'] }
    if ($c['NetFlags']) { foreach ($p in $c['NetFlags'].PSObject.Properties) { if ($null -ne $ui[$p.Name]) { $ui[$p.Name].IsChecked = [bool]$p.Value } } }
    Update-NetGroups
    if ($c['NetGroup'] -and $ui.CbNetGroup.Items.Contains([string]$c['NetGroup'])) { $ui.CbNetGroup.SelectedItem = [string]$c['NetGroup'] }
}
function Get-NetCfgJson {
    $ui = $script:UI; $c = Get-Cfg
    $opts = ''
    if ($ui.ChkNetDrivers.IsChecked) { $opts += 'd' }
    if ($ui.ChkNetPrint.IsChecked) { $opts += 'p' }
    if ($ui.ChkNetRepair.IsChecked) { $opts += 'r' }
    if ($ui.ChkNetApps.IsChecked -and $ui.TbNetApps.Text.Trim()) { $opts += 'w' }
    if ($ui.ChkNetUpg.IsChecked) { $opts += 'u' }
    if ($ui.ChkNetOff.IsChecked) { $opts += 'o' }
    if ($ui.ChkNetPrinters.IsChecked -and $ui.TbNetPrinters.Text.Trim()) { $opts += 'l' }
    if ($ui.ChkNetStudent.IsChecked -and $ui.TbNetStudents.Text.Trim()) { $opts += 's' }
    $src = $script:SelfPath; $exe = $script:ExePath; $cer = ''
    $sd = [string]$c['SignedDir']
    if ($sd -and (Test-Path -LiteralPath (Join-Path $sd 'Syswell.exe')) -and (Test-Path -LiteralPath (Join-Path $sd 'WinHelper.ps1'))) { $exe = Join-Path $sd 'Syswell.exe'; $src = Join-Path $sd 'WinHelper.ps1' }
    if ($c['SignCer'] -and (Test-Path -LiteralPath ([string]$c['SignCer']))) { $cer = [string]$c['SignCer'] }
    if (-not $opts) { $opts = 'x' }
    $par = 25; [void][int]::TryParse($ui.TbNetPar.Text, [ref]$par); if ($par -lt 1) { $par = 1 }; if ($par -gt 60) { $par = 60 }
    $macs = [ordered]@{}; foreach ($k in $script:MacCache.Keys) { $macs[$k] = $script:MacCache[$k] }
    $o = [ordered]@{
        ips = (Get-NetIpText); user = $ui.TbNetUser.Text.Trim(); pass = $ui.PbNetPass.Password; opts = $opts
        src = $src; exe = $exe; cer = $cer; par = $par; apps = $ui.TbNetApps.Text
        printers = $ui.TbNetPrinters.Text; students = $ui.TbNetStudents.Text; hist = $script:HistPath
        out = (Join-Path ([Environment]::GetFolderPath('Desktop')) ('Syswell_сеть_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm')))
        wol = [bool]$ui.ChkNetWol.IsChecked; macs = $macs; ver = $script:AppVersion
        tgToken = (Unprotect-Secret ([string]$c['TgToken'])); tgChat = [string]$c['TgChat']; rep = (Get-RepTarget)
    }
    return ($o | ConvertTo-Json -Depth 4 -Compress)
}
$script:DataHook = {
    param([string]$d)
    if ($d.StartsWith('NET|')) {
        $p = $d.Split('|')
        $r = Get-NetRow $p[1]
        $r['State'] = $p[2]
        if ($p.Count -gt 3 -and $p[3]) { $r['Score'] = $p[3] }
        if ($p.Count -gt 4 -and $p[4]) { $r['Rep'] = $p[4] }
        if ($p.Count -gt 5 -and $p[5]) { $r['Name'] = $p[5] }
        if ($p.Count -gt 7) { $r['Pct'] = $p[6]; $r['Fin'] = $p[7] }
        if ($p.Count -gt 8 -and $p[8]) { $r['Group'] = $p[8] }
        if ($p[2] -like 'Готово*') { $r['Pct'] = '100%'; $r['Fin'] = (Get-Date).ToString('HH:mm') }
        Update-NetStat
    } elseif ($d.StartsWith('HOST|')) {
        $p = $d.Split('|')
        $r = Get-NetRow $p[1]
        if ($p[2]) { $r['Name'] = $p[2] }
        if ($p.Count -gt 4 -and $p[4]) { $script:MacCache[$p[1]] = $p[4] }
        $self = ($p.Count -gt 3 -and $p[3] -eq 'this')
        if ($self) { $r['State'] = 'Это главный ПК, пропущен' } else { $r['State'] = 'Найден' }
        $tb = $script:UI.TbNetIps
        if (-not $self -and -not (Test-IpInText $p[1] $tb.Text)) {
            $lines = @($tb.Text -split '\r?\n'); $lastLine = $lines[$lines.Count - 1]
            if (-not $tb.Text.Trim()) { $tb.Text = $p[1] }
            elseif ($lastLine -match ':') { $tb.AppendText("`r`n" + $p[1]) }
            else { $tb.AppendText(' ' + $p[1]) }
        }
        Update-NetStat
    } elseif ($d.StartsWith('MAC|')) {
        $p = $d.Split('|'); if ($p[2]) { $script:MacCache[$p[1]] = $p[2] }
    } elseif ($d.StartsWith('PROG|')) {
        $p = $d.Split('|', 6)
        $done = [int]$p[1]; $tot = [int]$p[2]; $act = [int]$p[3]; $eta = [int]$p[4]
        $ui = $script:UI
        $ui.NetProgCard.Visibility = 'Visible'
        $ui.TbNetBig.Text = 'Обслужено ' + $done + ' из ' + $tot + ' ПК'
        if ($tot -gt 0) { $ui.ProgNet.Value = 100.0 * $done / $tot }
        if ($act -gt 0 -and $p[5]) { $ui.TbNetNow.Text = 'Сейчас на обслуживании ' + $act + ' ПК: ' + $p[5] } else { $ui.TbNetNow.Text = '' }
        if ($done -lt $tot -and $p[5]) { $ui.TbNetEta.Text = 'Вся работа закончится примерно в ' + (Get-Date).AddMinutes($eta).ToString('HH:mm') + ' (осталось около ' + (Format-Mins $eta) + '). Время уточняется по ходу работы.' }
    } elseif ($d.StartsWith('NETDONE|')) {
        $script:UI.TbNetBig.Text = 'Готово: ' + $script:UI.TbNetBig.Text.Replace('Обслужено ', 'обслужено ')
        $script:UI.TbNetEta.Text = 'Работа закончена в ' + (Get-Date).ToString('HH:mm') + '.'; $script:UI.TbNetNow.Text = ''
        $p = $d.Split('|')
        $script:NetOut = $p[1]; $script:NetIdx = $p[2]
        try { Import-NetInbox $script:NetOut } catch {}
        $script:UI.BtnNetOpen.IsEnabled = $true; $script:UI.BtnNetSummary.IsEnabled = $true; $script:UI.BtnNetInv.IsEnabled = $true; $script:UI.BtnNetPdf.IsEnabled = $true
    }
}
function Start-NetAutoScan {
    $script:dtNet.Rows.Clear()
    [void](Start-WorkJob -Title 'Поиск компьютеров в сети' -Steps @( (S-Fn 'Invoke-NetScan' @('')) ) -ActionId 'net-scan' -NoRestore $true -OnDone { param($t, $x) Save-MacCache; Update-NetGroups })
}
function Reset-NetProgress([string]$title) {
    $ui = $script:UI
    $script:dtNet.Rows.Clear()
    $ui.BtnNetOpen.IsEnabled = $false; $ui.BtnNetSummary.IsEnabled = $false; $ui.BtnNetInv.IsEnabled = $false; $ui.BtnNetPdf.IsEnabled = $false
    $ui.NetProgCard.Visibility = 'Visible'; $ui.ProgNet.Value = 0
    $ui.TbNetBig.Text = $title; $ui.TbNetNow.Text = ''; $ui.TbNetEta.Text = 'Время окончания появится, когда компьютеры начнут обслуживаться.'
}
function Start-NetRun {
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    Save-NetUi
    $json = Get-NetCfgJson
    $script:NetOut = ($json | ConvertFrom-Json).out
    Reset-NetProgress 'Подготовка...'
    [void](Start-WorkJob -Title 'Сетевое обслуживание' -Steps @( (S-Fn 'Invoke-NetDeploy' @($json)) ) -ActionId 'net-deploy' -NoRestore $true -OnDone {
        param($t, $x)
        Save-MacCache
        if ($script:NetOut -and (Test-Path -LiteralPath $script:NetOut)) { $script:UI.BtnNetOpen.IsEnabled = $true }
    })
}
$script:UI.BtnNetScan.Add_Click({ Start-NetAutoScan })
$script:UI.BtnNetStart.Add_Click({ Start-NetRun })
$script:UI.BtnNetInstall.Add_Click({
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Чтобы разнести Syswell по компьютерам, запустите программу через Syswell.exe.' '' 'Information'; return }
    Save-NetUi
    Reset-NetProgress 'Установка Syswell на компьютеры...'
    [void](Start-WorkJob -Title 'Установка Syswell по сети' -Steps @( (S-Fn 'Invoke-NetInstall' @((Get-NetCfgJson))) ) -ActionId 'net-install' -NoRestore $true -OnDone { param($t, $x) Save-MacCache })
})
$script:UI.TbNetIps.Add_LostFocus({ Update-NetGroups })
$script:UI.BtnNetOpen.Add_Click({ if ($script:NetOut -and (Test-Path -LiteralPath $script:NetOut)) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:NetOut + '"') } })
$script:UI.BtnNetSummary.Add_Click({ if ($script:NetIdx -and (Test-Path -LiteralPath $script:NetIdx)) { Start-Process -FilePath $script:NetIdx } })
$script:UI.BtnNetPdf.Add_Click({
    foreach ($n in 'Отчёт для руководства.pdf', 'Отчёт для руководства.html') { $f = Join-Path $script:NetOut $n; if (Test-Path -LiteralPath $f) { Start-Process -FilePath $f; return } }
    Show-Msg 'Отчёт для руководства появится после обслуживания сети.' '' 'Information'
})
$script:UI.BtnNetInv.Add_Click({ $f = Join-Path $script:NetOut 'Инвентаризация.csv'; if (Test-Path -LiteralPath $f) { Start-Process -FilePath $f } })
$script:UI.GridNet.Add_MouseDoubleClick({
    $row = $script:UI.GridNet.SelectedItem
    if ($null -eq $row) { return }
    $rep = [string]$row['Rep']
    if ($rep -and (Test-Path -LiteralPath $rep)) { Start-Process -FilePath $rep }
})
# --- Расписание сетевого обслуживания ---
function Update-NetSchedText {
    $t = $null; try { $t = Get-ScheduledTask -TaskName $script:NetTask -ErrorAction Stop } catch {}
    if ($t) {
        $script:UI.BtnNetSchedule.Content = 'Выключить расписание'
        $d = ''; try { $d = [string]$t.Description } catch {}
        $script:UI.TbNetSched.Text = 'Расписание включено: ' + ($d -replace '^Syswell: ', '') + '.'
    } else { $script:UI.BtnNetSchedule.Content = 'Включить расписание'; $script:UI.TbNetSched.Text = 'Расписание выключено.' }
}
$script:UI.BtnNetSchedule.Add_Click({
    $ui = $script:UI
    $t = $null; try { $t = Get-ScheduledTask -TaskName $script:NetTask -ErrorAction Stop } catch {}
    if ($t) { try { Unregister-ScheduledTask -TaskName $script:NetTask -Confirm:$false -ErrorAction Stop } catch { Show-Msg ('Не удалось выключить: ' + $_.Exception.Message) '' 'Warning' }; Update-NetSchedText; return }
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    $tm = $ui.TbNetTime.Text.Trim()
    if ($tm -notmatch '^([01]?\d|2[0-3]):[0-5]\d$') { Show-Msg 'Укажите время в виде ЧЧ:ММ, например 18:00.' '' 'Information'; return }
    Save-NetUi
    $day = [string]$ui.CbNetDay.SelectedItem.Tag; $dayTxt = [string]$ui.CbNetDay.SelectedItem.Content
    try {
        $arg = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -StartPro -NetAuto'
        if ($script:ExePath) { $arg += ' -ExePath "' + $script:ExePath + '"' }
        $act = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $arg
        if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { $act = New-ScheduledTaskAction -Execute $script:ExePath -Argument '--net' }
        if ($day -eq 'Daily') { $trg = New-ScheduledTaskTrigger -Daily -At $tm } else { $trg = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $day -At $tm }
        $pr = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12)
        $desc = 'Syswell: ' + $dayTxt.ToLower() + ' в ' + $tm + ', группа «' + [string]$ui.CbNetGroup.SelectedItem + '»'
        [void](Register-ScheduledTask -TaskName $script:NetTask -Action $act -Trigger $trg -Principal $pr -Settings $set -Description $desc -Force -ErrorAction Stop)
    } catch { Show-Msg ('Не удалось включить расписание: ' + $_.Exception.Message) '' 'Warning' }
    Update-NetSchedText
})
$script:UI.BtnNetHelp.Add_Click({
    $t = 'Что нужно один раз сделать на каждом обслуживаемом ПК:' + "`r`n`r`n" +
        '1. Скопируйте Syswell на флешку, запустите на ПК, перейдите в режим Pro и выполните в разделе «Исправление Windows» действие «Подготовить этот ПК к обслуживанию по сети». Оно включит общий доступ к файлам, разрешит удалённые задания и вход администратора по сети.' + "`r`n" +
        '   В домене (Active Directory) то же самое удобнее включить групповой политикой: правило брандмауэра «Общий доступ к файлам и принтерам» и «Удалённое управление назначенными задачами».' + "`r`n`r`n" +
        '2. На всех ПК должна быть одна учётная запись администратора с одинаковым паролем (или доменный администратор). Её логин и пароль вводятся в этом окне.' + "`r`n`r`n" +
        '3. ПК должны быть в одной сети с главным компьютером, порт 445 (SMB) не должен блокироваться.' + "`r`n`r`n" +
        '4. Для включения по сети (Wake-on-LAN) в BIOS/UEFI ПК должна быть включена функция Wake on LAN. Syswell запоминает MAC-адреса ПК, когда они хотя бы раз были найдены включёнными.' + "`r`n`r`n" +
        'Что происходит при запуске: главный ПК копирует Syswell в C:\ProgramData\Syswell на каждом компьютере и запускает его от имени системы. Тот проверяет и чинит Windows, ставит драйверы и программы, чинит печать, проверяет диски и пишет отчёт. Главный ПК забирает отчёты в папку Syswell_сеть_<дата> на рабочем столе: сводка, отчёт каждого ПК и таблицы инвентаризации для Excel.'
    Show-Msg $t 'Как подготовить ПК' 'Information'
})
try { Restore-NetUi } catch {}

# ------------------------------------------------------------------------------------
#  Сеть: удалённые команды, история, веб-панель
# ------------------------------------------------------------------------------------
$script:HistPath = Join-Path $env:LOCALAPPDATA 'Syswell\history.json'
function Get-NetSelectedIps { return @($script:UI.GridNet.SelectedItems | ForEach-Object { [string]$_['Ip'] } | Where-Object { $_ }) }
function Start-NetCmd([string]$kind) {
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    $sel = @(Get-NetSelectedIps)
    $who = 'выбранной группы «' + [string]$script:UI.CbNetGroup.SelectedItem + '»'
    if ($sel.Count -gt 0) { $who = 'выделенных ПК (' + $sel.Count + ')' }
    $names = @{ reboot = 'Перезагрузить'; off = 'Выключить'; cancel = 'Отменить выключение'; msg = 'Отправить сообщение' }
    if ($kind -in 'reboot', 'off') {
        $r = (Show-SwDialog $script:Window (($names[$kind] + ' все компьютеры ' + $who + '? У пользователей будет 1 минута, чтобы сохранить работу.')) $script:AppTitle 'YesNo' 'Warning')
        if ($r -ne 'Yes') { return }
    }
    Save-NetUi
    $o = Get-NetCfgJson | ConvertFrom-Json
    $o | Add-Member -NotePropertyName only -NotePropertyValue @($sel) -Force
    $script:dtNet.Rows.Clear()
    [void](Start-WorkJob -Title ('Команда по сети: ' + $names[$kind]) -Steps @( (S-Fn 'Invoke-NetCommand' @(($o | ConvertTo-Json -Depth 4 -Compress), $kind, $script:UI.TbNetMsg.Text)) ) -ActionId 'net-cmd' -NoRestore $true)
}
$script:UI.BtnNetReboot.Add_Click({ Start-NetCmd 'reboot' })
$script:UI.BtnNetOff.Add_Click({ Start-NetCmd 'off' })
$script:UI.BtnNetAbort.Add_Click({ Start-NetCmd 'cancel' })
$script:UI.BtnNetMsg.Add_Click({ Start-NetCmd 'msg' })

function Show-NetHistory {
    $hist = $null
    try { if (Test-Path -LiteralPath $script:HistPath) { $hist = [System.IO.File]::ReadAllText($script:HistPath) | ConvertFrom-Json } } catch {}
    if ($null -eq $hist) { Show-Msg 'История пока пуста: она появится после первого сетевого обслуживания.' ''; return }
    $dt = New-DT -Names @('Name', 'Group', 'Last', 'Score', 'Prev', 'Delta', 'Count', 'Disk')
    foreach ($p in $hist.PSObject.Properties) {
        $l = @($p.Value); if ($l.Count -eq 0) { continue }
        $a = $l[$l.Count - 1]; $b = $null; if ($l.Count -gt 1) { $b = $l[$l.Count - 2] }
        $r = $dt.NewRow(); $r['Name'] = $p.Name; $r['Group'] = [string]$a.g; $r['Last'] = [string]$a.d; $r['Score'] = [string]$a.s; $r['Count'] = [string]$l.Count
        $r['Disk'] = $(if ([string]$a.disk -and [string]$a.disk -notlike 'ok*') { 'ДИСК!' } else { '' })
        if ($b) { $r['Prev'] = [string]$b.s + ' (' + [string]$b.d + ')'; if ($a.s -and $b.s) { $d = [int]$a.s - [int]$b.s; $r['Delta'] = $(if ($d -gt 0) { '+' + $d } else { [string]$d }) } }
        [void]$dt.Rows.Add($r)
    }
    $win = New-DarkWindow 'история обслуживания' 980 620
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '16'
    $hd = New-Tb ('Компьютеров в истории: ' + $dt.Rows.Count + '. Сортировка: сначала ПК, которые стали хуже. Щёлкните заголовок столбца, чтобы отсортировать иначе.') 13 '#8C9A93'
    $hd.Margin = '0,0,0,10'; [System.Windows.Controls.DockPanel]::SetDock($hd, 'Top'); [void]$dp.Children.Add($hd)
    $g = New-Object System.Windows.Controls.DataGrid; $g.IsReadOnly = $true; $g.AutoGenerateColumns = $false
    try { $g.Style = $script:Window.FindResource('DG') } catch {}
    foreach ($c in @(@('Компьютер', 'Name', 150), @('Группа', 'Group', 110), @('Последнее обслуживание', 'Last', 150), @('Оценка', 'Score', 70), @('Было', 'Prev', 190), @('Изменение', 'Delta', 85), @('Раз', 'Count', 50), @('Диск', 'Disk', 60))) {
        $col = New-Object System.Windows.Controls.DataGridTextColumn; $col.Header = $c[0]; $col.Binding = New-Object System.Windows.Data.Binding($c[1]); $col.Width = $c[2]; [void]$g.Columns.Add($col)
    }
    $dv = $dt.DefaultView
    try { $dt.Columns.Add('DeltaN', [int]) | Out-Null; foreach ($r in $dt.Rows) { $n = 0; [void][int]::TryParse(([string]$r['Delta']).Replace('+', ''), [ref]$n); $r['DeltaN'] = $n }; $dv.Sort = 'DeltaN ASC' } catch {}
    $g.ItemsSource = $dv
    [void]$dp.Children.Add($g)
    $win.Content = $dp
    [void]$win.ShowDialog()
}
$script:UI.BtnNetHistory.Add_Click({ try { Show-NetHistory } catch { Show-Msg ('Не удалось открыть историю: ' + $_.Exception.Message) '' 'Warning' } })

# --- Веб-панель: ход обслуживания и отчёты в браузере телефона или другого ПК ---
$script:Web = [hashtable]::Synchronized(@{ Json = '{}'; Out = ''; Key = ''; Run = $false; Err = '' })
$script:WebPort = 8765
$script:WebPs = $null
$script:WebLast = [datetime]::MinValue
function Update-WebState {
    if (-not $script:Web.Run) { return }
    if (((Get-Date) - $script:WebLast).TotalSeconds -lt 2) { return }
    $script:WebLast = Get-Date
    $rows = @(); foreach ($r in $script:dtNet.Rows) { $rows += [ordered]@{ g = [string]$r['Group']; ip = [string]$r['Ip']; n = [string]$r['Name']; s = [string]$r['State']; p = [string]$r['Pct']; f = [string]$r['Fin']; sc = [string]$r['Score']; rep = $(if ([string]$r['Rep']) { 1 } else { 0 }) } }
    $o = [ordered]@{ big = $script:UI.TbNetBig.Text; now = $script:UI.TbNetNow.Text; eta = $script:UI.TbNetEta.Text; pct = [int]$script:UI.ProgNet.Value; stat = $script:UI.TbNetStat.Text; time = (Get-Date).ToString('HH:mm:ss'); rows = $rows; sum = [bool]$script:NetIdx }
    $script:Web.Json = ($o | ConvertTo-Json -Depth 4 -Compress)
    $script:Web.Out = $script:NetOut
}
$script:WebCode = {
    param($W, $port)
    $page = @'
<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Syswell</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;margin:0;padding:14px}h1{color:#3DDC84;font-size:20px;margin:0 0 6px}.s{color:#8C9A93;font-size:13px}.bar{height:10px;background:#1E2622;border-radius:6px;margin:10px 0}.bar i{display:block;height:10px;background:#3DDC84;border-radius:6px}table{border-collapse:collapse;width:100%;font-size:13px;margin-top:10px}td,th{padding:6px;border-bottom:1px solid #1E2622;text-align:left}th{color:#8C9A93}a{color:#3DDC84}</style></head>
<body><h1 id="big">Syswell</h1><div class="bar"><i id="bar" style="width:0"></i></div><div id="now" class="s"></div><div id="eta"></div><div id="stat" class="s"></div><div id="sum"></div>
<table><thead><tr><th>Группа</th><th>Компьютер</th><th>Состояние</th><th>Ход</th><th>Закончит</th><th>Оценка</th></tr></thead><tbody id="t"></tbody></table><p class="s" id="tm"></p>
<script>const k=new URLSearchParams(location.search).get('k');function e(s){return (s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
async function u(){try{const d=await (await fetch('data?k='+k)).json();big.textContent=d.big||'Syswell: ждёт запуска';bar.style.width=(d.pct||0)+'%';now.textContent=d.now||'';eta.textContent=d.eta||'';stat.textContent=d.stat||'';
sum.innerHTML=d.sum?'<p><a href="r/Сводка.html?k='+k+'">Открыть сводку</a> · <a href="r/Отчёт для руководства.pdf?k='+k+'">Отчёт для руководства (PDF)</a></p>':'';
t.innerHTML=(d.rows||[]).map(r=>'<tr><td>'+e(r.g)+'</td><td>'+e(r.n||r.ip)+'</td><td>'+e(r.s)+'</td><td>'+e(r.p)+'</td><td>'+e(r.f)+'</td><td>'+e(r.sc)+'</td></tr>').join('');tm.textContent='Обновлено '+d.time}catch(x){tm.textContent='Нет связи с главным ПК'}}
u();setInterval(u,5000)</script></body></html>
'@
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add('http://+:' + $port + '/')
    try { $l.Start() } catch { $W.Err = $_.Exception.Message; $W.Run = $false; return }
    while ($W.Run) {
        $t = $l.GetContextAsync()
        while (-not $t.Wait(500)) { if (-not $W.Run) { break } }
        if (-not $W.Run) { break }
        $c = $t.Result; $rq = $c.Request; $rs = $c.Response
        try {
            $path = [Uri]::UnescapeDataString($rq.Url.AbsolutePath.TrimStart('/'))
            if ($rq.QueryString['k'] -ne $W.Key) { $rs.StatusCode = 403; $b = [Text.Encoding]::UTF8.GetBytes('Нет доступа: откройте ссылку из Syswell целиком.'); $rs.ContentType = 'text/plain; charset=utf-8' }
            elseif ($path -eq '') { $b = [Text.Encoding]::UTF8.GetBytes($page); $rs.ContentType = 'text/html; charset=utf-8' }
            elseif ($path -eq 'data') { $b = [Text.Encoding]::UTF8.GetBytes([string]$W.Json); $rs.ContentType = 'application/json; charset=utf-8' }
            elseif ($path.StartsWith('r/') -and $W.Out) {
                $root = [IO.Path]::GetFullPath([string]$W.Out); $f = [IO.Path]::GetFullPath((Join-Path $root $path.Substring(2)))
                if ($f.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists($f)) {
                    $b = [IO.File]::ReadAllBytes($f)
                    if ($f -like '*.html') { $html = [Text.Encoding]::UTF8.GetString($b) -replace 'href="file:///[^"]*?/([^/"]+_[\d\.]+)/report\.html"', ('href="$1/report.html?k=' + $W.Key + '"'); $b = [Text.Encoding]::UTF8.GetBytes($html); $rs.ContentType = 'text/html; charset=utf-8' }
                    elseif ($f -like '*.csv') { $rs.ContentType = 'text/csv; charset=utf-8' } elseif ($f -like '*.pdf') { $rs.ContentType = 'application/pdf' } elseif ($f -like '*.jpg') { $rs.ContentType = 'image/jpeg' } else { $rs.ContentType = 'application/octet-stream' }
                } else { $rs.StatusCode = 404; $b = [Text.Encoding]::UTF8.GetBytes('Не найдено') }
            } else { $rs.StatusCode = 404; $b = [Text.Encoding]::UTF8.GetBytes('Не найдено') }
            $rs.OutputStream.Write($b, 0, $b.Length)
        } catch {}
        try { $rs.Close() } catch {}
    }
    try { $l.Stop(); $l.Close() } catch {}
}
function Switch-WebPanel {
    if ($script:Web.Run) {
        $script:Web.Run = $false
        $script:UI.BtnNetWeb.Content = 'Включить веб-панель (смотреть с телефона)'; $script:UI.TbNetWeb.Text = ''
        return
    }
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    try { if (-not (Get-NetFirewallRule -DisplayName 'Syswell web' -ErrorAction SilentlyContinue)) { [void](New-NetFirewallRule -DisplayName 'Syswell web' -Direction Inbound -Protocol TCP -LocalPort $script:WebPort -Action Allow -Profile Domain, Private) } } catch {}
    $script:Web.Key = -join ((1..10) | ForEach-Object { 'abcdefghjkmnpqrstuvwxyz23456789'[(Get-Random -Maximum 31)] })
    $script:Web.Run = $true; $script:Web.Err = ''
    $script:WebLast = [datetime]::MinValue; Update-WebState
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $script:WebPs = [powershell]::Create(); $script:WebPs.Runspace = $rs
    [void]$script:WebPs.AddScript($script:WebCode.ToString()).AddArgument($script:Web).AddArgument($script:WebPort)
    [void]$script:WebPs.BeginInvoke()
    Start-Sleep -Milliseconds 600
    if ($script:Web.Err) { Show-Msg ('Веб-панель не запустилась: ' + $script:Web.Err) '' 'Warning'; $script:Web.Run = $false; return }
    $ip = ''; try { $ip = [string](@(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' -and $_.PrefixOrigin -ne 'WellKnown' })[0].IPAddress) } catch {}
    $url = 'http://' + $ip + ':' + $script:WebPort + '/?k=' + $script:Web.Key
    $script:UI.BtnNetWeb.Content = 'Выключить веб-панель'
    $script:UI.TbNetWeb.Text = $url + '  (ссылка скопирована, откройте её на телефоне в той же сети)'
    try { [System.Windows.Clipboard]::SetText($url) } catch {}
}
$script:UI.BtnNetWeb.Add_Click({ Switch-WebPanel })
$script:Window.Add_Closed({ $script:Web.Run = $false })

# ------------------------------------------------------------------------------------
#  Сообщения о проблемах от ПК (кнопка «Сообщить о проблеме» в значке у часов на каждом ПК)
# ------------------------------------------------------------------------------------
$script:RepPort = 8766
$script:InboxDir = Join-Path $env:LOCALAPPDATA 'Syswell\inbox'
$script:Rep = [hashtable]::Synchronized(@{ Run = $false; Key = ''; Err = ''; Dir = $script:InboxDir; New = (New-Object System.Collections.ArrayList) })
$script:RepCode = {
    param($W, $port)
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add('http://+:' + $port + '/report/')
    try { $l.Start() } catch { $W.Err = $_.Exception.Message; $W.Run = $false; return }
    while ($W.Run) {
        $t = $l.GetContextAsync()
        while (-not $t.Wait(500)) { if (-not $W.Run) { break } }
        if (-not $W.Run) { break }
        $c = $t.Result; $rq = $c.Request; $rs = $c.Response
        try {
            if ($rq.HttpMethod -ne 'POST' -or $rq.QueryString['k'] -ne $W.Key -or $rq.ContentLength64 -gt 8MB) { $rs.StatusCode = 403 }
            else {
                $rd = New-Object System.IO.StreamReader($rq.InputStream, [Text.Encoding]::UTF8); $body = $rd.ReadToEnd(); $rd.Close()
                $o = $body | ConvertFrom-Json
                $pc = ([string]$o.pc -replace '[^\w\-]', ''); if (-not $pc) { $pc = 'PC' }
                [void](New-Item -ItemType Directory -Force -Path $W.Dir)
                $name = (Get-Date).ToString('yyyyMMdd-HHmmss') + '_' + $pc
                $o | Add-Member -NotePropertyName ip -NotePropertyValue ([string]$rq.RemoteEndPoint.Address) -Force
                if ([string]$o.img) { [IO.File]::WriteAllBytes((Join-Path $W.Dir ($name + '.jpg')), [Convert]::FromBase64String([string]$o.img)); $o.img = $name + '.jpg' }
                [IO.File]::WriteAllText((Join-Path $W.Dir ($name + '.json')), ($o | ConvertTo-Json -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding $false))
                [void]$W.New.Add($name)
                $rs.StatusCode = 200
            }
            $b = [Text.Encoding]::UTF8.GetBytes('ok'); $rs.OutputStream.Write($b, 0, $b.Length)
        } catch { try { $rs.StatusCode = 400 } catch {} }
        try { $rs.Close() } catch {}
    }
    try { $l.Stop(); $l.Close() } catch {}
}
function Get-RepCfg {
    $c = Get-Cfg
    if (-not $c['RepKey']) { Set-CfgValue 'RepKey' (-join ((1..16) | ForEach-Object { 'abcdefghjkmnpqrstuvwxyz23456789'[(Get-Random -Maximum 31)] })); $c = Get-Cfg }
    return $c
}
function Start-RepReceiver {
    if ($script:Rep.Run) { return $true }
    if (-not $script:IsAdmin) { return $false }
    $c = Get-RepCfg
    try { if (-not (Get-NetFirewallRule -DisplayName 'Syswell reports' -ErrorAction SilentlyContinue)) { [void](New-NetFirewallRule -DisplayName 'Syswell reports' -Direction Inbound -Protocol TCP -LocalPort $script:RepPort -Action Allow -Profile Domain, Private) } } catch {}
    $script:Rep.Key = [string]$c['RepKey']; $script:Rep.Run = $true; $script:Rep.Err = ''
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $script:RepPs = [powershell]::Create(); $script:RepPs.Runspace = $rs
    [void]$script:RepPs.AddScript($script:RepCode.ToString()).AddArgument($script:Rep).AddArgument($script:RepPort)
    [void]$script:RepPs.BeginInvoke()
    return $true
}
# Строка для обслуживаемых ПК: «порт|ключ|IP главного ПК», пусто, если приём выключен.
function Get-RepTarget {
    $c = Get-Cfg
    if (-not $c['RepOn'] -or -not $c['RepKey']) { return '' }
    $ips = @(); try { $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' -and $_.PrefixOrigin -ne 'WellKnown' } | ForEach-Object { $_.IPAddress }) } catch {}
    return ([string]$script:RepPort + '|' + [string]$c['RepKey'] + '|' + ($ips -join ','))
}
function Get-InboxItems {
    $items = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $script:InboxDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        try { $o = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json; $items += , @($f, $o) } catch {}
    }
    return $items
}
function Update-InboxText {
    $c = Get-Cfg; $seen = [string]$c['RepSeen']
    $all = @(Get-InboxItems); $new = @($all | Where-Object { $_[0].BaseName -gt $seen }).Count
    $t = 'Сообщения о проблемах'; if ($all.Count) { $t += ' (' + $all.Count + ')' }
    $script:UI.BtnNetInbox.Content = $t
    if ($new -gt 0) { $script:UI.TbNetInbox.Text = 'Новых: ' + $new; $script:UI.TbNetInbox.Foreground = Br '#F5A524' } else { $script:UI.TbNetInbox.Text = '' }
}
function Import-NetInbox([string]$outDir) {
    if (-not $outDir -or -not (Test-Path -LiteralPath $outDir)) { return }
    [void](New-Item -ItemType Directory -Force -Path $script:InboxDir)
    foreach ($f in @(Get-ChildItem -LiteralPath $outDir -Recurse -Filter '*.json' -File -ErrorAction SilentlyContinue | Where-Object { $_.Directory.Name -eq 'inbox' })) {
        try {
            $o = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json
            $name = $f.BaseName
            if ([string]$o.img -and ([string]$o.img).Length -gt 200) { [IO.File]::WriteAllBytes((Join-Path $script:InboxDir ($name + '.jpg')), [Convert]::FromBase64String([string]$o.img)); $o.img = $name + '.jpg' }
            [IO.File]::WriteAllText((Join-Path $script:InboxDir ($name + '.json')), ($o | ConvertTo-Json -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding $false))
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
        } catch {}
    }
    Update-InboxText
}
function Show-Inbox {
    $h = [System.Net.WebUtility]
    $sb = New-Object System.Text.StringBuilder
    $seen = [string](Get-Cfg)['RepSeen']
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Syswell: сообщения о проблемах</title><style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;padding:20px;max-width:1000px;margin:auto}h1{color:#3DDC84}.m{border:1px solid #1E2622;border-radius:10px;padding:12px 16px;margin:12px 0;background:#111513}.n{border-color:#F5A524}.s{color:#8C9A93;font-size:13px}.t{font-size:16px;margin:8px 0;white-space:pre-wrap}img{max-width:100%;border-radius:6px;margin-top:8px}td{padding:2px 12px 2px 0;font-size:13px}</style></head><body><h1>Сообщения о проблемах</h1><p class="s">Новые выделены рамкой. Файлы лежат в ' + $h::HtmlEncode($script:InboxDir) + '</p>')
    $all = @(Get-InboxItems)
    if (-not $all.Count) { [void]$sb.Append('<p>Сообщений пока нет. На ПК ученика или учителя: значок Syswell у часов → «Сообщить о проблеме».</p>') }
    foreach ($e in $all) {
        $f = $e[0]; $o = $e[1]
        $cls = 'm'; if ($f.BaseName -gt $seen) { $cls = 'm n' }
        [void]$sb.Append('<div class="' + $cls + '"><b>' + $h::HtmlEncode([string]$o.pc) + '</b> <span class="s">' + $h::HtmlEncode([string]$o.ip) + ' · пользователь ' + $h::HtmlEncode([string]$o.user) + ' · ' + $h::HtmlEncode([string]$o.time) + '</span><div class="t">' + $h::HtmlEncode([string]$o.text) + '</div><table>')
        if ($o.diag) { foreach ($p in $o.diag.PSObject.Properties) { [void]$sb.Append('<tr><td class="s">' + $h::HtmlEncode($p.Name) + '</td><td>' + $h::HtmlEncode([string]$p.Value) + '</td></tr>') } }
        [void]$sb.Append('</table>')
        if ([string]$o.img -and (Test-Path -LiteralPath (Join-Path $script:InboxDir ([string]$o.img)))) { $imgName = $h::HtmlEncode([string]$o.img); [void]$sb.Append('<img src="' + $imgName + '" alt="снимок экрана">') }
        [void]$sb.Append('</div>')
    }
    [void]$sb.Append('</body></html>')
    [void](New-Item -ItemType Directory -Force -Path $script:InboxDir)
    $p = Join-Path $script:InboxDir 'Сообщения.html'
    [IO.File]::WriteAllText($p, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true))
    if ($all.Count) { Set-CfgValue 'RepSeen' $all[0][0].BaseName }
    Start-Process -FilePath $p
    Update-InboxText
}
$script:UI.ChkNetReports.IsChecked = [bool]((Get-Cfg)['RepOn'])
$script:UI.ChkNetReports.Add_Click({
    if ($script:UI.ChkNetReports.IsChecked) {
        if (-not $script:IsAdmin) { $script:UI.ChkNetReports.IsChecked = $false; Restart-AsAdmin $true; return }
        Set-CfgValue 'RepOn' $true
        if (-not (Start-RepReceiver)) { $script:UI.ChkNetReports.IsChecked = $false; return }
        $script:UI.TbNetInbox.Text = 'Включено. Нажмите «Установить / обновить Syswell на всех ПК», чтобы на них появилась кнопка в значке у часов.'
        $script:UI.TbNetInbox.Foreground = Br '#3DDC84'
    } else { Set-CfgValue 'RepOn' $false; $script:Rep.Run = $false; $script:UI.TbNetInbox.Text = '' }
})
$script:UI.BtnNetInbox.Add_Click({ try { Show-Inbox } catch { Show-Msg ('Не удалось открыть сообщения: ' + $_.Exception.Message) '' 'Warning' } })
$script:Window.Add_Closed({ $script:Rep.Run = $false })
# Новые сообщения: показать на странице «Сеть» и переслать в Telegram (если он настроен).
$script:RepTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:RepTimer.Interval = [TimeSpan]::FromSeconds(5)
$script:RepTimer.Add_Tick({
    if ($script:Rep.New.Count -eq 0) { return }
    $names = @($script:Rep.New.ToArray()); $script:Rep.New.Clear()
    foreach ($n in $names) {
        try {
            $o = [IO.File]::ReadAllText((Join-Path $script:InboxDir ($n + '.json'))) | ConvertFrom-Json
            [void](Send-TgMain ('Syswell: проблема на ПК ' + $o.pc + ' (' + $o.user + ', ' + $o.ip + ')' + "`n" + $o.text))
        } catch {}
    }
    Update-InboxText
})
$script:RepTimer.Start()
if ($script:IsAdmin -and (Get-Cfg)['RepOn']) { [void](Start-RepReceiver) }
try { Update-InboxText } catch {}
# ------------------------------------------------------------------------------------
#  Скорость интернета и резервная копия (простой режим)
# ------------------------------------------------------------------------------------
$script:UI.BtnSimpleSpeed.Add_Click({ [void](Start-WorkJob -Title 'Проверка интернета и Wi-Fi' -Steps @( (S-Fn 'Invoke-SpeedTest') ) -ActionId 'speed-test' -NoRestore $true) })
$script:UI.BtnSimpleBackup.Add_Click({
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.Description = 'Куда сохранить копию документов, фото и рабочего стола? Лучше выбрать флешку или внешний диск.'
    try { $rem = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop); if ($rem.Count -gt 0) { $fb.SelectedPath = $rem[0].DeviceID + '\' } } catch {}
    if ($fb.ShowDialog() -ne 'OK') { return }
    $dest = $fb.SelectedPath
    [void](Start-WorkJob -Title 'Копия личных файлов' -Steps @( (S-Fn 'Invoke-UserBackup' @($dest)) ) -ActionId 'user-backup' -NoRestore $true -OnDone {
        param($t, $x)
        $b = @(Get-JobData 'BACKUP'); if ($b.Count -gt 0) { $p = $b[0].Substring(7); if (Test-Path -LiteralPath $p) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $p + '"') } }
    })
})

# ------------------------------------------------------------------------------------
#  Подпись программы сертификатом
# ------------------------------------------------------------------------------------
function Set-SwSignature([string]$file, $cert) {
    $r = $null
    try { $r = Set-AuthenticodeSignature -FilePath $file -Certificate $cert -HashAlgorithm SHA256 -TimestampServer 'http://timestamp.digicert.com' -ErrorAction Stop } catch {}
    if ($null -eq $r -or $r.Status -eq 'UnknownError') { $r = Set-AuthenticodeSignature -FilePath $file -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop }
    return [string]$r.Status
}
function Invoke-SignSyswell($cert, [bool]$selfSigned) {
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Подписывать можно, только когда Syswell запущен через Syswell.exe.' '' 'Information'; return }
    $out = Join-Path (Split-Path $script:ExePath) 'Подписанный Syswell'
    [void](New-Item -ItemType Directory -Force -Path $out)
    Copy-Item -LiteralPath $script:ExePath -Destination (Join-Path $out 'Syswell.exe') -Force
    Copy-Item -LiteralPath $script:SelfPath -Destination (Join-Path $out 'WinHelper.ps1') -Force
    $cerPath = ''
    if ($selfSigned) {
        $cerPath = Join-Path $out 'Syswell-сертификат.cer'
        [void](Export-Certificate -Cert $cert -FilePath $cerPath -Force)
        # Этот ПК начинает доверять сертификату (без вопросов Windows, так как программа запущена от администратора).
        [void](& certutil.exe -addstore -f Root $cerPath 2>&1); [void](& certutil.exe -addstore -f TrustedPublisher $cerPath 2>&1)
    }
    $s1 = Set-SwSignature (Join-Path $out 'Syswell.exe') $cert
    $s2 = Set-SwSignature (Join-Path $out 'WinHelper.ps1') $cert
    $c = Get-Cfg; $c['SignThumb'] = $cert.Thumbprint; $c['SignedDir'] = $out; $c['SignCer'] = $cerPath; Save-Cfg $c
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $out + '"')
    $txt = 'Готово. Подписанные файлы: ' + $out + "`r`n`r`nSyswell.exe: " + $s1 + ', WinHelper.ps1: ' + $s2 + '.'
    if ($selfSigned) { $txt += "`r`n`r`nЭто сертификат вашей школы. Ему доверяют только ПК, где он установлен: при сетевом обслуживании и кнопке «Установить / обновить Syswell на всех ПК» он ставится на каждый компьютер автоматически. В домене его можно также раздать групповой политикой (файл Syswell-сертификат.cer)." }
    $txt += "`r`n`r`nТеперь по сети будут разноситься подписанные файлы."
    Show-Msg $txt 'Подпись программы'
}
function Show-SignDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'подпись программы' 600 470
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Подпись Syswell.exe' 18 '#3DDC84' $true))
    $t = New-Tb ('Подпись показывает Windows и антивирусу, кто выпустил программу и что файл не изменён.' + "`n`n" +
        'Сертификат школы (бесплатно): Syswell создаёт свой сертификат и ставит его на все ПК при сетевом обслуживании. Внутри школы программе будут доверять, но на чужих ПК подпись будет «неизвестной».' + "`n`n" +
        'Купленный сертификат (.pfx): от центра сертификации (Sectigo, DigiCert, Certum и др.). Ему доверяют все компьютеры, а SmartScreen перестаёт предупреждать после набора репутации.') 13 '#8C9A93'
    $t.Margin = '0,8,0,14'; [void]$sp.Children.Add($t)
    $cur = 'Сертификат ещё не выбран.'
    if ($c['SignThumb']) { $cc = Get-Item -LiteralPath ('Cert:\CurrentUser\My\' + [string]$c['SignThumb']) -ErrorAction SilentlyContinue; if ($cc) { $cur = 'Текущий сертификат: ' + $cc.Subject + ', действует до ' + $cc.NotAfter.ToString('dd.MM.yyyy') } }
    $tc = New-Tb $cur 13; $tc.Margin = '0,0,0,14'; [void]$sp.Children.Add($tc)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $b1 = New-DlgButton 'Сертификат школы: создать и подписать' 'BtnGreen'; $b1.Margin = '0,0,8,8'
    $b2 = New-DlgButton 'Подписать своим сертификатом (.pfx)'; $b2.Margin = '0,0,8,8'
    [void]$wp.Children.Add($b1); [void]$wp.Children.Add($b2); [void]$sp.Children.Add($wp)
    $win.Content = $sp
    $b1.Add_Click({
        try {
            $cert = $null; $cc = Get-Cfg
            if ($cc['SignThumb']) { $cert = Get-Item -LiteralPath ('Cert:\CurrentUser\My\' + [string]$cc['SignThumb']) -ErrorAction SilentlyContinue }
            if (-not $cert -or -not $cert.HasPrivateKey -or $cert.Issuer -ne $cert.Subject) {
                $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject ('CN=Syswell (' + $env:USERDOMAIN + ')') -CertStoreLocation 'Cert:\CurrentUser\My' -NotAfter (Get-Date).AddYears(10) -HashAlgorithm SHA256
            }
            $win.Close(); Invoke-SignSyswell $cert $true
        } catch { Show-Msg ('Не удалось подписать: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b2.Add_Click({
        $od = New-Object Microsoft.Win32.OpenFileDialog; $od.Filter = 'Сертификат (*.pfx;*.p12)|*.pfx;*.p12'
        if (-not $od.ShowDialog()) { return }
        $pw = New-DarkWindow 'пароль сертификата' 380 180
        $ps2 = New-Object System.Windows.Controls.StackPanel; $ps2.Margin = '16'
        [void]$ps2.Children.Add((New-Tb 'Пароль от файла сертификата:' 13))
        $pb = New-Object System.Windows.Controls.PasswordBox; $pb.Margin = '0,6,0,10'; [void]$ps2.Children.Add($pb)
        $ok = New-DlgButton 'Подписать' 'BtnGreen'; $ok.Margin = '0'; $ok.HorizontalAlignment = 'Left'; [void]$ps2.Children.Add($ok)
        $pw.Content = $ps2
        $ok.Add_Click({ $pw.Tag = $pb.Password; $pw.Close() })
        [void]$pw.ShowDialog()
        if ($null -eq $pw.Tag) { return }
        try {
            $ss = ConvertTo-SecureString ([string]$pw.Tag) -AsPlainText -Force
            $cert = @(Import-PfxCertificate -FilePath $od.FileName -CertStoreLocation 'Cert:\CurrentUser\My' -Password $ss -ErrorAction Stop)[0]
            if (-not $cert.HasPrivateKey) { throw 'в файле нет закрытого ключа' }
            $win.Close(); Invoke-SignSyswell $cert $false
        } catch { Show-Msg ('Не удалось использовать сертификат: ' + $_.Exception.Message) '' 'Warning' }
    })
    [void]$win.ShowDialog()
}
function Open-SignTool { if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }; try { Show-SignDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } }

# ------------------------------------------------------------------------------------
#  Значок у часов (слежение в фоне)
# ------------------------------------------------------------------------------------
$script:RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
function Get-TrayCmd {
    if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { return ('"' + $script:ExePath + '" --tray') }
    return ('conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -Tray')
}
function Switch-Tray {
    $on = $null; try { $on = (Get-ItemProperty -Path $script:RunKey -Name 'Syswell tray' -ErrorAction Stop).'Syswell tray' } catch {}
    if ($on) {
        Remove-ItemProperty -Path $script:RunKey -Name 'Syswell tray' -ErrorAction SilentlyContinue
        Show-Verdict 'info' 'Слежение в фоне выключено. Значок у часов исчезнет после перезагрузки (или закройте его через правый клик: «Выход»).' ''
        return
    }
    Set-ItemProperty -Path $script:RunKey -Name 'Syswell tray' -Value (Get-TrayCmd)
    if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { Start-Process -FilePath $script:ExePath -ArgumentList '--tray' }
    else { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -Tray') }
    Show-Verdict 'ok' 'Значок Syswell у часов включён и будет запускаться вместе с Windows. Он тихо следит за местом на диске, состоянием дисков, памятью и перегревом и предупредит, если что-то не так.' ''
}
$script:UI.BtnTray.Add_Click({ Switch-Tray })

# ------------------------------------------------------------------------------------
#  Установка на этот ПК и автообновление
# ------------------------------------------------------------------------------------
$script:InstDir = Join-Path $env:LOCALAPPDATA 'Programs\Syswell'
$script:UninstKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Syswell'
function New-Shortcut([string]$lnk, [string]$target, [string]$arguments = '') {
    $sh = New-Object -ComObject WScript.Shell
    $l = $sh.CreateShortcut($lnk); $l.TargetPath = $target; $l.Arguments = $arguments; $l.WorkingDirectory = (Split-Path $target); $l.IconLocation = $target + ',0'; $l.Description = 'Syswell'; $l.Save()
}
function Install-Self {
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Установка возможна, только когда Syswell запущен через Syswell.exe.' '' 'Information'; return }
    [void](New-Item -ItemType Directory -Force -Path $script:InstDir)
    $dst = Join-Path $script:InstDir 'Syswell.exe'
    if ($script:ExePath -ne $dst) { Copy-Item -LiteralPath $script:ExePath -Destination $dst -Force }
    New-Shortcut (Join-Path ([Environment]::GetFolderPath('Programs')) 'Syswell.lnk') $dst
    New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Syswell.lnk') $dst
    [void](New-Item -Path $script:UninstKey -Force)
    foreach ($kv in @(@('DisplayName', 'Syswell'), @('DisplayVersion', $script:AppVersion), @('Publisher', 'Syswell'), @('DisplayIcon', $dst), @('InstallLocation', $script:InstDir), @('UninstallString', ('"' + $dst + '" --uninstall')))) { Set-ItemProperty -Path $script:UninstKey -Name $kv[0] -Value $kv[1] }
    Set-ItemProperty -Path $script:UninstKey -Name 'NoModify' -Value 1 -Type DWord; Set-ItemProperty -Path $script:UninstKey -Name 'NoRepair' -Value 1 -Type DWord
    $c = Get-Cfg; $c['AutoUpdate'] = $true; Save-Cfg $c
    Show-Msg ('Syswell установлен: ' + $script:InstDir + "`r`n`r`nЯрлыки добавлены на рабочий стол и в меню «Пуск». Удалить программу можно в «Параметры > Приложения» как обычную программу.`r`n`r`nАвтообновление включено: при запуске Syswell проверит новую версию и обновится сам (когда у программы есть страница обновлений).") 'Установка'
    if ($script:ExePath -ne $dst) { Start-Process -FilePath $dst; $script:Window.Close() }
}
function Get-UpdateUrl { $u = [string](Get-Cfg)['UpdateUrl']; if ($u) { return $u }; return $script:UpdateUrl }
function Show-InstallDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'установка и обновления' 600 400
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Установка Syswell на этот ПК' 18 '#3DDC84' $true))
    $inst = Test-Path -LiteralPath (Join-Path $script:InstDir 'Syswell.exe')
    $t = New-Tb ($(if ($inst) { 'Syswell уже установлен в ' + $script:InstDir + '. Повторная установка обновит его до этой версии.' } else { 'Программа будет скопирована в ' + $script:InstDir + ', появятся ярлыки на рабочем столе и в меню «Пуск», а удалить её можно будет как обычную программу. Права администратора не нужны.' })) 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    $bI = New-DlgButton 'Установить' 'BtnGreen'; $bI.Margin = '0,0,0,16'; $bI.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bI)
    [void]$sp.Children.Add((New-Tb 'Адрес файла с описанием новой версии (version.json на GitHub или любом сайте):' 13))
    $tbU = New-Object System.Windows.Controls.TextBox; $tbU.Margin = '0,4,0,8'; $tbU.Text = (Get-UpdateUrl); [void]$sp.Children.Add($tbU)
    $chA = New-Object System.Windows.Controls.CheckBox; $chA.Content = 'Проверять и ставить обновления автоматически при запуске'; $chA.IsChecked = ($c['AutoUpdate'] -ne $false); $chA.Foreground = Br '#E6EFEA'; $chA.Margin = '0,0,0,10'; [void]$sp.Children.Add($chA)
    $bS = New-DlgButton 'Сохранить'; $bS.Margin = '0'; $bS.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bS)
    $win.Content = $sp
    $bI.Add_Click({ $win.Close(); try { Install-Self } catch { Show-Msg ('Не удалось установить: ' + $_.Exception.Message) '' 'Warning' } })
    $bS.Add_Click({ $cc = Get-Cfg; $cc['UpdateUrl'] = $tbU.Text.Trim(); $cc['AutoUpdate'] = [bool]$chA.IsChecked; Save-Cfg $cc; $win.Close(); Show-Verdict 'ok' 'Настройки обновлений сохранены.' '' })
    [void]$win.ShowDialog()
}
$script:UI.BtnInstallSelf.Add_Click({ try { Show-InstallDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })

# ------------------------------------------------------------------------------------
#  Восстановление при загрузке: меню для WinRE / WinPE (когда Windows не запускается)
# ------------------------------------------------------------------------------------
$script:RecoveryHowTo = @'
SYSWELL: ВОССТАНОВЛЕНИЕ, КОГДА WINDOWS НЕ ЗАПУСКАЕТСЯ

Меню recovery.cmd работает без Windows: в среде восстановления Windows (WinRE),
с установочной флешки Windows и с загрузочной флешки Syswell (WinPE).

ВАРИАНТ 1. Установочная флешка Windows (самый простой)
  1. Загрузите сломанный ПК с установочной флешки Windows 10/11
     (при включении F12, F11, F8 или Esc - выбрать флешку).
  2. На первом экране нажмите Shift+F10 - откроется командная строка.
  3. Найдите флешку и запустите меню, например:  D:\Syswell\recovery.cmd
     (если не D:, попробуйте E:, F: ... или введите: wmic logicaldisk get name,volumename).

ВАРИАНТ 2. Среда восстановления самой Windows
  1. Три раза подряд прервите загрузку Windows кнопкой питания, или в Windows:
     Syswell Pro - «Восстановление при загрузке» - «Перезагрузить в среду восстановления».
  2. «Поиск и устранение неисправностей» - «Дополнительные параметры» - «Командная строка».
  3. Запустите: C:\Syswell\recovery.cmd  (в этой среде диск Windows часто называется D:,
     тогда D:\Syswell\recovery.cmd) или с флешки, как в варианте 1.

ВАРИАНТ 3. Загрузочный Syswell Recovery (ISO для Ventoy или флешка) - рекомендуется
  1. На исправном ПК запустите make_usb.cmd от имени администратора и выберите 1 (ISO).
     Если Windows ADK нет, он установится сам (нужен интернет, около 4 ГБ).
  2. Через 10-20 минут на рабочем столе появится Syswell_Recovery.iso.
     Скопируйте его на флешку Ventoy (или запишите через Rufus).
  3. Загрузите сломанный ПК с флешки: сразу откроется окно Syswell Recovery
     с кнопкой «Починить автоматически». Внизу окна выберите, куда сохранять журнал
     и спасённые файлы (по умолчанию на флешку).

ЧТО УМЕЕТ МЕНЮ
  1 Диагностика (ничего не меняет)     6 Отменить зависшие обновления
  2 Исправить загрузку (bcdboot)        7 Безопасный режим вкл/выкл
  3 Проверка диска (chkdsk)             8 Точка восстановления
  4 Системные файлы (sfc offline)       9 Спасти личные файлы на флешку
  5 Компоненты Windows (dism offline)   R Полный ремонт: 2, 3, 4, 5

Журнал сохраняется рядом с recovery.cmd: Syswell_recovery_log.txt.
'@
function Write-RecoveryFiles([string]$dir, [bool]$withMaker) {
    [void](New-Item -ItemType Directory -Force -Path $dir)
    [System.IO.File]::WriteAllBytes((Join-Path $dir 'recovery.cmd'), [Convert]::FromBase64String($script:RecoveryCmdB64))
    [System.IO.File]::WriteAllBytes((Join-Path $dir 'recovery.hta'), [Convert]::FromBase64String($script:RecoveryHtaB64))
    [System.IO.File]::WriteAllText((Join-Path $dir 'КАК ПОЛЬЗОВАТЬСЯ.txt'), $script:RecoveryHowTo, (New-Object System.Text.UTF8Encoding $true))
    if ($withMaker) {
        [System.IO.File]::WriteAllBytes((Join-Path $dir 'make_usb.cmd'), [Convert]::FromBase64String($script:MakeUsbB64))
    }
}
function Show-RecoveryDialog {
    $win = New-DarkWindow 'восстановление при загрузке' 640 520
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Когда Windows не запускается' 18 '#3DDC84' $true))
    $t = New-Tb 'Меню восстановления Syswell работает без Windows: чинит загрузчик, проверяет диск и системные файлы (SFC и DISM без запуска Windows), отменяет зависшие обновления, включает безопасный режим и спасает файлы на флешку. Подготовьте его заранее, пока ПК исправен.' 13 '#8C9A93'
    $t.Margin = '0,8,0,14'; [void]$sp.Children.Add($t)
    $b1 = New-DlgButton 'Записать меню на флешку' 'BtnGreen'; $b1.Margin = '0,0,0,4'; $b1.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b1)
    $t1 = New-Tb 'Подойдёт любая флешка, лучше установочная флешка Windows 10/11: загрузитесь с неё, нажмите Shift+F10 и запустите Syswell\recovery.cmd.' 12 '#8C9A93'; $t1.Margin = '0,0,0,14'; [void]$sp.Children.Add($t1)
    $b2 = New-DlgButton 'Создать Syswell Recovery (ISO или флешка)'; $b2.Margin = '0,0,0,4'; $b2.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b2)
    $t2 = New-Tb 'Свой загрузочный Syswell: окно восстановления открывается само. Файл Syswell_Recovery.iso для Ventoy или запись на флешку. Нужный Windows ADK от Microsoft ставится сам, сборка 10-20 минут.' 12 '#8C9A93'; $t2.Margin = '0,0,0,14'; [void]$sp.Children.Add($t2)
    $b3 = New-DlgButton 'Перезагрузить в среду восстановления'; $b3.Margin = '0,0,0,4'; $b3.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b3)
    $t3 = New-Tb 'Меню будет скопировано в C:\Syswell. После перезагрузки: «Поиск и устранение неисправностей» - «Дополнительные параметры» - «Командная строка», затем C:\Syswell\recovery.cmd (или D:\Syswell\recovery.cmd).' 12 '#8C9A93'; $t3.Margin = '0,0,0,8'; [void]$sp.Children.Add($t3)
    $win.Content = $sp
    $b1.Add_Click({
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Выберите флешку. Меню будет записано в папку Syswell на ней, остальные файлы не затрагиваются.'
        try { $rem = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop); if ($rem.Count -gt 0) { $fb.SelectedPath = $rem[0].DeviceID + '\' } } catch {}
        if ($fb.ShowDialog() -ne 'OK') { return }
        $root = [System.IO.Path]::GetPathRoot($fb.SelectedPath)
        try {
            $d = Join-Path $root 'Syswell'
            Write-RecoveryFiles $d $true
            $win.Close()
            Show-Verdict 'ok' ('Меню восстановления записано: ' + $d) 'Как пользоваться - в файле «КАК ПОЛЬЗОВАТЬСЯ.txt» рядом.'
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $d + '"')
        } catch { Show-Msg ('Не удалось записать на флешку: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b2.Add_Click({
        try {
            $d = Join-Path $env:LOCALAPPDATA 'Syswell\recovery'
            Write-RecoveryFiles $d $true
            Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c "' + (Join-Path $d 'make_usb.cmd') + '"') -Verb RunAs
            $win.Close()
        } catch { Show-Msg ('Не удалось запустить: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b3.Add_Click({
        if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
        if (-not (Confirm-Msg 'Перезагрузить компьютер в среду восстановления Windows? Сохраните открытые документы.')) { return }
        try {
            Write-RecoveryFiles (Join-Path $env:SystemDrive 'Syswell') $false
            $o = & reagentc.exe /boottore 2>&1
            if ($LASTEXITCODE -ne 0) { Show-Msg ('Среда восстановления Windows выключена или повреждена (reagentc: ' + (($o | Out-String).Trim()) + '). Используйте флешку.') '' 'Warning'; return }
            & shutdown.exe /r /t 5 /c 'Syswell: перезагрузка в среду восстановления'
            $win.Close()
        } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' }
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnRecovery.Add_Click({ try { Show-RecoveryDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
# Автообновление при запуске: тихо, в фоне, только если задан адрес и включено.
function Start-AutoUpdate {
    $u = Get-UpdateUrl; $c = Get-Cfg
    if (-not $u -or $c['AutoUpdate'] -eq $false -or -not $script:ExePath) { return }
    $last = [string]$c['LastUpdateCheck']; if ($last -eq (Get-Date).ToString('yyyy-MM-dd')) { return }
    Set-CfgValue 'LastUpdateCheck' (Get-Date).ToString('yyyy-MM-dd')
    [void](Start-WorkJob -Title 'Проверка обновлений Syswell' -Steps @( (S-Fn 'Invoke-SelfUpdate' @($u, $script:AppVersion, $script:ExePath)) ) -ActionId 'self-update' -NoRestore $true -SkipVerdict $true -OnDone {
        param($t, $x)
        $d = @(Get-JobData 'UPDATED')
        if ($d.Count -gt 0) {
            $p = $d[0].Split('|')
            $r = (Show-SwDialog $script:Window (('Syswell обновлён до версии ' + $p[1] + '. Перезапустить программу сейчас?')) $script:AppTitle 'YesNo' 'Question')
            if ($r -eq 'Yes') { Start-Process -FilePath $script:ExePath; $script:Window.Close() }
        }
    })
}

# ------------------------------------------------------------------------------------
#  Крупный шрифт и голосовые подсказки
# ------------------------------------------------------------------------------------
$script:Voice = [bool]$script:UiCfg['Voice']
$script:Synth = $null
function Speak-Text([string]$t) {
    if (-not $script:Voice -or -not $t) { return }
    try {
        if ($null -eq $script:Synth) {
            Add-Type -AssemblyName System.Speech
            $script:Synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
            $want = @{ ru = 'ru'; kk = 'kk'; en = 'en' }[$script:Lang]
            foreach ($v in $script:Synth.GetInstalledVoices()) { if ($v.VoiceInfo.Culture.TwoLetterISOLanguageName -eq $want) { $script:Synth.SelectVoice($v.VoiceInfo.Name); break } }
        }
        $script:Synth.SpeakAsyncCancelAll(); [void]$script:Synth.SpeakAsync($t)
    } catch {}
}
if ($script:UiCfg['BigFont']) {
    try { $script:Window.Content.LayoutTransform = New-Object System.Windows.Media.ScaleTransform(1.2, 1.2); $script:Window.Width = $script:Window.Width * 1.1 } catch {}
}

# ------------------------------------------------------------------------------------
#  Отчёты в Telegram
# ------------------------------------------------------------------------------------
function Show-TelegramDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'отчёты в Telegram' 600 830
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Отчёты в Telegram' 18 '#3DDC84' $true))
    $help = New-Tb ('Syswell будет присылать вам в Telegram оценку компьютера после еженедельной проверки и итоги обслуживания сети.' + "`n`n" +
        '1. В Telegram найдите бота @BotFather, отправьте ему /newbot и придумайте имя. Он пришлёт токен (длинная строка с двоеточием).' + "`n" +
        '2. Вставьте токен ниже и напишите своему новому боту любое сообщение, например «привет».' + "`n" +
        '3. Нажмите «Найти мой chat id», затем «Отправить проверку».') 13 '#8C9A93'
    $help.Margin = '0,8,0,12'; [void]$sp.Children.Add($help)
    [void]$sp.Children.Add((New-Tb 'Токен бота:' 13))
    $tbTok = New-Object System.Windows.Controls.TextBox; $tbTok.Margin = '0,4,0,10'; $tbTok.Text = Unprotect-Secret ([string]$c['TgToken']); [void]$sp.Children.Add($tbTok)
    [void]$sp.Children.Add((New-Tb 'Chat id (кому присылать):' 13))
    $tbChat = New-Object System.Windows.Controls.TextBox; $tbChat.Margin = '0,4,0,10'; $tbChat.Text = [string]$c['TgChat']; [void]$sp.Children.Add($tbChat)
    $cbBot = New-Object System.Windows.Controls.CheckBox; $cbBot.Content = 'Принимать команды (бот): статус, «что с ПК-05», перезагрузка кабинета...'; $cbBot.IsChecked = [bool]$c['BotOn']; $cbBot.Margin = '0,4,0,8'; [void]$sp.Children.Add($cbBot)
    [void]$sp.Children.Add((New-Tb 'Кто может управлять: ID пользователей Telegram через пробел (ваш chat id из личного чата разрешён всегда). Чужой человек увидит свой ID и отказ, а вам придёт уведомление.' 12 '#8C9A93'))
    $tbAllow = New-Object System.Windows.Controls.TextBox; $tbAllow.Margin = '0,4,0,6'; $tbAllow.Text = [string]$c['BotAllow']; [void]$sp.Children.Add($tbAllow)
    $pinSt = 'не задан'; if (Test-BotPinSet) { $pinSt = 'задан, оставьте поле пустым, чтобы не менять' }
    [void]$sp.Children.Add((New-Tb ('PIN-код для опасных команд (перезагрузка, выключение, обслуживание, сообщения), 4-8 цифр: ' + $pinSt) 12 '#8C9A93'))
    $pbPin = New-Object System.Windows.Controls.PasswordBox; $pbPin.Margin = '0,4,0,6'; $pbPin.MaxLength = 8; [void]$sp.Children.Add($pbPin)
    $bst = 'Бот выключен.'; if ($script:Bot.Run) { $bst = 'Бот работает, пока открыт Syswell на этом ПК. Напишите боту «помощь».'; if ($script:Bot.Err) { $bst = 'Бот: ошибка связи с Telegram: ' + $script:Bot.Err } }
    $tbBotSt = New-Tb $bst 12 '#8C9A93'; $tbBotSt.Margin = '0,0,0,8'; [void]$sp.Children.Add($tbBotSt)
    $st = New-Tb '' 13 '#E6EFEA'; $st.Margin = '0,4,0,12'; [void]$sp.Children.Add($st)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $bFind = New-DlgButton 'Найти мой chat id'; $bFind.Margin = '0,0,8,8'
    $bTest = New-DlgButton 'Отправить проверку'; $bTest.Margin = '0,0,8,8'
    $bSave = New-DlgButton 'Сохранить' 'BtnGreen'; $bSave.Margin = '0,0,8,8'
    $bOff = New-DlgButton 'Отключить'; $bOff.Margin = '0,0,8,8'
    foreach ($b in $bFind, $bTest, $bSave, $bOff) { [void]$wp.Children.Add($b) }
    [void]$sp.Children.Add($wp)
    $win.Content = $sp
    $tls = { try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch {} }
    $bFind.Add_Click({
        & $tls
        $tok = $tbTok.Text.Trim(); if (-not $tok) { $st.Text = 'Сначала вставьте токен бота.'; return }
        try {
            $r = Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/getUpdates') -TimeoutSec 15
            $msgs = @($r.result | Where-Object { $_.message } | ForEach-Object { $_.message })
            if ($msgs.Count -eq 0) { $st.Text = 'Сообщений боту пока нет. Напишите своему боту любое сообщение в Telegram и нажмите ещё раз.'; return }
            $m = $msgs[$msgs.Count - 1]
            $tbChat.Text = [string]$m.chat.id
            $st.Text = 'Найдено: ' + [string]$m.chat.first_name + ' ' + [string]$m.chat.last_name + ' (chat id ' + $m.chat.id + '). Теперь нажмите «Отправить проверку».'
        } catch { $st.Text = 'Не удалось связаться с Telegram: ' + $_.Exception.Message + ' Проверьте токен и интернет.' }
    })
    $bTest.Add_Click({
        & $tls
        try {
            [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tbTok.Text.Trim() + '/sendMessage') -Method Post -Body @{ chat_id = $tbChat.Text.Trim(); text = ('Syswell на ' + $env:COMPUTERNAME + ': проверка связи прошла успешно.') } -TimeoutSec 15)
            $st.Text = 'Сообщение отправлено. Если оно пришло, нажмите «Сохранить».'
        } catch { $st.Text = 'Не удалось отправить: ' + $_.Exception.Message }
    })
    $bSave.Add_Click({
        $pin = $pbPin.Password.Trim()
        if ($pin -and -not (Test-BotPinStrong $pin)) { $st.Text = 'PIN-код: 4-8 цифр, не одинаковые и не по порядку (не 1111, не 1234).'; return }
        if ($cbBot.IsChecked -and -not $pin -and -not (Test-BotPinSet)) { $st.Text = 'Чтобы включить бота, задайте PIN-код для опасных команд.'; return }
        if ($pin) { Set-BotPin $pin }
        $cc = Get-Cfg; $cc['TgToken'] = Protect-Secret $tbTok.Text.Trim(); $cc['TgChat'] = $tbChat.Text.Trim(); $cc['BotOn'] = [bool]$cbBot.IsChecked; $cc['BotAllow'] = ($tbAllow.Text -replace '[^\d\s\-]', ' ').Trim()
        # ПК, с которого добавили бота, — главный: его чат автоматически разрешён, сетевые настройки/кабинеты уже в конфиге (NetIps/NetUser)
        $cc['MainPc'] = $env:COMPUTERNAME
        if (-not $cc['BotAllow'] -and $cc['TgChat'] -match '^-?\d+$') { $cc['BotAllow'] = $cc['TgChat'] }
        Save-Cfg $cc
        try { Start-Bot } catch {}
        $msg = 'Telegram настроен: еженедельная проверка и обслуживание сети будут присылать итоги вам в Telegram.'
        if ($cbBot.IsChecked) { $msg += ' Бот включён: напишите ему «помощь» в личном чате. Опасные команды подтверждаются PIN-кодом, журнал команд: ' + $script:BotAuditPath }
        $win.Close(); Show-Verdict 'ok' $msg ''
    })
    $bOff.Add_Click({
        $cc = Get-Cfg; $cc['TgToken'] = ''; $cc['TgChat'] = ''; $cc['BotOn'] = $false; Save-Cfg $cc; $script:Bot.Run = $false
        $win.Close(); Show-Verdict 'info' 'Отчёты в Telegram отключены.' ''
    })
    [void]$win.ShowDialog()
}

# ------------------------------------------------------------------------------------
#  Тема и язык
# ------------------------------------------------------------------------------------
function Restart-Self {
    $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '"'
    if ($script:ExePath) { $argLine += ' -ExePath "' + $script:ExePath + '"' }
    if ($script:Mode -eq 'pro' -and $script:IsAdmin) { $argLine += ' -StartPro' }
    Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine
    $script:Window.Close()
}
function Show-ThemeDialog {
    $win = New-DarkWindow 'настройки' 520 600
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Тема / Тақырып / Theme' 16 '#3DDC84' $true))
    $rDark = New-Object System.Windows.Controls.RadioButton; $rDark.Content = 'Тёмная / Қараңғы / Dark'; $rDark.GroupName = 'th'; $rDark.Margin = '0,8,0,4'; $rDark.Foreground = Br '#E6EFEA'
    $rLight = New-Object System.Windows.Controls.RadioButton; $rLight.Content = 'Светлая / Ашық / Light'; $rLight.GroupName = 'th'; $rLight.Margin = '0,4,0,14'; $rLight.Foreground = Br '#E6EFEA'
    if ($script:Theme -eq 'light') { $rLight.IsChecked = $true } else { $rDark.IsChecked = $true }
    [void]$sp.Children.Add($rDark); [void]$sp.Children.Add($rLight)
    [void]$sp.Children.Add((New-Tb 'Язык / Тіл / Language' 16 '#3DDC84' $true))
    $langs = @(@('ru', 'Русский'), @('kk', 'Қазақша'), @('en', 'English'))
    $rl = @{}
    foreach ($l in $langs) {
        $r = New-Object System.Windows.Controls.RadioButton; $r.Content = $l[1]; $r.GroupName = 'lg'; $r.Margin = '0,6,0,0'; $r.Foreground = Br '#E6EFEA'
        if ($script:Lang -eq $l[0]) { $r.IsChecked = $true }
        $rl[$l[0]] = $r; [void]$sp.Children.Add($r)
    }
    $cc0 = Get-Cfg
    $chBig = New-Object System.Windows.Controls.CheckBox; $chBig.Content = 'Крупный шрифт / Ірі қаріп / Large text'; $chBig.Margin = '0,14,0,4'; $chBig.Foreground = Br '#E6EFEA'; $chBig.IsChecked = [bool]$cc0['BigFont']; [void]$sp.Children.Add($chBig)
    $chVoice = New-Object System.Windows.Controls.CheckBox; $chVoice.Content = 'Озвучивать результаты / Нәтижелерді дауыспен айту / Read results aloud'; $chVoice.Margin = '0,4,0,4'; $chVoice.Foreground = Br '#E6EFEA'; $chVoice.IsChecked = [bool]$cc0['Voice']; [void]$sp.Children.Add($chVoice)
    $chAnim = New-Object System.Windows.Controls.CheckBox; $chAnim.Content = 'Анимация «паутина» / «Өрмек» анимациясы / Web animation'; $chAnim.Margin = '0,4,0,4'; $chAnim.Foreground = Br '#E6EFEA'; $chAnim.IsChecked = ($cc0['Anim'] -ne $false); $chAnim.ToolTip = 'Выключите на слабом компьютере: журнал будет обычным текстом.'; [void]$sp.Children.Add($chAnim)
    $note = New-Tb 'Переводятся меню, плитки, кнопки, заголовки и список действий. Подробный журнал команд остаётся как есть.' 12 '#8C9A93'; $note.Margin = '0,12,0,12'; [void]$sp.Children.Add($note)
    $bOk = New-DlgButton 'Применить (программа перезапустится)' 'BtnGreen'; $bOk.Margin = '0'; $bOk.HorizontalAlignment = 'Left'
    [void]$sp.Children.Add($bOk)
    $hx = New-Tb (T 'Дополнительно') 16 '#3DDC84' $true; $hx.Margin = '0,20,0,8'; [void]$sp.Children.Add($hx)
    $wpx = New-Object System.Windows.Controls.WrapPanel
    $bSt = New-DlgButton (T 'Стресс-тест'); $bSt.Margin = '0,0,8,8'; $bSg = New-DlgButton (T 'Подпись программы'); $bSg.Margin = '0,0,8,8'
    [void]$wpx.Children.Add($bSt); [void]$wpx.Children.Add($bSg); [void]$sp.Children.Add($wpx)
    $bSt.Add_Click({ $win.Close(); try { Show-StressTest } catch { Show-Msg ('Не удалось открыть стресс-тест: ' + $_.Exception.Message) '' 'Warning' } })
    $bSg.Add_Click({ $win.Close(); Open-SignTool })
    $win.Content = $sp
    $bOk.Add_Click({
        $cc = Get-Cfg
        if ($rLight.IsChecked) { $cc['Theme'] = 'light' } else { $cc['Theme'] = 'dark' }
        foreach ($k in $rl.Keys) { if ($rl[$k].IsChecked) { $cc['Lang'] = $k } }
        $cc['BigFont'] = [bool]$chBig.IsChecked; $cc['Voice'] = [bool]$chVoice.IsChecked; $cc['Anim'] = [bool]$chAnim.IsChecked
        Save-Cfg $cc
        $win.Close()
        if ($script:Job -and -not $script:Job.Done) { Show-Msg 'Настройки сохранены. Они применятся после завершения текущей задачи и перезапуска программы.' ''; return }
        Restart-Self
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnTelegram.Add_Click({ try { Show-TelegramDialog } catch { Show-Msg ('Не удалось открыть настройки Telegram: ' + $_.Exception.Message) '' 'Warning' } })
# Быстрое переключение языка (кнопки RU / KZ / EN рядом с версией). Программа перезапускается на новом языке.
function Set-AppLang([string]$lang) {
    if ($lang -eq $script:Lang) { return }
    if ($script:Job -and -not $script:Job.Done) { Show-Msg 'Дождитесь окончания текущей задачи, потом смените язык.'; return }
    Set-CfgValue 'Lang' $lang
    Restart-Self
}
foreach ($p in @(@('BtnLangRu', 'ru'), @('BtnLangKk', 'kk'), @('BtnLangEn', 'en'))) {
    $b = $script:UI[$p[0]]
    $b.Tag = $p[1]
    if ($p[1] -eq $script:Lang) { $b.Foreground = Br '#3DDC84'; $b.BorderBrush = Br '#3DDC84'; $b.FontWeight = 'Bold' }
    $b.Add_Click({ param($s, $e) Set-AppLang ([string]$s.Tag) })
}
$script:UI.BtnSettingsSide.Add_Click({ try { Show-ThemeDialog } catch { Show-Msg ('Не удалось открыть настройки: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnTheme.Add_Click({ try { Show-ThemeDialog } catch { Show-Msg ('Не удалось открыть настройки: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnSimpleUndo.Add_Click({ Invoke-FixAction 'undo-today' })
$script:UI.BtnProUndo.Add_Click({ Invoke-FixAction 'undo-today' })
# ------------------------------------------------------------------------------------
#  ЭЦП и NCALayer (Казахстан) и набор программ для школ РК
# ------------------------------------------------------------------------------------
$script:SchoolApps = 'Google.Chrome Mozilla.Firefox 7zip.7zip ONLYOFFICE.DesktopEditors Adobe.Acrobat.Reader.64-bit VideoLAN.VLC Zoom.Zoom Telegram.TelegramDesktop'
function Show-EdsDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'ЭЦП, eGov и школа' 640 600
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'ЭЦП, NCALayer и eGov' 18 '#3DDC84' $true))
    $t = New-Tb 'Если на egov.kz, в кабинете налогоплательщика или в Kundelik не проходит подпись: «NCALayer не запущен», «ошибка сертификата», ключ не выбирается. Проверка ничего не меняет, починка сверяет часы, ставит сертификаты НУЦ РК с pki.gov.kz и перезапускает NCALayer.' 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $bChk = New-DlgButton 'Проверить ЭЦП' 'BtnGreen'; $bChk.Margin = '0,0,8,8'
    $bFix = New-DlgButton 'Починить ЭЦП'; $bFix.Margin = '0,0,8,8'
    $bNca = New-DlgButton 'Скачать NCALayer'; $bNca.Margin = '0,0,8,8'
    foreach ($b in $bChk, $bFix, $bNca) { [void]$wp.Children.Add($b) }
    [void]$sp.Children.Add($wp)
    $h2 = New-Tb 'Набор для школ РК' 18 '#3DDC84' $true; $h2.Margin = '0,18,0,0'; [void]$sp.Children.Add($h2)
    $t2 = New-Tb 'Программы ставятся тихо через winget, на рабочем столе всех пользователей появляются ярлыки Kundelik, eGov, Bilimland, OnlineMektep, e-Otinish и страницы загрузки NCALayer. Список можно поправить (идентификаторы winget через пробел).' 13 '#8C9A93'
    $t2.Margin = '0,8,0,8'; [void]$sp.Children.Add($t2)
    $tbApps = New-Object System.Windows.Controls.TextBox; $tbApps.TextWrapping = 'Wrap'; $tbApps.Height = 54; $tbApps.Margin = '0,0,0,10'
    $tbApps.Text = $script:SchoolApps; if ($c['SchoolApps']) { $tbApps.Text = [string]$c['SchoolApps'] }
    [void]$sp.Children.Add($tbApps)
    $wp2 = New-Object System.Windows.Controls.WrapPanel
    $bKit = New-DlgButton 'Установить на этот ПК' 'BtnGreen'; $bKit.Margin = '0,0,8,8'
    $bNet = New-DlgButton 'Ставить на все ПК при обслуживании сети'; $bNet.Margin = '0,0,8,8'
    foreach ($b in $bKit, $bNet) { [void]$wp2.Children.Add($b) }
    [void]$sp.Children.Add($wp2)
    $win.Content = $sp
    $bChk.Add_Click({
        $win.Close()
        [void](Start-WorkJob -Title 'Проверка ЭЦП и NCALayer' -Steps @( (S-Fn 'Invoke-EdsCheck') ) -NoRestore $true)
    })
    $bFix.Add_Click({
        $win.Close()
        [void](Start-WorkJob -Title 'Починка ЭЦП и NCALayer' -Steps @( (S-Fn 'Invoke-EdsFix') ) -NeedAdmin $true -Risk 'medium' -ActionId 'eds-fix')
    })
    $bNca.Add_Click({ Start-Process -FilePath 'https://ncl.pki.gov.kz/' })
    $bKit.Add_Click({
        $apps = $tbApps.Text.Trim(); Set-CfgValue 'SchoolApps' $apps
        $win.Close()
        [void](Start-WorkJob -Title 'Набор программ для школы' -Steps @( (S-Fn 'Invoke-SchoolKit' @($apps)) ) -NeedAdmin $true -Risk 'medium' -ActionId 'school-kit')
    })
    $bNet.Add_Click({
        $apps = $tbApps.Text.Trim(); Set-CfgValue 'SchoolApps' $apps
        $have = @($script:UI.TbNetApps.Text -split '[\s,;]+' | Where-Object { $_ })
        $add = @($apps -split '[\s,;]+' | Where-Object { $_ -and $have -notcontains $_ })
        $script:UI.TbNetApps.Text = (@($have) + @($add)) -join ' '
        $script:UI.ChkNetApps.IsChecked = $true
        try { Save-NetUi } catch {}
        $win.Close()
        Show-Verdict 'ok' ('Набор для школ добавлен в обслуживание сети (' + $add.Count + ' новых программ). Они установятся на все ПК при следующем обслуживании, из общего кэша главного ПК.') ''
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnEds.Add_Click({ try { Show-EdsDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
# ------------------------------------------------------------------------------------
#  Telegram-бот: команды с телефона (статус, «что с ПК-05», перезагрузка кабинета...)
# ------------------------------------------------------------------------------------
$script:Bot = [hashtable]::Synchronized(@{ Run = $false; Gen = 0; Err = ''; Offset = [int64]0; In = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]') })
$script:BotDenied = @{}
$script:BotJobChat = ''
$script:BotCode = {
    param($B, $tok, $gen)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    # Накопившиеся за время простоя сообщения пропускаем: берём только номер последнего.
    try {
        $w = Invoke-WebRequest -Uri ('https://api.telegram.org/bot' + $tok + '/getUpdates?offset=-1&timeout=0') -UseBasicParsing -TimeoutSec 20
        $r = [Text.Encoding]::UTF8.GetString($w.RawContentStream.ToArray()) | ConvertFrom-Json
        foreach ($x in @($r.result)) { if ([int64]$x.update_id + 1 -gt $B.Offset) { $B.Offset = [int64]$x.update_id + 1 } }
    } catch {}
    while ($B.Run -and $B.Gen -eq $gen) {
        try {
            $w = Invoke-WebRequest -Uri ('https://api.telegram.org/bot' + $tok + '/getUpdates?timeout=25&offset=' + $B.Offset) -UseBasicParsing -TimeoutSec 40
            $r = [Text.Encoding]::UTF8.GetString($w.RawContentStream.ToArray()) | ConvertFrom-Json
            foreach ($x in @($r.result)) { $B.Offset = [int64]$x.update_id + 1; $B.In.Enqueue(($x | ConvertTo-Json -Depth 8 -Compress)) }
            $B.Err = ''
        } catch { $B.Err = $_.Exception.Message; for ($i = 0; $i -lt 10 -and $B.Run -and $B.Gen -eq $gen; $i++) { Start-Sleep -Seconds 1 } }
    }
}
function Send-BotMsg([string]$chat, [string]$text, $kb = $null) {
    $tok = Unprotect-Secret ([string](Get-Cfg)['TgToken']); if (-not $tok -or -not $chat) { return }
    $body = @{ chat_id = $chat; text = $text }
    if ($kb) { $body['reply_markup'] = @{ inline_keyboard = $kb } }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/sendMessage') -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6 -Compress))) -TimeoutSec 15)
    } catch {}
}
function Invoke-BotApi([string]$method, $body) {
    $tok = Unprotect-Secret ([string](Get-Cfg)['TgToken']); if (-not $tok) { return }
    try { [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/' + $method) -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6 -Compress))) -TimeoutSec 15) } catch {}
}
function Start-Bot {
    $c = Get-Cfg
    $script:Bot.Run = $false
    if (-not $c['BotOn'] -or -not (Unprotect-Secret ([string]$c['TgToken']))) { return }
    $script:Bot.Gen = [int]$script:Bot.Gen + 1
    $script:Bot.Run = $true
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $script:BotPs = [powershell]::Create(); $script:BotPs.Runspace = $rs
    [void]$script:BotPs.AddScript($script:BotCode.ToString()).AddArgument($script:Bot).AddArgument((Unprotect-Secret ([string]$c['TgToken']))).AddArgument([int]$script:Bot.Gen)
    [void]$script:BotPs.BeginInvoke()
}
function Test-BotAllowed([string]$from) {
    $c = Get-Cfg
    $allow = @(([string]$c['BotAllow']) -split '[\s,;]+' | Where-Object { $_ })
    $main = [string]$c['TgChat']; if ($main -and -not $main.StartsWith('-')) { $allow += $main }
    return ($from -and ($allow -contains $from))
}
# --- Защита бота: PIN для опасных команд, блокировка после ошибок, лимит команд, журнал ---
$script:BotAwait = @{}
$script:BotFails = @{}
$script:BotLockUntil = @{}
$script:BotRate = @{}
$script:BotAuditPath = Join-Path $env:LOCALAPPDATA 'Syswell\telegram_audit.log'
function Get-BotPinHash([string]$pin, [byte[]]$salt) {
    $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($pin, $salt, 100000)
    try { return [Convert]::ToBase64String($kdf.GetBytes(32)) } finally { $kdf.Dispose() }
}
function Set-BotPin([string]$pin) {
    $salt = New-Object byte[] 16; (New-Object System.Security.Cryptography.RNGCryptoServiceProvider).GetBytes($salt)
    $cc = Get-Cfg; $cc['BotPinSalt'] = [Convert]::ToBase64String($salt); $cc['BotPinHash'] = Get-BotPinHash $pin $salt; Save-Cfg $cc
}
function Test-BotPinSet { $c = Get-Cfg; return [bool]([string]$c['BotPinHash'] -and [string]$c['BotPinSalt']) }
function Test-BotPin([string]$pin) {
    $c = Get-Cfg
    if (-not (Test-BotPinSet)) { return $false }
    $h = Get-BotPinHash $pin ([Convert]::FromBase64String([string]$c['BotPinSalt']))
    $a = [string]$c['BotPinHash']; if ($h.Length -ne $a.Length) { return $false }
    $d = 0; for ($i = 0; $i -lt $h.Length; $i++) { $d = $d -bor ([int][char]$h[$i] -bxor [int][char]$a[$i]) }
    return ($d -eq 0)
}
# Слабые PIN не принимаются: только цифры, 4-8 знаков, не 1111, не 1234/4321 и подобные.
function Test-BotPinStrong([string]$pin) {
    if ($pin -notmatch '^\d{4,8}$') { return $false }
    if ($pin -match '^(\d)\1+$') { return $false }
    if ('0123456789012345678'.Contains($pin) -or '9876543210987654321'.Contains($pin)) { return $false }
    return $true
}
function Write-BotAudit([string]$from, [string]$text, [string]$res) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:BotAuditPath))
        $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "`t" + $from + "`t" + (($text -replace '\s+', ' ') -replace '^\d{4,8}$', '****') + "`t" + $res + "`r`n"
        [IO.File]::AppendAllText($script:BotAuditPath, $line, (New-Object System.Text.UTF8Encoding $false))
    } catch {}
}
function Get-BotOwner { $m = [string](Get-Cfg)['TgChat']; if ($m -and -not $m.StartsWith('-')) { return $m }; return '' }
function Get-NetLinesFor([string]$group) {
    return (@($script:UI.TbNetIps.Text -split '\r?\n' | Where-Object { $_ -match '^\s*([^:\d][^:]*):' -and $Matches[1].Trim() -eq $group }) -join "`n")
}
function Get-IpCount([string]$text) {
    $n = 0
    foreach ($tok in @(($text -replace '(?m)^\s*[^:\d][^:]*:', ' ') -split '[\s,;]+')) {
        if ($tok -match '^\d+\.\d+\.\d+\.(\d+)-(\d+)$') { $n += [math]::Max(0, [int]$Matches[2] - [int]$Matches[1] + 1) } elseif ($tok -match '^\d+\.\d+\.\d+\.\d+$') { $n++ }
    }
    return $n
}
function Get-NetHistoryData {
    $h = @{}
    try { if (Test-Path -LiteralPath $script:HistPath) { $o = [IO.File]::ReadAllText($script:HistPath) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = @($p.Value) } } } catch {}
    return $h
}
function ConvertTo-PcKey([string]$s) { return (($s.ToUpper() -replace '[\s_\-\.]', '') -replace 'ПК', 'PC') }
# Цель команды: «все», группа («кабинет 12», «12»), имя ПК («ПК-05») или IP. Возвращает Label, Text (для обслуживания) и Ip (если один ПК).
function Resolve-BotTarget([string]$s) {
    $s = $s.Trim().TrimEnd('?', '.', '!', ' ')
    if ($s -match '^(все|всё|all|везде|все пк|все компьютеры)$') { return @{ Label = 'все компьютеры'; Text = $script:UI.TbNetIps.Text } }
    if ($s -match '^\d+\.\d+\.\d+\.\d+$') { return @{ Label = $s; Text = $s; Ip = $s } }
    if ($s -match '^(свой|мой|этот|главный|локальный)(\s+(ip|ип|пк|компьютер))?$') {
        $my = @(try { [Net.Dns]::GetHostAddresses($env:COMPUTERNAME) | Where-Object { $_.AddressFamily -eq 'InterNetwork' -and -not $_.ToString().StartsWith('127.') } | ForEach-Object { $_.ToString() } } catch {})
        if (-not $my.Count) { $my = @(try { Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | ForEach-Object { $_.IPAddress } } catch {}) }
        # Свой ПК всегда есть: без IP работаем по 127.0.0.1, а не падаем в поиск группы.
        if (-not $my.Count) { $my = @('127.0.0.1') }
        return @{ Label = $env:COMPUTERNAME + ' (' + $my[0] + ')'; Text = $my[0]; Ip = $my[0] }
    }
    $groups = @(Get-NetGroups)
    $hit = @($groups | Where-Object { $_ -ieq $s })
    if (-not $hit.Count) { $hit = @($groups | Where-Object { $_.ToLower().Contains($s.ToLower()) }) }
    if (-not $hit.Count -and $s -match '(\d+)\s*$') { $num = $Matches[1]; $hit = @($groups | Where-Object { $_ -match ('(^|\D)' + $num + '(\D|$)') }) }
    if ($hit.Count -eq 1) { return @{ Label = $hit[0]; Text = (Get-NetLinesFor $hit[0]) } }
    if ($hit.Count -gt 1) { return @{ Error = ('Подходит несколько групп: ' + ($hit -join ', ') + '. Напишите точнее.') } }
    $key = ConvertTo-PcKey $s
    foreach ($r in $script:dtNet.Rows) { if ([string]$r['Name'] -and (ConvertTo-PcKey ([string]$r['Name'])) -eq $key) { return @{ Label = [string]$r['Name']; Text = [string]$r['Ip']; Ip = [string]$r['Ip'] } } }
    $h = Get-NetHistoryData
    foreach ($k in $h.Keys) { if ((ConvertTo-PcKey $k) -eq $key) { $last = $h[$k][$h[$k].Count - 1]; return @{ Label = $k; Text = [string]$last.ip; Ip = [string]$last.ip } } }
    $known = if ($groups.Count) { ' Есть группы: ' + (($groups | Select-Object -First 15) -join ', ') + '.' } else { '' }
    return @{ Error = ('Не нашёл «' + $s + '». Напишите номер кабинета, имя ПК, IP или «свой».' + $known) }
}
function Get-BotStatus {
    $t = 'Syswell на ' + $env:COMPUTERNAME + "`n"
    if ($script:Job -and -not $script:Job.Done) { $t += 'Сейчас выполняется: ' + $script:Job.Title + "`n" } else { $t += "Сейчас свободен.`n" }
    $h = Get-NetHistoryData
    if ($h.Count) {
        $last = @(); foreach ($k in $h.Keys) { $x = $h[$k][$h[$k].Count - 1]; $last += [pscustomobject]@{ Pc = $k; S = [string]$x.s; D = [string]$x.d; Disk = [string]$x.disk } }
        $sc = @($last | Where-Object { $_.S -match '^\d+$' } | ForEach-Object { [int]$_.S })
        $t += 'Компьютеров в истории: ' + $last.Count
        if ($sc.Count) { $t += ', средняя оценка ' + [math]::Round(($sc | Measure-Object -Average).Average) + ' из 100' }
        $t += "`nПоследнее обслуживание: " + (@($last | Sort-Object D -Descending)[0].D) + "`n"
        $bad = @($last | Where-Object { $_.S -match '^\d+$' -and [int]$_.S -lt 60 } | Sort-Object { [int]$_.S } | Select-Object -First 5)
        if ($bad.Count) { $t += 'Требуют внимания: ' + (($bad | ForEach-Object { $_.Pc + ' (' + $_.S + ')' }) -join ', ') + "`n" }
    } else { $t += "Сетевое обслуживание ещё не запускалось.`n" }
    try { $seen = [string](Get-Cfg)['RepSeen']; $new = @(Get-InboxItems | Where-Object { $_[0].BaseName -gt $seen }).Count; if ($new) { $t += 'Новых сообщений о проблемах: ' + $new + "`n" } } catch {}
    if ($script:PxeSrv -and $script:PxeSrv.Running) { $t += 'Сервер сетевой загрузки включён.' + "`n" }
    return $t.TrimEnd()
}
function Get-BotPcInfo([string]$s) {
    $r = Resolve-BotTarget $s
    if ($r.Error) { return $r.Error }
    if (-not $r.Ip) { return ('«' + $r.Label + '» - это группа. Для неё доступны: перезагрузи, выключи, обслужи, разбуди, напиши.') }
    $t = $r.Label + ' (' + $r.Ip + ')' + "`n"
    $on = $false; try { $on = Test-Connection -ComputerName $r.Ip -Count 1 -Quiet -ErrorAction Stop } catch {}
    if ($on) { $t += "Сейчас включён и в сети.`n" } else { $t += "Сейчас не отвечает (выключен или нет сети).`n" }
    $h = Get-NetHistoryData; $key = ConvertTo-PcKey $r.Label
    foreach ($k in $h.Keys) {
        if ((ConvertTo-PcKey $k) -ne $key) { continue }
        $l = @($h[$k]); $x = $l[$l.Count - 1]
        $t += 'Оценка: ' + [string]$x.s + ' из 100 (обслужен ' + [string]$x.d + ')'
        if ($l.Count -gt 1) { $p = [string]$l[$l.Count - 2].s; if ($p -match '^\d+$' -and [string]$x.s -match '^\d+$') { $d = [int]$x.s - [int]$p; if ($d -gt 0) { $t += ', лучше на ' + $d } elseif ($d -lt 0) { $t += ', хуже на ' + (-$d) } } }
        $t += "`n"
        if ([string]$x.disk) { $t += 'Диск: ' + [string]$x.disk + "`n" }
    }
    try {
        $msgs = @(Get-InboxItems | Where-Object { (ConvertTo-PcKey ([string]$_[1].pc)) -eq $key } | Select-Object -First 3)
        foreach ($m in $msgs) { $t += 'Жалоба ' + [string]$m[1].time + ': ' + [string]$m[1].text + "`n" }
    } catch {}
    return $t.TrimEnd()
}
$script:BotHelp = @'
Команды Syswell (можно без косой черты):
статус - что с сетью и чем занят Syswell
кабинеты - список групп
что с ПК-05 - оценка, диск, жалобы и в сети ли ПК
сообщения - последние жалобы пользователей
перезагрузи кабинет 12 / все / ПК-05 - нужен PIN-код
выключи кабинет 12 - нужен PIN-код
обслужи кабинет 12 - проверка, починка, драйверы, программы (нужен PIN-код)
обслужи / обслужи свой IP - обслужить этот ПК (где стоит бот)
разбуди кабинет 12 - включить по сети (Wake-on-LAN)
отмени кабинет 12 - отменить перезагрузку или выключение
напиши кабинет 12: текст - сообщение на экраны (нужен PIN-код)
Бот отвечает только в личном чате и только разрешённым людям.
'@
function Invoke-BotCommand([string]$chat, [string]$text, [string]$from = '') {
    $t = ($text.Trim() -replace '^/', '' -replace '^(\w+)@\w+', '$1').Trim()
    $l = $t.ToLower()
    if ($l -match '^(start|help|помощь|команды|\?)$') { Send-BotMsg $chat $script:BotHelp; return }
    if ($l -match '^(status|статус|состояние|как дела)$') { Send-BotMsg $chat (Get-BotStatus); return }
    if ($l -match '^(кабинеты|группы|groups)$') {
        $g = @(Get-NetGroups)
        if (-not $g.Count) { Send-BotMsg $chat 'Группы не заданы. В Syswell на странице «Сеть» впишите строки вида «Кабинет 12: 192.168.1.10-40».'; return }
        Send-BotMsg $chat ('Группы: ' + "`n" + (($g | ForEach-Object { $_ + ' - ' + (Get-IpCount (Get-NetLinesFor $_)) + ' ПК' }) -join "`n")); return
    }
    if ($l -match '^(сообщения|жалобы|inbox)$') {
        $all = @(Get-InboxItems | Select-Object -First 5)
        if (-not $all.Count) { Send-BotMsg $chat 'Сообщений о проблемах нет.'; return }
        Send-BotMsg $chat (($all | ForEach-Object { [string]$_[1].time + ' ' + [string]$_[1].pc + ' (' + [string]$_[1].user + '): ' + [string]$_[1].text }) -join "`n`n"); return
    }
    if ($l -match '^(что с|что на|пк|pc|комп\w*|инфо)\s+(.+)$') { Send-BotMsg $chat (Get-BotPcInfo $t.Substring($Matches[1].Length)); return }
    if ($l -match '^(напиши|сообщение|msg)\s+(.+?)\s*:\s*(.+)$') { Request-BotAction $chat 'msg' $t.Substring($Matches[1].Length).Split(':')[0] ($t.Substring($t.IndexOf(':') + 1).Trim()) $true $from; return }
    $map = @(@('^(перезагрузи\w*|перезапусти\w*|reboot|restart)\s+(.+)$', 'reboot', $true), @('^(выключи\w*|off|shutdown)\s+(.+)$', 'off', $true),
        @('^(обслужи\w*|почини\w*|запусти\w*|service)\s*(.*)$', 'service', $true), @('^(разбуди\w*|включи\w*|wake)\s+(.+)$', 'wake', $false),
        @('^(отмени\w*|cancel)\s*(.*)$', 'cancel', $false))
    foreach ($m in $map) {
        if ($l -match $m[0]) { $tg = $t.Substring($Matches[1].Length).Trim(); if (-not $tg) { $tg = if ($m[1] -eq 'service') { 'свой' } else { 'все' } }; Request-BotAction $chat $m[1] $tg '' $m[2] $from; return }
    }
    Send-BotMsg $chat 'Не понял команду. Напишите «помощь».'
}
$script:BotKindRu = @{ reboot = 'Перезагрузить'; off = 'Выключить'; service = 'Обслужить'; wake = 'Включить'; cancel = 'Отменить перезагрузку/выключение'; msg = 'Показать сообщение' }
function Request-BotAction([string]$chat, [string]$kind, [string]$target, [string]$msg, [bool]$confirm, [string]$from = '') {
    $r = Resolve-BotTarget $target
    if ($r.Error) { Send-BotMsg $chat $r.Error; return }
    if (-not ([string]$r.Text).Trim()) { Send-BotMsg $chat 'Список IP для этой цели пуст. Заполните адреса на странице «Сеть».'; return }
    $p = @{ Kind = $kind; Text = [string]$r.Text; Label = [string]$r.Label; Msg = $msg; Exp = (Get-Date).AddMinutes(2); From = $from }
    if (-not $confirm) { Write-BotAudit $from ($kind + ' ' + $p.Label) 'выполнено'; Invoke-BotAction $p $chat; return }
    if (-not (Test-BotPinSet)) { Send-BotMsg $chat 'Опасные команды выключены: в Syswell не задан PIN-код бота (Pro - «Отчёты в Telegram»).'; Write-BotAudit $from ($kind + ' ' + $p.Label) 'отказ: PIN не задан'; return }
    if ($script:BotLockUntil[$from] -and $script:BotLockUntil[$from] -gt (Get-Date)) { Send-BotMsg $chat ('Опасные команды заблокированы до ' + $script:BotLockUntil[$from].ToString('HH:mm') + ' из-за неверного PIN-кода.'); return }
    $script:BotAwait[$chat] = $p
    $n = Get-IpCount $p.Text
    $q = $script:BotKindRu[$kind] + ': ' + $p.Label + ' (' + $n + ' ПК).'
    if ($kind -in 'reboot', 'off') { $q += ' У пользователей будет 1 минута, чтобы сохранить работу.' }
    $q += "`n" + 'Для подтверждения отправьте PIN-код Syswell (действует 2 минуты, сообщение с PIN будет удалено). Для отмены напишите «отмена».'
    Send-BotMsg $chat $q
}
function Invoke-BotAction($p, [string]$chat) {
    if (-not $script:IsAdmin) { Send-BotMsg $chat 'Syswell на главном ПК запущен без прав администратора: команды по сети недоступны. Запустите Syswell от имени администратора.'; return }
    if ($script:Job -and -not $script:Job.Done) { Send-BotMsg $chat ('Сейчас выполняется: ' + $script:Job.Title + '. Повторите команду, когда закончится.'); return }
    $o = Get-NetCfgJson | ConvertFrom-Json
    $o.ips = $p.Text; $o.wol = $false
    $o | Add-Member -NotePropertyName only -NotePropertyValue @() -Force
    $json = $o | ConvertTo-Json -Depth 4 -Compress
    $script:BotJobChat = $chat
    $done = { param($t, $x) $v = $null; if ($script:Job) { $v = $script:Job.Verdict }; $txt = 'Готово.'; if ($v) { $txt = [string]$v.Text }; Send-BotMsg $script:BotJobChat ('Syswell: ' + $txt) }
    $ok = $false
    switch ($p.Kind) {
        'wake' { $ok = Start-WorkJob -Title ('Telegram: включить ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetWake' @($json)) ) -NoRestore $true -OnDone $done }
        'service' {
            $script:NetOut = $o.out; Reset-NetProgress ('Обслуживание по команде из Telegram: ' + $p.Label)
            $ok = Start-WorkJob -Title ('Telegram: обслужить ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetDeploy' @($json)) ) -ActionId 'net-deploy' -NoRestore $true -OnDone { param($t, $x) Save-MacCache; if ($script:NetOut -and (Test-Path -LiteralPath $script:NetOut)) { $script:UI.BtnNetOpen.IsEnabled = $true }; $v = $null; if ($script:Job) { $v = $script:Job.Verdict }; $txt = 'Обслуживание закончено.'; if ($v) { $txt = [string]$v.Text }; Send-BotMsg $script:BotJobChat ('Syswell: ' + $txt) }
        }
        default {
            $script:dtNet.Rows.Clear()
            $ok = Start-WorkJob -Title ('Telegram: ' + $script:BotKindRu[$p.Kind] + ' ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetCommand' @($json, $p.Kind, [string]$p.Msg)) ) -ActionId 'net-cmd' -NoRestore $true -OnDone $done
        }
    }
    if ($ok) {
        Send-BotMsg $chat ('Выполняю: ' + $script:BotKindRu[$p.Kind] + ' - ' + $p.Label + '.')
        $own = Get-BotOwner
        if ($own -and $p.From -and $p.From -ne $own -and $p.Kind -notin 'wake', 'cancel') { Send-BotMsg $own ('Syswell: пользователь ' + $p.From + ' выполнил команду «' + $script:BotKindRu[$p.Kind] + ' - ' + $p.Label + '».') }
    } else { Send-BotMsg $chat 'Не удалось запустить команду на главном ПК.' }
}
function Invoke-BotUpdate($u) {
    # Кнопки больше не подтверждают действия (только PIN-код), нажатия просто гасим.
    if ($u.callback_query) { Invoke-BotApi 'answerCallbackQuery' @{ callback_query_id = [string]$u.callback_query.id }; return }
    $m = $u.message
    if (-not $m -or -not $m.text) { return }
    $from = [string]$m.from.id; $chat = [string]$m.chat.id; $text = [string]$m.text
    # Старые сообщения (накопились, пока Syswell был закрыт) не выполняем: иначе команда «перезагрузи все» сработала бы позже, в неожиданный момент.
    $now = [int64](([DateTime]::UtcNow - [DateTime]'1970-01-01').TotalSeconds)
    if ([int64]$m.date -lt $now - 120) { Write-BotAudit $from $text 'пропущено: старое сообщение'; return }
    if (-not (Test-BotAllowed $from)) {
        Write-BotAudit $from $text 'отказ: нет доступа'
        if (-not $script:BotDenied.ContainsKey($from)) {
            $script:BotDenied[$from] = 1
            if ([string]$m.chat.type -eq 'private') { Send-BotMsg $chat ('Нет доступа. Ваш ID в Telegram: ' + $from + '.') }
            [void](Send-TgMain ('Syswell: попытка управлять ботом без доступа. Пользователь ' + [string]$m.from.first_name + ' @' + [string]$m.from.username + ', ID ' + $from + '.'))
        }
        return
    }
    # Только личный чат: в группе ответы (адреса, состояние ПК) увидели бы посторонние.
    if ([string]$m.chat.type -ne 'private') { Write-BotAudit $from $text 'отказ: не личный чат'; return }
    # Не больше 20 сообщений в минуту от одного человека.
    $rl = @($script:BotRate[$from] | Where-Object { $_ -gt (Get-Date).AddMinutes(-1) }); $rl += (Get-Date); $script:BotRate[$from] = $rl
    if ($rl.Count -gt 20) { if ($rl.Count -eq 21) { Send-BotMsg $chat 'Слишком много команд. Подождите минуту.' }; return }
    $p = $script:BotAwait[$chat]
    if ($p) {
        $script:BotAwait.Remove($chat)
        if ($text.Trim() -match '^\d{4,8}$') {
            Invoke-BotApi 'deleteMessage' @{ chat_id = $chat; message_id = $m.message_id }
            if ($script:BotLockUntil[$from] -and $script:BotLockUntil[$from] -gt (Get-Date)) { Send-BotMsg $chat 'Опасные команды временно заблокированы.'; return }
            if ($p.From -ne $from -or $p.Exp -lt (Get-Date)) { Send-BotMsg $chat 'Запрос устарел. Отправьте команду ещё раз.'; return }
            if (Test-BotPin $text.Trim()) {
                $script:BotFails[$from] = 0
                Write-BotAudit $from ($p.Kind + ' ' + $p.Label) 'подтверждено PIN, выполнено'
                Invoke-BotAction $p $chat
            } else {
                $f = [int]$script:BotFails[$from] + 1; $script:BotFails[$from] = $f
                Write-BotAudit $from ($p.Kind + ' ' + $p.Label) ('неверный PIN (' + $f + ')')
                if ($f -ge 3) {
                    $script:BotLockUntil[$from] = (Get-Date).AddMinutes(30); $script:BotFails[$from] = 0
                    Send-BotMsg $chat 'Неверный PIN-код 3 раза подряд. Опасные команды заблокированы на 30 минут.'
                    [void](Send-TgMain ('Syswell: 3 неверных PIN-кода от пользователя ' + $from + '. Опасные команды для него заблокированы на 30 минут. Если это не вы, смените PIN и проверьте список доступа.'))
                } else { Send-BotMsg $chat ('Неверный PIN-код. Команда отменена. Осталось попыток: ' + (3 - $f) + '.') }
            }
            return
        }
        if ($text.Trim().ToLower() -in 'отмена', 'нет', 'cancel', '/cancel') { Send-BotMsg $chat 'Отменено.'; Write-BotAudit $from ($p.Kind + ' ' + $p.Label) 'отменено'; return }
        Send-BotMsg $chat 'Подтверждение отменено.'
    }
    Write-BotAudit $from $text 'команда'
    Invoke-BotCommand $chat $text $from
}
$script:BotTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:BotTimer.Interval = [TimeSpan]::FromSeconds(1.5)
$script:BotTimer.Add_Tick({
    $x = $null; $n = 0
    while ($n -lt 10 -and $script:Bot.In.TryDequeue([ref]$x)) { $n++; try { Invoke-BotUpdate ($x | ConvertFrom-Json) } catch { Append-Log ('Telegram-бот: ' + $_.Exception.Message) } }
})
$script:BotTimer.Start()
$script:Window.Add_Closed({ $script:Bot.Run = $false; try { if ($script:PxeSrv) { $script:PxeSrv.Stop() } } catch {} })
if (-not $NetAuto) { try { Start-Bot } catch {} }

# ------------------------------------------------------------------------------------
#  Сетевая загрузка Syswell Recovery (PXE) и переустановка Windows на кабинет
# ------------------------------------------------------------------------------------
$script:PxeRoot = Join-Path $env:ProgramData 'Syswell\pxe'
$script:PxeDeploy = Join-Path $env:ProgramData 'Syswell\deploy'
$script:PxePort = 8767
$script:PxeSrv = $null
$script:PxeLog = New-Object System.Collections.ArrayList
$script:PxeLogTb = $null
$script:PxeReady = @{}
$script:PxeReadyAt = [datetime]::MinValue
$script:PxeClient = @'
# Syswell: сетевой режим WinPE. Спрашивает главный ПК, что делать: переустановить Windows или открыть Syswell Recovery.
$ErrorActionPreference = 'SilentlyContinue'
$ini = @{}; foreach ($l in Get-Content 'X:\Syswell\pxe.ini') { if ($l -match '^(\w+)=(.*)$') { $ini[$Matches[1]] = $Matches[2].Trim() } }
$base = 'http://' + $ini['server'] + ':' + $ini['port'] + '/pxe/'
$mac = ''
for ($i = 0; $i -lt 30 -and -not $mac; $i++) {
    $a = Get-WmiObject Win32_NetworkAdapterConfiguration | Where-Object { $_.IPEnabled -and $_.IPAddress -and ([string]$_.IPAddress[0] -notmatch '^169\.254') } | Select-Object -First 1
    if ($a) { $mac = ([string]$a.MACAddress -replace '[^0-9A-Fa-f]', '').ToUpper() } else { Start-Sleep -Seconds 2 }
}
$mode = 'recovery'
if ($mac) { try { $mode = (New-Object Net.WebClient).DownloadString($base + 'mode?mac=' + $mac).Trim() } catch {} }
if ($mode -eq 'reinstall') {
    try {
        (New-Object Net.WebClient).DownloadFile($base + 'file?mac=' + $mac + '&n=deploy.cmd', 'X:\deploy.cmd')
        Start-Process -FilePath 'cmd.exe' -ArgumentList '/c X:\deploy.cmd' -Wait
        return
    } catch {}
}
Start-Process -FilePath 'cmd.exe' -ArgumentList '/c X:\Windows\System32\syswell.cmd'
'@
$script:PxeDeployCmd = @'
@echo off
chcp 866 >nul
setlocal EnableExtensions EnableDelayedExpansion
title Syswell: переустановка Windows
color 1F
set "B=http://__SRV__:__PORT__/pxe/"
set "MAC=__MAC__"
echo.
echo   ==============================================================
echo    SYSWELL: ПЕРЕУСТАНОВКА WINDOWS ПО СЕТИ (__NAME__)
echo   ==============================================================
echo    Все данные на диске этого компьютера будут удалены.
echo    Чтобы отменить, выключите компьютер в течение 15 секунд.
echo.
ping -n 16 127.0.0.1 >nul
call :st "Подключаю общую папку главного ПК"
net use Z: \\__SRV__\SyswellDeploy$ /user:__SRVNAME__\__DUSER__ "__DPASS__" >nul 2>&1
if errorlevel 1 (call :st "ОШИБКА: нет доступа к общей папке главного ПК" & goto fail)
set "FW=BIOS"
for /f "tokens=3" %%A in ('reg query HKLM\System\CurrentControlSet\Control /v PEFirmwareType 2^>nul ^| find "PEFirmwareType"') do if "%%A"=="0x2" set "FW=UEFI"
call :st "Выбираю диск"
powershell -NoProfile -Command "$d = $null; foreach ($v in Get-Volume) { if ($v.DriveLetter -and [string]$v.DriveLetter -ne 'X' -and (Test-Path ([string]$v.DriveLetter + ':\Windows\System32\config\SYSTEM'))) { $d = (Get-Partition -DriveLetter $v.DriveLetter).DiskNumber; break } }; if ($null -eq $d) { $d = (Get-Disk | Where-Object { $_.BusType -ne 'USB' -and $_.Size -gt 30GB } | Sort-Object Number | Select-Object -First 1).Number }; [string]$d" > X:\disk.txt
set "DISK="
set /p DISK=<X:\disk.txt
if not defined DISK (call :st "ОШИБКА: не найден диск для Windows" & goto fail)
call :st "Размечаю диск !DISK! (%FW%)"
>X:\dp.txt echo select disk !DISK!
>>X:\dp.txt echo clean
if "%FW%"=="UEFI" (
  >>X:\dp.txt echo convert gpt
  >>X:\dp.txt echo create partition efi size=260
  >>X:\dp.txt echo format quick fs=fat32 label=System
  >>X:\dp.txt echo assign letter=S
  >>X:\dp.txt echo create partition msr size=16
) else (
  >>X:\dp.txt echo convert mbr
  >>X:\dp.txt echo create partition primary size=500
  >>X:\dp.txt echo format quick fs=ntfs label=System
  >>X:\dp.txt echo assign letter=S
  >>X:\dp.txt echo active
)
>>X:\dp.txt echo create partition primary
>>X:\dp.txt echo format quick fs=ntfs label=Windows
>>X:\dp.txt echo assign letter=W
diskpart /s X:\dp.txt
if errorlevel 1 (call :st "ОШИБКА: не удалось разметить диск" & goto fail)
call :st "Записываю Windows (10-25 минут)"
dism /Apply-Image /ImageFile:Z:\__FILE__ /Index:__INDEX__ /ApplyDir:W:\
if errorlevel 1 (call :st "ОШИБКА: не удалось записать Windows" & goto fail)
call :st "Делаю диск загрузочным"
bcdboot W:\Windows /s S: /f %FW%
if errorlevel 1 (call :st "ОШИБКА: bcdboot" & goto fail)
if exist Z:\drivers\*.inf (call :st "Добавляю драйверы из общей папки" & dism /Image:W:\ /Add-Driver /Driver:Z:\drivers /Recurse >nul)
if exist Z:\drivers\*\ (call :st "Добавляю драйверы из общей папки" & dism /Image:W:\ /Add-Driver /Driver:Z:\drivers /Recurse >nul)
md W:\Windows\Panther 2>nul
powershell -NoProfile -Command "(New-Object Net.WebClient).DownloadFile('%B%file?mac=%MAC%&n=unattend.xml','W:\Windows\Panther\unattend.xml')"
if not exist W:\Windows\Panther\unattend.xml (call :st "ОШИБКА: главный ПК не отдал файл ответов" & goto fail)
md W:\Windows\Setup\Scripts 2>nul
copy /y Z:\SetupComplete.cmd W:\Windows\Setup\Scripts\SetupComplete.cmd >nul
md W:\ProgramData\Syswell 2>nul
if exist Z:\Syswell.exe copy /y Z:\Syswell.exe W:\ProgramData\Syswell\Syswell.exe >nul
copy /y Z:\ready.ps1 W:\ProgramData\Syswell\ready.ps1 >nul
>W:\ProgramData\Syswell\pxe_mac.txt echo %MAC%
call :st "Windows записана, перезагружаю"
powershell -NoProfile -Command "try { [void](New-Object Net.WebClient).DownloadString('%B%done?mac=%MAC%') } catch {}"
net use Z: /delete /y >nul 2>&1
wpeutil reboot
exit /b 0
:fail
echo.
echo   Переустановка остановлена. Компьютер не перезагружается, чтобы можно было прочитать ошибку.
echo   Для повтора перезагрузите его по сети ещё раз.
pause
exit /b 1
:st
echo.
echo   [%time:~0,8%] %~1
powershell -NoProfile -Command "try { [void](New-Object Net.WebClient).DownloadString('%B%log?mac=%MAC%&m=' + [uri]::EscapeDataString('%~1')) } catch {}"
exit /b 0
'@
$script:PxeUnattend = @'
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>__NAME__</ComputerName>
      <TimeZone>__TZ__</TimeZone>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>0419:00000419;0409:00000409</InputLocale>
      <SystemLocale>ru-RU</SystemLocale>
      <UserLocale>ru-RU</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>__USER__</Name>
            <Group>Administrators</Group>
            <Password><Value>__PASS__</Value><PlainText>true</PlainText></Password>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
    </component>
  </settings>
</unattend>
'@
$script:PxeSetupComplete = @'
@echo off
rem Syswell: first start after network reinstall. Prepares the PC for network maintenance and tells the main PC it is ready.
sc config LanmanServer start= auto >nul
net start LanmanServer >nul 2>&1
sc config Schedule start= auto >nul
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v LocalAccountTokenFilterPolicy /t REG_DWORD /d 1 /f >nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502'; Enable-NetFirewallRule -Group '@FirewallAPI.dll,-33252'; Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' } | ForEach-Object { Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private }"
del /f /q "%WINDIR%\Panther\unattend.xml" >nul 2>&1
del /f /q "%WINDIR%\Panther\unattend\unattend.xml" >nul 2>&1
schtasks /create /tn "Syswell ready" /ru SYSTEM /sc onstart /tr "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\ProgramData\Syswell\ready.ps1" /f >nul
schtasks /run /tn "Syswell ready" >nul
'@
$script:PxeReadyPs = @'
# Syswell: сообщить главному ПК, что Windows переустановлена (повторяет до 15 минут, потом при следующем включении).
$mac = ([string](Get-Content (Join-Path $env:ProgramData 'Syswell\pxe_mac.txt') | Select-Object -First 1)).Trim()
for ($i = 0; $i -lt 90; $i++) {
    try {
        $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' } | Select-Object -First 1).IPAddress
        if ($ip) { [void](New-Object Net.WebClient).DownloadString('http://__SRV__:__PORT__/pxe/ready?mac=' + $mac + '&ip=' + $ip); & schtasks.exe /delete /tn 'Syswell ready' /f | Out-Null; break }
    } catch {}
    Start-Sleep -Seconds 10
}
'@
# Команда для включённых ПК: один раз загрузиться по сети (UEFI) и перезагрузиться.
$script:PxeNextBoot = @'
$o = (& bcdedit.exe /enum firmware) -join "`n"; $id = $null
foreach ($b in ($o -split "`n\s*`n")) {
    if ($b -match '(?im)^(description|описание)\s+.*(ipv4|pxe|network|сеть|сетев|lan|ethernet|nic)' -and $b -notmatch '(?i)ipv6') { $m = [regex]::Match($b, '\{[0-9a-fA-F\-]{36}\}'); if ($m.Success) { $id = $m.Value; break } }
}
if ($id) { & bcdedit.exe /set '{fwbootmgr}' bootsequence $id; & shutdown.exe /r /t 30 /c 'Syswell: перезагрузка в сетевую загрузку через 30 секунд' }
else { & msg.exe * 'Syswell: в UEFI не найден пункт сетевой загрузки (PXE). Включите Network Boot / PXE в настройках UEFI.' }
'@
function Get-PxeServerIp {
    try {
        $c = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4DefaultGateway -and $_.IPv4Address })
        if ($c.Count) { return [string]$c[0].IPv4Address[0].IPAddress }
    } catch {}
    $a = @(Get-MyIpsUi); if ($a.Count) { return $a[0] }
    return ''
}
function Get-MyIpsUi { try { return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' } | ForEach-Object { $_.IPAddress }) } catch { return @() } }
function Test-PxeReady { return ((Test-Path -LiteralPath (Join-Path $script:PxeRoot 'bootmgfw.efi')) -and (Test-Path -LiteralPath (Join-Path $script:PxeRoot 'Boot\BCD')) -and (Test-Path -LiteralPath (Join-Path $script:PxeRoot 'sources\boot.wim'))) }
function Get-PxeDeployInfo { try { return ([IO.File]::ReadAllText((Join-Path $script:PxeDeploy 'deploy.json')) | ConvertFrom-Json) } catch { return $null } }
function Add-PxeLog([string]$s) {
    $line = (Get-Date).ToString('HH:mm:ss') + '  ' + $s
    [void]$script:PxeLog.Add($line); while ($script:PxeLog.Count -gt 400) { $script:PxeLog.RemoveAt(0) }
    if ($script:PxeLogTb) { Add-WebLogLine $script:PxeLogTb $line }
}
function Start-PxeServer {
    if ($script:PxeSrv -and $script:PxeSrv.Running) { return '' }
    if (-not $script:IsAdmin) { return 'нужны права администратора' }
    if (-not (Test-PxeReady)) { return 'сначала нажмите «Подготовить»' }
    if (-not ('SyswellPxeServer' -as [type])) { Add-Type -TypeDefinition $script:PxeCs -Language CSharp }
    $ip = Get-PxeServerIp
    if (-not $ip) { return 'нет подключения к сети' }
    $script:PxeSrv = New-Object SyswellPxeServer($script:PxeRoot, $ip, $script:PxePort)
    $e = $script:PxeSrv.Start()
    if ($e) { $script:PxeSrv = $null; return $e }
    return ''
}
function Stop-PxeServer { if ($script:PxeSrv) { try { $script:PxeSrv.Stop() } catch {}; $script:PxeSrv = $null; Add-PxeLog 'Сервер сетевой загрузки выключен.' } }
function Get-PxeMacName([string]$mac) {
    foreach ($k in $script:MacCache.Keys) {
        if ((([string]$script:MacCache[$k]) -replace '[^0-9A-Fa-f]', '').ToUpper() -eq $mac) {
            foreach ($r in $script:dtNet.Rows) { if ([string]$r['Ip'] -eq $k -and [string]$r['Name']) { return ([string]$r['Name'] + ' (' + $k + ')') } }
            return $k
        }
    }
    return $mac
}
# Подготовить ответы для переустановки выбранных ПК (по MAC-адресам). Возвращает число ПК.
function Set-PxeArmed([string[]]$ips) {
    $di = Get-PxeDeployInfo
    $user = ($script:UI.TbNetUser.Text.Trim() -replace '^.*\\', '' -replace '@.*$', ''); $pass = $script:UI.PbNetPass.Password
    $c = Get-Cfg; $dpass = Unprotect-Secret ([string]$c['PxeDepPass'])
    $ip = Get-PxeServerIp; $tz = ''; try { $tz = (Get-TimeZone).Id } catch { $tz = 'Central Asia Standard Time' }
    $x = { param($s) [Security.SecurityElement]::Escape([string]$s) }
    $n = 0
    foreach ($a in $ips) {
        $mac = (([string]$script:MacCache[$a]) -replace '[^0-9A-Fa-f]', '').ToUpper()
        if ($mac.Length -ne 12) { Add-PxeLog ($a + ': MAC-адрес неизвестен (ПК ни разу не был найден включённым), пропускаю.'); continue }
        $name = '*'
        foreach ($r in $script:dtNet.Rows) { if ([string]$r['Ip'] -eq $a -and [string]$r['Name']) { $name = [string]$r['Name'] } }
        if ($name -ne '*') { $name = ($name -replace '[^A-Za-z0-9\-]', ''); if ($name.Length -gt 15) { $name = $name.Substring(0, 15) }; if (-not $name) { $name = '*' } }
        $d = Join-Path $script:PxeRoot ('http\' + $mac); [void](New-Item -ItemType Directory -Force -Path $d)
        $cmd = $script:PxeDeployCmd.Replace('__SRV__', $ip).Replace('__PORT__', [string]$script:PxePort).Replace('__MAC__', $mac).Replace('__NAME__', ($name + ', ' + $a)).Replace('__SRVNAME__', $env:COMPUTERNAME).Replace('__DUSER__', 'syswell_deploy').Replace('__DPASS__', $dpass).Replace('__FILE__', [string]$di.file).Replace('__INDEX__', [string]$di.index)
        [IO.File]::WriteAllBytes((Join-Path $d 'deploy.cmd'), [Text.Encoding]::GetEncoding(866).GetBytes(($cmd -replace "`r?`n", "`r`n")))
        $ua = $script:PxeUnattend.Replace('__NAME__', (& $x $name)).Replace('__TZ__', (& $x $tz)).Replace('__USER__', (& $x $user)).Replace('__PASS__', (& $x $pass))
        [IO.File]::WriteAllText((Join-Path $d 'unattend.xml'), $ua, (New-Object System.Text.UTF8Encoding $false))
        Remove-Item -LiteralPath (Join-Path $d 'deploy.done') -Force -ErrorAction SilentlyContinue
        Add-PxeLog ($name + ' (' + $a + ', ' + $mac + '): будет переустановлен при следующей загрузке по сети.')
        $n++
    }
    return $n
}
function Clear-PxeArmed { Get-ChildItem -LiteralPath (Join-Path $script:PxeRoot 'http') -Directory -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue; Add-PxeLog 'Переустановка отменена для всех ПК.' }
function Get-PxeTargetIps {
    $sel = @(Get-NetSelectedIps)
    if ($sel.Count) { return $sel }
    $out = @()
    $txt = Get-NetIpText
    foreach ($k in $script:MacCache.Keys) { if (-not $txt.Trim() -or (Test-IpInText $k $txt)) { $out += $k } }
    return @($out | Sort-Object { [version]$_ })
}
function Send-PxeBoot([string[]]$ips, [string]$title) {
    $o = Get-NetCfgJson | ConvertFrom-Json
    $o | Add-Member -NotePropertyName only -NotePropertyValue @($ips) -Force
    $cmd = 'powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script:PxeNextBoot))
    $script:dtNet.Rows.Clear()
    return (Start-WorkJob -Title $title -Steps @( (S-Fn 'Invoke-NetCommand' @(($o | ConvertTo-Json -Depth 4 -Compress), 'pxe', $cmd)) ) -ActionId 'net-cmd' -NoRestore $true)
}
# События сервера: журнал в окне, Telegram о переустановке, автообслуживание готовых ПК.
$script:PxeTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:PxeTimer.Interval = [TimeSpan]::FromSeconds(2)
$script:PxeTimer.Add_Tick({
    $s = $script:PxeSrv
    if ($s) {
        $e = $null; $k = 0
        while ($k -lt 50 -and $s.Events.TryDequeue([ref]$e)) {
            $k++; $p = $e.Split('|')
            switch ($p[0]) {
                'INFO' { Add-PxeLog $p[1] }
                'MODE' { if ($p[3] -eq 'reinstall') { Add-PxeLog ((Get-PxeMacName $p[1]) + ': начинаю переустановку Windows.') } else { Add-PxeLog ((Get-PxeMacName $p[1]) + ' (' + $p[2] + '): открыт Syswell Recovery.') } }
                'LOG' { Add-PxeLog ((Get-PxeMacName $p[1]) + ': ' + $p[3]); if ($p[3] -like 'ОШИБКА*') { [void](Send-TgMain ('Syswell, переустановка ' + (Get-PxeMacName $p[1]) + ': ' + $p[3])) } }
                'DONE' { Add-PxeLog ((Get-PxeMacName $p[1]) + ': Windows записана, идёт первая настройка.') }
                'READY' {
                    $ipn = $p[2]; $script:MacCache[$ipn] = $p[1]; try { Save-MacCache } catch {}
                    $script:PxeReady[$ipn] = 1; $script:PxeReadyAt = Get-Date
                    Add-PxeLog ((Get-PxeMacName $p[1]) + ': Windows установлена и готова (' + $ipn + ').')
                    [void](Send-TgMain ('Syswell: Windows переустановлена на ПК ' + $ipn + '.'))
                }
            }
        }
    }
    # Через 4 минуты после последнего готового ПК: обслуживание сети для них (драйверы и программы из общего кэша).
    if ($script:PxeReady.Count -and ((Get-Date) - $script:PxeReadyAt).TotalMinutes -ge 4 -and -not ($script:Job -and -not $script:Job.Done)) {
        $ips = @($script:PxeReady.Keys); $script:PxeReady = @{}
        if ((Get-Cfg)['PxeAuto'] -ne $false -and $script:IsAdmin) {
            Add-PxeLog ('Запускаю обслуживание ' + $ips.Count + ' переустановленных ПК: драйверы, программы из общего кэша, проверка.')
            $o = Get-NetCfgJson | ConvertFrom-Json
            $o.ips = ($ips -join "`n"); $o.wol = $false
            $op = [string]$o.opts -replace 'x', ''; foreach ($ch in 'd', 'r') { if ($op -notmatch $ch) { $op += $ch } }; if ($script:UI.TbNetApps.Text.Trim() -and $op -notmatch 'w') { $op += 'w' }
            $o.opts = $op
            $script:NetOut = $o.out; Reset-NetProgress 'Обслуживание переустановленных ПК...'
            [void](Start-WorkJob -Title 'Обслуживание после переустановки' -Steps @( (S-Fn 'Invoke-NetDeploy' @(($o | ConvertTo-Json -Depth 4 -Compress))) ) -ActionId 'net-deploy' -NoRestore $true -OnDone { param($t, $x) Save-MacCache; if ($script:NetOut -and (Test-Path -LiteralPath $script:NetOut)) { $script:UI.BtnNetOpen.IsEnabled = $true } })
        }
    }
    if ($script:PxeStatusTb) {
        if ($script:PxeSrv) { $script:PxeStatusTb.Text = 'Сервер включён: ' + $script:PxeSrv.Ip + '. Загрузок по сети: ' + $script:PxeSrv.Offers + ', сейчас передаётся: ' + $script:PxeSrv.Active + '.' } else { $script:PxeStatusTb.Text = 'Сервер выключен.' }
    }
})
$script:PxeTimer.Start()
$script:PxeStatusTb = $null
function Find-RecoveryIso {
    $cand = @(Join-Path ([Environment]::GetFolderPath('Desktop')) 'Syswell_Recovery.iso')
    if ([string]$script:ExePath) { $d1 = Split-Path -Parent ([string]$script:ExePath); $cand += (Join-Path $d1 'Syswell_Recovery.iso'); $cand += (Join-Path (Split-Path -Parent $d1) 'Syswell_Recovery.iso') }
    foreach ($p in $cand) {
        try { if ($p -and (Test-Path -LiteralPath $p)) { return $p } } catch {}
    }
    return ''
}
function Show-PxeDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'сетевая загрузка и переустановка' 760 760
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'; $sv.Content = $sp
    [void]$sp.Children.Add((New-Tb 'Сетевая загрузка Syswell Recovery' 18 '#3DDC84' $true))
    $t = New-Tb 'Этот ПК раздаёт Syswell Recovery по локальной сети: компьютеры кабинета загружаются без флешек (F12 или «Network Boot»), а выбранные можно переустановить целиком. Роутер продолжает раздавать адреса, Syswell только подсказывает, откуда грузиться. Работает с Secure Boot (загрузчик Microsoft).' 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    [void]$sp.Children.Add((New-Tb '1. Образ Syswell Recovery (ISO, собирается make_usb.cmd)' 13 '#E6EFEA' $true))
    $g1 = New-Object System.Windows.Controls.DockPanel; $g1.Margin = '0,4,0,10'
    $b1 = New-DlgButton 'Обзор...'; [System.Windows.Controls.DockPanel]::SetDock($b1, 'Right'); [void]$g1.Children.Add($b1)
    $tbRec = New-Object System.Windows.Controls.TextBox; $tbRec.Text = [string]$c['PxeRecIso']; if (-not $tbRec.Text) { $tbRec.Text = Find-RecoveryIso }; [void]$g1.Children.Add($tbRec)
    [void]$sp.Children.Add($g1)
    [void]$sp.Children.Add((New-Tb '2. Windows для переустановки (ISO с сайта Microsoft, можно не указывать)' 13 '#E6EFEA' $true))
    $g2 = New-Object System.Windows.Controls.DockPanel; $g2.Margin = '0,4,0,4'
    $b2 = New-DlgButton 'Обзор...'; [System.Windows.Controls.DockPanel]::SetDock($b2, 'Right'); [void]$g2.Children.Add($b2)
    $tbWin = New-Object System.Windows.Controls.TextBox; $tbWin.Text = [string]$c['PxeWinIso']; [void]$g2.Children.Add($tbWin)
    [void]$sp.Children.Add($g2)
    $g3 = New-Object System.Windows.Controls.WrapPanel; $g3.Margin = '0,0,0,10'
    [void]$g3.Children.Add((New-Tb 'Редакция: ' 13 '#8C9A93'))
    $tbEd = New-Object System.Windows.Controls.TextBox; $tbEd.Width = 160; $tbEd.Text = [string]$c['PxeEdition']; if (-not $tbEd.Text) { $tbEd.Text = 'Pro' }; [void]$g3.Children.Add($tbEd)
    $di = Get-PxeDeployInfo; $diText = '  сейчас: Windows не скопирована'; if ($di) { $diText = '  сейчас: ' + [string]$di.name }
    [void]$g3.Children.Add((New-Tb $diText 13 '#8C9A93'))
    [void]$sp.Children.Add($g3)
    $bPrep = New-DlgButton 'Подготовить' 'BtnGreen'; $bPrep.Margin = '0,0,0,6'; $bPrep.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bPrep)
    $rd = 'Не подготовлено.'; if (Test-PxeReady) { $rd = 'Файлы сетевой загрузки готовы: ' + $script:PxeRoot }
    $tbRd = New-Tb $rd 12 '#8C9A93'; $tbRd.Margin = '0,0,0,14'; [void]$sp.Children.Add($tbRd)
    [void]$sp.Children.Add((New-Tb '3. Сервер сетевой загрузки' 13 '#E6EFEA' $true))
    $wp = New-Object System.Windows.Controls.WrapPanel; $wp.Margin = '0,4,0,4'
    $bSrv = New-DlgButton 'Включить сервер' 'BtnGreen'; $bSrv.Margin = '0,0,8,8'; if ($script:PxeSrv) { $bSrv.Content = 'Выключить сервер' }
    $cbOn = New-Object System.Windows.Controls.CheckBox; $cbOn.Content = 'Включать вместе с Syswell'; $cbOn.IsChecked = [bool]$c['PxeOn']; $cbOn.Margin = '0,6,0,8'; $cbOn.VerticalAlignment = 'Center'
    [void]$wp.Children.Add($bSrv); [void]$wp.Children.Add($cbOn); [void]$sp.Children.Add($wp)
    $script:PxeStatusTb = New-Tb '' 12 '#8C9A93'; $script:PxeStatusTb.Margin = '0,0,0,14'; [void]$sp.Children.Add($script:PxeStatusTb)
    [void]$sp.Children.Add((New-Tb '4. Компьютеры (выделенные на странице «Сеть» или текущая группа)' 13 '#E6EFEA' $true))
    $wp2 = New-Object System.Windows.Controls.WrapPanel; $wp2.Margin = '0,4,0,4'
    $bRec = New-DlgButton 'Загрузить в Syswell Recovery по сети'; $bRec.Margin = '0,0,8,8'
    $bRe = New-DlgButton 'Переустановить Windows...'; $bRe.Margin = '0,0,8,8'
    $bCl = New-DlgButton 'Отменить переустановку'; $bCl.Margin = '0,0,8,8'
    foreach ($b in $bRec, $bRe, $bCl) { [void]$wp2.Children.Add($b) }
    [void]$sp.Children.Add($wp2)
    $cbAuto = New-Object System.Windows.Controls.CheckBox; $cbAuto.Content = 'После переустановки сразу обслужить: драйверы, программы из общего кэша, проверка'; $cbAuto.IsChecked = ($c['PxeAuto'] -ne $false); $cbAuto.Margin = '0,0,0,10'
    [void]$sp.Children.Add($cbAuto)
    $note = New-Tb 'Включённые ПК с UEFI перезагрузятся в сетевую загрузку сами. Выключенным и старым (BIOS) ПК нужно один раз выбрать загрузку по сети клавишей F12 или поставить её первой в BIOS. Учётная запись для новых Windows: логин и пароль администратора со страницы «Сеть» (локальная, не доменная).' 12 '#8C9A93'
    $note.Margin = '0,0,0,10'; [void]$sp.Children.Add($note)
    $script:PxeLogTb = New-WebLogBox 200 @($script:PxeLog)
    [void]$sp.Children.Add($script:PxeLogTb.Host)
    $win.Content = $sv
    $pick = { param($tb, $flt) $d = New-Object Microsoft.Win32.OpenFileDialog; $d.Filter = $flt; if ($d.ShowDialog()) { $tb.Text = $d.FileName } }
    $b1.Add_Click({ & $pick $tbRec 'Syswell Recovery (*.iso)|*.iso' })
    $b2.Add_Click({ & $pick $tbWin 'ISO Windows (*.iso)|*.iso' })
    $cbOn.Add_Click({ Set-CfgValue 'PxeOn' ([bool]$cbOn.IsChecked) })
    $cbAuto.Add_Click({ Set-CfgValue 'PxeAuto' ([bool]$cbAuto.IsChecked) })
    $bPrep.Add_Click({
        if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
        $cc = Get-Cfg; $cc['PxeRecIso'] = $tbRec.Text.Trim(); $cc['PxeWinIso'] = $tbWin.Text.Trim(); $cc['PxeEdition'] = $tbEd.Text.Trim()
        $dp = Unprotect-Secret ([string]$cc['PxeDepPass'])
        if (-not $dp) { $dp = (-join ((1..14) | ForEach-Object { 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'[(Get-Random -Maximum 55)] })) + '7Kq'; $cc['PxeDepPass'] = Protect-Secret $dp }
        Save-Cfg $cc
        $ip = Get-PxeServerIp
        if (-not $ip) { Show-Msg 'Нет подключения к сети.' '' 'Warning'; return }
        Stop-PxeServer
        $sc = $script:PxeSetupComplete.Replace('__SRV__', $ip).Replace('__PORT__', [string]$script:PxePort)
        $cfg = [ordered]@{ root = $script:PxeRoot; deploy = $script:PxeDeploy; recIso = $tbRec.Text.Trim(); winIso = $tbWin.Text.Trim(); edition = $tbEd.Text.Trim(); ip = $ip; port = $script:PxePort
            depUser = 'syswell_deploy'; depPass = $dp; exe = [string]$script:ExePath; client = $script:PxeClient; setupComplete = ($sc -replace "`r?`n", "`r`n")
            readyPs = ($script:PxeReadyPs.Replace('__SRV__', $ip).Replace('__PORT__', [string]$script:PxePort) -replace "`r?`n", "`r`n") }
        $win.Close()
        [void](Start-WorkJob -Title 'Подготовка сетевой загрузки' -Steps @( (S-Fn 'Invoke-PxePrepare' @(($cfg | ConvertTo-Json -Depth 3 -Compress))) ) -NeedAdmin $true -NoRestore $true -OnDone {
            param($t, $x)
            if ((Test-PxeReady) -and -not $script:PxeSrv) { $e = Start-PxeServer; if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e) } }
        })
    })
    $bSrv.Add_Click({
        if ($script:PxeSrv) { Stop-PxeServer; $bSrv.Content = 'Включить сервер'; return }
        $e = Start-PxeServer
        if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e); return }
        $bSrv.Content = 'Выключить сервер'
    })
    $bRec.Add_Click({
        $ips = @(Get-PxeTargetIps)
        if (-not $ips.Count) { Show-Msg 'Нет компьютеров: выделите ПК в таблице на странице «Сеть» или выберите группу (MAC-адреса должны быть известны).' '' 'Information'; return }
        if (-not $script:PxeSrv) { $e = Start-PxeServer; if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e); return } }
        $win.Close()
        [void](Send-PxeBoot $ips ('Загрузка ' + $ips.Count + ' ПК в Syswell Recovery по сети'))
    })
    $bRe.Add_Click({
        $ips = @(Get-PxeTargetIps)
        if (-not $ips.Count) { Show-Msg 'Нет компьютеров: выделите ПК в таблице на странице «Сеть» или выберите группу (MAC-адреса должны быть известны).' '' 'Information'; return }
        if (-not (Get-PxeDeployInfo)) { Show-Msg 'Сначала укажите ISO Windows и нажмите «Подготовить».' '' 'Information'; return }
        if (-not $script:UI.TbNetUser.Text.Trim() -or -not $script:UI.PbNetPass.Password) { Show-Msg 'Заполните логин и пароль администратора на странице «Сеть»: с ними будет создана учётная запись в новой Windows.' '' 'Information'; return }
        $ask = New-DarkWindow 'переустановка Windows' 520 300
        $ap = New-Object System.Windows.Controls.StackPanel; $ap.Margin = '20'
        [void]$ap.Children.Add((New-Tb ('Переустановить Windows на ' + $ips.Count + ' ПК?') 16 '#F5A524' $true))
        $w1 = New-Tb ('ВСЕ ДАННЫЕ на дисках этих компьютеров будут удалены без возможности восстановления: ' + (($ips | Select-Object -First 12) -join ', ') + $(if ($ips.Count -gt 12) { ' ...' } else { '' }) + '. Для подтверждения введите слово СТЕРЕТЬ.') 13 '#E6EFEA'
        $w1.Margin = '0,10,0,10'; [void]$ap.Children.Add($w1)
        $tbYes = New-Object System.Windows.Controls.TextBox; $tbYes.Margin = '0,0,0,12'; [void]$ap.Children.Add($tbYes)
        $bGo = New-DlgButton 'Переустановить' 'BtnGreen'; $bGo.HorizontalAlignment = 'Left'; [void]$ap.Children.Add($bGo)
        $ask.Content = $ap
        $bGo.Add_Click({ if ($tbYes.Text.Trim().ToUpper() -eq 'СТЕРЕТЬ') { $ask.Tag = 'yes'; $ask.Close() } else { $tbYes.Text = '' } })
        [void]$ask.ShowDialog()
        if ($ask.Tag -ne 'yes') { return }
        if (-not $script:PxeSrv) { $e = Start-PxeServer; if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e); return } }
        $n = Set-PxeArmed $ips
        if (-not $n) { return }
        Save-NetUi
        [void](Send-TgMain ('Syswell: запущена переустановка Windows на ' + $n + ' ПК.'))
        $win.Close()
        [void](Send-PxeBoot $ips ('Переустановка Windows: перезагрузка ' + $n + ' ПК в сетевую загрузку'))
    })
    $bCl.Add_Click({ Clear-PxeArmed })
    $win.Add_Closed({ $script:PxeLogTb = $null; $script:PxeStatusTb = $null })
    [void]$win.ShowDialog()
}
$script:UI.BtnPxe.Add_Click({ try { Show-PxeDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
if ($script:IsAdmin -and -not $NetAuto -and (Get-Cfg)['PxeOn']) { try { $e = Start-PxeServer; if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e) } } catch {} }

# ------------------------------------------------------------------------------------
#  Запуск окна (должен идти последним: всё выше подключено к окну до показа)
# ------------------------------------------------------------------------------------
# Программа всегда открывается в простом режиме; в режим Pro можно перейти кнопкой внизу левого меню.
if ($StartPro -and $script:IsAdmin) { Set-AppMode 'pro' } else { Set-AppMode 'simple' }
# Запуск по расписанию сетевого обслуживания: открываем раздел «Сеть» и сразу начинаем.
if ($NetAuto -and $script:IsAdmin) {
    $script:NetAutoRun = $true
    Set-AppMode 'pro'
    Set-NavTo 'Net'
    $script:Window.Add_ContentRendered({ if ($script:NetAutoRun) { $script:NetAutoRun = $false; Start-NetRun } })
}
[void]$script:Window.ShowDialog()
