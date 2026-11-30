# Тесты вердиктов: образцы вывода SFC, DISM, CHKDSK и др. на русском и английском.
# Образцы лежат в fixtures\verdict_cases.json; настоящие образцы с вашей Windows добавляет Capture-Fixtures.ps1.
BeforeDiscovery {
    $raw = Get-Content -Path (Join-Path $PSScriptRoot 'fixtures\verdict_cases.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $cases = @($raw | ForEach-Object {
        @{ name = $_.name; id = $_.id; text = $_.text; level = $_.level; admin = [bool]$_.admin; code = $_.code }
    })
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
}

Describe 'Get-Verdict: образцы вывода (ru/en)' {
    It '<name>' -ForEach $cases {
        $exits = @()
        if ($null -ne $code) { $exits = @(@{ Code = [int]$code; File = 'x.exe' }) }
        $v = Get-Verdict -id $id -text $text -exits $exits -IsAdmin $admin
        $v.Level | Should -Be $level
        $v.Text | Should -Not -BeNullOrEmpty
    }
}

Describe 'Get-Verdict: подсказки по смыслу' {
    It 'для SFC «не исправлено» предлагает DISM' {
        $v = Get-Verdict -id 'sfc' -text 'Windows Resource Protection found corrupt files but was unable to fix some of them.' -exits @()
        $v.Text | Should -Match 'DISM'
    }
    It 'без прав администратора говорит про права' {
        $v = Get-Verdict -id 'dns-flush' -text 'Access is denied.' -exits @() -IsAdmin $false
        $v.Text | Should -Match 'администратор'
    }
}
