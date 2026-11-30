# Статические проверки собранного dist\WinHelper.ps1.
BeforeAll {
    $script:Dist = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\WinHelper.ps1'
    $script:Src = Get-Content -Path $script:Dist -Raw -Encoding UTF8
}

Describe 'dist/WinHelper.ps1' {
    It 'существует и сохранён в UTF-8 с BOM' {
        Test-Path $script:Dist | Should -BeTrue
        $b = [System.IO.File]::ReadAllBytes($script:Dist)
        ('{0:X2} {1:X2} {2:X2}' -f $b[0], $b[1], $b[2]) | Should -Be 'EF BB BF'
    }
    It 'разбирается PowerShell без ошибок синтаксиса' {
        $t = $null; $e = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($script:Dist, [ref]$t, [ref]$e)
        @($e).Count | Should -Be 0 -Because ((@($e) | ForEach-Object { $_.Message + ' (строка ' + $_.Extent.StartLineNumber + ')' }) -join '; ')
    }
    It 'XAML - корректный XML' {
        $m = [regex]::Match($script:Src, '(?s)\$script:Xaml = @''\r?\n(.*?)\r?\n''@')
        $m.Success | Should -BeTrue
        { [xml]$m.Groups[1].Value } | Should -Not -Throw
    }
    It 'все элементы интерфейса из кода есть в XAML' {
        $m = [regex]::Match($script:Src, '(?s)\$script:Xaml = @''\r?\n(.*?)\r?\n''@')
        $names = @([regex]::Matches($m.Groups[1].Value, 'x:Name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        $refs = @([regex]::Matches($script:Src, '\$(?:script:UI|ui)\.([A-Za-z_]\w*)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $missing = @($refs | Where-Object { $names -notcontains $_ })
        $missing.Count | Should -Be 0 -Because ($missing -join ', ')
    }
    It 'x:Name не повторяются' {
        $m = [regex]::Match($script:Src, '(?s)\$script:Xaml = @''\r?\n(.*?)\r?\n''@')
        $names = @([regex]::Matches($m.Groups[1].Value, 'x:Name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        @($names | Group-Object | Where-Object { $_.Count -gt 1 }).Count | Should -Be 0
    }
    It 'код исполнителя разбирается без ошибок' {
        $m = [regex]::Match($script:Src, '(?s)\$script:WorkerCode = @''\r?\n(.*?)\r?\n''@')
        $m.Success | Should -BeTrue
        $t = $null; $e = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($m.Groups[1].Value, [ref]$t, [ref]$e)
        @($e).Count | Should -Be 0 -Because ((@($e) | ForEach-Object { $_.Message }) -join '; ')
    }
    It 'функции верхнего уровня не определены дважды (вторая молча затирает первую)' {
        $t = $null; $e = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Dist, [ref]$t, [ref]$e)
        $top = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent.Parent -eq $ast }, $true))
        $dup = @($top | Group-Object Name | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name + ' (строки ' + ((@($_.Group) | ForEach-Object { $_.Extent.StartLineNumber }) -join ', ') + ')' })
        $dup.Count | Should -Be 0 -Because ($dup -join '; ')
    }
    It 'ядро не зависит от интерфейса' {
        $core = Get-Content -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\10_core.ps1') -Raw -Encoding UTF8
        $core | Should -Not -Match '\$script:(UI|Window|Job|Timer)\b'
        $core | Should -Not -Match 'System\.Windows\.'
    }
}
