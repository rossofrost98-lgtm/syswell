# Целостность действий: разбор скриптов шагов, ссылки на функции исполнителя, уникальность ID.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
    . (Join-Path $script:Root 'src\30_actions.ps1')
    function Read-Json([string]$name) {
        $parsed = Get-Content -Path (Join-Path $script:Root ('src\data\' + $name)) -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($item in $parsed) { $item }
    }
    $script:Worker = Get-Content -Path (Join-Path $script:Root 'src\40_worker.ps1') -Raw -Encoding UTF8
    $script:Problems = @(Test-AppIntegrity -Actions $script:Actions -WorkerCode $script:Worker -ErrorDb @(Read-Json 'err.json') -WinRDb @(Read-Json 'winr.json') -AppDb @(Read-Json 'apps.json') -Wizards $script:Wizards)
}

Describe 'Действия' {
    It 'Test-AppIntegrity не находит проблем' {
        $script:Problems.Count | Should -Be 0 -Because ($script:Problems -join '; ')
    }
    It 'действий не меньше 30' { $script:Actions.Count | Should -BeGreaterOrEqual 30 }
    It 'описания достаточно подробны' {
        $short = @($script:Actions | Where-Object { $_.Desc.Length -lt 40 })
        $short.Count | Should -Be 0 -Because (($short | ForEach-Object { $_.Id }) -join ', ')
    }
    It 'действия со средним и высоким риском объясняют последствия (описание >= 60 символов)' {
        $short = @($script:Actions | Where-Object { $_.Risk -ne 'low' -and $_.Desc.Length -lt 60 })
        $short.Count | Should -Be 0 -Because (($short | ForEach-Object { $_.Id }) -join ', ')
    }
    It 'в системных командах нет опасных операций форматирования или очистки диска' {
        $bad = @($script:Actions | Where-Object {
            ($_.Steps | ForEach-Object { [string]$_.Text + ' ' + [string]$_.File + ' ' + (@($_.Args) -join ' ') }) -join ' ' -match '(?i)\bformat-volume\b|\bclear-disk\b|diskpart|\bformat\.com\b|\bcipher\s+/w'
        })
        $bad.Count | Should -Be 0 -Because (($bad | ForEach-Object { $_.Id }) -join ', ')
    }
    It 'действия с кнопкой "Отменить" действительно сохраняют код отмены (Undo)' {
        # Этот список специально дублирует проверку из tools/check_static.py (там - без Windows, здесь - по-настоящему):
        # если при будущей правке вызов Undo из шага случайно пропадёт, этот тест упадёт.
        $undoableIds = 'dns-public', 'proxy-user-off', 'highperf', 'hibernate-off', 'show-ext', 'reboot-now'
        $missing = New-Object System.Collections.Generic.List[string]
        foreach ($id in $undoableIds) {
            $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            $a | Should -Not -BeNullOrEmpty -Because ('действие ' + $id + ' должно существовать')
            $joined = ($a.Steps | ForEach-Object { [string]$_.Text }) -join "`n"
            if ($joined -notmatch '(?<![\w-])Undo(?![\w-])') { $missing.Add($id) }
        }
        $missing.Count | Should -Be 0 -Because ('нет вызова Undo в: ' + ($missing -join ', '))
    }
}

Describe 'Мастера сценариев' {
    It 'все четыре ожидаемых мастера существуют и имеют хотя бы 2 шага' {
        $expected = 'wiz-slow', 'wiz-noinet', 'wiz-noprint', 'wiz-noupdate'
        foreach ($wid in $expected) {
            $w = $script:Wizards | Where-Object { $_.Id -eq $wid } | Select-Object -First 1
            $w | Should -Not -BeNullOrEmpty -Because ('мастер ' + $wid + ' должен существовать')
            @($w.Steps).Count | Should -BeGreaterOrEqual 2 -Because ('мастер ' + $wid + ' должен вести хотя бы по двум шагам')
        }
    }
    It 'шаги каждого мастера ссылаются на реально существующие действия (без Test-AppIntegrity напрямую)' {
        $knownIds = @($script:Actions | ForEach-Object { $_.Id })
        $bad = New-Object System.Collections.Generic.List[string]
        foreach ($w in $script:Wizards) {
            foreach ($st in @($w.Steps)) {
                if ($knownIds -notcontains [string]$st.ActionId) { $bad.Add($w.Id + ' -> ' + $st.ActionId) }
            }
        }
        $bad.Count | Should -Be 0 -Because ($bad -join '; ')
    }
}
