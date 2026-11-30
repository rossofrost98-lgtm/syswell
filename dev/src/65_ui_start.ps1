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
$script:Window.Title = $script:AppTitle + ' ' + $script:AppVersion
$script:UI.TbAppVersionFooter.Text = (T 'Версия') + ' ' + $script:AppVersion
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
    try { Start-AutoUpdate } catch {}
    Append-Log ('Окно открылось через ' + $shownMs + ' мс после запуска, подготовка вкладок ' + $sw.ElapsedMilliseconds + ' мс.')
})

$script:Window.Add_Closing({
    param($s, $e)
    $j = $script:Job
    if ($null -ne $j -and -not $j.Done) {
        $r = (Show-SwDialog $script:Window 'Сейчас выполняется задача. Закрыть программу?' $script:AppTitle 'YesNo' 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true } else { try { $j.PS.Stop() } catch {} }
    }
})
$script:Window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    try { Append-Log ('Внутренняя ошибка интерфейса: ' + $e.Exception.ToString()) } catch {}
    $e.Handled = $true
})

$adminText = 'без прав администратора'; if ($script:IsAdmin) { $adminText = 'с правами администратора' }
Append-Log ($script:AppTitle + ' ' + $script:AppVersion + ' запущен ' + $adminText + '. Windows сборка ' + $script:OsBuild + '. Журнал: ' + $script:LogFile)

if ($SelfTest) {
    Build-FixList
    Update-HomeInfo
    $problems = @(Test-AppIntegrity -Actions $script:Actions -WorkerCode $script:WorkerCode -ErrorDb $script:ErrorDb -WinRDb $script:WinRDb -AppDb $script:AppDb -Wizards $script:Wizards)
    Write-Host ('Syswell ' + $script:AppVersion + ' SelfTest')
    Write-Host ('Actions: ' + $script:Actions.Count + ', wizards: ' + $script:Wizards.Count + ', error-db rows: ' + $script:ErrorDb.Count + ', WinR commands: ' + $script:WinRDb.Count + ', catalog apps: ' + $script:AppDb.Count)
    Write-Host ('Admin: ' + $script:IsAdmin + '; winget: ' + [bool](Get-Command winget -ErrorAction SilentlyContinue) + '; Windows build: ' + $script:OsBuild)
    foreach ($pr in $problems) { Write-Host ('PROBLEM: ' + $pr) }
    if ($problems.Count -eq 0) { Write-Host 'SelfTest OK'; exit 0 }
    Write-Host ('SelfTest FAILED: ' + $problems.Count + ' problem(s)')
    exit 1
}
