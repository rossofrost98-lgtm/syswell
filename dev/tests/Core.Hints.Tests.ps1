# Тесты справочника, обезличивания и вспомогательных функций ядра.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
    $db = Get-Content -Path (Join-Path $script:Root 'src\data\err.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Initialize-ErrorIndex -ErrorDb $db
}

Describe 'Find-ErrorHints' {
    It 'находит 16-ричный код' {
        (@(Find-ErrorHints 'Error: 0x80070005' 5) -join ' ') | Should -Match '0x80070005'
    }
    It 'находит код в нижнем регистре' {
        (@(Find-ErrorHints 'hash mismatch 0x8a150011' 5) -join ' ') | Should -Match 'HASH_MISMATCH'
    }
    It 'переводит десятичный код возврата winget в 16-ричный' {
        (@(Find-ErrorHints 'exit code -1978335189' 5) -join ' ') | Should -Match 'UPDATE_NOT_APPLICABLE'
    }
    It 'находит «Error 87» (DISM)' {
        (@(Find-ErrorHints 'DISM Error: 87' 5) -join ' ') | Should -Match '87'
    }
    It 'находит код MSI 1603 по фразе «error code 1603»' {
        (@(Find-ErrorHints 'Fatal error. Error code 1603.' 5) -join ' ') | Should -Match '1603'
    }
    It 'находит известную фразу' {
        (@(Find-ErrorHints 'The type of the file system is RAW.' 5) -join ' ') | Should -Match 'RAW'
    }
    It 'на обычном тексте не срабатывает' {
        @(Find-ErrorHints 'просто текст 12345 без кодов' 5).Count | Should -Be 0
    }
    It 'уважает ограничение количества' {
        @(Find-ErrorHints '0x80070005 0x80070002 0x80070057 0x80070020' 2).Count | Should -BeLessOrEqual 2
    }
}

Describe 'Protect-Text' {
    It 'скрывает IP, MAC, имя пользователя и имя ПК' {
        $u = $env:USERNAME; $pc = $env:COMPUTERNAME
        $t = 'C:\Users\' + $u + '\x ip 192.168.10.25 mac AA-BB-CC-DD-EE-FF host ' + $pc
        $p = Protect-Text $t
        if ($u.Length -ge 2) { $p | Should -Not -Match ([regex]::Escape($u)) }
        if ($pc.Length -ge 2) { $p | Should -Not -Match ([regex]::Escape($pc)) }
        $p | Should -Not -Match '192\.168\.10\.25'
        $p | Should -Not -Match 'AA-BB-CC-DD-EE-FF'
    }
    It 'не портит номер сборки Windows' {
        Protect-Text 'build 10.0.22631.4602' | Should -Be 'build 10.0.22631.4602'
    }
    It 'пустая строка остаётся пустой' {
        Protect-Text '' | Should -Be ''
    }
}

Describe 'Вспомогательные функции' {
    It 'Escape-Like экранирует спецсимволы фильтра' {
        Escape-Like "a[b]%*'" | Should -Be "a[[]b][%][*]''"
    }
    It 'Q экранирует одинарные кавычки' {
        Q "O'Brien" | Should -Be "'O''Brien'"
    }
    It 'PsWith подставляет переменные безопасно' {
        $code = PsWith @{ n = "O'Brien" } 'Write-Output $n'
        $code | Should -Match "\`$n = 'O''Brien'"
        $code | Should -Match 'Write-Output'
    }
    It 'SB возвращает текст блока' {
        (SB { Get-Date }) | Should -Match 'Get-Date'
    }
    It 'New-DT создаёт таблицу с логическим столбцом' {
        $dt = New-DT -Names @('Sel', 'Name') -Bools @('Sel')
        $dt.Columns['Sel'].DataType | Should -Be ([bool])
        $dt.Columns['Name'].DataType | Should -Be ([string])
    }
}
