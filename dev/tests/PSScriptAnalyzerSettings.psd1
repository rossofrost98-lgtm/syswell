@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSAvoidUsingWriteHost',                     # Write-Host только в режиме -SelfTest и в утилитах
        'PSUseApprovedVerbs',                        # внутренние функции (Fill-, Need-, Apply-, Tick-)
        'PSUseSingularNouns',
        'PSAvoidUsingEmptyCatchBlock',               # намеренно: сбой второстепенной операции не должен ронять окно
        'PSUseShouldProcessForStateChangingFunctions',
        'PSAvoidGlobalVars',                         # исполнитель использует $global:Worst в отдельном runspace
        'PSUseDeclaredVarsMoreThanAssignments',      # ложные срабатывания в обработчиках событий WPF
        'PSReviewUnusedParameter',                   # параметры обработчиков ($s, $e)
        'PSAvoidUsingInvokeExpression',
        'PSAvoidOverwritingBuiltInCmdlets',
        'PSUseBOMForUnicodeEncodedFile',             # BOM добавляет сборка dist, а в src файлы без BOM
        'PSAvoidUsingConvertToSecureStringWithPlainText', # намеренно: пароль из поля ввода -> DPAPI (Protect-Secret), New-LocalUser, Import-PfxCertificate
        'PSAvoidUsingComputerNameHardcoded'          # намеренно: проверка интернета через Test-Connection 1.1.1.1
    )
    Rules        = @{
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1')                 # приложение должно работать в Windows PowerShell 5.1
        }
    }
}
