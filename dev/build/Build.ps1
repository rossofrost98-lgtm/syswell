<#
.SYNOPSIS
    Собирает dist\WinHelper.ps1 из модулей src\ (то же, что build\build.py, но на PowerShell).
    Результат: UTF-8 с BOM, переводы строк CRLF.
#>
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
$src = Join-Path $Root 'src'
function Read-Text([string]$p) { return ([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)).Replace("`r`n", "`n") }
function Embed([string]$var, [string]$body) {
    $body = $body.TrimEnd("`r", "`n")
    if ($body -match "(?m)^'@") { throw ('here-string terminator inside ' + $var) }
    return ('$script:' + $var + " = @'`n" + $body + "`n'@`n")
}
$data = Read-Text (Join-Path $src '20_data.ps1')
foreach ($pair in @(@('__ERRORDB__', 'err.json'), @('__WINRDB__', 'winr.json'), @('__APPDB__', 'apps.json'))) {
    if (-not $data.Contains($pair[0])) { throw ('placeholder not found: ' + $pair[0]) }
    $json = (Read-Text (Join-Path $src ('data\' + $pair[1]))).Trim()
    if ($json -match "(?m)^'@") { throw ('here-string terminator inside ' + $pair[1]) }
    $data = $data.Replace($pair[0], $json)
}
$iconPart = ''
$iconPng = Join-Path $src 'data\icon.png'
if (Test-Path $iconPng) {
    $iconPart = "# Иконка программы (PNG 256x256, base64)`n`$script:IconB64 = '" + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($iconPng)) + "'`n"
}
# Переводы интерфейса (EN/KZ), как в build.py
$langPart = Embed 'LangJson' (Read-Text (Join-Path $src 'data\lang.json'))
# Меню восстановления (WinPE/WinRE): .cmd в кодировке CP866, CRLF, внутри base64.
$cp866 = [System.Text.Encoding]::GetEncoding(866)
$recB64 = [Convert]::ToBase64String($cp866.GetBytes((Read-Text (Join-Path $src 'recovery\recovery.cmd')).Replace("`n", "`r`n")))
$usbB64 = [Convert]::ToBase64String($cp866.GetBytes((Read-Text (Join-Path $src 'recovery\make_usb.cmd')).Replace("`n", "`r`n")))
$iconPart += "`n# Меню восстановления и сборщик флешки (CP866, base64)`n`$script:RecoveryCmdB64 = '" + $recB64 + "'`n`$script:MakeUsbB64 = '" + $usbB64 + "'`n"
$iconPart += (Embed 'PxeCs' (Read-Text (Join-Path $src 'pxe\SupernovaPxe.cs')))
$iconPart += (Embed 'WebCs' (Read-Text (Join-Path $src 'web\SupernovaWeb.cs')))
$iconPart += (Embed 'WhatsNew' (Read-Text (Join-Path $src 'data\whatsnew.txt')))
$iconPart += "`$script:RecoveryHtaB64 = '" + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Join-Path $src 'recovery\recovery.hta'))) + "'`n"
$sep = "`n# ------------------------------------------------------------------------------------`n"
$parts = @(
    (Read-Text (Join-Path $src '00_header.ps1')),
    (Read-Text (Join-Path $src '10_core.ps1')),
    $iconPart,
    $data,
    $langPart,
    (Read-Text (Join-Path $src '30_actions.ps1')),
    ($sep + '#  Фоновый исполнитель (отдельный поток)' + $sep + (Embed 'WorkerCode' (Read-Text (Join-Path $src '40_worker.ps1')))),
    ($sep + '#  Интерфейс (XAML)' + $sep + (Embed 'Xaml' (Read-Text (Join-Path $src '50_ui.xaml')))),
    ((Get-ChildItem -Path $src -Filter '6*_ui_*.ps1' | Sort-Object Name | ForEach-Object { (Read-Text $_.FullName).TrimEnd("`r", "`n") + "`n" }) -join '')
)
$full = (($parts | ForEach-Object { $_.TrimEnd("`r", "`n") + "`n" }) -join "`n").Replace("`n", "`r`n")
$out = Join-Path $Root 'dist\WinHelper.ps1'
[void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $out))
[System.IO.File]::WriteAllText($out, $full, (New-Object System.Text.UTF8Encoding $true))
Write-Host ('Собрано: ' + $out)
