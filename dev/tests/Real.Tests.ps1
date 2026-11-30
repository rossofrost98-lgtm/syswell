# Тесты на НАСТОЯЩИХ образцах, снятых на тестовых машинах скриптом Capture-Fixtures.ps1
# (папки fixtures\real\<язык>_<сборка>\*.txt). На здоровой системе все вердикты должны быть «ok».
BeforeDiscovery {
    $realRoot = Join-Path $PSScriptRoot 'fixtures\real'
    $verdictMap = @{
        'sfc-verifyonly' = 'sfc'; 'dism-checkhealth' = 'dism-check'; 'chkdsk-scan' = 'chkdsk-scan'
        'wmi-verify' = 'wmi-verify'; 'trim-query' = 'trimq'
    }
    $tableMap = @{ 'winget-search-7zip' = 'search'; 'winget-list' = 'list'; 'winget-upgrade' = 'upgrade' }
    $verdictItems = @(); $tableItems = @()
    if (Test-Path $realRoot) {
        foreach ($dir in Get-ChildItem -Path $realRoot -Directory) {
            foreach ($f in Get-ChildItem -Path $dir.FullName -Filter '*.txt') {
                $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
                if ($verdictMap.ContainsKey($base)) { $verdictItems += @{ env = $dir.Name; name = $base; id = $verdictMap[$base]; path = $f.FullName } }
                if ($tableMap.ContainsKey($base)) { $tableItems += @{ env = $dir.Name; name = $base; mode = $tableMap[$base]; path = $f.FullName } }
            }
        }
    }
    $hasReal = ($verdictItems.Count + $tableItems.Count) -gt 0
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
}

Describe 'Реальные образцы с тестовых машин' {
    # $hasReal задаётся в BeforeDiscovery и доступен ЗДЕСЬ (решает, пропускать тест или нет),
    # но внутри ТЕЛА теста (во время выполнения) эта переменная уже недоступна - поэтому тело
    # не ссылается на неё повторно, а просто подтверждает, что тест не пропущен.
    It 'есть хотя бы один набор образцов (запустите Capture-Fixtures.ps1 на тестовых машинах)' -Skip:(-not $hasReal) {
        $true | Should -BeTrue
    }
    # Pester 6 не принимает пустой -ForEach (например, если образцы сняты без прав администратора
    # и файлов sfc/dism/wmi нет). Тогда подставляем одну заглушку и пропускаем тест.
    $vItems = $verdictItems; if ($vItems.Count -eq 0) { $vItems = @(@{ env = '-'; name = 'нет образцов вердиктов'; id = ''; path = '' }) }
    $tItems = $tableItems; if ($tItems.Count -eq 0) { $tItems = @(@{ env = '-'; name = 'нет образцов winget'; mode = ''; path = '' }) }
    It '<env>/<name>: вердикт «ok» на здоровой системе' -ForEach $vItems -Skip:($verdictItems.Count -eq 0) {
        $text = Get-Content -Path $path -Raw -Encoding UTF8
        $v = Get-Verdict -id $id -text $text -exits @() -IsAdmin $true
        $v.Level | Should -Be 'ok' -Because $text
    }
    It '<env>/<name>: таблица winget разбирается' -ForEach $tItems -Skip:($tableItems.Count -eq 0) {
        $text = Get-Content -Path $path -Raw -Encoding UTF8
        $rows = @(ConvertTo-WingetRows -Text $text -Mode $mode)
        if ($name -eq 'winget-upgrade') { $rows.Count | Should -BeGreaterOrEqual 0 }
        else { $rows.Count | Should -BeGreaterThan 0 -Because $text }
    }
}
