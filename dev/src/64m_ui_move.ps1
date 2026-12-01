# ------------------------------------------------------------------------------------
#  «Переезд» (Pro): сохранить всё важное перед переустановкой Windows и вернуть после неё.
#  Сама работа - в 40_worker.ps1 (Invoke-MoveSave, Invoke-MoveRestore), здесь только окно.
# ------------------------------------------------------------------------------------
$script:MoveItems = @(
    @('key', 'Ключ Windows и сведения об активации'),
    @('wifi', 'Пароли Wi-Fi'),
    @('drivers', 'Драйверы (видеокарта, звук, Wi-Fi, принтеры)'),
    @('browsers', 'Закладки браузеров (Chrome, Edge, Яндекс, Opera, Firefox)'),
    @('apps', 'Список программ (с возможностью поставить их заново)')
)
function Get-UiMoveFolders {
    $dl = ''
    try { $dl = [string](Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name '{374DE290-123F-4565-9164-39C4925E467B}' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}' } catch {}
    if ($dl) { $dl = [Environment]::ExpandEnvironmentVariables($dl) } else { $dl = Join-Path $env:USERPROFILE 'Downloads' }
    return @(
        @('desktop', 'Рабочий стол', [Environment]::GetFolderPath('Desktop'), $true),
        @('documents', 'Документы', [Environment]::GetFolderPath('MyDocuments'), $true),
        @('pictures', 'Изображения', [Environment]::GetFolderPath('MyPictures'), $true),
        @('downloads', 'Загрузки', $dl, $false),
        @('music', 'Музыка', [Environment]::GetFolderPath('MyMusic'), $false),
        @('videos', 'Видео', [Environment]::GetFolderPath('MyVideos'), $false)
    )
}
function Get-MoveTargets {
    # Куда сохранять: сначала флешки и другие диски, системный диск последним (его очистят при переустановке).
    $list = New-Object System.Collections.ArrayList
    $sys = $env:SystemDrive.TrimEnd('\') + '\'
    foreach ($d in @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and ($_.DriveType -eq 'Fixed' -or $_.DriveType -eq 'Removable' -or $_.DriveType -eq 'Network') })) {
        $kind = switch ([string]$d.DriveType) { 'Removable' { T 'флешка' } 'Network' { T 'сетевой диск' } default { T 'диск' } }
        $lbl = $d.Name.TrimEnd('\') + ' ' + $(if ($d.VolumeLabel) { '«' + $d.VolumeLabel + '», ' } else { '' }) + $kind + ', ' + (T 'свободно') + ' ' + [math]::Round($d.AvailableFreeSpace / 1GB, 1) + ' ' + (T 'ГБ')
        $isSys = ($d.Name -ieq $sys)
        if ($isSys) { $lbl += ' - ' + (T 'системный, не подходит') }
        [void]$list.Add(@{ Path = $d.Name; Label = $lbl; Sys = $isSys; Rank = $(if ($isSys) { 9 } elseif ([string]$d.DriveType -eq 'Removable') { 0 } else { 1 }) })
    }
    return @($list | Sort-Object { $_.Rank }, { $_.Path })
}
function Find-MoveCopies {
    # Ищет сохранённые копии в корне всех дисков и на Рабочем столе.
    $found = New-Object System.Collections.ArrayList
    $roots = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady } | ForEach-Object { $_.Name }) + @([Environment]::GetFolderPath('Desktop'))
    foreach ($r in $roots) {
        foreach ($d in @(Get-ChildItem -LiteralPath $r -Directory -Filter 'Syswell-*' -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName 'syswell-move.json')) { [void]$found.Add($d) }
        }
    }
    return @($found | Sort-Object LastWriteTime -Descending)
}
function Get-MoveCopyParts([string]$dir) {
    $have = @{}
    if (Test-Path -LiteralPath (Join-Path $dir 'wifi')) { $have['wifi'] = $true }
    if (Test-Path -LiteralPath (Join-Path $dir 'drivers')) { $have['drivers'] = $true }
    if (Test-Path -LiteralPath (Join-Path $dir 'browsers')) { $have['browsers'] = $true }
    if (Test-Path -LiteralPath (Join-Path $dir 'apps.json')) { $have['apps'] = $true }
    foreach ($f in Get-UiMoveFolders) { if (Test-Path -LiteralPath (Join-Path $dir ('files\' + $f[0]))) { $have[$f[0]] = $true } }
    return $have
}
function Start-MoveSave([string]$dest, [string[]]$what) {
    if (-not $dest -or -not (Test-Path -LiteralPath $dest)) { Show-Msg (T 'Выберите, куда сохранить копию.') '' 'Warning'; return $false }
    if ($what.Count -eq 0) { Show-Msg (T 'Отметьте хотя бы один пункт.') '' 'Warning'; return $false }
    $root = [IO.Path]::GetPathRoot($dest)
    if ($root -ieq ($env:SystemDrive.TrimEnd('\') + '\')) {
        if ((Show-SwDialog $null (T 'Копия будет на системном диске C:. При переустановке Windows его обычно очищают, и копия пропадёт. Сохранить всё равно?') (T 'Переезд') 'YesNo' 'Warning') -ne 'Yes') { return $false }
    }
    return [bool](Start-WorkJob -Title (T 'Переезд: сохранение') -Steps @( (S-Fn 'Invoke-MoveSave' @($dest, ($what -join ','))) ) -NeedAdmin $true -NoRestore $true -OnDone {
        param($t, $x)
        $d = @(Get-JobData 'MOVEDIR')
        if ($d.Count -gt 0) { $p = $d[0].Substring(8); if (Test-Path -LiteralPath $p) { try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $p + '"') } catch {} } }
    })
}
function Start-MoveRestore([string]$dir, [string[]]$what) {
    if (-not $dir -or -not (Test-Path -LiteralPath (Join-Path $dir 'syswell-move.json'))) { Show-Msg (T 'Выберите папку с копией Syswell (Syswell-Переезд-...).') '' 'Warning'; return $false }
    if ($what.Count -eq 0) { Show-Msg (T 'Отметьте хотя бы один пункт.') '' 'Warning'; return $false }
    return [bool](Start-WorkJob -Title (T 'Переезд: возврат') -Steps @( (S-Fn 'Invoke-MoveRestore' @($dir, ($what -join ','))) ) -NeedAdmin $true -Risk 'medium' -Warn (T 'Будут добавлены драйверы и сети Wi-Fi, файлы вернутся в папки пользователя (более новые файлы не перезаписываются).'))
}

function Show-MoveDialog {
    if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
    $win = New-DarkWindow (T 'переезд') 640 700
    $st = @{ Win = $win; Checks = @{}; RChecks = @{}; Sizes = $null; SizeH = $null; Timer = $null; Targets = @(); Copies = @(); Dest = ''; Src = '' }
    $script:Mv = $st
    $root = New-Object System.Windows.Controls.DockPanel; $root.Margin = '20'
    $head = New-Object System.Windows.Controls.StackPanel; [System.Windows.Controls.DockPanel]::SetDock($head, 'Top')
    [void]$head.Children.Add((New-Tb (T 'Переезд на новую Windows') 18 '#3DDC84' $true))
    $tb = New-Tb (T 'Перед переустановкой сохраните всё важное на флешку или другой диск. После переустановки запустите Syswell и верните всё одной кнопкой.') 13 '#9FB5A8'; $tb.Margin = '0,6,0,12'; [void]$head.Children.Add($tb)
    $tabs = New-Object System.Windows.Controls.StackPanel; $tabs.Orientation = 'Horizontal'; $tabs.Margin = '0,0,0,12'
    $bSave = New-DlgButton (T '1. Сохранить перед переустановкой') 'BtnGreen'; $bSave.Margin = '0,0,8,0'
    $bBack = New-DlgButton (T '2. Вернуть после переустановки'); $bBack.Margin = '0'
    [void]$tabs.Children.Add($bSave); [void]$tabs.Children.Add($bBack); [void]$head.Children.Add($tabs)
    [void]$root.Children.Add($head)

    # --- Сохранение ---
    $pSave = New-Object System.Windows.Controls.StackPanel
    foreach ($it in $script:MoveItems) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Content = (T $it[1]); $cb.IsChecked = $true; $cb.Margin = '0,3'
        [void]$pSave.Children.Add($cb); $st.Checks[$it[0]] = $cb
    }
    $hf = New-Tb (T 'Папки пользователя:') 13 '#E6EFEA' $true; $hf.Margin = '0,10,0,4'; [void]$pSave.Children.Add($hf)
    $folders = Get-UiMoveFolders
    foreach ($f in $folders) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Content = (T $f[1]) + '  (' + (T 'считаю размер...') + ')'; $cb.IsChecked = [bool]$f[3]; $cb.Margin = '0,3'; $cb.Tag = (T $f[1])
        if (-not (Test-Path -LiteralPath $f[2])) { $cb.IsChecked = $false; $cb.IsEnabled = $false; $cb.Content = (T $f[1]) + '  (' + (T 'нет папки') + ')' }
        [void]$pSave.Children.Add($cb); $st.Checks[$f[0]] = $cb
    }
    $hd = New-Tb (T 'Куда сохранить:') 13 '#E6EFEA' $true; $hd.Margin = '0,12,0,4'; [void]$pSave.Children.Add($hd)
    $rowD = New-Object System.Windows.Controls.DockPanel
    $bPick = New-DlgButton (T 'Другая папка...'); [System.Windows.Controls.DockPanel]::SetDock($bPick, 'Right')
    $cmb = New-Object System.Windows.Controls.ComboBox; $cmb.MinWidth = 300
    $st.Targets = @(Get-MoveTargets)
    foreach ($t in $st.Targets) { [void]$cmb.Items.Add($t.Label) }
    if ($cmb.Items.Count -gt 0) { $cmb.SelectedIndex = 0 }
    [void]$rowD.Children.Add($bPick); [void]$rowD.Children.Add($cmb); [void]$pSave.Children.Add($rowD)
    $st.Cmb = $cmb
    $tNeed = New-Tb '' 12 '#7F9A8B'; $tNeed.Margin = '0,8,0,0'; [void]$pSave.Children.Add($tNeed); $st.Need = $tNeed
    $bGo = New-DlgButton (T 'Сохранить') 'BtnGreen'; $bGo.Margin = '0,16,0,0'; $bGo.HorizontalAlignment = 'Left'; [void]$pSave.Children.Add($bGo)

    # --- Возврат ---
    $pBack = New-Object System.Windows.Controls.StackPanel; $pBack.Visibility = 'Collapsed'
    $hc = New-Tb (T 'Сохранённая копия:') 13 '#E6EFEA' $true; $hc.Margin = '0,0,0,4'; [void]$pBack.Children.Add($hc)
    $rowC = New-Object System.Windows.Controls.DockPanel
    $bPick2 = New-DlgButton (T 'Другая папка...'); [System.Windows.Controls.DockPanel]::SetDock($bPick2, 'Right')
    $cmb2 = New-Object System.Windows.Controls.ComboBox; $cmb2.MinWidth = 300
    [void]$rowC.Children.Add($bPick2); [void]$rowC.Children.Add($cmb2); [void]$pBack.Children.Add($rowC)
    $st.Cmb2 = $cmb2
    $rList = New-Object System.Windows.Controls.StackPanel; $rList.Margin = '0,10,0,0'; [void]$pBack.Children.Add($rList); $st.RList = $rList
    $bGo2 = New-DlgButton (T 'Вернуть всё') 'BtnGreen'; $bGo2.Margin = '0,16,0,0'; $bGo2.HorizontalAlignment = 'Left'; [void]$pBack.Children.Add($bGo2)

    $body = New-Object System.Windows.Controls.Grid
    [void]$body.Children.Add($pSave); [void]$body.Children.Add($pBack)
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Content = $body
    [void]$root.Children.Add($sv)
    $win.Content = $root
    $st.PSave = $pSave; $st.PBack = $pBack; $st.BSave = $bSave; $st.BBack = $bBack

    # Список пунктов копии для возврата.
    $st.FillBack = {
        $s = $script:Mv; $s.RList.Children.Clear(); $s.RChecks = @{}
        $i = $s.Cmb2.SelectedIndex
        if ($i -lt 0 -or $i -ge $s.Copies.Count) { [void]$s.RList.Children.Add((New-Tb (T 'Копия не найдена. Подключите флешку или диск с папкой Syswell-Переезд-... и нажмите «Другая папка...».') 13 '#F5A524')); return }
        $dir = [string]$s.Copies[$i]; $s.Src = $dir
        $have = Get-MoveCopyParts $dir
        $names = @{}; foreach ($it in $script:MoveItems) { $names[$it[0]] = $it[1] }; foreach ($f in Get-UiMoveFolders) { $names[$f[0]] = $f[1] }
        $names['apps'] = 'Программы (поставить заново через winget, может занять долго)'
        foreach ($k in @('wifi', 'drivers', 'desktop', 'documents', 'pictures', 'downloads', 'music', 'videos', 'browsers', 'apps')) {
            if (-not $have[$k]) { continue }
            $cb = New-Object System.Windows.Controls.CheckBox; $cb.Content = (T $names[$k]); $cb.IsChecked = $true; $cb.Margin = '0,3'
            [void]$s.RList.Children.Add($cb); $s.RChecks[$k] = $cb
        }
        if (Test-Path -LiteralPath (Join-Path $dir 'Ключ Windows.txt')) { $t2 = New-Tb (T 'Ключ Windows из копии будет показан в журнале.') 12 '#7F9A8B'; $t2.Margin = '0,8,0,0'; [void]$s.RList.Children.Add($t2) }
    }
    $st.LoadCopies = {
        $s = $script:Mv; $s.Cmb2.Items.Clear()
        $s.Copies = @(Find-MoveCopies | ForEach-Object { $_.FullName })
        foreach ($c in $s.Copies) { [void]$s.Cmb2.Items.Add($c) }
        if ($s.Cmb2.Items.Count -gt 0) { $s.Cmb2.SelectedIndex = 0 } else { & $s.FillBack }
    }
    $cmb2.Add_SelectionChanged({ & $script:Mv.FillBack })
    $bSave.Add_Click({ $s = $script:Mv; $s.PSave.Visibility = 'Visible'; $s.PBack.Visibility = 'Collapsed'; try { $s.BSave.Style = $script:Window.FindResource('BtnGreen'); $s.BBack.Style = $script:Window.FindResource('BtnGhost') } catch {} })
    $bBack.Add_Click({ $s = $script:Mv; $s.PSave.Visibility = 'Collapsed'; $s.PBack.Visibility = 'Visible'; try { $s.BBack.Style = $script:Window.FindResource('BtnGreen'); $s.BSave.Style = $script:Window.FindResource('BtnGhost') } catch {}; if ($s.Cmb2.Items.Count -eq 0) { & $s.LoadCopies } })
    $bPick.Add_Click({
        $s = $script:Mv
        $fd = New-Object System.Windows.Forms.FolderBrowserDialog; $fd.Description = (T 'Куда сохранить копию')
        if ($fd.ShowDialog() -eq 'OK') { $s.Targets = @($s.Targets) + @(@{ Path = $fd.SelectedPath; Label = $fd.SelectedPath; Sys = $false; Rank = 0 }); [void]$s.Cmb.Items.Add($fd.SelectedPath); $s.Cmb.SelectedIndex = $s.Cmb.Items.Count - 1 }
    })
    $bPick2.Add_Click({
        $s = $script:Mv
        $fd = New-Object System.Windows.Forms.FolderBrowserDialog; $fd.Description = (T 'Папка с копией Syswell-Переезд-...')
        if ($fd.ShowDialog() -eq 'OK') {
            if (-not (Test-Path -LiteralPath (Join-Path $fd.SelectedPath 'syswell-move.json'))) { Show-Msg (T 'В этой папке нет копии Syswell. Выберите папку Syswell-Переезд-...') '' 'Warning'; return }
            $s.Copies = @($s.Copies) + @($fd.SelectedPath); [void]$s.Cmb2.Items.Add($fd.SelectedPath); $s.Cmb2.SelectedIndex = $s.Cmb2.Items.Count - 1
        }
    })
    $bGo.Add_Click({
        $s = $script:Mv; $i = $s.Cmb.SelectedIndex
        $dest = ''; if ($i -ge 0 -and $i -lt $s.Targets.Count) { $dest = [string]$s.Targets[$i].Path }
        $what = @($s.Checks.Keys | Where-Object { $s.Checks[$_].IsChecked -and $s.Checks[$_].IsEnabled })
        $w = $s.Win
        if (Start-MoveSave $dest $what) { $w.Close() }
    })
    $bGo2.Add_Click({
        $s = $script:Mv
        $what = @($s.RChecks.Keys | Where-Object { $s.RChecks[$_].IsChecked })
        $w = $s.Win
        if (Start-MoveRestore $s.Src $what) { $w.Close() }
    })

    # Размеры папок считаем в фоне, чтобы окно открылось сразу.
    try {
        $paths = @($folders | Where-Object { Test-Path -LiteralPath $_[2] } | ForEach-Object { , @($_[0], $_[2]) })
        $ps = [powershell]::Create().AddScript({
            param($list)
            $r = @{}
            foreach ($p in $list) { $sum = [double]0; try { $sum = [double](Get-ChildItem -LiteralPath $p[1] -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch {}; $r[$p[0]] = $sum }
            return $r
        }).AddArgument($paths)
        $st.SizePs = $ps; $st.SizeH = $ps.BeginInvoke()
        $tm = New-Object System.Windows.Threading.DispatcherTimer; $tm.Interval = [TimeSpan]::FromMilliseconds(400); $st.Timer = $tm
        $tm.Add_Tick({
            $s = $script:Mv
            if ($null -eq $s -or -not $s.SizeH.IsCompleted) { return }
            $s.Timer.Stop()
            try { $s.Sizes = @($s.SizePs.EndInvoke($s.SizeH))[0]; $s.SizePs.Dispose() } catch { return }
            $tot = [double]0
            foreach ($k in @($s.Sizes.Keys)) { $cb = $s.Checks[$k]; if ($cb) { $cb.Content = [string]$cb.Tag + '  (' + (Format-SizeUi ([double]$s.Sizes[$k])) + ')'; if ($cb.IsChecked) { $tot += [double]$s.Sizes[$k] } } }
            $s.Need.Text = (T 'Отмеченные папки занимают') + ' ' + (Format-SizeUi $tot) + '.'
        })
        $tm.Start()
    } catch {}
    $win.Add_Closed({ try { $script:Mv.Timer.Stop() } catch {}; $script:Mv = $null })
    [void]$win.ShowDialog()
}
$script:UI.BtnMove.Add_Click({ try { Show-MoveDialog } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })

# ------------------------------------------------------------------------------------
#  Паспорт компьютера (Pro)
# ------------------------------------------------------------------------------------
function Start-PcPassport([string]$csv) {
    return [bool](Start-WorkJob -Title (T 'Паспорт компьютера') -Steps @( (S-Fn 'Invoke-PcPassport' @($script:AppVersion, $csv, (-not [bool](Get-Cfg)['PassportNoBl']))) ) -SkipVerdict $false -NoRestore $true -OnDone {
        param($t, $x)
        $p = @(Get-JobData 'PASSPORT')
        if ($p.Count -gt 0) { $f = $p[0].Substring(9); if (Test-Path -LiteralPath $f) { try { Start-Process -FilePath $f } catch {} } }
    })
}
function Show-PassportDialog {
    $win = New-DarkWindow (T 'паспорт компьютера') 560 430
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb (T 'Паспорт компьютера') 18 '#3DDC84' $true))
    $d = New-Tb (T 'Один файл со всем о ПК: модель и серийный номер, процессор, память по слотам, диски и их износ, мониторы, Windows и ключ, сеть и MAC, батарея, принтеры, сертификаты ЭЦП. Файл появится на Рабочем столе, его можно распечатать.') 13 '#9FB5A8'; $d.Margin = '0,6,0,14'
    [void]$sp.Children.Add($d)
    $cfg = Get-Cfg
    $cb = New-Object System.Windows.Controls.CheckBox; $cb.Content = (T 'Добавить ПК в общий список (таблица для Excel)'); $cb.IsChecked = [bool]$cfg['PassportCsv']; [void]$sp.Children.Add($cb)
    $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = '0,8,0,0'
    $bp = New-DlgButton (T 'Выбрать...'); [System.Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $tp = New-Object System.Windows.Controls.TextBox; $tp.Text = [string]$cfg['PassportCsv']; $tp.VerticalContentAlignment = 'Center'
    if (-not $tp.Text) { $tp.Text = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Список ПК.csv' }
    [void]$row.Children.Add($bp); [void]$row.Children.Add($tp); [void]$sp.Children.Add($row)
    $h = New-Tb (T 'Удобно держать список на флешке или в общей папке: каждый ПК добавляет свою строку, повторный запуск обновляет её.') 12 '#7F9A8B'; $h.Margin = '0,6,0,0'; [void]$sp.Children.Add($h)
    $cbBl = New-Object System.Windows.Controls.CheckBox; $cbBl.Content = (T 'Записать в паспорт ключ восстановления BitLocker (храните такой паспорт отдельно от ПК)'); $cbBl.IsChecked = -not [bool]$cfg['PassportNoBl']; $cbBl.Margin = '0,12,0,0'; [void]$sp.Children.Add($cbBl)
    $go = New-DlgButton (T 'Создать паспорт') 'BtnGreen'; $go.Margin = '0,18,0,0'; $go.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($go)
    $win.Content = $sp
    $script:Pp = @{ Win = $win; Cb = $cb; Tp = $tp; Bl = $cbBl }
    $bp.Add_Click({
        $fd = New-Object Microsoft.Win32.SaveFileDialog; $fd.Filter = 'CSV (Excel)|*.csv'; $fd.FileName = 'Список ПК.csv'; $fd.OverwritePrompt = $false
        if ($fd.ShowDialog()) { $script:Pp.Tp.Text = $fd.FileName; $script:Pp.Cb.IsChecked = $true }
    })
    $go.Add_Click({
        $p = $script:Pp; $csv = ''
        if ($p.Cb.IsChecked) { $csv = $p.Tp.Text.Trim(); if ($csv -and -not $csv.EndsWith('.csv')) { $csv += '.csv' } }
        Set-CfgValue 'PassportCsv' $csv
        Set-CfgValue 'PassportNoBl' (-not [bool]$p.Bl.IsChecked)
        $w = $p.Win
        if (Start-PcPassport $csv) { $w.Close() }
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnPassport.Add_Click({ try { Show-PassportDialog } catch { Show-Msg ((T 'Ошибка:') + ' ' + $_.Exception.Message) '' 'Warning' } })
