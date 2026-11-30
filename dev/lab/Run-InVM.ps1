<#
.SYNOPSIS
    Прогоняет проект на одной или нескольких виртуальных машинах Hyper-V через PowerShell Direct:
    откат к снимку, копирование проекта, запуск тестов, сбор настоящих образцов, возврат результатов на хост.
.EXAMPLE
    $cred = Get-Credential
    .\lab\Run-InVM.ps1 -VMName 'W10-RU','W11-EN' -Credential $cred -IncludeLong
.NOTES
    Требуется: Hyper-V на хосте, гостевая Windows 10/11 или Server 2016+, учётная запись администратора в госте.
    В госте нужен интернет, чтобы поставить модули Pester и PSScriptAnalyzer (при первом запуске).
    Скрипт не проверялся на реальной инфраструктуре автором: запускайте сначала на одной машине.
#>
param(
    [Parameter(Mandatory)][string[]]$VMName,
    [Parameter(Mandatory)][pscredential]$Credential,
    [string]$Checkpoint = 'clean',
    [string]$ProjectPath = (Split-Path -Parent $PSScriptRoot),
    [string]$ResultsPath = (Join-Path $PSScriptRoot 'results'),
    [switch]$IncludeLong,
    [switch]$SkipRestore
)
$ErrorActionPreference = 'Stop'
[void](New-Item -ItemType Directory -Force -Path $ResultsPath)
$summary = @()

foreach ($vm in $VMName) {
    Write-Host ('=== ' + $vm + ' ===') -ForegroundColor Cyan
    $session = $null
    try {
        if (-not $SkipRestore) {
            Write-Host ('Откат к снимку "' + $Checkpoint + '"...')
            Restore-VMCheckpoint -VMName $vm -Name $Checkpoint -Confirm:$false
        }
        if ((Get-VM -Name $vm).State -ne 'Running') { Start-VM -Name $vm }
        for ($i = 0; $i -lt 40 -and -not $session; $i++) {
            try { $session = New-PSSession -VMName $vm -Credential $Credential -ErrorAction Stop } catch { Start-Sleep -Seconds 10 }
        }
        if (-not $session) { throw 'Не удалось подключиться к гостю через PowerShell Direct.' }

        Invoke-Command -Session $session -ScriptBlock {
            Remove-Item -Path 'C:\WinHelperTest' -Recurse -Force -ErrorAction SilentlyContinue
            [void](New-Item -ItemType Directory -Path 'C:\WinHelperTest' -Force)
        }
        Copy-Item -Path (Join-Path $ProjectPath '*') -Destination 'C:\WinHelperTest' -ToSession $session -Recurse -Force

        $code = Invoke-Command -Session $session -ArgumentList $IncludeLong.IsPresent -ScriptBlock {
            param($long)
            Set-Location 'C:\WinHelperTest'
            Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
            & .\tests\Capture-Fixtures.ps1 -IncludeLong:$long | Out-Host
            & .\tests\Run-Tests.ps1 | Out-Host
            $LASTEXITCODE
        }

        $dest = Join-Path $ResultsPath $vm
        [void](New-Item -ItemType Directory -Force -Path $dest)
        Copy-Item -FromSession $session -Path 'C:\WinHelperTest\tests\results\*' -Destination $dest -Recurse -Force -ErrorAction SilentlyContinue
        Copy-Item -FromSession $session -Path 'C:\WinHelperTest\tests\fixtures\real\*' -Destination (Join-Path $ProjectPath 'tests\fixtures\real') -Recurse -Force -ErrorAction SilentlyContinue
        $summary += [pscustomobject]@{ VM = $vm; ExitCode = ($code | Select-Object -Last 1); Results = $dest }
    } catch {
        Write-Warning ($vm + ': ' + $_.Exception.Message)
        $summary += [pscustomobject]@{ VM = $vm; ExitCode = 'ERROR'; Results = $_.Exception.Message }
    } finally {
        if ($session) { Remove-PSSession -Session $session }
    }
}
Write-Host ''
$summary | Format-Table -AutoSize
