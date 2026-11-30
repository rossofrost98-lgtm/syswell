# Шифрование секретов в настройках (токен Telegram, сетевой пароль, пароль PXE).
# Функции берутся из собранного dist\WinHelper.ps1, чтобы проверять ровно то, что попадёт в программу.
BeforeAll {
    $dist = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\WinHelper.ps1'
    $t = $null; $e = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($dist, [ref]$t, [ref]$e)
    foreach ($n in 'Protect-Secret', 'Unprotect-Secret', 'Protect-Text') {
        $f = @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n -and $x.Parent.Parent -eq $ast }, $true))
        if ($f.Count -ne 1) { throw ('функция ' + $n + ' найдена ' + $f.Count + ' раз(а)') }
        . ([scriptblock]::Create($f[0].Extent.Text))
    }
}

Describe 'Protect-Secret / Unprotect-Secret' {
    It 'пустое значение остаётся пустым' {
        Protect-Secret '' | Should -Be ''
        Unprotect-Secret '' | Should -Be ''
    }
    It 'значение, сохранённое открытым текстом (старые настройки 2.0 beta), читается как есть' {
        Unprotect-Secret '123456:AAbbCCdd-EeFf' | Should -Be '123456:AAbbCCdd-EeFf'
    }
    It 'нерасшифровываемая строка DPAPI (другой пользователь или ПК) не выдаётся за токен' -Tag 'Windows' {
        Unprotect-Secret ('01000000d08c9ddf0115d1118c7a00c04fc297eb' * 4) | Should -Be ''
    }
    It 'шифрует и расшифровывает обратно, не оставляя текст открытым' -Tag 'Windows' {
        $enc = Protect-Secret '123456:AAbbCCdd-EeFf'
        $enc | Should -Not -Match 'AAbbCCdd'
        $enc | Should -Match '^[0-9a-fA-F]{64,}$'
        Unprotect-Secret $enc | Should -Be '123456:AAbbCCdd-EeFf'
    }
    It 'обезличивание логов (Protect-Text) - отдельная функция и не шифрует' {
        Protect-Text 'abc' | Should -Be 'abc'
    }
}
