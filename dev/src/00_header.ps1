<#
=====================================================================================
  SYSWELL 2.0 beta (файл WinHelper.ps1)
  Исправление ошибок Windows 10/11, диагностика дисков, принтеры, установка
  программ через winget. Интерфейс: WPF (встроен в Windows, ничего ставить не нужно).

  Запуск:  Start.bat  (или Start_as_Admin.bat для полного набора функций)
  Файл сохранён в UTF-8 с BOM - не пересохраняйте его в ANSI, иначе русские буквы испортятся.
=====================================================================================
#>

param([switch]$SelfTest, [switch]$ScheduledCheck, [string]$ExePath = '', [switch]$StartPro, [switch]$RemoteJob, [string]$Opts = 'dpr', [switch]$RemoteView, [switch]$NetAuto, [switch]$Tray, [switch]$Uninstall)


$ErrorActionPreference = 'Continue'

# WPF требует STA-режима потока; при необходимости перезапускаемся.
if (-not $RemoteJob -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    # conhost.exe --headless запускает PowerShell без окна консоли (в Windows 11 иначе висит окно Терминала).
    $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
    if ($ScheduledCheck) { $argLine += ' -ScheduledCheck' }
    if ($StartPro) { $argLine += ' -StartPro' }
    if ($RemoteView) { $argLine += ' -RemoteView' }
    if ($NetAuto) { $argLine += ' -NetAuto' }
    if ($Tray) { $argLine += ' -Tray' }
    if ($Uninstall) { $argLine += ' -Uninstall' }
    if ($ExePath) { $argLine += ' -ExePath "' + $ExePath + '"' }
    Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Data, System.Drawing

# ------------------------------------------------------------------------------------
#  Глобальные значения
# ------------------------------------------------------------------------------------
$script:AppTitle   = 'Syswell'
$script:AppVersion = '2.0.3'
# Адрес файла с описанием последней версии (JSON: {"version":"2.1","url":"https://...","notes":"..."}).
# Пусто, пока у программы нет страницы для скачивания (например, на GitHub).
$script:UpdateUrl  = 'https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json'
# Путь к Syswell.exe, если программа запущена через него (exe передаёт -ExePath).
$script:ExePath    = $ExePath
$script:LogDir     = Join-Path $env:LOCALAPPDATA 'WinHelper\logs'
try { [void](New-Item -ItemType Directory -Force -Path $script:LogDir -ErrorAction Stop) } catch { $script:LogDir = $env:TEMP }
$script:LogFile    = Join-Path $script:LogDir ((Get-Date).ToString('yyyy-MM-dd') + '.log')
$script:IsAdmin    = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$script:OsBuild    = [Environment]::OSVersion.Version.Build
$script:IsWin11    = ($script:OsBuild -ge 22000)
$script:Job        = $null
$script:Timer      = $null

# ------------------------------------------------------------------------------------
#  Настройки программы (%LOCALAPPDATA%\Syswell\settings.json): тема, язык, сеть, Telegram.
#  Пароль хранится зашифрованным средствами Windows (DPAPI): расшифровать его может только этот пользователь на этом ПК.
# ------------------------------------------------------------------------------------
$script:CfgPath = Join-Path $env:LOCALAPPDATA 'Syswell\settings.json'
function Get-Cfg {
    $h = @{}
    try {
        if (Test-Path -LiteralPath $script:CfgPath) {
            $o = [System.IO.File]::ReadAllText($script:CfgPath) | ConvertFrom-Json
            foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value }
        }
    } catch {}
    return $h
}
function Save-Cfg($h) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:CfgPath))
        [System.IO.File]::WriteAllText($script:CfgPath, ($h | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))
    } catch {}
}
function Set-CfgValue([string]$k, $v) { $c = Get-Cfg; $c[$k] = $v; Save-Cfg $c }
function Protect-Secret([string]$t) { if (-not $t) { return '' }; try { return (ConvertTo-SecureString $t -AsPlainText -Force | ConvertFrom-SecureString) } catch { return '' } }
function Send-TgMain([string]$text) {
    $c = Get-Cfg; $tok = Unprotect-Secret ([string]$c['TgToken']); $chat = [string]$c['TgChat']
    if (-not $tok -or -not $chat) { return 'nocfg' }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        [void](Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/sendMessage') -Method Post -Body @{ chat_id = $chat; text = $text } -TimeoutSec 20)
        return 'ok'
    } catch { return $_.Exception.Message }
}
function Unprotect-Secret([string]$t) {
    if (-not $t) { return '' }
    try { $ss = ConvertTo-SecureString $t -ErrorAction Stop; return [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)) } catch {
        # В 2.0 beta секреты по ошибке сохранялись открытым текстом (Protect-Text из ядра затирал шифрование).
        # Такое значение возвращаем как есть, чтобы старые токены и пароли продолжали работать; при следующем
        # сохранении они зашифруются. Строку DPAPI другого пользователя/ПК (длинный hex) не отдаём.
        if ($t -match '^[0-9a-fA-F]{64,}$') { return '' }
        return $t
    }
}
