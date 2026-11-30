#Requires -RunAsAdministrator
<#
.SYNOPSIS
    ТОЛЬКО ДЛЯ ТЕСТОВЫХ ВИРТУАЛЬНЫХ МАШИН. Создаёт типовые поломки, чтобы проверить, что действия
    «Помощника Windows» их действительно лечат. Каждую поломку можно откатить ключом -Undo.
.PARAMETER Scenario
    ProxyOn     - включён неработающий прокси (WinHTTP и пользователя)
    DnsBad      - DNS указывает на недоступный адрес
    WuDisabled  - служба Центра обновления отключена
    SpoolerOff  - служба печати остановлена и отключена
    TaskMgrOff  - Диспетчер задач заблокирован политикой пользователя
    HugeTemp    - во временной папке лежит ~320 МБ файлов
    TimeSkew    - системное время сдвинуто на 45 дней назад
.EXAMPLE
    .\lab\Break-Things.ps1 -Scenario DnsBad -IKnowThisIsATestVM
    .\lab\Break-Things.ps1 -Scenario DnsBad -Undo -IKnowThisIsATestVM
#>
param(
    [Parameter(Mandatory)][ValidateSet('ProxyOn', 'DnsBad', 'WuDisabled', 'SpoolerOff', 'TaskMgrOff', 'HugeTemp', 'TimeSkew')][string]$Scenario,
    [switch]$Undo,
    [switch]$IKnowThisIsATestVM
)
if (-not $IKnowThisIsATestVM) { throw 'Скрипт ломает настройки Windows. Запускайте ТОЛЬКО в тестовой виртуальной машине и добавьте -IKnowThisIsATestVM.' }
$ErrorActionPreference = 'Stop'
$inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'

switch ($Scenario) {
    'ProxyOn' {
        if (-not $Undo) {
            & netsh.exe winhttp set proxy 127.0.0.1:9 | Out-Null
            Set-ItemProperty -Path $inet -Name ProxyEnable -Value 1
            Set-ItemProperty -Path $inet -Name ProxyServer -Value '127.0.0.1:9'
            'Включён неработающий прокси 127.0.0.1:9. Лечат: «Сбросить сеть» (WinHTTP) и «Отключить прокси пользователя».'
        } else {
            & netsh.exe winhttp reset proxy | Out-Null
            Set-ItemProperty -Path $inet -Name ProxyEnable -Value 0
            'Прокси отключён.'
        }
    }
    'DnsBad' {
        foreach ($a in @(Get-NetAdapter | Where-Object { $_.Status -eq 'Up' })) {
            if (-not $Undo) { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses '192.0.2.1' }
            else { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses }
        }
        if (-not $Undo) { 'DNS указывает на недоступный 192.0.2.1. Лечат: «Задать публичные DNS» или «Вернуть автоматический DNS».' } else { 'DNS возвращён.' }
    }
    'WuDisabled' {
        if (-not $Undo) { & sc.exe config wuauserv start= disabled | Out-Null; 'Служба wuauserv отключена. Лечит: «Включить отключённые важные службы».' }
        else { & sc.exe config wuauserv start= demand | Out-Null; 'wuauserv: тип запуска «вручную».' }
    }
    'SpoolerOff' {
        if (-not $Undo) { Stop-Service -Name Spooler -Force; Set-Service -Name Spooler -StartupType Disabled; 'Служба печати остановлена и отключена. Лечит: «Включить отключённые важные службы».' }
        else { Set-Service -Name Spooler -StartupType Automatic; Start-Service -Name Spooler; 'Служба печати включена.' }
    }
    'TaskMgrOff' {
        $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
        if (-not $Undo) {
            if (-not (Test-Path $k)) { [void](New-Item -Path $k -Force) }
            Set-ItemProperty -Path $k -Name DisableTaskMgr -Value 1
            'Диспетчер задач заблокирован. Лечит: «Разблокировать regedit, Диспетчер задач и командную строку».'
        } else { Remove-ItemProperty -Path $k -Name DisableTaskMgr -ErrorAction SilentlyContinue; 'Блокировка снята.' }
    }
    'HugeTemp' {
        if (-not $Undo) {
            1..5 | ForEach-Object { & fsutil.exe file createnew (Join-Path $env:TEMP ('WinHelperLab_' + $_ + '.bin')) 67108864 | Out-Null }
            'Создано 5 файлов по 64 МБ в ' + $env:TEMP + '. Лечит: «Очистить временные файлы».'
        } else { Remove-Item -Path (Join-Path $env:TEMP 'WinHelperLab_*.bin') -Force -ErrorAction SilentlyContinue; 'Файлы удалены.' }
    }
    'TimeSkew' {
        if (-not $Undo) {
            Stop-Service -Name w32time -Force -ErrorAction SilentlyContinue
            Set-Date -Date (Get-Date).AddDays(-45) | Out-Null
            'Время сдвинуто на 45 дней назад. Лечит: «Синхронизировать время».'
        } else {
            Start-Service -Name w32time -ErrorAction SilentlyContinue
            & w32tm.exe /resync /force | Out-Null
            'Время синхронизировано.'
        }
    }
}
