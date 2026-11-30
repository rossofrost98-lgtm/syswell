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
