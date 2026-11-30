# ------------------------------------------------------------------------------------
#  ЭЦП и NCALayer (Казахстан) и набор программ для школ РК
# ------------------------------------------------------------------------------------
$script:SchoolApps = 'Google.Chrome Mozilla.Firefox 7zip.7zip ONLYOFFICE.DesktopEditors Adobe.Acrobat.Reader.64-bit VideoLAN.VLC Zoom.Zoom Telegram.TelegramDesktop'
function Show-EdsDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'ЭЦП, eGov и школа' 640 600
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'ЭЦП, NCALayer и eGov' 18 '#3DDC84' $true))
    $t = New-Tb 'Если на egov.kz, в кабинете налогоплательщика или в Kundelik не проходит подпись: «NCALayer не запущен», «ошибка сертификата», ключ не выбирается. Проверка ничего не меняет, починка сверяет часы, ставит сертификаты НУЦ РК с pki.gov.kz и перезапускает NCALayer.' 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $bChk = New-DlgButton 'Проверить ЭЦП' 'BtnGreen'; $bChk.Margin = '0,0,8,8'
    $bFix = New-DlgButton 'Починить ЭЦП'; $bFix.Margin = '0,0,8,8'
    $bNca = New-DlgButton 'Скачать NCALayer'; $bNca.Margin = '0,0,8,8'
    foreach ($b in $bChk, $bFix, $bNca) { [void]$wp.Children.Add($b) }
    [void]$sp.Children.Add($wp)
    $h2 = New-Tb 'Набор для школ РК' 18 '#3DDC84' $true; $h2.Margin = '0,18,0,0'; [void]$sp.Children.Add($h2)
    $t2 = New-Tb 'Программы ставятся тихо через winget, на рабочем столе всех пользователей появляются ярлыки Kundelik, eGov, Bilimland, OnlineMektep, e-Otinish и страницы загрузки NCALayer. Список можно поправить (идентификаторы winget через пробел).' 13 '#8C9A93'
    $t2.Margin = '0,8,0,8'; [void]$sp.Children.Add($t2)
    $tbApps = New-Object System.Windows.Controls.TextBox; $tbApps.TextWrapping = 'Wrap'; $tbApps.Height = 54; $tbApps.Margin = '0,0,0,10'
    $tbApps.Text = $script:SchoolApps; if ($c['SchoolApps']) { $tbApps.Text = [string]$c['SchoolApps'] }
    [void]$sp.Children.Add($tbApps)
    $wp2 = New-Object System.Windows.Controls.WrapPanel
    $bKit = New-DlgButton 'Установить на этот ПК' 'BtnGreen'; $bKit.Margin = '0,0,8,8'
    $bNet = New-DlgButton 'Ставить на все ПК при обслуживании сети'; $bNet.Margin = '0,0,8,8'
    foreach ($b in $bKit, $bNet) { [void]$wp2.Children.Add($b) }
    [void]$sp.Children.Add($wp2)
    $win.Content = $sp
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
