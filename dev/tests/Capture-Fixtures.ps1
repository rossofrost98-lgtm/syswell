<#
.SYNOPSIS
    Снимает НАСТОЯЩИЙ вывод системных утилит и winget на этой машине. Сохраняет в tests\fixtures\real\<язык>_<сборка>\.
    Эти образцы потом использует Real.Tests.ps1. Команды только читают, ничего не меняют.
.EXAMPLE
    .\tests\Capture-Fixtures.ps1                 # быстрые команды
    .\tests\Capture-Fixtures.ps1 -IncludeLong    # ещё SFC /verifyonly, CHKDSK /scan, DISM /ScanHealth (минуты, нужен админ)
.NOTES
    Запускайте на ЗДОРОВОЙ системе: тесты ожидают для таких образцов вердикт «ok».
    Сетевые образцы обезличиваются (IP, MAC, имена); winget-таблицы не обезличиваются (чтобы не сдвигать колонки).
#>
param(
    [string]$OutRoot = (Join-Path $PSScriptRoot 'fixtures\real'),
    [switch]$IncludeLong
)
$ErrorActionPreference = 'Continue'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\10_core.ps1')   # даёт Protect-Text
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$dir = Join-Path $OutRoot ((Get-UICulture).Name + '_' + [Environment]::OSVersion.Version.Build)
[void](New-Item -ItemType Directory -Force -Path $dir)
$oem = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)

function Save-Capture {
    param([string]$Name, [scriptblock]$Command, [switch]$Utf8, [switch]$Redact, [switch]$NeedAdmin)
    if ($NeedAdmin -and -not $isAdmin) { Write-Host ('пропуск (нужен администратор): ' + $Name); return }
    Write-Host ('снимаю: ' + $Name)
    $text = ''
    try {
        try { if ($Utf8) { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } else { [Console]::OutputEncoding = $oem } } catch {}
        $lines = @(& $Command 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { [string]$_ } })
        $raw = ($lines -join "`n") -replace "`0", ''
        # так же, как в приложении: делим по CR/LF и отбрасываем «вращающийся индикатор»
        $parts = @($raw -split '[\r\n]+' | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt 0 -and $_ -notmatch '^[\\|/\-]$' -and $_ -notmatch '^[\s█▒░▓]+$' })
        $text = $parts -join "`r`n"
    } catch { $text = 'CAPTURE ERROR: ' + $_.Exception.Message }
    if ($Redact) { $text = Protect-Text $text }
    [System.IO.File]::WriteAllText((Join-Path $dir ($Name + '.txt')), $text, (New-Object System.Text.UTF8Encoding $true))
}

# --- сведения о машине ---
$info = New-Object System.Collections.ArrayList
$os = Get-CimInstance Win32_OperatingSystem
[void]$info.Add('OS: ' + $os.Caption + ' ' + $os.Version + ' build ' + $os.BuildNumber + ' ' + $os.OSArchitecture)
[void]$info.Add('Culture: ' + (Get-Culture).Name + '; UI culture: ' + (Get-UICulture).Name)
[void]$info.Add('PowerShell: ' + $PSVersionTable.PSVersion)
[void]$info.Add('Admin: ' + $isAdmin)
[void]$info.Add('Captured: ' + (Get-Date).ToString('s'))
[System.IO.File]::WriteAllText((Join-Path $dir 'info.txt'), ($info -join "`r`n"), (New-Object System.Text.UTF8Encoding $true))

# --- быстрые команды ---
Save-Capture 'winget-version' { winget --version } -Utf8
Save-Capture 'winget-search-7zip' { winget search 7zip --accept-source-agreements --disable-interactivity } -Utf8
Save-Capture 'winget-list' { winget list --accept-source-agreements --disable-interactivity } -Utf8
Save-Capture 'winget-upgrade' { winget upgrade --accept-source-agreements --disable-interactivity } -Utf8
Save-Capture 'dism-checkhealth' { DISM.exe /Online /Cleanup-Image /CheckHealth } -NeedAdmin
Save-Capture 'wmi-verify' { winmgmt.exe /verifyrepository } -NeedAdmin
Save-Capture 'trim-query' { fsutil.exe behavior query DisableDeleteNotify } -NeedAdmin
Save-Capture 'netsh-winhttp-proxy' { netsh.exe winhttp show proxy } -Redact
Save-Capture 'w32tm-status' { w32tm.exe /query /status } -Redact
Save-Capture 'ipconfig-all' { ipconfig.exe /all } -Redact
Save-Capture 'ping-8-8-8-8' { ping.exe -n 2 8.8.8.8 } -Redact
Save-Capture 'printers' { Get-Printer | Format-Table -AutoSize | Out-String -Width 200 } -Redact

# --- долгие команды ---
if ($IncludeLong) {
    Save-Capture 'sfc-verifyonly' { sfc.exe /verifyonly } -NeedAdmin
    Save-Capture 'chkdsk-scan' { chkdsk.exe $env:SystemDrive /scan } -NeedAdmin
    Save-Capture 'dism-scanhealth' { DISM.exe /Online /Cleanup-Image /ScanHealth } -NeedAdmin
} else {
    Write-Host 'Долгие команды (SFC, CHKDSK, DISM /ScanHealth) пропущены: добавьте -IncludeLong.'
}
Write-Host ('Готово. Образцы: ' + $dir)
Write-Host 'Просмотрите файлы перед тем, как делиться ими: в них не должно быть личных данных.'
