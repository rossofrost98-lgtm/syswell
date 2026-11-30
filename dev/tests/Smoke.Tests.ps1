# Дымовой тест: приложение загружается, XAML создаётся, проверка целостности проходит (-SelfTest).
Describe 'Самопроверка приложения' -Tag 'Smoke', 'Windows' {
    It 'WinHelper.ps1 -SelfTest завершается кодом 0' {
        $dist = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\WinHelper.ps1'
        $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File $dist -SelfTest 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -Match 'SelfTest OK'
    }
}
