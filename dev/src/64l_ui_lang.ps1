# ------------------------------------------------------------------------------------
#  Язык программы
# ------------------------------------------------------------------------------------
# Мгновенное переключение языка (кнопки RU / KZ / EN рядом с версией), без перезапуска.
# Обходим все элементы окна; для каждого текста помним русский оригинал и ставим перевод.
$script:LangOrig = @{}
function Get-LangReverse([string]$lang) {
    $rev = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    if ($lang -eq 'ru') { return $rev }
    try {
        $sec = New-Object 'System.Collections.Generic.Dictionary[string,object]'; Copy-LangSection $lang $sec
        foreach ($kv in $sec.GetEnumerator()) { $v = [string]$kv.Value; if ($v -and -not $rev.ContainsKey($v)) { $rev[$v] = $kv.Key } }
    } catch {}
    return $rev
}
function Get-LangItems($root) {
    $out = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack; $stack.Push($root)
    while ($stack.Count -gt 0) {
        $o = $stack.Pop()
        if (-not ($o -is [System.Windows.DependencyObject])) { continue }
        [void]$out.Add($o)
        foreach ($c in [System.Windows.LogicalTreeHelper]::GetChildren($o)) { $stack.Push($c) }
    }
    return $out
}
function Set-UiTextsLang([string]$from, [string]$to) {
    $rev = Get-LangReverse $from
    foreach ($o in (Get-LangItems $script:Window)) {
        $props = New-Object System.Collections.ArrayList
        if ($o -is [System.Windows.Controls.TextBlock]) {
            # Текст с несколькими частями (жирное слово, перенос строки) переводим по частям, иначе пропадёт оформление.
            if ($o.Inlines.Count -le 1) { [void]$props.Add('Text') }
        } elseif ($o -is [System.Windows.Documents.Run]) {
            $pt = $o.Parent; if ($pt -is [System.Windows.Controls.TextBlock] -and $pt.Inlines.Count -le 1) { continue }
            [void]$props.Add('Text')
        }
        if ($o -is [System.Windows.Controls.HeaderedContentControl] -or $o -is [System.Windows.Controls.HeaderedItemsControl]) { [void]$props.Add('Header') }
        if ($o -is [System.Windows.Controls.ContentControl] -and -not ($o -is [System.Windows.Window])) { [void]$props.Add('Content') }
        if ($o -is [System.Windows.FrameworkElement]) { [void]$props.Add('ToolTip') }
        foreach ($prop in $props) {
            $cur = $null; try { $cur = $o.$prop } catch { continue }
            if (-not ($cur -is [string]) -or -not $cur) { continue }
            # Русский оригинал: из памяти (если текст с тех пор не менялся) или обратным поиском по словарю.
            $key = $o.GetHashCode().ToString() + '|' + $prop
            $ent = $script:LangOrig[$key]
            if ($ent -and $ent.Obj -eq $o -and $ent.Shown -eq $cur) { $ru = $ent.Ru }
            elseif ($rev.ContainsKey($cur)) { $ru = $rev[$cur] }
            else { $ru = $cur }
            $new = $ru; if ($script:Tr.ContainsKey($ru)) { $new = $script:Tr[$ru] }
            if ($new -ne $cur) { try { $o.$prop = $new } catch {} }
            $script:LangOrig[$key] = @{ Obj = $o; Ru = $ru; Shown = $new }
        }
    }
}
# Имена полей и кнопок без подписи для экранного диктора.
$script:A11yNames = @{ BtnGearTop = 'Настройки'; TbToolSearch = 'Поиск инструментов'; TbNetIps = 'Компьютеры'; CbNetGroup = 'Обслужить'; TbNetUser = 'Логин'; PbNetPass = 'Пароль'; TbNetApps = 'Установить программы'; TbNetStudents = 'Учётные записи учеников'; TbNetPrinters = 'Принтеры'; TbNetPar = 'Обслуживать одновременно'; TbNetMsg = 'Сообщение на экран'; CbNetDay = 'День недели'; TbNetTime = 'Время'; TbErrPaste = 'Текст ошибки'; CmbErrGroup = 'Группа'; CmbRGroup = 'Группа'; TbRFilter = 'Поиск'; TbFixFilter = 'Поиск'; CmbScope = 'Для кого'; CmbCat = 'Каталог'; CmbDrivers = 'Драйверы'; BtnHelpTop = 'Помощь'; BtnChecksClose = 'Скрыть'; TbKbNumber = 'Номер обновления'; TbPrnIp = 'IP-адрес принтера'; TbNewName = 'Имя принтера'; TbNewIp = 'IP-адрес'; TbSearch = 'Поиск программ'; TbCatFilter = 'Поиск в каталоге'; TbErrFilter = 'Поиск ошибки'; Nav = 'Разделы'; LbSearch = 'Результаты поиска'; LbChecks = 'Проверки'; LbChecksSimple = 'Проверки'; TbLog = 'Журнал'; ImgLogo = 'Логотип Supernova' }
function Set-A11yNames {
    foreach ($k in $script:A11yNames.Keys) { $el = $script:UI[$k]; if ($el) { [System.Windows.Automation.AutomationProperties]::SetName($el, (T $script:A11yNames[$k])) } }
}
try { Set-A11yNames } catch {}
function Set-AppLang([string]$lang) {
    if ($lang -eq $script:Lang) { return }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $from = $script:Lang
    $script:Lang = $lang
    Set-CfgValue 'Lang' $lang
    # Новый словарь.
    $script:Tr.Clear()
    if ($lang -ne 'ru') {
        try { Copy-LangSection $lang $script:Tr } catch {}
    }
    try { Set-UiTextsLang $from $lang } catch { Append-Log ('Смена языка: ' + $_.Exception.Message) }
    try { Set-ActionsLang } catch {}
    # Тексты, которые программа ставит сама.
    try { $script:UI.TbAppVersionFooter.Text = 'Supernova ' + $script:AppVersion + $(if ($script:Portable) { ' Portable' } else { '' }) + '  ' + [char]0x2022 + '  Windows 10/11' } catch {}
    try { Update-ModeCard } catch {}
    try { Set-A11yNames } catch {}
    $script:SearchIdx = $null
    try { Update-Overview } catch {}
    try { if ($script:FixReady) { Build-FixList } } catch {}
    foreach ($p in @(@('BtnLangRu', 'ru'), @('BtnLangKk', 'kk'), @('BtnLangEn', 'en'))) {
        $b = $script:UI[$p[0]]
        if ($p[1] -eq $lang) { $b.Foreground = Br '#3DDC84'; $b.BorderBrush = Br '#3DDC84'; $b.FontWeight = 'Bold' }
        else { $b.ClearValue([System.Windows.Controls.Control]::ForegroundProperty); $b.ClearValue([System.Windows.Controls.Control]::BorderBrushProperty); $b.FontWeight = 'SemiBold' }
    }
    try { Write-SpeedLog ('смена языка ' + $from + ' -> ' + $lang + ': ' + $sw.ElapsedMilliseconds + ' мс') } catch {}
}
Mark-Boot '64l'
