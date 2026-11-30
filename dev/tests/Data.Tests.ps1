# Целостность данных: справочник ошибок, команды Win+R, каталог winget.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    function Read-Json([string]$name) {
        $parsed = Get-Content -Path (Join-Path $script:Root ('src\data\' + $name)) -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($item in $parsed) { $item }
    }
    $script:Err = @(Read-Json 'err.json')
    $script:WinR = @(Read-Json 'winr.json')
    $script:Apps = @(Read-Json 'apps.json')
}

Describe 'Справочник ошибок' {
    It 'не пустой' { $script:Err.Count | Should -BeGreaterThan 100 }
    It 'у каждой записи есть код и пояснение' {
        $bad = @($script:Err | Where-Object { -not $_.c -or -not $_.m -or $_.m.Length -lt 5 })
        $bad.Count | Should -Be 0 -Because (($bad | ForEach-Object { $_.c }) -join ', ')
    }
    It 'у записей, кроме «Универсальных», есть что делать' {
        $bad = @($script:Err | Where-Object { $_.g -ne 'Универсальные ошибки' -and -not $_.a })
        $bad.Count | Should -Be 0 -Because (($bad | ForEach-Object { $_.c }) -join ', ')
    }
    It 'шестнадцатеричные коды записаны корректно' {
        $bad = @($script:Err | Where-Object { $_.c -match '^0x' -and $_.c -notmatch '^0x[0-9A-Fa-f]{1,8}$' })
        $bad.Count | Should -Be 0
    }
}

Describe 'Команды Win+R' {
    It 'не пустой' { $script:WinR.Count | Should -BeGreaterThan 100 }
    It 'у каждой команды есть описание' {
        @($script:WinR | Where-Object { -not $_.c -or -not $_.d }).Count | Should -Be 0
    }
}

Describe 'Каталог winget' {
    It 'не пустой' { $script:Apps.Count | Should -BeGreaterThan 200 }
    It 'ID корректны по форме' {
        $bad = @($script:Apps | Where-Object { $_.i -notmatch '^[\w.\-+]+$' })
        $bad.Count | Should -Be 0 -Because (($bad | ForEach-Object { $_.i }) -join ', ')
    }
    It 'ID не повторяются' {
        $dups = @($script:Apps | Group-Object -Property i | Where-Object { $_.Count -gt 1 })
        $dups.Count | Should -Be 0 -Because (($dups | ForEach-Object { $_.Name }) -join ', ')
    }
    It 'у каждого ID есть описание и категория' {
        @($script:Apps | Where-Object { -not $_.n -or -not $_.k }).Count | Should -Be 0
    }
}
