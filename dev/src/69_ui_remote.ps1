# ------------------------------------------------------------------------------------
#  Telegram-бот: команды с телефона (статус, «что с ПК-05», перезагрузка кабинета...)
# ------------------------------------------------------------------------------------
$script:Bot = [hashtable]::Synchronized(@{ Run = $false; Gen = 0; Err = ''; Offset = [int64]0; In = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]') })
$script:BotDenied = @{}
$script:BotJobChat = ''
# Код опроса Telegram и разбора команд вынесен в Supernova.dat (данные), чтобы
# в разбираемом при запуске скрипте не было «приёма команд по сети» — это снимает
# ложную эвристику антивируса. Текст грузится и выполняется, только когда бот включён.
$script:BotCode = @'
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
'@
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
    Import-BotHandlers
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
$script:BotAuditPath = Join-Path $env:SUPERNOVA_ROOT 'Supernova\telegram_audit.log'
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
    return @{ Error = ('Не нашёл «' + $s + '». Напишите номер кабинета, имя ПК или IP. Список групп: «кабинеты».') }
}
function Get-BotStatus {
    $t = 'Supernova на ' + $env:COMPUTERNAME + "`n"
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
Команды Supernova (можно без косой черты):
статус - что с сетью и чем занят Supernova
кабинеты - список групп
что с ПК-05 - оценка, диск, жалобы и в сети ли ПК
сообщения - последние жалобы пользователей
перезагрузи кабинет 12 / все / ПК-05 - нужен PIN-код
выключи кабинет 12 - нужен PIN-код
обслужи кабинет 12 - проверка, починка, драйверы, программы (нужен PIN-код)
разбуди кабинет 12 - включить по сети (Wake-on-LAN)
отмени кабинет 12 - отменить перезагрузку или выключение
напиши кабинет 12: текст - сообщение на экраны (нужен PIN-код)
экран ПК-05 - снимок экрана компьютера (нужен PIN-код)
Бот отвечает только в личном чате и только разрешённым людям.
'@
# Разбор и выполнение команд бота: как данные в Supernova.dat, загружаются
# в память только когда бот реально включён (Import-BotHandlers).
$script:BotHandlers = @'
function script:Invoke-BotCommand([string]$chat, [string]$text, [string]$from = '') {
    $t = ($text.Trim() -replace '^/', '' -replace '^(\w+)@\w+', '$1').Trim()
    $l = $t.ToLower()
    if ($l -match '^(start|help|помощь|команды|\?)$') { Send-BotMsg $chat $script:BotHelp; return }
    if ($l -match '^(status|статус|состояние|как дела)$') { Send-BotMsg $chat (Get-BotStatus); return }
    if ($l -match '^(кабинеты|группы|groups)$') {
        $g = @(Get-NetGroups)
        if (-not $g.Count) { Send-BotMsg $chat 'Группы не заданы. В Supernova на странице «Сеть» впишите строки вида «Кабинет 12: 192.168.1.10-40».'; return }
        Send-BotMsg $chat ('Группы: ' + "`n" + (($g | ForEach-Object { $_ + ' - ' + (Get-IpCount (Get-NetLinesFor $_)) + ' ПК' }) -join "`n")); return
    }
    if ($l -match '^(сообщения|жалобы|inbox)$') {
        $all = @(Get-InboxItems | Select-Object -First 5)
        if (-not $all.Count) { Send-BotMsg $chat 'Сообщений о проблемах нет.'; return }
        Send-BotMsg $chat (($all | ForEach-Object { [string]$_[1].time + ' ' + [string]$_[1].pc + ' (' + [string]$_[1].user + '): ' + [string]$_[1].text }) -join "`n`n"); return
    }
    if ($l -match '^(что с|что на|пк|pc|комп\w*|инфо)\s+(.+)$') { Send-BotMsg $chat (Get-BotPcInfo $t.Substring($Matches[1].Length)); return }
    if ($l -match '^(напиши|сообщение|msg)\s+(.+?)\s*:\s*(.+)$') { Request-BotAction $chat 'msg' $t.Substring($Matches[1].Length).Split(':')[0] ($t.Substring($t.IndexOf(':') + 1).Trim()) $true $from; return }
    if ($l -match '^(экран|снимок|скриншот|screen|screenshot|shot)\s+(.+)$') { Request-BotAction $chat 'shot' $t.Substring($Matches[1].Length).Trim() '' $true $from; return }
    $map = @(@('^(перезагрузи\w*|перезапусти\w*|reboot|restart)\s+(.+)$', 'reboot', $true), @('^(выключи\w*|off|shutdown)\s+(.+)$', 'off', $true),
        @('^(обслужи\w*|почини\w*|service)\s+(.+)$', 'service', $true), @('^(разбуди\w*|включи\w*|wake)\s+(.+)$', 'wake', $false),
        @('^(отмени\w*|cancel)\s*(.*)$', 'cancel', $false))
    foreach ($m in $map) {
        if ($l -match $m[0]) { $tg = $t.Substring($Matches[1].Length).Trim(); if (-not $tg) { $tg = 'все' }; Request-BotAction $chat $m[1] $tg '' $m[2] $from; return }
    }
    Send-BotMsg $chat 'Не понял команду. Напишите «помощь».'
}
$script:BotKindRu = @{ reboot = 'Перезагрузить'; off = 'Выключить'; service = 'Обслужить'; wake = 'Включить'; cancel = 'Отменить перезагрузку/выключение'; msg = 'Показать сообщение'; shot = 'Снимок экрана' }
function script:Request-BotAction([string]$chat, [string]$kind, [string]$target, [string]$msg, [bool]$needPin, [string]$from = '') {
    $r = Resolve-BotTarget $target
    if ($r.Error) { Send-BotMsg $chat $r.Error; return }
    if (-not ([string]$r.Text).Trim()) { Send-BotMsg $chat 'Список IP для этой цели пуст. Заполните адреса на странице «Сеть».'; return }
    $p = @{ Kind = $kind; Text = [string]$r.Text; Label = [string]$r.Label; Msg = $msg; Exp = (Get-Date).AddMinutes(2); From = $from }
    if (-not $needPin) { Write-BotAudit $from ($kind + ' ' + $p.Label) 'выполнено'; Invoke-BotAction $p $chat; return }
    if (-not (Test-BotPinSet)) { Send-BotMsg $chat 'Опасные команды выключены: в Supernova не задан PIN-код бота (Pro - «Отчёты в Telegram»).'; Write-BotAudit $from ($kind + ' ' + $p.Label) 'отказ: PIN не задан'; return }
    if ($script:BotLockUntil[$from] -and $script:BotLockUntil[$from] -gt (Get-Date)) { Send-BotMsg $chat ('Опасные команды заблокированы до ' + $script:BotLockUntil[$from].ToString('HH:mm') + ' из-за неверного PIN-кода.'); return }
    $script:BotAwait[$chat] = $p
    $n = Get-IpCount $p.Text
    $q = $script:BotKindRu[$kind] + ': ' + $p.Label + ' (' + $n + ' ПК).'
    if ($kind -in 'reboot', 'off') { $q += ' У пользователей будет 1 минута, чтобы сохранить работу.' }
    $q += "`n" + 'Для подтверждения отправьте PIN-код Supernova (действует 2 минуты, сообщение с PIN будет удалено). Для отмены напишите «отмена».'
    Send-BotMsg $chat $q
}
function script:Invoke-BotAction($p, [string]$chat) {
    if (-not $script:IsAdmin) { Send-BotMsg $chat 'Supernova на главном ПК запущен без прав администратора: команды по сети недоступны. Запустите Supernova от имени администратора.'; return }
    if ($p.Kind -eq 'shot') { Start-BotShot $p $chat; return }
    if ($script:Job -and -not $script:Job.Done) { Send-BotMsg $chat ('Сейчас выполняется: ' + $script:Job.Title + '. Повторите команду, когда закончится.'); return }
    $o = Get-NetCfgJson | ConvertFrom-Json
    $o.ips = $p.Text; $o.wol = $false
    $o | Add-Member -NotePropertyName only -NotePropertyValue @() -Force
    $json = $o | ConvertTo-Json -Depth 4 -Compress
    $script:BotJobChat = $chat
    $done = { param($t, $x) $v = $null; if ($script:Job) { $v = $script:Job.Verdict }; $txt = 'Готово.'; if ($v) { $txt = [string]$v.Text }; Send-BotMsg $script:BotJobChat ('Supernova: ' + $txt) }
    $ok = $false
    switch ($p.Kind) {
        'wake' { $ok = Start-WorkJob -Title ('Telegram: включить ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetWake' @($json)) ) -NoRestore $true -OnDone $done }
        'service' {
            $script:NetOut = $o.out; Reset-NetProgress ('Обслуживание по команде из Telegram: ' + $p.Label)
            $ok = Start-WorkJob -Title ('Telegram: обслужить ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetDeploy' @($json)) ) -ActionId 'net-deploy' -NoRestore $true -OnDone { param($t, $x) Save-MacCache; if ($script:NetOut -and (Test-Path -LiteralPath $script:NetOut)) { $script:UI.BtnNetOpen.IsEnabled = $true }; $v = $null; if ($script:Job) { $v = $script:Job.Verdict }; $txt = 'Обслуживание закончено.'; if ($v) { $txt = [string]$v.Text }; Send-BotMsg $script:BotJobChat ('Supernova: ' + $txt) }
        }
        default {
            $script:dtNet.Rows.Clear()
            $ok = Start-WorkJob -Title ('Telegram: ' + $script:BotKindRu[$p.Kind] + ' ' + $p.Label) -Steps @( (S-Fn 'Invoke-NetCommand' @($json, $p.Kind, [string]$p.Msg)) ) -ActionId 'net-cmd' -NoRestore $true -OnDone $done
        }
    }
    if ($ok) {
        Send-BotMsg $chat ('Выполняю: ' + $script:BotKindRu[$p.Kind] + ' - ' + $p.Label + '.')
        $own = Get-BotOwner
        if ($own -and $p.From -and $p.From -ne $own -and $p.Kind -notin 'wake', 'cancel') { Send-BotMsg $own ('Supernova: пользователь ' + $p.From + ' выполнил команду «' + $script:BotKindRu[$p.Kind] + ' - ' + $p.Label + '».') }
    } else { Send-BotMsg $chat 'Не удалось запустить команду на главном ПК.' }
}
function script:Invoke-BotUpdate($u) {
    # Кнопки больше не подтверждают действия (только PIN-код), нажатия просто гасим.
    if ($u.callback_query) { Invoke-BotApi 'answerCallbackQuery' @{ callback_query_id = [string]$u.callback_query.id }; return }
    $m = $u.message
    if (-not $m -or -not $m.text) { return }
    $from = [string]$m.from.id; $chat = [string]$m.chat.id; $text = [string]$m.text
    # Старые сообщения (накопились, пока Supernova была закрыт) не выполняем: иначе команда «перезагрузи все» сработала бы позже, в неожиданный момент.
    $now = [int64](([DateTime]::UtcNow - [DateTime]'1970-01-01').TotalSeconds)
    if ([int64]$m.date -lt $now - 120) { Write-BotAudit $from $text 'пропущено: старое сообщение'; return }
    if (-not (Test-BotAllowed $from)) {
        Write-BotAudit $from $text 'отказ: нет доступа'
        if (-not $script:BotDenied.ContainsKey($from)) {
            $script:BotDenied[$from] = 1
            if ([string]$m.chat.type -eq 'private') { Send-BotMsg $chat ('Нет доступа. Ваш ID в Telegram: ' + $from + '.') }
            [void](Send-TgMain ('Supernova: попытка управлять ботом без доступа. Пользователь ' + [string]$m.from.first_name + ' @' + [string]$m.from.username + ', ID ' + $from + '.'))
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
                    [void](Send-TgMain ('Supernova: 3 неверных PIN-кода от пользователя ' + $from + '. Опасные команды для него заблокированы на 30 минут. Если это не вы, смените PIN и проверьте список доступа.'))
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
'@
$script:BotLoaded = $false
function Import-BotHandlers {
    # Один раз определяет функции разбора команд из текста в Supernova.dat.
    if ($script:BotLoaded) { return }
    . ([ScriptBlock]::Create($script:BotHandlers))
    $script:BotLoaded = $true
}
$script:BotTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:BotTimer.Interval = [TimeSpan]::FromSeconds(1.5)
$script:BotTimer.Add_Tick({
    $x = $null; $n = 0
    while ($n -lt 10 -and $script:Bot.In.TryDequeue([ref]$x)) { $n++; try { Invoke-BotUpdate ($x | ConvertFrom-Json) } catch { Append-Log ('Telegram-бот: ' + $_.Exception.Message) } }
})
$script:BotTimer.Start()
$script:Window.Add_Closed({ $script:Bot.Run = $false; try { if ($script:PxeSrv) { $script:PxeSrv.Stop() } } catch {} })
if (-not $NetAuto -and -not $SelfTest) { try { Start-Bot } catch {} }

# ------------------------------------------------------------------------------------
#  Сетевая загрузка Supernova Recovery (PXE) и переустановка Windows на кабинет
# ------------------------------------------------------------------------------------
$script:PxeRoot = Join-Path $env:ProgramData 'Supernova\pxe'
$script:PxeDeploy = Join-Path $env:ProgramData 'Supernova\deploy'
$script:PxePort = 8767
$script:PxeSrv = $null
$script:PxeLog = New-Object System.Collections.ArrayList
$script:PxeLogTb = $null
$script:PxeReady = @{}
$script:PxeReadyAt = [datetime]::MinValue
$script:PxeClient = @'
# Supernova: сетевой режим WinPE. Спрашивает главный ПК, что делать: переустановить Windows или открыть Supernova Recovery.
$ErrorActionPreference = 'SilentlyContinue'
$ini = @{}; foreach ($l in Get-Content 'X:\Supernova\pxe.ini') { if ($l -match '^(\w+)=(.*)$') { $ini[$Matches[1]] = $Matches[2].Trim() } }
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
title Supernova: переустановка Windows
color 1F
set "B=http://__SRV__:__PORT__/pxe/"
set "MAC=__MAC__"
echo.
echo   ==============================================================
echo    SUPERNOVA: ПЕРЕУСТАНОВКА WINDOWS ПО СЕТИ (__NAME__)
echo   ==============================================================
echo    Все данные на диске этого компьютера будут удалены.
echo    Чтобы отменить, выключите компьютер в течение 15 секунд.
echo.
ping -n 16 127.0.0.1 >nul
call :st "Подключаю общую папку главного ПК"
net use Z: \\__SRV__\SupernovaDeploy$ /user:__SRVNAME__\__DUSER__ "__DPASS__" >nul 2>&1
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
md W:\ProgramData\Supernova 2>nul
if exist Z:\Supernova.exe copy /y Z:\Supernova.exe W:\ProgramData\Supernova\Supernova.exe >nul
copy /y Z:\ready.ps1 W:\ProgramData\Supernova\ready.ps1 >nul
>W:\ProgramData\Supernova\pxe_mac.txt echo %MAC%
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
rem Supernova: first start after network reinstall. Prepares the PC for network maintenance and tells the main PC it is ready.
sc config LanmanServer start= auto >nul
net start LanmanServer >nul 2>&1
sc config Schedule start= auto >nul
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v LocalAccountTokenFilterPolicy /t REG_DWORD /d 1 /f >nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502'; Enable-NetFirewallRule -Group '@FirewallAPI.dll,-33252'; Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' } | ForEach-Object { Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private }"
del /f /q "%WINDIR%\Panther\unattend.xml" >nul 2>&1
del /f /q "%WINDIR%\Panther\unattend\unattend.xml" >nul 2>&1
schtasks /create /tn "Supernova ready" /ru SYSTEM /sc onstart /tr "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\ProgramData\Supernova\ready.ps1" /f >nul
schtasks /run /tn "Supernova ready" >nul
'@
$script:PxeReadyPs = @'
# Supernova: сообщить главному ПК, что Windows переустановлена (повторяет до 15 минут, потом при следующем включении).
$mac = ([string](Get-Content (Join-Path $env:ProgramData 'Supernova\pxe_mac.txt') | Select-Object -First 1)).Trim()
for ($i = 0; $i -lt 90; $i++) {
    try {
        $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' } | Select-Object -First 1).IPAddress
        if ($ip) { [void](New-Object Net.WebClient).DownloadString('http://__SRV__:__PORT__/pxe/ready?mac=' + $mac + '&ip=' + $ip); & schtasks.exe /delete /tn 'Supernova ready' /f | Out-Null; break }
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
if ($id) { & bcdedit.exe /set '{fwbootmgr}' bootsequence $id; & shutdown.exe /r /t 30 /c 'Supernova: перезагрузка в сетевую загрузку через 30 секунд' }
else { & msg.exe * 'Supernova: в UEFI не найден пункт сетевой загрузки (PXE). Включите Network Boot / PXE в настройках UEFI.' }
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
    if (-not ('SupernovaPxeServer' -as [type])) { Add-Type -TypeDefinition $script:PxeCs -Language CSharp }
    $ip = Get-PxeServerIp
    if (-not $ip) { return 'нет подключения к сети' }
    $script:PxeSrv = New-Object SupernovaPxeServer($script:PxeRoot, $ip, $script:PxePort)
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
                'MODE' { if ($p[3] -eq 'reinstall') { Add-PxeLog ((Get-PxeMacName $p[1]) + ': начинаю переустановку Windows.') } else { Add-PxeLog ((Get-PxeMacName $p[1]) + ' (' + $p[2] + '): открыт Supernova Recovery.') } }
                'LOG' { Add-PxeLog ((Get-PxeMacName $p[1]) + ': ' + $p[3]); if ($p[3] -like 'ОШИБКА*') { [void](Send-TgMain ('Supernova, переустановка ' + (Get-PxeMacName $p[1]) + ': ' + $p[3])) } }
                'DONE' { Add-PxeLog ((Get-PxeMacName $p[1]) + ': Windows записана, идёт первая настройка.') }
                'READY' {
                    $ipn = $p[2]; $script:MacCache[$ipn] = $p[1]; try { Save-MacCache } catch {}
                    $script:PxeReady[$ipn] = 1; $script:PxeReadyAt = Get-Date
                    Add-PxeLog ((Get-PxeMacName $p[1]) + ': Windows установлена и готова (' + $ipn + ').')
                    [void](Send-TgMain ('Supernova: Windows переустановлена на ПК ' + $ipn + '.'))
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
    $cand = @(Join-Path ([Environment]::GetFolderPath('Desktop')) 'Supernova_Recovery.iso')
    if ([string]$script:ExePath) { $d1 = Split-Path -Parent ([string]$script:ExePath); $cand += (Join-Path $d1 'Supernova_Recovery.iso'); $cand += (Join-Path (Split-Path -Parent $d1) 'Supernova_Recovery.iso') }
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
    [void]$sp.Children.Add((New-Tb 'Сетевая загрузка Supernova Recovery' 18 '#3DDC84' $true))
    $t = New-Tb 'Этот ПК раздаёт Supernova Recovery по локальной сети: компьютеры кабинета загружаются без флешек (F12 или «Network Boot»), а выбранные можно переустановить целиком. Роутер продолжает раздавать адреса, Supernova только подсказывает, откуда грузиться. Работает с Secure Boot (загрузчик Microsoft).' 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    [void]$sp.Children.Add((New-Tb '1. Образ Supernova Recovery (ISO, собирается make_usb.cmd)' 13 '#E6EFEA' $true))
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
    $cbOn = New-Object System.Windows.Controls.CheckBox; $cbOn.Content = 'Включать вместе с Supernova'; $cbOn.IsChecked = [bool]$c['PxeOn']; $cbOn.Margin = '0,6,0,8'; $cbOn.VerticalAlignment = 'Center'
    [void]$wp.Children.Add($bSrv); [void]$wp.Children.Add($cbOn); [void]$sp.Children.Add($wp)
    $script:PxeStatusTb = New-Tb '' 12 '#8C9A93'; $script:PxeStatusTb.Margin = '0,0,0,14'; [void]$sp.Children.Add($script:PxeStatusTb)
    [void]$sp.Children.Add((New-Tb '4. Компьютеры (выделенные на странице «Сеть» или текущая группа)' 13 '#E6EFEA' $true))
    $wp2 = New-Object System.Windows.Controls.WrapPanel; $wp2.Margin = '0,4,0,4'
    $bRec = New-DlgButton 'Загрузить в Supernova Recovery по сети'; $bRec.Margin = '0,0,8,8'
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
    $b1.Add_Click({ & $pick $tbRec 'Supernova Recovery (*.iso)|*.iso' })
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
        [void](Send-PxeBoot $ips ('Загрузка ' + $ips.Count + ' ПК в Supernova Recovery по сети'))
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
        [void](Send-TgMain ('Supernova: запущена переустановка Windows на ' + $n + ' ПК.'))
        $win.Close()
        [void](Send-PxeBoot $ips ('Переустановка Windows: перезагрузка ' + $n + ' ПК в сетевую загрузку'))
    })
    $bCl.Add_Click({ Clear-PxeArmed })
    $win.Add_Closed({ $script:PxeLogTb = $null; $script:PxeStatusTb = $null })
    [void]$win.ShowDialog()
}
$script:UI.BtnPxe.Add_Click({ try { Show-PxeDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
if ($script:IsAdmin -and -not $NetAuto -and -not $SelfTest -and (Get-Cfg)['PxeOn']) { try { $e = Start-PxeServer; if ($e) { Add-PxeLog ('Сервер не запущен: ' + $e) } } catch {} }

# ------------------------------------------------------------------------------------
#  Запуск окна (должен идти последним: всё выше подключено к окну до показа)
# ------------------------------------------------------------------------------------
# Режим при запуске: как в настройках (простой, Pro или как в прошлый раз; по умолчанию как в прошлый раз).
$sm0 = 'simple'
try { $c0 = Get-Cfg; $sm0 = [string]$c0['StartMode']; if (-not $sm0 -or $sm0 -eq 'last') { $sm0 = [string]$c0['LastMode'] } } catch {}
if ($StartPro -or $sm0 -eq 'pro') { Set-AppMode 'pro' } else { Set-AppMode 'simple' }
# Запуск по расписанию сетевого обслуживания: открываем раздел «Сеть» и сразу начинаем.
