# Тесты разбора таблиц winget и сборки аргументов установки.
BeforeDiscovery {
    $exp = Get-Content -Path (Join-Path $PSScriptRoot 'fixtures\winget_expect.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $tables = @($exp | ForEach-Object { @{ file = $_.file; mode = $_.mode; ids = @($_.ids); last = @($_.last) } })
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
    $db = Get-Content -Path (Join-Path $script:Root 'src\data\err.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Initialize-ErrorIndex -ErrorDb $db
}

Describe 'ConvertTo-WingetRows: таблицы winget' {
    It '<file>: правильные ID и источники' -ForEach $tables {
        $text = Get-Content -Path (Join-Path $PSScriptRoot ('fixtures\' + $file)) -Raw -Encoding UTF8
        $rows = @(ConvertTo-WingetRows -Text $text -Mode $mode)
        @($rows | ForEach-Object { $_.Id }) | Should -Be $ids
        @($rows | ForEach-Object { $_.Source }) | Should -Be $last
    }
    It 'в списке установленных заполняет колонку «Доступно»' {
        $text = Get-Content -Path (Join-Path $PSScriptRoot 'fixtures\winget_list_en.txt') -Raw -Encoding UTF8
        $git = @(ConvertTo-WingetRows -Text $text -Mode 'list') | Where-Object { $_.Id -eq 'Git.Git' }
        $git.Available | Should -Be '2.44.0'
    }
    It 'пустой вывод даёт пустой список' {
        @(ConvertTo-WingetRows -Text "No package found matching input criteria.`r`n" -Mode 'search').Count | Should -Be 0
    }
    It 'строки без выравнивания и мусор не ломают разбор' {
        @(ConvertTo-WingetRows -Text "- `r`n\ `r`n| `r`nчто-то странное`r`n" -Mode 'search').Count | Should -Be 0
    }
}

Describe 'ConvertTo-WingetRows: ровно одна строка (защита от ошибки с единственным результатом)' {
    # Раньше строки таблицы хранились как хэштейблы и функция возвращала их через запятую (,$result.ToArray()).
    # Если результат ровно один, PowerShell передаёт этот единственный хэштейбл "как есть", а не массивом из
    # одного элемента, и foreach/Where-Object начинают перебирать его ПОЛЯ, а не считать его одной строкой.
    It 'одна строка остаётся ОДНОЙ строкой, а не рассыпается на поля' {
        $text = Get-Content -Path (Join-Path $PSScriptRoot 'fixtures\winget_search_en.txt') -Raw -Encoding UTF8
        $one = ($text -split "`r?`n" | Select-Object -First 7) -join "`r`n"   # оставляем только строку 7-Zip
        $rows = @(ConvertTo-WingetRows -Text $one -Mode 'search')
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be '7zip.7zip'
        $rows[0] | Should -BeOfType [hashtable]
    }
    It 'через Where-Object фильтрация по Id находит именно одну строку, а не поля' {
        $text = Get-Content -Path (Join-Path $PSScriptRoot 'fixtures\winget_list_en.txt') -Raw -Encoding UTF8
        $rows = @(ConvertTo-WingetRows -Text $text -Mode 'list')
        $git = @($rows | Where-Object { $_.Id -eq 'Git.Git' })
        $git.Count | Should -Be 1
        $git[0].Available | Should -Be '2.44.0'
    }
}

Describe 'Build-InstallArgs' {
    It 'обычный пакет: --id и -e, тихая установка' {
        (Build-InstallArgs -Id '7zip.7zip' -Source 'winget' -Silent $true -ScopeIndex 0) -join ' ' |
            Should -Be 'install --id 7zip.7zip -e --accept-package-agreements --accept-source-agreements --disable-interactivity --silent'
    }
    It 'приложение Store: источник msstore' {
        (Build-InstallArgs -Id '9NNCB5BS59PH' -Source '' -Silent $false -ScopeIndex 0) -join ' ' |
            Should -Be 'install --id 9NNCB5BS59PH -e --source msstore --accept-package-agreements --accept-source-agreements --disable-interactivity'
    }
    It 'moniker без точки: без --id' {
        (Build-InstallArgs -Id 'starship' -Source '' -Silent $true -ScopeIndex 0) -join ' ' | Should -Not -Match '--id'
    }
    It 'область: для пользователя и для всех' {
        (Build-InstallArgs -Id 'Git.Git' -ScopeIndex 1) -join ' ' | Should -Match '--scope user'
        (Build-InstallArgs -Id 'Git.Git' -ScopeIndex 2) -join ' ' | Should -Match '--scope machine'
    }
    It 'возвращает массив строк' {
        $a = Build-InstallArgs -Id 'Git.Git'
        $a | Should -BeOfType [string]
        $a.Count | Should -BeGreaterThan 5
    }
}

Describe 'Test-IsStoreId' {
    It 'узнаёт идентификаторы Store' {
        Test-IsStoreId '9NNCB5BS59PH' | Should -BeTrue
        Test-IsStoreId '9PGCV4V3BK4W' | Should -BeTrue
    }
    It 'не принимает обычные ID' {
        Test-IsStoreId '7zip.7zip' | Should -BeFalse
        Test-IsStoreId 'starship' | Should -BeFalse
    }
}

Describe 'Get-InstallSummary' {
    It 'все коды 0: успех' {
        $s = Get-InstallSummary -Text 'ok' -Exits @(@{ Code = 0; File = 'winget.exe' }, @{ Code = 0; File = 'winget.exe' }) -Word 'Установка'
        $s.Level | Should -Be 'ok'
    }
    It 'код «обновлять нечего» не считается ошибкой' {
        $s = Get-InstallSummary -Text '' -Exits @(@{ Code = -1978335189; File = 'winget.exe' }) -Word 'Обновление'
        $s.Level | Should -Be 'ok'
    }
    It 'ошибка: предупреждение и подсказка из справочника' {
        $s = Get-InstallSummary -Text 'Installer failed 0x8A150011' -Exits @(@{ Code = -1978335215; File = 'winget.exe' }) -Word 'Установка'
        $s.Level | Should -Be 'warn'
        $s.Hints | Should -Match 'HASH'
    }
}
