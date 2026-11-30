<#
.SYNOPSIS
    Проверяет, что поломка из Break-Things.ps1 вылечена. Печатает PASS/FAIL по каждому условию.
    Код возврата: число непройденных проверок.
.EXAMPLE
    .\lab\Verify-Scenario.ps1 -Scenario DnsBad
#>
param([Parameter(Mandatory)][ValidateSet('ProxyOn', 'DnsBad', 'WuDisabled', 'SpoolerOff', 'TaskMgrOff', 'HugeTemp', 'TimeSkew')][string]$Scenario)
$fails = 0
function Result([string]$name, [bool]$ok) {
    if ($ok) { Write-Host ('PASS  ' + $name) -ForegroundColor Green } else { Write-Host ('FAIL  ' + $name) -ForegroundColor Red; $script:fails++ }
}
switch ($Scenario) {
    'ProxyOn' {
        $p = (& netsh.exe winhttp show proxy | Out-String)
        Result 'WinHTTP: прямой доступ' ($p -match 'Direct access|Прямой доступ')
        $k = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        Result 'Прокси пользователя выключен' ($k.ProxyEnable -eq 0)
    }
    'DnsBad' {
        $ok = $false
        try { $ok = ([System.Net.Dns]::GetHostAddresses('www.microsoft.com').Count -gt 0) } catch {}
        Result 'DNS разрешает имена' $ok
    }
    'WuDisabled' { Result 'wuauserv не отключена' ((Get-Service wuauserv).StartType -ne 'Disabled') }
    'SpoolerOff' {
        $s = Get-Service Spooler
        Result 'Spooler: тип запуска не Disabled' ($s.StartType -ne 'Disabled')
        Result 'Spooler запущена' ($s.Status -eq 'Running')
    }
    'TaskMgrOff' {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System' -Name DisableTaskMgr -ErrorAction SilentlyContinue).DisableTaskMgr
        Result 'DisableTaskMgr отсутствует или равен 0' (($null -eq $v) -or ($v -eq 0))
    }
    'HugeTemp' { Result 'Файлы WinHelperLab_*.bin удалены' (@(Get-ChildItem -Path $env:TEMP -Filter 'WinHelperLab_*.bin' -ErrorAction SilentlyContinue).Count -eq 0) }
    'TimeSkew' {
        $ok = $false
        try {
            $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -Method Head -UseBasicParsing -TimeoutSec 15
            $remote = [DateTimeOffset]::Parse([string]($r.Headers['Date'] | Select-Object -First 1))
            $diff = [math]::Abs(($remote.UtcDateTime - (Get-Date).ToUniversalTime()).TotalSeconds)
            Write-Host ('Расхождение с сервером: ' + [math]::Round($diff) + ' сек')
            $ok = ($diff -lt 180)
        } catch { Write-Host ('Не удалось сверить время: ' + $_.Exception.Message) }
        Result 'Время совпадает с сервером (разница < 3 минут)' $ok
    }
}
exit $fails
