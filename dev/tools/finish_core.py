import re
p = 'src/10_core.ps1'
s = open(p, encoding='utf-8').read()

# ---------- новая версия Find-ErrorHints ----------
m = re.search(r'(?m)^function Find-ErrorHints\b', s)
start = m.start()
nxt = re.search(r'(?m)^function Get-Verdict\b', s).start()
new_find = r'''function Find-ErrorHints([string]$text, [int]$max = 5) {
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

'''
s = s[:start] + new_find + s[nxt:]

# ---------- Get-Verdict: chkdsk и trim ----------
a = s.index("        'chkdsk-scan' {")
b = s.index("        'wmi-verify' {")
new_chk = r'''        'chkdsk-scan' {
            if ($t -match '(?i)type of the file system is RAW|тип файловой системы.*RAW') { return @{ Level = 'bad'; Text = 'Файловая система не распознана (RAW). НЕ форматируйте диск, если данные нужны: сначала восстановление данных.' } }
            if ($t -match '(?i)found no problems|не обнаружила проблем|не обнаружено проблем') { return @{ Level = 'ok'; Text = 'Ошибок файловой системы не найдено.' } }
            if ($t -match '(?i)found problems|found errors|errors found|run chkdsk with the /f|обнаружил[аи] (проблемы|ошибки)|обнаружены (проблемы|ошибки)|нашла проблемы') { return @{ Level = 'warn'; Text = 'Найдены ошибки. Выполните chkdsk /f (для системного диска - при перезагрузке) и сделайте резервную копию.' } }
        }
'''
s = s[:a] + new_chk + s[b:]
a = s.index("        'trimq' {")
b = s.index("        'time-sync' {")
new_trim = r'''        'trimq' {
            if ($t -match 'DisableDeleteNotify\s*=\s*0') { return @{ Level = 'ok'; Text = 'TRIM включён - так и должно быть для SSD.' } }
            if ($t -match 'DisableDeleteNotify\s*=\s*1') { return @{ Level = 'warn'; Text = 'TRIM выключен. Включить: fsutil behavior set DisableDeleteNotify 0.' } }
            if ($t -match '(?i)not currently set|не задан') { return @{ Level = 'ok'; Text = 'Значение не задано вручную: действует настройка по умолчанию (для SSD TRIM включён).' } }
        }
'''
s = s[:a] + new_trim + s[b:]

# ---------- новые функции ----------
new_funcs = r'''function Initialize-ErrorIndex {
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
    return ,([string[]]$a.ToArray())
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
    param($Actions, [string]$WorkerCode, $ErrorDb, $WinRDb, $AppDb)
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
'''
assert '__CORE_NEW__' in s
s = s.replace('__CORE_NEW__', new_funcs)
open(p, 'w', encoding='utf-8').write(s)
print('core lines', s.count('\n'))
