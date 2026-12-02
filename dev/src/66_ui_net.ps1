# ------------------------------------------------------------------------------------
#  Сеть: обслуживание других ПК по IP (этот ПК главный, отчёты приходят сюда)
# ------------------------------------------------------------------------------------
$script:dtNet = New-DT -Names @('Group', 'Ip', 'Name', 'State', 'Pct', 'Fin', 'Score', 'Rep')
$script:UI.GridNet.ItemsSource = $script:dtNet.DefaultView
$script:NetOut = ''; $script:NetIdx = ''; $script:NetAutoRun = $false
$script:NetTask = 'Supernova network'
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
        if ($s -like 'Готово*' -or $s -like 'Supernova *' -or $s -like 'Syswell *') { $done++ } elseif ($s -like 'Ошибка*' -or $s -like 'Нет ответа*') { $err++ } elseif ($s -and $s -ne 'В очереди' -and $s -notlike 'Это главный*' -and $s -ne 'Найден') { $run++ }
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
    if ($sd -and (Test-Path -LiteralPath (Join-Path $sd 'Supernova.exe')) -and (Test-Path -LiteralPath (Join-Path $sd 'WinHelper.ps1'))) { $exe = Join-Path $sd 'Supernova.exe'; $src = Join-Path $sd 'WinHelper.ps1' }
    if ($c['SignCer'] -and (Test-Path -LiteralPath ([string]$c['SignCer']))) { $cer = [string]$c['SignCer'] }
    if (-not $opts) { $opts = 'x' }
    $par = 25; [void][int]::TryParse($ui.TbNetPar.Text, [ref]$par); if ($par -lt 1) { $par = 1 }; if ($par -gt 60) { $par = 60 }
    $macs = [ordered]@{}; foreach ($k in $script:MacCache.Keys) { $macs[$k] = $script:MacCache[$k] }
    $o = [ordered]@{
        ips = (Get-NetIpText); user = $ui.TbNetUser.Text.Trim(); pass = $ui.PbNetPass.Password; opts = $opts
        src = $src; exe = $exe; cer = $cer; par = $par; apps = $ui.TbNetApps.Text
        printers = $ui.TbNetPrinters.Text; students = $ui.TbNetStudents.Text; hist = $script:HistPath
        out = (Join-Path ([Environment]::GetFolderPath('Desktop')) ('Supernova_сеть_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm')))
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
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Чтобы разнести Supernova по компьютерам, запустите программу через Supernova.exe.' '' 'Information'; return }
    Save-NetUi
    Reset-NetProgress 'Установка Supernova на компьютеры...'
    [void](Start-WorkJob -Title 'Установка Supernova по сети' -Steps @( (S-Fn 'Invoke-NetInstall' @((Get-NetCfgJson))) ) -ActionId 'net-install' -NoRestore $true -OnDone { param($t, $x) Save-MacCache })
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
        $script:UI.TbNetSched.Text = 'Расписание включено: ' + ($d -replace '^Supernova: ', '') + '.'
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
        $desc = 'Supernova: ' + $dayTxt.ToLower() + ' в ' + $tm + ', группа «' + [string]$ui.CbNetGroup.SelectedItem + '»'
        [void](Register-ScheduledTask -TaskName $script:NetTask -Action $act -Trigger $trg -Principal $pr -Settings $set -Description $desc -Force -ErrorAction Stop)
    } catch { Show-Msg ('Не удалось включить расписание: ' + $_.Exception.Message) '' 'Warning' }
    Update-NetSchedText
})
$script:UI.BtnNetHelp.Add_Click({
    $t = 'Что нужно один раз сделать на каждом обслуживаемом ПК:' + "`r`n`r`n" +
        '1. Скопируйте Supernova на флешку, запустите на ПК, перейдите в режим Pro и выполните в разделе «Исправление Windows» действие «Подготовить этот ПК к обслуживанию по сети». Оно включит общий доступ к файлам, разрешит удалённые задания и вход администратора по сети.' + "`r`n" +
        '   В домене (Active Directory) то же самое удобнее включить групповой политикой: правило брандмауэра «Общий доступ к файлам и принтерам» и «Удалённое управление назначенными задачами».' + "`r`n`r`n" +
        '2. На всех ПК должна быть одна учётная запись администратора с одинаковым паролем (или доменный администратор). Её логин и пароль вводятся в этом окне.' + "`r`n`r`n" +
        '3. ПК должны быть в одной сети с главным компьютером, порт 445 (SMB) не должен блокироваться.' + "`r`n`r`n" +
        '4. Для включения по сети (Wake-on-LAN) в BIOS/UEFI ПК должна быть включена функция Wake on LAN. Supernova запоминает MAC-адреса ПК, когда они хотя бы раз были найдены включёнными.' + "`r`n`r`n" +
        'Что происходит при запуске: главный ПК копирует Supernova в C:\ProgramData\Supernova на каждом компьютере и запускает его от имени системы. Тот проверяет и чинит Windows, ставит драйверы и программы, чинит печать, проверяет диски и пишет отчёт. Главный ПК забирает отчёты в папку Supernova_сеть_<дата> на рабочем столе: сводка, отчёт каждого ПК и таблицы инвентаризации для Excel.'
    Show-Msg $t 'Как подготовить ПК' 'Information'
})
try { Restore-NetUi } catch {}

# ------------------------------------------------------------------------------------
#  Сеть: удалённые команды, история, веб-панель
# ------------------------------------------------------------------------------------
$script:HistPath = Join-Path $env:SUPERNOVA_ROOT 'Supernova\history.json'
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
$script:WebPanelPs = $null
$script:WebLast = [datetime]::MinValue
function Update-WebState {
    if (-not $script:Web.Run) { return }
    if (((Get-Date) - $script:WebLast).TotalSeconds -lt 2) { return }
    $script:WebLast = Get-Date
    $script:Web.NetUser = $script:UI.TbNetUser.Text.Trim(); $script:Web.NetPass = $script:UI.PbNetPass.Password
    $rows = @(); foreach ($r in $script:dtNet.Rows) { $rows += [ordered]@{ g = [string]$r['Group']; ip = [string]$r['Ip']; n = [string]$r['Name']; s = [string]$r['State']; p = [string]$r['Pct']; f = [string]$r['Fin']; sc = [string]$r['Score']; rep = $(if ([string]$r['Rep']) { 1 } else { 0 }) } }
    $o = [ordered]@{ big = $script:UI.TbNetBig.Text; now = $script:UI.TbNetNow.Text; eta = $script:UI.TbNetEta.Text; pct = [int]$script:UI.ProgNet.Value; stat = $script:UI.TbNetStat.Text; time = (Get-Date).ToString('HH:mm:ss'); rows = $rows; sum = [bool]$script:NetIdx }
    $script:Web.Json = ($o | ConvertTo-Json -Depth 4 -Compress)
    $script:Web.Out = $script:NetOut
}
$script:WebCode = {
    param($W, $port)
    $page = @'
<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Supernova</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;margin:0;padding:14px}h1{color:#3DDC84;font-size:20px;margin:0 0 6px}.s{color:#8C9A93;font-size:13px}.bar{height:10px;background:#1E2622;border-radius:6px;margin:10px 0}.bar i{display:block;height:10px;background:#3DDC84;border-radius:6px}table{border-collapse:collapse;width:100%;font-size:13px;margin-top:10px}td,th{padding:6px;border-bottom:1px solid #1E2622;text-align:left}th{color:#8C9A93}a{color:#3DDC84}</style></head>
<body><h1 id="big">Supernova</h1><div class="bar"><i id="bar" style="width:0"></i></div><div id="now" class="s"></div><div id="eta"></div><div id="stat" class="s"></div><div id="sum"></div>
<table><thead><tr><th>Группа</th><th>Компьютер</th><th>Состояние</th><th>Ход</th><th>Закончит</th><th>Оценка</th><th>Экран</th></tr></thead><tbody id="t"></tbody></table><p class="s" id="tm"></p>
<p class="s">Снимок экрана ПК по IP: <input id="sip" placeholder="192.168.1.25" style="width:130px"> <button onclick="sh(sip.value,sip.value)">Снять</button></p><div id="shw" class="s"></div><img id="shi" style="max-width:100%;display:none;border:1px solid #1E2622;border-radius:8px;margin-top:8px">
<script>const k=new URLSearchParams(location.search).get('k');function e(s){return (s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
async function u(){try{const d=await (await fetch('data?k='+k)).json();big.textContent=d.big||'Supernova: ждёт запуска';bar.style.width=(d.pct||0)+'%';now.textContent=d.now||'';eta.textContent=d.eta||'';stat.textContent=d.stat||'';
sum.innerHTML=d.sum?'<p><a href="r/Сводка.html?k='+k+'">Открыть сводку</a> · <a href="r/Отчёт для руководства.pdf?k='+k+'">Отчёт для руководства (PDF)</a></p>':'';
t.innerHTML=(d.rows||[]).map(r=>'<tr><td>'+e(r.g)+'</td><td>'+e(r.n||r.ip)+'</td><td>'+e(r.s)+'</td><td>'+e(r.p)+'</td><td>'+e(r.f)+'</td><td>'+e(r.sc)+'</td></tr>').join('');tm.textContent='Обновлено '+d.time}catch(x){tm.textContent='Нет связи с главным ПК'}}
async function sh(ip,n){if(!ip)return;shw.textContent='Снимаю экран '+n+', это займёт до минуты...';try{const r=await fetch('shot?k='+k+'&ip='+encodeURIComponent(ip));if(r.ok){const b=await r.blob();shi.src=URL.createObjectURL(b);shi.style.display='block';shw.textContent='Экран '+n+', '+new Date().toLocaleTimeString()}else{shw.textContent=await r.text()}}catch(x){shw.textContent='Нет связи с главным ПК'}}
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
            if ($rq.QueryString['k'] -ne $W.Key) { $rs.StatusCode = 403; $b = [Text.Encoding]::UTF8.GetBytes('Нет доступа: откройте ссылку из Supernova целиком.'); $rs.ContentType = 'text/plain; charset=utf-8' }
            elseif ($path -eq '') { $b = [Text.Encoding]::UTF8.GetBytes($page); $rs.ContentType = 'text/html; charset=utf-8' }
            elseif ($path -eq 'data') { $b = [Text.Encoding]::UTF8.GetBytes([string]$W.Json); $rs.ContentType = 'application/json; charset=utf-8' }
            elseif ($path.StartsWith('r/') -and $W.Out) {
                $root = [IO.Path]::GetFullPath([string]$W.Out); $f = [IO.Path]::GetFullPath((Join-Path $root $path.Substring(2)))
                if ($f.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists($f)) {
                    $b = [IO.File]::ReadAllBytes($f)
                    if ($f -like '*.html') { $html = [Text.Encoding]::UTF8.GetString($b) -replace 'href="file:///[^"]*?/([^/"]+_[\d\.]+)/report\.html"', ('href="$1/report.html?k=' + $W.Key + '"'); $b = [Text.Encoding]::UTF8.GetBytes($html); $rs.ContentType = 'text/html; charset=utf-8' }
                    elseif ($f -like '*.csv') { $rs.ContentType = 'text/csv; charset=utf-8' } elseif ($f -like '*.pdf') { $rs.ContentType = 'application/pdf' } elseif ($f -like '*.jpg') { $rs.ContentType = 'image/jpeg' } else { $rs.ContentType = 'application/octet-stream' }
                } else { $rs.StatusCode = 404; $b = [Text.Encoding]::UTF8.GetBytes('Не найдено') }
            } elseif ($path -eq 'shot' -and $W.ShotSb) {
                # 2.2: снимок экрана ПК (выполняется здесь же, до минуты).
                $ip = [string]$rq.QueryString['ip']
                if ($ip -notmatch '^(\d{1,3}\.){3}\d{1,3}$') { $rs.StatusCode = 400; $b = [Text.Encoding]::UTF8.GetBytes('Укажите IP-адрес ПК.'); $rs.ContentType = 'text/plain; charset=utf-8' }
                else {
                    [void](New-Item -ItemType Directory -Force -Path $W.ShotDir)
                    $f = Join-Path $W.ShotDir ('web_' + $ip + '.jpg')
                    $res = [string](@(& ([scriptblock]::Create($W.ShotSb)) $ip $W.NetUser $W.NetPass $f $W.ShotUserPs (@($W.MyIps) -contains $ip)) | Select-Object -Last 1)
                    if ($res -like 'OK|*') { $b = [IO.File]::ReadAllBytes($f); Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue; $rs.ContentType = 'image/jpeg'; $rs.AddHeader('Cache-Control', 'no-store') }
                    else { $rs.StatusCode = 502; $b = [Text.Encoding]::UTF8.GetBytes('Снимок не получился: ' + ($res -replace '^ERR\|', '')); $rs.ContentType = 'text/plain; charset=utf-8' }
                }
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
    try { if (-not (Get-NetFirewallRule -DisplayName 'Supernova web' -ErrorAction SilentlyContinue)) { [void](New-NetFirewallRule -DisplayName 'Supernova web' -Direction Inbound -Protocol TCP -LocalPort $script:WebPort -Action Allow -Profile Domain, Private) } } catch {}
    $script:Web.Key = -join ((1..10) | ForEach-Object { 'abcdefghjkmnpqrstuvwxyz23456789'[(Get-Random -Maximum 31)] })
    $script:Web.Run = $true; $script:Web.Err = ''
    if ($script:ShotSb) { $script:Web.ShotSb = $script:ShotSb.ToString(); $script:Web.ShotUserPs = $script:ShotUserPs; $script:Web.ShotDir = $script:ShotDir; $script:Web.MyIps = @(Get-MyIpsUi) }
    $script:WebLast = [datetime]::MinValue; Update-WebState
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $script:WebPanelPs = [powershell]::Create(); $script:WebPanelPs.Runspace = $rs
    [void]$script:WebPanelPs.AddScript($script:WebCode.ToString()).AddArgument($script:Web).AddArgument($script:WebPort)
    [void]$script:WebPanelPs.BeginInvoke()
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
$script:InboxDir = Join-Path $env:SUPERNOVA_ROOT 'Supernova\inbox'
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
    try { if (-not (Get-NetFirewallRule -DisplayName 'Supernova reports' -ErrorAction SilentlyContinue)) { [void](New-NetFirewallRule -DisplayName 'Supernova reports' -Direction Inbound -Protocol TCP -LocalPort $script:RepPort -Action Allow -Profile Domain, Private) } } catch {}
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
    [void]$sb.Append('<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Supernova: сообщения о проблемах</title><style>body{font-family:Segoe UI,Arial,sans-serif;background:#0B0E0D;color:#E6EFEA;padding:20px;max-width:1000px;margin:auto}h1{color:#3DDC84}.m{border:1px solid #1E2622;border-radius:10px;padding:12px 16px;margin:12px 0;background:#111513}.n{border-color:#F5A524}.s{color:#8C9A93;font-size:13px}.t{font-size:16px;margin:8px 0;white-space:pre-wrap}img{max-width:100%;border-radius:6px;margin-top:8px}td{padding:2px 12px 2px 0;font-size:13px}</style></head><body><h1>Сообщения о проблемах</h1><p class="s">Новые выделены рамкой. Файлы лежат в ' + $h::HtmlEncode($script:InboxDir) + '</p>')
    $all = @(Get-InboxItems)
    if (-not $all.Count) { [void]$sb.Append('<p>Сообщений пока нет. На ПК ученика или учителя: значок Supernova у часов → «Сообщить о проблеме».</p>') }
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
        $script:UI.TbNetInbox.Text = 'Включено. Нажмите «Установить / обновить Supernova на всех ПК», чтобы на них появилась кнопка в значке у часов.'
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
            [void](Send-TgMain ('Supernova: проблема на ПК ' + $o.pc + ' (' + $o.user + ', ' + $o.ip + ')' + "`n" + $o.text))
        } catch {}
    }
    Update-InboxText
})
$script:RepTimer.Start()
if ($script:IsAdmin -and -not $SelfTest -and (Get-Cfg)['RepOn']) { [void](Start-RepReceiver) }
try { Update-InboxText } catch {}
Mark-Boot '66'
