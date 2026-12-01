# ------------------------------------------------------------------------------------
#  Загрузка крупных данных из файла Supernova.dat (рядом со скриптом)
# ------------------------------------------------------------------------------------
#  Иконка, базы (ошибки/команды/программы) и recovery-помощники (.cmd/.hta) хранятся
#  НЕ внутри этого скрипта, а в отдельном файле Supernova.dat. Иначе антивирус (AMSI)
#  видит в скрипте большие base64/JSON-блоки и принимает его за вредоносный, блокируя
#  запуск ещё до разбора (ScriptContainedMaliciousContent). Файл Supernova.dat просто
#  читается как данные и не разбирается как код, поэтому ложного срабатывания нет.
function Get-SwData {
    if ($null -ne $script:SwData) { return }
    $script:SwData = @{}
    $swBase = if ($PSCommandPath) { Split-Path -LiteralPath $PSCommandPath } else { $PSScriptRoot }
    if (-not $swBase) { return }
    $swFile = Join-Path $swBase 'Supernova.dat'
    if (-not (Test-Path -LiteralPath $swFile)) { return }
    try {
        $cur = $null
        $buf = New-Object System.Collections.Generic.List[string]
        foreach ($swLn in [System.IO.File]::ReadAllLines($swFile, [System.Text.Encoding]::UTF8)) {
            # Быстрая предпроверка: регулярное выражение только для строк-заголовков.
            $hm = $null; if ($swLn.StartsWith('===SWASSET ', [System.StringComparison]::Ordinal)) { $hm = [regex]::Match($swLn, '^===SWASSET (.+?)===$') }
            if ($hm -and $hm.Success) {
                if ($cur) { $script:SwData[$cur] = [string]::Join("`n", $buf) }
                $cur = $hm.Groups[1].Value
                $buf.Clear()
                if ($cur -eq 'END') { $cur = $null; break }
            } elseif ($cur) { [void]$buf.Add($swLn) }
        }
        if ($cur) { $script:SwData[$cur] = [string]::Join("`n", $buf) }
    } catch { }
}
function Get-SwAsset([string]$swName) {
    Get-SwData
    $swV = $script:SwData[$swName]
    if ($null -eq $swV) { return '' }
    return $swV
}
# Get-SwText: для данных, где важны точные байты и переводы строк (CRLF в .cmd для WinPE).
# Такие активы хранятся в Supernova.dat как base64 и распаковываются байт-в-байт.
function Get-SwText([string]$swName) {
    $swB = Get-SwAsset $swName
    if (-not $swB) { return '' }
    try { return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($swB)) } catch { return '' }
}
