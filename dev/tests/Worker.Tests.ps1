# Тесты исполнителя (только Windows). Сетевые функции и командлеты принтеров подменяются (Mock),
# поэтому проверяется логика решений, а не конкретная сеть или принтер.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $code = Get-Content -Path (Join-Path $script:Root 'src\40_worker.ps1') -Raw -Encoding UTF8
    $idx = $code.IndexOf('# ===== MAIN LOOP =====')
    $funcs = $code.Substring(0, $idx) -replace '(?m)^param\(.*\)\s*\r?$', ''
    $script:Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $script:Cancel = @{ Stop = $false }
    $script:IsAdmin = $true
    . ([scriptblock]::Create($funcs))
    function Get-Emitted {
        $items = New-Object System.Collections.ArrayList
        $x = $null
        while ($script:Queue.TryDequeue([ref]$x)) { [void]$items.Add($x) }
        return $items.ToArray()
    }
}

Describe 'Undo' -Tag 'Windows' {
    BeforeEach { [void](Get-Emitted) }
    It 'отправляет код отмены с меткой @@UNDO|' {
        Undo "Set-Service -Name Spooler -StartupType Automatic"
        $out = @(Get-Emitted)
        $out.Count | Should -Be 1
        $out[0] | Should -Be '@@UNDO|Set-Service -Name Spooler -StartupType Automatic'
    }
    It 'сохраняет собственные "|" внутри кода отмены (не режет его, в отличие от @@CHECK/@@VERDICT)' {
        Undo "Get-Service | Where-Object { `$_.Name -eq 'Spooler' }"
        $out = @(Get-Emitted)
        $out[0] | Should -Be "@@UNDO|Get-Service | Where-Object { `$_.Name -eq 'Spooler' }"
    }
    It 'пустой или пробельный код отмены не отправляется вовсе' {
        Undo ''
        Undo '   '
        Undo $null
        @(Get-Emitted).Count | Should -Be 0
    }
}

Describe 'Set-OemConsole' -Tag 'Windows' {
    It 'меняет [Console]::OutputEncoding на кодовую страницу OEM и не падает' {
        $before = [Console]::OutputEncoding
        { Set-OemConsole } | Should -Not -Throw
        [Console]::OutputEncoding.CodePage | Should -Be ([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        [Console]::OutputEncoding = $before
    }
}

Describe 'Run-Exe' -Tag 'Windows' {
    BeforeEach { [void](Get-Emitted) }
    It 'передаёт вывод программы и код завершения' {
        Run-Exe 'cmd.exe' @('/c', 'echo', 'hello') 'oem'
        $out = @(Get-Emitted)
        $out | Should -Contain 'hello'
        @($out | Where-Object { $_ -like '@@EXIT|0|*' }).Count | Should -Be 1
    }
    It 'не засоряет журнал частыми обновлениями процентов' {
        Run-Exe 'cmd.exe' @('/c', 'echo 10% & echo 11% & echo 25%') 'oem'
        $out = @(Get-Emitted)
        $out | Should -Contain '10%'
        $out | Should -Contain '25%'
        $out | Should -Not -Contain '11%'
    }
    It 'отбрасывает символы «вращающегося индикатора»' {
        Run-Exe 'cmd.exe' @('/c', 'echo - & echo real') 'oem'
        $out = @(Get-Emitted)
        $out | Should -Contain 'real'
        $out | Should -Not -Contain '-'
    }
    It 'возвращает ненулевой код завершения программы' {
        Run-Exe 'cmd.exe' @('/c', 'exit 3') 'oem'
        @(Get-Emitted | Where-Object { $_ -like '@@EXIT|3|*' }).Count | Should -Be 1
    }
}

Describe 'Invoke-NetDiag' -Tag 'Windows' {
    BeforeEach { [void](Get-Emitted); $global:Worst = 0 }
    It 'нет активного адаптера: вердикт bad' {
        Mock Get-NetAdapter { @() }
        Invoke-NetDiag
        @(Get-Emitted | Where-Object { $_ -like '@@VERDICT|bad|*' }).Count | Should -Be 1
    }
    It 'роутер не отвечает: вердикт bad про роутер' {
        Mock Get-NetAdapter { @([pscustomobject]@{ Name = 'Ethernet'; Status = 'Up' }) }
        Mock Get-NetIPConfiguration { @([pscustomobject]@{ IPv4DefaultGateway = [pscustomobject]@{ NextHop = '10.0.0.1' } }) }
        Mock Get-NetIPAddress { @() }
        Mock Test-Ping { $false }
        Mock Test-Tcp { $false }
        Invoke-NetDiag
        $v = @(Get-Emitted | Where-Object { $_ -like '@@VERDICT|*' })
        $v.Count | Should -Be 1
        $v[0] | Should -Match '^@@VERDICT\|bad\|'
        $v[0] | Should -Match 'роутер'
    }
}

Describe 'Invoke-PrinterDiag' -Tag 'Windows' {
    BeforeEach { [void](Get-Emitted); $global:Worst = 0 }
    It 'служба печати остановлена: bad' {
        Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
        Invoke-PrinterDiag 'Test'
        @(Get-Emitted | Where-Object { $_ -like '@@VERDICT|bad|*' }).Count | Should -Be 1
    }
    It 'принтер не найден: bad' {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Get-Printer { $null }
        Invoke-PrinterDiag 'Nope'
        @(Get-Emitted | Where-Object { $_ -like '@@VERDICT|bad|*' }).Count | Should -Be 1
    }
    It 'Offline на порту WSD: рекомендует порт TCP/IP' {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Get-Printer { [pscustomobject]@{ Name = 'P'; PrinterStatus = 'Offline'; PortName = 'WSD-1234'; DriverName = 'Drv' } }
        Mock Get-PrinterPort { $null }
        Mock Get-PrintJob { @() }
        Mock Get-WinEvent { @() }
        Invoke-PrinterDiag 'P'
        $v = @(Get-Emitted | Where-Object { $_ -like '@@VERDICT|*' })
        $v.Count | Should -Be 1
        $v[0] | Should -Match 'TCP/IP'
    }
}
