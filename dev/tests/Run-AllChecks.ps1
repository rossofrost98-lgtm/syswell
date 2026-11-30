<#
.SYNOPSIS
    Один запуск «всё сразу»: снимает настоящие образцы вывода, запускает анализатор и тесты,
    пишет весь вывод в run_log.txt (имя пользователя, имя ПК, IP и MAC в файле заменяются).
    Эти проверки только ЧИТАЮТ данные системы. Исключение: при первом запуске ставятся модули Pester и
    PSScriptAnalyzer (только для вашего пользователя, из PowerShell Gallery).
.PARAMETER Long
    Добавить долгие проверки (SFC /verifyonly, CHKDSK /scan, DISM /ScanHealth): +20-30 минут.
#>
param(
    [switch]$Long,
    [string]$Log = (Join-Path (Split-Path -Parent $PSScriptRoot) 'run_log.txt')
)
$root = Split-Path -Parent $PSScriptRoot
Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
. (Join-Path $root 'src\10_core.ps1')    # даёт Protect-Text
Start-Transcript -Path $Log -Force | Out-Null
try {
    Write-Host '=== 1/2. Снимаю настоящие образцы вывода ==='
    try {
        if ($Long) { & (Join-Path $PSScriptRoot 'Capture-Fixtures.ps1') -IncludeLong } else { & (Join-Path $PSScriptRoot 'Capture-Fixtures.ps1') }
    } catch {
        Write-Host ('ОШИБКА на шаге 1 (это не страшно, продолжаю): ' + $_.Exception.Message)
    }
    Write-Host ''
    Write-Host '=== 2/2. Анализатор кода и тесты ==='
    try {
        & (Join-Path $PSScriptRoot 'Run-Tests.ps1')
        Write-Host ('Код завершения Run-Tests: ' + $LASTEXITCODE + ' (0 = всё хорошо)')
    } catch {
        Write-Host ('ОШИБКА на шаге 2: ' + $_.Exception.Message)
        Write-Host 'Пришлите этот текст - по нему будет видно, что чинить.'
    }
} finally {
    Stop-Transcript | Out-Null
    try {
        $t = [System.IO.File]::ReadAllText($Log)
        [System.IO.File]::WriteAllText($Log, (Protect-Text $t), (New-Object System.Text.UTF8Encoding $true))
    } catch {}
}
Write-Host ''
Write-Host ('ГОТОВО. Пришлите мне файл: ' + $Log)
