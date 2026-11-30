# ------------------------------------------------------------------------------------
#  Данные из документа (справочник ошибок, команды Win+R, каталог winget)
# ------------------------------------------------------------------------------------
$script:ErrorDb = @'
__ERRORDB__
'@ | ConvertFrom-Json

$script:WinRDb = @'
__WINRDB__
'@ | ConvertFrom-Json

$script:AppDb = @'
__APPDB__
'@ | ConvertFrom-Json


$script:dtErr = New-DT -Names @('Group', 'Code', 'Meaning', 'Action')
# Строки добавляются массивом значений (порядок как в New-DT) - это в разы быстрее, чем NewRow по полям.
$script:dtErr.BeginLoadData()
foreach ($r in $script:ErrorDb) {
    [void]$script:dtErr.Rows.Add([object[]]@([string]$r.g, [string]$r.c, [string]$r.m, [string]$r.a))
}
$script:dtErr.EndLoadData()

$script:dtWinR = New-DT -Names @('Group', 'Command', 'Description', 'Can')
$script:dtWinR.BeginLoadData()
foreach ($r in $script:WinRDb) {
    $cmd = [string]$r.c
    $can = 'Y'
    if ($cmd -match '<' -or $cmd -match ',\s' -or $cmd -match '^verifier' -or $cmd -match '\$') { $can = 'N' }
    if ($cmd -match '^(calc|msdt)' -and $cmd -match ',') { $can = 'N' }
    [void]$script:dtWinR.Rows.Add([object[]]@([string]$r.g, $cmd, [string]$r.d, $can))
}
$script:dtWinR.EndLoadData()

$script:dtCatalog = New-DT -Names @('Sel', 'Category', 'Id', 'Name') -Bools @('Sel')
$script:dtCatalog.BeginLoadData()
foreach ($r in $script:AppDb) {
    [void]$script:dtCatalog.Rows.Add([object[]]@($false, [string]$r.k, [string]$r.i, [string]$r.n))
}
$script:dtCatalog.EndLoadData()


Initialize-ErrorIndex -ErrorDb $script:ErrorDb
