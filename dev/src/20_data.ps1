# ------------------------------------------------------------------------------------
#  Данные из документа (справочник ошибок, команды Win+R, каталог winget)
# ------------------------------------------------------------------------------------
# Базы берём из Supernova.dat (см. 00b_loader.ps1), а не из встроенного текста - чтобы антивирус не блокировал скрипт.
# Ускорение запуска: разбор JSON и таблицы готовятся в отдельном потоке, пока строится окно (XAML).
# Результат забирает Wait-SwData перед первым использованием (начало 63_ui_tabs.ps1).
$script:SwDataLoad = {
    param($jErr, $jWinR, $jApp)
    $o = @{ ErrorDb = @(); WinRDb = @(); AppDb = @() }
    # Без @(...): в Windows PowerShell 5.1 ConvertFrom-Json отдаёт массив одним объектом.
    if ($jErr) { $o.ErrorDb = $jErr | ConvertFrom-Json }
    if ($jWinR) { $o.WinRDb = $jWinR | ConvertFrom-Json }
    if ($jApp) { $o.AppDb = $jApp | ConvertFrom-Json }
    # Строки добавляются массивом значений (порядок колонок как ниже) - это в разы быстрее, чем NewRow по полям.
    $t = New-Object System.Data.DataTable
    foreach ($n in 'Group', 'Code', 'Meaning', 'Action') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.ErrorDb) { [void]$t.Rows.Add([object[]]@([string]$r.g, [string]$r.c, [string]$r.m, [string]$r.a)) }
    $t.EndLoadData(); $o.dtErr = $t

    $t = New-Object System.Data.DataTable
    foreach ($n in 'Group', 'Command', 'Description', 'Can') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.WinRDb) {
        $cmd = [string]$r.c
        $can = 'Y'
        if ($cmd -match '<' -or $cmd -match ',\s' -or $cmd -match '^verifier' -or $cmd -match '\$') { $can = 'N' }
        if ($cmd -match '^(calc|msdt)' -and $cmd -match ',') { $can = 'N' }
        [void]$t.Rows.Add([object[]]@([string]$r.g, $cmd, [string]$r.d, $can))
    }
    $t.EndLoadData(); $o.dtWinR = $t

    $t = New-Object System.Data.DataTable
    [void]$t.Columns.Add('Sel', [bool])
    foreach ($n in 'Category', 'Id', 'Name') { [void]$t.Columns.Add($n, [string]) }
    $t.BeginLoadData()
    foreach ($r in $o.AppDb) { [void]$t.Rows.Add([object[]]@($false, [string]$r.k, [string]$r.i, [string]$r.n)) }
    $t.EndLoadData(); $o.dtCatalog = $t
    return $o
}
$script:ErrorDb = @(); $script:WinRDb = @(); $script:AppDb = @()
$script:SwDataPs = $null; $script:SwDataH = $null; $script:SwDataReady = $false
# Фоновые режимы (сетевое задание, значок у часов, проверка по расписанию, удаление) окна не строят: им поток не нужен.
if (-not ($RemoteJob -or $ScheduledCheck -or $Tray -or $Uninstall)) {
    try {
        $script:SwDataPs = [powershell]::Create()
        [void]$script:SwDataPs.AddScript([string]$script:SwDataLoad).AddArgument((Get-SwAsset 'ErrorDb')).AddArgument((Get-SwAsset 'WinRDb')).AddArgument((Get-SwAsset 'AppDb'))
        $script:SwDataH = $script:SwDataPs.BeginInvoke()
    } catch { $script:SwDataPs = $null }
}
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
