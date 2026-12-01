# ------------------------------------------------------------------------------------
#  ЭЦП и NCALayer (Казахстан) и набор программ для школ РК
# ------------------------------------------------------------------------------------
$script:SchoolApps = 'Google.Chrome Mozilla.Firefox 7zip.7zip ONLYOFFICE.DesktopEditors Adobe.Acrobat.Reader.64-bit VideoLAN.VLC Zoom.Zoom Telegram.TelegramDesktop'
function Show-EdsDialog {
    $c = Get-Cfg
    $win = New-DarkWindow (T 'ЭЦП, eGov и школа') 660 760
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb (T 'ЭЦП, NCALayer и eGov') 18 '#3DDC84' $true))
    $t = New-Tb (T 'Если на egov.kz, в кабинете налогоплательщика или в Kundelik не проходит подпись: «NCALayer не запущен», «ошибка сертификата», ключ не выбирается. Проверка ничего не меняет, починка сверяет часы, ставит сертификаты НУЦ РК с pki.gov.kz и перезапускает NCALayer.') 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $bChk = New-DlgButton (T 'Проверить ЭЦП') 'BtnGreen'; $bChk.Margin = '0,0,8,8'
    $bFix = New-DlgButton (T 'Починить ЭЦП'); $bFix.Margin = '0,0,8,8'
    $bNca = New-DlgButton (T 'Скачать NCALayer'); $bNca.Margin = '0,0,8,8'
    foreach ($b in $bChk, $bFix, $bNca) { [void]$wp.Children.Add($b) }
    [void]$sp.Children.Add($wp)
    # Срок действия ЭЦП: из хранилища Windows (токены) или дата, которую человек вводит один раз.
    $h3 = New-Tb (T 'Срок действия ЭЦП') 18 '#3DDC84' $true; $h3.Margin = '0,14,0,0'; [void]$sp.Children.Add($h3)
    $now = (Get-Date).Date
    $certs = @(Get-EdsExpiry | Where-Object { $_.Src -eq 'cert' })
    foreach ($e in $certs) {
        $left = [int]($e.Until.Date - $now).TotalDays
        $col = '#3DDC84'; if ($left -le 30) { $col = '#F5A524' }; if ($left -lt 0) { $col = '#F87171' }
        $l = New-Tb ($e.Name + ': ' + (T 'действует до') + ' ' + $e.Until.ToString('dd.MM.yyyy') + ' (' + $left + ' ' + (T 'дн.') + ')') 13 $col; $l.Margin = '0,6,0,0'; [void]$sp.Children.Add($l)
    }
    $t3 = New-Tb (T 'Файл ключа (.p12) защищён паролем, поэтому его срок нельзя узнать без вас. Посмотрите дату «действует до» в NCALayer или на pki.gov.kz и введите её один раз: Supernova предупредит за 30 дней значком у часов и при проверке.') 13 '#8C9A93'
    $t3.Margin = '0,8,0,6'; [void]$sp.Children.Add($t3)
    $c0 = Get-Cfg
    $row = New-Object System.Windows.Controls.WrapPanel
    $tbDate = New-Object System.Windows.Controls.TextBox; $tbDate.Width = 120; $tbDate.Margin = '0,0,8,8'; $tbDate.ToolTip = (T 'ДД.ММ.ГГГГ')
    if ([string]$c0['EdsUntil']) { try { $tbDate.Text = ([datetime]::ParseExact([string]$c0['EdsUntil'], 'yyyy-MM-dd', $null)).ToString('dd.MM.yyyy') } catch {} }
    $tbName = New-Object System.Windows.Controls.TextBox; $tbName.Width = 220; $tbName.Margin = '0,0,8,8'; $tbName.Text = [string]$c0['EdsName']; $tbName.ToolTip = (T 'Чей ключ (необязательно)')
    $bSave = New-DlgButton (T 'Сохранить') 'BtnGreen'; $bSave.Margin = '0,0,8,8'
    $bClr = New-DlgButton (T 'Убрать'); $bClr.Margin = '0,0,8,8'
    $lbD = New-Tb (T 'Действует до:') 13 '#E6EFEA'; $lbD.Margin = '0,6,8,0'
    $lbN = New-Tb (T 'Чей ключ:') 13 '#E6EFEA'; $lbN.Margin = '0,6,8,0'
    foreach ($x in $lbD, $tbDate, $lbN, $tbName, $bSave, $bClr) { [void]$row.Children.Add($x) }
    [void]$sp.Children.Add($row)
    $lbRes = New-Tb '' 13 '#8C9A93'; [void]$sp.Children.Add($lbRes)
    $bSave.Add_Click({
        $d = $null
        foreach ($f in 'dd.MM.yyyy', 'd.M.yyyy', 'dd.MM.yy', 'yyyy-MM-dd') { try { $d = [datetime]::ParseExact($tbDate.Text.Trim(), $f, $null); break } catch {} }
        if (-not $d) { $lbRes.Text = (T 'Не понял дату. Пример: 25.11.2027'); $lbRes.Foreground = Br '#F5A524'; return }
        $c = Get-Cfg; $c['EdsUntil'] = $d.ToString('yyyy-MM-dd'); $c['EdsName'] = $tbName.Text.Trim(); Save-Cfg $c
        $left = [int]($d.Date - (Get-Date).Date).TotalDays
        $lbRes.Text = (T 'Сохранено.') + ' ' + (T 'Осталось дней:') + ' ' + $left; $lbRes.Foreground = Br $(if ($left -le 30) { '#F5A524' } else { '#3DDC84' })
    })
    $bClr.Add_Click({ $c = Get-Cfg; [void]$c.Remove('EdsUntil'); [void]$c.Remove('EdsName'); Save-Cfg $c; $tbDate.Text = ''; $tbName.Text = ''; $lbRes.Text = (T 'Дата убрана.'); $lbRes.Foreground = Br '#8C9A93' })
    # Запасной способ, когда NCALayer не работает.
    $h4 = New-Tb (T 'Если NCALayer не работает') 18 '#3DDC84' $true; $h4.Margin = '0,14,0,0'; [void]$sp.Children.Add($h4)
    $t4 = New-Tb (T 'На egov.kz, в кабинете налогоплательщика и на многих госсайтах можно войти и подписать через QR-код: выберите «Подписать через eGov Mobile» или «QR-код» и отсканируйте его в приложении eGov Mobile на телефоне. И наоборот: если не проходит QR-подпись, подпишите файлом ключа ЭЦП через NCALayer. Тексты частых ошибок ЭЦП, NCALayer, ЭСФ и Kundelik есть в «Справочнике ошибок» (раздел «Казахстан»).') 13 '#8C9A93'
    $t4.Margin = '0,8,0,0'; [void]$sp.Children.Add($t4)
    $h2 = New-Tb (T 'Набор для школ РК') 18 '#3DDC84' $true; $h2.Margin = '0,18,0,0'; [void]$sp.Children.Add($h2)
    $t2 = New-Tb (T 'Программы ставятся тихо через winget, на рабочем столе всех пользователей появляются ярлыки Kundelik, eGov, Bilimland, OnlineMektep, e-Otinish и страницы загрузки NCALayer. Список можно поправить (идентификаторы winget через пробел).') 13 '#8C9A93'
    $t2.Margin = '0,8,0,8'; [void]$sp.Children.Add($t2)
    $tbApps = New-Object System.Windows.Controls.TextBox; $tbApps.TextWrapping = 'Wrap'; $tbApps.Height = 54; $tbApps.Margin = '0,0,0,10'
    $tbApps.Text = $script:SchoolApps; if ($c['SchoolApps']) { $tbApps.Text = [string]$c['SchoolApps'] }
    [void]$sp.Children.Add($tbApps)
    $wp2 = New-Object System.Windows.Controls.WrapPanel
    $bKit = New-DlgButton (T 'Установить на этот ПК') 'BtnGreen'; $bKit.Margin = '0,0,8,8'
    $bNet = New-DlgButton (T 'Ставить на все ПК при обслуживании сети'); $bNet.Margin = '0,0,8,8'
    foreach ($b in $bKit, $bNet) { [void]$wp2.Children.Add($b) }
    [void]$sp.Children.Add($wp2)
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Content = $sp
    $win.Content = $sv
    $bChk.Add_Click({
        $win.Close()
        [void](Start-WorkJob -Title 'Проверка ЭЦП и NCALayer' -Steps @( (S-Fn 'Invoke-EdsCheck') ) -NoRestore $true)
    })
    $bFix.Add_Click({
        $win.Close()
        [void](Start-WorkJob -Title 'Починка ЭЦП и NCALayer' -Steps @( (S-Fn 'Invoke-EdsFix') ) -NeedAdmin $true -Risk 'medium' -ActionId 'eds-fix')
    })
    $bNca.Add_Click({ Start-Process -FilePath 'https://ncl.pki.gov.kz/' })
    $bKit.Add_Click({
        $apps = $tbApps.Text.Trim(); Set-CfgValue 'SchoolApps' $apps
        $win.Close()
        [void](Start-WorkJob -Title 'Набор программ для школы' -Steps @( (S-Fn 'Invoke-SchoolKit' @($apps)) ) -NeedAdmin $true -Risk 'medium' -ActionId 'school-kit')
    })
    $bNet.Add_Click({
        $apps = $tbApps.Text.Trim(); Set-CfgValue 'SchoolApps' $apps
        $have = @($script:UI.TbNetApps.Text -split '[\s,;]+' | Where-Object { $_ })
        $add = @($apps -split '[\s,;]+' | Where-Object { $_ -and $have -notcontains $_ })
        $script:UI.TbNetApps.Text = (@($have) + @($add)) -join ' '
        $script:UI.ChkNetApps.IsChecked = $true
        try { Save-NetUi } catch {}
        $win.Close()
        Show-Verdict 'ok' ('Набор для школ добавлен в обслуживание сети (' + $add.Count + ' новых программ). Они установятся на все ПК при следующем обслуживании, из общего кэша главного ПК.') ''
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnEds.Add_Click({ try { Show-EdsDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
Mark-Boot '68'
