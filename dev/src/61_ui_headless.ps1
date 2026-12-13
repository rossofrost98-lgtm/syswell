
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
    $ni.Text = 'Supernova'
    $ni.Visible = $true
    $tipIcon = 'Info'
    if ($bad -gt 0) { $text = 'Найдено проблем: ' + $bad + ' (' + (($badTitles | Select-Object -First 2) -join ', ') + '). Нажмите, чтобы открыть Supernova и исправить.'; $tipIcon = 'Warning' }
    elseif ($warn -gt 0) { $text = 'Серьёзных проблем нет, замечаний: ' + $warn + '. Нажмите, чтобы посмотреть.' }
    else { $text = 'Компьютер в порядке. Следующая проверка через неделю.' }
    try { [void](Send-TgMain ('Supernova, ' + $env:COMPUTERNAME + ': ' + $score + ' из 100. ' + ($text -replace ' Нажмите.*$', ''))) } catch {}
    $script:NiClicked = $false
    $ni.add_BalloonTipClicked({ $script:NiClicked = $true })
    $ni.add_Click({ $script:NiClicked = $true })
    $ni.ShowBalloonTip(15000, ('Supernova: ' + $score + ' из 100'), $text, $tipIcon)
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
    $stPath = Join-Path $env:ProgramData 'Supernova\reports\status.json'
    $bc = New-Object System.Windows.Media.BrushConverter
    $w = New-Object System.Windows.Window
    $w.Title = 'Supernova: обслуживание компьютера'; $w.WindowStyle = 'None'; $w.ResizeMode = 'NoResize'; $w.Topmost = $true
    $w.Width = 400; $w.SizeToContent = 'Height'; $w.Background = $bc.ConvertFromString('#0B0E0D')
    $w.BorderBrush = $bc.ConvertFromString('#3DDC84'); $w.BorderThickness = 1; $w.ShowInTaskbar = $true
    if ($script:IconB64) { try { $ms = New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64)); $im = New-Object System.Windows.Media.Imaging.BitmapImage; $im.BeginInit(); $im.CacheOption = 'OnLoad'; $im.StreamSource = $ms; $im.EndInit(); $w.Icon = $im } catch {} }
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '18,14,18,14'
    $mk = { param($t, $sz, $col, $wt) $x = New-Object System.Windows.Controls.TextBlock; $x.Text = $t; $x.FontSize = $sz; $x.Foreground = $bc.ConvertFromString($col); $x.TextWrapping = 'Wrap'; $x.FontFamily = 'Segoe UI'; if ($wt) { $x.FontWeight = 'SemiBold' }; $x.Margin = '0,0,0,6'; [void]$sp.Children.Add($x); $x }
    [void](& $mk 'Supernova обслуживает этот компьютер' 16 '#3DDC84' $true)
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
#  без окна. Главный ПК читает C:\ProgramData\Supernova\reports\status.json и забирает отчёт.
# ------------------------------------------------------------------------------------
if ($RemoteJob) {
    $repDir = Join-Path $env:ProgramData 'Supernova\reports'
    [void](New-Item -ItemType Directory -Force -Path $repDir)
    $logPath = Join-Path $repDir 'log.txt'
    $stPath = Join-Path $repDir 'status.json'
    $mac = ''; try { $mac = [string](@(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' } | Sort-Object { $_.ifIndex })[0].MacAddress) } catch {}
    $script:RjState = @{ name = $env:COMPUTERNAME; state = 'Запуск'; pct = 0; score = ''; bad = 0; warn = 0; time = ''; eta = 40; disk = ''; mac = $mac; off = ($Opts -match 'o'); done = $false; probs = @() }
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
        Register-ScheduledTask -TaskName 'Supernova view' -Action $va -Principal $vp -Settings $vs -Force | Out-Null
        Start-ScheduledTask -TaskName 'Supernova view'
    } catch {}
    $steps = @()
    $stepsFor = { param($ids) $r = @(); foreach ($id in $ids) { $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1; if ($a) { $r += @($a.Steps) } }; $r }
    # Сертификат подписи Supernova (если главный ПК его прислал): доверять подписанным файлам Supernova.
    $cerF = Join-Path $env:ProgramData 'Supernova\syswell.cer'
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
    $steps += S-Fn 'Invoke-BitLockerExport' @((Join-Path $repDir 'bitlocker.json'))
    $steps += S-Fn 'Invoke-Inventory' @((Join-Path $repDir 'inventory.json'))
    $steps += S-Fn 'Invoke-MasterReport' @(('Supernova ' + $script:AppVersion), (Join-Path $repDir 'report.html'))
    $q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $c = [hashtable]::Synchronized(@{ Stop = $false })
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $rs.SessionStateProxy.SetVariable('IsAdmin', $true)
    $rs.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:WorkerCode).AddArgument($steps).AddArgument($q).AddArgument($c)
    $h = $ps.BeginInvoke()
    $sw = New-Object System.IO.StreamWriter($logPath, $false, (New-Object System.Text.UTF8Encoding $true))
    $sw.WriteLine('Supernova ' + $script:AppVersion + ': обслуживание ' + $env:COMPUTERNAME + ', начало ' + (Get-Date).ToString('dd.MM.yyyy HH:mm'))
    $lastSave = Get-Date
    $drain = {
        $line = $null
        while ($q.TryDequeue([ref]$line)) {
            if ($line.StartsWith('@@DATA|STAGE|')) { $p = $line.Split('|'); $script:RjState.state = $p[2]; $script:RjState.pct = [int]$p[3]; Save-RjStatus; continue }
            if ($line.StartsWith('@@DATA|DISK|')) { $script:RjState.disk = $line.Substring(12); continue }
            if ($line -eq '@@DATA|RESETCHK') { $script:RjState.bad = 0; $script:RjState.warn = 0; $script:RjState.probs = @(); continue }
            if ($line.StartsWith('@@CHECK|')) {
                $p = $line.Split('|', 5)
                if ($p[1] -eq 'bad') { $script:RjState.bad++ } elseif ($p[1] -eq 'warn') { $script:RjState.warn++ }
                # Названия найденных проблем уходят главному ПК: из них «Парк ПК» считает, что ломается чаще всего.
                if (($p[1] -eq 'bad' -or $p[1] -eq 'warn') -and $p.Count -gt 2 -and $p[2] -and @($script:RjState.probs).Count -lt 15 -and @($script:RjState.probs) -notcontains $p[2]) { $script:RjState.probs = @($script:RjState.probs) + $p[2] }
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
    if ($Opts -match 'o') { try { & shutdown.exe /s /t 600 /c 'Supernova закончила обслуживание. Компьютер выключится через 10 минут. Чтобы отменить: Win+R, shutdown /a' } catch {} }
    exit 0
}

# ------------------------------------------------------------------------------------
#  Удаление программы (-Uninstall, из «Параметры > Приложения»)
# ------------------------------------------------------------------------------------
if ($Uninstall) {
    $r = (Show-SwDialog $null 'Удалить Supernova с этого компьютера? Ярлыки, автозапуск и задания по расписанию тоже будут удалены.' 'Supernova' 'YesNo' 'Question')
    if ($r -ne 'Yes') { exit 0 }
    $inst = Join-Path $env:LOCALAPPDATA 'Programs\Supernova'
    foreach ($l in @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Supernova.lnk'), (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Supernova.lnk'))) { Remove-Item -LiteralPath $l -Force -ErrorAction SilentlyContinue }
    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Supernova tray' -ErrorAction SilentlyContinue
    Remove-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Supernova' -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($tn in 'Supernova weekly check', 'Supernova network') { try { Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction Stop } catch {} }
    Get-Process -Name Supernova -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c timeout /t 3 /nobreak >nul & rd /s /q "' + $inst + '" & rd /s /q "' + (Join-Path $env:SUPERNOVA_ROOT 'Supernova\app') + '"') -WindowStyle Hidden
    [void](Show-SwDialog $null 'Supernova удалена. Настройки остались в %LOCALAPPDATA%\Supernova (их можно удалить вручную).' 'Supernova')
    exit 0
}

# ------------------------------------------------------------------------------------
#  Значок у часов (-Tray): тихо следит за ПК и предупреждает о проблемах
# ------------------------------------------------------------------------------------
if ($Tray) {
    # Человек выключил слежение («Не следить»): значок не запускается, даже если его включили для всех пользователей.
    try { if ((Get-ItemProperty -Path 'HKCU:\Software\Supernova' -Name 'TrayOff' -ErrorAction Stop).TrayOff -eq 1) { exit 0 } } catch {}
    $script:TrayMutex = New-Object System.Threading.Mutex($false, 'Local\SupernovaTray')
    if (-not $script:TrayMutex.WaitOne(0)) { exit 0 }
    $ni = New-Object System.Windows.Forms.NotifyIcon
    try {
        $bmp = New-Object System.Drawing.Bitmap (New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64)))
        $ni.Icon = [System.Drawing.Icon]::FromHandle((New-Object System.Drawing.Bitmap $bmp, 32, 32).GetHicon())
    } catch { $ni.Icon = [System.Drawing.SystemIcons]::Information }
    $ni.Text = 'Supernova: слежу за компьютером'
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
        # Серьёзное - ещё и в Telegram (если он настроен в Supernova): так мастер узнает до того, как пропадут данные.
        if ($key -match '^(disk|pd|smart|wear|dtemp|temp|trend)') {
            try { if ((Get-Cfg)['TrayTg'] -ne $false) { [void](Send-TgMain ('Supernova, ПК ' + $env:COMPUTERNAME + ' (' + $env:USERNAME + '): ' + ($title -replace '^Supernova: ', '') + "`n" + $text)) } } catch {}
        }
    }
    # Прогноз места: раз в день запоминаем свободное место и смотрим, как быстро оно уходит.
    $trend = {
        try {
            $f = Join-Path $env:SUPERNOVA_ROOT 'Supernova\space.txt'
            $today = (Get-Date).ToString('yyyy-MM-dd')
            $free = [math]::Round((New-Object System.IO.DriveInfo ($env:SystemDrive)).AvailableFreeSpace / 1GB, 2)
            $rows = @(); if (Test-Path -LiteralPath $f) { $rows = @([IO.File]::ReadAllLines($f) | Where-Object { $_ -match '^\d{4}-\d\d-\d\d;' }) }
            $rows = @($rows | Where-Object { -not $_.StartsWith($today) }) + @($today + ';' + $free.ToString([Globalization.CultureInfo]::InvariantCulture))
            $rows = @($rows | Select-Object -Last 30)
            [IO.File]::WriteAllLines($f, $rows)
            if ($rows.Count -lt 4) { return }
            $old = $rows[[math]::Max(0, $rows.Count - 8)].Split(';')
            $days = ((Get-Date) - [datetime]::ParseExact($old[0], 'yyyy-MM-dd', $null)).TotalDays
            $lost = [double]::Parse($old[1], [Globalization.CultureInfo]::InvariantCulture) - $free
            if ($days -lt 3 -or $lost -le 0.5) { return }
            $left = $free / ($lost / $days)
            if ($left -lt 14) { & $warn 'trend' 'Supernova: скоро закончится место' ('Место на диске ' + $env:SystemDrive + ' уходит примерно на ' + [math]::Round($lost / $days, 1) + ' ГБ в день, свободно ' + $free + ' ГБ. Хватит примерно на ' + [int][math]::Max(1, $left) + ' дн. Откройте Supernova и очистите диск.') 'Warning' }
        } catch {}
    }
    $check = {
        param([bool]$manual)
        $found = 0
        try {
            $sd = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop
            $tot = $sd.Used + $sd.Free
            if ($tot -gt 0 -and ($sd.Free -lt 5GB -or $sd.Free / $tot -lt 0.07)) { $found++; & $warn 'disk' 'Supernova: мало места' ('На диске ' + $env:SystemDrive + ' осталось ' + [math]::Round($sd.Free / 1GB, 1) + ' ГБ. Откройте Supernova и нажмите «Очистка диска».') 'Warning' }
        } catch {}
        try { foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.HealthStatus -ne 'Healthy' })) { $found++; & $warn ('pd' + $d.DeviceId) 'Supernova: диск неисправен' ('Диск «' + $d.FriendlyName + '» в состоянии ' + $d.HealthStatus + '. Срочно сохраните важные файлы (Supernova Pro, плитка «Копия моих файлов»).') 'Error' } } catch {}
        # Ранние признаки поломки диска (SMART): ошибки чтения, износ SSD, перегрев диска.
        try {
            foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
                $rc = $null; try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
                if ($null -eq $rc) { continue }
                $nm = [string]$d.FriendlyName
                if ($rc.ReadErrorsUncorrected -gt 0) { $found++; & $warn ('smart' + $d.DeviceId) 'Supernova: диск начинает портиться' ('На диске «' + $nm + '» есть ошибки чтения (' + $rc.ReadErrorsUncorrected + '). Скопируйте важные файлы, пока они читаются, и замените диск.') 'Error' }
                if ($null -ne $rc.Wear -and $rc.Wear -ge 90) { $found++; & $warn ('wear' + $d.DeviceId) 'Supernova: SSD почти изношен' ('Износ диска «' + $nm + '» ' + $rc.Wear + '%. Сделайте копию важных файлов и запланируйте замену.') 'Warning' }
                if ($rc.Temperature -ge 65 -and $rc.Temperature -lt 120) { $found++; & $warn ('dtemp' + $d.DeviceId) 'Supernova: диск перегревается' ('Диск «' + $nm + '» нагрелся до ' + $rc.Temperature + ' °C. Проверьте вентиляцию корпуса.') 'Warning' }
            }
        } catch {}
        if (-not $manual) { & $trend }
        try {
            $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
            $used = 1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize
            if ($used -gt 0.93) { $found++; & $warn 'ram' 'Supernova: не хватает памяти' ('Занято ' + [int]($used * 100) + '% оперативной памяти. Закройте лишние программы или вкладки браузера.') 'Warning' }
            $up = (Get-Date) - $os.LastBootUpTime
            if ($up.TotalDays -gt 14) { $found++; & $warn 'up' 'Supernova: пора перезагрузить' ('Компьютер работает без перезагрузки ' + [int]$up.TotalDays + ' дней. Перезагрузка ускорит работу и установит обновления.') 'Info' }
        } catch {}
        try {
            $tz = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | ForEach-Object { ($_.CurrentTemperature / 10) - 273.15 })
            $mx = ($tz | Measure-Object -Maximum).Maximum
            if ($mx -gt 90 -and $mx -lt 130) { $found++; & $warn 'temp' 'Supernova: перегрев' ('Температура ' + [int]$mx + ' °C. Проверьте, что вентиляционные отверстия не закрыты, и почистите ПК от пыли.') 'Warning' }
        } catch {}
        # Срок ЭЦП: предупреждаем за 30 дней и после истечения (ещё 60 дней).
        try {
            foreach ($e in @(Get-EdsExpiry)) {
                $left = [int]($e.Until.Date - (Get-Date).Date).TotalDays; $nm = $(if ($e.Name) { ' (' + $e.Name + ')' } else { '' })
                if ($left -lt 0 -and $left -ge -60) { $found++; & $warn ('eds' + $nm) 'Supernova: ЭЦП истекла' ('Срок ключа ЭЦП' + $nm + ' закончился ' + $e.Until.ToString('dd.MM.yyyy') + '. Перевыпустите его на pki.gov.kz или в ЦОН. Пока можно подписывать через QR-код в eGov Mobile.') 'Warning' }
                elseif ($left -ge 0 -and $left -le 30) { $found++; & $warn ('eds' + $nm) 'Supernova: скоро истечёт ЭЦП' ('Ключ ЭЦП' + $nm + ' действует до ' + $e.Until.ToString('dd.MM.yyyy') + ', осталось ' + $left + ' дн. Перевыпустите его заранее на pki.gov.kz, иначе не получится входить на egov.kz и подписывать документы.') 'Warning' }
            }
        } catch {}
        if ($manual -and $found -eq 0) { $ni.ShowBalloonTip(6000, 'Supernova', 'Всё в порядке: места достаточно, диски здоровы, память и температура в норме.', 'Info') }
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
        $mf = Join-Path $env:ProgramData 'Supernova\master.json'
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
        if ((Send-TgMain ('Supernova: проблема на ПК ' + $o.pc + ' (' + $o.user + ')' + "`n" + $o.text)) -eq 'ok') { return 'tg' }
        # Не дошло: сохраняем, главный ПК заберёт сообщение при следующем обслуживании.
        foreach ($dir in @((Join-Path $env:ProgramData 'Supernova\inbox'), (Join-Path $env:SUPERNOVA_ROOT 'Supernova\inbox'))) {
            try { [void](New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop); [System.IO.File]::WriteAllText((Join-Path $dir ((Get-Date).ToString('yyyyMMdd-HHmmss') + '_' + $o.pc + '.json')), $json, (New-Object System.Text.UTF8Encoding $false)); return 'saved' } catch {}
        }
        return 'fail'
    }
    $reportForm = {
        $img = & $snap
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Supernova: сообщить о проблеме'; $f.Width = 480; $f.Height = 340; $f.StartPosition = 'CenterScreen'; $f.TopMost = $true
        $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.Font = New-Object System.Drawing.Font('Segoe UI', 10)
        $l = New-Object System.Windows.Forms.Label; $l.Text = 'Что случилось? Например: «не печатает принтер», «нет интернета», «не открывается Word».'; $l.SetBounds(14, 12, 440, 42)
        $tb = New-Object System.Windows.Forms.TextBox; $tb.Multiline = $true; $tb.ScrollBars = 'Vertical'; $tb.SetBounds(14, 56, 436, 130)
        $cb = New-Object System.Windows.Forms.CheckBox; $cb.Text = 'Приложить снимок экрана (увидит только ответственный за компьютеры)'; $cb.Checked = $false; $cb.Enabled = [bool]$img; $cb.SetBounds(14, 194, 440, 40)
        $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Отправить'; $ok.SetBounds(246, 246, 100, 34)
        $no = New-Object System.Windows.Forms.Button; $no.Text = 'Отмена'; $no.SetBounds(352, 246, 98, 34); $no.DialogResult = 'Cancel'
        $ok.add_Click({ if (-not $tb.Text.Trim()) { $tb.Focus(); return }; $f.DialogResult = 'OK'; $f.Close() })
        $f.Controls.AddRange(@($l, $tb, $cb, $ok, $no)); $f.AcceptButton = $null; $f.CancelButton = $no
        if ($f.ShowDialog() -ne 'OK') { return }
        $o = [ordered]@{ pc = $env:COMPUTERNAME; user = $env:USERNAME; time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); text = $tb.Text.Trim(); diag = (& $quickDiag); img = $(if ($cb.Checked) { $img } else { '' }) }
        $r = & $sendReport $o
        switch ($r) {
            'sent' { $ni.ShowBalloonTip(8000, 'Supernova', 'Сообщение отправлено ответственному за компьютеры. Спасибо!', 'Info') }
            'tg' { $ni.ShowBalloonTip(8000, 'Supernova', 'Сообщение отправлено в Telegram. Спасибо!', 'Info') }
            'saved' { $ni.ShowBalloonTip(10000, 'Supernova', 'Главный компьютер сейчас недоступен. Сообщение сохранено и будет передано при следующем обслуживании.', 'Warning') }
            default { $ni.ShowBalloonTip(10000, 'Supernova', 'Не удалось отправить сообщение. Расскажите о проблеме ответственному за компьютеры.', 'Warning') }
        }
    }
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    [void]$menu.Items.Add('Сообщить о проблеме...', $null, { & $reportForm })
    [void]$menu.Items.Add('Открыть Supernova', $null, { & $openApp })
    [void]$menu.Items.Add('Проверить сейчас', $null, { $script:TrayShown = @{}; & $check $true })
    [void]$menu.Items.Add('Не следить (убрать значок)', $null, { Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Supernova tray' -ErrorAction SilentlyContinue; try { [void](New-Item -Path 'HKCU:\Software\Supernova' -Force); Set-ItemProperty -Path 'HKCU:\Software\Supernova' -Name 'TrayOff' -Value 1 -Type DWord } catch {}; $ni.Visible = $false; [System.Windows.Forms.Application]::Exit() })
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
Mark-Boot '61'
