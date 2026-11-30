# Тесты предпросмотра команд ("Показать команды" на карточке действия) и режима "Пробный прогон".
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'src\10_core.ps1')
}

Describe 'Format-StepsPreview' {
    It 'шаг exe: показывает программу и аргументы в кавычках, если есть пробелы' {
        $steps = @(@{ Type = 'exe'; File = 'chkdsk.exe'; Args = @('C:', '/scan') })
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Be 'chkdsk.exe C: /scan'
    }
    It 'шаг exe с пробелом в аргументе берёт его в кавычки' {
        $steps = @(@{ Type = 'exe'; File = 'rundll32.exe'; Args = @('printui.dll,PrintUIEntry', '/k', '/n', 'Моя печать') })
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines[0] | Should -Match '"Моя печать"'
    }
    It 'шаг ps: показывает первую содержательную строку и число остальных' {
        $steps = @(@{ Type = 'ps'; Text = "`$x = 1`nWrite-Output 'готово'`nWrite-Output 'ещё'" })
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '^PowerShell: \$x = 1 \.\.\. \(ещё 2 строк\)$'
    }
    It 'шаг ps из одной строки - без "(ещё ... строк)"' {
        $steps = @(@{ Type = 'ps'; Text = "Get-Service Spooler" })
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines[0] | Should -Be 'PowerShell: Get-Service Spooler'
    }
    It 'шаг fn: явно помечает встроенную диагностику' {
        $steps = @(@{ Type = 'fn'; Text = 'Invoke-NetDiag' })
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines[0] | Should -Be 'Встроенная диагностика: Invoke-NetDiag'
    }
    It 'несколько шагов дают несколько строк в правильном порядке' {
        $steps = @(
            @{ Type = 'exe'; File = 'sfc.exe'; Args = @('/scannow') },
            @{ Type = 'fn'; Text = 'Invoke-QuickDiag' }
        )
        $lines = @(Format-StepsPreview -Steps $steps)
        $lines.Count | Should -Be 2
        $lines[0] | Should -Be 'sfc.exe /scannow'
        $lines[1] | Should -Be 'Встроенная диагностика: Invoke-QuickDiag'
    }
    It 'пустой список шагов даёт пустой список строк' {
        @(Format-StepsPreview -Steps @()).Count | Should -Be 0
    }
}

Describe 'ConvertTo-DryRunSteps' {
    It 'возвращает ровно один безопасный шаг типа ps' {
        $steps = @(@{ Type = 'exe'; File = 'sfc.exe'; Args = @('/scannow') })
        $dry = @(ConvertTo-DryRunSteps -Steps $steps)
        $dry.Count | Should -Be 1
        $dry[0].Type | Should -Be 'ps'
    }
    It 'текст предпросмотра попадает внутрь шага дословно' {
        $steps = @(@{ Type = 'exe'; File = 'chkdsk.exe'; Args = @('C:', '/scan') })
        $dry = @(ConvertTo-DryRunSteps -Steps $steps)
        $dry[0].Text | Should -Match 'chkdsk\.exe C: /scan'
        $dry[0].Text | Should -Match 'Пробный прогон'
    }
    It 'одинарные кавычки внутри предпросмотра экранируются, не ломая строку' {
        $steps = @(@{ Type = 'ps'; Text = "Write-Output 'O''Brien'" })
        $dry = @(ConvertTo-DryRunSteps -Steps $steps)
        # Сам сформированный код должен быть синтаксически корректным PowerShell.
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($dry[0].Text, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
    }
    It 'результат можно выполнить, и он ничего не делает, кроме печати строк' {
        $steps = @(@{ Type = 'exe'; File = 'format.com'; Args = @('C:', '/y') })  # опасная команда, но мы её НЕ выполняем
        $dry = @(ConvertTo-DryRunSteps -Steps $steps)
        $out = & ([scriptblock]::Create($dry[0].Text))
        ($out -join "`n") | Should -Match 'format\.com C: /y'
        ($out -join "`n") | Should -Match 'ничего не изменялось'
    }
}

Describe 'ConvertTo-ReportHtml' {
    It 'строит HTML с заголовком, метаданными и строками диагностики' {
        $checks = @(
            @{ Level = 'ok'; Title = 'Всё хорошо'; Details = 'Подробности' },
            @{ Level = 'bad'; Title = 'Беда'; Details = 'Что-то сломалось' }
        )
        $meta = New-Object System.Collections.Specialized.OrderedDictionary
        $meta.Add('Компьютер', 'TEST-PC')
        $html = ConvertTo-ReportHtml -Checks $checks -Meta $meta
        $html | Should -Match '<!doctype html>'
        $html | Should -Match 'Всё хорошо'
        $html | Should -Match 'Что-то сломалось'
        $html | Should -Match 'TEST-PC'
    }
    It 'экранирует специальные HTML-символы в заголовке и подробностях (защита от инъекции)' {
        $checks = @(@{ Level = 'warn'; Title = '<script>alert(1)</script>'; Details = 'A & B < C' })
        $html = ConvertTo-ReportHtml -Checks $checks -Meta $null
        $html | Should -Not -Match '<script>alert'
        $html | Should -Match '&lt;script&gt;'
        $html | Should -Match 'A &amp; B &lt; C'
    }
    It 'пустой список проверок не ломает функцию' {
        { ConvertTo-ReportHtml -Checks @() -Meta $null } | Should -Not -Throw
    }
    It 'результат - синтаксически корректный PowerShell-результат (функция не падает на реальных данных)' {
        $checks = @(@{ Level = 'ok'; Title = 'A'; Details = 'B' })
        $meta = New-Object System.Collections.Specialized.OrderedDictionary
        $meta.Add('Дата и время', '21.11.2026 12:00')
        $html = ConvertTo-ReportHtml -Checks $checks -Meta $meta
        $html | Should -Match '21\.11\.2026 12:00'
        ([regex]::Matches($html, '<html').Count) | Should -Be 1
        ([regex]::Matches($html, '</html>').Count) | Should -Be 1
    }
}

Describe 'ConvertTo-HotfixRows' {
    It 'разбирает строки, разделённые табуляцией' {
        $text = "Установленных обновлений: 2`r`nKB5034441`tОбновление для Windows`t15.01.2026`tNT AUTHORITY\SYSTEM`r`nKB5001716`tОбновление безопасности`t02.11.2025`tDESKTOP\admin"
        $rows = @(ConvertTo-HotfixRows -Text $text)
        $rows.Count | Should -Be 2
        $rows[0].KB | Should -Be 'KB5034441'
        $rows[0].InstalledBy | Should -Be 'NT AUTHORITY\SYSTEM'
        $rows[1].InstalledOn | Should -Be '02.11.2025'
    }
    It 'строка без табуляции (например, строка-счётчик) пропускается, а не ломает разбор' {
        $rows = @(ConvertTo-HotfixRows -Text "Установленных обновлений: 0")
        $rows.Count | Should -Be 0
    }
    It 'пустой текст даёт пустой список' {
        @(ConvertTo-HotfixRows -Text '').Count | Should -Be 0
    }
    It 'лишние пробелы вокруг полей обрезаются' {
        $rows = @(ConvertTo-HotfixRows -Text "  KB123  `t  Описание  `t  01.01.2026  `t  SYSTEM  ")
        $rows[0].KB | Should -Be 'KB123'
        $rows[0].Description | Should -Be 'Описание'
    }
}
