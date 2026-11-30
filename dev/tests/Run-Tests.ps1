<#
.SYNOPSIS
    Запускает все проверки проекта: анализатор кода (PSScriptAnalyzer) и тесты (Pester 5).
.EXAMPLE
    .\tests\Run-Tests.ps1                 # всё
    .\tests\Run-Tests.ps1 -SkipSmoke      # без запуска -SelfTest
    .\tests\Run-Tests.ps1 -SkipAnalyzer   # только тесты
.NOTES
    Модули Pester и PSScriptAnalyzer при необходимости ставятся из PowerShell Gallery (нужен интернет).
    Код возврата: 0 - всё хорошо, больше 0 - число упавших тестов и ошибок анализатора.
#>
param(
    [switch]$SkipAnalyzer,
    [switch]$SkipSmoke,
    [string]$OutDir = (Join-Path $PSScriptRoot 'results')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
[void](New-Item -ItemType Directory -Force -Path $OutDir)
$isWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($null -ne $IsWindows -and $IsWindows)

function Ensure-Module([string]$Name, [version]$Min) {
    $m = Get-Module -ListAvailable -Name $Name | Where-Object { $_.Version -ge $Min } | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $m) {
        Write-Host ('Устанавливаю модуль ' + $Name + ' (минимум ' + $Min + ')...')
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser | Out-Null
        }
        Install-Module -Name $Name -MinimumVersion $Min -Scope CurrentUser -Force -SkipPublisherCheck -AllowClobber
    }
    Import-Module -Name $Name -MinimumVersion $Min -Force
}

# 1. Сборка (если dist ещё нет)
$dist = Join-Path $root 'dist\WinHelper.ps1'
if (-not (Test-Path $dist)) {
    Write-Host 'dist\WinHelper.ps1 не найден: собираю...'
    & (Join-Path $root 'build\Build.ps1')
}

# 2. Анализатор кода
$analyzerErrors = 0
if (-not $SkipAnalyzer) {
    Ensure-Module 'PSScriptAnalyzer' ([version]'1.21.0')
    $settings = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
    $files = @(Get-ChildItem -Path (Join-Path $root 'src') -Filter '*.ps1' | Where-Object { $_.Name -ne '20_data.ps1' })
    $files += Get-ChildItem -Path $PSScriptRoot -Filter '*.ps1' | Where-Object { $_.Name -notlike '*.Tests.ps1' }
    $findings = @()
    foreach ($f in $files) { $findings += @(Invoke-ScriptAnalyzer -Path $f.FullName -Settings $settings) }
    $findings | Select-Object RuleName, Severity, ScriptName, Line, Message | Export-Csv -Path (Join-Path $OutDir 'analyzer.csv') -NoTypeInformation -Encoding UTF8
    $analyzerErrors = @($findings | Where-Object { $_.Severity -eq 'Error' }).Count
    $warn = @($findings | Where-Object { $_.Severity -eq 'Warning' }).Count
    Write-Host ('PSScriptAnalyzer: ошибок ' + $analyzerErrors + ', предупреждений ' + $warn + ' (подробности: ' + (Join-Path $OutDir 'analyzer.csv') + ')')
    foreach ($x in @($findings | Where-Object { $_.Severity -eq 'Error' })) { Write-Host ('  ' + $x.ScriptName + ':' + $x.Line + ' ' + $x.RuleName + ' - ' + $x.Message) }
}

# 3. Тесты
Ensure-Module 'Pester' ([version]'5.0.0')
$cfg = New-PesterConfiguration
$cfg.Run.Path = @($PSScriptRoot)
$cfg.Run.PassThru = $true
$cfg.Output.Verbosity = 'Detailed'
$cfg.TestResult.Enabled = $true
$cfg.TestResult.OutputPath = (Join-Path $OutDir 'pester-results.xml')
$cfg.TestResult.OutputFormat = 'NUnitXml'
$exclude = @()
if ($SkipSmoke) { $exclude += 'Smoke' }
if (-not $isWin) { $exclude += 'Windows'; $exclude += 'Smoke' }
if ($exclude.Count -gt 0) { $cfg.Filter.ExcludeTag = ($exclude | Select-Object -Unique) }
$r = Invoke-Pester -Configuration $cfg

Write-Host ''
Write-Host ('ИТОГО: тестов пройдено ' + $r.PassedCount + ', упало ' + $r.FailedCount + ', пропущено ' + $r.SkippedCount + '; ошибок анализатора ' + $analyzerErrors)
exit ([int]$r.FailedCount + $analyzerErrors)
