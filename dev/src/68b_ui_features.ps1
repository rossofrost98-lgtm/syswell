# ------------------------------------------------------------------------------------
#  2.2: BitLocker, сброс браузера, реклама Windows, снимок экрана ПК (сеть, веб-панель, Telegram)
# ------------------------------------------------------------------------------------

# --- Снимок экрана. Этот код выполняется на ПК, экран которого снимается, от имени вошедшего пользователя. ---
$script:ShotUserPs = @'
param([string]$dir, [bool]$quiet = $false)
$ErrorActionPreference = 'Stop'
$u = ($env:USERNAME -replace '[^\w\.-]', '_')
try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    # Без этого на экранах с масштабом 125-150% снимается только часть экрана.
    try { Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class SwShotDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'; [void][SwShotDpi]::SetProcessDPIAware() } catch {}
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $g.Dispose()
    $img = $bmp
    if ($b.Width -gt 1920) {
        $h = [int]($b.Height * 1920 / $b.Width); $img = New-Object System.Drawing.Bitmap 1920, $h
        $g2 = [System.Drawing.Graphics]::FromImage($img); $g2.InterpolationMode = 'HighQualityBicubic'; $g2.DrawImage($bmp, 0, 0, 1920, $h); $g2.Dispose(); $bmp.Dispose()
    }
    $enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
    $ep = New-Object System.Drawing.Imaging.EncoderParameters 1
    $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]70)
    $f = Join-Path $dir ('shot_' + $u + '.jpg')
    $img.Save($f + '.tmp', $enc, $ep); $img.Dispose()
    Move-Item -LiteralPath ($f + '.tmp') -Destination $f -Force
    # Пользователь видит, что экран сняли.
    if (-not $quiet) { try {
        $ni = New-Object System.Windows.Forms.NotifyIcon; $ni.Icon = [System.Drawing.SystemIcons]::Information; $ni.Visible = $true
        $ni.ShowBalloonTip(5000, 'Supernova', 'Администратор сделал снимок экрана этого компьютера.', 'Info'); Start-Sleep -Seconds 6; $ni.Dispose()
    } catch {} }
    $f
} catch {
    [IO.File]::WriteAllText((Join-Path $dir ('err_' + $u + '.txt')), $_.Exception.Message)
}
'@
# Выполняется в отдельном потоке на главном ПК (окно, веб-панель, Telegram). Возвращает 'OK|файл' или 'ERR|причина'.
$script:ShotSb = {
    param($ip, $user, $pass, $out, $userPs, $local)
    $utf = New-Object System.Text.UTF8Encoding $true
    if ($local) {
        $d = Join-Path $env:TEMP ('syswell-shot-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); [void](New-Item -ItemType Directory -Force -Path $d)
        try {
            $f = & ([scriptblock]::Create($userPs)) $d $true
            $j = @(Get-ChildItem -LiteralPath $d -Filter '*.jpg' -ErrorAction SilentlyContinue)[0]
            if (-not $j) { $e = @(Get-ChildItem -LiteralPath $d -Filter 'err_*.txt' -ErrorAction SilentlyContinue)[0]; if ($e) { return ('ERR|' + [IO.File]::ReadAllText($e.FullName)) }; return 'ERR|снимок не получился' }
            Copy-Item -LiteralPath $j.FullName -Destination $out -Force; return ('OK|' + $out)
        } finally { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $share = '\\' + $ip + '\C$'
    if ($user) { $o = & net.exe use $share $pass ('/user:' + $user) 2>&1 } else { $o = & net.exe use $share 2>&1 }
    if (-not (Test-Path -LiteralPath ($share + '\Windows'))) { return ('ERR|Нет доступа к ПК: ' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $rd = $share + '\ProgramData\Supernova\shot'
    $cred = @(); if ($user) { $cred = @('/u', $user, '/p', $pass) }
    try {
        if (Test-Path -LiteralPath $rd) { Remove-Item -Path ($rd + '\*') -Force -ErrorAction SilentlyContinue }
        [void](New-Item -ItemType Directory -Force -Path $rd -ErrorAction Stop)
        [IO.File]::WriteAllText($rd + '\user.ps1', $userPs, $utf)
        $run = @'
$d = 'C:\ProgramData\Supernova\shot'
& icacls.exe $d /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
$a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $d + '\user.ps1" -dir "' + $d + '"')
$p = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
$s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
Register-ScheduledTask -TaskName 'Supernova shot' -Action $a -Principal $p -Settings $s -Force | Out-Null
Start-ScheduledTask -TaskName 'Supernova shot'
for ($i = 0; $i -lt 30; $i++) { Start-Sleep -Seconds 1; if (@(Get-ChildItem -LiteralPath $d -Include '*.jpg', 'err_*.txt' -Recurse -ErrorAction SilentlyContinue).Count) { break } }
Start-Sleep -Seconds 7
Unregister-ScheduledTask -TaskName 'Supernova shot' -Confirm:$false -ErrorAction SilentlyContinue
if (-not @(Get-ChildItem -LiteralPath $d -Filter '*.jpg' -ErrorAction SilentlyContinue).Count) {
    $who = @(Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue | ForEach-Object { $_.UserName } | Where-Object { $_ })
    if (-not $who.Count) { [IO.File]::WriteAllText($d + '\none.txt', 'на этом ПК сейчас никто не вошёл в Windows') }
    elseif (Get-Process -Name LogonUI -ErrorAction SilentlyContinue) { [IO.File]::WriteAllText($d + '\none.txt', 'экран заблокирован (вошёл ' + ($who -join ', ') + ')') }
    else { [IO.File]::WriteAllText($d + '\none.txt', 'снимок не получился (вошёл ' + ($who -join ', ') + ')') }
}
'@
        [IO.File]::WriteAllText($rd + '\run.ps1', $run, $utf)
    } catch { [void](& net.exe use $share /delete /y 2>&1); return ('ERR|' + $_.Exception.Message) }
    $ca = @('/create', '/s', $ip) + $cred + @('/ru', 'SYSTEM', '/sc', 'once', '/st', '23:59', '/tn', 'Supernova shotrun', '/tr', 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\Supernova\shot\run.ps1', '/rl', 'highest', '/f')
    $o = & schtasks.exe @ca 2>&1
    if ($LASTEXITCODE -ne 0) { [void](& net.exe use $share /delete /y 2>&1); return ('ERR|' + ((($o | Out-String) -replace '\s+', ' ').Trim())) }
    $o = & schtasks.exe @(@('/run', '/s', $ip) + $cred + @('/tn', 'Supernova shotrun')) 2>&1
    $res = 'ERR|ПК не прислал снимок за минуту'
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 1
        $j = @(Get-ChildItem -LiteralPath $rd -Filter '*.jpg' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        if ($j.Count) { Start-Sleep -Milliseconds 500; try { Copy-Item -LiteralPath $j[0].FullName -Destination $out -Force -ErrorAction Stop; $res = 'OK|' + $out } catch { $res = 'ERR|' + $_.Exception.Message }; break }
        $n = Join-Path $rd 'none.txt'
        if (Test-Path -LiteralPath $n) { $res = 'ERR|' + [IO.File]::ReadAllText($n); break }
    }
    if ($res -like 'ERR|*') { $e = @(Get-ChildItem -LiteralPath $rd -Filter 'err_*.txt' -ErrorAction SilentlyContinue)[0]; if ($e) { $res = 'ERR|' + [IO.File]::ReadAllText($e.FullName) } }
    [void](& schtasks.exe @(@('/delete', '/s', $ip) + $cred + @('/tn', 'Supernova shotrun', '/f')) 2>&1)
    Start-Sleep -Seconds 8
    Remove-Item -LiteralPath $rd -Recurse -Force -ErrorAction SilentlyContinue
    [void](& net.exe use $share /delete /y 2>&1)
    return $res
}
$script:ShotDir = Join-Path $env:SUPERNOVA_ROOT 'Supernova\shots'
$script:ShotJobs = New-Object System.Collections.ArrayList
function Get-ShotFile([string]$ip) {
    [void](New-Item -ItemType Directory -Force -Path $script:ShotDir)
    # Старые снимки (больше суток) удаляются: на них чужие экраны.
    try { Get-ChildItem -LiteralPath $script:ShotDir -Filter '*.jpg' | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue } catch {}
    return (Join-Path $script:ShotDir ('экран_' + $ip + '_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.jpg'))
}
function Test-ShotLocal([string]$ip) { return ($ip -in @('127.0.0.1', 'localhost') -or (@(Get-MyIpsUi) -contains $ip)) }
# Снимок в фоне; по готовности вызывается Complete-NetShot с тем же контекстом ($ctx: Kind = 'ui' или 'bot', Chat, Label).
function Start-NetShot([string]$ip, $ctx) {
    $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'STA'; $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    $f = Get-ShotFile $ip
    [void]$ps.AddScript($script:ShotSb.ToString()).AddArgument($ip).AddArgument($script:UI.TbNetUser.Text.Trim()).AddArgument($script:UI.PbNetPass.Password).AddArgument($f).AddArgument($script:ShotUserPs).AddArgument((Test-ShotLocal $ip))
    [void]$script:ShotJobs.Add(@{ PS = $ps; RS = $rs; H = $ps.BeginInvoke(); Ip = $ip; Ctx = $ctx; Start = (Get-Date) })
    $script:ShotTimer.Start()
}
$script:ShotTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ShotTimer.Interval = [TimeSpan]::FromSeconds(1)
$script:ShotTimer.Add_Tick({
    foreach ($j in @($script:ShotJobs)) {
        if (-not $j.H.IsCompleted) { continue }
        [void]$script:ShotJobs.Remove($j)
        $r = 'ERR|нет ответа'
        try { $r = [string](@($j.PS.EndInvoke($j.H)) | Select-Object -Last 1) } catch { $r = 'ERR|' + $_.Exception.Message }
        try { $j.PS.Dispose(); $j.RS.Close() } catch {}
        try { Complete-NetShot $j.Ip $r $j.Ctx } catch { Append-Log ('Снимок экрана: ' + $_.Exception.Message) }
    }
    if ($script:ShotJobs.Count -eq 0) { $script:ShotTimer.Stop() }
})
function Complete-NetShot([string]$ip, [string]$r, $ctx) {
    $ok = $r.StartsWith('OK|'); $msg = $r.Substring($r.IndexOf('|') + 1)
    Append-Log ((T 'Снимок экрана') + ' ' + $ip + ': ' + $(if ($ok) { 'ok' } else { $msg }))
    if ($ctx.Kind -eq 'bot') {
        if ($ok) { Send-BotPhoto $ctx.Chat $msg ('Экран ' + $ctx.Label + ', ' + (Get-Date).ToString('HH:mm')); Remove-Item -LiteralPath $msg -Force -ErrorAction SilentlyContinue }
        else { Send-BotMsg $ctx.Chat ('Снимок экрана ' + $ctx.Label + ' не получился: ' + $msg) }
        return
    }
    if ($script:UI['BtnNetShot']) { $script:UI['BtnNetShot'].IsEnabled = $true }
    if ($ok) { Show-ShotWindow $msg $ctx.Label $ip } else { Show-Msg ((T 'Снимок экрана не получился:') + ' ' + $msg) '' 'Warning' }
}
function Show-ShotWindow([string]$file, [string]$label, [string]$ip) {
    $win = New-DarkWindow ((T 'экран') + ' ' + $label) 1100 720
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '12'
    $bar = New-Object System.Windows.Controls.StackPanel; $bar.Orientation = 'Horizontal'; $bar.Margin = '0,0,0,8'; [System.Windows.Controls.DockPanel]::SetDock($bar, 'Top')
    $t = New-Tb ($label + ', ' + (Get-Date).ToString('HH:mm:ss')) 14 '#3DDC84' $true; $t.VerticalAlignment = 'Center'; $t.Margin = '0,0,16,0'; [void]$bar.Children.Add($t)
    $bAgain = New-DlgButton (T 'Снять ещё раз'); $bSave = New-DlgButton (T 'Сохранить на Рабочий стол'); [void]$bar.Children.Add($bAgain); [void]$bar.Children.Add($bSave)
    [void]$dp.Children.Add($bar)
    $im = New-Object System.Windows.Controls.Image; $im.Stretch = 'Uniform'
    $bi = New-Object System.Windows.Media.Imaging.BitmapImage; $bi.BeginInit(); $bi.CacheOption = 'OnLoad'; $bi.UriSource = New-Object Uri($file); $bi.EndInit(); $im.Source = $bi
    [void]$dp.Children.Add($im)
    $win.Content = $dp
    $script:ShotWin = @{ Win = $win; File = $file; Label = $label; Ip = $ip }
    $bSave.Add_Click({ try { $to = Join-Path ([Environment]::GetFolderPath('Desktop')) (Split-Path $script:ShotWin.File -Leaf); Copy-Item -LiteralPath $script:ShotWin.File -Destination $to -Force; Show-Msg ((T 'Снимок сохранён:') + ' ' + $to) } catch { Show-Msg $_.Exception.Message '' 'Warning' } })
    $bAgain.Add_Click({ $w = $script:ShotWin; $w.Win.Close(); Start-NetShot $w.Ip @{ Kind = 'ui'; Label = $w.Label } })
    [void]$win.Show()
}
function Start-NetShotUi {
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    $sel = @(Get-NetSelectedIps)
    if ($sel.Count -ne 1) { Show-Msg (T 'Выделите в таблице один компьютер, экран которого нужно увидеть.') ''; return }
    $ip = $sel[0]; $name = [string]((Get-NetRow $ip)['Name'])
    $label = $(if ($name) { $name + ' (' + $ip + ')' } else { $ip })
    $script:UI['BtnNetShot'].IsEnabled = $false
    Append-Log ((T 'Снимаю экран') + ' ' + $label + '...')
    Start-NetShot $ip @{ Kind = 'ui'; Label = $label }
}
# Фото в Telegram (sendPhoto, multipart/form-data).
function Send-BotPhoto([string]$chat, [string]$file, [string]$caption) {
    $tok = Unprotect-Secret ([string](Get-Cfg)['TgToken']); if (-not $tok -or -not $chat) { return }
    try {
        Add-Type -AssemblyName System.Net.Http
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        $hc = New-Object System.Net.Http.HttpClient; $hc.Timeout = [TimeSpan]::FromSeconds(60)
        $mp = New-Object System.Net.Http.MultipartFormDataContent
        $mp.Add((New-Object System.Net.Http.StringContent($chat)), 'chat_id')
        $mp.Add((New-Object System.Net.Http.StringContent($caption, [Text.Encoding]::UTF8)), 'caption')
        $fc = New-Object System.Net.Http.ByteArrayContent (, [IO.File]::ReadAllBytes($file))
        $fc.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/jpeg')
        $mp.Add($fc, 'photo', 'screen.jpg')
        $r = $hc.PostAsync('https://api.telegram.org/bot' + $tok + '/sendPhoto', $mp).Result
        if (-not $r.IsSuccessStatusCode) { Send-BotMsg $chat ('Снимок не отправился: ' + [int]$r.StatusCode) }
        $hc.Dispose()
    } catch { Send-BotMsg $chat ('Снимок не отправился: ' + $_.Exception.Message) }
}
function Start-BotShot($p, [string]$chat) {
    $ip = ([string]$p.Text).Trim()
    if ($ip -notmatch '^\d+\.\d+\.\d+\.\d+$') { Send-BotMsg $chat 'Снимок экрана можно сделать только для одного ПК: напишите его имя или IP, например «экран ПК-05».'; return }
    Send-BotMsg $chat ('Снимаю экран ' + $p.Label + '. Это займёт до минуты.')
    $own = Get-BotOwner
    if ($own -and $p.From -and $p.From -ne $own) { Send-BotMsg $own ('Supernova: пользователь ' + $p.From + ' сделал снимок экрана ' + $p.Label + '.') }
    Start-NetShot $ip @{ Kind = 'bot'; Chat = $chat; Label = $p.Label }
}

# --- Иконка плитки в цветном квадрате со свечением (дизайн 2026); цвет выбирается по имени кнопки ---
# Цвет иконки - по смыслу плитки (как в разметке окна): сеть голубая, безопасность фиолетовая,
# обслуживание синее, устройства и программы бирюзовые, проверки зелёные.
$script:IcoPalette = @{ green = @('#22E07A', '#1E7A4A', '#0C3520'); rose = @('#FF5FA8', '#702A52', '#3A1028'); purple = @('#B26BFF', '#4A2A7C', '#22123F'); teal = @('#2EE6B0', '#1A6B55', '#0B2E26'); blue = @('#4C8DFF', '#1E3A70', '#0D1B3A') }
$script:IcoRules = @(
    @('rose', 'интернет|сеть|сети|сетев|wi-?fi|dns|прокси|\bip\b|скорост|подключ|роутер|удалённ\w* (доступ|управл|помощ|рабоч|подключ)|удаленн\w* (доступ|управл|помощ|рабоч|подключ)'),
    @('purple', 'безопас|bitlocker|эцп|egov|актива|ключ|вирус|пароль|защит|лиценз|шифр|права|резервн|восстановл|откат|отмен|копия'),
    @('blue', 'обслуж|очист|мусор|реклам|браузер|автозагруз|реестр|обновл|удал|оптимиз|ускор|sfc|dism|исправ|ремонт|сброс|переезд|win\+r|команд|настрой|мало места'),
    @('teal', 'устройств|драйвер|диск|ssd|hdd|принтер|печат|батаре|звук|экран|монитор|память|процессор|система\b|время работы|winget|программ|приложен|установ'),
    @('green', 'диагност|провер|отчёт|отчет|паспорт|журнал|ошиб|справоч|сведен|оценк'))
function Get-IcoColorKey([string]$title) {
    $t = $title.ToLowerInvariant()
    foreach ($r in $script:IcoRules) { if ($t -match $r[1]) { return $r[0] } }
    return 'teal'
}
function New-IcoBox([string]$icon, [string]$title) {
    $c = $script:IcoPalette[(Get-IcoColorKey $title)]
    $bx = New-Object System.Windows.Controls.Border
    try { $bx.Style = $script:Window.FindResource('IcoBox') } catch {}
    $bx.Width = 48; $bx.Height = 48; $bx.VerticalAlignment = 'Center'
    $bx.BorderBrush = Br ('#55' + $c[0].Substring(1))
    $g = New-Object System.Windows.Media.LinearGradientBrush; $g.StartPoint = '0,0'; $g.EndPoint = '1,1'
    [void]$g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br $c[1]).Color), 0))
    [void]$g.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br $c[2]).Color), 1))
    $bx.Background = $g
    $fx = New-Object System.Windows.Media.Effects.DropShadowEffect; $fx.Color = (Br $c[0]).Color; $fx.BlurRadius = 20; $fx.ShadowDepth = 0; $fx.Opacity = 0.4; $bx.Effect = $fx
    $tb = New-Object System.Windows.Controls.TextBlock; $tb.Text = $icon
    try { $tb.Style = $script:Window.FindResource('Ico') } catch {}
    $tb.FontSize = 21; $tb.Foreground = Br $c[0]
    $bx.Child = $tb
    if ($script:IconsPlain) { Set-IcoBoxPlain $bx $true }
    return $bx
}
# --- Стиль значков: цветные или обычные (одного спокойного цвета) ---
$script:IcoOrig = @{}
function Get-PlainIcoBrushes {
    $l = ($script:Theme -eq 'light')
    return @{ Bg = $script:BC.ConvertFromString($(if ($l) { '#B3FFFFFF' } else { '#14FFFFFF' })); Bd = $script:BC.ConvertFromString($(if ($l) { '#1F000000' } else { '#2EFFFFFF' })); Fg = $script:BC.ConvertFromString($(if ($l) { '#2A3631' } else { '#DCE8E2' })) }
}
function Set-IcoBoxPlain($bx, [bool]$plain) {
    if (-not ($bx -is [System.Windows.Controls.Border])) { return }
    $tb = $bx.Child
    if ($plain) {
        if (-not $script:IcoOrig.ContainsKey($bx)) { $script:IcoOrig[$bx] = @($bx.Background, $bx.BorderBrush, $bx.Effect, $(if ($tb -is [System.Windows.Controls.TextBlock]) { $tb.Foreground } else { $null })) }
        $pb = Get-PlainIcoBrushes
        $bx.Background = $pb.Bg; $bx.BorderBrush = $pb.Bd; $bx.Effect = $null
        if ($tb -is [System.Windows.Controls.TextBlock]) { $tb.Foreground = $pb.Fg }
    } elseif ($script:IcoOrig.ContainsKey($bx)) {
        $o = $script:IcoOrig[$bx]; $bx.Background = $o[0]; $bx.BorderBrush = $o[1]; $bx.Effect = $o[2]
        if ($tb -is [System.Windows.Controls.TextBlock] -and $o[3]) { $tb.Foreground = $o[3] }
    }
}
function Set-IconStyle([bool]$plain) {
    $script:IconsPlain = $plain
    $st = $null; try { $st = $script:Window.FindResource('IcoBox') } catch { return }
    $stack = New-Object System.Collections.Stack; $stack.Push($script:Window)
    while ($stack.Count) {
        $e = $stack.Pop()
        if ($e -is [System.Windows.Controls.Border] -and $e.Style -eq $st) { Set-IcoBoxPlain $e $plain }
        if ($e -is [System.Windows.DependencyObject]) { foreach ($c in [System.Windows.LogicalTreeHelper]::GetChildren($e)) { if ($c -is [System.Windows.DependencyObject]) { $stack.Push($c) } } }
    }
}
# --- Кнопки-плитки (как в разметке окна) ---
function New-FeatTile([string]$name, [string]$icon, [string]$title, [string]$sub, [string]$style = 'Tile') {
    $b = New-Object System.Windows.Controls.Button; $b.Name = $name
    try { $b.Style = $script:Window.FindResource($style) } catch {}
    $dp = New-Object System.Windows.Controls.DockPanel
    $ic = New-IcoBox $icon $title
    [System.Windows.Controls.DockPanel]::SetDock($ic, 'Left'); [void]$dp.Children.Add($ic)
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.VerticalAlignment = 'Center'; $sp.Margin = '14,0,0,0'
    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = (T $title); try { $t1.Style = $script:Window.FindResource('TileTitle') } catch {}
    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = (T $sub); try { $t2.Style = $script:Window.FindResource('TileSub') } catch {}
    [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2); [void]$dp.Children.Add($sp)
    $b.Content = $dp
    $script:UI[$name] = $b
    return $b
}
function Add-AfterElement($anchor, $el) {
    $p = $anchor.Parent
    if ($p -is [System.Windows.Controls.Panel]) { $i = $p.Children.IndexOf($anchor); $p.Children.Insert($i + 1, $el); return $true }
    return $false
}
function Show-DebloatDialog {
    $win = New-DarkWindow (T 'Реклама и мусор Windows') 600 470
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb (T 'Убрать рекламу и мусор Windows') 18 '#3DDC84' $true))
    $d = New-Tb (T 'Supernova удалит предустановленные игры и рекламные приложения и выключит рекламу и советы. Перед этим создаётся точка восстановления, а всё сделанное можно вернуть кнопкой «Отменить изменения за сегодня».') 13 '#9FB5A8'; $d.Margin = '0,6,0,12'; [void]$sp.Children.Add($d)
    $cbs = @{}
    foreach ($o in @(@('a', 'Игры и рекламные приложения, реклама в «Пуске», Проводнике и на экране блокировки', $true), @('t', 'Советы, подсказки и «Давайте завершим настройку»', $true), @('c', 'Copilot (помощник Microsoft с ИИ)', $false), @('r', 'Recall (Windows 11: делает снимки экрана для поиска)', $false))) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Content = (T $o[1]); $cb.IsChecked = $o[2]; $cb.Margin = '0,4,0,4'; [void]$sp.Children.Add($cb); $cbs[$o[0]] = $cb
    }
    $h = New-Tb (T 'Встроенные программы (Фотографии, Калькулятор, Магазин, Xbox) не удаляются.') 12 '#7F9A8B'; $h.Margin = '0,8,0,0'; [void]$sp.Children.Add($h)
    $row = New-Object System.Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'; $row.Margin = '0,18,0,0'
    $bScan = New-DlgButton (T 'Показать, что найдено'); $bScan.Margin = '0,0,8,0'; $bGo = New-DlgButton (T 'Убрать') 'BtnGreen'
    [void]$row.Children.Add($bScan); [void]$row.Children.Add($bGo); [void]$sp.Children.Add($row)
    $win.Content = $sp
    $script:Db = @{ Win = $win; Cbs = $cbs }
    $get = { $o = ''; foreach ($k in 'a', 't', 'c', 'r') { if ($script:Db.Cbs[$k].IsChecked) { $o += $k } }; $o }
    $script:Db.Get = $get
    $bScan.Add_Click({ $o = & $script:Db.Get; if (-not $o) { return }; $script:Db.Win.Close(); [void](Start-WorkJob -Title (T 'Поиск рекламы и мусора Windows') -Steps @( (S-Fn 'Invoke-Debloat' @($o, $true)) ) -NoRestore $true) })
    $bGo.Add_Click({
        $o = & $script:Db.Get; if (-not $o) { return }
        $script:Db.Win.Close()
        Set-CfgValue 'DebloatOpts' $o
        [void](Start-WorkJob -Title (T 'Убрать рекламу и мусор Windows') -Steps @( (S-Fn 'Invoke-Debloat' @($o, $false)) ) -ActionId 'debloat' -NeedAdmin $true -Risk 'medium' -Warn (T 'Будут удалены рекламные приложения и выключены реклама и советы Windows.'))
    })
    [void]$win.ShowDialog()
}
function Initialize-Features22 {
    $ui = $script:UI
    # Pro: плитки рядом с «Паспортом компьютера».
    if ($ui.BtnPassport) {
        $t3 = New-FeatTile 'BtnDebloat' ([string][char]0xE74D) 'Реклама и мусор Windows' 'игры, реклама в «Пуске», советы, Copilot и Recall'
        $t2 = New-FeatTile 'BtnBrowserReset' ([string][char]0xE774) 'Сбросить браузер' 'Chrome, Edge, Яндекс: убрать чужую стартовую страницу и расширения'
        $t1 = New-FeatTile 'BtnBitLocker' ([string][char]0xE72E) 'BitLocker' 'шифрование дисков и ключ восстановления'
        foreach ($t in $t3, $t2, $t1) { [void](Add-AfterElement $ui.BtnPassport $t) }
    }
    # Простой режим: две большие кнопки под основными.
    if ($ui.SimpleWizPanel -and $ui.SimpleWizPanel.Parent -is [System.Windows.Controls.Panel]) {
        $g = New-Object System.Windows.Controls.Primitives.UniformGrid; $g.Columns = 4; $g.Name = 'SimpleMorePanel'
        [void]$g.Children.Add((New-FeatTile 'BtnSimpleBrowser' ([string][char]0xE774) 'Вернуть браузер как было' 'убрать навязанные расширения и стартовые страницы'))
        [void]$g.Children.Add((New-FeatTile 'BtnSimpleDebloat' ([string][char]0xE74D) 'Убрать рекламу Windows' 'игры, реклама в «Пуске» и советы'))
        [void](Add-AfterElement $ui.SimpleWizPanel $g)
        $ui['SimpleMorePanel'] = $g
    }
    # Сеть: снимок экрана и ключи BitLocker.
    if ($ui.BtnNetMsg) {
        $b = New-Object System.Windows.Controls.Button; $b.Content = (T 'Снимок экрана'); $b.ToolTip = (T 'Показать, что сейчас на экране выделенного ПК'); try { $b.Style = $script:Window.FindResource('BtnGhost') } catch {}
        [void](Add-AfterElement $ui.BtnNetMsg $b); $ui['BtnNetShot'] = $b
        $b.Add_Click({ try { Start-NetShotUi } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })
    }
    if ($ui.BtnNetHistory) {
        $b = New-Object System.Windows.Controls.Button; $b.Content = (T 'Ключи BitLocker'); $b.ToolTip = (T 'Ключи восстановления BitLocker, собранные с ПК при обслуживании'); try { $b.Style = $script:Window.FindResource('BtnGhost') } catch {}
        [void](Add-AfterElement $ui.BtnNetHistory $b); $ui['BtnNetBlKeys'] = $b
        $b.Add_Click({
            $f = Join-Path $env:SUPERNOVA_ROOT 'Supernova\Ключи BitLocker\Ключи BitLocker.csv'
            if (Test-Path -LiteralPath $f) { Start-Process explorer.exe ('/select,"' + $f + '"') } else { Show-Msg (T 'Ключей пока нет: они собираются при сетевом обслуживании с ПК, где диск зашифрован BitLocker.') '' }
        })
    }
    foreach ($n in 'BtnBitLocker') { if ($ui[$n]) { $ui[$n].Add_Click({ Invoke-FixAction 'bitlocker-check' }) } }
    foreach ($n in 'BtnBrowserReset', 'BtnSimpleBrowser') { if ($ui[$n]) { $ui[$n].Add_Click({ Invoke-FixAction 'browser-reset' }) } }
    foreach ($n in 'BtnDebloat', 'BtnSimpleDebloat') { if ($ui[$n]) { $ui[$n].Add_Click({ try { Show-DebloatDialog } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } }) } }
}
try { Initialize-Features22 } catch { Append-Log ('Новые кнопки 2.2: ' + $_.Exception.Message) }

# Самопроверка интерфейса 2.2 (вызывается из -SelfTest).
function Test-Features22Ui {
    $res = @(); $bad = @()
    foreach ($n in 'BtnBitLocker', 'BtnBrowserReset', 'BtnDebloat', 'BtnSimpleBrowser', 'BtnSimpleDebloat', 'BtnNetShot', 'BtnNetBlKeys') { if (-not $script:UI[$n]) { $bad += ('нет кнопки ' + $n) } }
    foreach ($id in 'bitlocker-check', 'browser-check', 'browser-reset', 'debloat-scan', 'debloat', 'debloat-ai') { if (-not ($script:Actions | Where-Object { $_.Id -eq $id })) { $bad += ('нет действия ' + $id) } }
    try { [void][scriptblock]::Create($script:ShotUserPs); [void][scriptblock]::Create($script:ShotSb.ToString()) } catch { $bad += ('снимок экрана: код не разбирается: ' + $_.Exception.Message) }
    # Настоящий снимок своего экрана (в окне самопроверки, файл сразу удаляется).
    try {
        $f = Join-Path $env:TEMP ('syswell-selftest-shot-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.jpg')
        $r = & $script:ShotSb '127.0.0.1' '' '' $f $script:ShotUserPs $true
        if ([string]$r -like 'OK|*' -and (Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt 2000) { $res += ('снимок экрана этого ПК: ' + [math]::Round((Get-Item -LiteralPath $f).Length / 1KB) + ' КБ') }
        else { $bad += ('снимок экрана этого ПК: ' + $r) }
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    } catch { $bad += ('снимок экрана: ' + $_.Exception.Message) }
    $lj = $script:LangJson | ConvertFrom-Json
    foreach ($lg in 'en', 'kk') {
        foreach ($k in 'Сбросить браузер', 'Вернуть браузер как было', 'Убрать рекламу Windows', 'Снимок экрана', 'Ключи BitLocker') { if (-not $lj.$lg.$k) { $bad += ('нет перевода ' + $lg + ': ' + $k) } }
        foreach ($id in 'bitlocker-check', 'browser-reset', 'debloat') { if (-not $lj.('actions_' + $lg).$id) { $bad += ('нет перевода действия ' + $lg + ': ' + $id) } }
    }
    if (-not $bad.Count) { $res += 'кнопки 2.2 (BitLocker, браузер, реклама, снимок экрана): ok' }
    return @{ Ok = $res; Bad = $bad }
}
Mark-Boot '68b'
