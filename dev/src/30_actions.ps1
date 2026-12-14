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
        Checkpoint-Computer -Description 'Supernova' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction SilentlyContinue -WarningVariable wv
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
            $all = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-1) } -ErrorAction SilentlyContinue)
            if ($all.Count) {
                # Сводка: какие источники дают больше всего ошибок за сутки и что это значит простыми словами.
                $known = @(
                    @('DistributedCOM', 'Права служб COM (10016). Безвредно, Windows сама пишет их постоянно.'),
                    @('Schannel', 'Защищённые соединения (TLS). Обычно безвредно: сайт или программа не договорились о шифровании.'),
                    @('Service Control Manager', 'Служба не запустилась или упала. Смотрите название службы ниже.'),
                    @('Time-Service', 'Не удалось синхронизировать время. Поможет «Синхронизировать время».'),
                    @('DNS-Client', 'Не отвечает DNS. Поможет «Проверить интернет и DNS».'),
                    @('WHEA-Logger', 'Аппаратные ошибки (процессор, память, PCIe). Проверьте перегрев и память.'),
                    @('Kernel-Power', 'Внезапные выключения: питание или зависание.'),
                    @('disk', 'Ошибки чтения диска. Сделайте резервную копию и проверьте диск.'),
                    @('Ntfs', 'Ошибки файловой системы. Проверьте диск.'),
                    @('volmgr', 'Не записался дамп памяти после сбоя.'),
                    @('nvlddmkm', 'Драйвер видеокарты NVIDIA. Обновите или переустановите драйвер.'),
                    @('amdkmdag', 'Драйвер видеокарты AMD. Обновите или переустановите драйвер.'),
                    @('Display', 'Драйвер видеокарты перезапускался.'),
                    @('BTHUSB', 'Bluetooth. Обычно безвредно, если Bluetooth работает.'),
                    @('WindowsUpdateClient', 'Не ставится обновление. Поможет мастер «Не обновляется Windows».'),
                    @('Netwtw', 'Драйвер Wi-Fi Intel. Обновите драйвер Wi-Fi.'),
                    @('e1d', 'Драйвер сетевой карты Intel. Обновите драйвер.'),
                    @('Tcpip', 'Сеть: конфликт адресов или сбой сетевого стека.'),
                    @('stornvme', 'NVMe-диск сбрасывался. Проверьте диск и обновите его прошивку.'),
                    @('storahci', 'SATA-контроллер сбрасывался. Проверьте кабель и диск.')
                )
                'Ошибок за сутки: ' + $all.Count + '. Больше всего от:'
                foreach ($g in ($all | Group-Object { [string]$_.ProviderName + ' #' + $_.Id } | Sort-Object Count -Descending | Select-Object -First 8)) {
                    $src = $g.Name; $hint = 'Найдите код события в интернете или откройте «Справочник ошибок».'
                    foreach ($k in $known) { if ($src -like ('*' + $k[0] + '*')) { $hint = $k[1]; break } }
                    '  ' + $g.Count + ' x ' + $src + ' - ' + $hint
                }
                $harm = @($all | Where-Object { $_.ProviderName -like '*DistributedCOM*' -or $_.ProviderName -like '*Schannel*' }).Count
                if ($harm -gt ($all.Count / 2)) { 'Больше половины ошибок безвредные (DistributedCOM, Schannel): Windows пишет их постоянно, чинить их не нужно.' }
                ''
                'Последние ошибки:'
            }
            $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-3) } -MaxEvents 25 -ErrorAction Stop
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
        foreach ($e in ($k | Select-Object -First 8)) {
            $why = 'питание пропало или ПК завис'
            try { foreach ($x in ([xml]$e.ToXml()).Event.EventData.Data) { if ($x.Name -eq 'PowerButtonTimestamp' -and [string]$x.'#text' -notmatch '^0?$') { $why = 'выключили кнопкой питания' }; if ($x.Name -eq 'BugcheckCode' -and [string]$x.'#text' -notmatch '^0?$') { $why = 'синий экран, код 0x' + ([long]$x.'#text').ToString('X') } } } catch {}
            '  ' + $e.TimeCreated.ToString('dd.MM.yyyy HH:mm') + ' - ' + $why
        }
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
    (S-Ps (SB { $bh = Get-BatteryHealth; if ($bh.Pct -ge 0) { 'Батарея держит ' + $bh.Pct + '% от заводской ёмкости (' + $bh.Text + ').' } else { 'Батарея: ' + $bh.Text } })),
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
Add-Action 'kk-check' $gDiag 'Проверить казахские буквы (квадратики вместо ә ғ қ ң ө ұ ү һ і)' 'Проверяет казахскую раскладку и основные шрифты Windows: есть ли в них все казахские буквы, не повреждены ли файлы, не подменены ли шрифты.' $false 'low' '3-5 сек' @( (S-Fn 'Invoke-KkCheck') )
Add-Action 'clean-scan' $gClean 'Посчитать, сколько места можно освободить' 'Считает временные файлы, кэш обновлений, отчёты об ошибках, кэш браузеров и корзину. Ничего не удаляет.' $false 'low' '10-60 сек' @( (S-Fn 'Invoke-CleanScan') )
Add-Action 'drivers-backup' $gSys 'Сохранить копию всех драйверов на Рабочий стол' 'Копирует установленные сторонние драйверы (видеокарта, звук, Wi-Fi, принтеры) в папку на Рабочем столе. Пригодится после переустановки Windows: в папке лежит инструкция, как вернуть драйверы.' $true 'low' '1-5 мин' @(
    (S-Ps (SB {
        $desk = [Environment]::GetFolderPath('Desktop')
        $dest = Join-Path $desk ('Supernova_drivers_' + (Get-Date -Format 'yyyy-MM-dd'))
        [void](New-Item -ItemType Directory -Force -Path $dest)
        'Копирую драйверы в ' + $dest + ' ...'
        $out = & pnputil.exe /export-driver * $dest 2>&1
        $n = @(Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.inf' -ErrorAction SilentlyContinue).Count
        $readme = @(
            'Копия драйверов, сделанная программой Supernova ' + (Get-Date).ToString('dd.MM.yyyy HH:mm'),
            'Компьютер: ' + $env:COMPUTERNAME,
            '',
            'Как вернуть драйверы после переустановки Windows:',
            '1. Скопируйте эту папку на новый Windows (например, через флешку).',
            '2. Нажмите правой кнопкой по кнопке «Пуск» и выберите «Терминал (администратор)».',
            '3. Выполните команду (путь замените на свой):',
            '   pnputil /add-driver "' + $dest + '\*.inf" /subdirs /install',
            '',
            'Либо через Supernova: режим Pro, вкладка «Принтеры», кнопка установки драйвера из папки.'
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
        # Службы, которые должны работать всегда: если тип запуска «Автоматически», а служба стоит - запускаем.
        foreach ($n in 'RpcSs', 'Winmgmt', 'EventLog', 'Dnscache', 'CryptSvc', 'Spooler') {
            $s2 = Get-CimInstance Win32_Service -Filter ("Name='" + $n + "'") -ErrorAction SilentlyContinue
            if ($s2 -and $s2.StartMode -eq 'Auto' -and $s2.State -ne 'Running') {
                try { Start-Service -Name $n -ErrorAction Stop; $n + ': запущена' } catch { $n + ': не удалось запустить - ' + $_.Exception.Message }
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
Add-Action 'time-sync' $gNet 'Синхронизировать время' 'Неправильные дата и время ломают HTTPS, сертификаты, скачивание и обновления. Включает службу времени, сверяет часы с сервером времени, а если он недоступен - по интернету.' $true 'low' '10-30 сек' @( (S-Fn 'Invoke-TimeSync') )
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
Add-Action 'net-driver-offline' $gNet 'Установить сетевой драйвер без интернета' 'Когда интернета нет, потому что у сетевой карты или Wi-Fi нет драйвера (часто после переустановки Windows). Ищет драйвер среди драйверов Windows, на флешках и в копии драйверов Supernova и ставит его. Если драйвера нигде нет, сохраняет код оборудования в файл на Рабочий стол и на флешку, чтобы скачать драйвер на другом компьютере, и подсказывает, как подключить интернет с телефона по USB.' $true 'low' '1-3 мин' @( (S-Fn 'Invoke-NetDriverOffline') )
Add-Action 'net-drivers-usb' $gNet 'Сетевые драйверы на флешку (для ПК без интернета)' 'Запускайте на компьютере, где интернет есть. Скачивает из каталога Microsoft драйверы самых распространённых сетевых карт и Wi-Fi (Realtek, Intel, MediaTek, Qualcomm Atheros, Killer) и распаковывает на флешку. Если на флешке есть файл с кодом оборудования, сохранённый на ПК без сети, сначала качает драйвер именно для него. Потом на ПК без сети нажмите «Установить сетевой драйвер без интернета».' $false 'low' '3-15 мин' @( (S-Fn 'Invoke-NetDriversToUsb') )
Add-Action 'net-adapter-enable' $gNet 'Включить сетевой адаптер' 'Включает сетевую карту или Wi-Fi, если они отключены в Windows. Отменить можно кнопкой «Отменить это действие».' $true 'low' '5 сек' @( (S-Fn 'Invoke-NetAdapterEnable') )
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
        $dir = Join-Path $env:SUPERNOVA_ROOT 'WinHelper'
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
Add-Action 'reg-clean' $gClean 'Чистый реестр (исправить ошибки реестра)' 'Находит и удаляет «мёртвые» записи реестра, которые ссылаются на уже удалённые файлы: автозапуск на несуществующие программы (из-за него бывают ошибки при входе), битые записи деинсталляторов, сломанные ссылки App Paths и SharedDLLs. В отличие от «чистильщиков», которые сносят всё подряд, трогаются только записи с проверяемым полным путём к отсутствующему файлу. Перед изменением создаётся точка восстановления и резервная копия веток (.reg); всё обратимо кнопкой «Отменить это действие».' $true 'medium' '10-40 сек' @( (S-Fn 'Invoke-RegistryClean') )
Add-Action 'clean-registry' $gClean 'Чистый реестр (с откатом)' 'Находит в реестре записи уже удалённых программ (их деинсталлятора и папки нет на диске) и удаляет их. Перед этим сохраняет копию на Рабочий стол: двойной щелчок по .reg файлу вернёт всё обратно. Заодно убирает ярлыки удалённых программ с Рабочего стола и из меню «Пуск».' $true 'medium' '10-40 сек' @(
    (S-Ps (SB {
        $roots = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
        if (-not $IsAdmin) { $roots = @($roots[2]); 'Нет прав администратора: проверяю только записи текущего пользователя.' }
        $bad = @(); $all = @()
        foreach ($r in $roots) { $all += @(Get-ChildItem $r -ErrorAction SilentlyContinue | ForEach-Object { @{ K = $_; R = $r } }) }
        $i = 0
        foreach ($x in $all) {
            $i++
            if ($i % 25 -eq 0) { 'Прогресс: ' + [int](50 * $i / [math]::Max(1, $all.Count)) + '%' }
            $p = Get-ItemProperty $x.K.PSPath -ErrorAction SilentlyContinue
            $u = [string]$p.UninstallString
            if (-not $p.DisplayName -or -not $u -or $u -match '(?i)msiexec') { continue }
            $exe = if ($u -match '^\s*"([^"]+)"') { $Matches[1] } else { ($u -split '\s+(?=/|-)')[0].Trim() }
            if ($exe -and $exe -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $exe)) {
                $loc = [string]$p.InstallLocation
                if (-not $loc -or -not (Test-Path -LiteralPath $loc)) { $bad += [pscustomobject]@{ Path = $x.K.PSPath; Name = [string]$p.DisplayName; Key = $x.K.Name } }
            }
        }
        'Прогресс: 50%'
        'Проверено записей: ' + $all.Count + '. Записей удалённых программ найдено: ' + $bad.Count
        if ($bad.Count -eq 0) { 'Прогресс: 100%'; 'Реестр в порядке, удалять нечего.'; return }
        $bk = Join-Path ([Environment]::GetFolderPath('Desktop')) ('Supernova_реестр_копия_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.reg')
        $lines = New-Object System.Collections.Generic.List[string]; $lines.Add('Windows Registry Editor Version 5.00')
        $n = 0
        foreach ($b in $bad) {
            $n++; $f = Join-Path $env:TEMP ('syswell_reg_' + $n + '.reg')
            & reg.exe export $b.Key $f /y 2>&1 | Out-Null
            if (-not (Test-Path -LiteralPath $f)) { 'Не удалось сохранить копию записи «' + $b.Name + '» - очистку отменяю, ничего не удалено.'; return }
            foreach ($l in @(Get-Content -LiteralPath $f -Encoding Unicode | Select-Object -Skip 1)) { $lines.Add($l) }
            Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        }
        [IO.File]::WriteAllLines($bk, $lines, [Text.Encoding]::Unicode)
        'Копия для отката: ' + $bk
        $k = 0
        foreach ($b in $bad) {
            $k++
            Remove-Item -LiteralPath $b.Path -Recurse -Force -ErrorAction SilentlyContinue
            'Прогресс: ' + (50 + [int](50 * $k / $bad.Count)) + '% - удалена запись: ' + $b.Name
        }
        'Готово. Удалено записей: ' + $bad.Count + '. Вернуть всё: двойной щелчок по файлу копии на Рабочем столе.'
    })), (S-Fn 'Invoke-DeadShortcutClean') )
Add-Action 'dead-shortcuts' $gClean 'Убрать ярлыки удалённых программ' 'Находит на Рабочем столе и в меню «Пуск» ярлыки, которые ведут в никуда: программа или игра уже удалена, а ярлык остался. Ярлыки на сайты не трогаются. Ярлыки переносятся в резервную папку, вернуть можно кнопкой «Отменить это действие».' $false 'low' '5-15 сек' @( (S-Fn 'Invoke-DeadShortcutClean') )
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
Add-Action 'kz-timezone' $gSet 'Казахстан: часовой пояс UTC+5' 'С 1 марта 2024 года весь Казахстан живёт по UTC+5. Неверный пояс ломает подпись ЭЦП, вход на egov.kz и обновления. Ставит UTC+5 и сверяет часы. Можно отменить.' $true 'low' '5-10 сек' @( (S-Fn 'Invoke-KzTimeZone') )
Add-Action 'kk-fix' $gSet 'Исправить казахские буквы: раскладка и шрифты' 'Добавляет казахскую раскладку, убирает подмену основных шрифтов и пересоздаёт кэш шрифтов Windows. После этого перезагрузите компьютер.' $true 'medium' '10-20 сек' @( (S-Fn 'Invoke-KkFix') )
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

# ---------- 2.2: Безопасность, браузеры и реклама ----------
$gSec = 'Безопасность, браузеры и реклама'
Add-Action 'bitlocker-check' $gSec 'Проверить BitLocker и сохранить ключ восстановления' 'Показывает, зашифрованы ли диски BitLocker (в Windows 11 шифрование часто включается само). Если да, сохраняет ключ восстановления (48 цифр) в файл на Рабочем столе: его нужно распечатать или перенести на флешку. Без ключа после обновления BIOS или замены деталей данные не вернуть. Ничего не меняет в системе.' $true 'low' '5-10 сек' @( (S-Fn 'Invoke-BitLockerCheck') )
Add-Action 'browser-check' $gSec 'Проверить браузеры на навязанные настройки' 'Ищет в Chrome, Edge и Яндекс Браузере чужие стартовые страницы и поиск, расширения не из магазина и ярлыки браузера с адресом сайта. Только чтение.' $false 'low' '5-15 сек' @( (S-Fn 'Invoke-BrowserReset' @('all', $true)) )
Add-Action 'browser-reset' $gSec 'Вернуть браузер как было (Chrome, Edge, Яндекс)' 'Убирает навязанные стартовые страницы, домашнюю страницу и поиск, расширения, которые поставили другие программы, и адреса сайтов в ярлыках браузера. Закладки, пароли, история и расширения из магазина остаются. Браузер будет закрыт. Прежние настройки сохраняются, их можно вернуть кнопкой «Отменить это действие» или «Отменить изменения за сегодня».' $true 'medium' '10-30 сек' @( (S-Fn 'Invoke-BrowserReset' @('all', $false)) )
Add-Action 'debloat-scan' $gSec 'Найти рекламу и лишние приложения Windows' 'Показывает предустановленные игры и рекламные приложения, рекламу в «Пуске», Проводнике и на экране блокировки, советы, Copilot и Recall. Только чтение.' $false 'low' '5-15 сек' @( (S-Fn 'Invoke-Debloat' @('atcr', $true)) )
Add-Action 'debloat' $gSec 'Убрать рекламу и мусор Windows' 'Удаляет предустановленные игры и рекламные приложения (Candy Crush, Solitaire, «Советы», реклама Office и др.), выключает рекламу в «Пуске», Проводнике и на экране блокировки, тихую установку игр и советы Windows. Встроенные программы (Фотографии, Калькулятор, Магазин, Xbox) не трогаются. Вернуть всё: «Отменить изменения за сегодня».' $true 'medium' '1-3 мин' @( (S-Fn 'Invoke-Debloat' @('at', $false)) )
Add-Action 'debloat-ai' $gSec 'Выключить Copilot и Recall' 'Выключает помощника Copilot (и убирает его кнопку) и функцию Recall Windows 11, которая делает снимки экрана для поиска. Вернуть: «Отменить изменения за сегодня».' $true 'medium' '1-2 мин' @( (S-Fn 'Invoke-Debloat' @('cr', $false)) )

# ---------- Перезагрузка ----------
Add-Action 'undo-today' $gSys 'Отменить все изменения Supernova за сегодня' 'Возвращает Windows к состоянию до первого изменения, которое Supernova сделала сегодня (по точке восстановления). Компьютер перезагрузится. Документы, фото и другие личные файлы не затрагиваются, но программы, установленные сегодня, могут пропасть.' $true 'high' '10-20 мин с перезагрузкой' @( (S-Fn 'Invoke-UndoToday') )
Add-Action 'reboot-now' $gPower 'Перезагрузить компьютер сейчас' 'Перезапускает компьютер через 30 секунд - этого времени хватит, чтобы передумать. Сохраните работу перед нажатием. Можно отменить кнопкой «Отменить это действие», пока не истекли 30 секунд.' $false 'high' '30 сек + время загрузки' @(
    (S-Ps (SB {
        Undo 'shutdown /a'
        shutdown /r /t 30 /c 'Перезагрузка запущена программой Supernova. Отменить: кнопка «Отменить это действие» в программе, или команда shutdown /a.'
        'Перезагрузка запланирована через 30 секунд. Сохраните работу.'
    })) )

# ---------- Звук, камера, флешки и удалённые файлы ----------
$gDev = 'Звук, камера, флешки и файлы'
Add-Action 'audio-fix' $gDev 'Починить звук и микрофон' 'Перезапускает службы звука, включает отключённую звуковую карту, снимает «выключенный звук» и поднимает слишком тихую громкость. Подсказывает, если колонки не подключены или звук уходит в монитор по HDMI. Отменить можно кнопкой «Отменить это действие».' $true 'low' '10-30 сек' @( (S-Fn 'Invoke-AudioFix') )
Add-Action 'cammic-fix' $gDev 'Разрешить камеру и микрофон' 'Проверяет разрешения Windows для камеры и микрофона и включает их, если они запрещены. Включает отключённую камеру, подсказывает, какая программа сейчас занимает камеру. Запреты, поставленные администратором через политику, не трогает.' $true 'low' '5-15 сек' @( (S-Fn 'Invoke-CamMicFix') )
Add-Action 'usb-fix' $gDev 'Починить флешку и убрать вирус-ярлыки' 'Находит флешку, которую Windows не показывает (нет буквы, отключена, только для чтения), проверяет и исправляет ошибки файловой системы, убирает вирус-ярлыки в карантин и возвращает спрятанные вирусом файлы и папки. Проверяет флешку антивирусом Windows и убирает автозапуск вируса с компьютера. Файлы с флешки не удаляются и не форматируются. Перед проверкой закройте файлы, открытые с флешки.' $true 'medium' '1-10 мин' @( (S-Fn 'Invoke-UsbFix') )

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
    @{ ActionId = 'net-driver-offline' },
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
Add-Wizard 'wiz-deep' 'Глубокая починка' 'Разберёт, откуда берутся ошибки, найдёт устройства с проблемными драйверами, проверит службы и восстановит файлы Windows (DISM + SFC). Может занять 20-40 минут.' @(
    @{ ActionId = 'events-errors' },
    @{ ActionId = 'devices-problems' },
    @{ ActionId = 'services-health' },
    @{ ActionId = 'dism-restore' }
)
Add-Wizard 'wiz-kk' 'Квадратики вместо казахских букв' 'Добавит казахскую раскладку, уберёт подмену шрифтов и пересоздаст кэш шрифтов Windows.' @(
    @{ ActionId = 'kk-fix' }
)
Add-Wizard 'wiz-nosound' 'Нет звука, микрофона или камеры' 'Перезапустит службы звука, включит выключенный звук и отключённые устройства, разрешит доступ к камере и микрофону и найдёт устройства с ошибками драйверов.' @(
    @{ ActionId = 'audio-fix' },
    @{ ActionId = 'cammic-fix' },
    @{ ActionId = 'devices-problems' }
)
Add-Wizard 'wiz-usb' 'Флешка не открывается' 'Найдёт флешку, которую не видно, исправит ошибки файловой системы, уберёт вирус-ярлыки и вернёт спрятанные вирусом файлы. Ничего не форматирует.' @(
    @{ ActionId = 'usb-fix' }
)
if (Get-Command Mark-Boot -ErrorAction SilentlyContinue) { Mark-Boot '30' }
