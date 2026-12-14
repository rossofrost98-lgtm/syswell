# ------------------------------------------------------------------------------------
#  «Вернуть удалённый файл»: Корзина (с поиском), прошлые версии папки, История файлов,
#  корзина OneDrive и глубокий поиск по диску (Windows File Recovery, работа - в 40_worker.ps1).
# ------------------------------------------------------------------------------------
# Файл $I в Корзине: версия (1 - Windows Vista/7/8, 2 - Windows 10/11), размер, время удаления
# и полный путь, откуда файл удалили. Сам файл лежит рядом под именем $R с тем же окончанием.
function ConvertFrom-RecycleInfo([byte[]]$b) {
    if ($null -eq $b -or $b.Length -lt 28) { return $null }
    $ver = [BitConverter]::ToInt64($b, 0); $size = [BitConverter]::ToInt64($b, 8); $ft = [BitConverter]::ToInt64($b, 16)
    $path = ''
    if ($ver -eq 2) {
        $n = [BitConverter]::ToInt32($b, 24)
        $len = [math]::Min([math]::Max($n, 0) * 2, $b.Length - 28)
        $path = [Text.Encoding]::Unicode.GetString($b, 28, $len)
    } elseif ($ver -eq 1) {
        $path = [Text.Encoding]::Unicode.GetString($b, 24, [math]::Min(520, $b.Length - 24))
    } else { return $null }
    $z = $path.IndexOf([char]0); if ($z -ge 0) { $path = $path.Substring(0, $z) }
    $dt = $null; try { $dt = [DateTime]::FromFileTime($ft) } catch {}
    return [pscustomobject]@{ Path = $path; Size = $size; Deleted = $dt }
}
function Get-RecycleBinItems {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $res = New-Object System.Collections.ArrayList
    foreach ($d in [IO.DriveInfo]::GetDrives()) {
        try { if (-not $d.IsReady -or ([string]$d.DriveType -ne 'Fixed' -and [string]$d.DriveType -ne 'Removable')) { continue } } catch { continue }
        $dir = Join-Path $d.RootDirectory.FullName ('$Recycle.Bin\' + $sid)
        if (-not [IO.Directory]::Exists($dir)) { continue }
        $infos = @(); try { $infos = [IO.Directory]::GetFiles($dir, '$I*') } catch {}
        foreach ($i in $infos) {
            $r = Join-Path $dir ('$R' + [IO.Path]::GetFileName($i).Substring(2))
            $isDir = [IO.Directory]::Exists($r)
            if (-not $isDir -and -not [IO.File]::Exists($r)) { continue }
            $info = $null; try { $info = ConvertFrom-RecycleInfo ([IO.File]::ReadAllBytes($i)) } catch {}
            if (-not $info -or -not $info.Path) { continue }
            [void]$res.Add([pscustomobject]@{ Name = [IO.Path]::GetFileName($info.Path); Orig = $info.Path; Folder = [IO.Path]::GetDirectoryName($info.Path); Deleted = $info.Deleted; Size = $info.Size; RPath = $r; IPath = $i; IsDir = $isDir })
        }
    }
    return @($res | Sort-Object Deleted -Descending)
}
# Возвращает файл (или папку) из Корзины туда, где он был. Если там уже есть файл с таким именем,
# добавляет к имени «(восстановлено)», чтобы ничего не затереть. Возвращает новый путь.
function Restore-RecycleItem($it) {
    $dst = [string]$it.Orig
    $parent = [IO.Path]::GetDirectoryName($dst)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    if ([IO.File]::Exists($dst) -or [IO.Directory]::Exists($dst)) {
        $base = [IO.Path]::GetFileNameWithoutExtension($dst); $ext = [IO.Path]::GetExtension($dst)
        if ($it.IsDir) { $base = [IO.Path]::GetFileName($dst); $ext = '' }
        $k = 1
        do {
            $suf = ' (' + (T 'восстановлено') + ')'; if ($k -gt 1) { $suf = ' (' + (T 'восстановлено') + ' ' + $k + ')' }
            $dst = Join-Path $parent ($base + $suf + $ext); $k++
        } while ([IO.File]::Exists($dst) -or [IO.Directory]::Exists($dst))
    }
    if ($it.IsDir) { [IO.Directory]::Move([string]$it.RPath, $dst) } else { [IO.File]::Move([string]$it.RPath, $dst) }
    try { [IO.File]::Delete([string]$it.IPath) } catch {}
    return $dst
}
function Format-SnSize([double]$b) {
    if ($b -ge 1GB) { return ([math]::Round($b / 1GB, 1)).ToString() + ' ' + (T 'ГБ') }
    if ($b -ge 1MB) { return ([math]::Round($b / 1MB, 1)).ToString() + ' ' + (T 'МБ') }
    return ([math]::Max(1, [math]::Round($b / 1KB))).ToString() + ' ' + (T 'КБ')
}
function Update-FileRestore {
    $p = $script:FileRestore; if (-not $p) { return }
    $q = $p.Search.Text.Trim().ToLowerInvariant()
    $p.Hint.Visibility = $(if ($p.Search.Text) { 'Collapsed' } else { 'Visible' })
    $p.List.Children.Clear(); $p.Boxes.Clear()
    $found = @($p.Items | Where-Object { -not $q -or $_.Name.ToLowerInvariant().Contains($q) -or $_.Orig.ToLowerInvariant().Contains($q) })
    foreach ($it in @($found | Select-Object -First 300)) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Margin = '0,0,0,8'; $cb.Tag = $it
        $cs = New-Object System.Windows.Controls.StackPanel; $cs.Margin = '4,0,0,0'
        $nm = $it.Name; if ($it.IsDir) { $nm = $nm + '  (' + (T 'папка') + ')' }
        [void]$cs.Children.Add((New-Tb $nm 13 '#E6EFEA' $true))
        $when = ''; if ($it.Deleted) { $when = $it.Deleted.ToString('dd.MM.yyyy HH:mm') }
        [void]$cs.Children.Add((New-Tb ((T 'Был в') + ' ' + $it.Folder + '  ·  ' + (T 'удалён') + ' ' + $when + '  ·  ' + (Format-SnSize $it.Size)) 11 '#8C9A93'))
        $cb.Content = $cs
        $cb.Add_Click({ Update-FileRestoreCount })
        [void]$p.Boxes.Add($cb); [void]$p.List.Children.Add($cb)
    }
    if (-not $found.Count) {
        $t = $(if ($p.Items.Count) { T 'В Корзине такого нет. Попробуйте способы ниже.' } else { T 'Корзина пуста. Попробуйте способы ниже.' })
        $e = New-Tb $t 13 '#8C9A93'; $e.Margin = '4,8,0,0'; [void]$p.List.Children.Add($e)
    } elseif ($found.Count -gt 300) {
        $e = New-Tb ((T 'Показаны первые 300 из') + ' ' + $found.Count + '. ' + (T 'Уточните поиск.')) 12 '#8C9A93'; $e.Margin = '4,4,0,0'; [void]$p.List.Children.Add($e)
    }
    Update-FileRestoreCount
}
function Update-FileRestoreCount {
    $p = $script:FileRestore; if (-not $p) { return }
    $n = @($p.Boxes | Where-Object { $_.IsChecked }).Count
    $p.Count.Text = (T 'В Корзине:') + ' ' + $p.Items.Count + '   ' + (T 'Отмечено:') + ' ' + $n
    $p.BtnRestore.IsEnabled = ($n -gt 0)
}
# Прошлые версии папки (точки восстановления и теневые копии Windows) и История файлов.
function Open-PreviousVersions {
    Add-Type -AssemblyName System.Windows.Forms
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.Description = T 'Выберите папку, где лежал файл. Откроются её свойства на вкладке «Предыдущие версии».'
    $fb.SelectedPath = [Environment]::GetFolderPath('MyDocuments')
    if ($fb.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $dir = $fb.SelectedPath
    $copies = -1
    if ($script:IsAdmin) {
        try {
            $vid = (Get-CimInstance Win32_Volume -ErrorAction Stop | Where-Object { $_.DriveLetter -and $dir.StartsWith([string]$_.DriveLetter, 'OrdinalIgnoreCase') } | Select-Object -First 1).DeviceID
            $copies = @(Get-CimInstance Win32_ShadowCopy -ErrorAction Stop | Where-Object { [string]$_.VolumeName -eq [string]$vid }).Count
        } catch { $copies = -1 }
    }
    if ($copies -eq 0) {
        Show-Msg (T 'Прошлых версий на этом диске нет: защита системы (точки восстановления) была выключена. Попробуйте глубокий поиск на диске. Чтобы в будущем такого не было, включите «Создать точку восстановления» в Supernova или Историю файлов в Windows.') '' 'Information'
        return
    }
    try { (New-Object -ComObject Shell.Application).Namespace($dir).Self.InvokeVerb('properties') } catch {}
    Show-Msg (T 'Откроется окно свойств папки. Перейдите на вкладку «Предыдущие версии», выберите версию по дате и нажмите «Открыть», чтобы найти файл, или «Восстановить».') '' 'Information'
}
function Open-FileHistory {
    $fh = Join-Path $env:windir 'System32\FileHistory.exe'
    if (Test-Path -LiteralPath $fh) { Start-Process $fh } else { Show-Msg (T 'История файлов в этой Windows недоступна.') '' 'Information' }
}
# Глубокий поиск: где искать, куда сохранять и насколько тщательно.
function Show-DeepRecover([string]$query) {
    if (-not $query.Trim()) { Show-Msg (T 'Напишите в поиске часть имени файла или расширение (например, отчёт или .docx), затем нажмите «Глубокий поиск» ещё раз.') '' 'Information'; return $false }
    if (-not $script:IsAdmin) {
        Show-Msg (T 'Глубокий поиск работает только с правами администратора. Supernova сейчас перезапустится с ними и снова откроет «Вернуть удалённый файл».') '' 'Information'
        Restart-AsAdmin $false 'file-restore'
        return $true
    }
    $drives = @([IO.DriveInfo]::GetDrives() | Where-Object { try { $_.IsReady -and ([string]$_.DriveType -eq 'Fixed' -or [string]$_.DriveType -eq 'Removable') } catch { $false } })
    if ($drives.Count -lt 2) {
        Show-Msg (T 'Для глубокого поиска нужен второй диск или флешка: найденное нельзя сохранять на тот же диск, иначе оно затрёт удалённые файлы. Вставьте флешку и нажмите ещё раз.') '' 'Information'
        return $false
    }
    $win = New-DarkWindow (T 'Глубокий поиск') 560 380
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb (T 'Глубокий поиск на диске') 18 '#E6EFEA' $true))
    $s1 = New-Tb ((T 'Ищем:') + ' ' + $query.Trim() + '. ' + (T 'Чем меньше работать на диске после удаления, тем больше шансов найти файл.')) 12 '#8C9A93'; $s1.Margin = '0,4,0,12'; [void]$sp.Children.Add($s1)
    $mk = {
        param($label, $sel)
        [void]$sp.Children.Add((New-Tb $label 13 '#C9D6CF'))
        $cb = New-Object System.Windows.Controls.ComboBox; $cb.Margin = '0,4,0,10'; $cb.Padding = '8,4'
        foreach ($d in $drives) {
            $nm = $d.Name.TrimEnd('\'); $lb = ''; try { $lb = $d.VolumeLabel } catch {}
            $txt = $nm + '  ' + $lb + '  (' + (T 'свободно') + ' ' + (Format-SnSize $d.AvailableFreeSpace) + ')'
            $ci = New-Object System.Windows.Controls.ComboBoxItem; $ci.Content = $txt; $ci.Tag = $nm; [void]$cb.Items.Add($ci)
        }
        $cb.SelectedIndex = $sel
        [void]$sp.Children.Add($cb); return $cb
    }
    $sysI = 0; for ($i = 0; $i -lt $drives.Count; $i++) { if ($drives[$i].Name.StartsWith($env:SystemDrive, 'OrdinalIgnoreCase')) { $sysI = $i } }
    $cSrc = & $mk (T 'Где был файл') $sysI
    $cDst = & $mk (T 'Куда сохранить найденное (другой диск или флешка)') $(if ($sysI -eq 0) { 1 } else { 0 })
    $rFast = New-Object System.Windows.Controls.RadioButton; $rFast.Content = (T 'Быстро: недавно удалённые файлы (минуты)'); $rFast.IsChecked = $true; $rFast.Margin = '0,2,0,4'; $rFast.Foreground = Br '#E6EFEA'
    $rDeep = New-Object System.Windows.Controls.RadioButton; $rDeep.Content = (T 'Тщательно: давно удалённые, после форматирования, флешки (может идти часы)'); $rDeep.Foreground = Br '#E6EFEA'
    [void]$sp.Children.Add($rFast); [void]$sp.Children.Add($rDeep)
    $bp = New-Object System.Windows.Controls.StackPanel; $bp.Orientation = 'Horizontal'; $bp.HorizontalAlignment = 'Right'; $bp.Margin = '0,16,0,0'
    $bGo = New-DlgButton (T 'Искать') 'BtnBase'; $bNo = New-DlgButton (T 'Отмена')
    [void]$bp.Children.Add($bNo); [void]$bp.Children.Add($bGo); [void]$sp.Children.Add($bp)
    $win.Content = $sp
    $script:DeepDlg = @{ Go = $false; Win = $win; Src = $cSrc; Dst = $cDst }
    $bNo.Add_Click({ $script:DeepDlg.Win.Close() })
    $bGo.Add_Click({
        $d = $script:DeepDlg
        if ([string]$d.Src.SelectedItem.Tag -eq [string]$d.Dst.SelectedItem.Tag) { Show-Msg (T 'Выберите для сохранения другой диск или флешку.') '' 'Warning'; return }
        $d.Go = $true; $d.Win.Close()
    })
    [void]$win.ShowDialog()
    $go = $script:DeepDlg.Go; $script:DeepDlg = $null
    if (-not $go) { return $false }
    $src = [string]$cSrc.SelectedItem.Tag; $dst = [string]$cDst.SelectedItem.Tag; $deep = [bool]$rDeep.IsChecked
    $warn = (T 'Supernova найдёт удалённые файлы на диске') + ' ' + $src + ' ' + (T 'с помощью бесплатной программы Microsoft «Windows File Recovery» (если её нет, поставит из Microsoft Store) и сохранит найденное на') + ' ' + $dst + '. ' + (T 'На диске, где был файл, ничего не меняется.')
    [void](Start-WorkJob -Title (T 'Глубокий поиск удалённых файлов') -Steps @((S-Fn 'Invoke-WinFrRecover' @($src, $dst, $query.Trim(), $deep))) -ActionId 'file-deep' -NeedAdmin $true -Risk 'low' -Warn $warn -NoRestore $true)
    try { Set-NavTo 'Log' } catch {}
    return $true
}
function New-FileRestoreWindow {
    $items = @(); try { $items = @(Get-RecycleBinItems) } catch { Append-Log ('Корзина: ' + $_.Exception.Message) }
    $win = New-DarkWindow (T 'Вернуть удалённый файл') 900 680
    $dp = New-Object System.Windows.Controls.DockPanel; $dp.Margin = '18'
    $top = New-Object System.Windows.Controls.StackPanel; $top.Margin = '0,0,0,12'
    [void]$top.Children.Add((New-Tb (T 'Вернуть удалённый файл') 20 '#E6EFEA' $true))
    $sub = New-Tb (T 'Сначала ищем в Корзине. Отметьте файлы и нажмите «Вернуть»: они вернутся туда, где были.') 13 '#8C9A93'; $sub.Margin = '0,4,0,10'
    [void]$top.Children.Add($sub)
    $sg = New-Object System.Windows.Controls.Grid
    $search = New-Object System.Windows.Controls.TextBox; $search.Padding = '8,5'; $search.ToolTip = (T 'Часть имени файла или расширение, например .docx')
    $hint = New-Tb (T 'Часть имени файла или расширение, например .docx') 13 '#6B7A73'; $hint.Margin = '12,0,0,0'; $hint.VerticalAlignment = 'Center'; $hint.IsHitTestVisible = $false
    [void]$sg.Children.Add($search); [void]$sg.Children.Add($hint)
    [void]$top.Children.Add($sg)
    [System.Windows.Controls.DockPanel]::SetDock($top, 'Top'); [void]$dp.Children.Add($top)

    # Низ: другие способы, если в Корзине файла нет.
    $more = New-Object System.Windows.Controls.StackPanel; $more.Margin = '0,12,0,0'
    [void]$more.Children.Add((New-Tb (T 'Нет в Корзине? Другие способы:') 14 '#E6EFEA' $true))
    $wp = New-Object System.Windows.Controls.WrapPanel; $wp.Margin = '-8,8,0,0'
    $bPrev = New-DlgButton (T 'Прошлые версии папки'); $bPrev.ToolTip = (T 'Копии папки, которые Windows сохраняет вместе с точками восстановления')
    $bHist = New-DlgButton (T 'История файлов'); $bHist.ToolTip = (T 'Если в Windows была включена История файлов (копии на другой диск)')
    $bDeep = New-DlgButton (T 'Глубокий поиск на диске'); $bDeep.ToolTip = (T 'Ищет следы удалённых файлов прямо на диске или флешке. Нужен второй диск или флешка для сохранения.')
    foreach ($b in @($bPrev, $bHist, $bDeep)) { $b.Margin = '8,0,0,8'; [void]$wp.Children.Add($b) }
    $bOd = $null
    if ($env:OneDrive -and (Test-Path -LiteralPath $env:OneDrive)) {
        $bOd = New-DlgButton (T 'Корзина OneDrive'); $bOd.Margin = '8,0,0,8'; $bOd.ToolTip = (T 'Файлы, удалённые из OneDrive, 30 дней хранятся в его корзине в интернете')
        [void]$wp.Children.Add($bOd)
    }
    [void]$more.Children.Add($wp)
    $bp = New-Object System.Windows.Controls.DockPanel; $bp.Margin = '0,10,0,0'
    $cnt = New-Tb '' 13 '#8C9A93'; $cnt.VerticalAlignment = 'Center'
    $bRestore = New-DlgButton (T 'Вернуть отмеченные') 'BtnBase'; $bClose = New-DlgButton (T 'Закрыть')
    foreach ($b in @($bRestore, $bClose)) { [System.Windows.Controls.DockPanel]::SetDock($b, 'Right'); [void]$bp.Children.Add($b) }
    [void]$bp.Children.Add($cnt)
    [void]$more.Children.Insert(0, $bp)
    [System.Windows.Controls.DockPanel]::SetDock($more, 'Bottom'); [void]$dp.Children.Add($more)

    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
    $list = New-Object System.Windows.Controls.StackPanel; $sv.Content = $list
    [void]$dp.Children.Add($sv)
    $win.Content = $dp

    $script:FileRestore = @{ Win = $win; Search = $search; Hint = $hint; List = $list; Boxes = (New-Object System.Collections.ArrayList); Items = $items; Count = $cnt; BtnRestore = $bRestore }
    $search.Add_TextChanged({ Update-FileRestore })
    $bClose.Add_Click({ $script:FileRestore.Win.Close() })
    $bRestore.Add_Click({
        $p = $script:FileRestore
        $ok = New-Object System.Collections.ArrayList; $err = New-Object System.Collections.ArrayList
        foreach ($cb in @($p.Boxes | Where-Object { $_.IsChecked })) {
            try { $to = Restore-RecycleItem $cb.Tag; [void]$ok.Add($to); Append-Log ('Возвращён из Корзины: ' + $to) }
            catch { [void]$err.Add($cb.Tag.Name + ': ' + $_.Exception.Message) }
        }
        $p.Items = @(Get-RecycleBinItems); Update-FileRestore
        if ($ok.Count) {
            $msg = (T 'Возвращено:') + ' ' + $ok.Count + "`n`n" + (($ok | Select-Object -First 10) -join "`n")
            if ($err.Count) { $msg += "`n`n" + (T 'Не удалось:') + "`n" + ($err -join "`n") }
            $r = Show-SwDialog $p.Win ($msg + "`n`n" + (T 'Открыть папку с первым возвращённым файлом?')) '' 'YesNo' 'Information'
            if ($r -eq 'Yes') { try { Start-Process explorer.exe ('/select,"' + $ok[0] + '"') } catch {} }
        } elseif ($err.Count) { Show-Msg ((T 'Не удалось вернуть:') + "`n" + ($err -join "`n")) '' 'Warning' }
    })
    $bPrev.Add_Click({ Open-PreviousVersions })
    $bHist.Add_Click({ Open-FileHistory })
    $bDeep.Add_Click({ if (Show-DeepRecover $script:FileRestore.Search.Text) { $script:FileRestore.Win.Close() } })
    if ($bOd) { $bOd.Add_Click({ try { Start-Process 'https://onedrive.live.com/?v=recyclebin' } catch {} }) }
    Update-FileRestore
    return $win
}
function Show-FileRestore {
    $w = New-FileRestoreWindow
    [void]$w.ShowDialog()
    $script:FileRestore = $null
}
