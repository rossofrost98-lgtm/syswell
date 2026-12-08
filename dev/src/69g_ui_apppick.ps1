# ------------------------------------------------------------------------------------
#  Выбор программ галочками по каталогам (вместо ручного ввода идентификаторов winget).
#  Используется на странице «Сеть» (поле «Установить программы»). Свои идентификаторы,
#  которых нет в каталоге, сохраняются и показываются в разделе «Свои».
# ------------------------------------------------------------------------------------
$script:AppPickCats = [ordered]@{
    'браузеры' = 'Браузеры'
    'документы, заметки, офис' = 'Документы и офис'
    'общение и почта' = 'Общение и почта'
    'мультимедиа' = 'Мультимедиа'
    'утилиты (системные, диски, архиваторы, диагностика)' = 'Утилиты и архиваторы'
    'удалённый доступ, пароли, облако, синхронизация, прочее' = 'Удалённый доступ, облако, пароли'
    'игры и игровые сервисы' = 'Игры'
    'профессиональные и сетевые инструменты' = 'Сеть и профессиональные'
    'инструменты Microsoft' = 'Инструменты Microsoft'
    'разработка' = 'Разработка'
}
function Get-AppPickCatName([string]$k) {
    if ($script:AppPickCats.Contains($k)) { return (T $script:AppPickCats[$k]) }
    if ($k.Length) { return (T ($k.Substring(0, 1).ToUpper() + $k.Substring(1))) }
    return $k
}
function Get-AppPickItems([string]$current) {
    $sel = @($current -split '[\s,;]+' | Where-Object { $_ })
    $items = New-Object System.Collections.ArrayList
    $known = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @($script:AppDb)) {
        $i = [string]$r.i; if (-not $i -or -not $known.Add($i)) { continue }
        [void]$items.Add([pscustomobject]@{ Id = $i; Name = [string]$r.n; Cat = [string]$r.k; Sel = ($sel -contains $i) })
    }
    foreach ($x in $sel) { if (-not $known.Contains($x)) { [void]$known.Add($x); [void]$items.Add([pscustomobject]@{ Id = $x; Name = $x; Cat = '*own'; Sel = $true }) } }
    return $items
}
function Update-AppPick {
    $p = $script:AppPick; if (-not $p) { return }
    $q = $p.Search.Text.Trim().ToLowerInvariant()
    $cat = '*all'; if ($p.Cats.SelectedItem) { $cat = [string]$p.Cats.SelectedItem.Tag }
    $shown = 0
    foreach ($cb in $p.Boxes) {
        $it = $cb.Tag
        $ok = $true
        if ($q) { $ok = ($it.Name.ToLowerInvariant().Contains($q) -or $it.Id.ToLowerInvariant().Contains($q)) }
        elseif ($cat -eq '*sel') { $ok = [bool]$cb.IsChecked }
        elseif ($cat -ne '*all') { $ok = ($it.Cat -eq $cat) }
        if ($ok) { $cb.Visibility = 'Visible'; $shown++ } else { $cb.Visibility = 'Collapsed' }
    }
    $p.Empty.Visibility = $(if ($shown) { 'Collapsed' } else { 'Visible' })
    $n = @($p.Boxes | Where-Object { $_.IsChecked }).Count
    $p.Count.Text = (T 'Отмечено программ:') + ' ' + $n
    if ($p.SelItem) { $p.SelItem.Content.Text = (T 'Отмеченные') + '  (' + $n + ')' }
    $p.Hint.Visibility = $(if ($p.Search.Text) { 'Collapsed' } else { 'Visible' })
    # Выбранный раздел подсвечиваем сами: у списка в тёмной теме нет заметной подсветки.
    foreach ($li in $p.Cats.Items) {
        $on = ($li -eq $p.Cats.SelectedItem -and -not $q)
        $li.Content.Foreground = Br $(if ($on) { '#34D399' } else { '#C9D6CF' })
        $li.Content.FontWeight = $(if ($on) { 'SemiBold' } else { 'Normal' })
    }
}
function New-AppPickWindow([string]$current) {
    $items = @(Get-AppPickItems $current)
    $win = New-DarkWindow (T 'Выбор программ') 960 660
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '18'
    $top = New-Object System.Windows.Controls.StackPanel; $top.Margin = '0,0,0,12'
    [void]$top.Children.Add((New-Tb (T 'Выбор программ') 20 '#E6EFEA' $true))
    $sub = New-Tb (T 'Отметьте программы, которые нужно установить на компьютеры. Они ставятся тихо через winget.') 13 '#8C9A93'; $sub.Margin = '0,4,0,10'
    [void]$top.Children.Add($sub)
    $sg = New-Object System.Windows.Controls.Grid
    $search = New-Object System.Windows.Controls.TextBox; $search.Padding = '8,5'; $search.ToolTip = (T 'Поиск по названию')
    $hint = New-Tb (T 'Поиск по названию') 13 '#6B7A73'; $hint.Margin = '12,0,0,0'; $hint.VerticalAlignment = 'Center'; $hint.IsHitTestVisible = $false
    [void]$sg.Children.Add($search); [void]$sg.Children.Add($hint)
    [void]$top.Children.Add($sg)
    [System.Windows.Controls.DockPanel]::SetDock($top, 'Top'); [void]$dp.Children.Add($top)

    $bp = New-Object System.Windows.Controls.DockPanel; $bp.Margin = '0,12,0,0'
    $cnt = New-Tb '' 13 '#8C9A93'; $cnt.VerticalAlignment = 'Center'
    $bOk = New-DlgButton (T 'Готово') 'BtnBase'; $bCancel = New-DlgButton (T 'Отмена'); $bNone = New-DlgButton (T 'Снять все')
    foreach ($b in @($bOk, $bCancel, $bNone)) { [System.Windows.Controls.DockPanel]::SetDock($b, 'Right'); [void]$bp.Children.Add($b) }
    [void]$bp.Children.Add($cnt)
    [System.Windows.Controls.DockPanel]::SetDock($bp, 'Bottom'); [void]$dp.Children.Add($bp)

    $g = New-Object System.Windows.Controls.Grid
    foreach ($w0 in @('300', '*')) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $w0; [void]$g.ColumnDefinitions.Add($cd) }
    $lb = New-Object System.Windows.Controls.ListBox; $lb.Margin = '0,0,12,0'; $lb.Background = Br '#00000000'; $lb.BorderThickness = '0'
    [System.Windows.Controls.ScrollViewer]::SetHorizontalScrollBarVisibility($lb, 'Disabled')
    $addCat = { param($tag, $text) $li = New-Object System.Windows.Controls.ListBoxItem; $tb0 = New-Tb $text 14 '#C9D6CF'; $li.Content = $tb0; $li.Tag = $tag; $li.Padding = '10,7'; [void]$lb.Items.Add($li); return $li }
    [void](& $addCat '*all' ((T 'Все программы') + '  (' + $items.Count + ')'))
    $selItem = & $addCat '*sel' ''
    $order = @($script:AppPickCats.Keys) + @($items | ForEach-Object { $_.Cat } | Select-Object -Unique | Where-Object { -not $script:AppPickCats.Contains($_) -and $_ -ne '*own' })
    foreach ($k in $order) { $c = @($items | Where-Object { $_.Cat -eq $k }).Count; if ($c) { [void](& $addCat $k ((Get-AppPickCatName $k) + '  (' + $c + ')')) } }
    $own = @($items | Where-Object { $_.Cat -eq '*own' }).Count
    if ($own) { [void](& $addCat '*own' ((T 'Свои (не из каталога)') + '  (' + $own + ')')) }
    [void]$g.Children.Add($lb)

    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
    $sp = New-Object System.Windows.Controls.StackPanel
    $empty = New-Tb (T 'Ничего не найдено') 13 '#8C9A93'; $empty.Margin = '4,8,0,0'; [void]$sp.Children.Add($empty)
    $boxes = New-Object System.Collections.ArrayList
    foreach ($it in $items) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Margin = '0,0,0,8'; $cb.Tag = $it; $cb.IsChecked = $it.Sel
        $cs = New-Object System.Windows.Controls.StackPanel; $cs.Margin = '4,0,0,0'
        $nm = $it.Name; $ds = ''
        $ci = $nm.IndexOf(': '); if ($ci -gt 0) { $ds = $nm.Substring($ci + 2); $nm = $nm.Substring(0, $ci) }
        [void]$cs.Children.Add((New-Tb $nm 13 '#E6EFEA' $true))
        $sm = $it.Id; if ($ds) { $sm = $ds + '  ·  ' + $it.Id }
        [void]$cs.Children.Add((New-Tb $sm 11 '#8C9A93'))
        $cb.Content = $cs
        $cb.Add_Click({ Update-AppPick })
        [void]$boxes.Add($cb); [void]$sp.Children.Add($cb)
    }
    $sv.Content = $sp; [System.Windows.Controls.Grid]::SetColumn($sv, 1); [void]$g.Children.Add($sv)
    [void]$dp.Children.Add($g)
    $win.Content = $dp

    $script:AppPick = @{ Win = $win; Search = $search; Hint = $hint; Cats = $lb; Boxes = $boxes; Count = $cnt; Empty = $empty; SelItem = $selItem; Result = $null; Order = @($current -split '[\s,;]+' | Where-Object { $_ }) }
    $lb.Add_SelectionChanged({ if ($script:AppPick.Search.Text) { $script:AppPick.Search.Text = '' } else { Update-AppPick } })
    $search.Add_TextChanged({ Update-AppPick })
    $bNone.Add_Click({ foreach ($cb in $script:AppPick.Boxes) { $cb.IsChecked = $false }; Update-AppPick })
    $bCancel.Add_Click({ $script:AppPick.Win.Close() })
    $bOk.Add_Click({
        $p = $script:AppPick
        $on = @($p.Boxes | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag.Id })
        $res = @($p.Order | Where-Object { $on -contains $_ }) + @($on | Where-Object { $p.Order -notcontains $_ })
        $p.Result = ($res -join ' '); $p.Win.Close()
    })
    $lb.SelectedIndex = $(if (@($items | Where-Object { $_.Sel }).Count) { 1 } else { 0 })
    Update-AppPick
    return $win
}
# Возвращает строку идентификаторов через пробел или $null, если нажали «Отмена».
function Show-AppPicker([string]$current) {
    try { Wait-SwData } catch {}
    $w = New-AppPickWindow $current
    [void]$w.ShowDialog()
    $r = $script:AppPick.Result; $script:AppPick = $null
    return $r
}
if ($script:UI.TbNetApps -and $script:UI.TbNetApps.Parent -is [System.Windows.Controls.DockPanel]) {
    $pp = $script:UI.TbNetApps.Parent
    $b = New-Object System.Windows.Controls.Button; $b.Content = (T 'Выбрать программы…'); $b.Margin = '8,0,0,6'; $b.Padding = '14,4'
    try { $b.Style = $script:Window.FindResource('BtnGhost') } catch {}
    [System.Windows.Controls.DockPanel]::SetDock($b, 'Right')
    $pp.Children.Insert($pp.Children.IndexOf($script:UI.TbNetApps), $b)
    $b.Add_Click({
        $r = Show-AppPicker $script:UI.TbNetApps.Text
        if ($null -eq $r) { return }
        $script:UI.TbNetApps.Text = $r
        $script:UI.ChkNetApps.IsChecked = [bool]$r
        try { Save-NetUi } catch {}
    })
    $script:UI['BtnNetAppPick'] = $b
}
