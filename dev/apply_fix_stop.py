# Supernova 2.2.1: кнопка «Остановить» не блокирует окно и прерывает утилиты;
# после перезапуска с правами администратора запрошенное действие продолжается само.
# Запуск: python3 apply_fix_stop.py <папка src>. Повторный запуск ничего не ломает.
import sys, os
src = sys.argv[1]
def rd(n):
    with open(os.path.join(src, n), encoding='utf-8-sig') as f: return f.read()
def wr(n, t):
    with open(os.path.join(src, n), 'w', encoding='utf-8-sig', newline='') as f: f.write(t)
def rep(n, old, new, key=None):
    t = rd(n)
    if (key or new) in t: return
    if t.count(old) != 1: raise SystemExit('не найдено в %s: %r' % (n, old[:80]))
    wr(n, t.replace(old, new))

NL = '\r\n' if '\r\n' in rd('62_ui_core.ps1') else '\n'
def L(*lines): return NL.join(lines)

# 00_header: параметр -Then (что сделать после перезапуска).
rep('00_header.ps1', '[switch]$Uninstall)', '[switch]$Uninstall, [string]$Then = \'\')')
rep('00_header.ps1', "    if ($Uninstall) { $argLine += ' -Uninstall' }",
    L("    if ($Uninstall) { $argLine += ' -Uninstall' }", "    if ($Then -match '^[a-z0-9:-]+$') { $argLine += ' -Then ' + $Then }"))

# 62_ui_core: Restart-AsAdmin передаёт -Then.
rep('62_ui_core.ps1', 'function Restart-AsAdmin([bool]$Pro = $false) {', 'function Restart-AsAdmin([bool]$Pro = $false, [string]$Then = \'\') {')
rep('62_ui_core.ps1', "        if ($Pro -or $script:Mode -eq 'pro') { $argLine += ' -StartPro' }",
    L("        if ($Pro -or $script:Mode -eq 'pro') { $argLine += ' -StartPro' }",
      "        # После перезапуска продолжаем то, что пользователь нажал (иначе кажется, что программа зависла).",
      "        if ($Then -match '^[a-z0-9:-]+$') { $argLine += ' -Then ' + $Then }"))
rep('62_ui_core.ps1', L("        Restart-AsAdmin", "        return $false"),
    L("        $then = ''; if ($ActionId -match '^[a-z0-9-]+$') { $then = 'act:' + $ActionId }", "        Restart-AsAdmin $false $then", "        return $false"))

# 62_ui_core: остановка без зависания окна.
STOPFN = L(
"# Остановка задачи. Раньше окно ждало, пока закончится DISM/SFC/CHKDSK (до часа), и казалось зависшим.",
"# Теперь утилиты, запущенные задачей, закрываются сразу, а поток задачи останавливается в фоне.",
"$script:JobTools = @('dism.exe', 'dismhost.exe', 'sfc.exe', 'chkdsk.exe', 'cleanmgr.exe', 'mpcmdrun.exe', 'w32tm.exe', 'winget.exe', 'defrag.exe', 'compact.exe', 'netsh.exe', 'ipconfig.exe', 'cmd.exe', 'pnputil.exe', 'wsreset.exe', 'reg.exe', 'sc.exe', 'net.exe', 'net1.exe', 'bcdedit.exe', 'wevtutil.exe', 'robocopy.exe', 'vssadmin.exe', 'manage-bde.exe', 'powercfg.exe', 'wmic.exe', 'fsutil.exe', 'icacls.exe', 'takeown.exe', 'ping.exe', 'tracert.exe', 'nslookup.exe', 'curl.exe', 'mdsched.exe', 'cleanmgr.exe', 'certutil.exe')",
"function Stop-JobTools {",
"    try {",
"        foreach ($p in @(Get-CimInstance Win32_Process -Filter ('ParentProcessId=' + $PID) -Property ProcessId, Name -ErrorAction Stop)) {",
"            if ($script:JobTools -contains ([string]$p.Name).ToLowerInvariant()) {",
"                try { Start-Process -FilePath 'taskkill.exe' -ArgumentList ('/PID ' + $p.ProcessId + ' /T /F') -WindowStyle Hidden } catch {}",
"            }",
"        }",
"    } catch {}",
"}",
"function Request-JobStop {",
"    $j = $script:Job",
"    if ($null -eq $j -or $j.Done -or $j.StopAt) { return }",
"    $j.Cancel.Stop = $true",
"    $j.StopAt = Get-Date",
"    $script:UI.BtnStop.IsEnabled = $false",
"    Set-Status 'Останавливаю задачу...'",
"    Append-Log 'Остановка: закрываю запущенные утилиты...'",
"    Stop-JobTools",
"    try { [void]$j.PS.BeginStop($null, $null) } catch {}",
"}",
"# Задача не остановилась за 15 секунд: отпускаем её, окно снова свободно. Поток закроется сам.",
"function Abandon-Job {",
"    $j = $script:Job; $ui = $script:UI",
"    $line = $null; $n = 0",
"    while ($n -lt 2000 -and $j.Queue.TryDequeue([ref]$line)) { $n++; try { Process-Line $line } catch {} }",
"    $j.Done = $true",
"    $script:Timer.Stop()",
"    $ui.Prog.IsIndeterminate = $false; $ui.Prog.Visibility = 'Hidden'; $ui.Prog.Value = 0",
"    $ui.TbProg.Visibility = 'Collapsed'",
"    Finish-WebAnim $j.Title",
"    $ui.BtnStop.IsEnabled = $false",
"    $script:RecheckAfterJob = $false",
"    Set-Status 'Задача остановлена.'",
"    Show-Verdict 'info' 'Задача остановлена. То, что успело выполниться, сохранено. Можно запускать другие задачи.' ''",
"    Append-Log ('=== Остановлено: ' + $j.Title + ' ===')",
"}",
"function Tick-Job {")
rep('62_ui_core.ps1', "function Tick-Job {", STOPFN, key='function Request-JobStop')
rep('62_ui_core.ps1', "        if ($j.Handle.IsCompleted -and $j.Queue.IsEmpty) { Complete-Job }",
    L("        if ($j.StopAt -and -not $j.Handle.IsCompleted -and ((Get-Date) - $j.StopAt).TotalSeconds -gt 15) { Abandon-Job; return }",
      "        if ($j.Handle.IsCompleted -and $j.Queue.IsEmpty) { Complete-Job }"))
# Остановленная задача не показывает «Обслуживание завершено».
rep('62_ui_core.ps1', L("    $text = $j.Text.ToString()", "    $v = $j.Verdict"),
    L("    $text = $j.Text.ToString()",
      "    if ($j.StopAt) {",
      "        $script:RecheckAfterJob = $false",
      "        Show-Verdict 'info' 'Задача остановлена. То, что успело выполниться, сохранено. Можно запускать другие задачи.' ''",
      "        Append-Log ('=== Остановлено: ' + $j.Title + ' ===')",
      "        return",
      "    }",
      "    $v = $j.Verdict"))
# Таймер и «Остановить» включаются сразу после запуска потока, до остальной подготовки окна.
rep('62_ui_core.ps1', "    $script:Job.Est = (Get-JobEstSec $ActionId @($Steps).Count)",
    L("    $script:Job.Est = 60; try { $script:Job.Est = (Get-JobEstSec $ActionId @($Steps).Count) } catch {}",
      "    $script:Timer.Start(); $ui.BtnStop.IsEnabled = $true"), key='$script:Timer.Start(); $ui.BtnStop.IsEnabled = $true')

# 63_ui_tabs: кнопка «Остановить».
rep('63_ui_tabs.ps1', L(
"    if (-not (Confirm-Msg 'Остановить задачу? Системные утилиты (SFC, DISM, CHKDSK) лучше не прерывать: если процесс уже запущен, он может продолжить работу в фоне.')) { return }",
"    $j.Cancel.Stop = $true",
"    try { $j.PS.Stop() } catch {}",
"    Append-Log 'Остановка запрошена...'"), L(
"    if (-not (Confirm-Msg 'Остановить задачу? Запущенные проверки (DISM, SFC, CHKDSK) будут прерваны. Это безопасно: их можно запустить ещё раз позже.')) { return }",
"    Request-JobStop"))

# 65_ui_start: закрытие окна во время задачи тоже не ждёт утилиты.
rep('65_ui_start.ps1', "if ($r -ne 'Yes') { $e.Cancel = $true } else { try { $j.PS.Stop() } catch {} }",
    "if ($r -ne 'Yes') { $e.Cancel = $true } else { $j.Cancel.Stop = $true; Stop-JobTools; try { [void]$j.PS.BeginStop($null, $null) } catch {} }")

# 64_ui_tools: обслуживание запоминает себя при перезапуске и сразу пишет в журнал.
rep('64_ui_tools.ps1', L("    if (-not $script:IsAdmin) {", "        Restart-AsAdmin", "        return", "    }", "    Append-Log ($title + ': ' + $what)"),
    L("    if (-not $script:IsAdmin) {",
      "        $then = 'care'; if ($Full) { $then = 'care-full' }",
      "        Restart-AsAdmin $false $then",
      "        return",
      "    }",
      "    Append-Log ($title + ': ' + $what)",
      "    Set-Status ('Запускаю: ' + $title + '...')"))

# 69z_ui_zstart: продолжение действия после перезапуска.
rep('69z_ui_zstart.ps1', L("Mark-Boot 'ui'", "[void]$script:Window.ShowDialog()"), L(
"# Перезапуск с правами администратора: продолжаем то, что пользователь нажал до перезапуска.",
"if ($Then -and $script:IsAdmin -and -not $SelfTest -and -not $NetAuto) {",
"    $script:ThenAct = $Then",
"    $script:Window.Add_ContentRendered({",
"        if (-not $script:ThenAct) { return }",
"        [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action] {",
"            $t = $script:ThenAct; $script:ThenAct = $null",
"            if (-not $t) { return }",
"            try {",
"                Append-Log 'Права администратора получены, продолжаю начатое действие.'",
"                if ($t -eq 'care-full') { Start-Care $true }",
"                elseif ($t -eq 'care') { Start-Care $false }",
"                elseif ($t -match '^act:([a-z0-9-]+)$') { Invoke-FixAction $Matches[1] }",
"            } catch { Append-Log ('Не удалось продолжить действие: ' + $_.Exception.Message) }",
"        })",
"    })",
"}",
"Mark-Boot 'ui'",
"[void]$script:Window.ShowDialog()"), key='$script:ThenAct = $Then')
print('ok')
