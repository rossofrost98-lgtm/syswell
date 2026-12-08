# ------------------------------------------------------------------------------------
#  Данные из документа (справочник ошибок, команды Win+R, каталог winget)
# ------------------------------------------------------------------------------------
# Базы берём из Supernova.dat (см. 00b_loader.ps1), а не из встроенного текста - чтобы антивирус не блокировал скрипт.
# Ускорение запуска: разбор JSON и таблицы готовятся в отдельном потоке, пока строится окно (XAML).
# Результат забирает Wait-SwData перед первым использованием (начало 63_ui_tabs.ps1).
function Wait-SwData {
    if ($script:SwDataReady) { return }
    $script:SwDataReady = $true
    $o = $null
    if ($script:SwDataPs) {
        try { $o = @($script:SwDataPs.EndInvoke($script:SwDataH))[0]; if ($null -ne $o) { $o = $o.PSObject.BaseObject } } catch { $o = $null }
        try { $script:SwDataPs.Dispose() } catch {}
        $script:SwDataPs = $null
    }
    # Поток не запускался или упал: то же самое прямо здесь.
    if (-not ($o -is [hashtable]) -or $null -eq $o.dtCatalog) { $o = & $script:SwDataLoad (Get-SwAsset 'ErrorDb') (Get-SwAsset 'WinRDb') (Get-SwAsset 'AppDb') }
    $script:ErrorDb = $o.ErrorDb; $script:WinRDb = $o.WinRDb; $script:AppDb = $o.AppDb
    $script:dtErr = $o.dtErr; $script:dtWinR = $o.dtWinR; $script:dtCatalog = $o.dtCatalog
    Initialize-ErrorIndex -ErrorDb $script:ErrorDb
}
Mark-Boot '20'
