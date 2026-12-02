<#
=====================================================================================
  SUPERNOVA 2.0 beta (файл WinHelper.ps1)
  Исправление ошибок Windows 10/11, диагностика дисков, принтеры, установка
  программ через winget. Интерфейс: WPF (встроен в Windows, ничего ставить не нужно).

  Запуск:  Start.bat  (или Start_as_Admin.bat для полного набора функций)
  Файл сохранён в UTF-8 с BOM - не пересохраняйте его в ANSI, иначе русские буквы испортятся.
=====================================================================================
#>

param([switch]$SelfTest, [switch]$ScheduledCheck, [string]$ExePath = '', [switch]$StartPro, [switch]$RemoteJob, [string]$Opts = 'dpr', [switch]$RemoteView, [switch]$NetAuto, [switch]$Tray, [switch]$Uninstall, [string]$Then = '', [string]$Shot = '', [string]$ShotOut = '')


$ErrorActionPreference = 'Continue'

# Portable (флешка): если exe называется *Portable* или рядом есть папка Supernova_Data,
# все настройки, журналы и кэш хранятся в этой папке, а не в %LOCALAPPDATA% компьютера.
if (-not $env:SUPERNOVA_ROOT) {
    $env:SUPERNOVA_ROOT = $env:LOCALAPPDATA
    try { if ($ExePath) { $pd = Join-Path (Split-Path -Parent $ExePath) 'Supernova_Data'; if (((Split-Path -Leaf $ExePath) -match 'portable') -or (Test-Path -LiteralPath $pd)) { [void](New-Item -ItemType Directory -Force -Path $pd); $env:SUPERNOVA_ROOT = $pd } } } catch {}
}
$script:Portable = ($env:SUPERNOVA_ROOT -ne $env:LOCALAPPDATA)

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
    if ($Then -match '^[a-z0-9:-]+$') { $argLine += ' -Then ' + $Then }
    if ($ExePath) { $argLine += ' -ExePath "' + $ExePath + '"' }
    Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine
    exit
}

# Замер скорости запуска: этапы пишутся в %LOCALAPPDATA%\Supernova\speed.txt.
$script:BootSw = [System.Diagnostics.Stopwatch]::StartNew()
$script:BootPre = -1; try { $script:BootPre = [int]((Get-Date) - [System.Diagnostics.Process]::GetCurrentProcess().StartTime).TotalMilliseconds } catch {}
$script:BootMarks = New-Object System.Collections.ArrayList
function Mark-Boot([string]$n) { [void]$script:BootMarks.Add($n + ' ' + $script:BootSw.ElapsedMilliseconds) }
function Write-SpeedLog([string]$line) {
    try {
        $f = Join-Path $env:SUPERNOVA_ROOT 'Supernova\speed.txt'
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt 200KB) { Remove-Item -LiteralPath $f -Force }
        [System.IO.File]::AppendAllText($f, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $script:AppVersion + ' ' + $line + "`r`n")
    } catch {}
}
# WPF должен сам пересчитывать размеры при переходе окна на монитор с другим масштабом (иначе шрифт размыт).
try { [System.AppContext]::SetSwitch('Switch.System.Windows.DoNotScaleForDpiChanges', $false) } catch {}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Data, System.Drawing
Mark-Boot 'wpf'

# ------------------------------------------------------------------------------------
#  Глобальные значения
# ------------------------------------------------------------------------------------
$script:AppTitle   = 'Supernova'
$script:AppVersion = '3.0.7'
# Адрес файла с описанием последней версии (JSON: {"version":"2.1","url":"https://...","notes":"..."}).
# Пусто, пока у программы нет страницы для скачивания (например, на GitHub).
$script:UpdateUrl  = 'https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json'
# Путь к Supernova.exe, если программа запущена через него (exe передаёт -ExePath).
$script:ExePath    = $ExePath
$script:LogDir     = Join-Path $env:SUPERNOVA_ROOT 'WinHelper\logs'
try { [void](New-Item -ItemType Directory -Force -Path $script:LogDir -ErrorAction Stop) } catch { $script:LogDir = $env:TEMP }
$script:LogFile    = Join-Path $script:LogDir ((Get-Date).ToString('yyyy-MM-dd') + '.log')
$script:IsAdmin    = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$script:OsBuild    = [Environment]::OSVersion.Version.Build
$script:IsWin11    = ($script:OsBuild -ge 22000)
$script:Job        = $null
$script:Timer      = $null

# ------------------------------------------------------------------------------------
#  Настройки программы (%LOCALAPPDATA%\Supernova\settings.json): тема, язык, сеть, Telegram.
#  Пароль хранится зашифрованным средствами Windows (DPAPI): расшифровать его может только этот пользователь на этом ПК.
# ------------------------------------------------------------------------------------
# Программа раньше называлась Syswell: её папка с настройками и журналами переезжает в Supernova (один раз).
try {
    $oldData = Join-Path $env:LOCALAPPDATA 'Syswell'; $newData = Join-Path $env:SUPERNOVA_ROOT 'Supernova'
    if ((Test-Path -LiteralPath $oldData) -and -not (Test-Path -LiteralPath $newData)) {
        try { [System.IO.Directory]::Move($oldData, $newData) } catch { Copy-Item -LiteralPath $oldData -Destination $newData -Recurse -Force -ErrorAction SilentlyContinue }
    }
} catch {}
$script:CfgPath = Join-Path $env:SUPERNOVA_ROOT 'Supernova\settings.json'
function Read-CfgFile([string]$path) {
    # Файл может на миг быть занят другой копией Supernova (значок у часов) или антивирусом: пробуем несколько раз.
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $o = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
            $h = @{}; if ($o) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
            return $h
        } catch { Start-Sleep -Milliseconds 120 }
    }
    return $null
}
function Get-Cfg {
    $h = $null
    if (Test-Path -LiteralPath $script:CfgPath) { $h = Read-CfgFile $script:CfgPath }
    # Основной файл не прочитался: берём запасную копию, чтобы не потерять тему, язык и остальное.
    if ($null -eq $h -and (Test-Path -LiteralPath ($script:CfgPath + '.bak'))) { $h = Read-CfgFile ($script:CfgPath + '.bak') }
    if ($null -eq $h) { $h = @{} }
    return $h
}
function Save-Cfg($h) {
    try {
        [void](New-Item -ItemType Directory -Force -Path (Split-Path $script:CfgPath))
        # Сначала во временный файл, потом подмена: настройки не обрежутся, даже если программу закрыть в этот момент.
        $tmp = $script:CfgPath + '.tmp'
        [System.IO.File]::WriteAllText($tmp, ($h | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $script:CfgPath) { [System.IO.File]::Replace($tmp, $script:CfgPath, $script:CfgPath + '.bak') }
        else { [System.IO.File]::Move($tmp, $script:CfgPath) }
    } catch {}
}
function Set-CfgValue([string]$k, $v) { $c = Get-Cfg; $c[$k] = $v; Save-Cfg $c }
# Срок ЭЦП (Казахстан): сертификаты НУЦ в хранилище Windows (ключи на токенах) и дата, которую человек указал сам.
# Файл ключа .p12 без пароля не прочитать, поэтому его срок Supernova один раз спрашивает в окне «ЭЦП».
function Get-EdsExpiry {
    $r = New-Object System.Collections.ArrayList
    $rx = '(?i)ҰЛТТЫҚ КУӘЛАНДЫРУШЫ|НАЦИОНАЛЬНЫЙ УДОСТОВЕРЯЮЩИЙ|NATIONAL CERTIFICATION AUTHORITY|KISC|\bNCA\b'
    foreach ($st in 'Cert:\CurrentUser\My', 'Cert:\LocalMachine\My') {
        foreach ($x in @(Get-ChildItem -Path $st -ErrorAction SilentlyContinue | Where-Object { $_.Issuer -match $rx })) {
            $cn = ''; if ($x.Subject -match 'CN=([^,]+)') { $cn = $Matches[1] }
            [void]$r.Add(@{ Name = $cn; Until = $x.NotAfter; Src = 'cert' })
        }
    }
    $c = Get-Cfg
    if ([string]$c['EdsUntil']) { try { [void]$r.Add(@{ Name = [string]$c['EdsName']; Until = [datetime]::ParseExact([string]$c['EdsUntil'], 'yyyy-MM-dd', $null); Src = 'user' }) } catch {} }
    return $r
}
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
