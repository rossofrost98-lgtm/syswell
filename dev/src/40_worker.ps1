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
