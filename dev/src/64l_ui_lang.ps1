# ------------------------------------------------------------------------------------
#  Язык программы
# ------------------------------------------------------------------------------------
# Мгновенное переключение языка (кнопки RU / KZ / EN рядом с версией), без перезапуска.
# Обходим все элементы окна; для каждого текста помним русский оригинал и ставим перевод.
$script:LangOrig = New-Object System.Collections.Hashtable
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
    try { $script:UI.TbAppVersionFooter.Text = (T 'Версия') + ' ' + $script:AppVersion } catch {}
    try {
        if ($script:Mode -eq 'pro') { $script:UI.TbModeName.Text = (T 'Режим: Pro. Доступны все инструменты.'); $script:UI.BtnMode.Content = (T 'Перейти в простой режим') }
        else { $script:UI.TbModeName.Text = (T 'Режим: простой. Большие кнопки и только безопасные действия.'); $script:UI.BtnMode.Content = (T 'Перейти в режим Pro') }
    } catch {}
    try { if ($script:FixReady) { Build-FixList } } catch {}
    foreach ($p in @(@('BtnLangRu', 'ru'), @('BtnLangKk', 'kk'), @('BtnLangEn', 'en'))) {
        $b = $script:UI[$p[0]]
        if ($p[1] -eq $lang) { $b.Foreground = Br '#3DDC84'; $b.BorderBrush = Br '#3DDC84'; $b.FontWeight = 'Bold' }
        else { $b.ClearValue([System.Windows.Controls.Control]::ForegroundProperty); $b.ClearValue([System.Windows.Controls.Control]::BorderBrushProperty); $b.ClearValue([System.Windows.Controls.Control]::FontWeightProperty) }
    }
    try { Write-SpeedLog ('смена языка ' + $from + ' -> ' + $lang + ': ' + $sw.ElapsedMilliseconds + ' мс') } catch {}
}
Mark-Boot '64l'
