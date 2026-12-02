# ------------------------------------------------------------------------------------
#  Запуск
# ------------------------------------------------------------------------------------
$cats = @($script:AppDb | ForEach-Object { [string]$_.k } | Select-Object -Unique)
[void]$script:UI.CmbCat.Items.Add('Все категории')
foreach ($c in $cats) { [void]$script:UI.CmbCat.Items.Add($c) }
$script:UI.CmbCat.SelectedIndex = 0

$grpsE = @($script:ErrorDb | ForEach-Object { [string]$_.g } | Select-Object -Unique)
[void]$script:UI.CmbErrGroup.Items.Add('Все группы')
foreach ($g in $grpsE) { [void]$script:UI.CmbErrGroup.Items.Add($g) }
$script:UI.CmbErrGroup.SelectedIndex = 0

$grpsR = @($script:WinRDb | ForEach-Object { [string]$_.g } | Select-Object -Unique)
[void]$script:UI.CmbRGroup.Items.Add('Все разделы')
foreach ($g in $grpsR) { [void]$script:UI.CmbRGroup.Items.Add($g) }
$script:UI.CmbRGroup.SelectedIndex = 0

Update-CatCount
$script:Window.Title = 'Supernova Engine ' + $script:AppVersion + '  ·  Advanced System Optimization & Repair'
try { Add-GlassCaption $script:Window $script:UI.RootGrid $false } catch {}
$script:UI.TbAppVersionFooter.Text = 'Supernova ' + $script:AppVersion + $(if ($script:Portable) { ' Portable' } else { '' }) + '  ' + [char]0x2022 + '  Windows 10/11'
# Сначала показываем окно, а сведения о системе и список исправлений Pro
# заполняем сразу после первой отрисовки: так окно появляется заметно быстрее.
$script:StartupDone = $false
$script:HomeReady = $false; $script:FixReady = $false
$script:Window.Add_ContentRendered({
    if ($script:StartupDone) { return }
    $script:StartupDone = $true
    $shownMs = -1
    try { $shownMs = [int]((Get-Date) - (Get-Process -Id $PID).StartTime).TotalMilliseconds } catch {}
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # Ускорение запуска: в простом режиме сведения о системе и список исправлений Pro не нужны сразу,
    # они готовятся при первом открытии раздела (или в свободное время после показа окна).
    if ($script:Mode -eq 'pro' -and -not $script:HomeReady) { $script:HomeReady = $true; try { Update-HomeInfo } catch { Append-Log ('Сведения о системе: ' + $_.Exception.Message) } }
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { if (-not $script:FixReady) { $script:FixReady = $true; try { Build-FixList } catch { Append-Log ('Список исправлений: ' + $_.Exception.Message) } } })
    # Поток для первой задачи открываем заранее, когда окно свободно: кнопки запускают задачу без задержки.
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { Open-SpareRunspace })
    if (-not $Shot) { try { Start-AutoUpdate } catch {} }
    Append-Log ('Окно открылось через ' + $shownMs + ' мс после запуска, подготовка вкладок ' + $sw.ElapsedMilliseconds + ' мс.')
    Mark-Boot 'shown'
    $exeMs = -1; try { $t0 = [long]$env:SUPERNOVA_T0; if ($t0 -gt 0) { $exeMs = [int](([DateTime]::UtcNow.Ticks - $t0) / 10000) } } catch {}
    Write-SpeedLog ('запуск: от Supernova.exe ' + $exeMs + ' мс; окно ' + $shownMs + ' мс; до скрипта ' + $script:BootPre + ' мс; этапы: ' + ($script:BootMarks -join ', ') + '; вкладки ' + $sw.ElapsedMilliseconds + ' мс; режим ' + $script:Mode)
    # Сигнал запускателю: окно этой версии открылось (иначе после обновления он вернёт прошлую).
    try { [System.IO.File]::WriteAllText((Join-Path $env:SUPERNOVA_ROOT 'Supernova\started.ok'), $script:AppVersion) } catch {}
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] {
        if ($Shot) { return }
        try { Show-WhatsNew } catch {}
        # Обучение: один раз при первом запуске (не при самопроверке и не при запуске по расписанию).
        try { if (-not $SelfTest -and -not $NetAuto -and -not (Get-Cfg)['TourDone3']) { Start-Tour } } catch { Append-Log ('Обучение: ' + $_.Exception.Message) }
    })
})

# Окно «Что нового» один раз после обновления (при первой установке не показывается).
function Show-WhatsNew {
    # Была неудачная новая версия и Supernova вернула эту: сказать об этом один раз.
    $rbf = Join-Path $env:SUPERNOVA_ROOT 'Supernova\update_rollback.txt'
    if (Test-Path -LiteralPath $rbf) {
        $rb = @([System.IO.File]::ReadAllText($rbf) -split "`n"); Remove-Item -LiteralPath $rbf -Force -ErrorAction SilentlyContinue
        Append-Log ('Обновление до ' + $rb[0].Trim() + ' не запустилось, Supernova вернула версию ' + $script:AppVersion + '.')
        [void](Show-SwDialog $script:Window ((T 'Новая версия Supernova') + ' ' + $rb[0].Trim() + ' ' + (T 'не запустилась, поэтому возвращена прошлая версия') + ' ' + $script:AppVersion + '.' + "`r`n`r`n" + (T 'Эту версию Supernova больше предлагать не будет, дождитесь следующей.')) (T 'Обновление отменено') 'OK' 'Warning')
    }
    $c = Get-Cfg
    $last = [string]$c['LastVersion']
    if ($last -eq $script:AppVersion) { return }
    Set-CfgValue 'LastVersion' $script:AppVersion
    if (-not $last -or -not $script:WhatsNew) { return }
    $txt = Get-WhatsNewText $last; if (-not $txt) { return }
    [void](Show-SwDialog $script:Window ((T 'Supernova обновлена') + ': ' + $last + ' ' + [char]0x2192 + ' ' + $script:AppVersion + "`r`n`r`n" + $txt) (T 'Что нового') 'OK' 'Information')
}

$script:Window.Add_Closing({
    param($s, $e)
    $j = $script:Job
    if ($null -ne $j -and -not $j.Done) {
        $r = (Show-SwDialog $script:Window 'Сейчас выполняется задача. Закрыть программу?' $script:AppTitle 'YesNo' 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true } else { $j.Cancel.Stop = $true; Stop-JobTools; try { [void]$j.PS.BeginStop($null, $null) } catch {} }
    }
})
$script:Window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    try { Append-Log ('Внутренняя ошибка интерфейса: ' + $e.Exception.ToString()) } catch {}
    $e.Handled = $true
})

$adminText = 'без прав администратора'; if ($script:IsAdmin) { $adminText = 'с правами администратора' }
Append-Log ($script:AppTitle + ' ' + $script:AppVersion + ' запущен ' + $adminText + '. Windows сборка ' + $script:OsBuild + '. Журнал: ' + $script:LogFile)

# Самопроверка перенесена в 69z_ui_zstart.ps1: она должна идти после загрузки всех частей интерфейса.
