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
        default { Emit ('              ' + $text) }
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

# Кодировка консольных программ Windows берётся из языка системы для программ без Юникода
# (Панель управления → Региональные стандарты → Дополнительно), а не из формата даты и чисел.
# Если формат английский, а система русская, CultureInfo дал бы 437/1252 вместо 866/1251 - и кракозябры.
function Get-SysCodePage([string]$kind = 'OEMCP') {
    if (-not $global:SysCp) { $global:SysCp = @{} }
    if ($global:SysCp.ContainsKey($kind)) { return $global:SysCp[$kind] }
    $cp = 0
    try { $cp = [int](Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' -Name $kind -ErrorAction Stop).$kind } catch {}
    if ($cp -le 0) { if ($kind -eq 'ACP') { $cp = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage } else { $cp = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage } }
    $global:SysCp[$kind] = $cp
    return $cp
}
function Set-OemConsole {
    # Консольные утилиты Windows (netsh, chkdsk и др.) печатают текст в кодировке OEM консоли
    # (на русской Windows это обычно CP866), а не в ANSI/UTF-8. Если не выставить эту кодировку
    # перед чтением их вывода, русские буквы превращаются в "кракозябры". Эта функция вызывается
    # перед любым прямым вызовом внешней программы ВНЕ Run-Exe (который делает то же самое сам).
    try { [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding((Get-SysCodePage)) } catch {}
}

# Разные утилиты Windows печатают в РАЗНЫХ кодировках: netsh бывает в UTF-8, chkdsk в ANSI (1251),
# DISM в OEM (866). Консоль мы держим в OEM (при Latin-1 netsh/chkdsk/DISM переходят на английский).
# Строку, прочитанную как OEM (однобайтовая таблица), кодируем обратно в OEM и получаем исходные
# байты команды без потерь, затем декодируем тремя способами (UTF-8 strict, OEM, ANSI) и берём
# вариант с лучшим «счётом»: много частых русских/казахских букв - хорошо, псевдографика/CJK/U+FFFD - плохо.
function Get-TextScore([string]$s) {
    return ([regex]::Matches($s, '[оеаинтсрвлкмдпуяыьгзбчйхжшюқңұүһіөәғ]')).Count - 3 * ([regex]::Matches($s, '[─-◿　-鿿�]')).Count
}
function ConvertFrom-NativeBytes([string]$s) {
    $b = [System.Text.Encoding]::GetEncoding((Get-SysCodePage)).GetBytes($s)
    $hi = $false; foreach ($x in $b) { if ($x -ge 0x80) { $hi = $true; break } }
    if (-not $hi) { return $s }
    $best = $null; $bestScore = [int]::MinValue
    $cands = New-Object System.Collections.Generic.List[string]
    try { $cands.Add((New-Object System.Text.UTF8Encoding($false, $true)).GetString($b)) } catch {}
    try { $cands.Add([System.Text.Encoding]::GetEncoding((Get-SysCodePage)).GetString($b)) } catch {}
    try { $cands.Add([System.Text.Encoding]::GetEncoding((Get-SysCodePage 'ACP')).GetString($b)) } catch {}
    foreach ($c in $cands) { $sc = Get-TextScore $c; if ($sc -gt $bestScore) { $best = $c; $bestScore = $sc } }
    if ($null -eq $best) { return $s }
    return $best
}
function Set-RawConsole { try { [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding((Get-SysCodePage)) } catch {} }

# Прокси WinHTTP читаем ИЗ РЕЕСТРА, а не из вывода netsh. Вывод netsh на русской Windows идёт в
# кодировке OEM (CP866), и в оконном приложении (без консоли) выставить [Console]::OutputEncoding
# не удаётся, поэтому русский текст превращается в «кракозябры». Реестр отдаёт только ASCII-адрес
# прокси и работает одинаково при любом языке системы.
# Формат значения WinHttpSettings: [0..3] версия, [4..7] счётчик, [8..11] флаги,
# [12..15] длина строки прокси (DWORD), далее сама строка (ASCII), затем длина и строка исключений.
function Get-WinHttpProxy {
    $r = @{ Set = $false; Server = '' }
    try {
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections'
        $b = (Get-ItemProperty -LiteralPath $key -Name 'WinHttpSettings' -ErrorAction Stop).WinHttpSettings
        if ($b -and $b.Length -ge 16) {
            $len = [System.BitConverter]::ToInt32($b, 12)
            if ($len -gt 0 -and $b.Length -ge 16 + $len) {
                $r.Set = $true
                $r.Server = ([System.Text.Encoding]::ASCII.GetString($b, 16, $len)).Trim()
            }
        }
    } catch {}
    return $r
}

function Run-Exe([string]$file, $argList, [string]$enc) {
    try {
        if ($enc -eq 'utf8') { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 }
        # sfc.exe пишет вывод в UTF-16 (Unicode), а не в OEM: без этого русский текст превращается в мусор.
        elseif ($enc -eq 'unicode') { [Console]::OutputEncoding = [System.Text.Encoding]::Unicode }
        # Остальные команды: держим консоль в OEM и распознаём настоящую кодировку каждой строки сами
        # (ConvertFrom-NativeBytes), потому что netsh/chkdsk/DISM выдают текст в разных кодировках.
        else { Set-RawConsole }
    } catch {}
    $autoDec = ($enc -ne 'utf8' -and $enc -ne 'unicode')
    $show = $file
    if ($argList) { $show += ' ' + (($argList | ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { "$_" } }) -join ' ') }
    Emit ('> ' + $show)
    $lastBucket = -1
    & $file @argList 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { $t = $_.Exception.Message } else { $t = [string]$_ }
        if ($autoDec) { $t = ConvertFrom-NativeBytes $t }
        foreach ($part in ($t -split '[\r\n]+')) {
            $p = ($part -replace "`0", '').TrimEnd()
            if ($p.Length -eq 0) { continue }
            if ($p -match '^[\|/-]+$') { continue }
            if ($p -match '^[\s█▒░▓]+$') { continue }
            if ($p -match '(\d{1,3}(?:[.,]\d)?)\s*%') {
                $pctNum = [double]($Matches[1] -replace ',', '.')
                # Процент самой утилиты (SFC/DISM/CHKDSK) переводим в общий ход задачи: доля текущего шага.
                if ($pctNum -ge 0 -and $pctNum -le 100) {
                    $st = $global:StepTotal; $si = $global:StepIndex
                    if ($null -eq $st -or $st -lt 1) { $st = 1; $si = 0 }
                    $Queue.Enqueue('@@PROG|' + [int][math]::Round(100.0 * ($si + $pctNum / 100.0) / $st))
                }
                $b = [int]($pctNum / 10)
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
            $dact = ''; if ($lvl -ne 'ok') { $dact = 'chkdsk-scan' }
            Chk $lvl ('Диск: ' + $d.FriendlyName) ('Состояние: ' + $d.HealthStatus + ', тип: ' + $d.MediaType + ', ' + $gb + ' ГБ') $dact
        }
    } catch { Chk 'info' 'Диски' 'Не удалось получить состояние дисков.' }
    # Свободное место
    try {
        $dl = $env:SystemDrive.TrimEnd(':')
        $vol = Get-Volume -DriveLetter $dl -ErrorAction Stop
        $pct = [math]::Round(($vol.SizeRemaining / $vol.Size) * 100)
        $free = [math]::Round($vol.SizeRemaining / 1GB, 1)
        $lvl = 'ok'; if ($pct -lt 10) { $lvl = 'warn' }; if ($pct -lt 5) { $lvl = 'bad' }
        $tip = ''; $act = ''; if ($lvl -ne 'ok') { $tip = ' Освободите место: кнопка «Очистить диск» ниже.'; $act = 'ui:clean' }
        Chk $lvl ('Свободное место на ' + $env:SystemDrive) ('Свободно ' + $free + ' ГБ (' + $pct + '%).' + $tip) $act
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
            elseif ($s.StartMode -eq 'Auto' -and $s.State -ne 'Running' -and $s.Name -notin 'BITS', 'wuauserv', 'msiserver') { $warn += $crit[$s.Name] }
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
    else {
        $np = $null; try { $np = Get-NetDriverProblem } catch {}
        if ($np -and $np.Kind -eq 'disabled') { Chk 'bad' 'Сетевой адаптер отключён' (Format-NetDriverProblem $np) 'net-adapter-enable' }
        elseif ($np -and $np.Kind -ne 'ok') { Chk 'bad' 'Нет сетевого драйвера' (Format-NetDriverProblem $np) 'net-driver-offline' }
        else { Chk 'bad' 'Нет интернета' 'Нет связи ни по IP, ни по DNS. Проверьте кабель/Wi-Fi/роутер (раздел «Исправление Windows» - проверка интернета).' 'net-reset' }
    }
    # Прокси
    try {
        $wp = Get-WinHttpProxy
        if (-not $wp.Set) { Chk 'ok' 'Системный прокси не задан' 'WinHTTP: прямой доступ.' }
        else {
            $pd = 'Системе задан прокси-сервер WinHTTP'
            if ($wp.Server) { $pd += ': ' + $wp.Server }
            $pd += '. Он может мешать скачиванию и обновлению; при проблемах нажмите «Сбросить сеть».'
            Chk 'warn' 'Задан системный прокси WinHTTP' $pd 'net-reset'
        }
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
        # Kernel-Power 41: отдельно считаем выключения долгим нажатием кнопки питания (это не сбой) и синие экраны.
        $kev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue)
        $kp = 0; $kbtn = 0; $kbs = 0
        foreach ($e in $kev) {
            $btn = $false; $bc = 0
            try { foreach ($x in ([xml]$e.ToXml()).Event.EventData.Data) { if ($x.Name -eq 'PowerButtonTimestamp' -and [string]$x.'#text' -notmatch '^0?$') { $btn = $true }; if ($x.Name -eq 'BugcheckCode') { $bc = [long]('0' + [string]$x.'#text') } } } catch {}
            if ($btn) { $kbtn++ } else { $kp++; if ($bc -ne 0) { $kbs++ } }
        }
        $kx = ''; if ($kbtn -gt 0) { $kx = ' Ещё ' + $kbtn + ' раз ПК выключали кнопкой питания, это не сбой.' }
        if ($kbs -gt 0) { Chk 'warn' 'Были синие экраны' ('За 7 дней: ' + $kbs + ', всего внезапных перезагрузок: ' + $kp + '. Нажмите «Найти причину».' + $kx) 'bsod-trace' }
        elseif ($kp -gt 0) { $kpLvl = if ($kp -ge 3) { 'warn' } else { 'info' }; Chk $kpLvl 'Были внезапные перезагрузки' ('За 7 дней: ' + $kp + '. Обычно это пропадание питания, перегрев или зависание драйвера.' + (' Один-два раза за неделю — обычно мелочь.' * [int]($kp -lt 3)) + $kx) 'bsod-trace' }
        elseif ($kbtn -gt 0) { Chk 'info' 'ПК выключали кнопкой питания' ('За 7 дней: ' + $kbtn + '. Если компьютер зависал перед этим, нажмите «Найти причину».') 'bsod-trace' }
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
        if ($sp.Status -ne 'Running') { Chk 'warn' 'Служба печати остановлена' 'Если нужна печать - запустите её в разделе «Принтеры».' 'nav:Print' }
        else {
            $badP = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { @('Offline', 'Error', 'PaperJam', 'PaperOut', 'NotAvailable', 'ServerUnknown', 'DoorOpen', 'NoToner', 'UserIntervention') -contains [string]$_.PrinterStatus })
            if ($badP.Count -gt 0) { Chk 'warn' 'Есть принтеры с проблемами' (($badP | ForEach-Object { $_.Name + ' (' + $_.PrinterStatus + ')' }) -join '; ') 'nav:Print' }
            else { Chk 'ok' 'Принтеры без проблем' 'Служба печати работает, проблемных принтеров не найдено.' }
        }
    } catch {}
    # Срок ЭЦП (Казахстан): строка появляется, только если ключ скоро истечёт или уже истёк.
    try {
        foreach ($e in @(Get-WEdsList)) {
            $left = [int]($e.Until.Date - (Get-Date).Date).TotalDays; $nm = $(if ($e.Name) { ' (' + $e.Name + ')' } else { '' })
            if ($left -lt 0 -and $left -ge -60) { Chk 'bad' ('ЭЦП истекла' + $nm) ('Срок закончился ' + $e.Until.ToString('dd.MM.yyyy') + '. Перевыпустите ключ на pki.gov.kz или в ЦОН.') 'ui:eds' }
            elseif ($left -ge 0 -and $left -le 30) { Chk 'warn' ('Скоро истечёт ЭЦП' + $nm) ('Действует до ' + $e.Until.ToString('dd.MM.yyyy') + ', осталось ' + $left + ' дн. Перевыпустите заранее на pki.gov.kz.') 'ui:eds' }
        }
    } catch {}
    try { $tzs = Get-KzTzState; if ($tzs.Kz -and -not $tzs.Ok) { Chk 'warn' 'Часовой пояс не UTC+5' ('Сейчас ' + $tzs.Name + '. С 1 марта 2024 года весь Казахстан живёт по UTC+5.') 'kz-timezone' } } catch {}
    # Батарея ноутбука: сколько осталось от заводской ёмкости.
    try {
        $bh = Get-BatteryHealth
        if ($bh.Pct -ge 0) {
            if ($bh.Pct -lt 50) { Chk 'warn' 'Батарея сильно изношена' ('Держит ' + $bh.Pct + '% от заводской ёмкости. Пора менять батарею.') 'battery-report' }
            elseif ($bh.Pct -lt 70) { Chk 'warn' 'Батарея заметно изношена' ('Держит ' + $bh.Pct + '% от заводской ёмкости.') 'battery-report' }
            else { Chk 'ok' 'Батарея в порядке' ('Держит ' + $bh.Pct + '% от заводской ёмкости.') }
        }
    } catch {}
    # winget
    if (Get-Command winget -ErrorAction SilentlyContinue) { Chk 'ok' 'winget установлен' 'Установка программ через раздел «Программы (winget)» доступна.' }
    else { Chk 'warn' 'winget не найден' 'Откройте «Программы (winget)» и нажмите «Проверить / починить winget».' 'winget-fix' }
    Emit 'Диагностика завершена.'
}

# ------------------------------------------------------------------------------------
#  Нет сетевого драйвера. Частый случай после переустановки Windows: сетевой карты или
#  Wi-Fi нет в системе (нет драйвера), и интернета нет, чтобы его скачать. Распознаём это
#  (устройство с ошибкой, PCI-класс 02 «сетевой контроллер», «Ethernet»/«Wi-Fi» в имени)
#  и предлагаем выход без интернета: драйверы Windows, флешка или папка копии драйверов,
#  USB-модем с телефона. Если ничего нет, сохраняем ID оборудования в файл для поиска на
#  другом компьютере.
# ------------------------------------------------------------------------------------
function Get-NetHwKey([string]$hwid) {
    # Короткий ключ для поиска драйвера: VEN_xxxx&DEV_yyyy (PCI) или VID_xxxx&PID_yyyy (USB).
    if ($hwid -match '(?i)(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4})') { return $Matches[1].ToUpperInvariant() }
    if ($hwid -match '(?i)(VID_[0-9A-F]{4}&PID_[0-9A-F]{4})') { return $Matches[1].ToUpperInvariant() }
    return $null
}
function Test-NetLikeDevice([string]$name, [string]$cls, [string[]]$ids) {
    if ($cls -eq 'Net') { return $true }
    foreach ($i in $ids) { if ($i -match '(?i)^PCI\\.*&CC_02') { return $true } }
    return ($name -match '(?i)ethernet|network|wi-?fi|wireless|wlan|802\.11|\blan\b|сетев|беспровод')
}
function Get-NetDriverProblem {
    # Возвращает @{ Kind = 'ok'|'nodriver'|'disabled'|'noadapter'; Devices = @(@{ Name; Ids; Key; Code }) ; Disabled = @(имена) }
    $r = @{ Kind = 'ok'; Devices = @(); Disabled = @() }
    $phys = @(); try { $phys = @(Get-NetAdapter -Physical -ErrorAction Stop) } catch {}
    $r.Disabled = @($phys | Where-Object { [string]$_.Status -eq 'Disabled' } | ForEach-Object { [string]$_.Name })
    $devs = New-Object System.Collections.ArrayList
    try {
        foreach ($d in @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 22 })) {
            $ids = @($d.HardwareID | ForEach-Object { [string]$_ })
            if (-not (Test-NetLikeDevice ([string]$d.Name) ([string]$d.PNPClass) $ids)) { continue }
            $key = $null; foreach ($i in $ids) { $key = Get-NetHwKey $i; if ($key) { break } }
            [void]$devs.Add(@{ Name = $(if ($d.Name) { [string]$d.Name } else { 'Неизвестное сетевое устройство' }); Ids = $ids; Key = $key; Code = [int]$d.ConfigManagerErrorCode })
        }
    } catch {}
    $r.Devices = @($devs)
    $working = @($phys | Where-Object { [string]$_.Status -ne 'Disabled' })
    if ($devs.Count -gt 0 -and $working.Count -eq 0) { $r.Kind = 'nodriver' }
    elseif ($r.Disabled.Count -gt 0 -and $working.Count -eq 0) { $r.Kind = 'disabled' }
    elseif ($phys.Count -eq 0) { $r.Kind = 'noadapter' }
    return $r
}
function Format-NetDriverProblem($p) {
    switch ($p.Kind) {
        'nodriver' {
            $n = @($p.Devices | ForEach-Object { $_.Name + $(if ($_.Key) { ' (' + $_.Key + ')' } else { '' }) }) -join ', '
            return ('Сетевая карта или Wi-Fi есть, но для неё не установлен драйвер: ' + $n + '. Без драйвера интернета не будет. Нажмите «Установить сетевой драйвер без интернета».')
        }
        'disabled' { return ('Сетевой адаптер отключён в Windows: ' + ($p.Disabled -join ', ') + '. Нажмите «Включить сетевой адаптер».') }
        'noadapter' { return 'Windows не видит ни одной сетевой карты. Скорее всего, нет драйвера. Нажмите «Установить сетевой драйвер без интернета».' }
    }
    return ''
}
function Get-InfMatchKeys([string]$infText, [string[]]$keys) {
    $t = $infText.ToUpperInvariant()
    foreach ($k in $keys) { if ($k -and $t.Contains($k)) { return $true } }
    return $false
}
function Get-OfflineDriverDirs {
    # Флешки и диски кроме системного, плюс копии драйверов Supernova на Рабочем столе.
    $dirs = New-Object System.Collections.Generic.List[string]
    try { foreach ($d in @(Get-ChildItem -LiteralPath ([Environment]::GetFolderPath('Desktop')) -Directory -Filter 'Supernova_drivers_*' -ErrorAction SilentlyContinue)) { $dirs.Add($d.FullName) } } catch {}
    try {
        foreach ($v in @(Get-CimInstance Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -in 2, 3 -and $_.DeviceID -ne $env:SystemDrive })) { $dirs.Add([string]$v.DeviceID + '\') }
    } catch {}
    return @($dirs)
}
function Find-OfflineNetInfs([string[]]$keys, [string[]]$dirs) {
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($dir in $dirs) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $infs = @(Get-ChildItem -LiteralPath $dir -Filter '*.inf' -Recurse -Depth 6 -File -ErrorAction SilentlyContinue | Select-Object -First 3000)
        foreach ($f in $infs) {
            if ($f.Length -gt 8MB) { continue }
            $txt = ''; try { $txt = [IO.File]::ReadAllText($f.FullName) } catch { continue }
            if (Get-InfMatchKeys $txt $keys) { $found.Add($f.FullName) }
        }
    }
    return @($found)
}
function Save-NetDriverNote($p) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('Supernova: на компьютере ' + $env:COMPUTERNAME + ' нет драйвера сетевой карты.')
    $lines.Add('Скачайте драйвер на другом компьютере, положите его на эту флешку (можно в любую папку)')
    $lines.Add('и снова нажмите в Supernova «Установить сетевой драйвер без интернета».')
    $lines.Add('')
    foreach ($d in $p.Devices) {
        $lines.Add('Устройство: ' + $d.Name)
        if ($d.Key) {
            $lines.Add('  Код для поиска: ' + $d.Key)
            $lines.Add('  Каталог Microsoft: https://www.catalog.update.microsoft.com/Search.aspx?q=' + [Uri]::EscapeDataString($d.Key.Replace('&', ' ')))
        }
        foreach ($i in @($d.Ids | Select-Object -First 3)) { $lines.Add('  ID: ' + $i) }
        $lines.Add('')
    }
    try { $mb = Get-CimInstance Win32_BaseBoard -ErrorAction Stop; $lines.Add('Материнская плата: ' + $mb.Manufacturer + ' ' + $mb.Product + ' (драйвер LAN есть на сайте производителя платы)') } catch {}
    try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; $lines.Add('Модель ПК/ноутбука: ' + $cs.Manufacturer + ' ' + $cs.Model) } catch {}
    $saved = @()
    $targets = @([Environment]::GetFolderPath('Desktop'))
    try { $targets += @(Get-CimInstance Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -eq 2 } | ForEach-Object { [string]$_.DeviceID + '\' }) } catch {}
    foreach ($t in $targets) {
        try { $f = Join-Path $t 'Supernova_нужен_сетевой_драйвер.txt'; [IO.File]::WriteAllLines($f, $lines, (New-Object System.Text.UTF8Encoding $true)); $saved += $f } catch {}
    }
    return $saved
}
function Invoke-NetDriverOffline {
    $global:Worst = 0
    Emit 'Ищем, почему нет сети, и ставим сетевой драйвер без интернета.'
    $p = Get-NetDriverProblem
    if ($p.Kind -eq 'disabled') { Invoke-NetAdapterEnable; return }
    if ($p.Kind -eq 'ok') {
        $up = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
        if ($up.Count) { Verdict 'ok' ('Сетевой драйвер на месте: ' + (($up | ForEach-Object { $_.InterfaceDescription }) -join ', ') + '. Если интернета нет, дело не в драйвере: запустите «Проверить интернет и DNS».') }
        else { Verdict 'ok' 'Сетевая карта с драйвером есть, но не подключена: проверьте кабель или выберите сеть Wi-Fi.' }
        return
    }
    foreach ($d in $p.Devices) { Mark 'warn' ('Нет драйвера: ' + $d.Name + $(if ($d.Key) { ' (' + $d.Key + ')' } else { '' })) }
    # 1. Драйвер может уже лежать в Windows (хранилище драйверов): просим её пересканировать устройства.
    Emit '1. Ищем подходящий драйвер среди драйверов Windows...'
    try { [void](Invoke-Tool 'pnputil.exe' @('/scan-devices')) } catch {}
    Start-Sleep -Seconds 4
    if ((Get-NetDriverProblem).Kind -eq 'ok') { Mark 'ok' 'Windows нашла драйвер у себя.'; Verdict 'ok' 'Сетевой драйвер установлен из драйверов Windows. Подключите кабель или выберите Wi-Fi.'; return }
    # 2. Флешка, другие диски, копия драйверов на Рабочем столе.
    Emit '2. Ищем драйвер на флешках, других дисках и в копии драйверов Supernova...'
    $keys = @($p.Devices | ForEach-Object { $_.Key } | Where-Object { $_ } | Select-Object -Unique)
    $infs = @()
    if ($keys.Count) { $infs = @(Find-OfflineNetInfs $keys (Get-OfflineDriverDirs)) }
    else {
        # Код оборудования неизвестен (Windows не видит карту): ставим весь набор с флешки, Windows сама выберет подходящий.
        foreach ($dd in @(Get-OfflineDriverDirs)) {
            $pack = Join-Path $dd 'Supernova_сетевые_драйверы'
            if (Test-Path -LiteralPath $pack) { Emit ('  ставим набор сетевых драйверов: ' + $pack); [void](Invoke-Tool 'pnputil.exe' @('/add-driver', (Join-Path $pack '*.inf'), '/subdirs', '/install')) }
        }
    }
    if ($infs.Count) {
        foreach ($inf in ($infs | Select-Object -First 10)) {
            Emit ('  найден подходящий драйвер: ' + $inf)
            $r = Invoke-Tool 'pnputil.exe' @('/add-driver', $inf, '/install')
            if ($r.Code -eq 0 -or $r.Code -eq 3010) { Mark 'ok' ('  установлен: ' + (Split-Path $inf -Leaf)) } else { Mark 'warn' ('  не подошёл: ' + (Split-Path $inf -Leaf)) }
        }
        try { [void](Invoke-Tool 'pnputil.exe' @('/scan-devices')) } catch {}
        Start-Sleep -Seconds 4
        if ((Get-NetDriverProblem).Kind -eq 'ok') { Verdict 'ok' 'Сетевой драйвер установлен с флешки. Подключите кабель или выберите Wi-Fi, затем можно поставить остальные драйверы из интернета.'; return }
    } else { Mark 'info' '  подходящих драйверов не найдено.' }
    # 3. Ничего нет: сохраняем ID и объясняем, что делать.
    $saved = @(Save-NetDriverNote $p)
    foreach ($s in $saved) { Mark 'info' ('Код оборудования сохранён в файл: ' + $s) }
    Emit ''
    Emit 'Что можно сделать без интернета на этом ПК:'
    Emit '  • Телефон Android: подключите кабелем USB и включите в настройках «USB-модем». Windows подключится без'
    Emit '    драйвера сетевой карты, после этого нажмите «Установить драйверы из интернета».'
    Emit '  • На другом компьютере скачайте драйвер по коду из файла (сайт производителя платы или ноутбука, либо'
    Emit '    каталог Microsoft по ссылке из файла), положите на флешку и снова нажмите эту кнопку.'
    Emit '  • На любом ПК с интернетом нажмите в Supernova «Сетевые драйверы на флешку»: она скачает драйверы для этого ПК'
    Emit '    (по файлу с кодом на флешке) и для самых распространённых сетевых карт. Затем вставьте флешку сюда и нажмите кнопку снова.'
    Emit '  • Если раньше делали «Сохранить копию всех драйверов», вставьте флешку с этой папкой и нажмите кнопку снова.'
    Verdict 'bad' ('Драйвера для сетевой карты нет ни в Windows, ни на флешке. Самый быстрый выход: интернет с телефона через USB-модем, затем «Установить драйверы из интернета». Код оборудования для поиска драйвера сохранён: ' + $(if ($saved.Count) { $saved -join ', ' } else { 'см. журнал' }) + '.')
}
# ------------------------------------------------------------------------------------
#  «Сетевые драйверы на флешку»: на ПК с интернетом скачиваем из каталога Microsoft Update
#  драйверы самых распространённых сетевых карт и Wi-Fi (Realtek, Intel, MediaTek, Qualcomm
#  Atheros, Killer) и распаковываем на флешку. Если на флешке лежит файл
#  Supernova_нужен_сетевой_драйвер.txt с другого ПК, сначала качаем драйвер именно для него.
#  На ПК без сети кнопка «Установить сетевой драйвер без интернета» найдёт их на флешке.
# ------------------------------------------------------------------------------------
$global:NetDrvCommon = @(
    @('Realtek PCIe GbE (RTL8111/8168)', 'PCI\VEN_10EC&DEV_8168'),
    @('Realtek 2.5GbE (RTL8125)', 'PCI\VEN_10EC&DEV_8125'),
    @('Realtek Fast Ethernet (RTL8101/8136)', 'PCI\VEN_10EC&DEV_8136'),
    @('Realtek USB Ethernet (RTL8153)', 'USB\VID_0BDA&PID_8153'),
    @('Intel Ethernet I219-V', 'PCI\VEN_8086&DEV_15BC'),
    @('Intel Ethernet I219-LM', 'PCI\VEN_8086&DEV_15B7'),
    @('Intel Ethernet I211', 'PCI\VEN_8086&DEV_1539'),
    @('Intel Ethernet I225-V', 'PCI\VEN_8086&DEV_15F3'),
    @('Intel 82579/82574', 'PCI\VEN_8086&DEV_10D3'),
    @('Qualcomm Atheros AR8161/8171', 'PCI\VEN_1969&DEV_1091'),
    @('Killer E2400/E2500', 'PCI\VEN_1969&DEV_E0B1'),
    @('Intel Wi-Fi 6 AX200', 'PCI\VEN_8086&DEV_2723'),
    @('Intel Wi-Fi 6 AX201', 'PCI\VEN_8086&DEV_A0F0'),
    @('Intel Wi-Fi 6E AX210', 'PCI\VEN_8086&DEV_2725'),
    @('Intel Wireless-AC 9560', 'PCI\VEN_8086&DEV_9DF0'),
    @('Intel Wireless-AC 8265', 'PCI\VEN_8086&DEV_24FD'),
    @('Intel Wireless-AC 7265', 'PCI\VEN_8086&DEV_095A'),
    @('Realtek Wi-Fi RTL8821CE', 'PCI\VEN_10EC&DEV_C821'),
    @('Realtek Wi-Fi RTL8822CE', 'PCI\VEN_10EC&DEV_C822'),
    @('Realtek Wi-Fi RTL8723DE', 'PCI\VEN_10EC&DEV_D723'),
    @('Realtek Wi-Fi RTL8852AE', 'PCI\VEN_10EC&DEV_8852'),
    @('MediaTek Wi-Fi 6 MT7921', 'PCI\VEN_14C3&DEV_7961'),
    @('MediaTek Wi-Fi 6E MT7922', 'PCI\VEN_14C3&DEV_0616'),
    @('Qualcomm Atheros QCA9377', 'PCI\VEN_168C&DEV_0042'),
    @('Qualcomm Atheros QCA6174', 'PCI\VEN_168C&DEV_003E'),
    @('Qualcomm Atheros AR9485', 'PCI\VEN_168C&DEV_0032'),
    @('Realtek USB Wi-Fi RTL8188EU', 'USB\VID_0BDA&PID_8179'),
    @('Realtek USB Wi-Fi RTL8811CU/8821CU', 'USB\VID_0BDA&PID_C811')
)
function ConvertFrom-CatalogSearch([string]$html) {
    # Строки результатов каталога: id обновления, название, продукты, дата (M/D/YYYY), размер.
    $rows = New-Object System.Collections.ArrayList
    foreach ($m in [regex]::Matches($html, '<tr id="([0-9a-fA-F-]{36})_R\d+"[\s\S]*?</tr>')) {
        $id = $m.Groups[1].Value; $tr = $m.Value
        $cell = { param($n) $c = [regex]::Match($tr, 'id="' + $id + '_C' + $n + '_R\d+"[^>]*>([\s\S]*?)</td>'); if ($c.Success) { ([regex]::Replace($c.Groups[1].Value, '<[^>]+>', ' ') -replace '\s+', ' ').Trim() } else { '' } }
        $d = [datetime]::MinValue; try { $d = [datetime]::ParseExact((& $cell 4), 'M/d/yyyy', [Globalization.CultureInfo]::InvariantCulture) } catch {}
        [void]$rows.Add([pscustomobject]@{ Id = $id; Title = [Net.WebUtility]::HtmlDecode((& $cell 1)); Products = [Net.WebUtility]::HtmlDecode((& $cell 2)); Date = $d; Size = (& $cell 6) })
    }
    return $rows
}
function Select-CatalogDriver($rows) {
    # Свежий драйвер для Windows 10/11 на x64; ARM64 и только серверные пропускаем.
    $ok = @($rows | Where-Object { ($_.Products -match 'Windows 1[01]') -and ($_.Title + ' ' + $_.Products) -notmatch '(?i)arm64' })
    if (-not $ok.Count) { $ok = @($rows | Where-Object { ($_.Title + ' ' + $_.Products) -notmatch '(?i)arm64' }) }
    return ($ok | Sort-Object Date -Descending | Select-Object -First 1)
}
function Get-CatalogDownloadUrl([string]$id) {
    $body = 'updateIDs=' + [Uri]::EscapeDataString('[{"size":0,"languages":"","uidInfo":"' + $id + '","updateID":"' + $id + '"}]')
    $r = Invoke-WebRequest -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    $m = [regex]::Match([string]$r.Content, "downloadInformation\[0\]\.files\[0\]\.url\s*=\s*'([^']+)'")
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}
function Get-UsbTargetRoot {
    try { $v = @(Get-CimInstance Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -eq 2 } | Sort-Object FreeSpace -Descending)[0]; if ($v) { return [string]$v.DeviceID + '\' } } catch {}
    return $null
}
function Invoke-NetDriversToUsb {
    $global:Worst = 0
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch {}
    $root = Get-UsbTargetRoot
    if (-not $root) { $root = [Environment]::GetFolderPath('Desktop'); Mark 'warn' 'Флешка не найдена: сохраняю на Рабочий стол. Потом скопируйте папку на флешку.' }
    $dest = Join-Path $root 'Supernova_сетевые_драйверы'
    try { New-Item -ItemType Directory -Force -Path $dest -ErrorAction Stop | Out-Null } catch { Verdict 'bad' ('Не удалось создать папку ' + $dest + ': ' + $_.Exception.Message); return }
    Emit ('Скачиваем сетевые драйверы из каталога Microsoft в ' + $dest)
    # Сначала то, что нужно конкретному ПК (файл, сохранённый там кнопкой «без интернета»).
    $list = New-Object System.Collections.ArrayList
    foreach ($nf in @(Get-ChildItem -Path ($root + 'Supernova_нужен_сетевой_драйвер.txt'), (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Supernova_нужен_сетевой_драйвер.txt') -ErrorAction SilentlyContinue)) {
        try { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($nf.FullName), '(?m)^\s*ID:\s*((?:PCI|USB)\\\S+)')) { $k = Get-NetHwKey $m.Groups[1].Value; if ($k) { $pre = $(if ($k.StartsWith('VID')) { 'USB\' } else { 'PCI\' }); [void]$list.Add(@('Нужен на ' + $nf.Directory.Name + ': ' + $k, $pre + $k)) } } } catch {}
    }
    if ($list.Count) { Mark 'info' ('Найден файл с кодом оборудования другого ПК: сначала качаю драйверы для него (' + $list.Count + ').') }
    foreach ($x in $global:NetDrvCommon) { [void]$list.Add($x) }
    $seen = @{}; $ok = 0; $fail = 0; $i = 0
    $tmp = Join-Path $env:TEMP ('sn_netdrv_' + [guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        foreach ($x in $list) {
            $i++; Emit ('Прогресс: ' + [int](100 * ($i - 1) / $list.Count) + '%')
            $name = $x[0]; $hw = $x[1]
            try {
                $q = 'https://www.catalog.update.microsoft.com/Search.aspx?q=' + [Uri]::EscapeDataString($hw)
                $html = [string](Invoke-WebRequest -Uri $q -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop).Content
                $best = Select-CatalogDriver (ConvertFrom-CatalogSearch $html)
                if (-not $best) { Mark 'info' ($name + ': в каталоге не найден'); continue }
                if ($seen.ContainsKey($best.Id)) { Mark 'ok' ($name + ': уже скачан вместе с ' + $seen[$best.Id]); continue }
                $url = Get-CatalogDownloadUrl $best.Id
                if (-not $url) { Mark 'warn' ($name + ': не удалось получить ссылку'); $fail++; continue }
                $safe = (($name -replace '[\\/:*?"<>|]', '_') -replace '\s+', '_')
                $cab = Join-Path $tmp ($safe + [IO.Path]::GetExtension(([Uri]$url).AbsolutePath))
                Invoke-WebRequest -Uri $url -OutFile $cab -UseBasicParsing -TimeoutSec 600 -ErrorAction Stop
                $out = Join-Path $dest $safe; New-Item -ItemType Directory -Force -Path $out | Out-Null
                $r = Invoke-Tool 'expand.exe' @('-F:*', $cab, $out)
                if (@(Get-ChildItem -LiteralPath $out -Filter '*.inf' -Recurse -File -ErrorAction SilentlyContinue).Count) {
                    $seen[$best.Id] = $name; $ok++
                    Mark 'ok' ($name + ': ' + $best.Title + ' (' + $best.Date.ToString('dd.MM.yyyy') + ', ' + $best.Size + ')')
                } else { Mark 'warn' ($name + ': архив не распаковался'); $fail++; Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $cab -Force -ErrorAction SilentlyContinue
            } catch { Mark 'warn' ($name + ': ' + $_.Exception.Message); $fail++ }
        }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    try { [IO.File]::WriteAllLines((Join-Path $dest 'КАК УСТАНОВИТЬ.txt'), @('Сетевые драйверы для ПК без интернета (скачаны Supernova из каталога Microsoft).', '', 'На ПК без сети вставьте эту флешку, запустите Supernova и нажмите', '«Установить сетевой драйвер без интернета» (или «Поставить драйвер» в проверке).', '', 'Вручную: Диспетчер устройств > устройство с жёлтым значком > Обновить драйвер >', 'Найти драйверы на этом компьютере > выбрать эту папку (с подпапками).'), (New-Object System.Text.UTF8Encoding $true)) } catch {}
    if ($ok -eq 0) { Verdict 'bad' ('Не удалось скачать ни одного драйвера. Проверьте интернет и что сайт catalog.update.microsoft.com открывается.'); return }
    $sz = 0; try { $sz = (Get-ChildItem -LiteralPath $dest -Recurse -File | Measure-Object Length -Sum).Sum } catch {}
    $msg = 'Готово: скачано драйверов ' + $ok + ' (' + (Format-Size $sz) + ') в ' + $dest + '. Вставьте флешку в ПК без сети и нажмите «Установить сетевой драйвер без интернета».'
    if ($fail) { Verdict 'warn' ($msg + ' Не скачалось: ' + $fail + ', см. журнал.') } else { Verdict 'ok' $msg }
}

function Invoke-NetAdapterEnable {
    $global:Worst = 0
    $dis = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { [string]$_.Status -eq 'Disabled' })
    if (-not $dis.Count) { Verdict 'ok' 'Отключённых сетевых адаптеров нет.'; return }
    $undo = New-Object System.Collections.Generic.List[string]
    foreach ($a in $dis) {
        try { Enable-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction Stop; Mark 'ok' ('Включён: ' + $a.Name); $undo.Add("Disable-NetAdapter -Name '" + $a.Name.Replace("'", "''") + "' -Confirm:`$false") }
        catch { Mark 'bad' ('Не удалось включить ' + $a.Name + ': ' + $_.Exception.Message) }
    }
    if ($undo.Count) { Undo ($undo -join "`n") }
    if ($global:Worst -ge 2) { Verdict 'bad' 'Не все адаптеры удалось включить: запустите Supernova от имени администратора.' } else { Verdict 'ok' 'Сетевой адаптер включён. Через несколько секунд должно появиться подключение.' }
}

# ------------------------------------------------------------------------------------
#  Звук, микрофон и камера (мастер «Нет звука, микрофона или камеры»)
# ------------------------------------------------------------------------------------
# Громкость и «выключенный звук» устройства по умолчанию: Core Audio через маленький C#.
function Initialize-SnAudio {
    if ('SnAudio.Vol' -as [type]) { return }
    $cs = 'using System; using System.Runtime.InteropServices;
namespace SnAudio {
  [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioEndpointVolume {
    int f(); int g(); int h(); int i();
    int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
    int j();
    int GetMasterVolumeLevelScalar(out float pfLevel);
    int k(); int l(); int m(); int n();
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, Guid pguidEventContext);
    int GetMute([MarshalAs(UnmanagedType.Bool)] out bool pbMute);
  }
  [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDevice { int Activate(ref Guid id, int clsCtx, int activationParams, out IAudioEndpointVolume aev); }
  [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceEnumerator { int f(); int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint); }
  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorComObject { }
  public static class Vol {
    static IAudioEndpointVolume Get(int flow) {
      IMMDeviceEnumerator en = new MMDeviceEnumeratorComObject() as IMMDeviceEnumerator;
      IMMDevice dev = null;
      Marshal.ThrowExceptionForHR(en.GetDefaultAudioEndpoint(flow, 1, out dev));
      IAudioEndpointVolume v = null;
      Guid iid = typeof(IAudioEndpointVolume).GUID;
      Marshal.ThrowExceptionForHR(dev.Activate(ref iid, 23, 0, out v));
      return v;
    }
    public static bool Has(int flow) { try { Get(flow); return true; } catch { return false; } }
    public static float Level(int flow) { float v; Marshal.ThrowExceptionForHR(Get(flow).GetMasterVolumeLevelScalar(out v)); return v; }
    public static bool Muted(int flow) { bool m; Marshal.ThrowExceptionForHR(Get(flow).GetMute(out m)); return m; }
    public static void SetLevel(int flow, float v) { Marshal.ThrowExceptionForHR(Get(flow).SetMasterVolumeLevelScalar(v, Guid.Empty)); }
    public static void SetMute(int flow, bool m) { Marshal.ThrowExceptionForHR(Get(flow).SetMute(m, Guid.Empty)); }
  }
}'
    Add-Type -TypeDefinition $cs -Language CSharp -ErrorAction Stop
}
# Для кнопки «Отменить»: вернуть выключенный звук или прежнюю громкость.
function Set-SnAudio([int]$flow, [string]$what, [double]$level = 0) {
    Initialize-SnAudio
    if ($what -eq 'mute') { [SnAudio.Vol]::SetMute($flow, $true) } else { [SnAudio.Vol]::SetLevel($flow, [float]$level) }
}
# Устройства звука из реестра Windows: имя, вывод (Render) или запись (Capture), состояние:
# 1 работает, 2 отключено в окне «Звук», 4 нет в системе, 8 не подключено (пустое гнездо).
function Get-SnAudioEndpoints {
    $res = New-Object System.Collections.ArrayList
    foreach ($kind in 'Render', 'Capture') {
        $base = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\' + $kind
        foreach ($k in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
            $st = 0
            try { $st = [int](Get-ItemProperty -LiteralPath $k.PSPath -Name DeviceState -ErrorAction Stop).DeviceState } catch { continue }
            $nm = ''; $ifn = ''
            try {
                $p = Get-ItemProperty -LiteralPath (Join-Path $k.PSPath 'Properties') -ErrorAction Stop
                $nm = [string]$p.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'; $ifn = [string]$p.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
            } catch {}
            $full = $nm; if ($ifn) { $full = $nm + ' (' + $ifn + ')' }
            if (-not $full.Trim()) { $full = $k.PSChildName }
            [void]$res.Add([pscustomobject]@{ Kind = $kind; Name = $full.Trim(); State = ($st -band 0xF) })
        }
    }
    return $res
}
# Устройство с ошибкой: отключённое включаем (с отменой), остальные перезапускаем и объясняем, что не так.
function Repair-SnPnpDevice($d, $undo) {
    $nm = [string]$d.FriendlyName; if (-not $nm) { $nm = [string]$d.InstanceId }
    if ([string]$d.Status -eq 'OK') { Mark 'ok' ($nm + ': работает.'); return }
    $code = 0
    try { $code = [int](Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data } catch {}
    if ($code -eq 22) {
        try {
            Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop
            Mark 'ok' ($nm + ': было отключено в Windows, включено.')
            $undo.Add("Disable-PnpDevice -InstanceId '" + ([string]$d.InstanceId).Replace("'", "''") + "' -Confirm:`$false")
        } catch { Mark 'bad' ($nm + ': отключено, включить не удалось: ' + $_.Exception.Message) }
        return
    }
    $why = switch ($code) {
        28 { 'не установлен драйвер' }
        43 { 'устройство сообщило о сбое (код 43)' }
        10 { 'не запускается (код 10)' }
        default { 'ошибка драйвера (код ' + $code + ')' }
    }
    $r = ''
    try { $null = & pnputil.exe /restart-device ([string]$d.InstanceId) 2>&1; if ($LASTEXITCODE -eq 0) { $r = ' Устройство перезапущено.' } } catch {}
    $tip = ' Если не заработает, поставьте драйвер с сайта производителя ноутбука или материнской платы.'
    if ([string]$d.Class -match '^(USB|DiskDrive|WPD|Volume)$') { $tip = ' Вставьте устройство в другой разъём (лучше сзади ПК), без удлинителя и USB-хаба.' }
    Mark 'warn' ($nm + ': ' + $why + '.' + $r + $tip)
}

function Invoke-AudioFix {
    $global:Worst = 0
    $undo = New-Object System.Collections.Generic.List[string]
    Emit 'Службы звука Windows:'
    foreach ($sn in 'AudioEndpointBuilder', 'Audiosrv') {
        $svc = $null; try { $svc = Get-CimInstance Win32_Service -Filter ("Name='" + $sn + "'") -ErrorAction Stop } catch {}
        if (-not $svc) { Mark 'bad' ('Нет службы ' + $sn + ': без неё звук в Windows не работает. Поможет «Полное восстановление системных файлов (DISM + SFC)».'); continue }
        if ([string]$svc.StartMode -eq 'Disabled') {
            try { Set-Service -Name $sn -StartupType Automatic -ErrorAction Stop; Mark 'ok' ('Служба ' + $sn + ' была отключена, включена снова.'); $undo.Add("Set-Service -Name '" + $sn + "' -StartupType Disabled") }
            catch { Mark 'bad' ('Не удалось включить службу ' + $sn + ': ' + $_.Exception.Message) }
        }
    }
    try { Restart-Service -Name 'Audiosrv' -Force -ErrorAction Stop; Mark 'ok' 'Служба «Windows Audio» перезапущена.' }
    catch { Mark 'bad' ('Служба «Windows Audio» не запускается: ' + $_.Exception.Message) }

    Emit 'Звуковые карты:'
    $media = @(Get-PnpDevice -Class 'MEDIA' -PresentOnly -ErrorAction SilentlyContinue)
    if (-not $media.Count) { Mark 'bad' 'Windows не видит звуковую карту. Скорее всего, нет драйвера звука: откройте «Найти устройства с ошибками драйверов» или поставьте драйвер с сайта производителя.' }
    foreach ($d in $media) { Repair-SnPnpDevice $d $undo }

    Emit 'Устройства в окне «Звук»:'
    $open = $false
    $eps = @(Get-SnAudioEndpoints)
    $outAct = @($eps | Where-Object { $_.Kind -eq 'Render' -and $_.State -eq 1 })
    $micAct = @($eps | Where-Object { $_.Kind -eq 'Capture' -and $_.State -eq 1 })
    if ($outAct.Count) { Mark 'info' ('Вывод звука: ' + (($outAct | ForEach-Object { $_.Name }) -join '; ')) }
    if ($micAct.Count) { Mark 'info' ('Микрофоны: ' + (($micAct | ForEach-Object { $_.Name }) -join '; ')) }
    if ($outAct.Count -gt 1) { Mark 'info' 'Устройств вывода несколько. Если звук идёт не туда (например, в монитор или проектор по HDMI), выберите нужное в окне «Звук»: оно откроется в конце.'; $open = $true }
    foreach ($e in @($eps | Where-Object { $_.State -eq 2 })) {
        $w = $(if ($e.Kind -eq 'Render') { 'Устройство вывода' } else { 'Микрофон' })
        Mark 'warn' ($w + ' «' + $e.Name + '» отключено. В окне «Звук» нажмите на него правой кнопкой и выберите «Включить».'); $open = $true
    }
    if (-not $outAct.Count) {
        $unp = @($eps | Where-Object { $_.Kind -eq 'Render' -and $_.State -eq 8 })
        if ($unp.Count) { Mark 'bad' ('Колонки или наушники не подключены: ' + (($unp | ForEach-Object { $_.Name }) -join '; ') + '. Вставьте штекер до конца в нужное гнездо (обычно зелёное) или включите колонки.') }
        else { Mark 'bad' 'Нет ни одного работающего устройства вывода звука.' }
    }
    if (-not $micAct.Count) { Mark 'warn' 'Нет ни одного работающего микрофона. У настольного ПК микрофон нужно подключить в розовое гнездо или по USB. У ноутбука проверьте кнопку отключения микрофона на клавиатуре.' }

    Emit 'Громкость:'
    $com = $true
    try { Initialize-SnAudio } catch { $com = $false; Mark 'info' ('Громкость проверить не удалось: ' + $_.Exception.Message) }
    if ($com) {
        foreach ($fl in @(@(0, 'Звук', 0.5, 0.05), @(1, 'Микрофон', 0.7, 0.1))) {
            $flow = [int]$fl[0]; $nm = [string]$fl[1]
            if (-not [SnAudio.Vol]::Has($flow)) { continue }
            try {
                $mu = [SnAudio.Vol]::Muted($flow); $lv = [double][SnAudio.Vol]::Level($flow)
                if ($mu) { [SnAudio.Vol]::SetMute($flow, $false); Mark 'ok' ($nm + ' был выключен (значок с крестиком), включил.'); $undo.Add('Set-SnAudio ' + $flow + ' mute') }
                if ($lv -lt [double]$fl[3]) {
                    [SnAudio.Vol]::SetLevel($flow, [float]$fl[2])
                    Mark 'ok' ($nm + ': громкость была ' + [int]($lv * 100) + ' %, поставил ' + [int]([double]$fl[2] * 100) + ' %.')
                    $undo.Add('Set-SnAudio ' + $flow + ' level ' + $lv.ToString([Globalization.CultureInfo]::InvariantCulture))
                }
                if (-not $mu -and $lv -ge [double]$fl[3]) { Mark 'ok' ($nm + ' включён, громкость ' + [int]($lv * 100) + ' %.') }
            } catch { Mark 'info' ($nm + ': громкость прочитать не удалось: ' + $_.Exception.Message) }
        }
    }
    if ($undo.Count) { Undo ($undo -join "`n") }
    if ($open) { try { Start-Process 'control.exe' 'mmsys.cpl' } catch {} }
    Finish-Diag 'Звук проверен: службы перезапущены, устройства работают, звук включён. Проверьте: включите любое видео.' 'Звук: часть проблем исправлена, остальное смотрите в журнале (оранжевые строки).' 'Звук: есть проблемы, которые нужно исправить вручную. Смотрите красные строки в журнале.'
}

# Кто сейчас держит камеру или микрофон (Windows отмечает начало использования без конца).
function Get-SnCapInUse([string]$cap) {
    $cs = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\' + $cap
    $res = New-Object System.Collections.Generic.List[string]
    foreach ($k in @(Get-ChildItem -LiteralPath ($cs + '\NonPackaged') -ErrorAction SilentlyContinue)) {
        try {
            $pp = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction Stop
            if ([int64]$pp.LastUsedTimeStart -gt 0 -and [int64]$pp.LastUsedTimeStop -eq 0) {
                $exe = ([string]$k.PSChildName).Replace('#', '\')
                $leaf = [IO.Path]::GetFileNameWithoutExtension($exe)
                if ($leaf -and @(Get-Process -Name $leaf -ErrorAction SilentlyContinue).Count) { $res.Add([IO.Path]::GetFileName($exe)) }
            }
        } catch {}
    }
    return $res
}
function Invoke-CamMicFix {
    $global:Worst = 0
    $undo = New-Object System.Collections.Generic.List[string]
    $cs = 'SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\'
    Emit 'Разрешения Windows («Конфиденциальность»):'
    foreach ($cap in @(@('webcam', 'камере', 'LetAppsAccessCamera'), @('microphone', 'микрофону', 'LetAppsAccessMicrophone'))) {
        $denied = 0
        foreach ($pl in @(@('HKLM:\', 'для всех на этом компьютере', ''), @('HKCU:\', 'для приложений', ''), @('HKCU:\', 'для обычных программ (Zoom, Teams, браузеры)', '\NonPackaged'))) {
            $p = $pl[0] + $cs + $cap[0] + $pl[2]
            $v = $null; try { $v = [string](Get-ItemProperty -LiteralPath $p -Name Value -ErrorAction Stop).Value } catch {}
            if ($v -ne 'Deny') { continue }
            $denied++
            try {
                Set-ItemProperty -LiteralPath $p -Name Value -Value 'Allow' -ErrorAction Stop
                Mark 'ok' ('Доступ к ' + $cap[1] + ' ' + $pl[1] + ' был запрещён, разрешил.')
                $undo.Add("Set-ItemProperty -LiteralPath '" + $p + "' -Name Value -Value 'Deny'")
            } catch { Mark 'bad' ('Не удалось разрешить доступ к ' + $cap[1] + ' ' + $pl[1] + ': ' + $_.Exception.Message) }
        }
        if ($denied -eq 0) { Mark 'ok' ('Доступ к ' + $cap[1] + ' разрешён.') }
        $pol = $null; try { $pol = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' -Name $cap[2] -ErrorAction Stop).($cap[2]) } catch {}
        if ($pol -eq 2) { Mark 'warn' ('Доступ к ' + $cap[1] + ' запрещён политикой администратора. В школе или офисе это могли сделать специально, поэтому Supernova это не меняет.') }
        foreach ($who in @(Get-SnCapInUse $cap[0])) { Mark 'warn' ('Сейчас ' + $cap[1].Replace('камере', 'камеру').Replace('микрофону', 'микрофон') + ' занимает программа ' + $who + '. Пока она открыта, другие программы могут его не видеть: закройте её, если нужно.') }
    }
    $camPol = $null; try { $camPol = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Camera' -Name AllowCamera -ErrorAction Stop).AllowCamera } catch {}
    if ($camPol -eq 0) { Mark 'warn' 'Камера выключена политикой администратора (AllowCamera = 0). Supernova это не меняет.' }

    Emit 'Камера:'
    $cams = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { [string]$_.Class -eq 'Camera' -or ([string]$_.Class -eq 'Image' -and [string]$_.Service -eq 'usbvideo') })
    if (-not $cams.Count) { Mark 'warn' 'Windows не видит камеру. Проверьте шторку на камере и кнопку камеры на клавиатуре (часто F6, F8 или F10 со значком камеры). USB-камеру вставьте в другой разъём. Иногда камеру выключают в BIOS.' }
    foreach ($d in $cams) { Repair-SnPnpDevice $d $undo }
    if ($undo.Count) { Undo ($undo -join "`n") }
    Finish-Diag 'Камера и микрофон: разрешения в порядке, устройства работают.' 'Камера и микрофон: есть замечания, смотрите оранжевые строки в журнале.' 'Камера и микрофон: есть проблемы, смотрите красные строки в журнале.'
}

# ------------------------------------------------------------------------------------
#  Флешки: не открывается, не видна, вирус-ярлыки (мастер «Флешка не открывается»)
# ------------------------------------------------------------------------------------
function Get-SnUsbRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    try { foreach ($d in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop)) { if ($d.DeviceID) { $roots.Add([string]$d.DeviceID + '\') } } } catch {}
    try {
        foreach ($p in @(Get-Disk -ErrorAction Stop | Where-Object { [string]$_.BusType -eq 'USB' } | Get-Partition -ErrorAction SilentlyContinue)) {
            if ([string]$p.DriveLetter -match '^[A-Za-z]$') { $r = ([string]$p.DriveLetter).ToUpper() + ':\'; if (-not $roots.Contains($r)) { $roots.Add($r) } }
        }
    } catch {}
    $sys = ($env:SystemDrive + '\').ToUpper()
    return @($roots | Where-Object { $_.ToUpper() -ne $sys })
}
# Файловые операции в обход «нормализации» путей .NET: вирус прячет файлы в папку с именем из
# неразрывного пробела, а .NET такие имена обрезает и «не находит» папку. Win32 с префиксом \\?\ находит.
function Initialize-SnFs {
    if ('SnFs.Fs' -as [type]) { return }
    $cs = 'using System; using System.Collections.Generic; using System.ComponentModel; using System.Runtime.InteropServices;
namespace SnFs {
  public class Ent { public string Name; public uint Attr; public bool IsDir { get { return (Attr & 0x10) != 0; } } }
  public static class Fs {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct FD { public uint a; public uint c1; public uint c2; public uint t1; public uint t2; public uint w1; public uint w2; public uint sh; public uint sl; public uint r0; public uint r1;
      [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string n; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string alt; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr FindFirstFileW(string p, out FD d);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool FindNextFileW(IntPtr h, out FD d);
    [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern uint GetFileAttributesW(string p);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool SetFileAttributesW(string p, uint a);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool MoveFileExW(string a, string b, uint f);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateDirectoryW(string p, IntPtr s);
    public static string L(string p) { if (p.StartsWith(@"\\?\")) return p; if (p.StartsWith(@"\\")) return @"\\?\UNC\" + p.Substring(2); return @"\\?\" + p; }
    public static Ent[] List(string dir) {
      List<Ent> r = new List<Ent>(); FD d;
      IntPtr h = FindFirstFileW(L(dir.TrimEnd(new char[] { (char)92 }) + @"\*"), out d);
      if (h == new IntPtr(-1)) return r.ToArray();
      try { do { if (d.n != "." && d.n != "..") r.Add(new Ent { Name = d.n, Attr = d.a }); } while (FindNextFileW(h, out d)); } finally { FindClose(h); }
      return r.ToArray();
    }
    public static bool Exists(string p) { return GetFileAttributesW(L(p)) != 0xFFFFFFFF; }
    public static uint Attr(string p) { uint a = GetFileAttributesW(L(p)); if (a == 0xFFFFFFFF) throw new Win32Exception(); return a; }
    public static void SetAttr(string p, uint a) { if (!SetFileAttributesW(L(p), a)) throw new Win32Exception(); }
    public static void Move(string a, string b) { if (!MoveFileExW(L(a), L(b), 2)) throw new Win32Exception(); }
    public static void MkDir(string p) { if (!CreateDirectoryW(L(p), IntPtr.Zero)) throw new Win32Exception(); }
  }
}'
    Add-Type -TypeDefinition $cs -Language CSharp -ErrorAction Stop
}
# Что на флешке похоже на вирус-ярлыки: ярлыки, которые запускают скрипт; скрытые скрипты и
# программы в корне; autorun.inf; папки и файлы, спрятанные атрибутами «скрытый + системный».
function Get-SnUsbJunk([string]$root) {
    Initialize-SnFs
    $res = New-Object System.Collections.ArrayList
    if (-not $root.EndsWith('\')) { $root += '\' }
    $items = @([SnFs.Fs]::List($root))
    $skip = '^(System Volume Information|\$RECYCLE\.BIN|RECYCLER|desktop\.ini|thumbs\.db|\.Trashes|\.Spotlight-V100|\.fseventsd|\.DS_Store|\._.*)$'
    $scriptRx = '(?i)\.(vbs|vbe|js|jse|wsf|wsh|hta|scr|pif)$'
    $runRx = '(?i)^(wscript|cscript|cmd|mshta|rundll32|powershell|regsvr32)(\.exe)?$'
    $named = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $lnks = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $sh = $null; try { $sh = New-Object -ComObject WScript.Shell } catch {}
    foreach ($it in $items) {
        if ($it.IsDir -or -not $it.Name.EndsWith('.lnk', 'OrdinalIgnoreCase') -or -not $sh) { continue }
        $t = ''; $a = ''
        try { $l = $sh.CreateShortcut($root + $it.Name); $t = [string]$l.TargetPath; $a = [string]$l.Arguments } catch {}
        $leaf = ''; try { $leaf = [IO.Path]::GetFileName($t) } catch {}
        if ($leaf -match $runRx -or ($t -match $scriptRx) -or ($a -match '(?i)\.(vbs|vbe|js|jse|wsf|hta)\b')) {
            $why = 'ярлык запускает ' + $leaf + ' ' + $a; if ($why.Length -gt 110) { $why = $why.Substring(0, 110) + '...' }
            [void]$res.Add([pscustomobject]@{ Path = $root + $it.Name; Name = $it.Name; Kind = 'virus'; Why = $why.Trim(); Blank = $false })
            [void]$lnks.Add($it.Name)
            foreach ($m in [regex]::Matches($t + ' ' + $a, '(?i)[^\s"''&|<>\\/]+\.(vbs|vbe|js|jse|wsf|hta|exe|cmd|bat)\b')) { [void]$named.Add($m.Value) }
        }
    }
    $virus = ($res.Count -gt 0)
    foreach ($it in $items) {
        if ($it.Name -match $skip -or $lnks.Contains($it.Name)) { continue }
        $hid = (($it.Attr -band 2) -ne 0); $sysA = (($it.Attr -band 4) -ne 0)
        $ext = ''; $di = $it.Name.LastIndexOf('.'); if ($di -ge 0) { $ext = $it.Name.Substring($di) }
        if (-not $it.IsDir) {
            if ($it.Name -ieq 'autorun.inf' -and ($virus -or $hid -or $sysA)) { [void]$res.Add([pscustomobject]@{ Path = $root + $it.Name; Name = $it.Name; Kind = 'virus'; Why = 'файл автозапуска, его оставляет вирус'; Blank = $false }); continue }
            if (($it.Name -match $scriptRx -or $ext -ieq '.exe') -and ($hid -or $sysA -or $named.Contains($it.Name))) {
                [void]$res.Add([pscustomobject]@{ Path = $root + $it.Name; Name = $it.Name; Kind = 'virus'; Why = 'спрятанный скрипт или программа в корне флешки'; Blank = $false }); continue
            }
        }
        if (($hid -and $sysA) -or ($hid -and $virus)) {
            $blank = ($it.IsDir -and ($it.Name.Trim([char[]]@([char]0x20, [char]0xA0, [char]0x2002, [char]0x2003, [char]0x3000, [char]0x200B, [char]0xFEFF, [char]0x5F)).Length -eq 0))
            [void]$res.Add([pscustomobject]@{ Path = $root + $it.Name; Name = $it.Name; Kind = 'hidden'; Why = 'спрятано атрибутами «скрытый» и «системный»'; Blank = $blank; Attr = $it.Attr })
        }
    }
    return $res
}
# Чистка одной флешки: вирусное - в карантин на ПК (с отменой), спрятанное - снова видно.
function Invoke-SnUsbClean([string]$root, [string]$qDir, $undo) {
    if (-not $root.EndsWith('\')) { $root += '\' }
    $junk = @(Get-SnUsbJunk $root)
    $q = { param([string]$s) "'" + $s.Replace("'", "''") + "'" }
    $moved = 0; $shown = 0
    foreach ($j in @($junk | Where-Object { $_.Kind -eq 'virus' })) {
        try {
            [void](New-Item -ItemType Directory -Force -Path $qDir -ErrorAction Stop)
            $dst = Join-Path $qDir ($j.Name.Trim() + '.virus')
            $n = 1; while ([SnFs.Fs]::Exists($dst)) { $n++; $dst = Join-Path $qDir ($j.Name.Trim() + '.' + $n + '.virus') }
            try { [SnFs.Fs]::SetAttr($j.Path, 0x80) } catch {}
            [SnFs.Fs]::Move($j.Path, $dst)
            $moved++
            Mark 'ok' ('В карантин: ' + $j.Name + ' (' + $j.Why + ')')
            $undo.Add('Initialize-SnFs; [SnFs.Fs]::Move(' + (& $q $dst) + ', ' + (& $q $j.Path) + ')')
        } catch { Mark 'bad' ('Не удалось убрать ' + $j.Path + ': ' + $_.Exception.Message) }
    }
    foreach ($j in @($junk | Where-Object { $_.Kind -eq 'hidden' })) {
        try {
            $na = [uint32]([int64]$j.Attr -band (-bnot [int64]6)); if ($na -eq 0) { $na = 0x80 }
            [SnFs.Fs]::SetAttr($j.Path, $na)
            $shown++
            if ($j.Blank) {
                $new = 'Восстановленные файлы'; $k = 1
                while ([SnFs.Fs]::Exists($root + $new)) { $k++; $new = 'Восстановленные файлы ' + $k }
                [SnFs.Fs]::Move($j.Path, $root + $new)
                $undo.Add('Initialize-SnFs; [SnFs.Fs]::Move(' + (& $q ($root + $new)) + ', ' + (& $q $j.Path) + ')')
                Mark 'ok' ('Папка без имени, куда вирус спрятал файлы, снова видна и называется «' + $new + '».')
            } else { Mark 'ok' ('Снова видно: ' + $j.Name) }
        } catch { Mark 'bad' ('Не удалось показать ' + $j.Path + ': ' + $_.Exception.Message) }
    }
    return @{ Found = $junk.Count; Moved = $moved; Shown = $shown }
}
# Вирус-ярлыки прописывают себя в автозапуск ПК (wscript + скрипт в AppData) и заражают каждую новую флешку.
function Remove-SnUsbWormAutorun($undo, [string]$qDir) {
    $rx = '(?i)\b(wscript|cscript)(\.exe)?["\s].*\.(vbs|vbe|js|jse|wsf)\b'
    $where = '(?i)\\AppData\\|\\Temp\\|\\ProgramData\\|\\Users\\Public\\'
    $n = 0
    $qf = {
        param($path)
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { return }
        try {
            [void](New-Item -ItemType Directory -Force -Path $qDir -ErrorAction Stop)
            $dst = Join-Path $qDir ([IO.Path]::GetFileName($path) + '.virus')
            Move-Item -LiteralPath $path -Destination $dst -Force -ErrorAction Stop
            $undo.Add("Move-Item -LiteralPath '" + $dst.Replace("'", "''") + "' -Destination '" + $path.Replace("'", "''") + "' -Force")
        } catch {}
    }
    foreach ($key in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        $p = $null; try { $p = Get-ItemProperty -LiteralPath $key -ErrorAction Stop } catch { continue }
        foreach ($pr in @($p.PSObject.Properties)) {
            if (@('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider') -contains $pr.Name) { continue }
            $v = [string]$pr.Value
            if ($v -notmatch $rx -or $v -notmatch $where) { continue }
            try {
                Remove-ItemProperty -LiteralPath $key -Name $pr.Name -ErrorAction Stop
                $n++
                Mark 'ok' ('Убран автозапуск скрипта: ' + $pr.Name + ' = ' + $v)
                $undo.Add("Set-ItemProperty -LiteralPath '" + $key + "' -Name '" + $pr.Name.Replace("'", "''") + "' -Value '" + $v.Replace("'", "''") + "'")
                $m = [regex]::Match($v, '(?i)[a-z]:\\[^"]+?\.(vbs|vbe|js|jse|wsf)\b')
                if ($m.Success) { & $qf $m.Value }
            } catch { Mark 'bad' ('Не удалось убрать автозапуск ' + $pr.Name + ': ' + $_.Exception.Message) }
        }
    }
    foreach ($sf in @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))) {
        if (-not $sf) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $sf -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '(?i)^\.(vbs|vbe|js|jse|wsf)$' })) {
            & $qf $f.FullName; $n++; Mark 'ok' ('Убран скрипт из автозагрузки: ' + $f.Name)
        }
    }
    if ($n -eq 0) { Mark 'ok' 'На компьютере нет автозапуска скриптов, как у вируса-ярлыков.' }
}
function Invoke-UsbFix {
    $global:Worst = 0
    $undo = New-Object System.Collections.Generic.List[string]
    $stamp = (Get-Date).ToString('yyyy-MM-dd_HH-mm')
    $qBase = Join-Path $env:SUPERNOVA_ROOT ('Supernova\Карантин флешек\' + $stamp)
    Emit 'Запреты на флешки в Windows:'
    $usbstor = $null; try { $usbstor = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\USBSTOR' -Name Start -ErrorAction Stop).Start } catch {}
    $deny = $null; try { $deny = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\RemovableStorageDevices' -Name Deny_All -ErrorAction Stop).Deny_All } catch {}
    if ($usbstor -eq 4 -or $deny -eq 1) { Mark 'warn' 'Флешки запрещены в настройках Windows. В школах и офисах так часто делают специально, поэтому Supernova это не меняет. Если запрет поставили не вы, обратитесь к администратору.' }
    else { Mark 'ok' 'Флешки в Windows не запрещены.' }
    $wp = $null; try { $wp = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\StorageDevicePolicies' -Name WriteProtect -ErrorAction Stop).WriteProtect } catch {}
    if ($wp -eq 1) {
        try { Set-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\StorageDevicePolicies' -Name WriteProtect -Value 0 -ErrorAction Stop; Mark 'ok' 'Был включён запрет записи на все флешки («Диск защищён от записи»), снял.'; $undo.Add("Set-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\StorageDevicePolicies' -Name WriteProtect -Value 1") }
        catch { Mark 'bad' ('Не удалось снять запрет записи на флешки: ' + $_.Exception.Message) }
    }

    Emit 'USB-устройства и диски:'
    foreach ($d in @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { [string]$_.Status -eq 'Error' -and @('USB', 'DiskDrive', 'WPD', 'Volume') -contains [string]$_.Class })) { Repair-SnPnpDevice $d $undo }
    foreach ($dk in @(Get-Disk -ErrorAction SilentlyContinue | Where-Object { [string]$_.BusType -eq 'USB' })) {
        $nm = [string]$dk.FriendlyName + ' (' + [math]::Round($dk.Size / 1GB, 1) + ' ГБ)'
        if ($dk.IsOffline) {
            try { Set-Disk -Number $dk.Number -IsOffline $false -ErrorAction Stop; Mark 'ok' ($nm + ': диск был отключён в Windows, подключил.'); $undo.Add('Set-Disk -Number ' + $dk.Number + ' -IsOffline $true') }
            catch { Mark 'bad' ($nm + ': диск отключён, подключить не удалось: ' + $_.Exception.Message) }
        }
        if ($dk.IsReadOnly) {
            try { Set-Disk -Number $dk.Number -IsReadOnly $false -ErrorAction Stop; Mark 'ok' ($nm + ': был «только для чтения», снял.'); $undo.Add('Set-Disk -Number ' + $dk.Number + ' -IsReadOnly $true') }
            catch { Mark 'warn' ($nm + ': только для чтения. Если на флешке есть переключатель Lock, сдвиньте его. Если флешка сама стала «только для чтения», она изнашивается: скопируйте с неё файлы.') }
        }
        if ([string]$dk.PartitionStyle -eq 'RAW') { Mark 'warn' ($nm + ': на флешке нет разделов, Windows предложит её отформатировать. Форматируйте, только если на ней нет нужных файлов. Если файлы нужны, сначала откройте «Вернуть удалённый файл» и запустите глубокий поиск.'); continue }
        foreach ($p in @(Get-Partition -DiskNumber $dk.Number -ErrorAction SilentlyContinue)) {
            if ([string]$p.DriveLetter -match '^[A-Za-z]$') { continue }
            if ($p.Size -lt 100MB -or $p.IsHidden -or [string]$p.Type -match 'Reserved|System|Recovery|Unknown') { continue }
            try {
                Add-PartitionAccessPath -DiskNumber $dk.Number -PartitionNumber $p.PartitionNumber -AssignDriveLetter -ErrorAction Stop
                $p2 = Get-Partition -DiskNumber $dk.Number -PartitionNumber $p.PartitionNumber -ErrorAction Stop
                if ([string]$p2.DriveLetter -match '^[A-Za-z]$') {
                    Mark 'ok' ($nm + ': у раздела не было буквы, поэтому его не было видно в «Этот компьютер». Назначил ' + $p2.DriveLetter + ':.')
                    $undo.Add('Remove-PartitionAccessPath -DiskNumber ' + $dk.Number + ' -PartitionNumber ' + $p.PartitionNumber + " -AccessPath '" + $p2.DriveLetter + ":\'")
                }
            } catch { Mark 'warn' ($nm + ': не удалось назначить букву разделу: ' + $_.Exception.Message) }
        }
    }

    $roots = @(Get-SnUsbRoots)
    if (-not $roots.Count) { Mark 'warn' 'Флешка не найдена. Вставьте её в другой разъём (лучше сзади ПК), без удлинителя и USB-хаба, и запустите мастер ещё раз.' }
    foreach ($r in $roots) {
        $L = $r.Substring(0, 2)
        Emit ('Флешка ' + $L)
        $vol = $null; try { $vol = Get-Volume -DriveLetter $r[0] -ErrorAction Stop } catch {}
        $fs = ''; if ($vol) { $fs = [string]$vol.FileSystem }
        if ($vol -and $vol.Size -gt 0 -and ($fs -eq 'RAW' -or $fs -eq '')) {
            Mark 'bad' ($L + ' не читается: Windows не узнаёт файловую систему и просит отформатировать. НЕ форматируйте, если там нужные файлы. Сначала откройте «Вернуть удалённый файл», запустите глубокий поиск по ' + $L + ' и сохраните файлы на другой диск.')
            continue
        }
        if (-not (Test-Path -LiteralPath $r)) { Mark 'info' ($L + ': нет носителя (пустой картридер).'); continue }
        $lbl = ''; if ($vol -and $vol.FileSystemLabel) { $lbl = ' «' + $vol.FileSystemLabel + '»' }
        $sz = ''; if ($vol -and $vol.Size) { $sz = ', ' + [math]::Round($vol.Size / 1GB, 1) + ' ГБ' }
        Mark 'info' ($L + $lbl + ', ' + $fs + $sz)
        Emit 'Проверяю файловую систему (закрою открытые с флешки файлы)...'
        Run-Exe 'chkdsk.exe' @($L, '/f', '/x') 'oem'
        $rc = $LASTEXITCODE
        if ($rc -eq 0) { Mark 'ok' ($L + ': ошибок файловой системы нет.') }
        elseif ($rc -eq 1 -or $rc -eq 2) { Mark 'ok' ($L + ': ошибки файловой системы найдены и исправлены.') }
        else { Mark 'warn' ($L + ': проверка не закончилась (код ' + $rc + '). Закройте программы, которые открыли файлы с флешки, и запустите мастер ещё раз.') }
        $c = Invoke-SnUsbClean $r ($qBase + '_' + $r[0]) $undo
        if ($c.Found -eq 0) { Mark 'ok' ($L + ': вирус-ярлыков и спрятанных файлов нет.') }
        $mp = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
        $small = ($vol -and $vol.Size -gt 0 -and $vol.Size -lt 70GB)
        if (($c.Moved -gt 0 -or $small) -and (Test-Path -LiteralPath $mp)) {
            Emit ('Проверяю ' + $L + ' антивирусом Windows...')
            Run-Exe $mp @('-Scan', '-ScanType', '3', '-File', $r) 'oem'
            $mrc = $LASTEXITCODE
            if ($mrc -eq 0) { Mark 'ok' ($L + ': антивирус угроз не нашёл.') }
            elseif ($mrc -eq 2) { Mark 'warn' ($L + ': антивирус нашёл угрозы и обезвредил их. Подробности: Безопасность Windows > Журнал защиты.') }
            else { Mark 'info' ($L + ': антивирус Windows не проверил флешку (код ' + $mrc + '), возможно, стоит другой антивирус.') }
        }
    }
    Emit 'Следы вируса-ярлыков на этом компьютере:'
    Remove-SnUsbWormAutorun $undo ($qBase + '_PC')
    if ($undo.Count) { Undo ($undo -join "`n") }
    Finish-Diag 'Флешка проверена: ошибок нет, всё видно, вирусов нет.' 'Флешка: исправлено, но есть замечания. Смотрите оранжевые строки в журнале.' 'Флешка: есть проблемы, смотрите красные строки в журнале.'
}

# ------------------------------------------------------------------------------------
#  Глубокий поиск удалённых файлов: Windows File Recovery (бесплатная программа Microsoft)
# ------------------------------------------------------------------------------------
function Get-WinFrExe {
    foreach ($c in @((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winfr.exe'), (Join-Path $env:windir 'System32\winfr.exe'))) { if (Test-Path -LiteralPath $c) { return $c } }
    $g = Get-Command winfr.exe -ErrorAction SilentlyContinue
    if ($g) { return [string]$g.Source }
    return ''
}
# Фильтр /n: «отчёт» -> *отчёт*, «.docx» -> *.docx, путь или маску оставляем как есть.
function Get-WinFrFilter([string]$q) {
    $q = $q.Trim().Trim('"')
    if (-not $q) { return '' }
    if ($q -match '[\*\?\\]') { return $q }
    if ($q.StartsWith('.')) { return '*' + $q }
    return '*' + $q + '*'
}
function Invoke-WinFrRecover([string]$src, [string]$dst, [string]$query, [bool]$deep = $false) {
    $global:Worst = 0
    $src = $src.Substring(0, 1).ToUpper() + ':'; $dst = $dst.Substring(0, 1).ToUpper() + ':'
    if ($src -eq $dst) { Verdict 'bad' 'Восстанавливать нужно на другой диск или флешку, иначе найденные файлы затрут удалённые.'; return }
    $filter = Get-WinFrFilter $query
    if (-not $filter) { Verdict 'bad' 'Не указано, что искать: часть имени файла или расширение (например, .docx).'; return }
    $wf = Get-WinFrExe
    if (-not $wf) {
        Emit 'Ставлю бесплатную программу Microsoft «Windows File Recovery» из Microsoft Store...'
        $wg = Get-WingetExe
        if ($wg) { Run-Exe $wg @('install', '--id', '9N26S50LN705', '--source', 'msstore', '--accept-package-agreements', '--accept-source-agreements', '--silent') 'utf8' }
        $wf = Get-WinFrExe
        if (-not $wf) {
            try { Start-Process 'ms-windows-store://pdp/?ProductId=9N26S50LN705' } catch {}
            Verdict 'bad' 'Не удалось поставить Windows File Recovery. Сейчас откроется Microsoft Store: нажмите «Получить», затем запустите глубокий поиск ещё раз.'; return
        }
    }
    $fs = ''; try { $fs = [string](Get-Volume -DriveLetter $src[0] -ErrorAction Stop).FileSystem } catch {}
    $mode = '/regular'; if ($deep -or $fs -ne 'NTFS') { $mode = '/extensive' }
    Emit ('Ищу «' + $filter + '» на диске ' + $src + ' (' + $fs + ', режим ' + $mode.TrimStart('/') + '). Найденное сохраню на ' + $dst)
    if ($mode -eq '/extensive') { Emit 'Тщательный поиск читает весь диск и может идти долго (на большом диске - часы). Можно не ждать: результат появится в папке Recovery на диске ' + $dst + '.' }
    $before = @(Get-ChildItem -LiteralPath ($dst + '\') -Directory -Filter 'Recovery_*' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    Run-Exe $wf @($src, $dst, $mode, '/n', $filter, '/a') 'oem'
    $rec = @(Get-ChildItem -LiteralPath ($dst + '\') -Directory -Filter 'Recovery_*' -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.FullName } | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
    $n = 0
    if ($rec.Count) { $n = @(Get-ChildItem -LiteralPath $rec[0].FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'RecoveryLog*' }).Count }
    if ($n -gt 0) {
        try { Start-Process explorer.exe $rec[0].FullName } catch {}
        Verdict 'ok' ('Найдено и сохранено файлов: ' + $n + '. Они в папке ' + $rec[0].FullName + '. Откройте и проверьте: часть найденных файлов может быть повреждена.')
    } elseif ($mode -eq '/regular') {
        Verdict 'warn' 'Быстрый поиск ничего не нашёл. Запустите поиск ещё раз и выберите «Тщательно»: он дольше, но находит больше.'
    } else {
        Verdict 'warn' 'Файлы не найдены. Возможно, место на диске уже занято новыми данными. Чем меньше работать на диске после удаления, тем больше шансов.'
    }
}

# Самопроверка новых мастеров 3.1.9 (на настоящем Windows, ничего в системе не меняет).
function Test-Features319 {
    try {
        $eps = @(Get-SnAudioEndpoints)
        $comp = 'ok'; try { Initialize-SnAudio; $null = [SnAudio.Vol]::Has(0) } catch { $comp = $_.Exception.Message; Emit ('STBAD|звук: C# громкости не собрался: ' + $comp) }
        $use = @(Get-SnCapInUse 'webcam').Count + @(Get-SnCapInUse 'microphone').Count
        Emit ('ST|звук: устройств ' + $eps.Count + ', громкость: ' + $comp + ', камера/микрофон заняты: ' + $use)
    } catch { Emit ('STBAD|звук и камера: ' + $_.Exception.Message) }
    try {
        Emit ('ST|флешки: найдено ' + @(Get-SnUsbRoots).Count + ', winfr: ' + $(if (Get-WinFrExe) { 'есть' } else { 'нет' }))
        foreach ($c in @(@('отчёт', '*отчёт*'), @('.docx', '*.docx'), @('*.pdf', '*.pdf'), @('\Users\a\', '\Users\a\'), @('  ', ''))) { if ((Get-WinFrFilter $c[0]) -ne $c[1]) { Emit ('STBAD|winfr: фильтр для «' + $c[0] + '» = ' + (Get-WinFrFilter $c[0])) } }
    } catch { Emit ('STBAD|флешки: ' + $_.Exception.Message) }
    # Вирус-ярлыки: настоящая «флешка» в папке, папка с именем из неразрывного пробела, чистка, отмена.
    $tmp = Join-Path $env:SUPERNOVA_ROOT ('Supernova\selftest\usb_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $blank = $tmp + '\' + [string][char]0xA0
    try {
        Initialize-SnFs
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'docs'))
        [IO.File]::WriteAllText((Join-Path $tmp 'docs\doc.txt'), 'x')
        [SnFs.Fs]::Move((Join-Path $tmp 'docs'), $blank)
        [SnFs.Fs]::SetAttr($blank, 0x16)
        [IO.File]::WriteAllText((Join-Path $tmp 'ok.txt'), 'x')
        $vbs = Join-Path $tmp 'x.vbs'; [IO.File]::WriteAllText($vbs, "' test"); [IO.File]::SetAttributes($vbs, 'Hidden')
        [IO.File]::WriteAllText((Join-Path $tmp 'autorun.inf'), "[autorun]`r`nopen=wscript x.vbs")
        $sh = New-Object -ComObject WScript.Shell
        $l = $sh.CreateShortcut((Join-Path $tmp 'Docs.lnk')); $l.TargetPath = (Join-Path $env:windir 'System32\wscript.exe'); $l.Arguments = 'x.vbs'; $l.Save()
        $u = New-Object System.Collections.Generic.List[string]
        $q = Join-Path $tmp '_q'
        $found = @(Get-SnUsbJunk $tmp).Count
        $res = Invoke-SnUsbClean $tmp $q $u
        $okDir = Join-Path $tmp 'Восстановленные файлы'
        $bad = @()
        if ($found -ne 4) { $bad += ('найдено ' + $found + ' вместо 4') }
        if (-not (Test-Path -LiteralPath (Join-Path $tmp 'ok.txt'))) { $bad += 'тронут обычный файл' }
        foreach ($f in 'Docs.lnk', 'x.vbs', 'autorun.inf') { if (Test-Path -LiteralPath (Join-Path $tmp $f)) { $bad += ('не убран ' + $f) } }
        if (-not (Test-Path -LiteralPath (Join-Path $okDir 'doc.txt'))) { $bad += 'спрятанная папка не возвращена' }
        elseif (([int](Get-Item -LiteralPath $okDir -Force).Attributes -band 6) -ne 0) { $bad += 'папка осталась скрытой' }
        if (@(Get-ChildItem -LiteralPath $q -Force -ErrorAction SilentlyContinue).Count -ne 3) { $bad += 'в карантине не 3 файла' }
        if ($u.Count -lt 4) { $bad += ('кодов отмены ' + $u.Count) }
        foreach ($x in $u) { & ([scriptblock]::Create($x)) }
        if (-not (Test-Path -LiteralPath (Join-Path $tmp 'x.vbs')) -or -not [SnFs.Fs]::Exists($blank)) { $bad += 'отмена не вернула файлы' }
        if ($bad.Count) { Emit ('STBAD|вирус-ярлыки: ' + ($bad -join '; ')) } else { Emit ('ST|вирус-ярлыки: найдено ' + $found + ', в карантин ' + $res.Moved + ', показано ' + $res.Shown + ', отмена ok') }
    } catch { Emit ('STBAD|вирус-ярлыки: ' + $_.Exception.Message) }
    finally {
        try { if ([SnFs.Fs]::Exists($blank)) { [SnFs.Fs]::SetAttr($blank, 0x10); [SnFs.Fs]::Move($blank, (Join-Path $tmp 'blank_del')) } } catch {}
        try { Get-ChildItem -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Attributes = 'Normal' } catch {} }; Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    }
}

function Invoke-NetDiag {
    $global:Worst = 0
    Emit 'Проверка интернета и DNS (по шагам):'
    $up = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
    if ($up.Count -eq 0) {
        $np = Get-NetDriverProblem
        if ($np.Kind -ne 'ok') { Mark 'bad' (Format-NetDriverProblem $np); Verdict 'bad' (Format-NetDriverProblem $np); return }
        Mark 'bad' 'Нет активного сетевого адаптера (кабель/Wi-Fi отключён).'; Verdict 'bad' 'Нет активного сетевого подключения. Проверьте кабель или Wi-Fi.'; return
    }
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
        if ((Get-WinHttpProxy).Set) { Mark 'warn' 'Задан системный прокси WinHTTP (он может мешать скачиванию и обновлению).' }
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

# ---------- Проверка прошивки принтера («прошит» ли он под заправку без чипа) ----------
# Сеть: SNMP v2c/v1 (UDP 161, сообщество public) - описание устройства, версия прошивки,
# расходники (Printer-MIB). Признаки «фикс»-прошивки: метка FIX/MOD в версии или описании;
# у Samsung (и Xerox/HP на его основе) родной картридж показывает чип «S/N:CRUM-…», а прошитый
# работает без чипа - серийника нет, уровень тонера «неизвестен».
function ConvertTo-BerLen([int]$n) {
    if ($n -lt 0x80) { return [byte[]]@($n) }
    $b = New-Object System.Collections.Generic.List[byte]
    while ($n -gt 0) { $b.Insert(0, [byte]($n -band 0xFF)); $n = $n -shr 8 }
    return [byte[]](@([byte](0x80 + $b.Count)) + $b.ToArray())
}
function ConvertTo-BerTlv([int]$tag, [byte[]]$val) {
    if ($null -eq $val) { $val = [byte[]]@() }
    return [byte[]](@([byte]$tag) + (ConvertTo-BerLen $val.Length) + $val)
}
function ConvertTo-BerInt([long]$v) {
    $b = New-Object System.Collections.Generic.List[byte]
    do { $b.Insert(0, [byte]($v -band 0xFF)); $v = $v -shr 8 } while (-not (($v -eq 0 -and $b[0] -lt 0x80) -or ($v -eq -1 -and $b[0] -ge 0x80)))
    return ConvertTo-BerTlv 0x02 $b.ToArray()
}
function ConvertTo-BerOid([string]$oid) {
    $p = @($oid.Trim('.').Split('.') | ForEach-Object { [long]$_ })
    $b = New-Object System.Collections.Generic.List[byte]
    $b.Add([byte](40 * $p[0] + $p[1]))
    for ($i = 2; $i -lt $p.Count; $i++) {
        $v = $p[$i]; $t = New-Object System.Collections.Generic.List[byte]
        $t.Add([byte]($v -band 0x7F)); $v = $v -shr 7
        while ($v -gt 0) { $t.Insert(0, [byte](0x80 -bor ($v -band 0x7F))); $v = $v -shr 7 }
        $b.AddRange($t)
    }
    return ConvertTo-BerTlv 0x06 $b.ToArray()
}
function New-SnmpGetPacket([string[]]$oids, [string]$community = 'public', [int]$ver = 1, [int]$reqId = 1) {
    $vbs = New-Object System.Collections.Generic.List[byte]
    foreach ($o in $oids) { $vbs.AddRange([byte[]](ConvertTo-BerTlv 0x30 ([byte[]]((ConvertTo-BerOid $o) + (ConvertTo-BerTlv 0x05 $null))))) }
    $pdu = [byte[]]((ConvertTo-BerInt $reqId) + (ConvertTo-BerInt 0) + (ConvertTo-BerInt 0) + (ConvertTo-BerTlv 0x30 $vbs.ToArray()))
    $msg = [byte[]]((ConvertTo-BerInt $ver) + (ConvertTo-BerTlv 0x04 ([Text.Encoding]::ASCII.GetBytes($community))) + (ConvertTo-BerTlv 0xA0 $pdu))
    return ConvertTo-BerTlv 0x30 $msg
}
# Разбор одного TLV: возвращает тег, начало и длину значения, конец элемента.
function Read-BerTlv([byte[]]$b, [int]$pos) {
    if ($pos + 2 -gt $b.Length) { throw 'SNMP: ответ обрезан' }
    $tag = [int]$b[$pos]; $l = [int]$b[$pos + 1]; $p = $pos + 2
    if ($l -ge 0x80) {
        $n = $l - 0x80; if ($n -lt 1 -or $n -gt 4) { throw 'SNMP: неверная длина' }
        $l = 0; for ($i = 0; $i -lt $n; $i++) { $l = ($l -shl 8) + [int]$b[$p + $i] }; $p += $n
    }
    if ($p + $l -gt $b.Length) { throw 'SNMP: ответ обрезан' }
    return @{ Tag = $tag; Start = $p; Len = $l; End = $p + $l }
}
function ConvertFrom-BerValue([byte[]]$b, $t) {
    switch ($t.Tag) {
        0x02 {
            if ($t.Len -eq 0) { return 0 }
            [long]$v = $(if ($b[$t.Start] -ge 0x80) { -1 } else { 0 })
            for ($i = 0; $i -lt $t.Len; $i++) { $v = ($v -shl 8) -bor $b[$t.Start + $i] }
            return $v
        }
        { $_ -in 0x41, 0x42, 0x43 } { [long]$v = 0; for ($i = 0; $i -lt $t.Len; $i++) { $v = ($v -shl 8) + $b[$t.Start + $i] }; return $v }
        0x04 {
            $raw = New-Object byte[] $t.Len; [Array]::Copy($b, $t.Start, $raw, 0, $t.Len)
            try { $s = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($raw) } catch { $s = [Text.Encoding]::GetEncoding(28591).GetString($raw) }
            return ($s -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '').Trim()
        }
        0x06 {
            $p = @(); $first = [int]$b[$t.Start]; $p += [math]::Floor($first / 40); $p += $first % 40
            [long]$v = 0
            for ($i = 1; $i -lt $t.Len; $i++) { $x = $b[$t.Start + $i]; $v = ($v -shl 7) + ($x -band 0x7F); if ($x -lt 0x80) { $p += $v; $v = 0 } }
            return ($p -join '.')
        }
        0x40 { return (@(0..($t.Len - 1) | ForEach-Object { $b[$t.Start + $_] }) -join '.') }
        default { return $null }   # NULL, noSuchObject/Instance, endOfMibView
    }
}
# Ответ SNMP -> @{ Error = errorStatus; Values = @{ oid = значение } }
function Read-SnmpResponse([byte[]]$b) {
    $msg = Read-BerTlv $b 0; if ($msg.Tag -ne 0x30) { throw 'SNMP: это не ответ SNMP' }
    $ver = Read-BerTlv $b $msg.Start
    $com = Read-BerTlv $b $ver.End
    $pdu = Read-BerTlv $b $com.End; if ($pdu.Tag -ne 0xA2) { throw ('SNMP: неожиданный тип ответа 0x{0:X2}' -f $pdu.Tag) }
    $rid = Read-BerTlv $b $pdu.Start
    $es = Read-BerTlv $b $rid.End
    $ei = Read-BerTlv $b $es.End
    $vl = Read-BerTlv $b $ei.End
    $res = @{ Error = [int](ConvertFrom-BerValue $b $es); Values = @{} }
    $p = $vl.Start
    while ($p -lt $vl.End) {
        $vb = Read-BerTlv $b $p
        $o = Read-BerTlv $b $vb.Start; $v = Read-BerTlv $b $o.End
        $res.Values[[string](ConvertFrom-BerValue $b $o)] = ConvertFrom-BerValue $b $v
        $p = $vb.End
    }
    return $res
}
function Invoke-SnmpGet([string]$ip, [string[]]$oids, [string]$community = 'public', [int]$ms = 1500, [int]$ver = 1, [int]$port = 161) {
    $u = New-Object System.Net.Sockets.UdpClient
    try {
        $u.Client.ReceiveTimeout = $ms
        $pkt = New-SnmpGetPacket $oids $community $ver (Get-Random -Minimum 1000 -Maximum 2000000000)
        $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($ip), $port)
        for ($try = 0; $try -lt 2; $try++) {
            [void]$u.Send($pkt, $pkt.Length, $ep)
            try { $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0); return (Read-SnmpResponse ($u.Receive([ref]$from))) } catch {}
        }
        return $null
    } finally { $u.Close() }
}
$global:PrnFwOids = [ordered]@{
    SysDescr = '1.3.6.1.2.1.1.1.0'; SysName = '1.3.6.1.2.1.1.5.0'; Model = '1.3.6.1.2.1.25.3.2.1.3.1'
    FwRev = '1.3.6.1.2.1.47.1.1.1.1.9.1'; SwRev = '1.3.6.1.2.1.47.1.1.1.1.10.1'; Serial = '1.3.6.1.2.1.43.5.1.1.17.1'
}
# Опрос принтера по сети. Возвращает @{ Ok; Texts = @{имя=текст}; Supplies = @(@{Desc;Type;Level;Max}) }
function Get-PrinterFwInfo([string]$ip, [string]$community = 'public', [int]$port = 161) {
    $info = @{ Ok = $false; Ver = 0; Texts = [ordered]@{}; Supplies = @() }
    $oids = @($global:PrnFwOids.Values)
    for ($i = 1; $i -le 6; $i++) { foreach ($c in 5, 6, 8, 9) { $oids += ('1.3.6.1.2.1.43.11.1.1.' + $c + '.1.' + $i) } }
    $r = $null
    foreach ($ver in 1, 0) {
        $r = Invoke-SnmpGet $ip $oids $community 1500 $ver $port
        if ($null -eq $r) { continue }
        $info.Ver = $ver
        if ($r.Error -ne 0) {
            # SNMP v1: одна несуществующая ветка ломает весь запрос - спросим по одной.
            $all = @{}
            foreach ($o in $oids) { $x = Invoke-SnmpGet $ip @($o) $community 800 $ver $port; if ($x -and $x.Error -eq 0) { foreach ($k in $x.Values.Keys) { $all[$k] = $x.Values[$k] } } }
            $r = @{ Error = 0; Values = $all }
        }
        break
    }
    if ($null -eq $r) { return $info }
    $info.Ok = $true
    foreach ($k in $global:PrnFwOids.Keys) { $v = $r.Values[$global:PrnFwOids[$k]]; if ($null -ne $v -and [string]$v -ne '') { $info.Texts[$k] = [string]$v } }
    $sup = @()
    for ($i = 1; $i -le 6; $i++) {
        $d = $r.Values['1.3.6.1.2.1.43.11.1.1.6.1.' + $i]
        if ($null -eq $d) { continue }
        $sup += @{ Desc = [string]$d; Type = $r.Values['1.3.6.1.2.1.43.11.1.1.5.1.' + $i]; Max = $r.Values['1.3.6.1.2.1.43.11.1.1.8.1.' + $i]; Level = $r.Values['1.3.6.1.2.1.43.11.1.1.9.1.' + $i] }
    }
    $info.Supplies = $sup
    return $info
}
# Вывод по собранным сведениям (без сети, проверяется тестами).
# Kind: flashed (метка прошивки найдена), likely (похоже на прошитый), original (похоже на родную), unknown.
function Get-PrinterFwVerdict($info) {
    $res = @{ Kind = 'unknown'; Reasons = @(); Vendor = '' }
    if ($null -eq $info -or -not $info.Ok) { $res.Reasons += 'Принтер не ответил по SNMP: сведений о прошивке нет.'; return $res }
    $all = (@($info.Texts.Values) + @($info.Supplies | ForEach-Object { $_.Desc })) -join ' | '
    $res.Vendor = $(if ($all -match '(?i)samsung') { 'Samsung' } elseif ($all -match '(?i)xerox') { 'Xerox' } elseif ($all -match '(?i)\bHP\b|hewlett|laserjet') { 'HP' } elseif ($all -match '(?i)pantum') { 'Pantum' } elseif ($all -match '(?i)kyocera') { 'Kyocera' } elseif ($all -match '(?i)canon') { 'Canon' } elseif ($all -match '(?i)brother') { 'Brother' } else { '' })
    $tag = [regex]::Match($all, '(?i)(?<![a-z])(fix(ed)?|mod(ded)?|hack(ed)?|crum[ _-]?off|chip[ _-]?(off|less|free)|no[ _-]?chip|без[ _-]?чипа|прошит\w*)(?![a-z])')
    if ($tag.Success) {
        $src = 'описании'; foreach ($k in $info.Texts.Keys) { if ($info.Texts[$k] -match [regex]::Escape($tag.Value)) { $src = $k; break } }
        $res.Kind = 'flashed'; $res.Reasons += ('В сведениях принтера есть метка «' + $tag.Value + '» (' + $src + ') - так помечают изменённую прошивку.')
        return $res
    }
    $toner = @($info.Supplies | Where-Object { [int]$_.Type -in 3, 21 -or ($null -eq $_.Type -and $_.Desc -match '(?i)toner|тонер') -or $_.Desc -match '(?i)toner|тонер' })
    if ($toner.Count -eq 0) { $res.Reasons += 'Принтер не сообщает сведения о картриджах.'; return $res }
    $crumBrand = $res.Vendor -in 'Samsung', 'Xerox', 'HP'
    $withSn = @($toner | Where-Object { $_.Desc -match '(?i)S/?N\s*[:#]?\s*\S{4,}|CRUM' })
    $unknownLvl = @($toner | Where-Object { $null -eq $_.Level -or [long]$_.Level -lt 0 })
    if ($withSn.Count -gt 0) {
        $res.Kind = 'original'; $res.Reasons += ('Картридж с чипом: принтер видит его серийный номер (' + $withSn[0].Desc + ').')
        if ($unknownLvl.Count -eq 0) { $res.Reasons += 'Уровень тонера известен.' }
        return $res
    }
    if ($res.Vendor -eq 'Samsung' -and $unknownLvl.Count -gt 0) {
        $res.Kind = 'likely'; $res.Reasons += ('Samsung не видит чип картриджа (нет «S/N:CRUM») и не знает уровень тонера, но печатает - так ведёт себя прошитый аппарат.')
        return $res
    }
    if ($crumBrand -and $unknownLvl.Count -gt 0) {
        $res.Kind = 'likely'; $res.Reasons += 'Уровень тонера неизвестен и серийного номера картриджа нет: чип не читается. Так бывает у прошитых аппаратов, но и у картриджа с неисправным чипом.'
        return $res
    }
    if ($unknownLvl.Count -eq 0) { $res.Kind = 'original'; $res.Reasons += ('Принтер знает уровень тонера: ' + (($toner | ForEach-Object { $_.Desc + ' ' + $(if ([long]$_.Max -gt 0) { [string][math]::Round(100 * [long]$_.Level / [long]$_.Max) + '%' } else { [string]$_.Level }) }) -join '; ') + '.'); return $res }
    $res.Reasons += 'Уровень тонера неизвестен, но у этой марки это не однозначный признак.'
    return $res
}
function Get-PrinterFwManualHint([string]$vendor) {
    switch ($vendor) {
        'Samsung' { return 'Распечатайте отчёт о конфигурации (зажмите кнопку «Стоп»/«Печать экрана» на 4-6 секунд, пока не замигает индикатор). Если в строке версии прошивки есть FIX или в отчёте о расходниках нет серийного номера картриджа (CRUM) - принтер прошит.' }
        'Xerox' { return 'Распечатайте отчёт о конфигурации (зажмите кнопку WPS/«Стоп» на 5-10 секунд). В прошитом аппарате версия прошивки обычно с пометкой FIX, а серийника картриджа в отчёте нет.' }
        'HP' { return 'Распечатайте страницу конфигурации и состояния расходных материалов (меню «Отчёты» или зажмите кнопку «Отмена» на 10 секунд). Если картридж не определяется («Неоригинальный»/без уровня), но печать идёт без предупреждений - возможно, прошит.' }
        default { return 'Распечатайте отчёт о конфигурации принтера (через меню или долгое нажатие кнопки, см. инструкцию) и посмотрите версию прошивки: метка FIX/Mod означает изменённую прошивку.' }
    }
}
# Адрес принтера: порт TCP/IP, затем WSD (свойство PnP-X «IP-адрес»).
function Get-PrinterAddress([string]$name) {
    $p = Get-Printer -Name $name -ErrorAction SilentlyContinue
    if ($null -eq $p) { return $null }
    try { $port = Get-PrinterPort -Name $p.PortName -ErrorAction SilentlyContinue; if ($port -and $port.PrinterHostAddress) { return [string]$port.PrinterHostAddress } } catch {}
    if ([string]$p.PortName -match '^IP_(\d+\.\d+\.\d+\.\d+)') { return $Matches[1] }
    if ([string]$p.PortName -like 'WSD*') {
        try {
            foreach ($d in @(Get-PnpDevice -FriendlyName $name -ErrorAction SilentlyContinue)) {
                $v = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName '{656A3BB3-ECC0-43FD-8477-4AE0404A96CD} 12297' -ErrorAction SilentlyContinue).Data
                foreach ($a in @($v)) { if ([string]$a -match '^\d+\.\d+\.\d+\.\d+$') { return [string]$a } }
            }
        } catch {}
    }
    return $null
}
function Invoke-PrinterFwCheck([string]$name, [string]$ip = '') {
    $global:Worst = 0
    Emit ('Проверка прошивки принтера: ' + $(if ($name) { $name } else { $ip }))
    $addr = $ip
    if (-not $addr -and $name) { $addr = Get-PrinterAddress $name }
    $hint = ''
    $drv = ''; if ($name) { try { $drv = [string](Get-Printer -Name $name -ErrorAction SilentlyContinue).DriverName } catch {} }
    if (-not $addr) {
        Mark 'info' 'Принтер подключён по USB или его адрес не найден: по кабелю USB Windows не может прочитать прошивку.'
        $v = $(if ($drv -match '(?i)samsung') { 'Samsung' } elseif ($drv -match '(?i)xerox') { 'Xerox' } elseif ($drv -match '(?i)\bHP\b|laserjet') { 'HP' } else { '' })
        Emit ('Как проверить вручную: ' + (Get-PrinterFwManualHint $v))
        Verdict 'info' 'Автоматически не определить (USB). Распечатайте отчёт о конфигурации - подсказка в журнале. Если у принтера есть сеть, укажите его IP-адрес в поле ниже и повторите.'
        return
    }
    Emit ('Адрес принтера: ' + $addr + '. Опрос по SNMP (UDP 161, public)...')
    $info = Get-PrinterFwInfo $addr
    if ($info.Ok) {
        foreach ($k in $info.Texts.Keys) {
            $lbl = @{ SysDescr = 'Описание'; SysName = 'Имя'; Model = 'Модель'; FwRev = 'Прошивка'; SwRev = 'ПО'; Serial = 'Серийный номер' }[$k]
            Emit ('  ' + $lbl + ': ' + $info.Texts[$k])
        }
        foreach ($s in $info.Supplies) { Emit ('  Расходник: ' + $s.Desc + ' (уровень ' + $s.Level + ' из ' + $s.Max + ')') }
    }
    $r = Get-PrinterFwVerdict $info
    foreach ($x in $r.Reasons) { Mark $(if ($r.Kind -in 'flashed', 'likely') { 'warn' } else { 'info' }) $x }
    $v = $r.Vendor; if (-not $v -and $drv -match '(?i)samsung') { $v = 'Samsung' }
    Emit ('Как проверить вручную: ' + (Get-PrinterFwManualHint $v))
    $keep = ' Не обновляйте прошивку (в том числе через программу производителя и Windows Update): новая прошивка снова потребует картриджи с чипом.'
    switch ($r.Kind) {
        'flashed' { Verdict 'warn' ('Принтер прошит (изменённая прошивка, работает без чипов).' + $keep) }
        'likely' { Verdict 'warn' ('Похоже, принтер прошит: чип картриджа не читается, а печать идёт. Для точного ответа распечатайте отчёт о конфигурации.' + $keep) }
        'original' { Verdict 'ok' 'Похоже, прошивка родная: принтер читает чип картриджа. Заправленному картриджу понадобится новый чип.' }
        default {
            if (-not $info.Ok) { Verdict 'info' 'Принтер не ответил по SNMP (выключен, другой адрес или SNMP отключён в его настройках). Проверьте вручную по отчёту о конфигурации - подсказка в журнале.' }
            else { Verdict 'info' 'Точно определить не удалось. Проверьте вручную по отчёту о конфигурации - подсказка в журнале.' }
        }
    }
}

# Самопроверка «Прошит или нет?» без принтера: пакет SNMP и выводы по готовым сведениям.
function Test-PrinterFw {
    try {
        $bad = @()
        $pkt = [byte[]](New-SnmpGetPacket @('1.3.6.1.2.1.1.1.0', '1.3.6.1.4.1.236.11.5.1.1.1.1.0') 'public' 1 300000)
        $pdu = [Array]::IndexOf($pkt, [byte]0xA0); $pkt[$pdu] = 0xA2
        $r = Read-SnmpResponse $pkt
        if ($r.Error -ne 0 -or -not $r.Values.ContainsKey('1.3.6.1.4.1.236.11.5.1.1.1.1.0')) { $bad += 'пакет SNMP не разбирается' }
        $mk = { param($d, $t, $l) @{ Ok = $true; Texts = [ordered]@{ SysDescr = $d }; Supplies = @(@{ Desc = $t; Type = 3; Level = $l; Max = 1000 }) } }
        foreach ($c in @(
                @('Samsung M2070 Series; V3.00.01.31_FIX MAR-05-2015', 'Black Toner', -2, 'flashed'),
                @('Samsung M2070 Series; V3.00.01.31 MAR-05-2015', 'Black Toner', -2, 'likely'),
                @('Samsung M2070 Series; V3.00.01.31 MAR-05-2015', 'Black Toner S/N:CRUM-14081812345', 430, 'original'),
                @('HP ETHERNET MULTI-ENVIRONMENT', 'Black Cartridge HP CF283A', 67, 'original'),
                @('Prefix Hotfix Model', 'Toner', -2, 'unknown'))) {
            $k = (Get-PrinterFwVerdict (& $mk $c[0] $c[1] $c[2])).Kind
            if ($k -ne $c[3]) { $bad += ($c[0] + ': ' + $k + ' вместо ' + $c[3]) }
        }
        if ((Get-PrinterFwVerdict @{ Ok = $false }).Kind -ne 'unknown') { $bad += 'нет ответа' }
        if ($bad.Count) { Emit ('STBAD|прошивка принтера: ' + ($bad -join '; ')) } else { Emit 'ST|прошивка принтера: проверка работает' }
    } catch { Emit ('STBAD|прошивка принтера: ' + $_.Exception.Message) }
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
#  Supernova 2.0: очистка с подсчётом, безопасность, железо, отчёт мастеру, обновления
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

# ------------------------------------------------------------------------------------
#  Ярлыки удалённых программ: на Рабочем столе и в меню «Пуск» остаются ярлыки, которые
#  ведут в никуда (программа удалена, а ярлык нет). Убираем ТОЛЬКО проверяемо мёртвые:
#  .lnk с полным локальным путём к отсутствующему файлу; .url игр Steam, которых больше нет
#  ни в одной библиотеке Steam; .url со ссылкой вида что-то:// , если программа для неё не
#  установлена или её значок исчез вместе с папкой программы. Ярлыки на сайты, системные,
#  сетевые и на отключённые диски не трогаем. Ярлыки не удаляются, а переносятся в
#  резервную папку и возвращаются кнопкой «Отменить это действие».
# ------------------------------------------------------------------------------------
function Get-SteamInstalledApps {
    # Возвращает @{ Ids = набор id }; $null = Steam не найден или часть библиотек недоступна (тогда игры Steam не судим).
    $sp = $null
    foreach ($k in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try { $v = Get-ItemProperty -LiteralPath $k -ErrorAction Stop; if ($v.SteamPath) { $sp = [string]$v.SteamPath } elseif ($v.InstallPath) { $sp = [string]$v.InstallPath } } catch {}
        if ($sp -and (Test-Path -LiteralPath $sp)) { break } else { $sp = $null }
    }
    if (-not $sp) { return $null }
    $sp = $sp.Replace('/', '\')
    $libs = New-Object System.Collections.Generic.List[string]; $libs.Add($sp)
    try { foreach ($m in [regex]::Matches([IO.File]::ReadAllText((Join-Path $sp 'steamapps\libraryfolders.vdf')), '"path"\s+"([^"]+)"')) { $libs.Add($m.Groups[1].Value.Replace('\\', '\')) } } catch {}
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in $libs) {
        if (-not (Test-Path -LiteralPath $l)) { return $null }
        foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $l 'steamapps') -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) { [void]$ids.Add(($f.BaseName -replace '^appmanifest_', '')) }
    }
    return @{ Ids = $ids }
}
function Test-LocalPathCheckable([string]$p) {
    # Проверять можно только полный путь на подключённом локальном диске, не в папке Windows.
    if ($p -notmatch '^[a-zA-Z]:\\') { return $false }
    if (-not (Test-Path -LiteralPath $p.Substring(0, 3))) { return $false }
    if ($env:windir -and $p.StartsWith($env:windir, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    return $true
}
function Test-ProgramPathMissing([string]$p) {
    if (Test-Path -LiteralPath $p) { return $false }
    # 32/64-битная подмена Program Files: проверяем оба варианта.
    $alt = $null
    if ($p -match '(?i)\\Program Files \(x86\)\\') { $alt = $p -replace '(?i)\\Program Files \(x86\)\\', '\Program Files\' }
    elseif ($p -match '(?i)\\Program Files\\') { $alt = $p -replace '(?i)\\Program Files\\', '\Program Files (x86)\' }
    if ($alt -and (Test-Path -LiteralPath $alt)) { return $false }
    return $true
}
function Get-DeadShortcutReason([string]$path, $steam, $shell) {
    $ext = [IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -eq '.lnk') {
        $t = ''
        try { $t = [string]$shell.CreateShortcut($path).TargetPath } catch { return $null }
        if ([string]::IsNullOrWhiteSpace($t)) { return $null }
        try { $t = [Environment]::ExpandEnvironmentVariables($t) } catch {}
        if (-not (Test-LocalPathCheckable $t)) { return $null }
        if (Test-ProgramPathMissing $t) { return ('нет файла ' + $t) }
        return $null
    }
    if ($ext -ne '.url') { return $null }
    $txt = ''
    try { $txt = [IO.File]::ReadAllText($path) } catch { return $null }
    $url = ''; $icon = ''
    if ($txt -match '(?im)^\s*URL\s*=\s*(.+?)\s*$') { $url = $Matches[1] }
    if ($txt -match '(?im)^\s*IconFile\s*=\s*(.+?)\s*$') { $icon = $Matches[1] }
    if (-not $url -or $url -notmatch '^([a-zA-Z][a-zA-Z0-9+.\-]*):') { return $null }
    $scheme = $Matches[1].ToLowerInvariant()
    if ($scheme -in @('http', 'https', 'ftp', 'mailto', 'file', 'ms-settings', 'shell')) { return $null }
    if ($scheme -eq 'steam' -and $url -match '(?i)^steam://(?:rungameid|run|launch)/(\d+)') {
        $id = $Matches[1]
        if ($null -ne $steam -and -not $steam.Ids.Contains($id)) { return ('игра Steam ' + $id + ' удалена') }
        if ($null -ne $steam) { return $null }
    }
    if (-not (Test-Path -LiteralPath ('Registry::HKEY_CLASSES_ROOT\' + $scheme))) { return ('программа для ссылок ' + $scheme + ':// не установлена') }
    if ($scheme -ne 'steam' -and $icon) {
        try { $icon = [Environment]::ExpandEnvironmentVariables($icon) } catch {}
        if ((Test-LocalPathCheckable $icon) -and (Test-ProgramPathMissing $icon)) { return ('папки программы больше нет (' + (Split-Path $icon) + ')') }
    }
    return $null
}
function Get-ShortcutFolders {
    $r = @(
        @{ P = [Environment]::GetFolderPath('Desktop'); Deep = $false; Adm = $false },
        @{ P = [Environment]::GetFolderPath('Programs'); Deep = $true; Adm = $false },
        @{ P = [Environment]::GetFolderPath('CommonDesktopDirectory'); Deep = $false; Adm = $true },
        @{ P = [Environment]::GetFolderPath('CommonPrograms'); Deep = $true; Adm = $true }
    )
    return @($r | Where-Object { $_.P -and (Test-Path -LiteralPath $_.P) })
}
function Remove-DeadShortcuts([string]$bakDir, $undo, [object[]]$folders = $null) {
    $res = @{ Found = 0; Removed = 0 }
    if ($null -eq $folders) { $folders = @(Get-ShortcutFolders) }
    $steam = Get-SteamInstalledApps
    $shell = New-Object -ComObject WScript.Shell
    $n = 0; $skipAdm = $false
    foreach ($fd in $folders) {
        if ($fd.Adm -and -not $IsAdmin) { $skipAdm = $true; continue }
        $files = if ($fd.Deep) { @(Get-ChildItem -LiteralPath $fd.P -Recurse -File -Force -ErrorAction SilentlyContinue) } else { @(Get-ChildItem -LiteralPath $fd.P -File -Force -ErrorAction SilentlyContinue) }
        foreach ($f in $files) {
            if ($f.Extension -notin @('.lnk', '.url')) { continue }
            $why = Get-DeadShortcutReason $f.FullName $steam $shell
            if (-not $why) { continue }
            $res.Found++; $n++
            Mark 'warn' ('Ярлык «' + $f.BaseName + '» ведёт в никуда: ' + $why)
            try {
                if (-not (Test-Path -LiteralPath $bakDir)) { New-Item -ItemType Directory -Path $bakDir -Force -ErrorAction Stop | Out-Null }
                $bak = Join-Path $bakDir ([string]$n + '_' + $f.Name)
                $dir = $f.DirectoryName
                Move-Item -LiteralPath $f.FullName -Destination $bak -Force -ErrorAction Stop
                $res.Removed++; Mark 'ok' ('  убран: ' + $f.FullName)
                $undo.Add("New-Item -ItemType Directory -Force -Path '" + $dir.Replace("'", "''") + "' | Out-Null; Move-Item -LiteralPath '" + $bak.Replace("'", "''") + "' -Destination '" + $f.FullName.Replace("'", "''") + "' -Force")
                # Пустая папка программы в «Пуске» тоже не нужна.
                if ($fd.Deep -and $dir -ne $fd.P -and -not @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count) { Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue }
            } catch { Mark 'bad' ('  не удалось убрать: ' + $_.Exception.Message) }
        }
    }
    if ($skipAdm) { Mark 'info' 'Ярлыки для всех пользователей не проверены: нужны права администратора.' }
    return $res
}
function Invoke-DeadShortcutClean {
    $global:Worst = 0
    Emit 'Ищем ярлыки удалённых программ на Рабочем столе и в меню «Пуск». Ярлыки на сайты не трогаем.'
    $bakDir = Join-Path $env:SUPERNOVA_ROOT ('Supernova\shortcut-backup\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $undo = New-Object System.Collections.Generic.List[string]
    $r = Remove-DeadShortcuts $bakDir $undo
    if ($r.Found -eq 0) { Verdict 'ok' 'Ярлыков удалённых программ не найдено.'; return }
    if ($undo.Count) { Undo (($undo -join "`n") + "`n'Ярлыки возвращены на место.'") }
    Verdict 'ok' ('Готово. Убрано ярлыков удалённых программ: ' + $r.Removed + ' из ' + $r.Found + '. Вернуть: кнопка «Отменить это действие» или папка ' + $bakDir + '.')
}

# ------------------------------------------------------------------------------------
#  Чистый реестр: удаляет ТОЛЬКО заведомо «мёртвые» записи (ссылки на несуществующие файлы),
#  которые реально мешают (ошибки при входе, ложные ярлыки). Перед удалением каждая затронутая
#  ветка экспортируется в .reg, и формируется Undo (reg import), поэтому всё обратимо. Записи с
#  неполным путём (голое имя程序.exe, msiexec, rundll32 без пути) НЕ трогаются — их нельзя проверить.
# ------------------------------------------------------------------------------------
function Get-RegExePath([string]$cmd) {
    if ([string]::IsNullOrWhiteSpace($cmd)) { return $null }
    $c = $cmd.Trim()
    if ($c.StartsWith('"')) { $e = $c.IndexOf('"', 1); if ($e -gt 1) { $p = $c.Substring(1, $e - 1) } else { return $null } }
    else { $sp = $c.IndexOf(' '); if ($sp -ge 0) { $p = $c.Substring(0, $sp) } else { $p = $c } }
    try { $p = [Environment]::ExpandEnvironmentVariables($p) } catch {}
    # Проверять можно только полный путь (C:\..., \\сервер\...). Голое имя файла не трогаем.
    if ($p -match '^[a-zA-Z]:\\' -or $p -match '^\\\\') { return $p }
    return $null
}
function Invoke-RegistryClean {
    $global:Worst = 0
    Emit 'Чистый реестр: ищем записи, которые ссылаются на несуществующие файлы. Перед удалением делаем резервную копию веток.'
    $bakDir = Join-Path $env:SUPERNOVA_ROOT ('Supernova\reg-backup\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    try { New-Item -ItemType Directory -Path $bakDir -Force -ErrorAction Stop | Out-Null } catch { Verdict 'warn' ('Не удалось создать папку резервной копии: ' + $_.Exception.Message + '. Для безопасности очистка отменена.'); return }
    $exported = @{}
    $undo = New-Object System.Collections.Generic.List[string]
    $found = 0; $removed = 0
    $backupKey = {
        param($regPath)
        if ($exported.ContainsKey($regPath)) { return $true }
        $file = Join-Path $bakDir (($regPath -replace '[\\:><|]', '_') + '.reg')
        try { & reg.exe export $regPath $file /y *>&1 | Out-Null } catch {}
        if (Test-Path -LiteralPath $file) { $exported[$regPath] = $file; $undo.Add('reg import "' + $file + '"'); return $true }
        return $false
    }

    # ---- 1. Автозапуск (Run/RunOnce) на несуществующие файлы ----
    $runKeys = @(
        @{ Ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';  Reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';  Adm = $false },
        @{ Ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'; Reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce'; Adm = $false },
        @{ Ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';  Reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run';  Adm = $true },
        @{ Ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce'; Reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\RunOnce'; Adm = $true },
        @{ Ps = 'HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Run'; Reg = 'HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Run'; Adm = $true }
    )
    foreach ($rk in $runKeys) {
        if ($rk.Adm -and -not $IsAdmin) { continue }
        if (-not (Test-Path -LiteralPath $rk.Ps)) { continue }
        try { $props = Get-ItemProperty -LiteralPath $rk.Ps -ErrorAction Stop } catch { continue }
        foreach ($pr in $props.PSObject.Properties) {
            if ($pr.Name -like 'PS*') { continue }
            $exe = Get-RegExePath ([string]$pr.Value)
            if ($null -eq $exe) { continue }
            if (Test-Path -LiteralPath $exe) { continue }
            $found++
            Mark 'warn' ('Автозапуск «' + $pr.Name + '» ссылается на несуществующий файл: ' + $exe)
            if (& $backupKey $rk.Reg) {
                try { Remove-ItemProperty -LiteralPath $rk.Ps -Name $pr.Name -Force -ErrorAction Stop; $removed++; Mark 'ok' ('  удалено: ' + $pr.Name) }
                catch { Mark 'bad' ('  не удалось удалить: ' + $_.Exception.Message) }
            }
        }
    }

    # ---- 2. App Paths на несуществующие программы ----
    $apKeys = @(
        @{ Ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths'; Reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\App Paths'; Adm = $true },
        @{ Ps = 'HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\App Paths'; Reg = 'HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\App Paths'; Adm = $true },
        @{ Ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths'; Reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\App Paths'; Adm = $false }
    )
    foreach ($ak in $apKeys) {
        if ($ak.Adm -and -not $IsAdmin) { continue }
        if (-not (Test-Path -LiteralPath $ak.Ps)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $ak.Ps -ErrorAction SilentlyContinue)) {
            $def = $null
            try { $def = (Get-ItemProperty -LiteralPath $sub.PSPath -Name '(default)' -ErrorAction Stop).'(default)' } catch {}
            $exe = Get-RegExePath ([string]$def)
            if ($null -eq $exe) { continue }
            if (Test-Path -LiteralPath $exe) { continue }
            $found++
            Mark 'warn' ('Запись программы «' + $sub.PSChildName + '» ссылается на несуществующий файл: ' + $exe)
            if (& $backupKey $ak.Reg) {
                try { Remove-Item -LiteralPath $sub.PSPath -Recurse -Force -ErrorAction Stop; $removed++; Mark 'ok' ('  удалено: ' + $sub.PSChildName) }
                catch { Mark 'bad' ('  не удалось удалить: ' + $_.Exception.Message) }
            }
        }
    }

    # ---- 3. Битые записи деинсталляторов (программа удалена, запись осталась) ----
    $unKeys = @(
        @{ Ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall'; Reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall'; Adm = $true },
        @{ Ps = 'HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; Reg = 'HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; Adm = $true },
        @{ Ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'; Reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall'; Adm = $false }
    )
    foreach ($uk in $unKeys) {
        if ($uk.Adm -and -not $IsAdmin) { continue }
        if (-not (Test-Path -LiteralPath $uk.Ps)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $uk.Ps -ErrorAction SilentlyContinue)) {
            $pp = $null
            try { $pp = Get-ItemProperty -LiteralPath $sub.PSPath -ErrorAction Stop } catch { continue }
            $name = [string]$pp.DisplayName
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            # MSI-программы (msiexec) пропускаем: у них путь не полный, проверить нельзя.
            if ($pp.WindowsInstaller -eq 1) { continue }
            $us = Get-RegExePath ([string]$pp.UninstallString)
            if ($null -eq $us) { continue }
            if (Test-Path -LiteralPath $us) { continue }
            # Удаляем только если и папки установки тоже нет (программа действительно исчезла).
            $il = [string]$pp.InstallLocation
            if (-not [string]::IsNullOrWhiteSpace($il) -and (Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($il)))) { continue }
            $found++
            Mark 'warn' ('Запись удалённой программы «' + $name + '»: деинсталлятор не найден (' + $us + ')')
            if (& $backupKey $uk.Reg) {
                try { Remove-Item -LiteralPath $sub.PSPath -Recurse -Force -ErrorAction Stop; $removed++; Mark 'ok' ('  удалено: ' + $name) }
                catch { Mark 'bad' ('  не удалось удалить: ' + $_.Exception.Message) }
            }
        }
    }

    # ---- 4. SharedDLLs: ссылки на несуществующие библиотеки ----
    $sdKeys = @(
        @{ Ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\SharedDLLs'; Reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\SharedDLLs'; Adm = $true },
        @{ Ps = 'HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\SharedDLLs'; Reg = 'HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\SharedDLLs'; Adm = $true }
    )
    foreach ($sk in $sdKeys) {
        if ($sk.Adm -and -not $IsAdmin) { continue }
        if (-not (Test-Path -LiteralPath $sk.Ps)) { continue }
        try { $props = Get-ItemProperty -LiteralPath $sk.Ps -ErrorAction Stop } catch { continue }
        $dead = 0
        foreach ($pr in $props.PSObject.Properties) {
            if ($pr.Name -like 'PS*') { continue }
            $f = $pr.Name
            try { $f = [Environment]::ExpandEnvironmentVariables($f) } catch {}
            if ($f -notmatch '^[a-zA-Z]:\\' -and $f -notmatch '^\\\\') { continue }
            if (Test-Path -LiteralPath $f) { continue }
            $found++; $dead++
            if (& $backupKey $sk.Reg) {
                try { Remove-ItemProperty -LiteralPath $sk.Ps -Name $pr.Name -Force -ErrorAction Stop; $removed++ }
                catch { Mark 'bad' ('  SharedDLLs: не удалось удалить ' + $pr.Name + ': ' + $_.Exception.Message) }
            }
        }
        if ($dead -gt 0) { Mark 'ok' ('SharedDLLs: убрано ссылок на несуществующие библиотеки: ' + $dead) }
    }

    # ---- 5. Ярлыки удалённых программ (Рабочий стол, меню «Пуск») ----
    try { $sr = Remove-DeadShortcuts (Join-Path $bakDir 'ярлыки') $undo; $found += $sr.Found; $removed += $sr.Removed } catch { Mark 'bad' ('Ярлыки: ' + $_.Exception.Message) }

    if ($found -eq 0) {
        try { Remove-Item -LiteralPath $bakDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
        Verdict 'ok' 'Реестр чист: «мёртвых» записей и ярлыков удалённых программ не найдено.'
        return
    }
    if (-not $IsAdmin) { Mark 'info' 'Часть веток (HKLM) не проверена: запустите программу от имени администратора, чтобы почистить и их.' }
    if ($removed -gt 0 -and $undo.Count -gt 0) {
        Undo (($undo -join "`n") + "`n'Записи реестра и ярлыки восстановлены из резервной копии.'")
    }
    Mark 'info' ('Резервная копия веток реестра: ' + $bakDir)
    Verdict 'ok' ('Готово. Найдено «мёртвых» записей: ' + $found + ', удалено: ' + $removed + '. Всё можно вернуть кнопкой «Отменить это действие» или из резервной копии (' + $bakDir + ').')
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
    Set-RawConsole
    & $mp -Scan -ScanType 1 2>&1 | ForEach-Object { $t = (ConvertFrom-NativeBytes ([string]$_)).Trim(); if ($t) { Emit ('  ' + $t) } }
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
    $css = 'body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;margin:0;padding:24px}.c{background:#111513;border:1px solid #1E2622;border-radius:12px;padding:18px 22px;max-width:960px;margin:0 auto 16px}h1{margin:0 0 4px;font-size:22px;color:#3DDC84}h2{font-size:16px;margin:0 0 10px}.s{color:#8C9A93;font-size:13px}table{border-collapse:collapse;width:100%;table-layout:fixed}td{overflow-wrap:anywhere;word-break:break-word;padding:6px 8px;border-bottom:1px solid #1A211D;vertical-align:top;font-size:13px}td.k{color:#8C9A93;width:230px}.ok{color:#3DDC84}.warn{color:#F5A524}.bad{color:#F87171}.info{color:#8C9A93}.score{font-size:40px;font-weight:700}@media print{body{background:#fff;color:#000}.c{border-color:#ccc;background:#fff}td.k,.s{color:#555}}'
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Отчёт Supernova</title><style>' + $css + '</style></head><body>')
    [void]$sb.Append('<div class="c"><h1>Отчёт Supernova ' + (ConvertTo-HtmlText $version) + '</h1><div class="s">Создан ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Этот файл можно отправить мастеру. Чтобы сохранить как PDF: Ctrl+P, принтер «Сохранить как PDF».</div></div>')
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
    $path = Join-Path $desk ('Supernova_report_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.html')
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
            Verdict 'warn' ('Вышла новая версия Supernova ' + $nv + '.')
        } else { Verdict 'ok' ('У вас последняя версия Supernova (' + $current + ').') }
    } catch { Verdict 'warn' ('Не удалось проверить обновления: ' + $_.Exception.Message) }
}

# =====================================================================================
#  Supernova: драйверы, печать и сетевой режим (главный ПК обслуживает другие по IP)
# =====================================================================================
function Invoke-DriverUpdate {
    $global:Worst = 0
    $bad0 = @()
    try { $bad0 = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.Status -and $_.Status -ne 'OK' -and $_.Status -ne 'Unknown' }) } catch {}
    Emit ('Устройств с проблемами до установки: ' + $bad0.Count)
    Emit 'Поиск драйверов в Центре обновления Windows (из интернета)...'
    try {
        $ses = New-Object -ComObject Microsoft.Update.Session
        $ses.ClientApplicationID = 'Supernova'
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
    $dir = $share + '\ProgramData\Supernova'
    try {
        [void](New-Item -ItemType Directory -Force -Path ($dir + '\reports') -ErrorAction Stop)
        Get-ChildItem -LiteralPath ($dir + '\reports') -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $src -Destination ($dir + '\WinHelper.ps1') -Force -ErrorAction Stop
        if ($exe -and (Test-Path -LiteralPath $exe)) { Copy-Item -LiteralPath $exe -Destination ($dir + '\Supernova.exe') -Force -ErrorAction SilentlyContinue }
        [System.IO.File]::WriteAllText($dir + '\extra.json', [string]$extra, (New-Object System.Text.UTF8Encoding $false))
        $ap = ''; try { $ap = [string]($extra | ConvertFrom-Json).apps } catch {}
        [System.IO.File]::WriteAllText($dir + '\apps.txt', $ap)
        if ($cer -and (Test-Path -LiteralPath $cer)) { Copy-Item -LiteralPath $cer -Destination ($dir + '\syswell.cer') -Force -ErrorAction SilentlyContinue }
        $rep = ''; try { $rep = [string]($extra | ConvertFrom-Json).rep } catch {}
        if ($rep) {
            # Куда кнопка «Сообщить о проблеме» на этом ПК отправляет сообщения: IP главного ПК из той же подсети.
            $rp = ([string]$rep).Split('|'); $mips = @($rp[2] -split ',' | Where-Object { $_ })
            $pre = ($ip -split '\.')[0..2] -join '.'; $mip = @($mips | Where-Object { $_.StartsWith($pre + '.') }) + $mips | Select-Object -First 1
            if ($mip) { [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Supernova')); [System.IO.File]::WriteAllText($share + '\ProgramData\Supernova\master.json', ([ordered]@{ url = ('http://' + $mip + ':' + $rp[0] + '/report/'); key = $rp[1] } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false)) }
        }
        if (Test-Path -LiteralPath ($dir + '\cache')) { Remove-Item -LiteralPath ($dir + '\cache') -Recurse -Force -ErrorAction SilentlyContinue }
        if ($cache -and (Test-Path -LiteralPath $cache)) {
            [void](New-Item -ItemType Directory -Force -Path ($dir + '\cache'))
            foreach ($cid in @($ap -split '[\s,;]+' | Where-Object { $_ -match '^[\w\.\-\+]+$' })) { $cs = Join-Path $cache $cid; if (Test-Path -LiteralPath $cs) { Copy-Item -LiteralPath $cs -Destination ($dir + '\cache') -Recurse -Force -ErrorAction SilentlyContinue } }
        }
    } catch { return ('ERR|Не удалось скопировать Supernova: ' + $_.Exception.Message) }
    $tr = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\Supernova\WinHelper.ps1 -RemoteJob -Opts ' + $opts
    $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
    $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Supernova remote', '/tr', $tr, '/rl', 'highest', '/f')
    $o = & schtasks.exe @ca 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|Не удалось создать задание: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $ra = @('/run', '/s', $ip, '/tn', 'Supernova remote'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
    $o = & schtasks.exe @ra 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|Не удалось запустить задание: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    return 'OK'
}
$global:NetPollSb = {
    param($ip)
    $p = '\\' + $ip + '\C$\ProgramData\Supernova\reports\status.json'
    try { if (Test-Path -LiteralPath $p) { return [System.IO.File]::ReadAllText($p) } } catch {}
    return ''
}
$global:NetFetchSb = {
    param($ip, $user, $pass, $dest)
    $src = '\\' + $ip + '\C$\ProgramData\Supernova\reports'
    try { [void](New-Item -ItemType Directory -Force -Path $dest); Copy-Item -Path ($src + '\*') -Destination $dest -Force -Recurse -ErrorAction Stop } catch { return ('ERR|' + $_.Exception.Message) }
    # 2.2: ключи BitLocker остаются только на главном ПК.
    Remove-Item -LiteralPath ($src + '\bitlocker.json') -Force -ErrorAction SilentlyContinue
    # Сообщения о проблемах, которые не дошли до главного ПК сразу (он был выключен): забираем и удаляем на месте.
    $ib = '\\' + $ip + '\C$\ProgramData\Supernova\inbox'
    try { if (Test-Path -LiteralPath $ib) { [void](New-Item -ItemType Directory -Force -Path ($dest + '\inbox')); Move-Item -Path ($ib + '\*.json') -Destination ($dest + '\inbox') -Force -ErrorAction SilentlyContinue } } catch {}
    $da = @('/delete', '/s', $ip, '/tn', 'Supernova remote', '/f'); if ($user) { $da += @('/u', $user, '/p', $pass) }
    [void](& schtasks.exe @da 2>&1)
    $da[4] = 'Supernova view'; [void](& schtasks.exe @da 2>&1)
    [void](& net.exe use ('\\' + $ip + '\C$') /delete /y 2>&1)
    return 'OK'
}
# Установка (обновление) самого Supernova на ПК: C:\Program Files\Supernova + ярлык в меню «Пуск» для всех пользователей.
$global:NetInstallSb = {
    param($ip, $user, $pass, $src, $exe, $ver, $cer, $rep)
    $share = '\\' + $ip + '\C$'
    if ($user) { $o = & net.exe use $share $pass ('/user:' + $user) 2>&1 } else { $o = & net.exe use $share 2>&1 }
    if (-not (Test-Path -LiteralPath ($share + '\Windows'))) { return ('ERR|Нет доступа к ПК: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    try {
        $pf = $share + '\Program Files\Supernova'
        [void](New-Item -ItemType Directory -Force -Path $pf -ErrorAction Stop)
        $old = ''; if (Test-Path -LiteralPath ($pf + '\version.txt')) { $old = ([System.IO.File]::ReadAllText($pf + '\version.txt')).Trim() }
        Copy-Item -LiteralPath $exe -Destination ($pf + '\Supernova.exe') -Force -ErrorAction Stop
        Copy-Item -LiteralPath $src -Destination ($pf + '\WinHelper.ps1') -Force -ErrorAction SilentlyContinue
        [System.IO.File]::WriteAllText($pf + '\version.txt', $ver)
        $sm = $share + '\ProgramData\Microsoft\Windows\Start Menu\Programs'
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut($sm + '\Supernova.lnk')
        $lnk.TargetPath = 'C:\Program Files\Supernova\Supernova.exe'; $lnk.WorkingDirectory = 'C:\Program Files\Supernova'; $lnk.IconLocation = 'C:\Program Files\Supernova\Supernova.exe,0'; $lnk.Description = 'Supernova'
        $lnk.Save()
        $pd = $share + '\Users\Public\Desktop'
        if (Test-Path -LiteralPath ($pd + '\Supernova.lnk')) { Copy-Item -LiteralPath ($sm + '\Supernova.lnk') -Destination ($pd + '\Supernova.lnk') -Force -ErrorAction SilentlyContinue }
        [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Supernova'))
        if ($rep) {
            # Куда кнопка «Сообщить о проблеме» на этом ПК отправляет сообщения: IP главного ПК из той же подсети.
            $rp = ([string]$rep).Split('|'); $mips = @($rp[2] -split ',' | Where-Object { $_ })
            $pre = ($ip -split '\.')[0..2] -join '.'; $mip = @($mips | Where-Object { $_.StartsWith($pre + '.') }) + $mips | Select-Object -First 1
            if ($mip) { [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Supernova')); [System.IO.File]::WriteAllText($share + '\ProgramData\Supernova\master.json', ([ordered]@{ url = ('http://' + $mip + ':' + $rp[0] + '/report/'); key = $rp[1] } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false)) }
        }
        # Настройка от имени SYSTEM: значок Supernova у часов для всех пользователей (там кнопка «Сообщить о проблеме»)
        # и сертификат подписи школы в «Доверенные корневые» и «Доверенные издатели».
        $cmd = 'reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" /v "Supernova tray" /t REG_SZ /d "\"C:\Program Files\Supernova\Supernova.exe\" --tray" /f' + "`r`n"
        if ($cer -and (Test-Path -LiteralPath $cer)) {
            Copy-Item -LiteralPath $cer -Destination ($share + '\ProgramData\Supernova\syswell.cer') -Force
            $cmd += "certutil -addstore -f Root C:\ProgramData\Supernova\syswell.cer`r`ncertutil -addstore -f TrustedPublisher C:\ProgramData\Supernova\syswell.cer`r`n"
        }
        [System.IO.File]::WriteAllText($share + '\ProgramData\Supernova\setup.cmd', $cmd)
        $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
        $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Supernova setup', '/tr', 'C:\ProgramData\Supernova\setup.cmd', '/rl', 'highest', '/f')
        [void](& schtasks.exe @ca 2>&1)
        $ra = @('/run', '/s', $ip, '/tn', 'Supernova setup'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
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
            $bls = Import-BitLockerReport $x.Dest; if ($bls) { $row['BitLocker'] = $bls }
            $inv += , @($x, $row)
            foreach ($a in @($j.apps)) { [void]$prog.AppendLine((& $q $x.Group) + ';' + (& $q $x.Name) + ';' + $x.Ip + ';' + (& $q $a.N) + ';' + (& $q $a.V) + ';' + (& $q $a.P)) }
        } catch {}
    }
    foreach ($k in 'MAC', 'Диски (SMART)', 'Windows', 'Office', 'Батарея', 'Программ установлено', 'BitLocker') { $keys.Add($k) }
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
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Supernova: сводка по сети</title><style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;padding:24px}table{border-collapse:collapse;width:100%;max-width:1200px;margin-bottom:22px}td,th{padding:7px 10px;border-bottom:1px solid #1E2622;text-align:left}th{color:#8C9A93}a{color:#3DDC84}.b{color:#F87171}.w{color:#F5A524}.g{color:#3DDC84}h2{margin-top:26px}.box{border:1px solid #F87171;border-radius:10px;padding:10px 16px;max-width:1170px}</style></head><body>')
    $ok = @($results | Where-Object { $_.State -eq 'готово' }).Count
    [void]$sb.Append('<h1 style="color:#3DDC84">Supernova: сводка по сети</h1><p>' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Компьютеров: ' + $results.Count + ', обслужено: ' + $ok + '. Таблицы для Excel: <a href="Инвентаризация.csv">Инвентаризация.csv</a>, <a href="Программы на ПК.csv">Программы на ПК.csv</a>.</p>')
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
    [void]$sb.Append('<h1>Состояние компьютеров</h1><div class="s">Отчёт Supernova от ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + '. Проверено и обслужено автоматически.</div>')
    [void]$sb.Append('<div class="row">' + (& $kpi $all.Count 'компьютеров в сети' '') + (& $kpi $done.Count 'обслужено сейчас' 'g') + (& $kpi $avg ('средняя оценка из 100<br>' + $trend) $avgCls) + (& $kpi $attn.Count 'требуют внимания (оценка ниже 60)' $(if ($attn.Count) { 'b' } else { 'g' })) + '</div>')
    [void]$sb.Append('<div class="row">' + (& $kpi $disks.Count 'дисков под угрозой поломки' $(if ($disks.Count) { 'b' } else { 'g' })) + (& $kpi $nolic.Count 'Windows без активации' $(if ($nolic.Count) { 'w' } else { 'g' })) + (& $kpi $bats.Count 'батарей ноутбуков под замену' $(if ($bats.Count) { 'w' } else { 'g' })) + (& $kpi $fail.Count 'не удалось обслужить' $(if ($fail.Count) { 'w' } else { 'g' })) + '</div>')
    # Что нужно сделать (решения для руководства)
    $todo = @()
    if ($disks.Count) { $todo += ('Заменить диски на ' + $disks.Count + ' ПК, пока они не вышли из строя: ' + (($disks | Select-Object -First 8 | ForEach-Object { $h::HtmlEncode($_.Name) }) -join ', ') + $(if ($disks.Count -gt 8) { ' и другие' } else { '' }) + '.') }
    if ($bats.Count) { $todo += ('Купить батареи для ' + $bats.Count + ' ноутбуков (держат меньше половины заряда).') }
    if ($nolic.Count) { $todo += ('Активировать Windows на ' + $nolic.Count + ' ПК.') }
    if ($attn.Count) { $todo += ('Осмотреть ' + $attn.Count + ' ПК с низкой оценкой: возможно, нужен ремонт или замена.') }
    if ($fail.Count) { $todo += ('Проверить ' + $fail.Count + ' ПК, до которых Supernova не достучалась (выключены или не подготовлены).') }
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
        $st[$ip] = @{ Ip = $ip; Group = $grp; Phase = 'wait'; Name = ''; Job = $null; NextPoll = [datetime]::MinValue; Start = $null; Score = ''; Pct = 0; Eta = 0; Disk = ''; Dest = ''; Probs = @() }
        $pending.Enqueue($ip)
        Emit-Data ('NET|' + $ip + '|В очереди||||||' + $grp)
    }
    $results = @()
    $durs = New-Object System.Collections.Generic.List[double]
    $lastProg = [datetime]::MinValue
    while ($true) {
        if ($Cancel.Stop) { Emit 'Остановлено. Уже запущенные ПК закончат обслуживание сами, отчёты останутся у них в C:\ProgramData\Supernova\reports.'; break }
        $active = @($st.Values | Where-Object { $_.Phase -in 'deploy', 'run', 'fetch' }).Count
        while ($active -lt $maxPar -and $pending.Count -gt 0) {
            $ip = $pending.Dequeue(); $s = $st[$ip]
            $prn = ''; if ($prnMap.ContainsKey($s.Group)) { $prn = $prnMap[$s.Group] } elseif ($prnMap.ContainsKey('*')) { $prn = $prnMap['*'] }
            $extra = ([ordered]@{ apps = $apps; students = [string]$cfg.students; printer = $prn; group = $s.Group; rep = [string]$cfg.rep } | ConvertTo-Json -Compress)
            $s.Phase = 'deploy'; $s.Job = Start-PoolJob $pool $global:NetDeploySb @($ip, $user, $pass, $src, $exe, $opts, $extra, [string]$cfg.cer, $cacheDir)
            Emit-Data ('NET|' + $ip + '|Подключение и установка Supernova||'); $active++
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
                                    if ($js.probs) { $s.Probs = @($js.probs | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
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
                        $results += @{ Ip = $ip; Group = $s.Group; Name = $s.Name; State = 'готово'; Score = $s.Score; Rep = $rep; Disk = $s.Disk; Dest = $s.Dest; Probs = $s.Probs }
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
    $tg = 'Supernova: обслуживание сети завершено.' + "`n" + 'Обслужено ' + $ok + ' из ' + $results.Count + ' ПК за ' + $mins + ' мин.'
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
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { Verdict 'warn' 'Чтобы разнести Supernova по компьютерам, запустите программу через Supernova.exe (сейчас она запущена из файла .ps1).'; return }
    $global:SwVersion = [string]$cfg.ver
    $targets = @(Get-NetTargets $cfg)
    $me = @(Get-MyIps)
    $pool = [runspacefactory]::CreateRunspacePool(1, 24); $pool.Open()
    $jobs = @{}
    $okN = 0; $all = 0
    $queue = New-Object System.Collections.Queue
    foreach ($t in $targets) { $ip = ($t -split '\|')[0]; if ($me -contains $ip) { continue }; $queue.Enqueue($ip); $all++; Emit-Data ('NET|' + $ip + '|В очереди на установку Supernova||') }
    while ($queue.Count -gt 0 -or $jobs.Count -gt 0) {
        if ($Cancel.Stop) { break }
        while ($jobs.Count -lt 20 -and $queue.Count -gt 0) { $ip = $queue.Dequeue(); $jobs[$ip] = Start-PoolJob $pool $global:NetInstallSb @($ip, [string]$cfg.user, [string]$cfg.pass, [string]$cfg.src, $exe, $global:SwVersion, [string]$cfg.cer, [string]$cfg.rep); Emit-Data ('NET|' + $ip + '|Копирую Supernova||') }
        foreach ($ip in @($jobs.Keys)) {
            if ($jobs[$ip].H.IsCompleted) {
                $r = Get-PoolResult $jobs[$ip]; $jobs.Remove($ip)
                if ($r -like 'OK*') { $okN++; Emit-Data ('NET|' + $ip + '|Supernova ' + ($r -replace '^OK\|', '') + '||||100%|') } else { Emit-Data ('NET|' + $ip + '|' + ($r -replace '^ERR\|', 'Ошибка: ') + '||') }
            }
        }
        Emit-Data ('PROG|' + ($all - $queue.Count - $jobs.Count) + '|' + $all + '|' + $jobs.Count + '|1|')
        Start-Sleep -Milliseconds 700
    }
    try { $pool.Close(); $pool.Dispose() } catch {}
    if ($okN -eq $all -and $all -gt 0) { Verdict 'ok' ('Supernova ' + $global:SwVersion + ' установлен на ' + $okN + ' ПК: C:\Program Files\Supernova, ярлык в меню «Пуск».') }
    else { Verdict 'warn' ('Supernova установлена на ' + $okN + ' из ' + $all + ' ПК. Причины ошибок видны в таблице.') }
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
    $root = Join-Path $env:SUPERNOVA_ROOT 'Supernova\cache'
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
# На обслуживаемом ПК: установка из кэша, который главный ПК положил в C:\ProgramData\Supernova\cache\<id>.
function Install-FromCache([string]$id) {
    $d = Join-Path $env:ProgramData ('Supernova\cache\' + $id)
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
    $f = Join-Path $env:ProgramData 'Supernova\apps.txt'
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
    Remove-Item -LiteralPath (Join-Path $env:ProgramData 'Supernova\cache') -Recurse -Force -ErrorAction SilentlyContinue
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

# --- Отмена всех изменений Supernova за сегодня (откат к первой точке восстановления Supernova за день) ---
function Invoke-UndoToday {
    # 2.2: сначала то, что точка восстановления не вернёт (профили браузеров, приложения Магазина).
    $nj = 0; try { $nj = @(Get-UndoJournal).Count } catch {}
    if ($nj) { Emit ('Отменяю изменения Supernova за сегодня, которые не вернёт точка восстановления (' + $nj + ')...'); [void](Invoke-UndoJournal) }
    $pts = @()
    try { $pts = @(Get-ComputerRestorePoint -ErrorAction Stop) } catch { if ($nj) { Verdict 'warn' ('Отменено изменений Supernova за сегодня: ' + $nj + '. Точки восстановления недоступны: ' + $_.Exception.Message); return }; Verdict 'bad' ('Точки восстановления недоступны: ' + $_.Exception.Message); return }
    $today = (Get-Date).Date
    $mine = @()
    foreach ($p in $pts) {
        $t = $null; try { $t = [Management.ManagementDateTimeConverter]::ToDateTime($p.CreationTime) } catch {}
        if ($t -and $t.Date -eq $today -and ([string]$p.Description -like 'Supernova*' -or [string]$p.Description -like 'Syswell*' -or [string]$p.Description -like 'WinHelper*')) { $mine += @{ P = $p; T = $t } }
    }
    if ($mine.Count -eq 0 -and $nj) { Verdict 'ok' ('Отменено изменений Supernova за сегодня: ' + $nj + '. Точки восстановления за сегодня нет, перезагрузка не нужна.'); return }
    if ($mine.Count -eq 0) { Verdict 'info' 'Сегодня Supernova ничего не менял в системе (нет точки восстановления Supernova за сегодня). Отменять нечего.'; return }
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
        [void](New-Item -ItemType Directory -Force -Path ($share + '\ProgramData\Supernova') -ErrorAction Stop)
        [System.IO.File]::WriteAllText($share + '\ProgramData\Supernova\cmd.cmd', ('@chcp 65001 >nul' + "`r`n" + $cmdText + "`r`n"), (New-Object System.Text.UTF8Encoding $false))
    } catch { return ('ERR|' + $_.Exception.Message) }
    $ca = @('/create', '/s', $ip); if ($user) { $ca += @('/u', $user, '/p', $pass) }
    $ca += @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Supernova cmd', '/tr', 'C:\ProgramData\Supernova\cmd.cmd', '/rl', 'highest', '/f')
    $o = & schtasks.exe @ca 2>&1
    if ($LASTEXITCODE -ne 0) { return ('ERR|' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $ra = @('/run', '/s', $ip, '/tn', 'Supernova cmd'); if ($user) { $ra += @('/u', $user, '/p', $pass) }
    $o = & schtasks.exe @ra 2>&1
    $rc = $LASTEXITCODE
    Start-Sleep -Seconds 3
    $da = @('/delete', '/s', $ip, '/tn', 'Supernova cmd', '/f'); if ($user) { $da += @('/u', $user, '/p', $pass) }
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
        'reboot' { $cmd = 'shutdown /r /t 60 /c "Supernova: компьютер перезагрузится через 1 минуту. Сохраните работу."'; $what = 'Перезагрузка через 1 мин' }
        'off'    { $cmd = 'shutdown /s /t 60 /c "Supernova: компьютер выключится через 1 минуту. Сохраните работу."'; $what = 'Выключение через 1 мин' }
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
        $e = [ordered]@{ d = (Get-Date).ToString('yyyy-MM-dd HH:mm'); s = [string]$x.Score; ip = $x.Ip; g = $x.Group; disk = [string]$x.Disk }
        # p - названия проблем, найденных на ПК (для «Парк ПК»: что ломается чаще всего).
        if ($x.Probs) { $e['p'] = @($x.Probs) }
        $list += $e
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
    try { $f = Join-Path $env:ProgramData 'Supernova\extra.json'; if (Test-Path -LiteralPath $f) { return ([System.IO.File]::ReadAllText($f) | ConvertFrom-Json) } } catch {}
    return $null
}
function Invoke-StudentClean {
    $global:Worst = 0
    $x = Get-SwExtra
    $pats = @(); if ($x -and $x.students) { $pats = @(([string]$x.students) -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    if ($pats.Count -eq 0) { Mark 'info' 'Ученические учётные записи не указаны: очистка пропущена.'; Finish-Diag 'Очистка пропущена.' '' ''; return }
    $arch = Join-Path $env:ProgramData ('Supernova\cleaned\' + (Get-Date -Format 'yyyy-MM-dd_HH-mm'))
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
    try { Get-ChildItem -LiteralPath (Join-Path $env:ProgramData 'Supernova\cleaned') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -lt (Get-Date).AddDays(-14) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue } catch {}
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
        # Cloudflare отвечает 403 на запрос без «браузерного» заголовка, поэтому есть User-Agent и запасные серверы.
        $urls = @('https://speed.cloudflare.com/__down?bytes=100000000', 'https://proof.ovh.net/files/100Mb.dat', 'http://speedtest.tele2.net/100MB.zip')
        $lastErr = ''
        foreach ($u in $urls) {
            $resp = $null; $st = $null
            try {
                $req = [System.Net.HttpWebRequest]::Create($u); $req.Timeout = 15000; $req.ReadWriteTimeout = 15000
                $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Supernova'
                $resp = $req.GetResponse(); $st = $resp.GetResponseStream()
                $buf = New-Object byte[] 65536; $tot = 0; $lastPct = -1; $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while ($sw.Elapsed.TotalSeconds -lt 10) {
                    $n = $st.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; $tot += $n
                    $pct = [int][math]::Min(100, $sw.Elapsed.TotalSeconds * 10)
                    if ($pct -ge $lastPct + 10) { $lastPct = $pct; Emit ('Скорость: ' + $pct + '%') }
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
    $root = Join-Path $dest ('Supernova_копия_' + $env:COMPUTERNAME + '_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm'))
    [void](New-Item -ItemType Directory -Force -Path $root)
    $sets = @(
        @('Рабочий стол', [Environment]::GetFolderPath('Desktop')), @('Документы', [Environment]::GetFolderPath('MyDocuments')),
        @('Изображения', [Environment]::GetFolderPath('MyPictures')), @('Видео', [Environment]::GetFolderPath('MyVideos')),
        @('Музыка', [Environment]::GetFolderPath('MyMusic')), @('Загрузки', (Join-Path $env:USERPROFILE 'Downloads')))
    $tot = 0
    foreach ($s in $sets) {
        if ($Cancel.Stop) { break }
        if (-not $s[1] -or -not (Test-Path -LiteralPath $s[1])) { continue }
        Emit ('Копирую: ' + $s[0] + '...')
        Run-Exe 'robocopy.exe' @($s[1], (Join-Path $root $s[0]), '/E', '/R:1', '/W:1', '/XJ', '/NP', '/NFL', '/NDL', '/MT:8') 'oem'
        $c = $LASTEXITCODE
        if ($c -lt 8) { Mark 'ok' ('Скопировано: ' + $s[0]) } else { Mark 'warn' ('Скопировано не всё: ' + $s[0] + ' (часть файлов занята или нет места)') }
    }
    try { $tot = (Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } catch {}
    Emit-Data ('BACKUP|' + $root)
    Finish-Diag ('Копия готова: ' + (Format-Size $tot) + ' в папке ' + $root) ('Копия сделана, но не все файлы скопированы. Папка: ' + $root) 'Копия не удалась.'
}

# --- Проверка новой версии по version.json (ставит её Supernova.exe при запуске, см. exe/SupernovaUpdate.cs) ---
function Invoke-SelfUpdate([string]$url, [string]$current, [string]$exePath) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $j = Invoke-RestMethod -Uri $url -TimeoutSec 20 -UseBasicParsing
        if ($j -is [string]) { $j = $j.TrimStart([char]0xFEFF) | ConvertFrom-Json }
    } catch { Emit ('Проверка обновлений: ' + $_.Exception.Message); return }
    $nv = [string]$j.version
    $cmp = { param($v) $n = @(([string]$v -replace '[^\d\.]', '').Split('.') | Where-Object { $_ } | ForEach-Object { [int]$_ }); while ($n.Count -lt 4) { $n += 0 }; '{0:D5}{1:D5}{2:D5}{3:D5}' -f $n[0], $n[1], $n[2], $n[3] }
    if (-not $nv -or (& $cmp $nv) -le (& $cmp $current)) { Emit ('Установлена последняя версия Supernova (' + $current + ').'); return }
    Emit ('Доступна новая версия Supernova ' + $nv + '.')
    # Скачивает и ставит обновление сам Supernova.exe при запуске, после проверки подписи version.json
    # (exe/SupernovaUpdate.cs). Здесь только сообщение, без скачивания неподписанного файла.
    Emit-Data ('UPDATE|' + $nv + '|' + [string]$j.url + '|' + ([string]$j.notes -replace '\|', '/'))
    Emit 'Новая версия установится сама при перезапуске Supernova.'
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
    Emit '--- Часовой пояс ---'
    $tzs = Get-KzTzState
    if ($tzs.Ok) { Emit ('[OK] Часовой пояс UTC+5, как во всём Казахстане: ' + $tzs.Name) }
    elseif ($tzs.Kz) { Emit ('[!] Часовой пояс ' + $tzs.Name + ' (UTC' + $(if ($tzs.Off.TotalHours -ge 0) { '+' }) + $tzs.Off.TotalHours + '). С 1 марта 2024 года в Казахстане UTC+5: из-за неверного пояса подпись выдаёт ошибку времени. «Починить ЭЦП» поставит UTC+5.'); $bad++ }
    else { Emit ('[i] Часовой пояс: ' + $tzs.Name) }
    Emit '--- Срок действия ЭЦП ---'
    $el = @(Get-WEdsList)
    if ($el.Count) {
        foreach ($e in $el) {
            $left = [int]($e.Until.Date - $now.Date).TotalDays; $nm = $(if ($e.Name) { $e.Name } else { 'ключ ЭЦП' })
            if ($left -lt 0) { Emit ('[!] ' + $nm + ': срок истёк ' + $e.Until.ToString('dd.MM.yyyy') + '. Перевыпустите ключ на pki.gov.kz или в ЦОН.'); $bad++ }
            elseif ($left -le 30) { Emit ('[!] ' + $nm + ': действует до ' + $e.Until.ToString('dd.MM.yyyy') + ', осталось ' + $left + ' дн. Перевыпустите заранее на pki.gov.kz.'); $bad++ }
            else { Emit ('[OK] ' + $nm + ': действует до ' + $e.Until.ToString('dd.MM.yyyy') + ' (' + $left + ' дн.).') }
        }
    } else { Emit '[i] Срок ключа неизвестен: файл ключа без пароля не прочитать. Укажите дату «действует до» в окне «ЭЦП», и Supernova предупредит за 30 дней.' }
    if ($bad -gt 0) {
        Emit ''
        Emit 'Если подпись нужна срочно, а NCALayer не работает: на egov.kz и в кабинете налогоплательщика выберите вход или подпись через QR-код и отсканируйте его в приложении eGov Mobile.'
    }
    if ($bad -eq 0) { Verdict 'ok' 'ЭЦП: всё в порядке. NCALayer работает, сертификаты НУЦ установлены, сайты открываются.' } else { Verdict 'warn' ('ЭЦП: найдено проблем: ' + $bad + '. Нажмите «Починить ЭЦП» - Supernova исправит всё, что можно исправить автоматически.') }
}
function Invoke-EdsFix {
    Emit '1. Сверяю часы с интернетом...'
    try {
        if (-not (Start-W32Time)) { [void](Start-W32Time -Repair) }
        $o = & w32tm.exe /resync /force 2>&1
        Emit ('   ' + (($o | Out-String) -replace '\s+', ' ').Trim())
    } catch { Emit ('   не удалось: ' + $_.Exception.Message) }
    $tzs = Get-KzTzState
    if ($tzs.Kz -and -not $tzs.Ok) { Emit '   Часовой пояс не UTC+5, исправляю...'; [void](Set-KzTimeZone); [void](& w32tm.exe /resync /force 2>&1) }
    Emit '2. Устанавливаю сертификаты НУЦ РК (с pki.gov.kz)...'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $tmp = Join-Path $env:TEMP 'SupernovaNca'; [void](New-Item -ItemType Directory -Force -Path $tmp)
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
    elseif (-not $exe.Count) { Verdict 'warn' 'Сертификаты и время исправлены, но NCALayer не установлен: скачайте его с ncl.pki.gov.kz. Пока его нет, подписывайте через QR-код в приложении eGov Mobile.' }
    else { Verdict 'warn' 'Часть исправлений не удалась (подробности в журнале). Чаще всего причина - нет доступа к pki.gov.kz.' }
}
# --- Срок ЭЦП, часовой пояс Казахстана (UTC+5), казахские буквы ---
# Сертификаты НУЦ в хранилище Windows (ключи на токенах) и дата, которую человек указал сам в окне «ЭЦП».
# Файл ключа .p12 без пароля не прочитать, поэтому для него Supernova один раз спрашивает дату.
function Get-WEdsList {
    $r = New-Object System.Collections.ArrayList
    foreach ($st in 'Cert:\CurrentUser\My', 'Cert:\LocalMachine\My') {
        foreach ($x in @(Get-ChildItem -Path $st -ErrorAction SilentlyContinue | Where-Object { $_.Issuer -match $global:NcaSubject })) {
            $cn = ''; if ($x.Subject -match 'CN=([^,]+)') { $cn = $Matches[1] }
            [void]$r.Add(@{ Name = $cn; Until = $x.NotAfter })
        }
    }
    try {
        $f = Join-Path $env:SUPERNOVA_ROOT 'Supernova\settings.json'
        if (Test-Path -LiteralPath $f) {
            $o = [IO.File]::ReadAllText($f) | ConvertFrom-Json
            if ([string]$o.EdsUntil) { [void]$r.Add(@{ Name = [string]$o.EdsName; Until = [datetime]::ParseExact([string]$o.EdsUntil, 'yyyy-MM-dd', $null) }) }
        }
    } catch {}
    return $r
}
function Get-KzTzState {
    $z = [TimeZoneInfo]::Local
    $off = $z.GetUtcOffset((Get-Date).ToUniversalTime())
    $kz = $false
    try { if ((Get-WinHomeLocation -ErrorAction Stop).GeoId -eq 137) { $kz = $true } } catch {}
    if ($z.DisplayName -match '(?i)Astana|Almaty|Qyzylorda|Kostanay|Астана|Алматы|Кызылорда|Костанай') { $kz = $true }
    return @{ Kz = $kz; Ok = ($off -eq [TimeSpan]::FromHours(5)); Id = $z.Id; Name = $z.DisplayName; Off = $off }
}
function Set-KzTimeZone {
    $s = Get-KzTzState
    if ($s.Ok) { Emit ('   [OK] Часовой пояс уже UTC+5: ' + $s.Name); return $true }
    $target = $null
    foreach ($id in 'Central Asia Standard Time', 'Qyzylorda Standard Time', 'West Asia Standard Time') {
        try { $tz = [TimeZoneInfo]::FindSystemTimeZoneById($id); if ($tz.GetUtcOffset((Get-Date).ToUniversalTime()) -eq [TimeSpan]::FromHours(5)) { $target = $tz; break } } catch {}
    }
    if (-not $target) { Emit '   [!] В Windows нет подходящего пояса UTC+5. Установите обновления Windows и повторите.'; return $false }
    $o = & tzutil.exe /s $target.Id 2>&1
    if ($LASTEXITCODE -ne 0) { Emit ('   [!] Не удалось сменить пояс: ' + (($o | Out-String).Trim())); return $false }
    Undo ('tzutil.exe /s "' + $s.Id + '"')
    [TimeZoneInfo]::ClearCachedData()
    Emit ('   [OK] Часовой пояс: было ' + $s.Name + ', стало ' + $target.DisplayName + '.')
    if ($target.Id -ne 'Central Asia Standard Time') { Emit '   Название пояса в Windows может быть другим (например, Ташкент), но время совпадает с Казахстаном: UTC+5.' }
    return $true
}
# ---------- Синхронизация времени ----------
# На Windows 10/11 служба w32time запускается «по триггеру» (сеть, домен) и сама останавливается,
# если решит, что работы нет. Тогда Start-Service проходит, а через секунду w32tm /resync отвечает
# «служба времени завершает работу», а w32tm /query /status - 0x80070426 «служба не запущена».
# Поэтому: убираем триггер и ставим запуск «Автоматически», ждём Running, при неудаче
# перерегистрируем службу (w32tm /unregister + /register) и повторяем resync несколько раз.
# Если сервер времени так и не ответил (закрыт порт NTP или нет интернета), сверяем часы
# по заголовку Date обычного HTTP-ответа и не пугаем пользователя ошибкой.
function Wait-W32Time([int]$sec = 15) {
    for ($i = 0; $i -lt $sec * 2; $i++) {
        try {
            $s = Get-Service -Name w32time -ErrorAction Stop
            if ($s.Status -eq 'Running') { return $true }
            if ($s.Status -eq 'Stopped' -and $i % 4 -eq 0) { Start-Service -Name w32time -ErrorAction SilentlyContinue }
        } catch {}
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Set-W32TimeConfig {
    $dom = $false; try { $dom = [bool](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch {}
    # В домене время берётся у контроллера домена, иначе - у публичных серверов (0x9 = клиент + интервал).
    if ($dom) { $cfg = @('/config', '/syncfromflags:domhier', '/update') }
    else { $cfg = @('/config', '/manualpeerlist:time.windows.com,0x9 pool.ntp.org,0x9 time.google.com,0x9', '/syncfromflags:manual', '/update') }
    [void](Invoke-Tool 'w32tm.exe' $cfg)
    # После /update служба перечитывает настройки: даём ей пару секунд.
    Start-Sleep -Seconds 2
}
function Start-W32Time([switch]$Repair) {
    if ($Repair) {
        try { Stop-Service -Name w32time -Force -ErrorAction SilentlyContinue } catch {}
        [void](Invoke-Tool 'w32tm.exe' @('/unregister'))
        Start-Sleep -Seconds 1
        [void](Invoke-Tool 'w32tm.exe' @('/register'))
    }
    try { Set-Service -Name w32time -StartupType Automatic -ErrorAction SilentlyContinue } catch {}
    # Без триггера служба не останавливается сама «за ненадобностью».
    [void](Invoke-Tool 'sc.exe' @('triggerinfo', 'w32time', 'delete'))
    try { Start-Service -Name w32time -ErrorAction SilentlyContinue } catch {}
    $ok = Wait-W32Time 15
    if ($ok) { Set-W32TimeConfig; $ok = Wait-W32Time 10 }
    return $ok
}
function Get-HttpUtcTime {
    # Время по заголовку Date HTTP-ответа (без HTTPS: при сбитых часах проверка сертификата не пройдёт).
    foreach ($u in @('http://www.msftconnecttest.com/connecttest.txt', 'http://www.google.com/generate_204', 'http://ya.ru/')) {
        $d = $null
        try {
            $rq = [System.Net.HttpWebRequest]::Create($u); $rq.Method = 'HEAD'; $rq.Timeout = 5000; $rq.AllowAutoRedirect = $false
            $rs = $rq.GetResponse(); $d = $rs.Headers['Date']; $rs.Close()
        } catch [System.Net.WebException] {
            if ($_.Exception.Response) { try { $d = $_.Exception.Response.Headers['Date'] } catch {} }
        } catch {}
        if ($d) {
            try { return [DateTime]::Parse($d, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal) } catch {}
        }
    }
    return $null
}
function Format-TimeGap([double]$sec) {
    $a = [math]::Abs($sec)
    if ($a -lt 120) { return ([string][int]$a + ' сек') }
    if ($a -lt 7200) { return ([string][int]($a / 60) + ' мин') }
    if ($a -lt 172800) { return ([string][int]($a / 3600) + ' ч') }
    return ([string][int]($a / 86400) + ' дн')
}
function Invoke-TimeSync {
    $global:Worst = 0
    Emit 'Запускаю службу времени Windows...'
    $run = Start-W32Time
    if (-not $run) { Emit 'Служба времени не держится запущенной, перерегистрирую её...'; $run = Start-W32Time -Repair }
    if ($run) { Mark 'ok' 'Служба времени работает (запуск: автоматически).' }
    else { Mark 'warn' 'Служба времени не запускается даже после перерегистрации. Время сверю через интернет напрямую.' }
    $synced = $false
    for ($try = 1; $run -and $try -le 3 -and -not $synced; $try++) {
        if (-not (Wait-W32Time 5)) { [void](Start-W32Time -Repair:($try -ge 2)) }
        $a = @('/resync', '/force'); if ($try -gt 1) { $a = @('/resync', '/rediscover') }
        $r = Invoke-Tool 'w32tm.exe' $a
        $t = ($r.Text -replace '\s+', ' ').Trim()
        if ($r.Code -eq 0 -and $t -match '(?i)completed successfully|выполнена успешно|успешно выполнена') { $synced = $true; break }
        if ($t -match '(?i)shutting down|завершает работу|0x80070426|не запущена|has not been started') {
            Emit ('Попытка ' + $try + ' из 3: служба времени остановилась, перезапускаю...')
            [void](Start-W32Time -Repair:($try -ge 2))
        } elseif ($t -match '(?i)no time data|данные времени недоступны|нет доступных данных') {
            Emit ('Попытка ' + $try + ' из 3: сервер времени пока не ответил, жду...')
        } else { Emit ('Попытка ' + $try + ' из 3: ' + $t) }
        if ($try -lt 3) { Start-Sleep -Seconds 3 }
    }
    if ($synced) {
        Mark 'ok' 'Время синхронизировано с сервером времени.'
        Emit ('Сейчас на компьютере: ' + (Get-Date).ToString('dd.MM.yyyy HH:mm:ss'))
        Verdict 'ok' 'Время синхронизировано.'
        return
    }
    $web = Get-HttpUtcTime
    if ($null -ne $web) {
        $diff = ((Get-Date).ToUniversalTime() - $web).TotalSeconds
        if ([math]::Abs($diff) -le 120) {
            Mark 'ok' ('Часы идут верно: расхождение с интернетом ' + (Format-TimeGap $diff) + '.')
            Emit 'Сервер времени не ответил (порт NTP часто закрывает роутер или провайдер). Служба времени включена и повторит сверку сама.'
            Verdict 'ok' 'Часы идут верно.'
            return
        }
        $was = if ($diff -gt 0) { 'спешили' } else { 'отставали' }
        try {
            Set-Date -Date $web.ToLocalTime() -ErrorAction Stop | Out-Null
            Mark 'ok' ('Часы ' + $was + ' на ' + (Format-TimeGap $diff) + ': время выставлено по интернету.')
            Emit ('Сейчас на компьютере: ' + (Get-Date).ToString('dd.MM.yyyy HH:mm:ss'))
            Verdict 'ok' ('Время исправлено: часы ' + $was + ' на ' + (Format-TimeGap $diff) + '.')
            return
        } catch {
            Mark 'warn' ('Часы ' + $was + ' на ' + (Format-TimeGap $diff) + ', а изменить время не удалось: запустите Supernova от имени администратора.')
            Verdict 'warn' 'Часы идут неверно, а изменить время не удалось: нужны права администратора.'
            return
        }
    }
    Mark 'warn' 'Нет связи с интернетом: время сверить не с чем.'
    Emit 'Это не поломка. Служба времени включена и сверит часы сама, как только появится интернет.'
    Verdict 'warn' 'Время не сверено: нет интернета. Служба времени сделает это сама, когда появится сеть.'
}
function Invoke-KzTimeZone {
    Emit 'С 1 марта 2024 года весь Казахстан живёт по одному времени: UTC+5.'
    $ok = Set-KzTimeZone
    try { [void](Start-W32Time); [void](& w32tm.exe /resync /force 2>&1) } catch {}
    Emit ('Сейчас на компьютере: ' + (Get-Date).ToString('dd.MM.yyyy HH:mm'))
    if ($ok) { Verdict 'ok' 'Часовой пояс Казахстана UTC+5 установлен, часы сверены с интернетом.' } else { Verdict 'warn' 'Часовой пояс сменить не удалось. Установите обновления Windows и повторите.' }
}
# Казахские буквы: раскладка и шрифты. Квадратики вместо ә ғ қ ң ө ұ ү һ і бывают, когда шрифт повреждён,
# в документе выбран старый шрифт без этих букв или испорчен кэш шрифтов Windows.
$global:KkLetters = 'әғқңөұүһіӘҒҚҢӨҰҮҺІ'
function Test-KkLayout { try { return [bool](@(Get-WinUserLanguageList -ErrorAction Stop) | Where-Object { $_.LanguageTag -like 'kk*' }) } catch { return $false } }
function Get-KkFontReport {
    Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue
    $fd = Join-Path $env:windir 'Fonts'
    $res = @()
    foreach ($f in @(@('Arial', 'arial.ttf'), @('Times New Roman', 'times.ttf'), @('Calibri', 'calibri.ttf'), @('Segoe UI', 'segoeui.ttf'), @('Tahoma', 'tahoma.ttf'), @('Verdana', 'verdana.ttf'), @('Courier New', 'cour.ttf'))) {
        $p = Join-Path $fd $f[1]
        if (-not (Test-Path -LiteralPath $p)) { $res += @{ Name = $f[0]; State = 'missing'; Miss = '' }; continue }
        try {
            $g = New-Object System.Windows.Media.GlyphTypeface (New-Object Uri $p)
            $miss = (@($global:KkLetters.ToCharArray() | Where-Object { -not $g.CharacterToGlyphMap.ContainsKey([int]$_) }) -join '')
            $res += @{ Name = $f[0]; State = $(if ($miss) { 'partial' } else { 'ok' }); Miss = $miss }
        } catch { $res += @{ Name = $f[0]; State = 'broken'; Miss = '' } }
    }
    return $res
}
function Invoke-KkCheck {
    $bad = 0
    Emit '--- Раскладка клавиатуры ---'
    if (Test-KkLayout) { Mark 'ok' 'Казахская раскладка установлена (переключение: Win+Пробел или Alt+Shift).' } else { Mark 'warn' 'Казахской раскладки нет: печатать ә ғ қ ң ө ұ ү һ і нечем.'; $bad++ }
    Emit '--- Шрифты Windows ---'
    foreach ($r in @(Get-KkFontReport)) {
        switch ($r.State) {
            'ok' { Mark 'ok' ($r.Name + ': все казахские буквы есть.') }
            'partial' { Mark 'warn' ($r.Name + ': нет букв ' + $r.Miss + '. Шрифт старый или заменён.'); $bad++ }
            'missing' { Mark 'warn' ($r.Name + ': файла шрифта нет в папке Fonts.'); $bad++ }
            default { Mark 'bad' ($r.Name + ': файл шрифта повреждён.'); $bad++ }
        }
    }
    try {
        $sub = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\FontSubstitutes' -ErrorAction Stop
        foreach ($n in 'Arial', 'Times New Roman', 'Tahoma', 'Segoe UI') { if ($sub.PSObject.Properties[$n]) { Mark 'warn' ('Шрифт ' + $n + ' подменён на «' + $sub.$n + '» (FontSubstitutes).'); $bad++ } }
    } catch {}
    Emit ''
    Emit 'Если шрифты в порядке, а квадратики только в одном документе: выделите текст и выберите шрифт Arial или Times New Roman.'
    Emit 'Старые шрифты вроде «KZ Times» хранили казахские буквы по-своему, в обычных шрифтах такие документы показывают не те буквы.'
    if ($bad -eq 0) { Verdict 'ok' 'Казахские буквы: раскладка есть, шрифты в порядке.' }
    else { Verdict 'warn' ('Казахские буквы: найдено проблем: ' + $bad + '. Нажмите «Исправить казахские буквы».') }
}
function Invoke-KkFix {
    Emit '1. Казахская раскладка...'
    if (Test-KkLayout) { Emit '   [OK] уже установлена.' }
    else {
        try { $l = Get-WinUserLanguageList; $l.Add('kk-KZ'); Set-WinUserLanguageList -LanguageList $l -Force -ErrorAction Stop; Emit '   [OK] добавлена. Переключение: Win+Пробел или Alt+Shift.' }
        catch { Emit ('   [!] не удалось: ' + $_.Exception.Message) }
    }
    Emit '2. Подмена основных шрифтов...'
    $kp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\FontSubstitutes'; $n0 = 0
    foreach ($n in 'Arial', 'Times New Roman', 'Tahoma', 'Segoe UI') {
        try { $v = (Get-ItemProperty -Path $kp -Name $n -ErrorAction Stop).$n; Remove-ItemProperty -Path $kp -Name $n -ErrorAction Stop; Undo ('Set-ItemProperty -Path ''' + $kp + ''' -Name ''' + $n + ''' -Value ''' + ($v -replace "'", "''") + ''''); Emit ('   убрана подмена ' + $n + ' -> ' + $v); $n0++ } catch {}
    }
    if (-not $n0) { Emit '   подмен нет.' }
    Emit '3. Пересоздаю кэш шрифтов Windows...'
    try {
        Stop-Service -Name FontCache -Force -ErrorAction Stop
        Remove-Item -Path (Join-Path $env:windir 'ServiceProfiles\LocalService\AppData\Local\FontCache\*') -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $env:windir 'System32\FNTCACHE.DAT') -Force -ErrorAction SilentlyContinue
        Start-Service -Name FontCache -ErrorAction SilentlyContinue
        Emit '   [OK] кэш очищен, Windows соберёт его заново.'
    } catch { Emit ('   [!] не удалось: ' + $_.Exception.Message) }
    $broken = @(Get-KkFontReport | Where-Object { $_.State -ne 'ok' })
    if ($broken.Count) {
        Emit ('4. Шрифты без казахских букв или повреждены: ' + (($broken | ForEach-Object { $_.Name }) -join ', ') + '. Их восстановит «Проверить и восстановить системные файлы (SFC)».')
        Verdict 'warn' 'Раскладка и кэш шрифтов исправлены, но часть шрифтов повреждена: запустите проверку системных файлов (SFC) и перезагрузите ПК.'
    } else { Verdict 'ok' 'Казахские буквы исправлены: раскладка добавлена, кэш шрифтов пересоздан. Перезагрузите компьютер, чтобы квадратики исчезли во всех программах.' }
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

# --- Сетевая загрузка Supernova Recovery (PXE): подготовка файлов на главном ПК ---
function New-PxeBcd([string]$store, [string]$loader) {
    if (Test-Path -LiteralPath $store) { Remove-Item -LiteralPath $store -Force }
    $b = 'bcdedit.exe'
    $run = { param($a) $o = & $b @a 2>&1; if ($LASTEXITCODE -ne 0) { throw ('bcdedit ' + ($a -join ' ') + ': ' + (($o | Out-String).Trim())) }; return ($o | Out-String) }
    [void](& $run @('/createstore', $store))
    [void](& $run @('/store', $store, '/create', '{ramdiskoptions}', '/d', 'Supernova Recovery'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisksdidevice', 'boot'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisksdipath', '\Boot\boot.sdi'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisktftpblocksize', '1456'))
    [void](& $run @('/store', $store, '/set', '{ramdiskoptions}', 'ramdisktftpwindowsize', '16'))
    $o = & $run @('/store', $store, '/create', '/d', 'Supernova Recovery', '/application', 'osloader')
    $g = [regex]::Match($o, '\{[0-9a-fA-F\-]{36}\}').Value
    if (-not $g) { throw ('bcdedit не вернул идентификатор: ' + $o) }
    foreach ($kv in @(@('device', 'ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}'), @('osdevice', 'ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}'),
            @('path', ('\windows\system32\boot\' + $loader)), @('systemroot', '\windows'), @('detecthal', 'yes'), @('winpe', 'yes'))) {
        [void](& $run @('/store', $store, '/set', $g, $kv[0], $kv[1]))
    }
    [void](& $run @('/store', $store, '/create', '{bootmgr}', '/d', 'Supernova'))
    [void](& $run @('/store', $store, '/set', '{bootmgr}', 'timeout', '1'))
    [void](& $run @('/store', $store, '/displayorder', $g))
    [void](& $run @('/store', $store, '/default', $g))
}
function Invoke-PxePrepare([string]$cfgJson) {
    $c = $cfgJson | ConvertFrom-Json
    $root = [string]$c.root; $dep = [string]$c.deploy
    if (-not (Test-Path -LiteralPath ([string]$c.recIso))) { Verdict 'bad' 'Не найден файл Supernova_Recovery.iso. Сначала соберите его: «Восстановление при загрузке» - «Создать Supernova Recovery».'; return }
    Emit '1/6 Открываю образ Supernova Recovery...'
    $img = Mount-DiskImage -ImagePath ([string]$c.recIso) -PassThru -ErrorAction Stop
    try {
        Start-Sleep -Seconds 2
        $m = ([string](($img | Get-Volume).DriveLetter)) + ':'
        if (-not (Test-Path -LiteralPath ($m + '\sources\boot.wim'))) { throw 'в образе нет sources\boot.wim: это не ISO Supernova Recovery' }
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Stop }
        foreach ($d in 'Boot\Fonts', 'sources', 'http') { [void](New-Item -ItemType Directory -Force -Path (Join-Path $root $d)) }
        Copy-Item -LiteralPath ($m + '\sources\boot.wim') -Destination (Join-Path $root 'sources\boot.wim') -Force
        Copy-Item -LiteralPath ($m + '\boot\boot.sdi') -Destination (Join-Path $root 'Boot\boot.sdi') -Force
        foreach ($fd in ($m + '\boot\fonts'), ($m + '\efi\microsoft\boot\fonts')) { if (Test-Path -LiteralPath $fd) { Copy-Item -Path ($fd + '\*') -Destination (Join-Path $root 'Boot\Fonts') -Force } }
        Set-ItemProperty -LiteralPath (Join-Path $root 'sources\boot.wim') -Name IsReadOnly -Value $false
    } finally { [void](Dismount-DiskImage -ImagePath ([string]$c.recIso) -ErrorAction SilentlyContinue) }
    Emit '2/6 Добавляю в образ сетевой режим Supernova (2-5 минут)...'
    $mnt = Join-Path $env:TEMP 'SupernovaPxeMount'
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
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $mnt 'Supernova'))
        $ascii = New-Object System.Text.ASCIIEncoding
        [IO.File]::WriteAllText((Join-Path $mnt 'Supernova\pxe.ini'), ('server=' + $c.ip + "`r`nport=" + $c.port + "`r`n"), $ascii)
        [IO.File]::WriteAllText((Join-Path $mnt 'Supernova\pxe.ps1'), [string]$c.client, (New-Object System.Text.UTF8Encoding $true))
        [IO.File]::WriteAllText((Join-Path $mnt 'Windows\System32\startnet.cmd'), ("wpeinit`r`nwpeutil UpdateBootInfo`r`npowershell -NoProfile -ExecutionPolicy Bypass -File X:\Supernova\pxe.ps1`r`n"), $ascii)
        if (-not (Test-Path -LiteralPath (Join-Path $mnt 'Windows\System32\WindowsPowerShell\v1.0\powershell.exe'))) { Emit '   ВНИМАНИЕ: в образе нет PowerShell. Пересоберите Supernova_Recovery.iso свежей версией make_usb.cmd.'; $ok = $false }
    } catch { Emit ('   ошибка: ' + $_.Exception.Message); $ok = $false }
    $how = '/Commit'; if (-not $ok) { $how = '/Discard' }
    $o = & dism.exe /Unmount-Image ('/MountDir:' + $mnt) $how 2>&1
    if ($LASTEXITCODE -ne 0) { Verdict 'bad' ('Не удалось сохранить boot.wim: ' + (($o | Out-String) -replace '\s+', ' ').Trim()); return }
    if (-not $ok) { Verdict 'bad' 'Образ Supernova Recovery не подходит для сетевой загрузки (подробности в журнале).'; return }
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
        if ($u) { Set-LocalUser -Name ([string]$c.depUser) -Password $sec -PasswordNeverExpires $true } else { [void](New-LocalUser -Name ([string]$c.depUser) -Password $sec -PasswordNeverExpires -UserMayNotChangePassword -Description 'Supernova: чтение файлов переустановки по сети') }
        $ul = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList'
        [void](New-Item -Path $ul -Force); [void](New-ItemProperty -Path $ul -Name ([string]$c.depUser) -Value 0 -PropertyType DWord -Force)
        [void](& icacls.exe $dep /grant ($c.depUser + ':(OI)(CI)RX') 2>&1)
        if (Get-SmbShare -Name 'SupernovaDeploy$' -ErrorAction SilentlyContinue) { Remove-SmbShare -Name 'SupernovaDeploy$' -Force }
        [void](New-SmbShare -Name 'SupernovaDeploy$' -Path $dep -ReadAccess ($env:COMPUTERNAME + '\' + $c.depUser) -ErrorAction Stop)
        if ([string]$c.exe -and (Test-Path -LiteralPath ([string]$c.exe))) { Copy-Item -LiteralPath ([string]$c.exe) -Destination (Join-Path $dep 'Supernova.exe') -Force }
        [IO.File]::WriteAllText((Join-Path $dep 'SetupComplete.cmd'), [string]$c.setupComplete, (New-Object System.Text.ASCIIEncoding))
        [IO.File]::WriteAllText((Join-Path $dep 'ready.ps1'), [string]$c.readyPs, (New-Object System.Text.UTF8Encoding $true))
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $dep 'drivers'))
        Emit ('   \\' + $env:COMPUTERNAME + '\SupernovaDeploy$ (только чтение). Драйверы для новых ПК можно положить в ' + (Join-Path $dep 'drivers'))
    } catch { Verdict 'bad' ('Общая папка: ' + $_.Exception.Message); return }
    Emit '6/6 Брандмауэр...'
    try {
        Get-NetFirewallRule -DisplayName 'Supernova PXE*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
        [void](New-NetFirewallRule -DisplayName 'Supernova PXE (DHCP, TFTP)' -Direction Inbound -Protocol UDP -LocalPort 67, 69, 4011 -Action Allow -Profile Domain, Private)
        [void](New-NetFirewallRule -DisplayName 'Supernova PXE (передача)' -Direction Inbound -Protocol UDP -Program ((Get-Process -Id $PID).Path) -Action Allow -Profile Domain, Private)
        [void](New-NetFirewallRule -DisplayName 'Supernova PXE (HTTP)' -Direction Inbound -Protocol TCP -LocalPort ([int]$c.port) -Action Allow -Profile Domain, Private)
        Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502' -ErrorAction SilentlyContinue
    } catch { Emit ('   ' + $_.Exception.Message) }
    $msg = 'Сетевая загрузка готова. Включите сервер, и ПК в этой сети смогут загружаться в Supernova Recovery по сети (F12 или «Network Boot»).'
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

# ------------------------------------------------------------------------------------
#  «Переезд»: сохранить всё важное перед переустановкой Windows и вернуть после неё
# ------------------------------------------------------------------------------------
function Invoke-Tool([string]$file, [string[]]$argList) {
    # Запуск программы без вывода каждой строки в журнал: возвращает код и текст.
    # Кодировку вывода распознаём сами (ConvertFrom-NativeBytes): robocopy/pnputil/netsh и т.п.
    Set-RawConsole
    $out = @(& $file @argList 2>&1 | ForEach-Object { ConvertFrom-NativeBytes ([string]$_) })
    $code = $LASTEXITCODE; if ($null -eq $code) { $code = 0 }
    return @{ Code = [int]$code; Text = ($out -join "`n") }
}
function Get-MoveFolders {
    # Папки пользователя (с учётом переноса в OneDrive или на другой диск).
    $dl = ''
    try { $dl = [string](Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name '{374DE290-123F-4565-9164-39C4925E467B}' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}' } catch {}
    if ($dl) { $dl = [Environment]::ExpandEnvironmentVariables($dl) } else { $dl = Join-Path $env:USERPROFILE 'Downloads' }
    return [ordered]@{
        'desktop'   = @('Рабочий стол', [Environment]::GetFolderPath('Desktop'))
        'documents' = @('Документы', [Environment]::GetFolderPath('MyDocuments'))
        'pictures'  = @('Изображения', [Environment]::GetFolderPath('MyPictures'))
        'downloads' = @('Загрузки', $dl)
        'music'     = @('Музыка', [Environment]::GetFolderPath('MyMusic'))
        'videos'    = @('Видео', [Environment]::GetFolderPath('MyVideos'))
    }
}
function Get-FolderBytes([string]$path) {
    $sum = [double]0
    try {
        $st = New-Object System.Collections.Stack; $st.Push((New-Object System.IO.DirectoryInfo $path))
        while ($st.Count -gt 0) {
            $d = $st.Pop()
            try { foreach ($f in $d.GetFiles()) { $sum += $f.Length } } catch {}
            try { foreach ($s in $d.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s) } } } catch {}
        }
    } catch {}
    return $sum
}
function Get-BrowserProfiles {
    # Браузеры на Chromium: у каждого профиля свой файл Bookmarks (JSON).
    $list = New-Object System.Collections.ArrayList
    $roots = @(
        @('Chrome', (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'), 'chrome'),
        @('Edge', (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data'), 'msedge'),
        @('Yandex', (Join-Path $env:LOCALAPPDATA 'Yandex\YandexBrowser\User Data'), 'browser'),
        @('Opera', (Join-Path $env:APPDATA 'Opera Software\Opera Stable'), 'opera'),
        @('Brave', (Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\User Data'), 'brave')
    )
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r[1])) { continue }
        $dirs = @()
        if (Test-Path -LiteralPath (Join-Path $r[1] 'Bookmarks')) { $dirs += , @('Default', $r[1]) }
        foreach ($d in @(Get-ChildItem -LiteralPath $r[1] -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })) { $dirs += , @($d.Name, $d.FullName) }
        foreach ($d in $dirs) { [void]$list.Add(@{ Browser = $r[0]; Profile = $d[0]; Dir = $d[1]; Proc = $r[2] }) }
    }
    return $list
}
function ConvertTo-BookmarksHtml($json, [string]$title) {
    # Закладки в общем формате (HTML): его умеет импортировать любой браузер.
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("<!DOCTYPE NETSCAPE-Bookmark-file-1>`r`n<META HTTP-EQUIV=""Content-Type"" CONTENT=""text/html; charset=UTF-8"">`r`n<TITLE>Bookmarks</TITLE>`r`n<H1>" + [System.Net.WebUtility]::HtmlEncode($title) + "</H1>`r`n<DL><p>`r`n")
    $walk = $null
    $walk = {
        param($node, [int]$lvl)
        $pad = '    ' * $lvl
        if ([string]$node.type -eq 'url') {
            [void]$sb.Append($pad + '<DT><A HREF="' + [System.Net.WebUtility]::HtmlEncode([string]$node.url) + '">' + [System.Net.WebUtility]::HtmlEncode([string]$node.name) + "</A>`r`n")
        } elseif ($node.children) {
            [void]$sb.Append($pad + '<DT><H3>' + [System.Net.WebUtility]::HtmlEncode([string]$node.name) + "</H3>`r`n" + $pad + "<DL><p>`r`n")
            foreach ($c in @($node.children)) { & $walk $c ($lvl + 1) }
            [void]$sb.Append($pad + "</DL><p>`r`n")
        }
    }
    foreach ($k in 'bookmark_bar', 'other', 'synced') { $n = $json.roots.$k; if ($n -and @($n.children).Count -gt 0) { & $walk $n 1 } }
    [void]$sb.Append("</DL><p>`r`n")
    return $sb.ToString()
}
function Get-WindowsKeys {
    # Ключ из BIOS (у ноутбуков и готовых ПК) и ключ, с которым установлена эта Windows.
    $r = [ordered]@{}
    try { $oa = [string](Get-CimInstance SoftwareLicensingService -ErrorAction Stop).OA3xOriginalProductKey; if ($oa) { $r['Ключ из BIOS (вшит производителем)'] = $oa } } catch {}
    try {
        $dp = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name DigitalProductId -ErrorAction Stop).DigitalProductId
        if ($dp -and $dp.Length -ge 67) {
            $k = $dp[52..66]; $chars = 'BCDFGHJKMPQRTVWXY2346789'; $isWin8 = ([int][math]::Floor($k[14] / 6)) -band 1
            $k[14] = [byte](($k[14] -band 0xF7) -bor (($isWin8 -band 2) * 4))
            $out = ''; $last = 0
            for ($i = 24; $i -ge 0; $i--) {
                $cur = 0
                for ($j = 14; $j -ge 0; $j--) { $cur = $cur * 256 -bxor $k[$j]; $k[$j] = [byte][math]::Floor($cur / 24); $cur = $cur % 24 }
                $out = [string]$chars[$cur] + $out; $last = $cur
            }
            if ($isWin8 -eq 1) { $out = $out.Substring(1, $last) + 'N' + $out.Substring($last + 1) }
            $key = $out.Substring(0, 5) + '-' + $out.Substring(5, 5) + '-' + $out.Substring(10, 5) + '-' + $out.Substring(15, 5) + '-' + $out.Substring(20, 5)
            if ($key -ne 'BBBBB-BBBBB-BBBBB-BBBBB-BBBBB') { $r['Ключ установленной Windows'] = $key }
        }
    } catch {}
    try { $r['Выпуск Windows'] = [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name ProductName -ErrorAction Stop).ProductName } catch {}
    try {
        $lic = @(Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL AND Name LIKE 'Windows%'" -ErrorAction Stop)[0]
        if ($lic) { $r['Активация'] = $(if ($lic.LicenseStatus -eq 1) { 'активирована' } else { 'не активирована' }) + ' (' + [string]$lic.Description + ')' }
    } catch {}
    return $r
}
function Get-InstalledPrograms {
    $seen = @{}; $list = New-Object System.Collections.ArrayList
    foreach ($p in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*') {
        foreach ($e in @(Get-ItemProperty -Path $p -ErrorAction SilentlyContinue)) {
            $n = [string]$e.DisplayName
            if (-not $n -or $e.SystemComponent -eq 1 -or $e.ParentKeyName -or $n -match '^(Security Update|Update for|Hotfix)') { continue }
            if ($seen.ContainsKey($n)) { continue }; $seen[$n] = 1
            [void]$list.Add(@{ Name = $n; Ver = [string]$e.DisplayVersion; Pub = [string]$e.Publisher })
        }
    }
    return @($list | Sort-Object { $_.Name })
}
function Invoke-MoveSave([string]$dest, [string]$what) {
    $opt = @{}; foreach ($w in ($what -split ',')) { if ($w) { $opt[$w.Trim()] = $true } }
    $dir = Join-Path $dest ('Supernova-Переезд-' + $env:COMPUTERNAME + '-' + (Get-Date -Format 'yyyy-MM-dd_HH-mm'))
    try { [void](New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop) } catch { Verdict 'bad' ('Не удалось создать папку ' + $dir + ': ' + $_.Exception.Message); return }
    Emit ('Сохраняю в ' + $dir)
    $done = New-Object System.Collections.ArrayList; $fail = New-Object System.Collections.ArrayList
    $man = [ordered]@{ pc = $env:COMPUTERNAME; user = $env:USERNAME; date = (Get-Date).ToString('yyyy-MM-dd HH:mm'); items = @() }

    # Хватит ли места для папок пользователя.
    $fold = Get-MoveFolders; $need = [double]0
    foreach ($k in @($fold.Keys)) { if ($opt[$k] -and (Test-Path -LiteralPath $fold[$k][1])) { $b = Get-FolderBytes $fold[$k][1]; $need += $b; Emit ('  ' + $fold[$k][0] + ': ' + [math]::Round($b / 1GB, 2) + ' ГБ') } }
    try {
        $free = (New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot($dir))).AvailableFreeSpace
        if ($need -gt 0 -and $free -lt $need * 1.05 + 300MB) { Verdict 'bad' ('Не хватает места: нужно около ' + [math]::Round($need / 1GB, 1) + ' ГБ, свободно ' + [math]::Round($free / 1GB, 1) + ' ГБ. Снимите часть папок или выберите другой диск.'); return }
    } catch {}

    if ($opt['key']) {
        Invoke-Stage 'Ключ Windows' 5
        $keys = Get-WindowsKeys; $lines = @('Supernova: сведения о лицензии Windows (' + $env:COMPUTERNAME + ', ' + (Get-Date -Format 'dd.MM.yyyy') + ')', '')
        foreach ($k in $keys.Keys) { $lines += ($k + ': ' + $keys[$k]); Emit ('  ' + $k + ': ' + $keys[$k]) }
        $lines += ''; $lines += 'Если Windows была активирована цифровой лицензией, после переустановки того же выпуска она активируется сама при подключении к интернету.'
        [IO.File]::WriteAllLines((Join-Path $dir 'Ключ Windows.txt'), $lines, (New-Object System.Text.UTF8Encoding $true))
        [void]$done.Add('ключ Windows'); $man.items += 'key'
    }
    if ($opt['wifi']) {
        Invoke-Stage 'Пароли Wi-Fi' 10
        $wd = Join-Path $dir 'wifi'; [void](New-Item -ItemType Directory -Force -Path $wd)
        $r = Invoke-Tool 'netsh.exe' @('wlan', 'export', 'profile', 'key=clear', ('folder=' + $wd))
        $n = @(Get-ChildItem -LiteralPath $wd -Filter '*.xml' -ErrorAction SilentlyContinue).Count
        if ($n -gt 0) { Emit ('  сохранено сетей: ' + $n); [void]$done.Add('Wi-Fi (' + $n + ')'); $man.items += 'wifi' } else { Emit '  сетей Wi-Fi нет (или нет адаптера Wi-Fi)' }
    }
    if ($opt['drivers']) {
        Invoke-Stage 'Драйверы' 15
        $dd = Join-Path $dir 'drivers'; [void](New-Item -ItemType Directory -Force -Path $dd)
        $r = Invoke-Tool 'pnputil.exe' @('/export-driver', '*', $dd)
        $n = @(Get-ChildItem -LiteralPath $dd -Directory -ErrorAction SilentlyContinue).Count
        if ($n -gt 0) { Emit ('  сохранено драйверов: ' + $n); [void]$done.Add('драйверы (' + $n + ')'); $man.items += 'drivers' }
        else { Emit ('  ' + ($r.Text -split "`n" | Select-Object -Last 2) -join ' '); [void]$fail.Add('драйверы') }
    }
    if ($opt['browsers']) {
        Invoke-Stage 'Закладки браузеров' 25
        $bd = Join-Path $dir 'browsers'; [void](New-Item -ItemType Directory -Force -Path $bd); $n = 0
        foreach ($p in @(Get-BrowserProfiles)) {
            $src = Join-Path $p.Dir 'Bookmarks'; if (-not (Test-Path -LiteralPath $src)) { continue }
            $sub = Join-Path $bd ($p.Browser + '\' + $p.Profile); [void](New-Item -ItemType Directory -Force -Path $sub)
            try {
                Copy-Item -LiteralPath $src -Destination (Join-Path $sub 'Bookmarks') -Force -ErrorAction Stop
                $js = [IO.File]::ReadAllText($src) | ConvertFrom-Json
                [IO.File]::WriteAllText((Join-Path $bd ('Закладки ' + $p.Browser + ' ' + $p.Profile + '.html')), (ConvertTo-BookmarksHtml $js ($p.Browser + ' ' + $p.Profile)), (New-Object System.Text.UTF8Encoding $false))
                $n++; Emit ('  ' + $p.Browser + ' (' + $p.Profile + ')')
            } catch { Emit ('  ' + $p.Browser + ': ' + $_.Exception.Message) }
        }
        $ff = Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'
        if (Test-Path -LiteralPath $ff) {
            foreach ($pr in @(Get-ChildItem -LiteralPath $ff -Directory -ErrorAction SilentlyContinue)) {
                $bb = Join-Path $pr.FullName 'bookmarkbackups'
                if (Test-Path -LiteralPath $bb) { $sub = Join-Path $bd ('Firefox\' + $pr.Name); [void](New-Item -ItemType Directory -Force -Path $sub); Copy-Item -Path (Join-Path $bb '*') -Destination $sub -Force -ErrorAction SilentlyContinue; $n++; Emit ('  Firefox (' + $pr.Name + ')') }
            }
        }
        if ($n -gt 0) { [void]$done.Add('закладки (' + $n + ')'); $man.items += 'browsers' } else { Emit '  закладок не найдено' }
    }
    if ($opt['apps']) {
        Invoke-Stage 'Список программ' 30
        $progs = @(Get-InstalledPrograms)
        $lines = @('Программы на ' + $env:COMPUTERNAME + ' (' + (Get-Date -Format 'dd.MM.yyyy') + '): ' + $progs.Count, '') + @($progs | ForEach-Object { $_.Name + $(if ($_.Ver) { '  ' + $_.Ver } else { '' }) })
        [IO.File]::WriteAllLines((Join-Path $dir 'Программы.txt'), $lines, (New-Object System.Text.UTF8Encoding $true))
        Emit ('  программ в списке: ' + $progs.Count)
        $wg = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'; if (-not (Test-Path -LiteralPath $wg)) { $c = Get-Command winget -ErrorAction SilentlyContinue; if ($c) { $wg = $c.Source } else { $wg = '' } }
        if ($wg) {
            $r = Invoke-Tool $wg @('export', '-o', (Join-Path $dir 'apps.json'), '--accept-source-agreements', '--disable-interactivity')
            if (Test-Path -LiteralPath (Join-Path $dir 'apps.json')) {
                $cnt = 0; try { $cnt = @(([IO.File]::ReadAllText((Join-Path $dir 'apps.json')) | ConvertFrom-Json).Sources | ForEach-Object { $_.Packages }).Count } catch {}
                Emit ('  из них можно поставить заново автоматически (winget): ' + $cnt)
            }
        } else { Emit '  winget нет: программы придётся ставить вручную по списку' }
        [void]$done.Add('список программ'); $man.items += 'apps'
    }
    $i = 0
    foreach ($k in @($fold.Keys)) {
        if (-not $opt[$k]) { continue }
        $src = $fold[$k][1]; $i++
        Invoke-Stage ($fold[$k][0]) (35 + $i * 10)
        if (-not $src -or -not (Test-Path -LiteralPath $src)) { Emit '  папки нет'; continue }
        if ($Cancel.Stop) { break }
        $dst = Join-Path $dir ('files\' + $k)
        $r = Invoke-Tool 'robocopy.exe' @($src, $dst, '/E', '/R:1', '/W:1', '/XJ', '/MT:8', '/NFL', '/NDL', '/NP', '/NJH', '/XF', 'desktop.ini', 'Thumbs.db')
        if ($r.Code -lt 8) { Emit ('  скопировано: ' + [math]::Round((Get-FolderBytes $dst) / 1GB, 2) + ' ГБ'); [void]$done.Add($fold[$k][0]); $man.items += $k }
        else { Emit ('  часть файлов не скопировалась (код ' + $r.Code + ')'); foreach ($l in @($r.Text -split "`n" | Where-Object { $_ -match 'ERROR|ОШИБКА' } | Select-Object -First 5)) { Emit ('    ' + $l.Trim()) }; [void]$fail.Add($fold[$k][0]) }
    }
    $man.saved = @($done)
    [IO.File]::WriteAllText((Join-Path $dir 'syswell-move.json'), ($man | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
    [IO.File]::WriteAllLines((Join-Path $dir 'Прочитай меня.txt'), @(
        'Это копия, сделанная Supernova перед переустановкой Windows.',
        'После переустановки запустите Supernova, режим Pro, плитка «Переезд», кнопка «Вернуть всё».',
        'Supernova сама найдёт эту папку и вернёт драйверы, Wi-Fi, файлы, закладки и программы.',
        '', 'Закладки можно вернуть и вручную: в браузере «Импорт закладок» из файла HTML в папке browsers.'), (New-Object System.Text.UTF8Encoding $true))
    Emit-Data ('MOVEDIR|' + $dir)
    if ($fail.Count -eq 0) { Verdict 'ok' ('Всё сохранено: ' + ($done -join ', ') + '. Папка: ' + $dir + '. Теперь можно переустанавливать Windows. Не сохраняйте эту папку на диск C:, его очистят.') }
    else { Verdict 'warn' ('Сохранено: ' + ($done -join ', ') + '. Не получилось: ' + ($fail -join ', ') + '. Папка: ' + $dir) }
}
function Invoke-MoveRestore([string]$dir, [string]$what) {
    $opt = @{}; foreach ($w in ($what -split ',')) { if ($w) { $opt[$w.Trim()] = $true } }
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'syswell-move.json'))) { Verdict 'bad' ('В папке ' + $dir + ' нет копии Supernova.'); return }
    $done = New-Object System.Collections.ArrayList; $fail = New-Object System.Collections.ArrayList
    $wd = Join-Path $dir 'wifi'
    if ($opt['wifi'] -and (Test-Path -LiteralPath $wd)) {
        Invoke-Stage 'Пароли Wi-Fi' 5; $n = 0
        foreach ($x in @(Get-ChildItem -LiteralPath $wd -Filter '*.xml' -ErrorAction SilentlyContinue)) { $r = Invoke-Tool 'netsh.exe' @('wlan', 'add', 'profile', ('filename=' + $x.FullName), 'user=all'); if ($r.Code -eq 0) { $n++ } }
        Emit ('  добавлено сетей: ' + $n); if ($n -gt 0) { [void]$done.Add('Wi-Fi (' + $n + ')') }
    }
    $dd = Join-Path $dir 'drivers'
    if ($opt['drivers'] -and (Test-Path -LiteralPath $dd)) {
        Invoke-Stage 'Драйверы' 15
        $r = Invoke-Tool 'pnputil.exe' @('/add-driver', (Join-Path $dd '*.inf'), '/subdirs', '/install')
        $added = ([regex]::Matches($r.Text, '(?im)^\s*(Added driver packages|Добавлено пакетов драйверов|Total driver packages|Всего пакетов драйверов)\s*:\s*(\d+)') | ForEach-Object { $_.Groups[1].Value + ': ' + $_.Groups[2].Value }) -join ', '
        Emit ('  ' + $(if ($added) { $added } else { 'код ' + $r.Code }))
        if ($r.Code -eq 0 -or $r.Code -eq 3010 -or $r.Code -eq 259) { [void]$done.Add('драйверы') } else { [void]$fail.Add('часть драйверов') }
    }
    $fold = Get-MoveFolders; $i = 0
    foreach ($k in @($fold.Keys)) {
        $src = Join-Path $dir ('files\' + $k)
        if (-not $opt[$k] -or -not (Test-Path -LiteralPath $src)) { continue }
        $i++; Invoke-Stage ($fold[$k][0]) (25 + $i * 8)
        if ($Cancel.Stop) { break }
        # /XO: файлы, которые уже есть и новее, не перезаписываются.
        $r = Invoke-Tool 'robocopy.exe' @($src, $fold[$k][1], '/E', '/R:1', '/W:1', '/XJ', '/XO', '/MT:8', '/NFL', '/NDL', '/NP', '/NJH')
        if ($r.Code -lt 8) { Emit '  готово'; [void]$done.Add($fold[$k][0]) } else { Emit ('  часть файлов не вернулась (код ' + $r.Code + ')'); [void]$fail.Add($fold[$k][0]) }
    }
    $bd = Join-Path $dir 'browsers'
    if ($opt['browsers'] -and (Test-Path -LiteralPath $bd)) {
        Invoke-Stage 'Закладки браузеров' 80; $n = 0
        $now = @{}; foreach ($p in @(Get-BrowserProfiles)) { $now[$p.Browser + '\' + $p.Profile] = $p }
        foreach ($sv in @(Get-ChildItem -LiteralPath $bd -Recurse -Filter 'Bookmarks' -File -ErrorAction SilentlyContinue)) {
            $key = $sv.Directory.Parent.Name + '\' + $sv.Directory.Name
            $p = $now[$key]
            if (-not $p) { Emit ('  ' + $key + ': браузер ещё не установлен или ни разу не открывался. Закладки можно импортировать из HTML-файла.'); continue }
            if (Get-Process -Name $p.Proc -ErrorAction SilentlyContinue) { Emit ('  ' + $key + ': закройте браузер и повторите (или импортируйте HTML-файл).'); continue }
            $dst = Join-Path $p.Dir 'Bookmarks'
            if (Test-Path -LiteralPath $dst) { Copy-Item -LiteralPath $dst -Destination ($dst + '.syswell-old') -Force -ErrorAction SilentlyContinue }
            try { Copy-Item -LiteralPath $sv.FullName -Destination $dst -Force -ErrorAction Stop; Remove-Item -LiteralPath (Join-Path $p.Dir 'Bookmarks.bak') -Force -ErrorAction SilentlyContinue; $n++; Emit ('  ' + $key + ': закладки возвращены') } catch { Emit ('  ' + $key + ': ' + $_.Exception.Message) }
        }
        if ($n -gt 0) { [void]$done.Add('закладки (' + $n + ')') }
    }
    $aj = Join-Path $dir 'apps.json'
    if ($opt['apps'] -and (Test-Path -LiteralPath $aj)) {
        Invoke-Stage 'Установка программ (может занять долго)' 85
        $wg = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'; if (-not (Test-Path -LiteralPath $wg)) { $c = Get-Command winget -ErrorAction SilentlyContinue; if ($c) { $wg = $c.Source } else { $wg = '' } }
        if (-not $wg) { Emit '  winget нет: установите «Установщик приложений» из Microsoft Store или поставьте программы по списку Программы.txt.'; [void]$fail.Add('программы') }
        else {
            Run-Exe $wg @('import', '-i', $aj, '--accept-package-agreements', '--accept-source-agreements', '--ignore-unavailable', '--ignore-versions', '--disable-interactivity') 'utf8'
            [void]$done.Add('программы')
        }
    }
    $kf = Join-Path $dir 'Ключ Windows.txt'
    if (Test-Path -LiteralPath $kf) { Emit ''; Emit 'Ключ Windows (на случай, если она не активируется сама):'; foreach ($l in @([IO.File]::ReadAllLines($kf) | Where-Object { $_ -match 'Ключ' -and $_ -match ':' })) { Emit ('  ' + $l) } }
    if ($fail.Count -eq 0) { Verdict 'ok' ('Возвращено: ' + ($done -join ', ') + '. Для драйверов может понадобиться перезагрузка.') }
    else { Verdict 'warn' ('Возвращено: ' + ($done -join ', ') + '. Не получилось: ' + ($fail -join ', ') + '. Подробности в журнале.') }
}

# ------------------------------------------------------------------------------------
#  Паспорт компьютера: всё о ПК в одном файле (для инвентаризации)
# ------------------------------------------------------------------------------------
function Get-PassportData {
    $s = New-Object System.Collections.ArrayList
    function Add-Sec([string]$name) { $o = @{ Name = $name; Rows = (New-Object System.Collections.ArrayList) }; [void]$s.Add($o); return $o }
    function Add-Row($sec, [string]$k, $v, [string]$lvl = '') { if ($null -ne $v -and [string]$v -ne '') { [void]$sec.Rows.Add(@{ K = $k; V = ([string]$v).Trim(); L = $lvl }) } }
    $flat = [ordered]@{}

    $g = Add-Sec 'Компьютер'
    try {
        $cs = Get-CimInstance Win32_ComputerSystem
        Add-Row $g 'Имя компьютера' $env:COMPUTERNAME; $flat['Имя'] = $env:COMPUTERNAME
        Add-Row $g 'Домен или рабочая группа' $(if ($cs.PartOfDomain) { 'домен ' + $cs.Domain } else { 'рабочая группа ' + $cs.Workgroup })
        Add-Row $g 'Производитель и модель' (([string]$cs.Manufacturer).Trim() + ' ' + ([string]$cs.Model).Trim()); $flat['Модель'] = (([string]$cs.Manufacturer).Trim() + ' ' + ([string]$cs.Model).Trim())
        Add-Row $g 'Пользователь' ($env:USERDOMAIN + '\' + $env:USERNAME)
    } catch {}
    try { $b = Get-CimInstance Win32_BIOS; $sn = ([string]$b.SerialNumber).Trim(); Add-Row $g 'Серийный номер' $sn; $flat['Серийный номер'] = $sn; Add-Row $g 'BIOS' ([string]$b.SMBIOSBIOSVersion + $(try { ' от ' + $b.ReleaseDate.ToString('dd.MM.yyyy') } catch { '' })) } catch {}
    try { $bb = Get-CimInstance Win32_BaseBoard; Add-Row $g 'Материнская плата' (([string]$bb.Manufacturer).Trim() + ' ' + ([string]$bb.Product).Trim() + $(if (([string]$bb.SerialNumber).Trim()) { ', S/N ' + ([string]$bb.SerialNumber).Trim() } else { '' })) } catch {}
    try { $uuid = [string](Get-CimInstance Win32_ComputerSystemProduct).UUID; Add-Row $g 'UUID' $uuid } catch {}
    try { $sb2 = Confirm-SecureBootUEFI -ErrorAction Stop; Add-Row $g 'Безопасная загрузка' $(if ($sb2) { 'включена' } else { 'выключена' }) } catch { Add-Row $g 'Безопасная загрузка' 'не поддерживается (BIOS) или нет прав' }
    try { $tpm = Get-CimInstance -Namespace root/cimv2/Security/MicrosoftTpm -ClassName Win32_Tpm -ErrorAction Stop; if ($tpm) { Add-Row $g 'TPM' ('версия ' + (([string]$tpm.SpecVersion) -split ',')[0] + $(if ($tpm.IsEnabled_InitialValue) { ', включён' } else { ', выключен' })) } else { Add-Row $g 'TPM' 'нет' } } catch {}

    $g = Add-Sec 'Процессор и память'
    try { $cpu = @(Get-CimInstance Win32_Processor)[0]; Add-Row $g 'Процессор' (([string]$cpu.Name).Trim()); Add-Row $g 'Ядра и потоки' ([string]$cpu.NumberOfCores + ' / ' + $cpu.NumberOfLogicalProcessors); $flat['Процессор'] = ([string]$cpu.Name).Trim() } catch {}
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory); $tot = [math]::Round((($mods | Measure-Object Capacity -Sum).Sum) / 1GB)
        Add-Row $g 'Оперативная память' ([string]$tot + ' ГБ'); $flat['ОЗУ, ГБ'] = $tot
        $slots = 0; try { $slots = [int](@(Get-CimInstance Win32_PhysicalMemoryArray)[0].MemoryDevices) } catch {}
        Add-Row $g 'Занято слотов' ([string]$mods.Count + $(if ($slots) { ' из ' + $slots } else { '' }))
        $i = 0; foreach ($m in $mods) { $i++; Add-Row $g ('Модуль ' + $i) ([string][math]::Round($m.Capacity / 1GB) + ' ГБ, ' + $(if ($m.ConfiguredClockSpeed) { [string]$m.ConfiguredClockSpeed + ' МГц, ' } else { '' }) + ([string]$m.Manufacturer).Trim() + ' ' + ([string]$m.PartNumber).Trim() + ', ' + [string]$m.DeviceLocator) }
    } catch {}

    $g = Add-Sec 'Диски'
    $dl = @()
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId)) {
            $lvl = 'ok'; if ([string]$d.HealthStatus -ne 'Healthy') { $lvl = 'bad' }
            $extra = ''
            try {
                $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($null -ne $rc.Wear) { $extra += ', износ ' + $rc.Wear + '%'; if ($rc.Wear -ge 80) { $lvl = 'warn' } }
                if ($rc.PowerOnHours) { $extra += ', наработка ' + $rc.PowerOnHours + ' ч' }
                if ($rc.Temperature) { $extra += ', ' + $rc.Temperature + ' °C' }
                if ($rc.ReadErrorsUncorrected -gt 0) { $extra += ', неисправимых ошибок чтения: ' + $rc.ReadErrorsUncorrected; $lvl = 'bad' }
            } catch {}
            $t = [string]$d.FriendlyName + ', ' + $d.MediaType + ' ' + $d.BusType + ', ' + [math]::Round($d.Size / 1GB) + ' ГБ, ' + $(if ($lvl -eq 'bad') { 'НЕИСПРАВЕН' } else { 'исправен' }) + $extra
            Add-Row $g ('Диск ' + $d.DeviceId) $t $lvl
            $dl += ([string]$d.FriendlyName + ' ' + [math]::Round($d.Size / 1GB) + ' ГБ')
        }
    } catch {}
    $flat['Диски'] = ($dl -join '; ')
    try { foreach ($v in @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and $_.DriveType -eq 'Fixed' })) { $pf = $v.AvailableFreeSpace / [math]::Max(1, $v.TotalSize); Add-Row $g ('Раздел ' + $v.Name.TrimEnd('\')) ([string][math]::Round($v.AvailableFreeSpace / 1GB, 1) + ' ГБ свободно из ' + [math]::Round($v.TotalSize / 1GB, 1) + ' ГБ') $(if ($pf -lt 0.1) { 'warn' } else { '' }) } } catch {}

    # 2.2: шифрование дисков и ключи восстановления
    $g = Add-Sec 'Шифрование BitLocker'
    try {
        $bl = @(Get-BitLockerInfo); $flat['BitLocker'] = (Format-BitLockerShort $bl); $global:PassportBl = $bl
        foreach ($v in $bl) {
            Add-Row $g ('Диск ' + $v.Drive) $v.Text $v.Lvl
            foreach ($k in @($v.Keys)) { if ($global:PassportBlKeys) { Add-Row $g ('Ключ восстановления ' + $v.Drive) ($k.Key + '   (ID ключа ' + $k.Id + ')') 'warn' } else { Add-Row $g ('ID ключа ' + $v.Drive) $k.Id } }
            if (-not $v.KeysRead -and $v.State -in 'on', 'paused', 'encrypting', 'waiting') { Add-Row $g ('Ключ восстановления ' + $v.Drive) 'виден только при запуске Supernova от имени администратора' 'warn' }
        }
        if (@($bl | Where-Object { @($_.Keys).Count }).Count -and $global:PassportBlKeys) { Add-Row $g 'Важно' 'Это ключ от данных компьютера: храните распечатку или файл отдельно от ПК, не пересылайте в мессенджерах.' 'warn' }
    } catch {}

    $g = Add-Sec 'Видео и мониторы'
    try { foreach ($v in @(Get-CimInstance Win32_VideoController)) { Add-Row $g 'Видеокарта' ([string]$v.Name + $(if ($v.AdapterRAM -gt 0) { ', ' + [math]::Round($v.AdapterRAM / 1GB, 1) + ' ГБ' } else { '' }) + ', драйвер ' + $v.DriverVersion) } } catch {}
    try {
        foreach ($m in @(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorID -ErrorAction Stop)) {
            $dec = { param($a) (($a | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ }) -join '').Trim() }
            Add-Row $g 'Монитор' ((& $dec $m.ManufacturerName) + ' ' + (& $dec $m.UserFriendlyName) + $(if ((& $dec $m.SerialNumberID)) { ', S/N ' + (& $dec $m.SerialNumberID) } else { '' }) + ', выпуск ' + $m.YearOfManufacture)
        }
    } catch {}

    $g = Add-Sec 'Windows и лицензия'
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        Add-Row $g 'Windows' ([string]$os.Caption + ', ' + $os.OSArchitecture); $flat['Windows'] = [string]$os.Caption
        $dv = ''; try { $dv = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name DisplayVersion -ErrorAction Stop).DisplayVersion } catch {}
        Add-Row $g 'Версия и сборка' (($dv + ' ' + $os.BuildNumber).Trim())
        Add-Row $g 'Установлена' $os.InstallDate.ToString('dd.MM.yyyy')
        Add-Row $g 'Последнее включение' $os.LastBootUpTime.ToString('dd.MM.yyyy HH:mm')
    } catch {}
    try {
        $k = Get-WindowsKeys
        if ($k['Активация']) { Add-Row $g 'Активация' $k['Активация'] $(if ($k['Активация'] -like 'не*') { 'warn' } else { 'ok' }); $flat['Активация'] = $k['Активация'] }
        if ($k['Ключ из BIOS (вшит производителем)']) { Add-Row $g 'Ключ в BIOS' $k['Ключ из BIOS (вшит производителем)'] }
        if ($k['Ключ установленной Windows']) { Add-Row $g 'Ключ Windows' $k['Ключ установленной Windows'] }
    } catch {}
    try {
        $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop | ForEach-Object { [string]$_.displayName })
        if ($av.Count) { Add-Row $g 'Антивирус' ($av -join ', ') }
    } catch {}
    try { $ofc = @(Get-InstalledPrograms | Where-Object { $_.Name -match '^Microsoft (Office|365)' -and $_.Name -notmatch 'Proof|Shared|MUI|Language|Click-to-Run' } | ForEach-Object { $_.Name }); if ($ofc.Count) { Add-Row $g 'Office' (($ofc | Select-Object -First 2) -join ', ') } } catch {}

    $g = Add-Sec 'Сеть'
    try {
        foreach ($n in @(Get-NetAdapter -Physical -ErrorAction Stop)) {
            $ip = ''; try { $ip = (@(Get-NetIPAddress -InterfaceIndex $n.ifIndex -AddressFamily IPv4 -ErrorAction Stop) | ForEach-Object { $_.IPAddress }) -join ', ' } catch {}
            Add-Row $g ([string]$n.Name) ([string]$n.InterfaceDescription + ', MAC ' + $n.MacAddress + $(if ($n.Status -eq 'Up') { ', ' + $n.LinkSpeed + $(if ($ip) { ', IP ' + $ip } else { '' }) } else { ', не подключён' }))
            if ($n.Status -eq 'Up' -and -not $flat['MAC']) { $flat['MAC'] = [string]$n.MacAddress; $flat['IP'] = $ip }
        }
    } catch {}

    $g = Add-Sec 'Прочее'
    try {
        $bat = @(Get-CimInstance Win32_Battery)
        if ($bat.Count) {
            $full = $null; $des = $null
            try { $full = @(Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop)[0].FullChargedCapacity; $des = @(Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData -ErrorAction Stop)[0].DesignedCapacity } catch {}
            if ($full -and $des) { $h = [int](100 * $full / $des); Add-Row $g 'Батарея' ('держит ' + $h + '% от новой') $(if ($h -lt 60) { 'warn' } else { '' }) } else { Add-Row $g 'Батарея' ('есть, заряд ' + $bat[0].EstimatedChargeRemaining + '%') }
        }
    } catch {}
    try { foreach ($p in @(Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object { $_.Name -notmatch 'PDF|XPS|OneNote|Fax|Факс' })) { Add-Row $g 'Принтер' ([string]$p.Name + $(if ($p.Default) { ' (по умолчанию)' } else { '' })) } } catch {}
    try {
        $certs = @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction Stop | Where-Object { $_.NotAfter -gt (Get-Date).AddYears(-1) })
        foreach ($c in $certs | Select-Object -First 6) { $cn = ([regex]::Match($c.Subject, 'CN=([^,]+)').Groups[1].Value); Add-Row $g 'Сертификат' ($cn + ', до ' + $c.NotAfter.ToString('dd.MM.yyyy')) $(if ($c.NotAfter -lt (Get-Date)) { 'bad' } elseif ($c.NotAfter -lt (Get-Date).AddDays(30)) { 'warn' } else { '' }) }
    } catch {}
    try { Add-Row $g 'Установлено программ' (@(Get-InstalledPrograms).Count) } catch {}
    return @{ Sections = $s; Flat = $flat }
}
function Invoke-PcPassport([string]$version, [string]$csvPath, [bool]$blKeys = $true) {
    $global:PassportBlKeys = $blKeys
    Emit 'Собираю паспорт компьютера...'
    $p = Get-PassportData
    $css = 'body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;margin:0;padding:24px}.c{background:#111513;border:1px solid #1E2622;border-radius:12px;padding:16px 22px;max-width:980px;margin:0 auto 14px}h1{color:#3DDC84;font-size:24px;margin:0 0 4px}h2{font-size:16px;color:#3DDC84;margin:0 0 10px}.s{color:#7F9A8B;font-size:13px}table{border-collapse:collapse;width:100%;table-layout:fixed}td{overflow-wrap:anywhere;word-break:break-word;padding:5px 8px;border-top:1px solid #1E2622;vertical-align:top;font-size:14px}td.k{color:#9FB5A8;width:230px}.ok{color:#3DDC84}.warn{color:#F5A524}.bad{color:#E5484D}@media print{body{background:#fff;color:#000}.c{background:#fff;border-color:#ccc}td.k{color:#444}h1,h2{color:#000}}'
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Паспорт ' + [System.Net.WebUtility]::HtmlEncode($env:COMPUTERNAME) + '</title><style>' + $css + '</style></head><body>')
    [void]$sb.Append('<div class="c"><h1>Паспорт компьютера ' + [System.Net.WebUtility]::HtmlEncode($env:COMPUTERNAME) + '</h1><div class="s">Составлен ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + ' программой Supernova ' + [System.Net.WebUtility]::HtmlEncode($version) + '. Можно распечатать (Ctrl+P).</div></div>')
    foreach ($sec in $p.Sections) {
        if ($sec.Rows.Count -eq 0) { continue }
        [void]$sb.Append('<div class="c"><h2>' + [System.Net.WebUtility]::HtmlEncode($sec.Name) + '</h2><table>')
        foreach ($r in $sec.Rows) { Emit ('  ' + $r.K + ': ' + $r.V); [void]$sb.Append('<tr><td class="k">' + [System.Net.WebUtility]::HtmlEncode($r.K) + '</td><td class="' + $r.L + '">' + [System.Net.WebUtility]::HtmlEncode($r.V) + '</td></tr>') }
        [void]$sb.Append('</table></div>')
    }
    [void]$sb.Append('</body></html>')
    $desk = [Environment]::GetFolderPath('Desktop')
    $f = Join-Path $desk ('Паспорт ПК ' + $env:COMPUTERNAME + ' ' + (Get-Date -Format 'yyyy-MM-dd') + '.html')
    [IO.File]::WriteAllText($f, $sb.ToString(), (New-Object System.Text.UTF8Encoding $false))
    Emit-Data ('PASSPORT|' + $f)
    $csvMsg = ''
    if ($csvPath) {
        try {
            $flat = $p.Flat; $flat['Дата'] = (Get-Date).ToString('dd.MM.yyyy')
            $cols = @('Имя', 'Модель', 'Серийный номер', 'Процессор', 'ОЗУ, ГБ', 'Диски', 'Windows', 'Активация', 'MAC', 'IP', 'Дата', 'BitLocker')
            $q = { param($v) '"' + ([string]$v).Replace('"', '""') + '"' }
            $line = ($cols | ForEach-Object { & $q $flat[$_] }) -join ';'
            $lines = @()
            if (Test-Path -LiteralPath $csvPath) {
                # Строка этого ПК заменяется, а не дублируется.
                $lines = @([IO.File]::ReadAllLines($csvPath, [Text.Encoding]::UTF8) | Where-Object { $_ -notlike ('"' + $env:COMPUTERNAME + '";*') })
            }
            if ($lines.Count -eq 0) { $lines = @(($cols | ForEach-Object { & $q $_ }) -join ';') }
            elseif ($lines[0] -notmatch 'BitLocker') { $lines[0] = ($cols | ForEach-Object { & $q $_ }) -join ';' }
            $lines += $line
            [IO.File]::WriteAllLines($csvPath, $lines, (New-Object System.Text.UTF8Encoding $true))
            $csvMsg = ' Строка добавлена в общий список: ' + $csvPath + ' (ПК в списке: ' + ($lines.Count - 1) + ').'
        } catch { $csvMsg = ' Общий список не обновлён: ' + $_.Exception.Message }
    }
    $blMsg = ''
    try { $nk = 0; foreach ($v in @($global:PassportBl)) { $nk += @($v.Keys).Count }; if ($nk -and $blKeys) { $sn = ''; try { $sn = [string]$p.Flat['Серийный номер'] } catch {}; [void](Save-BitLockerKeys $env:COMPUTERNAME $global:PassportBl $sn); $blMsg = ' В паспорте есть ключ восстановления BitLocker: храните его отдельно от этого ПК.' } } catch {}
    Verdict 'ok' ('Паспорт сохранён на Рабочем столе: ' + (Split-Path $f -Leaf) + '.' + $csvMsg + $blMsg)
}

# Самопроверка новых функций (вызывается из -SelfTest): ничего не меняет в системе, временные файлы удаляются.
function Test-NewFeatures {
    try {
        $p = Get-PassportData; $n = 0; foreach ($s in $p.Sections) { $n += $s.Rows.Count }
        Emit ('ST|паспорт: разделов ' + $p.Sections.Count + ', строк ' + $n + ', модель: ' + $p.Flat['Модель'] + ', S/N: ' + $p.Flat['Серийный номер'])
        if ($n -lt 12) { Emit ('STBAD|паспорт: слишком мало сведений (' + $n + ')') }
    } catch { Emit ('STBAD|паспорт: ' + $_.Exception.Message) }
    try { $k = Get-WindowsKeys; Emit ('ST|лицензия: ' + (@($k.Keys) -join ', ')) } catch { Emit ('STBAD|ключ Windows: ' + $_.Exception.Message) }
    try {
        $js = '{"roots":{"bookmark_bar":{"type":"folder","name":"Панель","children":[{"type":"url","name":"A & <b>","url":"https://a.kz/?x=1&y=2"},{"type":"folder","name":"Папка","children":[{"type":"url","name":"B","url":"https://b.kz"}]}]},"other":{"type":"folder","name":"Другие","children":[]}}}' | ConvertFrom-Json
        $h = ConvertTo-BookmarksHtml $js 'тест'
        if ($h -notmatch 'A &amp; &lt;b&gt;' -or $h -notmatch 'x=1&amp;y=2' -or $h -notmatch '<H3>Папка</H3>' -or $h -notmatch 'https://b.kz') { Emit 'STBAD|закладки: HTML собран неправильно' }
        $bp = @(Get-BrowserProfiles); $ok = 0
        foreach ($x in $bp) { $src = Join-Path $x.Dir 'Bookmarks'; if (Test-Path -LiteralPath $src) { $hh = ConvertTo-BookmarksHtml ([IO.File]::ReadAllText($src) | ConvertFrom-Json) 't'; if ($hh -match '<DL>') { $ok++ } } }
        Emit ('ST|закладки: профилей браузеров ' + $bp.Count + ', прочитано ' + $ok)
    } catch { Emit ('STBAD|закладки: ' + $_.Exception.Message) }
    try {
        $tzs = Get-KzTzState; $fr = @(Get-KkFontReport); $el = @(Get-WEdsList)
        $fok = @($fr | Where-Object { $_.State -eq 'ok' }).Count
        Emit ('ST|Казахстан: пояс ' + $tzs.Id + ' (UTC+' + $tzs.Off.TotalHours + ', KZ: ' + $tzs.Kz + '), казахская раскладка: ' + (Test-KkLayout) + ', шрифтов с казахскими буквами ' + $fok + ' из ' + $fr.Count + ', сроков ЭЦП: ' + $el.Count)
        if ($fr.Count -ne 7) { Emit 'STBAD|казахские шрифты: проверка не сработала' }
        if ($fok -eq 0) { Emit 'STBAD|казахские шрифты: ни в одном шрифте не нашлись казахские буквы (проверка сломана?)' }
    } catch { Emit ('STBAD|Казахстан (пояс, шрифты, ЭЦП): ' + $_.Exception.Message) }
    try { $pr = @(Get-InstalledPrograms); Emit ('ST|программ найдено: ' + $pr.Count); if ($pr.Count -lt 3) { Emit 'STBAD|список программ пуст' } } catch { Emit ('STBAD|программы: ' + $_.Exception.Message) }
    try { $f = Get-MoveFolders; foreach ($k in 'desktop', 'documents') { if (-not (Test-Path -LiteralPath $f[$k][1])) { Emit ('STBAD|переезд: нет папки ' + $f[$k][1]) } } } catch { Emit ('STBAD|папки: ' + $_.Exception.Message) }
    Test-Features22
    Test-Features319
    Test-PrinterFw
    # Не в %TEMP%: очистка временных файлов (своя или чужая), запущенная в это же время, удалила бы папку теста.
    $tmp = Join-Path $env:SUPERNOVA_ROOT ('Supernova\selftest\swtest_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        # Копирование папок: robocopy в пределах TEMP.
        $a = Join-Path $tmp 'src\sub'; [void](New-Item -ItemType Directory -Force -Path $a)
        [IO.File]::WriteAllText((Join-Path $a 'файл.txt'), 'тест')
        $r = Invoke-Tool 'robocopy.exe' @((Join-Path $tmp 'src'), (Join-Path $tmp 'dst'), '/E', '/R:1', '/W:1', '/XJ', '/MT:8', '/NFL', '/NDL', '/NP', '/NJH')
        if ($r.Code -ge 8 -or -not (Test-Path -LiteralPath (Join-Path $tmp 'dst\sub\файл.txt'))) { Emit ('STBAD|robocopy: код ' + $r.Code) }
        # Сохранение для переезда (ключ, закладки, список программ) во временную папку.
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Invoke-MoveSave $tmp 'key,browsers,apps'
        $d = @(Get-ChildItem -LiteralPath $tmp -Directory -Filter 'Supernova-*')[0]
        if (-not $d) { Emit 'STBAD|переезд: папка копии не создана' }
        else {
            foreach ($f in 'syswell-move.json', 'Ключ Windows.txt', 'Программы.txt', 'Прочитай меня.txt') { if (-not (Test-Path -LiteralPath (Join-Path $d.FullName $f))) { Emit ('STBAD|переезд: нет файла ' + $f) } }
            $man = [IO.File]::ReadAllText((Join-Path $d.FullName 'syswell-move.json')) | ConvertFrom-Json
            Emit ('ST|переезд, сохранение: ' + (@($man.saved) -join ', ') + ' за ' + $sw.ElapsedMilliseconds + ' мс')
        }
    } catch { Emit ('STBAD|переезд: ' + $_.Exception.Message) }
    finally { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction Stop } catch {} }
}

# ==================== 2.2: BitLocker, сброс браузера, реклама Windows, журнал отмены ====================

# --- Журнал «Отменить за сегодня»: изменения, которые не откатывает точка восстановления
#     (профили браузеров, приложения Магазина), и все изменения, если точку создать не удалось. ---
function Get-UndoJournalDir([datetime]$day = (Get-Date)) { return (Join-Path $env:SUPERNOVA_ROOT ('Supernova\undo\' + $day.ToString('yyyy-MM-dd'))) }
function Add-UndoJournal([string]$title, [string]$code) {
    if (-not $code -or -not $code.Trim()) { return }
    try {
        $d = Get-UndoJournalDir; [void](New-Item -ItemType Directory -Force -Path $d -ErrorAction Stop)
        $f = Join-Path $d ((Get-Date).ToString('HHmmss_fff') + '.json')
        $o = [ordered]@{ title = $title; time = (Get-Date).ToString('HH:mm'); code = $code }
        [IO.File]::WriteAllText($f, ($o | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding $false))
    } catch { Emit ('Журнал отмены не записан: ' + $_.Exception.Message) }
}
function Get-UndoJournal([datetime]$day = (Get-Date)) {
    $d = Get-UndoJournalDir $day
    if (-not (Test-Path -LiteralPath $d)) { return @() }
    $r = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        try { $j = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json; $r += , @{ File = $f.FullName; Title = [string]$j.title; Time = [string]$j.time; Code = [string]$j.code } } catch {}
    }
    return $r
}
# Отменяет записи журнала за сегодня, новые первыми. Возвращает число отменённых записей.
function Invoke-UndoJournal {
    $n = 0
    foreach ($e in @(Get-UndoJournal)) {
        Emit ('Отменяю: ' + $e.Title + ' (' + $e.Time + ')')
        try { $out = & ([scriptblock]::Create($e.Code)) 2>&1; foreach ($l in @($out)) { if ($null -ne $l -and [string]$l) { Emit ('  ' + [string]$l) } }; $n++ }
        catch { Emit ('  Не получилось: ' + $_.Exception.Message) }
        try { Move-Item -LiteralPath $e.File -Destination ($e.File + '.done') -Force -ErrorAction Stop } catch {}
    }
    return $n
}
function ConvertTo-PsLiteral($v) {
    if ($null -eq $v) { return '$null' }
    if ($v -is [byte[]]) { return '([byte[]](' + (($v | ForEach-Object { [string]$_ }) -join ',') + '))' }
    if ($v -is [string[]]) { return '@(' + (($v | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" }) -join ',') + ')' }
    if ($v -is [int] -or $v -is [long] -or $v -is [uint32] -or $v -is [uint64]) { return [string]$v }
    return "'" + ([string]$v).Replace("'", "''") + "'"
}
# Записывает значение реестра и возвращает строку PowerShell, которая вернёт прежнее состояние.
function Set-RegWithUndo([string]$path, [string]$name, $value, [string]$kind = 'DWord') {
    $undo = ''
    $had = $false; $old = $null; $oldKind = 'DWord'
    try {
        $k = Get-Item -LiteralPath $path -ErrorAction Stop
        if (@($k.GetValueNames()) -contains $name) { $had = $true; $old = $k.GetValue($name, $null, 'DoNotExpandEnvironmentNames'); $oldKind = [string]$k.GetValueKind($name) }
    } catch {}
    $pq = "'" + $path.Replace("'", "''") + "'"; $nq = "'" + $name.Replace("'", "''") + "'"
    if ($had) { $undo = 'Set-ItemProperty -LiteralPath ' + $pq + ' -Name ' + $nq + ' -Value ' + (ConvertTo-PsLiteral $old) + ' -Type ' + $oldKind + ' -ErrorAction SilentlyContinue' }
    else { $undo = 'Remove-ItemProperty -LiteralPath ' + $pq + ' -Name ' + $nq + ' -ErrorAction SilentlyContinue' }
    if ($had -and [string]$old -eq [string]$value) { return '' }
    if (-not (Test-Path -LiteralPath $path)) { [void](New-Item -Path $path -Force -ErrorAction Stop) }
    New-ItemProperty -LiteralPath $path -Name $name -Value $value -PropertyType $kind -Force -ErrorAction Stop | Out-Null
    return $undo
}

# ------------------------------------------------------------------------------------
#  BitLocker: состояние шифрования и ключи восстановления
# ------------------------------------------------------------------------------------
function Get-BitLockerInfo {
    # Возвращает список дисков: Drive, State (on, off, encrypting, decrypting, paused, waiting, none, unknown), Text, Lvl, Keys (@{ Id; Key }), KeysRead.
    $list = New-Object System.Collections.ArrayList
    $vols = $null
    if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) { try { $vols = @(Get-BitLockerVolume -ErrorAction Stop) } catch { $vols = $null } }
    if ($vols) {
        foreach ($v in @($vols | Sort-Object MountPoint)) {
            $mp = ([string]$v.MountPoint).TrimEnd('\')
            if ($mp -notmatch '^[A-Za-z]:$') { continue }
            $vs = [string]$v.VolumeStatus; $ps = [string]$v.ProtectionStatus; $pct = [double]$v.EncryptionPercentage
            $keys = @(); foreach ($kp in @($v.KeyProtector)) { if ([string]$kp.KeyProtectorType -eq 'RecoveryPassword' -and [string]$kp.RecoveryPassword) { $keys += , @{ Id = ([string]$kp.KeyProtectorId).Trim('{', '}'); Key = [string]$kp.RecoveryPassword } } }
            $kinds = @($v.KeyProtector | ForEach-Object { [string]$_.KeyProtectorType } | Select-Object -Unique)
            $st = 'unknown'; $lvl = ''
            switch -Wildcard ($vs) {
                'FullyDecrypted' { $st = 'off' }
                'FullyEncrypted' { if ($ps -eq 'On') { $st = 'on' } elseif ($kinds.Count -eq 0 -or ($kinds.Count -eq 1 -and $kinds[0] -eq 'Tpm')) { $st = 'waiting' } else { $st = 'paused' } }
                'EncryptionInProgress' { $st = 'encrypting' }
                'EncryptionPaused' { $st = 'encrypting' }
                'DecryptionInProgress' { $st = 'decrypting' }
                'DecryptionPaused' { $st = 'decrypting' }
            }
            $m = ''; if ([string]$v.EncryptionMethod -and [string]$v.EncryptionMethod -ne 'None') { $m = ' (' + [string]$v.EncryptionMethod + ')' }
            switch ($st) {
                'on' { $t = 'зашифрован' + $m + ', защита включена'; $lvl = 'ok' }
                'off' { $t = 'не зашифрован' }
                'paused' { $t = 'зашифрован' + $m + ', но защита приостановлена (ключ хранится открыто, включите защиту)'; $lvl = 'warn' }
                'waiting' { $t = 'шифрование устройства ожидает активации: данные зашифрованы, но ключ ещё нигде не сохранён'; $lvl = 'warn' }
                'encrypting' { $t = 'идёт шифрование: ' + [math]::Round($pct) + '%'; $lvl = 'warn' }
                'decrypting' { $t = 'идёт расшифровка: ' + [math]::Round($pct) + '%'; $lvl = 'warn' }
                default { $t = 'состояние: ' + $vs + ', защита ' + $ps }
            }
            if ($st -in 'on', 'paused', 'encrypting' -and $keys.Count -eq 0) { $t += '. Ключа восстановления (48 цифр) нет: если ПК попросит ключ, данные не вернуть'; $lvl = 'bad' }
            [void]$list.Add(@{ Drive = $mp; State = $st; Text = $t; Lvl = $lvl; Keys = $keys; KeysRead = $true; Pct = $pct })
        }
        return $list
    }
    # Без прав администратора: состояние видно через свойства диска в Проводнике, ключи - нет.
    try {
        $sh = New-Object -ComObject Shell.Application
        $pc = $sh.NameSpace(17)
        foreach ($d in @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' })) {
            $mp = $d.Name.TrimEnd('\')
            $p = $null; try { $p = $pc.ParseName($d.Name).ExtendedProperty('System.Volume.BitLockerProtection') } catch {}
            if ($null -eq $p) { continue }
            $st = 'unknown'; $lvl = ''
            switch ([int]$p) { 1 { $st = 'on' } 3 { $st = 'encrypting' } 5 { $st = 'paused' } 6 { $st = 'on' } 2 { $st = 'off' } 4 { $st = 'decrypting' } 8 { $st = 'waiting' } 0 { $st = 'none' } }
            switch ($st) {
                'on' { $t = 'зашифрован, защита включена'; $lvl = 'ok' }
                'off' { $t = 'не зашифрован' }
                'paused' { $t = 'зашифрован, защита приостановлена'; $lvl = 'warn' }
                'waiting' { $t = 'шифрование устройства ожидает активации'; $lvl = 'warn' }
                'encrypting' { $t = 'идёт шифрование'; $lvl = 'warn' }
                'decrypting' { $t = 'идёт расшифровка'; $lvl = 'warn' }
                'none' { $t = 'BitLocker не поддерживается' }
                default { $t = 'состояние неизвестно (' + $p + ')' }
            }
            [void]$list.Add(@{ Drive = $mp; State = $st; Text = $t; Lvl = $lvl; Keys = @(); KeysRead = $false; Pct = -1 })
        }
    } catch {}
    return $list
}
function Format-BitLockerShort($bl) {
    $parts = @(); foreach ($v in @($bl)) { $parts += ($v.Drive + ' ' + $(switch ($v.State) { 'on' { 'зашифрован' } 'off' { 'нет' } 'paused' { 'приостановлен' } 'waiting' { 'ожидает активации' } 'encrypting' { 'шифруется' } 'decrypting' { 'расшифровывается' } default { [string]$v.State } }) + $(if (@($v.Keys).Count) { ', ключ есть' } elseif ($v.State -in 'on', 'paused', 'encrypting' -and $v.KeysRead) { ', КЛЮЧА НЕТ' } else { '' })) }
    if (-not $parts.Count) { return 'нет данных' }
    return ($parts -join '; ')
}
# Хранилище ключей на этом ПК (на главном ПК сюда попадают ключи со всех обслуженных ПК).
function Get-BitLockerStorePath { return (Join-Path $env:SUPERNOVA_ROOT 'Supernova\Ключи BitLocker\Ключи BitLocker.csv') }
function Save-BitLockerKeys([string]$pc, $bl, [string]$serial = '', [string]$path = '') {
    if (-not $path) { $path = Get-BitLockerStorePath }
    $rows = @(); foreach ($v in @($bl)) { foreach ($k in @($v.Keys)) { $rows += , @($pc, $v.Drive, $k.Id, $k.Key, $serial) } }
    if (-not $rows.Count) { return 0 }
    $q = { param($s) '"' + ([string]$s).Replace('"', '""') + '"' }
    $head = (@('Компьютер', 'Диск', 'ID ключа', 'Ключ восстановления', 'Серийный номер', 'Сохранён') | ForEach-Object { & $q $_ }) -join ';'
    $dir = Split-Path $path; [void](New-Item -ItemType Directory -Force -Path $dir)
    $lines = @()
    if (Test-Path -LiteralPath $path) { $lines = @([IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8) | Select-Object -Skip 1) }
    foreach ($r in $rows) { $lines = @($lines | Where-Object { $_ -notlike ('*"' + $r[2] + '"*') }) }
    foreach ($r in $rows) { $lines += ((@($r[0], $r[1], $r[2], $r[3], $r[4], (Get-Date).ToString('dd.MM.yyyy HH:mm')) | ForEach-Object { & $q $_ }) -join ';') }
    [IO.File]::WriteAllLines($path, [string[]](@($head) + @($lines | Sort-Object)), (New-Object System.Text.UTF8Encoding $true))
    # Файл с ключами - только для текущего пользователя, SYSTEM и администраторов.
    try { [void](& icacls.exe $dir /inheritance:r /grant:r ('*S-1-5-18:(OI)(CI)F') ('*S-1-5-32-544:(OI)(CI)F') ($env:USERDOMAIN + '\' + $env:USERNAME + ':(OI)(CI)F') 2>&1) } catch {}
    return $rows.Count
}
function Invoke-BitLockerCheck([string]$saveDir = '') {
    $global:Worst = 0
    Emit 'Проверка шифрования дисков BitLocker. Ничего не меняется.'
    $bl = @(Get-BitLockerInfo)
    if (-not $bl.Count) { Verdict 'info' 'Не удалось узнать состояние BitLocker: на этой версии Windows (например, Home без шифрования устройства) его может не быть.'; return }
    foreach ($v in $bl) { Mark $(if ($v.Lvl -eq 'bad') { 'bad' } elseif ($v.Lvl -eq 'warn') { 'warn' } elseif ($v.Lvl -eq 'ok') { 'ok' } else { 'info' }) ('Диск ' + $v.Drive + ': ' + $v.Text) }
    $enc = @($bl | Where-Object { $_.State -in 'on', 'paused', 'encrypting', 'waiting' })
    if (-not $enc.Count) { Verdict 'ok' 'Диски не зашифрованы BitLocker: ключ восстановления не нужен.'; return }
    if (-not @($bl | Where-Object { $_.KeysRead }).Count) { Verdict 'warn' 'Диски зашифрованы. Чтобы увидеть и сохранить ключ восстановления, запустите проверку от имени администратора.'; return }
    $n = 0; foreach ($v in $bl) { $n += @($v.Keys).Count }
    if (-not $n) { Verdict 'bad' 'Диск зашифрован, но ключа восстановления нет. Если Windows однажды попросит ключ (после обновления BIOS или замены деталей), данные будут потеряны. Добавьте ключ: Параметры - Конфиденциальность и защита - Шифрование устройства, или manage-bde -protectors -add C: -RecoveryPassword.'; return }
    $serial = ''; try { $serial = ([string](Get-CimInstance Win32_BIOS).SerialNumber).Trim() } catch {}
    $saved = Save-BitLockerKeys $env:COMPUTERNAME $bl $serial
    Emit ('Ключи сохранены в хранилище Supernova на этом ПК: ' + (Get-BitLockerStorePath))
    if (-not $saveDir) { $saveDir = [Environment]::GetFolderPath('Desktop') }
    $f = Join-Path $saveDir ('Ключ BitLocker ' + $env:COMPUTERNAME + '.txt')
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('Ключи восстановления BitLocker компьютера ' + $env:COMPUTERNAME + $(if ($serial) { ' (S/N ' + $serial + ')' } else { '' }))
    [void]$sb.AppendLine('Сохранены ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + ' программой Supernova.')
    [void]$sb.AppendLine('')
    foreach ($v in $bl) { foreach ($k in @($v.Keys)) { [void]$sb.AppendLine('Диск ' + $v.Drive + '   ID ключа: ' + $k.Id); [void]$sb.AppendLine('Ключ восстановления: ' + $k.Key); [void]$sb.AppendLine('') } }
    [void]$sb.AppendLine('Если при включении ПК синий экран просит ключ BitLocker, найдите строку с таким же ID ключа (первые 8 знаков показаны на экране) и введите 48 цифр.')
    [void]$sb.AppendLine('Храните этот файл НЕ на этом компьютере: распечатайте его или перенесите на флешку, затем удалите с Рабочего стола.')
    try { [IO.File]::WriteAllText($f, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true)); Emit-Data ('BLKEY|' + $f) } catch { Emit ('Файл с ключом не сохранён: ' + $_.Exception.Message); $f = '' }
    $msg = 'Ключей восстановления: ' + $saved + '.'
    if ($f) { $msg += ' Файл «' + (Split-Path $f -Leaf) + '» на Рабочем столе: распечатайте его или перенесите на флешку и удалите с этого ПК.' }
    if ($global:Worst -ge 1) { Verdict 'warn' ($msg + ' Есть замечания по шифрованию, смотрите журнал.') } else { Verdict 'ok' $msg }
}
# Для сетевого обслуживания: файл с ключами для главного ПК (читают только SYSTEM и администраторы).
function Invoke-BitLockerExport([string]$path) {
    try {
        $bl = @(Get-BitLockerInfo)
        $o = [ordered]@{ pc = $env:COMPUTERNAME; serial = ''; time = (Get-Date).ToString('dd.MM.yyyy HH:mm'); vols = @($bl | ForEach-Object { [ordered]@{ d = $_.Drive; s = $_.State; t = $_.Text; keys = @($_.Keys | ForEach-Object { [ordered]@{ id = $_.Id; key = $_.Key } }) } }) }
        try { $o.serial = ([string](Get-CimInstance Win32_BIOS).SerialNumber).Trim() } catch {}
        [IO.File]::WriteAllText($path, ($o | ConvertTo-Json -Depth 6 -Compress), (New-Object System.Text.UTF8Encoding $false))
        try { [void](& icacls.exe $path /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' 2>&1) } catch {}
        Emit ('BitLocker: ' + (Format-BitLockerShort $bl))
    } catch { Emit ('BitLocker: ' + $_.Exception.Message) }
}
# Главный ПК: ключи из папки отчёта ПК переносятся в хранилище, файл в папке отчёта удаляется.
function Import-BitLockerReport([string]$dest) {
    $f = Join-Path $dest 'bitlocker.json'
    if (-not (Test-Path -LiteralPath $f)) { return '' }
    try {
        $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json
        $bl = @(); foreach ($v in @($j.vols)) { $bl += , @{ Drive = [string]$v.d; State = [string]$v.s; Text = [string]$v.t; KeysRead = $true; Keys = @(@($v.keys) | Where-Object { $_ } | ForEach-Object { @{ Id = [string]$_.id; Key = [string]$_.key } }) } }
        [void](Save-BitLockerKeys ([string]$j.pc) $bl ([string]$j.serial))
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        return (Format-BitLockerShort $bl)
    } catch { return ('ошибка: ' + $_.Exception.Message) }
}

# ------------------------------------------------------------------------------------
#  Сброс браузера: стартовые страницы, поиск, навязанные расширения и ярлыки
# ------------------------------------------------------------------------------------
$global:BrResetDefs = @(
    @{ Id = 'chrome'; Name = 'Google Chrome'; Data = 'Google\Chrome\User Data'; Proc = @('chrome'); Exe = @('Google\Chrome\Application\chrome.exe'); Pol = 'SOFTWARE\Policies\Google\Chrome'; Ext = @('SOFTWARE\Google\Chrome\Extensions', 'SOFTWARE\WOW6432Node\Google\Chrome\Extensions') },
    @{ Id = 'edge'; Name = 'Microsoft Edge'; Data = 'Microsoft\Edge\User Data'; Proc = @('msedge'); Exe = @('Microsoft\Edge\Application\msedge.exe'); Pol = 'SOFTWARE\Policies\Microsoft\Edge'; Ext = @('SOFTWARE\Microsoft\Edge\Extensions', 'SOFTWARE\WOW6432Node\Microsoft\Edge\Extensions') },
    @{ Id = 'yandex'; Name = 'Яндекс Браузер'; Data = 'Yandex\YandexBrowser\User Data'; Proc = @('browser'); Exe = @('Yandex\YandexBrowser\Application\browser.exe'); Pol = 'SOFTWARE\Policies\YandexBrowser'; Ext = @('SOFTWARE\Yandex\YandexBrowser\Extensions', 'SOFTWARE\WOW6432Node\Yandex\YandexBrowser\Extensions') }
)
# Магазины расширений: всё, что установлено не из них (и не самим браузером), считается навязанным.
$global:BrStoreUrls = '(?i)^https://(clients2\.google\.com/service/update2/crx|edge\.microsoft\.com/extensionwebstorebase/|[\w\.-]*yandex\.(ru|net|kz|com)/|[\w\.-]*\.yandex\.net/|extension-updates\.opera\.com/|[\w\.-]*opera\.com/)'
$global:BrPolicyValues = @('HomepageLocation', 'HomepageIsNewTabPage', 'RestoreOnStartup', 'NewTabPageLocation', 'ExtensionSettings', 'DefaultSearchProviderEnabled', 'DefaultSearchProviderName', 'DefaultSearchProviderKeyword', 'DefaultSearchProviderSearchURL', 'DefaultSearchProviderSuggestURL', 'DefaultSearchProviderIconURL', 'DefaultSearchProviderEncodings', 'DefaultSearchProviderNewTabURL', 'DefaultSearchProviderImageURL')
$global:BrPolicyKeys = @('ExtensionInstallForcelist', 'RestoreOnStartupURLs', 'ExtensionInstallSources')

# JSON настроек браузера: словари .NET (регистр ключей и пустые ключи сохраняются, в отличие от ConvertFrom-Json).
function Read-JsonDict([string]$path) {
    $t = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    if ($PSVersionTable.PSVersion.Major -ge 6) { return ($t | ConvertFrom-Json -AsHashtable -Depth 1000) }
    Add-Type -AssemblyName System.Web.Extensions
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue; $js.RecursionLimit = 1000
    return $js.DeserializeObject($t)
}
function Write-JsonDict([string]$path, $obj) {
    if ($PSVersionTable.PSVersion.Major -ge 6) { $t = $obj | ConvertTo-Json -Depth 100 -Compress }
    else { Add-Type -AssemblyName System.Web.Extensions; $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue; $js.RecursionLimit = 1000; $t = $js.Serialize($obj) }
    [IO.File]::WriteAllText($path, $t, (New-Object System.Text.UTF8Encoding $false))
}
function Get-DictPath($d, [string]$dotted) {
    $cur = $d
    foreach ($p in $dotted.Split('.')) { if ($cur -is [System.Collections.IDictionary] -and $cur.ContainsKey($p)) { $cur = $cur[$p] } else { return $null } }
    return $cur
}
function Remove-DictPath($d, [string]$dotted) {
    $parts = $dotted.Split('.'); $cur = $d
    for ($i = 0; $i -lt $parts.Count - 1; $i++) { if ($cur -is [System.Collections.IDictionary] -and $cur.ContainsKey($parts[$i])) { $cur = $cur[$parts[$i]] } else { return $false } }
    if ($cur -is [System.Collections.IDictionary] -and $cur.ContainsKey($parts[-1])) { [void]$cur.Remove($parts[-1]); return $true }
    return $false
}
# Чистит один профиль (папка с Preferences). Возвращает список изменений. $dry - только посмотреть.
function Reset-BrowserProfile([string]$dir, [bool]$dry = $false) {
    $changes = New-Object System.Collections.ArrayList
    $files = @('Preferences', 'Secure Preferences') | ForEach-Object { Join-Path $dir $_ } | Where-Object { Test-Path -LiteralPath $_ }
    $docs = @{}; foreach ($f in $files) { try { $docs[$f] = Read-JsonDict $f } catch { [void]$changes.Add('не прочитан ' + (Split-Path $f -Leaf) + ': ' + $_.Exception.Message) } }
    if (-not $docs.Count) { return $changes }
    $removeIds = New-Object System.Collections.ArrayList
    # Расширения: оставляем установленные из магазина, встроенные и корпоративные; остальные - навязанные.
    foreach ($f in @($docs.Keys)) {
        $set = Get-DictPath $docs[$f] 'extensions.settings'
        if (-not ($set -is [System.Collections.IDictionary])) { continue }
        foreach ($id in @($set.Keys)) {
            $e = $set[$id]; if (-not ($e -is [System.Collections.IDictionary])) { continue }
            $loc = 0; try { $loc = [int]$e['location'] } catch {}
            if ($loc -in 5, 10, 7, 9) { continue }
            $name = ''; $upd = ''
            $man = $e['manifest']; if ($man -is [System.Collections.IDictionary]) { $name = [string]$man['name']; $upd = [string]$man['update_url'] }
            $ver = ''; if ($man -is [System.Collections.IDictionary]) { $ver = [string]$man['version'] }
            $mf = $null; $edir = Join-Path $dir ('Extensions\' + $id)
            if (-not $upd -or -not $name) {
                try { $mf = @(Get-ChildItem -LiteralPath $edir -Directory -ErrorAction Stop | Sort-Object LastWriteTime -Descending)[0]; if ($mf) { $mj = [IO.File]::ReadAllText((Join-Path $mf.FullName 'manifest.json')) | ConvertFrom-Json; if (-not $upd) { $upd = [string]$mj.update_url }; if (-not $name) { $name = [string]$mj.name } } } catch {}
            }
            if ($name -like '__MSG_*') { $name = '' }
            if ([bool]$e['was_installed_by_default'] -or [bool]$e['was_installed_by_oem']) { continue }
            $bad = $false; $why = ''
            if ($loc -in 2, 3, 6) { $bad = $true; $why = 'установлено другой программой' }
            elseif ($loc -in 4, 8) { $bad = $true; $why = 'загружено из папки, не из магазина' }
            elseif ($loc -eq 1 -and $upd -and $upd -notmatch $global:BrStoreUrls) { $bad = $true; $why = 'обновляется не из магазина: ' + $upd }
            elseif ($loc -eq 1 -and -not $upd -and (Test-Path -LiteralPath $edir)) { $bad = $true; $why = 'установлено не из магазина' }
            if ($bad -and -not $removeIds.Contains($id)) { [void]$removeIds.Add($id); [void]$changes.Add('расширение ' + $(if ($name) { '«' + $name + '» ' } else { '' }) + '(' + $id + '): ' + $why) }
        }
    }
    # Стартовые страницы, домашняя страница, поиск.
    $startSet = $false
    foreach ($f in @($docs.Keys)) {
        $d = $docs[$f]
        $urls = @(Get-DictPath $d 'session.startup_urls' | Where-Object { $_ })
        $ros = Get-DictPath $d 'session.restore_on_startup'
        if ($urls.Count -or ($null -ne $ros -and [int]$ros -eq 4)) { if (-not $startSet) { [void]$changes.Add('стартовые страницы: ' + $(if ($urls.Count) { ($urls | Select-Object -First 3) -join ', ' } else { 'заданы' }) + ' -> как при установке') }; $startSet = $true }
        $hp = [string](Get-DictPath $d 'homepage')
        if ($hp -and $hp -notmatch '^(chrome|edge|browser)://') { [void]$changes.Add('домашняя страница: ' + $hp + ' -> как при установке') }
        $sp = Get-DictPath $d 'default_search_provider_data.template_url_data'
        if ($sp -is [System.Collections.IDictionary] -and [string]$sp['url']) { [void]$changes.Add('поиск по умолчанию: ' + [string]$sp['short_name'] + ' (' + ([string]$sp['url']).Split('?')[0] + ') -> как при установке') }
    }
    if ($dry) { return $changes }
    $paths = @('session.startup_urls', 'homepage', 'homepage_is_newtabpage', 'default_search_provider_data', 'default_search_provider', 'pinned_tabs')
    foreach ($f in @($docs.Keys)) {
        $d = $docs[$f]; $ch = $false
        $ros = Get-DictPath $d 'session.restore_on_startup'
        if ($null -ne $ros -and [int]$ros -eq 4) { if (Remove-DictPath $d 'session.restore_on_startup') { $ch = $true } }
        foreach ($p in $paths) { if (Remove-DictPath $d $p) { $ch = $true } }
        foreach ($id in $removeIds) { if (Remove-DictPath $d ('extensions.settings.' + $id)) { $ch = $true } }
        # Подписи (MAC) убранных значений: без них браузер принимает значения по умолчанию молча.
        $macs = Get-DictPath $d 'protection.macs'
        if ($macs -is [System.Collections.IDictionary]) {
            foreach ($p in @('session.restore_on_startup', 'session.startup_urls', 'homepage', 'homepage_is_newtabpage', 'default_search_provider_data.template_url_data', 'pinned_tabs')) { if ($p -ne 'session.restore_on_startup' -or ($null -ne $ros -and [int]$ros -eq 4)) { if (Remove-DictPath $macs $p) { $ch = $true } } }
            foreach ($id in $removeIds) { if (Remove-DictPath $macs ('extensions.settings.' + $id)) { $ch = $true } }
        }
        if ($ch) { Write-JsonDict $f $d }
    }
    foreach ($id in $removeIds) { $edir = Join-Path $dir ('Extensions\' + $id); if (Test-Path -LiteralPath $edir) { try { Remove-Item -LiteralPath $edir -Recurse -Force -ErrorAction Stop } catch {} } }
    return $changes
}
function Get-BrowserShortcuts {
    $dirs = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'), [Environment]::GetFolderPath('StartMenu'), [Environment]::GetFolderPath('CommonStartMenu'), (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch'))
    $r = @()
    try { $sh = New-Object -ComObject WScript.Shell } catch { return $r }
    foreach ($d in $dirs) {
        if (-not $d -or -not (Test-Path -LiteralPath $d)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter '*.lnk' -Recurse -File -ErrorAction SilentlyContinue)) {
            try { $l = $sh.CreateShortcut($f.FullName); $r += , @{ Path = $f.FullName; Name = $f.BaseName; Target = [string]$l.TargetPath; Args = [string]$l.Arguments; Lnk = $l } } catch {}
        }
    }
    return $r
}
function Get-CleanBrowserArgs([string]$a) {
    # Оставляем только выбор профиля; адреса сайтов и подгрузка расширений из папок убираются.
    $keep = @([regex]::Matches($a, '--profile-directory=("[^"]*"|\S+)') | ForEach-Object { $_.Value })
    return ($keep -join ' ')
}
function Invoke-BrowserReset([string]$which = 'all', [bool]$dry = $false) {
    $global:Worst = 0
    $defs = @($global:BrResetDefs | Where-Object { $which -eq 'all' -or ($which -split ',') -contains $_.Id })
    $present = @($defs | Where-Object { Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA $_.Data) })
    if (-not $present.Count) { Verdict 'info' 'Chrome, Edge и Яндекс Браузер на этом ПК не найдены (для текущего пользователя).'; return }
    Emit ('Браузеры: ' + (($present | ForEach-Object { $_.Name }) -join ', ') + $(if ($dry) { '. Пробный прогон: ничего не меняется.' } else { '' }))
    $inDomain = $false; try { $inDomain = [bool](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch {}
    $bk = Join-Path $env:SUPERNOVA_ROOT ('Supernova\backup\browsers\' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))
    if (-not $dry) { [void](New-Item -ItemType Directory -Force -Path $bk) }
    $undo = New-Object System.Collections.Generic.List[string]
    $total = 0
    foreach ($b in $present) {
        Emit ''; Emit ('===== ' + $b.Name + ' =====')
        $running = @(Get-Process -Name $b.Proc -ErrorAction SilentlyContinue)
        if ($running.Count -and -not $dry) { Emit 'Закрываю браузер (открытые вкладки можно вернуть через Журнал, Ctrl+H)...'; $running | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 2 }
        $n = 0
        # 1. Настройки-политики, которые закрепляют стартовую страницу, поиск и расширения (их ставят рекламные программы).
        foreach ($root in 'HKLM:\', 'HKCU:\') {
            $pk = $root + $b.Pol
            if (-not (Test-Path -LiteralPath $pk)) { continue }
            $found = @()
            try { $it = Get-Item -LiteralPath $pk; foreach ($v in $global:BrPolicyValues) { if (@($it.GetValueNames()) -contains $v) { $found += ($v + ' = ' + [string]$it.GetValue($v)) } } } catch {}
            foreach ($sk in $global:BrPolicyKeys) { if (Test-Path -LiteralPath ($pk + '\' + $sk)) { $vals = @((Get-Item -LiteralPath ($pk + '\' + $sk)).GetValueNames() | ForEach-Object { [string](Get-Item -LiteralPath ($pk + '\' + $sk)).GetValue($_) }); if ($vals.Count) { $found += ($sk + ': ' + (($vals | Select-Object -First 3) -join ', ')) } } }
            if (-not $found.Count) { continue }
            foreach ($x in $found) { Emit ('  Закреплено настройкой (' + $root.TrimEnd(':\') + '): ' + $x) }
            if ($inDomain) { Mark 'warn' 'Компьютер в домене: эти настройки могла задать организация, Supernova их не трогает. Обратитесь к администратору сети.'; continue }
            if ($root -eq 'HKLM:\' -and -not $IsAdmin) { Mark 'warn' 'Чтобы убрать эти настройки, запустите Supernova от имени администратора.'; continue }
            if ($dry) { $n += $found.Count; continue }
            $reg = Join-Path $bk ($b.Id + '_policy_' + $root.Substring(0, 4) + '.reg')
            [void](& reg.exe export ($root.Substring(0, 4) + '\' + $b.Pol) $reg /y 2>&1)
            try {
                $it = Get-Item -LiteralPath $pk
                foreach ($v in $global:BrPolicyValues) { if (@($it.GetValueNames()) -contains $v) { Remove-ItemProperty -LiteralPath $pk -Name $v -ErrorAction Stop } }
                foreach ($sk in $global:BrPolicyKeys) { if (Test-Path -LiteralPath ($pk + '\' + $sk)) { Remove-Item -LiteralPath ($pk + '\' + $sk) -Recurse -Force -ErrorAction Stop } }
                $undo.Add("& reg.exe import '" + $reg.Replace("'", "''") + "' 2>`$null | Out-Null")
                Mark 'ok' ('Закреплённые настройки убраны (' + $found.Count + ').'); $n += $found.Count
            } catch { Mark 'warn' ('Не все настройки удалось убрать: ' + $_.Exception.Message) }
        }
        # 2. Расширения, которые другие программы прописали в реестре или в папке External Extensions.
        $ei = 0
        foreach ($ek in $b.Ext) {
            $ei++
            foreach ($root in 'HKLM:\', 'HKCU:\') {
                $p = $root + $ek
                if (-not (Test-Path -LiteralPath $p)) { continue }
                $subs = @(Get-ChildItem -LiteralPath $p -ErrorAction SilentlyContinue)
                if (-not $subs.Count) { continue }
                Emit ('  Расширения, прописанные программами (' + $root.TrimEnd(':\') + '): ' + (($subs | ForEach-Object { $_.PSChildName }) -join ', '))
                if ($root -eq 'HKLM:\' -and -not $IsAdmin) { Mark 'warn' 'Чтобы убрать их, запустите Supernova от имени администратора.'; continue }
                if ($dry) { $n += $subs.Count; continue }
                $reg = Join-Path $bk ($b.Id + '_ext_' + $root.Substring(0, 4) + '_' + $ei + '.reg')
                [void](& reg.exe export ($root.Substring(0, 4) + '\' + $ek) $reg /y 2>&1)
                foreach ($s in $subs) { try { Remove-Item -LiteralPath $s.PSPath -Recurse -Force -ErrorAction Stop; $n++ } catch {} }
                $undo.Add("& reg.exe import '" + $reg.Replace("'", "''") + "' 2>`$null | Out-Null")
            }
        }
        $ud = Join-Path (Join-Path $env:LOCALAPPDATA $b.Data) 'External Extensions'
        if (Test-Path -LiteralPath $ud) {
            $js = @(Get-ChildItem -LiteralPath $ud -Filter '*.json' -File -ErrorAction SilentlyContinue)
            if ($js.Count) {
                Emit ('  Расширения из папки External Extensions: ' + (($js | ForEach-Object { $_.BaseName }) -join ', ')); $n += $js.Count
                if (-not $dry) { $to = Join-Path $bk ($b.Id + '_External Extensions'); [void](New-Item -ItemType Directory -Force -Path $to); foreach ($j in $js) { Move-Item -LiteralPath $j.FullName -Destination $to -Force -ErrorAction SilentlyContinue }; $undo.Add("Copy-Item -Path '" + ($to + '\*').Replace("'", "''") + "' -Destination '" + $ud.Replace("'", "''") + "' -Force -ErrorAction SilentlyContinue") }
            }
        }
        # 3. Профили: стартовые страницы, домашняя страница, поиск, расширения не из магазина.
        $root = Join-Path $env:LOCALAPPDATA $b.Data
        $profs = @(); foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })) { if (Test-Path -LiteralPath (Join-Path $d.FullName 'Preferences')) { $profs += $d } }
        foreach ($pr in $profs) {
            if (-not $dry) {
                $to = Join-Path $bk ($b.Id + '\' + $pr.Name); [void](New-Item -ItemType Directory -Force -Path $to)
                foreach ($fn in 'Preferences', 'Secure Preferences') { $src = Join-Path $pr.FullName $fn; if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination $to -Force } }
                $undo.Add("Get-Process -Name '" + $b.Proc[0] + "' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1; Copy-Item -Path '" + ($to + '\*').Replace("'", "''") + "' -Destination '" + $pr.FullName.Replace("'", "''") + "' -Force -ErrorAction SilentlyContinue")
            }
            $ch = @(Reset-BrowserProfile $pr.FullName $dry)
            foreach ($c in $ch) { Emit ('  Профиль «' + $pr.Name + '»: ' + $c) }
            $n += $ch.Count
        }
        # 4. Ярлыки браузера с адресом сайта или подгрузкой расширения в строке запуска.
        foreach ($s in @(Get-BrowserShortcuts)) {
            $isB = ($b.Exe | Where-Object { $s.Target -like ('*\' + $_) }).Count -gt 0
            if (-not $isB) { continue }
            $clean = Get-CleanBrowserArgs $s.Args
            if ($s.Args.Trim() -eq $clean) { continue }
            Emit ('  Ярлык «' + $s.Name + '»: в строке запуска было «' + $s.Args + '»'); $n++
            if ($dry) { continue }
            try { $undo.Add("`$l = (New-Object -ComObject WScript.Shell).CreateShortcut('" + $s.Path.Replace("'", "''") + "'); `$l.Arguments = '" + $s.Args.Replace("'", "''") + "'; `$l.Save()"); $s.Lnk.Arguments = $clean; $s.Lnk.Save() } catch { Mark 'warn' ('Ярлык не исправлен: ' + $_.Exception.Message) }
        }
        if ($n -eq 0) { Mark 'ok' 'Ничего навязанного не найдено.' } elseif (-not $dry) { Mark 'ok' ('Исправлено: ' + $n + '.') } else { Mark 'warn' ('Будет исправлено: ' + $n + '.') }
        $total += $n
    }
    if ($dry) { if ($total) { Verdict 'warn' ('Найдено навязанных настроек и расширений: ' + $total + '. Нажмите «Сбросить браузер», чтобы убрать их.') } else { Verdict 'ok' 'Браузеры в порядке: навязанных стартовых страниц, поиска и расширений нет.' }; return }
    if ($undo.Count) {
        $code = (@($undo) | Select-Object -Unique) -join "`n"
        Undo $code
        Add-UndoJournal 'сброс браузера' $code
        Emit ('Резервная копия прежних настроек: ' + $bk)
    } else { try { Remove-Item -LiteralPath $bk -Recurse -Force -ErrorAction SilentlyContinue } catch {} }
    if ($total -eq 0) { Verdict 'ok' 'Браузеры уже в порядке: навязанных стартовых страниц, поиска и расширений не нашлось.' }
    elseif ($global:Worst -ge 1) { Verdict 'warn' ('Исправлено: ' + $total + '. Часть настроек осталась, смотрите журнал.') }
    else { Verdict 'ok' ('Браузер возвращён к обычным настройкам (исправлено: ' + $total + '). Закладки, пароли и история сохранены. Если браузер спросит про сброс настроек, согласитесь.') }
}

# ------------------------------------------------------------------------------------
#  Реклама и мусор Windows: предустановленные игры, реклама в «Пуске», советы, Copilot, Recall
# ------------------------------------------------------------------------------------
$global:DebloatApps = @(
    @('Microsoft.MicrosoftSolitaireCollection', 'Solitaire Collection (игры с рекламой)'), @('king.com.*', 'игры King (Candy Crush и др.)'),
    @('*CandyCrush*', 'Candy Crush'), @('*BubbleWitch*', 'Bubble Witch'), @('*MarchofEmpires*', 'March of Empires'), @('*HiddenCity*', 'Hidden City'),
    @('*DisneyMagicKingdoms*', 'Disney Magic Kingdoms'), @('*Asphalt8Airborne*', 'Asphalt 8'), @('*FarmVille*', 'FarmVille'), @('*RoyalRevolt*', 'Royal Revolt'),
    @('Microsoft.MicrosoftOfficeHub', 'реклама Office («Microsoft 365»)'), @('Microsoft.Getstarted', '«Советы»'), @('Microsoft.BingNews', 'Новости (Bing)'),
    @('Microsoft.549981C3F5F10', 'Кортана'), @('Microsoft.MixedReality.Portal', 'Портал смешанной реальности'), @('Clipchamp.Clipchamp', 'Clipchamp (реклама видеоредактора)')
)
$global:DebloatAiApps = @(@('Microsoft.Copilot', 'Copilot'), @('Microsoft.Windows.Ai.Copilot.Provider', 'Copilot (поставщик)'))
function Get-DebloatTweaks([string]$opts) {
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    $t = @()
    if ($opts -match 'a') {
        $t += , @($cdm, 'SilentInstalledAppsEnabled', 0, 'тихая установка игр и рекламных приложений')
        $t += , @($cdm, 'PreInstalledAppsEnabled', 0, 'предложенные приложения')
        $t += , @($cdm, 'OemPreInstalledAppsEnabled', 0, 'приложения производителя ПК')
        $t += , @($cdm, 'SystemPaneSuggestionsEnabled', 0, 'реклама в «Пуске»')
        $t += , @($cdm, 'SubscribedContent-338388Enabled', 0, 'предложения в «Пуске»')
        $t += , @($adv, 'Start_IrisRecommendations', 0, 'рекомендации в «Пуске» (Windows 11)')
        $t += , @($adv, 'Start_AccountNotifications', 0, 'уведомления учётной записи в «Пуске»')
        $t += , @($adv, 'ShowSyncProviderNotifications', 0, 'реклама OneDrive и Microsoft 365 в Проводнике')
        $t += , @($cdm, 'RotatingLockScreenOverlayEnabled', 0, 'реклама на экране блокировки')
        $t += , @($cdm, 'SubscribedContent-338387Enabled', 0, 'факты и подсказки на экране блокировки')
        $t += , @('HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', 0, 'рекламный идентификатор')
        $t += , @('HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings', 'IsDynamicSearchBoxEnabled', 0, 'картинки и новости в поиске')
        if ($IsAdmin) { $t += , @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent', 'DisableWindowsConsumerFeatures', 1, 'установка рекламных приложений для новых пользователей') }
    }
    if ($opts -match 't') {
        $t += , @($cdm, 'SoftLandingEnabled', 0, 'советы и подсказки Windows')
        $t += , @($cdm, 'SubscribedContent-338389Enabled', 0, 'советы при работе с Windows')
        $t += , @($cdm, 'SubscribedContent-310093Enabled', 0, 'экран «Добро пожаловать» после обновлений')
        $t += , @($cdm, 'SubscribedContent-353694Enabled', 0, 'предложения в Параметрах')
        $t += , @($cdm, 'SubscribedContent-353696Enabled', 0, 'предложения в Параметрах')
        $t += , @($cdm, 'SubscribedContent-338393Enabled', 0, 'предложения в Параметрах')
        $t += , @('HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement', 'ScoobeSystemSettingEnabled', 0, '«Давайте завершим настройку устройства»')
        $t += , @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy', 'TailoredExperiencesWithDiagnosticDataEnabled', 0, 'персональные советы и реклама по диагностическим данным')
    }
    if ($opts -match 'c') {
        $t += , @('HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 1, 'Copilot в Windows')
        $t += , @($adv, 'ShowCopilotButton', 0, 'кнопка Copilot на панели задач')
        if ($IsAdmin) { $t += , @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 1, 'Copilot для всех пользователей') }
    }
    if ($opts -match 'r') {
        $t += , @('HKCU:\Software\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 1, 'Recall (снимки экрана для поиска)')
        if ($IsAdmin) { $t += , @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 1, 'Recall для всех пользователей'); $t += , @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'AllowRecallEnablement', 0, 'включение Recall') }
    }
    return $t
}
function Get-DebloatAppList([string]$opts) {
    $defs = @(); if ($opts -match 'a') { $defs += $global:DebloatApps }; if ($opts -match 'c') { $defs += $global:DebloatAiApps }
    $found = @(); $seen = @{}
    foreach ($d in $defs) { foreach ($p in @(Get-AppxPackage -Name $d[0] -ErrorAction SilentlyContinue)) { if (-not $seen.ContainsKey($p.PackageFullName) -and -not $p.NonRemovable) { $seen[$p.PackageFullName] = 1; $found += , @{ Pkg = $p; Title = $d[1] } } } }
    return $found
}
# opts: a - приложения и реклама, t - советы, c - Copilot, r - Recall. dry - только показать.
function Invoke-Debloat([string]$opts = 'at', [bool]$dry = $false) {
    $global:Worst = 0
    Emit $(if ($dry) { 'Поиск рекламы и лишних приложений Windows: только чтение, ничего не меняется.' } else { 'Убираю рекламу и лишние приложения Windows. Всё можно вернуть кнопкой «Отменить изменения за сегодня».' })
    $undo = New-Object System.Collections.Generic.List[string]
    $nApps = 0; $nSet = 0
    $apps = @(Get-DebloatAppList $opts)
    if ($apps.Count) {
        Emit ''; Emit ('Приложения (' + $apps.Count + '):')
        foreach ($a in $apps) {
            $p = $a.Pkg
            if ($dry) { Mark 'warn' ($a.Title + ' - ' + $p.Name); $nApps++; continue }
            $fam = $p.PackageFamilyName; $nm = $p.Name
            try {
                Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop
                $undo.Add("foreach (`$q in @(Get-AppxPackage -AllUsers -Name '" + $nm + "' -ErrorAction SilentlyContinue)) { try { Add-AppxPackage -DisableDevelopmentMode -Register (Join-Path `$q.InstallLocation 'AppxManifest.xml') -ErrorAction Stop } catch {} }; if (-not (Get-AppxPackage -Name '" + $nm + "' -ErrorAction SilentlyContinue)) { 'Приложение " + $nm + " вернуть не удалось: установите его из Microsoft Store.' }")
                Mark 'ok' ('Удалено: ' + $a.Title); $nApps++
            } catch { Mark 'warn' ('Не удалено: ' + $a.Title + ' - ' + $_.Exception.Message) }
        }
    } else { Emit ''; Mark 'ok' 'Рекламных игр и лишних приложений не найдено.' }
    Emit ''; Emit 'Реклама, советы и предложения:'
    foreach ($tw in @(Get-DebloatTweaks $opts)) {
        $cur = $null; try { $cur = (Get-ItemProperty -LiteralPath $tw[0] -Name $tw[1] -ErrorAction Stop).($tw[1]) } catch {}
        if ($null -ne $cur -and [int]$cur -eq [int]$tw[2]) { continue }
        if ($dry) { Mark 'warn' ('включено: ' + $tw[3]); $nSet++; continue }
        try { $u = Set-RegWithUndo $tw[0] $tw[1] $tw[2]; if ($u) { $undo.Add($u) }; Mark 'ok' ('выключено: ' + $tw[3]); $nSet++ } catch { Mark 'warn' ('не выключено: ' + $tw[3] + ' - ' + $_.Exception.Message) }
    }
    if ($opts -match 'r') {
        $f = $null; try { $f = Get-WindowsOptionalFeature -Online -FeatureName 'Recall' -ErrorAction Stop } catch {}
        if ($f -and [string]$f.State -eq 'Enabled') {
            if ($dry) { Mark 'warn' 'Компонент Recall установлен' ; $nSet++ }
            elseif (-not $IsAdmin) { Mark 'warn' 'Чтобы удалить компонент Recall, нужны права администратора.' }
            else { try { [void](Disable-WindowsOptionalFeature -Online -FeatureName 'Recall' -NoRestart -ErrorAction Stop); $undo.Add("Enable-WindowsOptionalFeature -Online -FeatureName 'Recall' -NoRestart -ErrorAction SilentlyContinue | Out-Null"); Mark 'ok' 'Компонент Recall выключен (окончательно после перезагрузки).'; $nSet++ } catch { Mark 'warn' ('Recall: ' + $_.Exception.Message) } }
        } elseif ($f) { Mark 'ok' 'Компонент Recall выключен.' }
    }
    if ($nSet -eq 0 -and $opts -notmatch 'r') { Mark 'ok' 'Реклама и советы уже выключены.' }
    if ($dry) {
        if ($nApps + $nSet) { Verdict 'warn' ('Найдено: приложений ' + $nApps + ', рекламных настроек ' + $nSet + '. Нажмите «Убрать рекламу и мусор», чтобы выключить их.') } else { Verdict 'ok' 'Реклама и лишние приложения Windows не найдены.' }
        return
    }
    if ($undo.Count) {
        $undo.Add('Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue')
        $code = @($undo) -join "`n"
        Undo $code; Add-UndoJournal 'реклама и лишние приложения Windows' $code
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    }
    if ($nApps + $nSet -eq 0) { Verdict 'ok' 'Реклама и лишние приложения уже убраны, менять нечего.' }
    elseif ($global:Worst -ge 1) { Verdict 'warn' ('Удалено приложений: ' + $nApps + ', выключено рекламы и советов: ' + $nSet + '. Часть не получилась, смотрите журнал.') }
    else { Verdict 'ok' ('Удалено приложений: ' + $nApps + ', выключено рекламы и советов: ' + $nSet + '. Вернуть всё: «Отменить изменения за сегодня».') }
}

# Самопроверка 2.2: ничего не меняет в системе (браузер и реестр проверяются на временных копиях).
function Test-Features22 {
    try { $bl = @(Get-BitLockerInfo); Emit ('ST|BitLocker: ' + (Format-BitLockerShort $bl) + $(if (@($bl | Where-Object { $_.KeysRead }).Count) { ' (ключи читаются)' } else { ' (без ключей: нужны права администратора)' })) } catch { Emit ('STBAD|BitLocker: ' + $_.Exception.Message) }
    $tmp = Join-Path $env:SUPERNOVA_ROOT ('Supernova\selftest\sw22_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $st = Join-Path $tmp 'store.csv'
        $fake = @(@{ Drive = 'C:'; State = 'on'; Keys = @(@{ Id = 'AAAA-1111'; Key = '111111-222222-333333-444444-555555-666666-777777-888888' }) })
        [void](New-Item -ItemType Directory -Force -Path $tmp)
        [void](Save-BitLockerKeys 'ТЕСТ-ПК' $fake 'SN1' $st); [void](Save-BitLockerKeys 'ТЕСТ-ПК' $fake 'SN1' $st)
        $ll = @([IO.File]::ReadAllLines($st, [Text.Encoding]::UTF8))
        if ($ll.Count -ne 2 -or $ll[1] -notmatch '111111-222222') { Emit ('STBAD|ключи BitLocker: хранилище записано неправильно (' + $ll.Count + ' строк)') } else { Emit 'ST|ключи BitLocker: хранилище ok' }
        # Профиль браузера с навязанными настройками.
        $pd = Join-Path $tmp 'Default'; [void](New-Item -ItemType Directory -Force -Path (Join-Path $pd 'Extensions\badbadbadbadbadbadbadbadbadbadba\1.0'))
        [IO.File]::WriteAllText((Join-Path $pd 'Extensions\badbadbadbadbadbadbadbadbadbadba\1.0\manifest.json'), '{"name":"Search Helper","version":"1.0","update_url":"https://ads.example.com/upd"}')
        $pref = '{"homepage":"http://ads.example.com","homepage_is_newtabpage":false,"session":{"restore_on_startup":4,"startup_urls":["http://ads.example.com/start"]},"default_search_provider_data":{"template_url_data":{"short_name":"AdSearch","url":"http://ads.example.com/s?q={searchTerms}"}},"Case":1,"case":2,"":{"x":"пусто"},"extensions":{"settings":{"badbadbadbadbadbadbadbadbadbadba":{"location":1,"manifest":{"name":"Search Helper"}},"goodgoodgoodgoodgoodgoodgoodgood":{"location":1,"manifest":{"name":"AdBlock","update_url":"https://clients2.google.com/service/update2/crx"}},"compcompcompcompcompcompcompcomp":{"location":5}}},"bookmark_bar":{"show_on_all_tabs":true},"title":"Тест ü"}'
        [IO.File]::WriteAllText((Join-Path $pd 'Preferences'), $pref, (New-Object System.Text.UTF8Encoding $false))
        [IO.File]::WriteAllText((Join-Path $pd 'Secure Preferences'), '{"protection":{"macs":{"homepage":"AB","session":{"startup_urls":"CD","restore_on_startup":"EF"},"extensions":{"settings":{"badbadbadbadbadbadbadbadbadbadba":"11","goodgoodgoodgoodgoodgoodgoodgood":"22"}}},"super_mac":"X"}}', (New-Object System.Text.UTF8Encoding $false))
        $dryCh = @(Reset-BrowserProfile $pd $true)
        $ch = @(Reset-BrowserProfile $pd $false)
        $d = Read-JsonDict (Join-Path $pd 'Preferences'); $s = Read-JsonDict (Join-Path $pd 'Secure Preferences')
        $bad = @()
        if ($dryCh.Count -ne 4) { $bad += 'пробный прогон нашёл ' + $dryCh.Count + ' из 4' }
        if ($d.ContainsKey('homepage') -or (Get-DictPath $d 'session.startup_urls') -or (Get-DictPath $d 'default_search_provider_data')) { $bad += 'стартовая страница или поиск не сброшены' }
        if (Get-DictPath $d 'extensions.settings.badbadbadbadbadbadbadbadbadbadba') { $bad += 'навязанное расширение осталось' }
        if (-not (Get-DictPath $d 'extensions.settings.goodgoodgoodgoodgoodgoodgoodgood') -or -not (Get-DictPath $d 'extensions.settings.compcompcompcompcompcompcompcomp')) { $bad += 'удалено нужное расширение' }
        if ([int]$d['Case'] -ne 1 -or [int]$d['case'] -ne 2 -or [string]$d['title'] -ne 'Тест ü' -or -not $d['bookmark_bar']['show_on_all_tabs']) { $bad += 'испорчены другие настройки' }
        if ((Get-DictPath $s 'protection.macs.homepage') -or (Get-DictPath $s 'protection.macs.extensions.settings.badbadbadbadbadbadbadbadbadbadba') -or -not (Get-DictPath $s 'protection.macs.extensions.settings.goodgoodgoodgoodgoodgoodgoodgood')) { $bad += 'подписи настроек обработаны неправильно' }
        if (Test-Path -LiteralPath (Join-Path $pd 'Extensions\badbadbadbadbadbadbadbadbadbadba')) { $bad += 'папка расширения не удалена' }
        if ((Get-CleanBrowserArgs '--profile-directory="Profile 1" http://ads.example.com --load-extension=C:\x') -ne '--profile-directory="Profile 1"') { $bad += 'ярлык: адрес не убран' }
        if ($bad.Count) { Emit ('STBAD|сброс браузера: ' + ($bad -join '; ')) } else { Emit ('ST|сброс браузера на тестовом профиле: ok (' + $ch.Count + ' исправлений)') }
        # Ярлыки удалённых программ: мёртвые убираются, живые и сайты остаются, отмена возвращает.
        try {
            $sd = Join-Path $tmp 'sc\Game'; [void](New-Item -ItemType Directory -Force -Path $sd)
            $real = Join-Path $tmp 'real.exe'; [IO.File]::WriteAllText($real, 'x')
            $wsh = New-Object -ComObject WScript.Shell
            $l1 = $wsh.CreateShortcut((Join-Path $sd 'dead.lnk')); $l1.TargetPath = 'C:\SupernovaNoSuchDir\game.exe'; $l1.Save()
            $l2 = $wsh.CreateShortcut((Join-Path $tmp 'sc\live.lnk')); $l2.TargetPath = $real; $l2.Save()
            [IO.File]::WriteAllText((Join-Path $tmp 'sc\site.url'), "[InternetShortcut]`r`nURL=https://example.com/`r`n")
            [IO.File]::WriteAllText((Join-Path $tmp 'sc\Запустить игру.url'), "[InternetShortcut]`r`nURL=swnosuchproto9://launch/1`r`nIconFile=C:\SupernovaNoSuchDir\game.ico`r`n")
            $fs = New-Object 'System.Collections.Generic.HashSet[string]'; [void]$fs.Add('10')
            [IO.File]::WriteAllText((Join-Path $tmp 'sc\steamgame.url'), "[InternetShortcut]`r`nURL=steam://rungameid/999999999`r`n")
            $bad = @()
            if (-not (Get-DeadShortcutReason (Join-Path $tmp 'sc\steamgame.url') @{ Ids = $fs } $wsh)) { $bad += 'удалённая игра Steam не найдена' }
            [void]$fs.Add('999999999')
            if (Get-DeadShortcutReason (Join-Path $tmp 'sc\steamgame.url') @{ Ids = $fs } $wsh) { $bad += 'установленная игра Steam считается удалённой' }
            Remove-Item -LiteralPath (Join-Path $tmp 'sc\steamgame.url') -Force
            $u = New-Object System.Collections.Generic.List[string]
            $r = Remove-DeadShortcuts (Join-Path $tmp 'scbak') $u @(@{ P = (Join-Path $tmp 'sc'); Deep = $true; Adm = $false })
            if ($r.Removed -ne 2) { $bad += 'убрано ' + $r.Removed + ' из 2' }
            if (-not (Test-Path -LiteralPath (Join-Path $tmp 'sc\live.lnk')) -or -not (Test-Path -LiteralPath (Join-Path $tmp 'sc\site.url'))) { $bad += 'убран живой ярлык' }
            if (Test-Path -LiteralPath $sd) { $bad += 'пустая папка в «Пуске» осталась' }
            & ([scriptblock]::Create($u -join "`n"))
            if (-not (Test-Path -LiteralPath (Join-Path $sd 'dead.lnk')) -or -not (Test-Path -LiteralPath (Join-Path $tmp 'sc\Запустить игру.url'))) { $bad += 'отмена не вернула ярлыки' }
            if ($bad.Count) { Emit ('STBAD|ярлыки удалённых программ: ' + ($bad -join '; ')) } else { Emit 'ST|ярлыки удалённых программ: ok' }
        } catch { Emit ('STBAD|ярлыки удалённых программ: ' + $_.Exception.Message) }
        # Нет сетевого драйвера: ключи оборудования, распознавание сетевых устройств, поиск .inf на флешке.
        try {
            $bad = @()
            if ((Get-NetHwKey 'PCI\VEN_10ec&DEV_8168&SUBSYS_86771043&REV_15') -ne 'VEN_10EC&DEV_8168') { $bad += 'ключ PCI' }
            if ((Get-NetHwKey 'USB\VID_0BDA&PID_8179&REV_0000') -ne 'VID_0BDA&PID_8179') { $bad += 'ключ USB' }
            if (-not (Test-NetLikeDevice 'Контроллер' '' @('PCI\VEN_8086&DEV_15B8&CC_020000'))) { $bad += 'PCI-класс 02 не распознан' }
            if (-not (Test-NetLikeDevice 'Ethernet Controller' '' @())) { $bad += 'имя Ethernet не распознано' }
            if (Test-NetLikeDevice 'PCI Simple Communications Controller' '' @('PCI\VEN_8086&DEV_A13A&CC_078000')) { $bad += 'не сетевое устройство принято за сетевое' }
            $dd = Join-Path $tmp 'usb\drv\lan'; [void](New-Item -ItemType Directory -Force -Path $dd)
            [IO.File]::WriteAllText((Join-Path $dd 'rt640x64.inf'), "[Manufacturer]`r`n%Realtek%=Realtek,NTamd64`r`n[Realtek.NTamd64]`r`n%RTL8168.DeviceDesc%=RTL8168.ndi, PCI\VEN_10EC&DEV_8168`r`n")
            [IO.File]::WriteAllText((Join-Path $dd 'other.inf'), "[Manufacturer]`r`n%X%=X`r`n[X]`r`n%D%=D, PCI\VEN_1234&DEV_5678`r`n")
            $fi = @(Find-OfflineNetInfs @('VEN_10EC&DEV_8168') @((Join-Path $tmp 'usb')))
            if ($fi.Count -ne 1 -or $fi[0] -notlike '*rt640x64.inf') { $bad += 'поиск драйвера на флешке нашёл ' + $fi.Count }
            $fake = '<table><tr id="11111111-2222-3333-4444-555555555555_R1"><td id="11111111-2222-3333-4444-555555555555_C1_R1">Realtek - Net - 10.1</td><td id="11111111-2222-3333-4444-555555555555_C2_R1">Windows 10 and later drivers</td><td id="11111111-2222-3333-4444-555555555555_C3_R1">Drivers</td><td id="11111111-2222-3333-4444-555555555555_C4_R1">5/1/2023</td><td id="11111111-2222-3333-4444-555555555555_C5_R1">10.1</td><td id="11111111-2222-3333-4444-555555555555_C6_R1">1.5 MB</td></tr><tr id="66666666-2222-3333-4444-555555555555_R2"><td id="66666666-2222-3333-4444-555555555555_C1_R2">Realtek - Net - 10.2</td><td id="66666666-2222-3333-4444-555555555555_C2_R2">Windows 11 Client, version 22H2 and later, Servicing Drivers</td><td id="66666666-2222-3333-4444-555555555555_C4_R2">9/12/2024</td><td id="66666666-2222-3333-4444-555555555555_C6_R2">1.6 MB</td></tr></table>'
            $sel0 = Select-CatalogDriver (ConvertFrom-CatalogSearch $fake)
            if (-not $sel0 -or $sel0.Id -ne '66666666-2222-3333-4444-555555555555') { $bad += 'разбор каталога Microsoft' }
            # Живой каталог (если есть интернет): находим драйвер Realtek и ссылку на файл, без скачивания.
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
                $h0 = [string](Invoke-WebRequest -Uri ('https://www.catalog.update.microsoft.com/Search.aspx?q=' + [Uri]::EscapeDataString('PCI\VEN_10EC&DEV_8168')) -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop).Content
                $b0 = Select-CatalogDriver (ConvertFrom-CatalogSearch $h0)
                if (-not $b0) { $bad += 'каталог Microsoft: драйвер Realtek не найден' }
                else {
                    $u0 = Get-CatalogDownloadUrl $b0.Id
                    if (-not $u0) { $bad += 'каталог Microsoft: нет ссылки на файл' }
                    else {
                        # Скачиваем и распаковываем этот один драйвер (несколько МБ), как это делает кнопка.
                        $cab0 = Join-Path $tmp ('rt' + [IO.Path]::GetExtension(([Uri]$u0).AbsolutePath)); $ex0 = Join-Path $tmp 'rtx'; [void](New-Item -ItemType Directory -Force -Path $ex0)
                        Invoke-WebRequest -Uri $u0 -OutFile $cab0 -UseBasicParsing -TimeoutSec 300 -ErrorAction Stop
                        [void](Invoke-Tool 'expand.exe' @('-F:*', $cab0, $ex0))
                        $inf0 = @(Get-ChildItem -LiteralPath $ex0 -Filter '*.inf' -Recurse -File -ErrorAction SilentlyContinue)
                        $m0 = @($inf0 | Where-Object { Get-InfMatchKeys ([IO.File]::ReadAllText($_.FullName)) @('VEN_10EC&DEV_8168') })
                        if (-not $m0.Count) { $bad += 'каталог Microsoft: в скачанном драйвере нет .inf для RTL8168 (' + $inf0.Count + ' inf)' }
                        Emit ('ST|каталог Microsoft: ' + $b0.Title + ' ' + $b0.Date.ToString('yyyy-MM-dd') + ', скачан ' + [int]((Get-Item $cab0).Length / 1KB) + ' КБ, inf: ' + $inf0.Count)
                    }
                }
            } catch { Emit ('ST|каталог Microsoft недоступен: ' + $_.Exception.Message) }
            $np0 = Get-NetDriverProblem
            if ($np0.Kind -notin @('ok', 'nodriver', 'disabled', 'noadapter')) { $bad += 'проверка адаптеров вернула ' + $np0.Kind }
            if ($bad.Count) { Emit ('STBAD|сетевой драйвер без интернета: ' + ($bad -join '; ')) } else { Emit ('ST|сетевой драйвер без интернета: ok (на этом ПК: ' + $np0.Kind + ')') }
        } catch { Emit ('STBAD|сетевой драйвер без интернета: ' + $_.Exception.Message) }
        # Синхронизация времени: останавливаем службу (как на ПК, где она гаснет сама) и проверяем,
        # что Invoke-TimeSync поднимает её, держит запущенной и сверяет часы.
        try {
            Stop-Service -Name w32time -Force -ErrorAction SilentlyContinue
            $ts0 = [Diagnostics.Stopwatch]::StartNew(); Invoke-TimeSync; $ts0.Stop()
            Start-Sleep -Seconds 3
            $sv = Get-Service -Name w32time -ErrorAction Stop
            $ht = Get-HttpUtcTime
            $hd = if ($ht) { [int][math]::Abs(((Get-Date).ToUniversalTime() - $ht).TotalSeconds) } else { -1 }
            $msg = 'синхронизация времени: служба ' + $sv.Status + ', запуск ' + $sv.StartType + ', ' + [int]$ts0.Elapsed.TotalSeconds + ' сек, расхождение с HTTP ' + $hd + ' сек'
            if ([string]$sv.Status -ne 'Running' -or [string]$sv.StartType -ne 'Automatic') { Emit ('STBAD|' + $msg) } else { Emit ('ST|' + $msg) }
        } catch { Emit ('STBAD|синхронизация времени: ' + $_.Exception.Message) }
        # Отмена значений реестра: на тестовом разделе HKCU.
        $rk = 'HKCU:\Software\Supernova\selftest22'
        [void](New-Item -Path $rk -Force); New-ItemProperty -LiteralPath $rk -Name 'Was' -Value 5 -PropertyType DWord -Force | Out-Null
        $u1 = Set-RegWithUndo $rk 'Was' 0; $u2 = Set-RegWithUndo $rk 'New' 1
        & ([scriptblock]::Create($u1 + "`n" + $u2))
        $p = Get-ItemProperty -LiteralPath $rk
        if ([int]$p.Was -ne 5 -or $null -ne $p.New) { Emit 'STBAD|отмена изменений реестра не вернула прежние значения' } else { Emit 'ST|отмена изменений реестра: ok' }
        Remove-Item -LiteralPath $rk -Recurse -Force -ErrorAction SilentlyContinue
        $tw = @(Get-DebloatTweaks 'atcr'); $ap = @(Get-DebloatAppList 'ac')
        Emit ('ST|реклама Windows: настроек ' + $tw.Count + ', найдено лишних приложений ' + $ap.Count + ': ' + ((@($ap | ForEach-Object { $_.Title }) | Select-Object -First 6) -join ', '))
        foreach ($x in $tw) { if (-not ($x[0] -match '^HK(CU|LM):\\') -or -not $x[1]) { Emit ('STBAD|реклама Windows: неверная настройка ' + $x[1]) } }
        foreach ($x in @(Get-UndoJournal)) { if (-not $x.Code) { Emit 'STBAD|журнал отмены: пустая запись' } }
        Emit ('ST|журнал отмены за сегодня: записей ' + @(Get-UndoJournal).Count)
    } catch { Emit ('STBAD|функции 2.2: ' + $_.Exception.Message) }
    finally { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction Stop } catch {} }
}
# ==================== конец блока 2.2 ====================

function Invoke-Stage([string]$name, [int]$pct) { Emit-Data ('STAGE|' + $name + '|' + $pct); Emit ''; Emit ('===== ' + $name + ' =====') }
function Reset-ChkList { $global:ChkList.Clear(); Emit-Data 'RESETCHK' }

# ===== MAIN LOOP =====
# Процент выполнения: вместо бесконечной бегущей полосы показываем реальный ход (0..100 %).
# $global:StepTotal/$global:StepIndex видны из Run-Exe: если утилита (SFC, DISM, CHKDSK) сама
# печатает свой процент, он масштабируется в долю текущего шага, поэтому полоса растёт ровно.
$global:StepTotal = @($Steps).Count
$global:StepIndex = 0
foreach ($st in $Steps) {
    if ($Cancel.Stop) { Emit 'Остановлено пользователем.'; break }
    try {
        switch ($st.Type) {
            'exe' { Run-Exe $st.File $st.Args $st.Enc }
            'ps'  { Run-Ps $st.Text }
            'fn'  { $fa = @($st.Args); & $st.Text @fa }
        }
    } catch { Emit ('ОШИБКА: ' + $_.Exception.Message) }
    $global:StepIndex++
    if ($global:StepTotal -gt 1) { Emit ('@@PROG|' + [int][math]::Round(100.0 * $global:StepIndex / $global:StepTotal)) }
}
