# ------------------------------------------------------------------------------------
#  Скорость интернета и резервная копия (простой режим)
# ------------------------------------------------------------------------------------
$script:UI.BtnSimpleSpeed.Add_Click({ [void](Start-WorkJob -Title 'Проверка интернета и Wi-Fi' -Steps @( (S-Fn 'Invoke-SpeedTest') ) -ActionId 'speed-test' -NoRestore $true) })
$script:UI.BtnSimpleBackup.Add_Click({
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.Description = 'Куда сохранить копию документов, фото и рабочего стола? Лучше выбрать флешку или внешний диск.'
    try { $rem = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop); if ($rem.Count -gt 0) { $fb.SelectedPath = $rem[0].DeviceID + '\' } } catch {}
    if ($fb.ShowDialog() -ne 'OK') { return }
    $dest = $fb.SelectedPath
    [void](Start-WorkJob -Title 'Копия личных файлов' -Steps @( (S-Fn 'Invoke-UserBackup' @($dest)) ) -ActionId 'user-backup' -NoRestore $true -OnDone {
        param($t, $x)
        $b = @(Get-JobData 'BACKUP'); if ($b.Count -gt 0) { $p = $b[0].Substring(7); if (Test-Path -LiteralPath $p) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $p + '"') } }
    })
})

# ------------------------------------------------------------------------------------
#  Подпись программы сертификатом
# ------------------------------------------------------------------------------------
function Set-SwSignature([string]$file, $cert) {
    $r = $null
    try { $r = Set-AuthenticodeSignature -FilePath $file -Certificate $cert -HashAlgorithm SHA256 -TimestampServer 'http://timestamp.digicert.com' -ErrorAction Stop } catch {}
    if ($null -eq $r -or $r.Status -eq 'UnknownError') { $r = Set-AuthenticodeSignature -FilePath $file -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop }
    return [string]$r.Status
}
function Invoke-SignSupernova($cert, [bool]$selfSigned) {
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Подписывать можно, только когда Supernova запущена через Supernova.exe.' '' 'Information'; return }
    $out = Join-Path (Split-Path $script:ExePath) 'Подписанный Supernova'
    [void](New-Item -ItemType Directory -Force -Path $out)
    Copy-Item -LiteralPath $script:ExePath -Destination (Join-Path $out 'Supernova.exe') -Force
    Copy-Item -LiteralPath $script:SelfPath -Destination (Join-Path $out 'WinHelper.ps1') -Force
    $cerPath = ''
    if ($selfSigned) {
        $cerPath = Join-Path $out 'Supernova-сертификат.cer'
        [void](Export-Certificate -Cert $cert -FilePath $cerPath -Force)
        # Этот ПК начинает доверять сертификату (без вопросов Windows, так как программа запущена от администратора).
        [void](& certutil.exe -addstore -f Root $cerPath 2>&1); [void](& certutil.exe -addstore -f TrustedPublisher $cerPath 2>&1)
    }
    $s1 = Set-SwSignature (Join-Path $out 'Supernova.exe') $cert
    $s2 = Set-SwSignature (Join-Path $out 'WinHelper.ps1') $cert
    $c = Get-Cfg; $c['SignThumb'] = $cert.Thumbprint; $c['SignedDir'] = $out; $c['SignCer'] = $cerPath; Save-Cfg $c
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $out + '"')
    $txt = 'Готово. Подписанные файлы: ' + $out + "`r`n`r`nSupernova.exe: " + $s1 + ', WinHelper.ps1: ' + $s2 + '.'
    if ($selfSigned) { $txt += "`r`n`r`nЭто сертификат вашей школы. Ему доверяют только ПК, где он установлен: при сетевом обслуживании и кнопке «Установить / обновить Supernova на всех ПК» он ставится на каждый компьютер автоматически. В домене его можно также раздать групповой политикой (файл Supernova-сертификат.cer)." }
    $txt += "`r`n`r`nТеперь по сети будут разноситься подписанные файлы."
    Show-Msg $txt 'Подпись программы'
}
function Show-SignDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'подпись программы' 600 470
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Подпись Supernova.exe' 18 '#3DDC84' $true))
    $t = New-Tb ('Подпись показывает Windows и антивирусу, кто выпустил программу и что файл не изменён.' + "`n`n" +
        'Сертификат школы (бесплатно): Supernova создаёт свой сертификат и ставит его на все ПК при сетевом обслуживании. Внутри школы программе будут доверять, но на чужих ПК подпись будет «неизвестной».' + "`n`n" +
        'Купленный сертификат (.pfx): от центра сертификации (Sectigo, DigiCert, Certum и др.). Ему доверяют все компьютеры, а SmartScreen перестаёт предупреждать после набора репутации.') 13 '#8C9A93'
    $t.Margin = '0,8,0,14'; [void]$sp.Children.Add($t)
    $cur = 'Сертификат ещё не выбран.'
    if ($c['SignThumb']) { $cc = Get-Item -LiteralPath ('Cert:\CurrentUser\My\' + [string]$c['SignThumb']) -ErrorAction SilentlyContinue; if ($cc) { $cur = 'Текущий сертификат: ' + $cc.Subject + ', действует до ' + $cc.NotAfter.ToString('dd.MM.yyyy') } }
    $tc = New-Tb $cur 13; $tc.Margin = '0,0,0,14'; [void]$sp.Children.Add($tc)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $b1 = New-DlgButton 'Сертификат школы: создать и подписать' 'BtnGreen'; $b1.Margin = '0,0,8,8'
    $b2 = New-DlgButton 'Подписать своим сертификатом (.pfx)'; $b2.Margin = '0,0,8,8'
    [void]$wp.Children.Add($b1); [void]$wp.Children.Add($b2); [void]$sp.Children.Add($wp)
    $win.Content = $sp
    $b1.Add_Click({
        try {
            $cert = $null; $cc = Get-Cfg
            if ($cc['SignThumb']) { $cert = Get-Item -LiteralPath ('Cert:\CurrentUser\My\' + [string]$cc['SignThumb']) -ErrorAction SilentlyContinue }
            if (-not $cert -or -not $cert.HasPrivateKey -or $cert.Issuer -ne $cert.Subject) {
                $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject ('CN=Supernova (' + $env:USERDOMAIN + ')') -CertStoreLocation 'Cert:\CurrentUser\My' -NotAfter (Get-Date).AddYears(10) -HashAlgorithm SHA256
            }
            $win.Close(); Invoke-SignSupernova $cert $true
        } catch { Show-Msg ('Не удалось подписать: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b2.Add_Click({
        $od = New-Object Microsoft.Win32.OpenFileDialog; $od.Filter = 'Сертификат (*.pfx;*.p12)|*.pfx;*.p12'
        if (-not $od.ShowDialog()) { return }
        $pw = New-DarkWindow 'пароль сертификата' 380 180
        $ps2 = New-Object System.Windows.Controls.StackPanel; $ps2.Margin = '16'
        [void]$ps2.Children.Add((New-Tb 'Пароль от файла сертификата:' 13))
        $pb = New-Object System.Windows.Controls.PasswordBox; $pb.Margin = '0,6,0,10'; [void]$ps2.Children.Add($pb)
        $ok = New-DlgButton 'Подписать' 'BtnGreen'; $ok.Margin = '0'; $ok.HorizontalAlignment = 'Left'; [void]$ps2.Children.Add($ok)
        $pw.Content = $ps2
        $ok.Add_Click({ $pw.Tag = $pb.Password; $pw.Close() })
        [void]$pw.ShowDialog()
        if ($null -eq $pw.Tag) { return }
        try {
            $ss = ConvertTo-SecureString ([string]$pw.Tag) -AsPlainText -Force
            $cert = @(Import-PfxCertificate -FilePath $od.FileName -CertStoreLocation 'Cert:\CurrentUser\My' -Password $ss -ErrorAction Stop)[0]
            if (-not $cert.HasPrivateKey) { throw 'в файле нет закрытого ключа' }
            $win.Close(); Invoke-SignSupernova $cert $false
        } catch { Show-Msg ('Не удалось использовать сертификат: ' + $_.Exception.Message) '' 'Warning' }
    })
    [void]$win.ShowDialog()
}
function Open-SignTool { if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }; try { Show-SignDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } }

# ------------------------------------------------------------------------------------
#  Значок у часов (слежение в фоне)
# ------------------------------------------------------------------------------------
$script:RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
function Get-TrayCmd {
    if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { return ('"' + $script:ExePath + '" --tray') }
    return ('conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -Tray')
}
function Switch-Tray {
    if (Test-TrayOn) {
        Remove-ItemProperty -Path $script:RunKey -Name 'Supernova tray' -ErrorAction SilentlyContinue
        # Если значок включён для всех пользователей (установщик, сетевое обслуживание), выключаем его для этого человека флажком.
        try { [void](New-Item -Path 'HKCU:\Software\Supernova' -Force); Set-ItemProperty -Path 'HKCU:\Software\Supernova' -Name 'TrayOff' -Value 1 -Type DWord } catch {}
        Show-Verdict 'info' 'Слежение в фоне выключено. Значок у часов исчезнет после перезагрузки (или закройте его через правый клик: «Выход»).' ''
        return
    }
    Remove-ItemProperty -Path 'HKCU:\Software\Supernova' -Name 'TrayOff' -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $script:RunKey -Name 'Supernova tray' -Value (Get-TrayCmd)
    if ($script:ExePath -and (Test-Path -LiteralPath $script:ExePath)) { Start-Process -FilePath $script:ExePath -ArgumentList '--tray' }
    else { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '" -Tray') }
    Show-Verdict 'ok' 'Значок Supernova у часов включён и будет запускаться вместе с Windows. Он тихо следит за местом на диске, состоянием дисков, памятью и перегревом и предупредит, если что-то не так.' ''
}
$script:UI.BtnTray.Add_Click({ Switch-Tray })

# ------------------------------------------------------------------------------------
#  Установка на этот ПК и автообновление
# ------------------------------------------------------------------------------------
$script:InstDir = Join-Path $env:LOCALAPPDATA 'Programs\Supernova'
$script:UninstKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Supernova'
function New-Shortcut([string]$lnk, [string]$target, [string]$arguments = '') {
    $sh = New-Object -ComObject WScript.Shell
    $l = $sh.CreateShortcut($lnk); $l.TargetPath = $target; $l.Arguments = $arguments; $l.WorkingDirectory = (Split-Path $target); $l.IconLocation = $target + ',0'; $l.Description = 'Supernova'; $l.Save()
}
# ------------------------------------------------------------------------------------
#  Переезд со старого имени Syswell на Supernova (один раз, через несколько секунд после запуска):
#  ярлыки, значок у часов, задания планировщика и запись «Удаление программ» получают новое имя.
#  Если программа была установлена в ...\Programs\Syswell, её копия ставится в ...\Programs\Supernova,
#  а старая папка удаляется при следующем запуске уже новой копии.
# ------------------------------------------------------------------------------------
function Invoke-RenameMigration {
    $mark = Join-Path $env:SUPERNOVA_ROOT 'Supernova\renamed.txt'
    $oldInst = Join-Path $env:LOCALAPPDATA 'Programs\Syswell'
    # Старая папка установки: удаляем, когда запущена уже не она.
    if ((Test-Path -LiteralPath $oldInst) -and -not ($script:ExePath -and $script:ExePath.StartsWith($oldInst, [StringComparison]::OrdinalIgnoreCase))) {
        if (Test-Path -LiteralPath (Join-Path $script:InstDir 'Supernova.exe')) { Remove-Item -LiteralPath $oldInst -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if (Test-Path -LiteralPath $mark) { return }
    $log = New-Object System.Collections.ArrayList
    $exe = $script:ExePath
    try {
        # 1. Установленная копия в старой папке -> новая папка.
        if ($exe -and $exe.StartsWith($oldInst, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $exe)) {
            [void](New-Item -ItemType Directory -Force -Path $script:InstDir)
            $dst = Join-Path $script:InstDir 'Supernova.exe'
            Copy-Item -LiteralPath $exe -Destination $dst -Force
            $exe = $dst; [void]$log.Add('программа: ' + $dst)
            if (Test-Path -LiteralPath $script:UninstKey) { } else {
                [void](New-Item -Path $script:UninstKey -Force)
                foreach ($kv in @(@('DisplayName', 'Supernova'), @('DisplayVersion', $script:AppVersion), @('Publisher', 'Supernova'), @('DisplayIcon', $dst), @('InstallLocation', $script:InstDir), @('UninstallString', ('"' + $dst + '" --uninstall')))) { Set-ItemProperty -Path $script:UninstKey -Name $kv[0] -Value $kv[1] }
                Set-ItemProperty -Path $script:UninstKey -Name 'NoModify' -Value 1 -Type DWord; Set-ItemProperty -Path $script:UninstKey -Name 'NoRepair' -Value 1 -Type DWord
            }
        }
        # 2. Запись «Удаление программ» со старым именем.
        $oldUn = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Syswell'
        if (Test-Path -LiteralPath $oldUn) {
            if (-not (Test-Path -LiteralPath $script:UninstKey)) {
                [void](New-Item -Path $script:UninstKey -Force)
                $o = Get-ItemProperty -LiteralPath $oldUn
                foreach ($pn in 'DisplayVersion', 'DisplayIcon', 'InstallLocation', 'UninstallString', 'NoModify', 'NoRepair') { if ($null -ne $o.$pn) { Set-ItemProperty -Path $script:UninstKey -Name $pn -Value $o.$pn } }
                Set-ItemProperty -Path $script:UninstKey -Name 'DisplayName' -Value 'Supernova'; Set-ItemProperty -Path $script:UninstKey -Name 'Publisher' -Value 'Supernova'
                if ($exe) { Set-ItemProperty -Path $script:UninstKey -Name 'DisplayIcon' -Value $exe; Set-ItemProperty -Path $script:UninstKey -Name 'UninstallString' -Value ('"' + $exe + '" --uninstall') }
            }
            Remove-Item -LiteralPath $oldUn -Recurse -Force -ErrorAction SilentlyContinue; [void]$log.Add('удаление программ')
        }
        # 3. Ярлыки.
        foreach ($dir in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('CommonDesktopDirectory'))) {
            if (-not $dir) { continue }
            $ol = Join-Path $dir 'Syswell.lnk'
            if (-not (Test-Path -LiteralPath $ol)) { continue }
            try {
                $sh = New-Object -ComObject WScript.Shell; $l = $sh.CreateShortcut($ol)
                $tgt = [string]$l.TargetPath
                if ($exe -and ($tgt -eq $script:ExePath -or $tgt -like '*\Syswell\Syswell.exe')) { $tgt = $exe }
                New-Shortcut (Join-Path $dir 'Supernova.lnk') $tgt ([string]$l.Arguments)
                Remove-Item -LiteralPath $ol -Force -ErrorAction Stop; [void]$log.Add('ярлык ' + $dir)
            } catch {}
        }
        # 4. Значок у часов.
        $tr = $null; try { $tr = (Get-ItemProperty -Path $script:RunKey -Name 'Syswell tray' -ErrorAction Stop).'Syswell tray' } catch {}
        if ($tr) {
            if ($exe) { $tr = '"' + $exe + '" --tray' }
            Set-ItemProperty -Path $script:RunKey -Name 'Supernova tray' -Value $tr
            Remove-ItemProperty -Path $script:RunKey -Name 'Syswell tray' -ErrorAction SilentlyContinue; [void]$log.Add('значок у часов')
        }
        # 5. Задания планировщика (еженедельная проверка, сеть).
        foreach ($pair in @(@('Syswell weekly check', 'Supernova weekly check'), @('Syswell network', 'Supernova network'))) {
            try {
                $xml = Export-ScheduledTask -TaskName $pair[0] -ErrorAction Stop
                if ($exe -and $script:ExePath) { $xml = $xml.Replace($script:ExePath, $exe) }
                [void](Register-ScheduledTask -TaskName $pair[1] -Xml $xml -Force -ErrorAction Stop)
                Unregister-ScheduledTask -TaskName $pair[0] -Confirm:$false -ErrorAction SilentlyContinue; [void]$log.Add('задание ' + $pair[1])
            } catch {}
        }
    } catch { [void]$log.Add('ошибка: ' + $_.Exception.Message) }
    try { [System.IO.File]::WriteAllText($mark, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + ($log -join '; ')) } catch {}
    if ($log.Count) { try { Append-Log ('Переход на новое имя Supernova: ' + ($log -join ', ') + '.') } catch {} }
}
# Установка «для всех пользователей» старым установщиком (Program Files\Syswell): ярлыки в «Пуске» и на общем рабочем столе,
# «Удаление программ» и значок у часов в HKLM. Менять их можно только с правами администратора.
$script:RenamePcScript = @'
$sh = New-Object -ComObject WScript.Shell
foreach ($d in @([Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('CommonDesktopDirectory'))) {
    if (-not $d) { continue }
    $ol = Join-Path $d 'Syswell.lnk'
    if (-not (Test-Path -LiteralPath $ol)) { continue }
    try {
        $l = $sh.CreateShortcut($ol); $n = $sh.CreateShortcut((Join-Path $d 'Supernova.lnk'))
        $n.TargetPath = $l.TargetPath; $n.Arguments = $l.Arguments; $n.WorkingDirectory = $l.WorkingDirectory
        $n.IconLocation = [string]$l.TargetPath + ',0'; $n.Description = 'Supernova: проверка и исправление Windows'; $n.Save()
        Remove-Item -LiteralPath $ol -Force
    } catch {}
}
$k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Syswell'
if (Test-Path -LiteralPath $k) { Set-ItemProperty -LiteralPath $k -Name 'DisplayName' -Value 'Supernova'; Set-ItemProperty -LiteralPath $k -Name 'Publisher' -Value 'Supernova' }
$r = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
try { $v = (Get-ItemProperty -LiteralPath $r -Name 'Syswell tray' -ErrorAction Stop).'Syswell tray'; Set-ItemProperty -LiteralPath $r -Name 'Supernova tray' -Value $v; Remove-ItemProperty -LiteralPath $r -Name 'Syswell tray' } catch {}
'@
function Test-OldPcInstall {
    foreach ($d in @([Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('CommonDesktopDirectory'))) { if ($d -and (Test-Path -LiteralPath (Join-Path $d 'Syswell.lnk'))) { return $true } }
    try { if ((Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Syswell' -ErrorAction Stop).DisplayName -eq 'Syswell') { return $true } } catch {}
    try { if ($null -ne (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Syswell tray' -ErrorAction Stop)) { return $true } } catch {}
    return $false
}
function Invoke-RenamePcMigration {
    if (-not (Test-OldPcInstall)) { return }
    if ($script:IsAdmin) {
        try { & ([scriptblock]::Create($script:RenamePcScript)); Append-Log 'Переход на новое имя Supernova: ярлыки для всех пользователей и «Удаление программ».' } catch {}
        return
    }
    # Без прав администратора спрашиваем один раз; если отказались, сделаем при запуске от администратора.
    if ((Get-Cfg)['RenamePcAsked']) { return }
    Set-CfgValue 'RenamePcAsked' $true
    $q = (T 'В меню «Пуск» Supernova ещё называется Syswell. Переименовать ярлыки? Windows попросит разрешение.')
    if ((Show-SwDialog $script:Window $q (T 'Новое имя Supernova') 'YesNo' 'Question') -ne 'Yes') { return }
    try {
        $enc = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($script:RenamePcScript))
        $pr = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-EncodedCommand', $enc) -Verb RunAs -WindowStyle Hidden -PassThru
        if ($pr) { [void]$pr.WaitForExit(20000) }
        if (-not (Test-OldPcInstall)) { Append-Log 'Переход на новое имя Supernova: ярлыки для всех пользователей и «Удаление программ».' }
    } catch {}
}
if (-not $Shot -and -not $SelfTest) {
    $script:RenameTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:RenameTimer.Interval = [TimeSpan]::FromSeconds(6)
    $script:RenameTimer.Add_Tick({ $script:RenameTimer.Stop(); if (-not $script:Portable) { try { Invoke-RenameMigration } catch {}; try { Invoke-RenamePcMigration } catch {} }; try { Test-BootImproved } catch {} })
    $script:RenameTimer.Start()
}
function Install-Self {
    if (-not $script:ExePath -or -not (Test-Path -LiteralPath $script:ExePath)) { Show-Msg 'Установка возможна, только когда Supernova запущена через Supernova.exe.' '' 'Information'; return }
    [void](New-Item -ItemType Directory -Force -Path $script:InstDir)
    $dst = Join-Path $script:InstDir 'Supernova.exe'
    if ($script:ExePath -ne $dst) { Copy-Item -LiteralPath $script:ExePath -Destination $dst -Force }
    New-Shortcut (Join-Path ([Environment]::GetFolderPath('Programs')) 'Supernova.lnk') $dst
    New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Supernova.lnk') $dst
    [void](New-Item -Path $script:UninstKey -Force)
    foreach ($kv in @(@('DisplayName', 'Supernova'), @('DisplayVersion', $script:AppVersion), @('Publisher', 'Supernova'), @('DisplayIcon', $dst), @('InstallLocation', $script:InstDir), @('UninstallString', ('"' + $dst + '" --uninstall')))) { Set-ItemProperty -Path $script:UninstKey -Name $kv[0] -Value $kv[1] }
    Set-ItemProperty -Path $script:UninstKey -Name 'NoModify' -Value 1 -Type DWord; Set-ItemProperty -Path $script:UninstKey -Name 'NoRepair' -Value 1 -Type DWord
    $c = Get-Cfg; $c['AutoUpdate'] = $true; Save-Cfg $c
    Show-Msg ('Supernova установлена: ' + $script:InstDir + "`r`n`r`nЯрлыки добавлены на рабочий стол и в меню «Пуск». Удалить программу можно в «Параметры > Приложения» как обычную программу.`r`n`r`nАвтообновление включено: при запуске Supernova проверит новую версию и обновится сам (когда у программы есть страница обновлений).") 'Установка'
    if ($script:ExePath -ne $dst) { Start-Process -FilePath $dst; $script:Window.Close() }
}
function Get-UpdateUrl { $u = [string](Get-Cfg)['UpdateUrl']; if ($u) { return $u }; return $script:UpdateUrl }
function Show-InstallDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'установка и обновления' 600 400
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Установка Supernova на этот ПК' 18 '#3DDC84' $true))
    $inst = Test-Path -LiteralPath (Join-Path $script:InstDir 'Supernova.exe')
    $t = New-Tb ($(if ($inst) { 'Supernova уже установлен в ' + $script:InstDir + '. Повторная установка обновит его до этой версии.' } else { 'Программа будет скопирована в ' + $script:InstDir + ', появятся ярлыки на рабочем столе и в меню «Пуск», а удалить её можно будет как обычную программу. Права администратора не нужны.' })) 13 '#8C9A93'
    $t.Margin = '0,8,0,12'; [void]$sp.Children.Add($t)
    $bI = New-DlgButton 'Установить' 'BtnGreen'; $bI.Margin = '0,0,0,16'; $bI.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bI)
    [void]$sp.Children.Add((New-Tb 'Адрес файла с описанием новой версии (version.json на GitHub или любом сайте):' 13))
    $tbU = New-Object System.Windows.Controls.TextBox; $tbU.Margin = '0,4,0,8'; $tbU.Text = (Get-UpdateUrl); [void]$sp.Children.Add($tbU)
    $chA = New-Object System.Windows.Controls.CheckBox; $chA.Content = 'Проверять и ставить обновления автоматически при запуске'; $chA.IsChecked = ($c['AutoUpdate'] -ne $false); $chA.Foreground = Br '#E6EFEA'; $chA.Margin = '0,0,0,10'; [void]$sp.Children.Add($chA)
    $bS = New-DlgButton 'Сохранить'; $bS.Margin = '0'; $bS.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($bS)
    $win.Content = $sp
    $bI.Add_Click({ $win.Close(); try { Install-Self } catch { Show-Msg ('Не удалось установить: ' + $_.Exception.Message) '' 'Warning' } })
    $bS.Add_Click({ $cc = Get-Cfg; $cc['UpdateUrl'] = $tbU.Text.Trim(); $cc['AutoUpdate'] = [bool]$chA.IsChecked; Save-Cfg $cc; $win.Close(); Show-Verdict 'ok' 'Настройки обновлений сохранены.' '' })
    [void]$win.ShowDialog()
}
$script:UI.BtnInstallSelf.Add_Click({ try { Show-InstallDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })

# ------------------------------------------------------------------------------------
#  Восстановление при загрузке: меню для WinRE / WinPE (когда Windows не запускается)
# ------------------------------------------------------------------------------------
$script:RecoveryHowTo = @'
SUPERNOVA: ВОССТАНОВЛЕНИЕ, КОГДА WINDOWS НЕ ЗАПУСКАЕТСЯ

Меню recovery.cmd работает без Windows: в среде восстановления Windows (WinRE),
с установочной флешки Windows и с загрузочной флешки Supernova (WinPE).

ВАРИАНТ 1. Установочная флешка Windows (самый простой)
  1. Загрузите сломанный ПК с установочной флешки Windows 10/11
     (при включении F12, F11, F8 или Esc - выбрать флешку).
  2. На первом экране нажмите Shift+F10 - откроется командная строка.
  3. Найдите флешку и запустите меню, например:  D:\Supernova\recovery.cmd
     (если не D:, попробуйте E:, F: ... или введите: wmic logicaldisk get name,volumename).

ВАРИАНТ 2. Среда восстановления самой Windows
  1. Три раза подряд прервите загрузку Windows кнопкой питания, или в Windows:
     Supernova Pro - «Восстановление при загрузке» - «Перезагрузить в среду восстановления».
  2. «Поиск и устранение неисправностей» - «Дополнительные параметры» - «Командная строка».
  3. Запустите: C:\Supernova\recovery.cmd  (в этой среде диск Windows часто называется D:,
     тогда D:\Supernova\recovery.cmd) или с флешки, как в варианте 1.

ВАРИАНТ 3. Загрузочный Supernova Recovery (ISO для Ventoy или флешка) - рекомендуется
  1. На исправном ПК запустите make_usb.cmd от имени администратора и выберите 1 (ISO).
     Если Windows ADK нет, он установится сам (нужен интернет, около 4 ГБ).
  2. Через 10-20 минут на рабочем столе появится Supernova_Recovery.iso.
     Скопируйте его на флешку Ventoy (или запишите через Rufus).
  3. Загрузите сломанный ПК с флешки: сразу откроется окно Supernova Recovery
     с кнопкой «Починить автоматически». Внизу окна выберите, куда сохранять журнал
     и спасённые файлы (по умолчанию на флешку).

ЧТО УМЕЕТ МЕНЮ
  1 Диагностика (ничего не меняет)     6 Отменить зависшие обновления
  2 Исправить загрузку (bcdboot)        7 Безопасный режим вкл/выкл
  3 Проверка диска (chkdsk)             8 Точка восстановления
  4 Системные файлы (sfc offline)       9 Спасти личные файлы на флешку
  5 Компоненты Windows (dism offline)   R Полный ремонт: 2, 3, 4, 5

Журнал сохраняется рядом с recovery.cmd: Supernova_recovery_log.txt.
'@
function Write-RecoveryFiles([string]$dir, [bool]$withMaker) {
    [void](New-Item -ItemType Directory -Force -Path $dir)
    [System.IO.File]::WriteAllBytes((Join-Path $dir 'recovery.cmd'), [Convert]::FromBase64String($script:RecoveryCmdB64))
    [System.IO.File]::WriteAllBytes((Join-Path $dir 'recovery.hta'), [Convert]::FromBase64String($script:RecoveryHtaB64))
    [System.IO.File]::WriteAllText((Join-Path $dir 'КАК ПОЛЬЗОВАТЬСЯ.txt'), $script:RecoveryHowTo, (New-Object System.Text.UTF8Encoding $true))
    if ($withMaker) {
        [System.IO.File]::WriteAllBytes((Join-Path $dir 'make_usb.cmd'), [Convert]::FromBase64String($script:MakeUsbB64))
    }
}
function Show-RecoveryDialog {
    $win = New-DarkWindow 'восстановление при загрузке' 640 520
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Когда Windows не запускается' 18 '#3DDC84' $true))
    $t = New-Tb 'Меню восстановления Supernova работает без Windows: чинит загрузчик, проверяет диск и системные файлы (SFC и DISM без запуска Windows), отменяет зависшие обновления, включает безопасный режим и спасает файлы на флешку. Подготовьте его заранее, пока ПК исправен.' 13 '#8C9A93'
    $t.Margin = '0,8,0,14'; [void]$sp.Children.Add($t)
    $b1 = New-DlgButton 'Записать меню на флешку' 'BtnGreen'; $b1.Margin = '0,0,0,4'; $b1.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b1)
    $t1 = New-Tb 'Подойдёт любая флешка, лучше установочная флешка Windows 10/11: загрузитесь с неё, нажмите Shift+F10 и запустите Supernova\recovery.cmd.' 12 '#8C9A93'; $t1.Margin = '0,0,0,14'; [void]$sp.Children.Add($t1)
    $b2 = New-DlgButton 'Создать Supernova Recovery (ISO или флешка)'; $b2.Margin = '0,0,0,4'; $b2.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b2)
    $t2 = New-Tb 'Свой загрузочный Supernova: окно восстановления открывается само. Файл Supernova_Recovery.iso для Ventoy или запись на флешку. Нужный Windows ADK от Microsoft ставится сам, сборка 10-20 минут.' 12 '#8C9A93'; $t2.Margin = '0,0,0,14'; [void]$sp.Children.Add($t2)
    $b3 = New-DlgButton 'Перезагрузить в среду восстановления'; $b3.Margin = '0,0,0,4'; $b3.HorizontalAlignment = 'Left'; [void]$sp.Children.Add($b3)
    $t3 = New-Tb 'Меню будет скопировано в C:\Supernova. После перезагрузки: «Поиск и устранение неисправностей» - «Дополнительные параметры» - «Командная строка», затем C:\Supernova\recovery.cmd (или D:\Supernova\recovery.cmd).' 12 '#8C9A93'; $t3.Margin = '0,0,0,8'; [void]$sp.Children.Add($t3)
    $win.Content = $sp
    $b1.Add_Click({
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Выберите флешку. Меню будет записано в папку Supernova на ней, остальные файлы не затрагиваются.'
        try { $rem = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2' -ErrorAction Stop); if ($rem.Count -gt 0) { $fb.SelectedPath = $rem[0].DeviceID + '\' } } catch {}
        if ($fb.ShowDialog() -ne 'OK') { return }
        $root = [System.IO.Path]::GetPathRoot($fb.SelectedPath)
        try {
            $d = Join-Path $root 'Supernova'
            Write-RecoveryFiles $d $true
            $win.Close()
            Show-Verdict 'ok' ('Меню восстановления записано: ' + $d) 'Как пользоваться - в файле «КАК ПОЛЬЗОВАТЬСЯ.txt» рядом.'
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $d + '"')
        } catch { Show-Msg ('Не удалось записать на флешку: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b2.Add_Click({
        try {
            $d = Join-Path $env:SUPERNOVA_ROOT 'Supernova\recovery'
            Write-RecoveryFiles $d $true
            Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c "' + (Join-Path $d 'make_usb.cmd') + '"') -Verb RunAs
            $win.Close()
        } catch { Show-Msg ('Не удалось запустить: ' + $_.Exception.Message) '' 'Warning' }
    })
    $b3.Add_Click({
        if (-not $script:IsAdmin) { Restart-AsAdmin $true; return }
        if (-not (Confirm-Msg 'Перезагрузить компьютер в среду восстановления Windows? Сохраните открытые документы.')) { return }
        try {
            Write-RecoveryFiles (Join-Path $env:SystemDrive 'Supernova') $false
            $o = & reagentc.exe /boottore 2>&1
            if ($LASTEXITCODE -ne 0) { Show-Msg ('Среда восстановления Windows выключена или повреждена (reagentc: ' + (($o | Out-String).Trim()) + '). Используйте флешку.') '' 'Warning'; return }
            & shutdown.exe /r /t 5 /c 'Supernova: перезагрузка в среду восстановления'
            $win.Close()
        } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' }
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnRecovery.Add_Click({ try { Show-RecoveryDialog } catch { Show-Msg ('Ошибка: ' + $_.Exception.Message) '' 'Warning' } })
# Автообновление при запуске: тихо, в фоне, только если задан адрес и включено.
function Start-AutoUpdate {
    $u = Get-UpdateUrl; $c = Get-Cfg
    if (-not $u -or $c['AutoUpdate'] -eq $false -or -not $script:ExePath) { return }
    $last = [string]$c['LastUpdateCheck']; if ($last -eq (Get-Date).ToString('yyyy-MM-dd')) { return }
    Set-CfgValue 'LastUpdateCheck' (Get-Date).ToString('yyyy-MM-dd')
    [void](Start-WorkJob -Title 'Проверка обновлений Supernova' -Steps @( (S-Fn 'Invoke-SelfUpdate' @($u, $script:AppVersion, $script:ExePath)) ) -ActionId 'self-update' -NoRestore $true -SkipVerdict $true -OnDone {
        param($t, $x)
        $d = @(Get-JobData 'UPDATED')
        if ($d.Count -gt 0) {
            $p = $d[0].Split('|')
            $r = (Show-SwDialog $script:Window (('Supernova обновлена до версии ' + $p[1] + '. Перезапустить программу сейчас?')) $script:AppTitle 'YesNo' 'Question')
            if ($r -eq 'Yes') { Start-Process -FilePath $script:ExePath; $script:Window.Close() }
        }
    })
}

# ------------------------------------------------------------------------------------
#  Крупный шрифт и голосовые подсказки
# ------------------------------------------------------------------------------------
$script:Voice = [bool]$script:UiCfg['Voice']
$script:Synth = $null
function Speak-Text([string]$t) {
    if (-not $script:Voice -or -not $t) { return }
    try {
        if ($null -eq $script:Synth) {
            Add-Type -AssemblyName System.Speech
            $script:Synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
            $want = @{ ru = 'ru'; kk = 'kk'; en = 'en' }[$script:Lang]
            foreach ($v in $script:Synth.GetInstalledVoices()) { if ($v.VoiceInfo.Culture.TwoLetterISOLanguageName -eq $want) { $script:Synth.SelectVoice($v.VoiceInfo.Name); break } }
        }
        $script:Synth.SpeakAsyncCancelAll(); [void]$script:Synth.SpeakAsync($t)
    } catch {}
}
if ($script:UiCfg['BigFont']) {
    try { $script:Window.Content.LayoutTransform = New-Object System.Windows.Media.ScaleTransform(1.2, 1.2); $script:Window.Width = $script:Window.Width * 1.1 } catch {}
}

# ------------------------------------------------------------------------------------
#  Отчёты в Telegram
# ------------------------------------------------------------------------------------
function Show-TelegramDialog {
    $c = Get-Cfg
    $win = New-DarkWindow 'отчёты в Telegram' 600 830
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Отчёты в Telegram' 18 '#3DDC84' $true))
    $help = New-Tb ('Supernova будет присылать вам в Telegram оценку компьютера после еженедельной проверки и итоги обслуживания сети.' + "`n`n" +
        '1. В Telegram найдите бота @BotFather, отправьте ему /newbot и придумайте имя. Он пришлёт токен (длинная строка с двоеточием).' + "`n" +
        '2. Вставьте токен ниже и напишите своему новому боту любое сообщение, например «привет».' + "`n" +
        '3. Нажмите «Найти мой chat id», затем «Отправить проверку».') 13 '#8C9A93'
    $help.Margin = '0,8,0,12'; [void]$sp.Children.Add($help)
    [void]$sp.Children.Add((New-Tb 'Токен бота:' 13))
    $tbTok = New-Object System.Windows.Controls.TextBox; $tbTok.Margin = '0,4,0,10'; $tbTok.Text = Unprotect-Secret ([string]$c['TgToken']); [void]$sp.Children.Add($tbTok)
    [void]$sp.Children.Add((New-Tb 'Chat id (кому присылать):' 13))
    $tbChat = New-Object System.Windows.Controls.TextBox; $tbChat.Margin = '0,4,0,10'; $tbChat.Text = [string]$c['TgChat']; [void]$sp.Children.Add($tbChat)
    $cbBot = New-Object System.Windows.Controls.CheckBox; $cbBot.Content = 'Принимать команды (бот): статус, «что с ПК-05», перезагрузка кабинета...'; $cbBot.IsChecked = [bool]$c['BotOn']; $cbBot.Margin = '0,4,0,8'; [void]$sp.Children.Add($cbBot)
    [void]$sp.Children.Add((New-Tb 'Кто может управлять: ID пользователей Telegram через пробел (ваш chat id из личного чата разрешён всегда). Чужой человек увидит свой ID и отказ, а вам придёт уведомление.' 12 '#8C9A93'))
    $tbAllow = New-Object System.Windows.Controls.TextBox; $tbAllow.Margin = '0,4,0,6'; $tbAllow.Text = [string]$c['BotAllow']; [void]$sp.Children.Add($tbAllow)
    $pinSt = 'не задан'; if (Test-BotPinSet) { $pinSt = 'задан, оставьте поле пустым, чтобы не менять' }
    [void]$sp.Children.Add((New-Tb ('PIN-код для опасных команд (перезагрузка, выключение, обслуживание, сообщения), 4-8 цифр: ' + $pinSt) 12 '#8C9A93'))
    $pbPin = New-Object System.Windows.Controls.PasswordBox; $pbPin.Margin = '0,4,0,6'; $pbPin.MaxLength = 8; [void]$sp.Children.Add($pbPin)
    $bst = 'Бот выключен.'; if ($script:Bot.Run) { $bst = 'Бот работает, пока открыт Supernova на этом ПК. Напишите боту «помощь».'; if ($script:Bot.Err) { $bst = 'Бот: ошибка связи с Telegram: ' + $script:Bot.Err } }
    $tbBotSt = New-Tb $bst 12 '#8C9A93'; $tbBotSt.Margin = '0,0,0,8'; [void]$sp.Children.Add($tbBotSt)
    $st = New-Tb '' 13 '#E6EFEA'; $st.Margin = '0,4,0,12'; [void]$sp.Children.Add($st)
    $wp = New-Object System.Windows.Controls.WrapPanel
    $bFind = New-DlgButton 'Найти мой chat id'; $bFind.Margin = '0,0,8,8'
    $bTest = New-DlgButton 'Отправить проверку'; $bTest.Margin = '0,0,8,8'
    $bSave = New-DlgButton 'Сохранить' 'BtnGreen'; $bSave.Margin = '0,0,8,8'
    $bOff = New-DlgButton 'Отключить'; $bOff.Margin = '0,0,8,8'
    foreach ($b in $bFind, $bTest, $bSave, $bOff) { [void]$wp.Children.Add($b) }
    [void]$sp.Children.Add($wp)
    $win.Content = $sp
    $tls = { try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch {} }
    $bFind.Add_Click({
        & $tls
        $tok = $tbTok.Text.Trim(); if (-not $tok) { $st.Text = 'Сначала вставьте токен бота.'; return }
        try {
            $r = Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/getUpdates') -TimeoutSec 15
            $msgs = @($r.result | Where-Object { $_.message } | ForEach-Object { $_.message })
            if ($msgs.Count -eq 0) { $st.Text = 'Сообщений боту пока нет. Напишите своему боту любое сообщение в Telegram и нажмите ещё раз.'; return }
            $m = $msgs[$msgs.Count - 1]
            $tbChat.Text = [string]$m.chat.id
            $st.Text = 'Найдено: ' + [string]$m.chat.first_name + ' ' + [string]$m.chat.last_name + ' (chat id ' + $m.chat.id + '). Теперь нажмите «Отправить проверку».'
        } catch { $st.Text = 'Не удалось связаться с Telegram: ' + $_.Exception.Message + ' Проверьте токен и интернет.' }
    })
    $bTest.Add_Click({
        & $tls
        try {
            [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tbTok.Text.Trim() + '/sendMessage') -Method Post -Body @{ chat_id = $tbChat.Text.Trim(); text = ('Supernova на ' + $env:COMPUTERNAME + ': проверка связи прошла успешно.') } -TimeoutSec 15)
            $st.Text = 'Сообщение отправлено. Если оно пришло, нажмите «Сохранить».'
        } catch { $st.Text = 'Не удалось отправить: ' + $_.Exception.Message }
    })
    $bSave.Add_Click({
        $pin = $pbPin.Password.Trim()
        if ($pin -and -not (Test-BotPinStrong $pin)) { $st.Text = 'PIN-код: 4-8 цифр, не одинаковые и не по порядку (не 1111, не 1234).'; return }
        if ($cbBot.IsChecked -and -not $pin -and -not (Test-BotPinSet)) { $st.Text = 'Чтобы включить бота, задайте PIN-код для опасных команд.'; return }
        if ($pin) { Set-BotPin $pin }
        $cc = Get-Cfg; $cc['TgToken'] = Protect-Secret $tbTok.Text.Trim(); $cc['TgChat'] = $tbChat.Text.Trim(); $cc['BotOn'] = [bool]$cbBot.IsChecked; $cc['BotAllow'] = ($tbAllow.Text -replace '[^\d\s\-]', ' ').Trim(); Save-Cfg $cc
        try { Start-Bot } catch {}
        $msg = 'Telegram настроен: еженедельная проверка и обслуживание сети будут присылать итоги вам в Telegram.'
        if ($cbBot.IsChecked) { $msg += ' Бот включён: напишите ему «помощь» в личном чате. Опасные команды подтверждаются PIN-кодом, журнал команд: ' + $script:BotAuditPath }
        $win.Close(); Show-Verdict 'ok' $msg ''
    })
    $bOff.Add_Click({
        $cc = Get-Cfg; $cc['TgToken'] = ''; $cc['TgChat'] = ''; $cc['BotOn'] = $false; Save-Cfg $cc; $script:Bot.Run = $false
        $win.Close(); Show-Verdict 'info' 'Отчёты в Telegram отключены.' ''
    })
    [void]$win.ShowDialog()
}

# ------------------------------------------------------------------------------------
#  Тема и язык
# ------------------------------------------------------------------------------------
function Restart-Self([string]$Then = '') {
    $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '"'
    if ($Then -match '^[a-z0-9:-]+$') { $argLine += ' -Then ' + $Then }
    if ($script:ExePath) { $argLine += ' -ExePath "' + $script:ExePath + '"' }
    if ($script:Mode -eq 'pro') { $argLine += ' -StartPro' }
    Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine
    $script:Window.Close()
}
function Show-ThemeDialog {
    $win = New-DarkWindow 'настройки' 520 600
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '20'
    [void]$sp.Children.Add((New-Tb 'Тема / Тақырып / Theme' 16 '#3DDC84' $true))
    $rDark = New-Object System.Windows.Controls.RadioButton; $rDark.Content = 'Тёмная / Қараңғы / Dark'; $rDark.GroupName = 'th'; $rDark.Margin = '0,8,0,4'; $rDark.Foreground = Br '#E6EFEA'
    $rLight = New-Object System.Windows.Controls.RadioButton; $rLight.Content = 'Светлая / Ашық / Light'; $rLight.GroupName = 'th'; $rLight.Margin = '0,4,0,14'; $rLight.Foreground = Br '#E6EFEA'
    if ($script:Theme -eq 'light') { $rLight.IsChecked = $true } else { $rDark.IsChecked = $true }
    [void]$sp.Children.Add($rDark); [void]$sp.Children.Add($rLight)
    [void]$sp.Children.Add((New-Tb 'Язык / Тіл / Language' 16 '#3DDC84' $true))
    $langs = @(@('ru', 'Русский'), @('kk', 'Қазақша'), @('en', 'English'))
    $rl = @{}
    foreach ($l in $langs) {
        $r = New-Object System.Windows.Controls.RadioButton; $r.Content = $l[1]; $r.GroupName = 'lg'; $r.Margin = '0,6,0,0'; $r.Foreground = Br '#E6EFEA'
        if ($script:Lang -eq $l[0]) { $r.IsChecked = $true }
        $rl[$l[0]] = $r; [void]$sp.Children.Add($r)
    }
    $cc0 = Get-Cfg
    $chBig = New-Object System.Windows.Controls.CheckBox; $chBig.Content = 'Крупный шрифт / Ірі қаріп / Large text'; $chBig.Margin = '0,14,0,4'; $chBig.Foreground = Br '#E6EFEA'; $chBig.IsChecked = [bool]$cc0['BigFont']; [void]$sp.Children.Add($chBig)
    $chVoice = New-Object System.Windows.Controls.CheckBox; $chVoice.Content = 'Озвучивать результаты / Нәтижелерді дауыспен айту / Read results aloud'; $chVoice.Margin = '0,4,0,4'; $chVoice.Foreground = Br '#E6EFEA'; $chVoice.IsChecked = [bool]$cc0['Voice']; [void]$sp.Children.Add($chVoice)
    $chAnim = New-Object System.Windows.Controls.CheckBox; $chAnim.Content = 'Анимация «паутина» / «Өрмек» анимациясы / Web animation'; $chAnim.Margin = '0,4,0,4'; $chAnim.Foreground = Br '#E6EFEA'; $chAnim.IsChecked = ($cc0['Anim'] -ne $false); $chAnim.ToolTip = 'Выключите на слабом компьютере: журнал будет обычным текстом.'; [void]$sp.Children.Add($chAnim)
    $trayOn = $false; try { $trayOn = [bool](Get-ItemProperty -Path $script:RunKey -Name 'Supernova tray' -ErrorAction Stop).'Supernova tray' } catch {}
    $chWarn = New-Object System.Windows.Controls.CheckBox; $chWarn.Content = (T 'Предупреждать заранее: диск портится, кончается место, перегрев (значок у часов)'); $chWarn.Margin = '0,4,0,4'; $chWarn.Foreground = Br '#E6EFEA'; $chWarn.IsChecked = $trayOn; [void]$sp.Children.Add($chWarn)
    $chTg = New-Object System.Windows.Controls.CheckBox; $chTg.Content = (T 'Дублировать такие предупреждения в Telegram (если он настроен)'); $chTg.Margin = '22,0,0,4'; $chTg.Foreground = Br '#E6EFEA'; $chTg.IsChecked = ($cc0['TrayTg'] -ne $false); [void]$sp.Children.Add($chTg)
    $note = New-Tb 'Переводятся меню, плитки, кнопки, заголовки и список действий. Подробный журнал команд остаётся как есть.' 12 '#8C9A93'; $note.Margin = '0,12,0,12'; [void]$sp.Children.Add($note)
    $bOk = New-DlgButton 'Применить (программа перезапустится)' 'BtnGreen'; $bOk.Margin = '0'; $bOk.HorizontalAlignment = 'Left'
    [void]$sp.Children.Add($bOk)
    $hx = New-Tb (T 'Дополнительно') 16 '#3DDC84' $true; $hx.Margin = '0,20,0,8'; [void]$sp.Children.Add($hx)
    $wpx = New-Object System.Windows.Controls.WrapPanel
    $bSt = New-DlgButton (T 'Стресс-тест'); $bSt.Margin = '0,0,8,8'; $bSg = New-DlgButton (T 'Подпись программы'); $bSg.Margin = '0,0,8,8'
    [void]$wpx.Children.Add($bSt); [void]$wpx.Children.Add($bSg); [void]$sp.Children.Add($wpx)
    $bSt.Add_Click({ $win.Close(); try { Show-StressTest } catch { Show-Msg ('Не удалось открыть стресс-тест: ' + $_.Exception.Message) '' 'Warning' } })
    $bSg.Add_Click({ $win.Close(); Open-SignTool })
    $win.Content = $sp
    $bOk.Add_Click({
        $cc = Get-Cfg
        if ($rLight.IsChecked) { $cc['Theme'] = 'light' } else { $cc['Theme'] = 'dark' }
        foreach ($k in $rl.Keys) { if ($rl[$k].IsChecked) { $cc['Lang'] = $k } }
        $cc['BigFont'] = [bool]$chBig.IsChecked; $cc['Voice'] = [bool]$chVoice.IsChecked; $cc['Anim'] = [bool]$chAnim.IsChecked; $cc['TrayTg'] = [bool]$chTg.IsChecked
        Save-Cfg $cc
        if ([bool]$chWarn.IsChecked -ne $trayOn) { try { Switch-Tray } catch {} }
        $win.Close()
        if ($script:Job -and -not $script:Job.Done) { Show-Msg 'Настройки сохранены. Они применятся после завершения текущей задачи и перезапуска программы.' ''; return }
        Restart-Self
    })
    [void]$win.ShowDialog()
}
$script:UI.BtnTelegram.Add_Click({ try { Show-TelegramDialog } catch { Show-Msg ('Не удалось открыть настройки Telegram: ' + $_.Exception.Message) '' 'Warning' } })
foreach ($p in @(@('BtnLangRu', 'ru'), @('BtnLangKk', 'kk'), @('BtnLangEn', 'en'))) {
    $b = $script:UI[$p[0]]
    $b.Tag = $p[1]
    if ($p[1] -eq $script:Lang) { $b.Foreground = Br '#3DDC84'; $b.BorderBrush = Br '#3DDC84'; $b.FontWeight = 'Bold' }
    $b.Add_Click({ param($s, $e) Set-AppLang ([string]$s.Tag) })
}
$script:UI.BtnSettingsSide.Add_Click({ try { Show-SettingsWindow 'general' } catch { Show-Msg ('Не удалось открыть настройки: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnTheme.Add_Click({ try { Show-SettingsWindow 'general' } catch { Show-Msg ('Не удалось открыть настройки: ' + $_.Exception.Message) '' 'Warning' } })
$script:UI.BtnSimpleUndo.Add_Click({ Invoke-FixAction 'undo-today' })
$script:UI.BtnProUndo.Add_Click({ Invoke-FixAction 'undo-today' })

$script:UI.BtnRegEdit.Add_Click({ try { Show-RegEditor } catch { Show-Msg ('Не удалось открыть редактор реестра: ' + $_.Exception.Message) '' 'Warning' } })
Mark-Boot '67'
