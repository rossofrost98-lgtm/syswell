# ------------------------------------------------------------------------------------
#  Тема (тёмная / светлая) и язык интерфейса (RU / KZ / EN): применяются к окну до его загрузки
# ------------------------------------------------------------------------------------
$script:UiCfg = Get-Cfg
$script:Theme = [string]$script:UiCfg['Theme']
# «Как в Windows»: берём тёмную или светлую из настроек Windows (Персонализация > Цвета).
if ($script:Theme -eq 'system') { $script:Theme = 'dark'; try { if ((Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop).AppsUseLightTheme -eq 1) { $script:Theme = 'light' } } catch {} }
if ($script:Theme -ne 'light') { $script:Theme = 'dark' }
# Режим высокой контрастности Windows: системные цвета, без фона и анимаций (SUPERNOVA_HC=1 включает для проверки).
$script:HighContrast = [bool][System.Windows.SystemParameters]::HighContrast -or $env:SUPERNOVA_HC -eq '1'
# Фон: Mica (по умолчанию, Windows 11 22H2 и новее), живая «туманность» или строгий (неподвижный градиент).
$script:Bg = [string]$script:UiCfg['Bg']
if (-not $script:Bg) { $script:Bg = 'mica' }
if ($script:Bg -eq 'mica' -and [Environment]::OSVersion.Version.Build -lt 22621) { $script:Bg = 'plain' }
# Значки плиток: обычные (по умолчанию, спокойные, одного цвета) или цветные (по смыслу).
$script:IconsPlain = ([string]$script:UiCfg['Icons'] -ne 'color')
$script:Mica = (-not $script:HighContrast) -and $script:Bg -eq 'mica' -and [Environment]::OSVersion.Version.Build -ge 22621
$script:BgPlain = $script:HighContrast -or $script:Bg -in 'plain', 'mica'
$script:Lang = [string]$script:UiCfg['Lang']; if ($script:Lang -notin 'en', 'kk') { $script:Lang = 'ru' }
$script:LightMap = New-Object 'System.Collections.Generic.Dictionary[string,string]'
foreach ($pair in @(
    '#000000=#F3F6F4', '#050706=#E8EEEA', '#0B0E0D=#F7FAF8', '#111513=#FFFFFF', '#0D1210=#F3F7F4', '#111A15=#FFFFFF',
    '#16201B=#E3EBE6', '#0F1A14=#E1EDE6', '#0F2A1B=#D3EFDF', '#1D4A31=#9AD3B1', '#1E2622=#D2DCD6', '#1A211D=#DAE3DD',
    '#2A3530=#C3CFC8', '#E6EFEA=#13201A', '#CFE9DA=#1B3427', '#8C9A93=#56655E', '#A9B8B0=#4A5952', '#B5C2BB=#47564F',
    '#C9D4CE=#3B4942', '#7E8C85=#65736C', '#6E7C75=#66746D', '#3DDC84=#138A4A', '#4BE38A=#17944F', '#F87171=#C62828',
    '#F5A524=#A86400', '#241806=#FFF2D9', '#5C3A0E=#E5C285', '#F5C27A=#7A4800', '#0D1A20=#E8F5EE', '#0C1A12=#E1F2E8',
    '#2A0F0F=#FDEAEA', '#0C1F14=#E1F2E8', '#A3E635=#5E8F0A', '#22D3EE=#0E8FA6', '#38BDF8=#0B7FB8', '#0EA5E9=#0B7FB8')) {
    $kv = $pair.Split('='); $script:LightMap[$kv[0]] = $kv[1]
}
# Дизайн 2026, светлая тема: серо-зелёный фон окна, белые стеклянные карточки и меню.
foreach ($pair in @('#040A09=#E3EAE7', '#071311=#E9F0ED', '#030706=#DFE7E3', '#102521=#FFFFFF', '#0A1714=#FAFCFB', '#0C1A17=#FFFFFF', '#081110=#FAFCFB', '#123826=#E6F5EC', '#0A1D15=#F2FAF5')) {
    $kv = $pair.Split('='); $script:LightMap[$kv[0]] = $kv[1]
}
# Светлая тема, стекло: карточки и меню полупрозрачные белые, сквозь них виден фон (точное совпадение #AARRGGBB).
$script:LightMapA = @{ '#B8102521' = '#8CFFFFFF'; '#A60A1714' = '#70FAFCFB'; '#C80C1A17' = '#94FFFFFF'; '#C8081110' = '#78FAFCFB'; '#4D0A1714' = '#52FFFFFF' }
# Светлая тема для цветов, которых нет в таблице (дизайн 2026, в том числе полупрозрачные #AARRGGBB):
# тёмные фоны становятся светлыми, светлый текст - тёмным, яркие акценты остаются как есть.
function Convert-HueToRgb([double]$p, [double]$q, [double]$t) {
    if ($t -lt 0.0) { $t = $t + 1.0 }
    if ($t -gt 1.0) { $t = $t - 1.0 }
    if ($t -lt (1.0 / 6.0)) { return ($p + ($q - $p) * 6.0 * $t) }
    if ($t -lt 0.5) { return $q }
    if ($t -lt (2.0 / 3.0)) { return ($p + ($q - $p) * ((2.0 / 3.0) - $t) * 6.0) }
    return $p
}
function Convert-ToLightColor([string]$rgb) {
    $r = [Convert]::ToInt32($rgb.Substring(0, 2), 16) / 255.0; $g = [Convert]::ToInt32($rgb.Substring(2, 2), 16) / 255.0; $b = [Convert]::ToInt32($rgb.Substring(4, 2), 16) / 255.0
    $mx = [Math]::Max($r, [Math]::Max($g, $b)); $mn = [Math]::Min($r, [Math]::Min($g, $b)); $l = ($mx + $mn) / 2
    $h = 0.0; $s = 0.0
    if ($mx -ne $mn) {
        $d = $mx - $mn; $s = $(if ($l -gt 0.5) { $d / (2 - $mx - $mn) } else { $d / ($mx + $mn) })
        if ($mx -eq $r) { $h = ($g - $b) / $d + $(if ($g -lt $b) { 6 } else { 0 }) } elseif ($mx -eq $g) { $h = ($b - $r) / $d + 2 } else { $h = ($r - $g) / $d + 4 }
        $h = $h / 6
    }
    if ($l -lt 0.36) { $l = 0.985 - $l * 0.55; $s = [Math]::Min($s, 0.35) }
    elseif ($l -gt 0.84 -or ($l -gt 0.62 -and $s -lt 0.45)) { $l = [Math]::Max(0.10, 1.04 - $l); $s = [Math]::Min($s, 0.3) }
    elseif ($s -ge 0.45) { $l = [Math]::Max(0.30, [Math]::Min(0.42, $l - 0.12)); $s = [Math]::Min($s, 0.62) }
    else { return $rgb }
    $q = $(if ($l -lt 0.5) { $l * (1 + $s) } else { $l + $s - $l * $s }); $p = 2 * $l - $q
    $o = @((Convert-HueToRgb $p $q ($h + (1.0 / 3.0))), (Convert-HueToRgb $p $q $h), (Convert-HueToRgb $p $q ($h - (1.0 / 3.0))))
    $o = foreach ($c0 in $o) { [int][Math]::Round(255.0 * [Math]::Max(0.0, [Math]::Min(1.0, [double]$c0))) }
    return ('{0:X2}{1:X2}{2:X2}' -f $o[0], $o[1], $o[2])
}
# Цвета прежних версий, которых нет в таблице, в светлой теме не меняются (как раньше).
foreach ($c0 in @('#030504', '#03140B', '#0B7A3B', '#0B7FB8', '#0E8FA6', '#0F1412', '#13201A', '#138A4A', '#15803D', '#17944F', '#1B3427', '#1E3A2A', '#1F2A44', '#1F9D55', '#1FBF64', '#1FBF68', '#22C55E', '#2BB866', '#2E7D32', '#3B4942', '#47564F', '#4A5952', '#56655E', '#5E6E66', '#5E8F0A', '#65736C', '#66746D', '#6B7488', '#6F8A7C', '#7A4800', '#7F9A8B', '#9AD3B1', '#9FB5A8', '#A86400', '#C0392B', '#C2410C', '#C3CFC8', '#C55A11', '#C62828', '#C9D6CF', '#D2DCD6', '#D3EFDF', '#D9534A', '#D9F7E5', '#DAE3DD', '#DDE3EE', '#E1EDE6', '#E1F2E8', '#E3EBE6', '#E5484D', '#E5C285', '#E8EEEA', '#E8F5EE', '#EEF1F6', '#F3F5F9', '#F3F6F4', '#F3F7F4', '#F7FAF8', '#FDEAEA', '#FFF2D9', '#FFFFFF')) { if (-not $script:LightMap.ContainsKey($c0)) { $script:LightMap[$c0] = $c0 } }
# Цвет в режиме высокой контрастности: зависит от того, где он используется (текст, фон, рамка).
function Get-HcColor([string]$hex, [string]$role = '') {
    $a = 255; $rgb = $hex.Substring(1)
    if ($rgb.Length -eq 8) { $a = [Convert]::ToInt32($rgb.Substring(0, 2), 16); $rgb = $rgb.Substring(2) }
    $r = [Convert]::ToInt32($rgb.Substring(0, 2), 16) / 255.0; $g = [Convert]::ToInt32($rgb.Substring(2, 2), 16) / 255.0; $b = [Convert]::ToInt32($rgb.Substring(4, 2), 16) / 255.0
    $mx = [Math]::Max($r, [Math]::Max($g, $b)); $mn = [Math]::Min($r, [Math]::Min($g, $b)); $l = ($mx + $mn) / 2
    $s = 0.0; if ($mx -ne $mn) { $s = ($mx - $mn) / $(if ($l -gt 0.5) { 2 - $mx - $mn } else { $mx + $mn }) }
    $accent = $s -ge 0.45 -and $l -ge 0.25
    $sc = [System.Windows.SystemColors]
    if ($role -eq 'Stroke' -and $a -lt 64) { return '#00' + $sc::WindowColor.ToString().Substring(3) }
    if ($role -match 'Border|Stroke') { if ($a -eq 0) { return $hex }; return $sc::WindowTextColor.ToString() }
    if ($role -eq 'Foreground') { if ($l -lt 0.25) { return $sc::HighlightTextColor.ToString() }; return $sc::WindowTextColor.ToString() }
    # Полупрозрачные подсветки и стекло убираем совсем.
    if ($a -lt 64) { return '#00' + $sc::WindowColor.ToString().Substring(3) }
    if ($accent) { return $sc::HighlightColor.ToString() }
    if ($l -lt 0.36) { return $sc::WindowColor.ToString() }
    return $sc::WindowTextColor.ToString()
}
function Convert-XamlHighContrast([string]$xaml) {
    $ev = [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups['pre'].Value + (Get-HcColor $m.Groups['hex'].Value $m.Groups['role'].Value) + '"' }
    # Рамки-градиенты почти прозрачны: заменяем сплошной кистью. Белый текст стоит на акцентных кнопках.
    $xaml = [regex]::Replace($xaml, '(?s)<LinearGradientBrush x:Key="(\w*Border\w*)".*?</LinearGradientBrush>', '<SolidColorBrush x:Key="$1" Color="#FFFFFF"/>')
    $xaml = $xaml -replace '(Foreground(?:" Value)?=")White"', '${1}#000000"'
    # Один проход: иначе уже подставленный системный цвет заменится ещё раз.
    $rx = '(?<pre>(?:Property="(?<role>\w+)"\s+Value|x:Key="(?<role>\w+)"\s+Color|\b(?<role>Foreground|Background|BorderBrush|Stroke|Fill|Color|CaretBrush))=")(?<hex>#(?:[0-9A-Fa-f]{2})?[0-9A-Fa-f]{6})"'
    return [regex]::Replace($xaml, $rx, $ev)
}
function Get-ThemeColor([string]$hex) {
    if ($script:HighContrast) { return (Get-HcColor $hex) }
    if ($script:Theme -eq 'light') {
        $k = $hex.ToUpperInvariant()
        if ($script:LightMapA.ContainsKey($k)) { return $script:LightMapA[$k] }
        if ($k.Length -eq 9) {
            $rgb = '#' + $k.Substring(3)
            if ($script:LightMap.ContainsKey($rgb)) { return '#' + $k.Substring(1, 2) + $script:LightMap[$rgb].Substring(1) }
            return '#' + $k.Substring(1, 2) + (Convert-ToLightColor $k.Substring(3))
        }
        if ($script:LightMap.ContainsKey($k)) { return $script:LightMap[$k] }
        if ($k.Length -eq 7) { return '#' + (Convert-ToLightColor $k.Substring(1)) }
    }
    return $hex
}
if ($script:HighContrast) {
    $script:Xaml = Convert-XamlHighContrast $script:Xaml
} elseif ($script:Theme -eq 'light') {
    $script:Xaml = [regex]::Replace($script:Xaml, '#(?:[0-9A-Fa-f]{2})?[0-9A-Fa-f]{6}\b', [System.Text.RegularExpressions.MatchEvaluator] { param($m) Get-ThemeColor $m.Value })
}
# Раздел словаря переводов (например 'kk' или 'actions_en') копируется в словарь $to (ключ -> значение).
# Ускорение: JavaScriptSerializer разбирает lang.json в разы быстрее, чем ConvertFrom-Json в Windows PowerShell 5.1
# (тот превращает каждую строку в объект PowerShell). Если его нет (PowerShell 7), берём ConvertFrom-Json.
$script:LangDict = $null
function Copy-LangSection([string]$name, $to) {
    if ($null -eq $script:LangDict) {
        $script:LangDict = $false
        try {
            Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
            $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $js.MaxJsonLength = [int]::MaxValue
            $d = $js.DeserializeObject([string]$script:LangJson)
            if ($d -is [System.Collections.IDictionary]) { $script:LangDict = $d }
        } catch { $script:LangDict = $false }
    }
    if ($script:LangDict -is [System.Collections.IDictionary]) {
        if ($script:LangDict.ContainsKey($name) -and $script:LangDict[$name] -is [System.Collections.IDictionary]) {
            foreach ($kv in $script:LangDict[$name].GetEnumerator()) { $to[$kv.Key] = $kv.Value }
        }
        return
    }
    try {
        if (-not $script:LangObj) { $script:LangObj = $script:LangJson | ConvertFrom-Json }
        $sec = $script:LangObj.$name
        if ($sec) { foreach ($p in $sec.PSObject.Properties) { $to[$p.Name] = $p.Value } }
    } catch {}
}
$script:Tr = New-Object 'System.Collections.Generic.Dictionary[string,string]'
if ($script:Lang -ne 'ru') {
    try { Copy-LangSection $script:Lang $script:Tr } catch {}
    $script:Xaml = [regex]::Replace($script:Xaml, '\b(Text|Content|Header|Title|ToolTip)="([^"]*)"', [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        $v = $m.Groups[2].Value
        if ($script:Tr.ContainsKey($v)) { return ($m.Groups[1].Value + '="' + $script:Tr[$v] + '"') }
        return $m.Value
    })
}
Mark-Boot 'lang'
function T([string]$s) { if ($script:Tr.ContainsKey($s)) { return $script:Tr[$s] }; return $s }
# Названия и описания действий (раздел «Исправление Windows» и кнопки «Исправить»).
# Русские оригиналы сохраняются, чтобы язык можно было сменить на лету, без перезапуска.
foreach ($a in $script:Actions) { if (-not $a.ContainsKey('TitleRu')) { $a.TitleRu = $a.Title; $a.DescRu = $a.Desc; $a.GroupRu = $a.Group } }
function Set-ActionsLang {
    $at = $null
    if ($script:Lang -ne 'ru') { try { $at = New-Object 'System.Collections.Generic.Dictionary[string,object]'; Copy-LangSection ('actions_' + $script:Lang) $at } catch {} }
    foreach ($a in $script:Actions) {
        $a.Title = $a.TitleRu; $a.Desc = $a.DescRu; $a.Group = $a.GroupRu
        if ($null -ne $at -and $at.ContainsKey([string]$a.Id)) { $tt = $at[[string]$a.Id]; if ($tt) { $a.Title = [string]$tt[0]; $a.Desc = [string]$tt[1] } }
        if ($script:Tr.ContainsKey([string]$a.GroupRu)) { $a.Group = $script:Tr[[string]$a.GroupRu] }
    }
}
if ($script:Lang -ne 'ru') { try { Set-ActionsLang } catch {} }

[xml]$xamlDoc = $script:Xaml
$xmlReader = New-Object System.Xml.XmlNodeReader $xamlDoc
# Своя группа на панели задач: без этого Windows показывает значок powershell.exe, а не Supernova.
# Компиляция C# при каждом запуске занимает до секунды, поэтому готовая библиотека
# сохраняется в %LOCALAPPDATA%\Supernova\cache и со второго запуска просто загружается.
# Имя пользователя на любом языке: пути с буквами не из латиницы компилятору C# (Add-Type) отдаём
# в коротком виде 8.3 (C:\Users\9B4F~1\...). Если короткого имени нет, кэш не используется.
function Get-AsciiPath([string]$p) {
    if (-not $p -or $p -notmatch '[^\x20-\x7E]') { return $p }
    try { $s = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($p).ShortPath; if ($s -and $s -notmatch '[^\x20-\x7E]') { return $s } } catch {}
    return $null
}
try { foreach ($v in 'TEMP', 'TMP') { $tv = [Environment]::GetEnvironmentVariable($v); $ta = Get-AsciiPath $tv; if ($ta -and $ta -ne $tv) { [Environment]::SetEnvironmentVariable($v, $ta) } } } catch {}
function Get-TypeCachePath([string]$name, [string]$code) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $h = ([BitConverter]::ToString($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($code))) -replace '-', '').Substring(0, 12)
    $dir = Join-Path $env:SUPERNOVA_ROOT 'Supernova\cache'
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $dir = Get-AsciiPath $dir; if (-not $dir) { return $null }
    return (Join-Path $dir ($name + '_' + $h + '.dll'))
}
# Загружает тип из кэша, а если его нет - компилирует (с сохранением в кэш). Работает и в фоновом потоке.
$script:LoadCachedType = {
    param($typeName, $dll, $code, $refs, $isMember)
    if ($typeName -as [type]) { return 'есть' }
    if ($dll -and (Test-Path -LiteralPath $dll)) {
        try { Add-Type -Path $dll -ErrorAction Stop; if ($typeName -as [type]) { return 'кэш' } } catch {}
        try { Remove-Item -LiteralPath $dll -Force -ErrorAction Stop } catch { $dll = $null }
    }
    $p = @{ ErrorAction = 'Stop' }
    if ($refs) { $p['ReferencedAssemblies'] = $refs }
    if ($isMember) { $p['Namespace'] = 'Supernova'; $p['Name'] = 'Shell'; $p['MemberDefinition'] = $code } else { $p['TypeDefinition'] = $code }
    if ($dll) {
        try { Add-Type @p -OutputAssembly $dll -OutputType Library } catch { $dll = $null }
        if ($dll -and -not ($typeName -as [type]) -and (Test-Path -LiteralPath $dll)) { try { Add-Type -Path $dll -ErrorAction Stop } catch {} }
        if ($typeName -as [type]) { return 'собран' }
    }
    Add-Type @p
    return 'собран без кэша'
}
$script:ShellCs = '[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(System.IntPtr ctx); [System.Runtime.InteropServices.DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); [System.Runtime.InteropServices.DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attr, ref int val, int size); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetWindowLong(System.IntPtr hwnd, int index); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int SetWindowLong(System.IntPtr hwnd, int index, int val);'
try {
    $dllShell = $null; try { $dllShell = Get-TypeCachePath 'shell' $script:ShellCs } catch {}
    [void](& $script:LoadCachedType 'Supernova.Shell' $dllShell $script:ShellCs $null $true)
    [void][Supernova.Shell]::SetCurrentProcessExplicitAppUserModelID('Supernova.App')
    # Чёткий текст на любом мониторе: программа сама масштабируется под каждый экран (Per-Monitor v2),
    # а не растягивается Windows картинкой (из-за этого шрифт был размыт на втором мониторе с другим масштабом).
    # Работает в паре с переключателем DoNotScaleForDpiChanges=false в начале программы.
    $script:DpiMode = 'system'
    try { if ([Supernova.Shell]::SetProcessDpiAwarenessContext([IntPtr](-4))) { $script:DpiMode = 'pmv2' } } catch {}
    if ($script:DpiMode -eq 'system') { try { if ([Supernova.Shell]::SetProcessDpiAwareness(2) -eq 0) { $script:DpiMode = 'pm' } } catch {} }
} catch {}
Mark-Boot 'shell'
# Тёмная полоса заголовка окна (Windows 10 20H1+ и 11) в тёмной теме, чтобы окно не выглядело белым сверху.
function Set-DarkTitleBar($win) {
    if ($script:Theme -eq 'light' -or $script:HighContrast) { return }
    try {
        $h = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        $v = 1; if ([Supernova.Shell]::DwmSetWindowAttribute($h, 20, [ref]$v, 4) -ne 0) { [void][Supernova.Shell]::DwmSetWindowAttribute($h, 19, [ref]$v, 4) }
        $c = 0x00090A04; [void][Supernova.Shell]::DwmSetWindowAttribute($h, 35, [ref]$c, 4)
    } catch {}
}
# Прозрачная верхняя полоса окна: фон приложения идёт до самого верха, системная полоса скрыта.
# Свои кнопки-кружки справа: жёлтая сворачивает, синяя разворачивает, красная закрывает.
$script:CapH = 40
$script:CapBtnXaml = @'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="Button">
  <Border x:Name="bd" Width="34" Height="32" CornerRadius="10" Margin="3,0" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
    <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
  <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True">
      <Setter TargetName="bd" Property="Background" Value="HOVERBG"/>
      <Setter TargetName="bd" Property="Effect"><Setter.Value><DropShadowEffect Color="White" BlurRadius="14" ShadowDepth="0" Opacity="0.18"/></Setter.Value></Setter>
    </Trigger>
    <MultiTrigger>
      <MultiTrigger.Conditions><Condition Property="IsMouseOver" Value="True"/><Condition Property="Tag" Value="close"/></MultiTrigger.Conditions>
      <Setter TargetName="bd" Property="Background" Value="#E8484D"/>
      <Setter TargetName="bd" Property="BorderBrush" Value="#F06A6E"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter TargetName="bd" Property="Effect"><Setter.Value><DropShadowEffect Color="#E8484D" BlurRadius="18" ShadowDepth="0" Opacity="0.55"/></Setter.Value></Setter>
    </MultiTrigger>
    <Trigger Property="IsPressed" Value="True"><Setter TargetName="bd" Property="Opacity" Value="0.8"/></Trigger>
  </ControlTemplate.Triggers>
</ControlTemplate>
'@
# Mica: системный материал Windows 11 просвечивает сквозь полупрозрачный фон окна.
function Set-Mica($win) {
    try {
        $h = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        $kind = 2
        if ([Supernova.Shell]::DwmSetWindowAttribute($h, 38, [ref]$kind, 4) -ne 0) { return }
        $chrome = [System.Windows.Shell.WindowChrome]::GetWindowChrome($win)
        if ($chrome) { $chrome.GlassFrameThickness = '-1' }
        # Без WS_SYSMENU Windows не рисует свои кнопки окна под нашими (пропадает и меню по Alt+Пробел).
        [void][Supernova.Shell]::SetWindowLong($h, -16, ([Supernova.Shell]::GetWindowLong($h, -16) -band (-bnot 0x80000)))
        [System.Windows.Interop.HwndSource]::FromHwnd($h).CompositionTarget.BackgroundColor = [System.Windows.Media.Colors]::Transparent
        $win.Background = [System.Windows.Media.Brushes]::Transparent
        # Первый прямоугольник - непрозрачный градиент окна.
        $win.Content.Children[0].Opacity = 0.55
    } catch {}
}
function Set-GlassChrome($win) {
    try {
        $wc = New-Object System.Windows.Shell.WindowChrome
        $wc.CaptionHeight = $script:CapH - 4; $wc.ResizeBorderThickness = '6'; $wc.GlassFrameThickness = '0,0,0,1'
        $wc.UseAeroCaptionButtons = $false; $wc.CornerRadius = '0'
        [System.Windows.Shell.WindowChrome]::SetWindowChrome($win, $wc)
        return $true
    } catch { return $false }
}
function Add-GlassCaption($win, $root, [bool]$showTitle = $true) {
    # В режиме высокой контрастности оставляем системную полосу окна.
    if ($script:HighContrast -or -not ($root -is [System.Windows.Controls.Grid])) { return }
    if (-not (Set-GlassChrome $win)) { return }
    # Содержимое опускаем на высоту полосы, фон (прямоугольники и туманность) остаётся во всё окно.
    foreach ($c in @($root.Children)) {
        if ($c -is [System.Windows.Shapes.Rectangle] -or ($c -is [System.Windows.Controls.ContentControl] -and $c.Name -eq 'AuroraHost') -or $c.GetType().FullName -like 'SupernovaUi.*') { continue }
        $m = $c.Margin; $c.Margin = New-Object System.Windows.Thickness($m.Left, ($m.Top + $script:CapH - 8), $m.Right, $m.Bottom)
    }
    $bar = New-Object System.Windows.Controls.DockPanel
    $bar.Height = $script:CapH; $bar.VerticalAlignment = 'Top'; $bar.LastChildFill = $true
    [System.Windows.Controls.Panel]::SetZIndex($bar, 1000)
    if ($root.ColumnDefinitions.Count -gt 1) { [System.Windows.Controls.Grid]::SetColumnSpan($bar, $root.ColumnDefinitions.Count) }
    if ($root.RowDefinitions.Count -gt 1) { [System.Windows.Controls.Grid]::SetRowSpan($bar, $root.RowDefinitions.Count) }
    $btns = New-Object System.Windows.Controls.StackPanel; $btns.Orientation = 'Horizontal'; $btns.Margin = '0,4,10,0'; $btns.VerticalAlignment = 'Center'
    [System.Windows.Controls.DockPanel]::SetDock($btns, 'Right')
    $tpl = [Windows.Markup.XamlReader]::Parse($script:CapBtnXaml.Replace('HOVERBG', $(if ($script:Theme -eq 'light') { '#F2FFFFFF' } else { '#3DFFFFFF' })))
    # Стеклянные квадратные кнопки со значками (нейтральное стекло, без оттенка); «Закрыть» краснеет при наведении.
    $defs = @(@('min', [string][char]0xE921, 'Свернуть', 'Убрать окно вниз, на панель задач'), @('max', [string][char]0xE922, 'Развернуть', 'Развернуть окно на весь экран'), @('close', [string][char]0xE8BB, 'Закрыть', 'Закрыть окно'))
    $lightCap = ($script:Theme -eq 'light')
    $capBg = $script:BC.ConvertFromString($(if ($lightCap) { '#A6FFFFFF' } else { '#1FFFFFFF' }))
    $capBd = $script:BC.ConvertFromString($(if ($lightCap) { '#E6FFFFFF' } else { '#33FFFFFF' }))
    $capFg = $script:BC.ConvertFromString($(if ($lightCap) { '#1E2A25' } else { '#E6F0EB' }))
    foreach ($d in $defs) {
        if ($d[0] -ne 'close' -and $win.ResizeMode -eq 'NoResize') { continue }
        if ($d[0] -eq 'max' -and $win.ResizeMode -eq 'CanMinimize') { continue }
        $b = New-Object System.Windows.Controls.Button
        $b.Template = $tpl; $b.Background = $capBg; $b.BorderBrush = $capBd; $b.Foreground = $capFg; $b.Tag = $d[0]; $b.Focusable = $false; $b.Cursor = 'Hand'
        $hasT = [bool](Get-Command T -ErrorAction SilentlyContinue)
        $cp = New-Object System.Windows.Controls.StackPanel; $cp.Orientation = 'Horizontal'
        $gi = New-Object System.Windows.Controls.TextBlock; $gi.Text = $d[1]; $gi.FontFamily = 'Segoe MDL2 Assets'; $gi.FontSize = 11; $gi.VerticalAlignment = 'Center'
        $lt = New-Object System.Windows.Controls.TextBlock; $lt.Text = $(if ($hasT) { T $d[2] } else { $d[2] }); $lt.Visibility = 'Collapsed'
        [void]$cp.Children.Add($gi); [void]$cp.Children.Add($lt); $b.Content = $cp
        $b.ToolTip = $(if ($hasT) { T $d[3] } else { $d[3] })
        [System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($b, $true)
        $b.Add_Click({ param($s, $e)
            $w = [System.Windows.Window]::GetWindow($s)
            switch ([string]$s.Tag) {
                'min' { $w.WindowState = 'Minimized' }
                'max' { if ($w.WindowState -eq 'Maximized') { $w.WindowState = 'Normal' } else { $w.WindowState = 'Maximized' } }
                'close' { $w.Close() }
            } })
        [void]$btns.Children.Add($b)
    }
    [void]$bar.Children.Add($btns)
    # Заголовок: искра, «Supernova» крупно и название окна.
    $tp = New-Object System.Windows.Controls.StackPanel; $tp.Orientation = 'Horizontal'; $tp.VerticalAlignment = 'Center'; $tp.Margin = '16,2,0,0'; $tp.IsHitTestVisible = $false
    if ($showTitle) {
        $light = ($script:Theme -eq 'light')
        $star = New-Object System.Windows.Shapes.Path; $star.Width = 15; $star.Height = 15; $star.Stretch = 'Fill'; $star.Margin = '0,0,8,0'; $star.VerticalAlignment = 'Center'
        $star.Data = [System.Windows.Media.Geometry]::Parse('M 50,0 L 55.7,44.3 L 100,50 L 55.7,55.7 L 50,100 L 44.3,55.7 L 0,50 L 44.3,44.3 Z')
        $sg = New-Object System.Windows.Media.LinearGradientBrush; $sg.StartPoint = '0,0'; $sg.EndPoint = '1,1'
        [void]$sg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br '#33F28C').Color), 0)); [void]$sg.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Br '#996BFF').Color), 1))
        $star.Fill = $sg; [void]$tp.Children.Add($star)
        $name = New-Object System.Windows.Controls.TextBlock; $name.Text = 'Supernova'; $name.FontSize = 14; $name.FontWeight = 'SemiBold'; $name.VerticalAlignment = 'Center'
        $name.Foreground = $script:BC.ConvertFromString($(if ($light) { '#1A2420' } else { '#F2FBF6' })); [void]$tp.Children.Add($name)
        $rest = [string]$win.Title
        foreach ($pre in @(($script:AppTitle + ': '), 'Supernova: ', 'Supernova')) { if ($rest.StartsWith($pre)) { $rest = $rest.Substring($pre.Length); break } }
        if ($rest) {
            $rest = $rest.Substring(0, 1).ToUpper() + $rest.Substring(1)
            $sub = New-Object System.Windows.Controls.TextBlock; $sub.Text = '   ' + [char]0x2022 + '   ' + $rest; $sub.FontSize = 14; $sub.VerticalAlignment = 'Center'; $sub.TextTrimming = 'CharacterEllipsis'
            $sub.Foreground = $script:BC.ConvertFromString($(if ($light) { '#3F4E48' } else { '#B9CCC2' })); [void]$tp.Children.Add($sub)
        }
    }
    [void]$bar.Children.Add($tp)
    [void]$root.Children.Add($bar)
    # Развёрнутое окно Windows выдвигает за край экрана на толщину рамки: отступаем, чтобы ничего не обрезалось.
    $win.Add_StateChanged({ param($s, $e)
        try { foreach ($c in $s.Content.Children) { if ($c -is [System.Windows.Controls.DockPanel] -and $c.Height -eq $script:CapH) { foreach ($bb in $c.Children[0].Children) { if ([string]$bb.Tag -eq 'max') { $bb.Content.Children[0].Text = $(if ($s.WindowState -eq 'Maximized') { [string][char]0xE923 } else { [string][char]0xE922 }); $bb.Content.Children[1].Text = $(if ($s.WindowState -eq 'Maximized') { T 'Уменьшить' } else { T 'Развернуть' }) } } } } } catch {}
        try { $r = $s.Content; if ($s.WindowState -eq 'Maximized') { $t = [System.Windows.SystemParameters]::WindowResizeBorderThickness; $r.Margin = New-Object System.Windows.Thickness(($t.Left + 4), ($t.Top + 4), ($t.Right + 4), ($t.Bottom + 4)) } else { $r.Margin = '0' } } catch {} })
}
# Сведения о Windows (WMI, до полсекунды) запрашиваем заранее в фоне: главная Pro открывается без задержки.
$script:OsPs = $null
try { $script:OsPs = [powershell]::Create().AddScript({ Get-CimInstance Win32_OperatingSystem }); $script:OsH = $script:OsPs.BeginInvoke() } catch { $script:OsPs = $null }
$script:Window = [Windows.Markup.XamlReader]::Load($xmlReader)
$script:Window.Add_SourceInitialized({ Set-DarkTitleBar $script:Window; if ($script:Mica) { Set-Mica $script:Window } })
Mark-Boot 'xaml'
$script:UI = @{}
foreach ($m in [regex]::Matches($script:Xaml, 'x:Name="([^"]+)"')) {
    $nm = $m.Groups[1].Value
    $script:UI[$nm] = $script:Window.FindName($nm)
}
$script:BC = New-Object System.Windows.Media.BrushConverter

# Иконка окна и логотип в левом меню (картинка встроена в программу при сборке).
if ($script:IconB64) {
    try {
        $iconStream = New-Object System.IO.MemoryStream (, [Convert]::FromBase64String($script:IconB64))
        $iconImg = New-Object System.Windows.Media.Imaging.BitmapImage
        $iconImg.BeginInit(); $iconImg.CacheOption = 'OnLoad'; $iconImg.StreamSource = $iconStream; $iconImg.EndInit(); $iconImg.Freeze()
        $script:Window.Icon = $iconImg
        $script:UI.ImgLogo.Source = $iconImg
    } catch {}
}
function Br([string]$hex) { return $script:BC.ConvertFromString((Get-ThemeColor $hex)) }

# ------------------------------------------------------------------------------------
#  Общие помощники интерфейса
# ------------------------------------------------------------------------------------
function Show-Msg([string]$text, [string]$title = '', [string]$icon = 'Information') {
    if (-not $title) { $title = $script:AppTitle }
    [void](Show-SwDialog $script:Window $text $title 'OK' $icon)
}
function Confirm-Msg([string]$text, [string]$title = '') {
    if (-not $title) { $title = $script:AppTitle }
    $r = (Show-SwDialog $script:Window $text $title 'OKCancel' 'Warning')
    return ($r -eq 'OK')
}
# Журнал. Ускорение: задача может выдать сотни строк в секунду. Раньше на каждую строку файл журнала
# открывался заново (Add-Content), весь текст окна копировался ради длины, и окно прокручивалось.
# Теперь строки копятся и пишутся в файл и прокручиваются одним разом, когда окно освободится.
$script:LogPend = New-Object System.Text.StringBuilder
$script:LogFlushQueued = $false
$script:LogLen = 0
$script:LogEnc = New-Object System.Text.UTF8Encoding $true
function Flush-LogFile {
    $script:LogFlushQueued = $false
    if ($script:LogPend.Length -eq 0) { return }
    $s = $script:LogPend.ToString(); [void]$script:LogPend.Clear()
    try { [System.IO.File]::AppendAllText($script:LogFile, $s, $script:LogEnc) } catch {}
}
function Append-Log([string]$text) {
    $tb = $script:UI.TbLog
    $tb.AppendText($text + "`r`n")
    $script:LogLen += $text.Length + 2
    if ($script:LogLen -gt 400000) {
        $all = $tb.Text
        if ($all.Length -gt 400000) { $tb.Text = $all.Substring(200000) }
        $script:LogLen = $tb.Text.Length
    }
    if ($script:WebView) { try { $script:WebView.AddNode($text) } catch {} }
    [void]$script:LogPend.Append('[' + [DateTime]::Now.ToString('HH:mm:ss') + '] ' + $text + "`r`n")
    if ($script:LogPend.Length -gt 65536) { Flush-LogFile }
    if (-not $script:LogFlushQueued) {
        $script:LogFlushQueued = $true
        try {
            [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action] { Flush-LogFile; try { $script:UI.TbLog.ScrollToEnd() } catch {} })
        } catch { Flush-LogFile; $tb.ScrollToEnd() }
    }
}
$script:Window.Add_Closed({ Flush-LogFile })
function Set-Status([string]$text) { $script:UI.TbStatus.Text = $text }
function Show-Verdict([string]$level, [string]$text, [string]$hints) {
    $ui = $script:UI
    if ($script:Voice) { try { Speak-Text $text } catch {} }
    switch ($level) {
        'ok'   { $bg = '#0C1F14'; $br = '#3DDC84'; $icon = [string][char]0x2714 + ' ' }
        'warn' { $bg = '#241806'; $br = '#F5A524'; $icon = [string][char]0x26A0 + ' ' }
        'bad'  { $bg = '#2A0F0F'; $br = '#F87171'; $icon = [string][char]0x2716 + ' ' }
        default { $bg = '#0D1A20'; $br = '#38BDF8'; $icon = [string][char]0x2139 + ' ' }
    }
    $ui.BorderVerdict.Background = Br $bg
    $ui.BorderVerdict.BorderBrush = Br $br
    $ui.TbVerdict.Text = $icon + $text
    $ui.TbVerdict.Foreground = Br $br
    $ui.TbHints.Text = $hints
    if ($hints) { $ui.TbHints.Visibility = 'Visible' } else { $ui.TbHints.Visibility = 'Collapsed' }
    $ui.BorderVerdict.Visibility = 'Visible'
}
function Hide-Verdict { $script:UI.BorderVerdict.Visibility = 'Collapsed'; try { $script:UI.VerdictActions.Children.Clear(); $script:UI.VerdictActions.Visibility = 'Collapsed' } catch {} }

function Restart-AsAdmin([bool]$Pro = $false, [string]$Then = '') {
    try {
        # conhost.exe --headless: без окна консоли (в Windows 11 иначе остаётся висеть окно Терминала).
        $argLine = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $script:SelfPath + '"'
        if ($script:ExePath) { $argLine += ' -ExePath "' + $script:ExePath + '"' }
        # Режим Pro всегда работает с правами администратора; простой режим сохраняется, если перезапуск был из него.
        if ($Pro -or $script:Mode -eq 'pro') { $argLine += ' -StartPro' }
        # После перезапуска продолжаем то, что пользователь нажал (иначе кажется, что программа зависла).
        if ($Then -match '^[a-z0-9:-]+$') { $argLine += ' -Then ' + $Then }
        Start-Process -FilePath 'conhost.exe' -ArgumentList $argLine -Verb RunAs
        $script:Window.Close()
    } catch {
        Show-Msg 'Запуск от имени администратора отменён.' '' 'Warning'
    }
}

function Open-Win([string]$cmd) {
    try { Start-Process -FilePath 'conhost.exe' -ArgumentList ('--headless cmd.exe /c start "" ' + $cmd) -WindowStyle Hidden -WorkingDirectory $env:USERPROFILE }
    catch { Show-Msg ('Не удалось открыть: ' + $cmd + "`r`n" + $_.Exception.Message) '' 'Warning' }
}

# ------------------------------------------------------------------------------------
#  Справочник ошибок: подсказки по найденным кодам
# ------------------------------------------------------------------------------------
#  Запуск задач в фоне
# ------------------------------------------------------------------------------------
$script:dtChecks = New-DT -Names @('Level', 'Title', 'Details', 'Brush', 'ActionId', 'ActionLabel', 'ActionVis')
# В Pro свой вид списка: после проверки он сворачивается до замечаний и проблем.
$script:dvChecksPro = New-Object System.Data.DataView($script:dtChecks)
$script:UI.LbChecks.ItemsSource = $script:dvChecksPro
# «Обзор»: только проблемы и замечания, сначала проблемы.
$script:dvOv = New-Object System.Data.DataView($script:dtChecks)
$script:dvOv.RowFilter = "Level='bad' OR Level='warn'"; $script:dvOv.Sort = 'Level ASC'
$script:UI.IcProblems.ItemsSource = $script:dvOv
$script:UI.LbChecksSimple.ItemsSource = $script:dtChecks.DefaultView

# Понятные подписи кнопок для частых действий (вместо общего «Исправить»).
$script:ActionLabels = @{ 'ui:clean' = 'Очистить диск'; 'ui:eds' = 'Открыть ЭЦП'; 'chkdsk-scan' = 'Проверить диск'; 'memtest' = 'Проверить память'; 'reboot-now' = 'Перезагрузить'; 'bsod-trace' = 'Найти причину'; 'events-errors' = 'Показать ошибки'; 'defender-update' = 'Обновить базы'; 'dns-public' = 'Исправить DNS'; 'net-reset' = 'Сбросить сеть'; 'services-fix' = 'Включить службы'; 'kz-timezone' = 'Исправить пояс'; 'winget-fix' = 'Установить winget'; 'battery-report' = 'Отчёт о батарее' }
# Что делать дальше: по тексту итога задачи подбираем кнопки следующих шагов.
$script:NextSteps = @(
    @{ Re = 'проверьте диск|ошибки дисков|ошибки файловой системы'; Id = 'chkdsk-scan' },
    @{ Re = 'mdsched|проверьте .{0,40}памят|ошибки памяти'; Id = 'memtest' },
    @{ Re = 'Освободите место|мало места на диске'; Id = 'ui:clean' },
    @{ Re = 'Перезагрузите (ПК|компьютер)|ждёт перезагрузки'; Id = 'reboot-now' }
)
function Invoke-NextStep([string]$aid, [string]$checkTitle = '') {
    if ($aid -eq 'ui:clean') { Start-CleanScan; return }
    if ($aid -eq 'ui:eds') { Show-EdsDialog; return }
    if ($aid.StartsWith('nav:')) { Set-NavTo ($aid.Substring(4)); return }
    # Просмотр (ошибки журнала, следы перезагрузок) ничего не исправляет: показываем результат в журнале, без повторной проверки.
    if ($aid -eq 'events-errors' -or $aid -eq 'bsod-trace') { Invoke-FixAction $aid; try { Set-NavTo 'Log' } catch {}; return }
    # Исправление из списка проверки: после него Supernova проверяет ещё раз и честно говорит, ушла ли проблема.
    if ($checkTitle -and $aid -ne 'reboot-now') { $script:FixBefore = @($checkTitle); $script:RecheckAfterJob = $true }
    Invoke-FixAction $aid
    if (-not ($script:Job -and -not $script:Job.Done)) { $script:FixBefore = $null; $script:RecheckAfterJob = $false }
}
# Проблемы (замечания и ошибки) из текущего списка проверки.
function Get-CheckProblems {
    return @($script:dtChecks.Rows | Where-Object { [string]$_['Level'] -eq 'warn' -or [string]$_['Level'] -eq 'bad' } | ForEach-Object { [string]$_['Title'] })
}
# Итог после повторной проверки: что исправлено, что осталось.
function Show-FixResult {
    $before = @($script:FixBefore); $script:FixBefore = $null
    if ($before.Count -eq 0) { return $false }
    $now = @(Get-CheckProblems)
    $fixed = @($before | Where-Object { $now -notcontains $_ })
    $left = @($before | Where-Object { $now -contains $_ })
    if ($left.Count -eq 0) {
        Show-Verdict 'ok' ((T 'Проверено повторно: исправлено') + ' ' + $fixed.Count + ' ' + (T 'из') + ' ' + $before.Count + '.') ''
    } else {
        $txt = (T 'Проверено повторно: исправлено') + ' ' + $fixed.Count + ' ' + (T 'из') + ' ' + $before.Count + '. ' + (T 'Не исправилось:') + ' ' + ($left -join '; ') + '.'
        Show-Verdict 'warn' $txt ((T 'Что можно сделать: перезагрузите компьютер и проверьте ещё раз. Если не помогло - откройте мастер «Что-то не работает» или раздел «Исправление Windows».'))
        # Быстрое исправление не помогло: предлагаем глубокую починку по шагам (мастер под эту проблему).
        try {
            $deep = 'wiz-deep'
            foreach ($t in $left) {
                if ($t -match 'интернет|DNS|прокси') { $deep = 'wiz-noinet'; break }
                if ($t -match 'перезагрузк|синие экраны|дампы') { $deep = 'wiz-bsod'; break }
                if ($t -match 'принтер|печат') { $deep = 'wiz-noprint'; break }
            }
            $b = New-Object System.Windows.Controls.Button
            $b.Style = $script:Window.FindResource('BtnGreen'); $b.Padding = '14,6'; $b.Margin = '0,0,8,0'
            $b.Content = T 'Глубокая починка'; $b.Tag = $deep
            $b.ToolTip = T 'Пошагово: разбор причин, драйверы, службы и восстановление файлов Windows. Каждый шаг объяснён в журнале.'
            $b.Add_Click({ param($s, $e) Start-Wizard ([string]$s.Tag); try { Set-NavTo 'Log' } catch {} })
            $script:UI.VerdictActions.Children.Clear()
            [void]$script:UI.VerdictActions.Children.Add($b); $script:UI.VerdictActions.Visibility = 'Visible'
        } catch {}
        if (@($left | Where-Object { $_ -like 'Свободное место*' }).Count) {
            $script:UI.TbHints.Text = (T 'Временные файлы удалены, но места всё ещё мало: нажмите «Очистить диск» и удалите большие файлы или ненужные программы.') + "`r`n" + $script:UI.TbHints.Text
            $script:UI.TbHints.Visibility = 'Visible'
        }
    }
    return $true
}
function Set-VerdictActions([string]$text, [string]$exclude) {
    $wp = $script:UI.VerdictActions
    $wp.Children.Clear(); $wp.Visibility = 'Collapsed'
    if (-not $text) { return }
    foreach ($ns in $script:NextSteps) {
        if ($ns.Id -eq $exclude -or $text -notmatch $ns.Re) { continue }
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $script:Window.FindResource('BtnGreen')
        $b.Content = T $script:ActionLabels[$ns.Id]; $b.Tag = $ns.Id
        $b.Padding = '14,6'; $b.Margin = '0,0,8,0'
        $b.Add_Click({ param($s, $e) Invoke-NextStep ([string]$s.Tag) })
        [void]$wp.Children.Add($b)
    }
    if ($wp.Children.Count -gt 0) { $wp.Visibility = 'Visible' }
}

function Add-CheckRow([string]$lvl, [string]$title, [string]$details, [string]$actionId = '') {
    switch ($lvl) { 'ok' { $brush = '#3DDC84' } 'warn' { $brush = '#F5A524' } 'bad' { $brush = '#F87171' } default { $brush = '#7E8C85' } }
    $label = ''; $vis = 'Collapsed'
    if ($actionId) {
        $vis = 'Visible'
        $label = if ($actionId.StartsWith('nav:')) { 'Перейти' } elseif ($script:ActionLabels.ContainsKey($actionId)) { $script:ActionLabels[$actionId] } else { 'Исправить' }
        $label = T $label
    }
    $r = $script:dtChecks.NewRow()
    $r['Level'] = $lvl; $r['Title'] = $title; $r['Details'] = $details; $r['Brush'] = $brush
    $r['ActionId'] = $actionId; $r['ActionLabel'] = $label; $r['ActionVis'] = $vis
    [void]$script:dtChecks.Rows.Add($r)
}

function Process-Line([string]$s) {
    $j = $script:Job
    if ($s.StartsWith('@@UNDO|')) {
        # У этого тега всё после первого "|" - произвольный код PowerShell, который может содержать
        # свои собственные "|" (например, Get-X | Where-Object), поэтому Split здесь не используется.
        $j.UndoCode = $s.Substring(7)
        return
    }
    if ($s.StartsWith('@@DATA|')) { [void]$j.Data.Add($s.Substring(7)); if ($script:DataHook) { try { & $script:DataHook $s.Substring(7); Update-WebState } catch {} }; return }
    if ($s.StartsWith('@@')) {
        $p = $s.Split('|', 5)
        switch ($p[0]) {
            '@@CHECK'   { $aid = ''; $d = ''; if ($p.Count -gt 3) { $aid = $p[3] }; if ($p.Count -gt 4) { $d = $p[4] }; Add-CheckRow $p[1] $p[2] $d $aid }
            '@@VERDICT' { $j.Verdict = @{ Level = $p[1]; Text = $p[2] } }
            '@@EXIT'    { [void]$j.Exits.Add(@{ Code = [int]$p[1]; File = $p[2] }) }
            '@@PROG'    { Set-JobProg ([int]$p[1]) $true }
        }
        return
    }
    if ($s -match '(?:Прогресс|Скорость|Ход):\s*(\d{1,3})\s*%') { Set-JobProg ([int]$Matches[1]) $true }
    [void]$j.Text.AppendLine($s)
    Append-Log $s
}

# ------------------------------------------------------------------------------------
#  Анимация «паутина» (src/web/SupernovaWeb.cs): компилируется в фоне, чтобы не тормозить запуск.
#  Если ещё не готова или не скомпилировалась - просто нет анимации, работа идёт как обычно.
# ------------------------------------------------------------------------------------
$script:WebView = $null
try {
    $script:WebRs = [runspacefactory]::CreateRunspace(); $script:WebRs.Open()
    $script:WebPs = [powershell]::Create(); $script:WebPs.Runspace = $script:WebRs
    $dllWeb = $null; try { $dllWeb = Get-TypeCachePath 'web' $script:WebCs } catch {}
    [void]$script:WebPs.AddScript([string]$script:LoadCachedType).AddArgument('SupernovaUi.WebView').AddArgument($dllWeb).AddArgument($script:WebCs).AddArgument([string[]]@('PresentationCore', 'PresentationFramework', 'WindowsBase', 'System.Xaml')).AddArgument($false)
    $script:WebH = $script:WebPs.BeginInvoke()
} catch {}
# Журнал-паутина: создаётся, как только анимация скомпилировалась; уже написанные строки переносятся в неё.
$script:AnimOn = ($script:UiCfg['Anim'] -ne $false) -and -not $script:HighContrast
function Enable-WebLog {
    if ($null -ne $script:WebView -or -not $script:AnimOn) { return }
    if (-not ('SupernovaUi.WebView' -as [type])) { return }
    try {
        $v = New-Object SupernovaUi.WebView
        # Высота журнала растёт со строками: короткая проверка - низкая полоса, длинная задача - до 230 px, дальше прокрутка.
        $v.LogMode = $true; $v.Fill = $true; $v.MinH = 96; $v.MaxH = 4000; $v.Height = [double]::NaN
        $v.Top = 16; $v.MaxSteps = 3000
        # Только цепочка у строк, без летающих точек справа.
        $v.AmbientCount = 0
        $v.Accent = (Br '#3DDC84').Color
        $v.TextColor = (Br '#E6EFEA').Color
        $script:UI.WebHost.Content = $v
        foreach ($line in ($script:UI.TbLog.Text -split "`r?`n")) { $v.AddNode($line) }
        $v.Start(); $v.Finish()
        $script:WebView = $v
        $script:UI.WebHost.Visibility = 'Visible'
        $script:UI.TbLog.Visibility = 'Collapsed'
    } catch { $script:WebView = $null }
}
# Отдельный журнал-паутина для других окон (например, сетевая установка Windows).
# Возвращает @{ Host = элемент для окна; Add = { param($line) } }. Если анимация не готова - обычное текстовое поле.
function New-WebLogBox([double]$height, [string[]]$lines) {
    $g = New-Object System.Windows.Controls.Grid
    $g.Height = $height; $g.Background = Br '#030504'; $g.ClipToBounds = $true
    $box = @{ Host = $g; View = $null; Tb = $null }
    if ($script:AnimOn -and ('SupernovaUi.WebView' -as [type])) {
        try {
            $v = New-Object SupernovaUi.WebView
            $v.LogMode = $true; $v.Fill = $true; $v.Height = [double]::NaN; $v.Top = 16; $v.MaxSteps = 3000
            $v.Accent = (Br '#3DDC84').Color; $v.TextColor = (Br '#E6EFEA').Color
            foreach ($l in $lines) { $v.AddNode([string]$l) }
            [void]$g.Children.Add($v); $v.Start(); $v.Finish()
            $g.Add_Unloaded({ param($s, $e) foreach ($c in $s.Children) { try { $c.Stop() } catch {} } })
            $box.View = $v
            return $box
        } catch { $g.Children.Clear() }
    }
    $tb = New-Object System.Windows.Controls.TextBox
    $tb.IsReadOnly = $true; $tb.VerticalScrollBarVisibility = 'Auto'; $tb.TextWrapping = 'Wrap'; $tb.FontFamily = 'Consolas'; $tb.FontSize = 12
    $tb.Background = Br '#030504'; $tb.Foreground = Br '#CFE9DA'; $tb.BorderThickness = 0; $tb.Padding = 8
    $tb.Text = ($lines -join "`r`n"); if ($lines.Count) { $tb.AppendText("`r`n") }
    [void]$g.Children.Add($tb); $box.Tb = $tb
    return $box
}
function Add-WebLogLine($box, [string]$line) {
    if ($null -eq $box) { return }
    try {
        if ($box.View) { $box.View.AddNode($line) }
        elseif ($box.Tb) { $box.Tb.AppendText($line + "`r`n"); $box.Tb.ScrollToEnd() }
    } catch {}
}
function Start-WebAnim([string]$title) {
    Enable-WebLog
    try { if ($script:WebView) { $script:WebView.Start() } } catch {}
}
function Finish-WebAnim([string]$title) {
    try { if ($script:WebView) { $script:WebView.Finish() } } catch {}
}
function Stop-WebAnim {
    try { if ($script:WebView) { $script:WebView.Stop() } } catch {}
}
$script:WebBoot = New-Object System.Windows.Threading.DispatcherTimer
$script:WebBoot.Interval = [TimeSpan]::FromMilliseconds(150)
$script:WebBoot.Add_Tick({
    if ('SupernovaUi.WebView' -as [type]) { $script:WebBoot.Stop(); Enable-WebLog }
    elseif ($script:WebH -and $script:WebH.IsCompleted) { $script:WebBoot.Stop() }
})
if ($script:AnimOn) { $script:WebBoot.Start() }
# Свёрнутое окно не рисует паутину.
$script:Window.Add_StateChanged({
    if (-not $script:WebView) { return }
    try { if ($script:Window.WindowState -eq 'Minimized') { $script:WebView.Pause() } else { $script:WebView.Resume() } } catch {}
})

function Complete-Job {
    $j = $script:Job
    $ui = $script:UI
    try { [void]$j.PS.EndInvoke($j.Handle) } catch { Append-Log ('Внутренняя ошибка: ' + $_.Exception.Message) }
    foreach ($er in $j.PS.Streams.Error) { Append-Log ('! ' + $er.ToString()) }
    try { $j.PS.Dispose(); $j.RS.Close(); $j.RS.Dispose() } catch {}
    $j.Done = $true
    $script:Timer.Stop()
    $ui.Prog.IsIndeterminate = $false
    $ui.Prog.Visibility = 'Hidden'
    $ui.Prog.Value = 0
    $ui.TbProg.Visibility = 'Collapsed'
    Finish-WebAnim $j.Title
    $ui.BtnStop.IsEnabled = $false
    Set-Status 'Готово.'
    $text = $j.Text.ToString()
    if ($j.StopAt) {
        $script:RecheckAfterJob = $false
        Show-Verdict 'info' 'Задача остановлена. То, что успело выполниться, сохранено. Можно запускать другие задачи.' ''
        Append-Log ('=== Остановлено: ' + $j.Title + ' ===')
        $script:OvChecking = $false
        try { Add-RecentAction $j.Title 'stop'; Update-Overview } catch {}
        return
    }
    $v = $j.Verdict
    if ($null -eq $v -and -not $j.SkipVerdict) { $v = Get-Verdict -id $j.ActionId -text $text -exits $j.Exits -IsAdmin $script:IsAdmin }
    if ($null -ne $v) {
        $hints = ''
        if ($v.Level -ne 'ok') {
            $h = @(Find-ErrorHints $text 4)
            if ($h.Count -gt 0) { $hints = 'Подсказки из справочника:' + "`r`n" + ($h -join "`r`n") }
        }
        Show-Verdict $v.Level $v.Text $hints
        # Кнопки следующих шагов (по журналу задачи и итогу).
        try { Set-VerdictActions ($v.Text + "`n" + $text) $j.ActionId } catch {}
    }
    if ($j.UndoCode -and ($null -eq $v -or $v.Level -ne 'bad')) {
        $script:LastUndo = @{ Code = $j.UndoCode; Title = $j.Title; NeedAdmin = $j.NeedAdmin }
        $ui.BtnUndoLast.Content = 'Отменить это действие (' + $j.Title + ')'
        $ui.BtnUndoLast.Visibility = 'Visible'
    } else {
        $script:LastUndo = $null
        $ui.BtnUndoLast.Visibility = 'Collapsed'
    }
    Append-Log ('=== Завершено: ' + $j.Title + ' ===')
    # «Последние действия» на экране «Обзор».
    try {
        $rl = 'info'; if ($null -ne $v) { $rl = [string]$v.Level }
        if ($j.ActionId -ne 'quick') { Add-RecentAction $j.Title $rl }
    } catch {}
    if ($null -ne $j.OnDone) {
        try { & $j.OnDone $text $j.Exits } catch { Append-Log ('Ошибка обработки результата: ' + $_.Exception.Message) }
    }
    # После исправления из списка проверки - повторная проверка (кроме пробного прогона).
    if ($script:RecheckAfterJob) {
        $script:RecheckAfterJob = $false
        if ($j.IsDryRun) { $script:FixBefore = $null; $script:FixSummary = $null }
        else { [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action] { try { Start-QuickDiag } catch {} }) }
    }
}

# Ход задачи 0-100 %. Настоящие проценты (от утилит, шагов или строк «Прогресс: N%») главнее;
# пока их нет, полоса растёт по оценке времени действия. Значение никогда не уменьшается.
function Set-JobProg([int]$pc, [bool]$real) {
    $j = $script:Job; if ($null -eq $j) { return }
    if ($real) { $j.RealProg = $true }
    if ($pc -lt 0) { $pc = 0 }; if ($pc -gt 100) { $pc = 100 }
    if ($pc -lt [int]$j.ProgVal) { return }
    $j.ProgVal = $pc
    $ui = $script:UI
    $ui.Prog.IsIndeterminate = $false; $ui.Prog.Value = $pc
    $ui.TbProg.Text = ([string]$pc + ' %'); $ui.TbProg.Visibility = 'Visible'
}
# Сколько секунд обычно идёт задача: из описания действия («10-30 сек», «1-3 мин»), иначе по числу шагов.
function Get-JobEstSec([string]$id, [int]$steps) {
    $sec = 0
    try {
        $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1
        if ($a -and [string]$a.Time -match '(\d+)\s*(?:-\s*(\d+))?\s*(сек|мин|ч)') {
            $n = [double]$Matches[1]; if ($Matches[2]) { $n = [double]$Matches[2] }
            $sec = switch ($Matches[3]) { 'мин' { $n * 60 } 'ч' { $n * 3600 } default { $n } }
        }
    } catch {}
    if ($sec -le 0) { $sec = 20 * [math]::Max(1, $steps) }
    return [math]::Max(5, $sec)
}
# Остановка задачи. Раньше окно ждало, пока закончится DISM/SFC/CHKDSK (до часа), и казалось зависшим.
# Теперь утилиты, запущенные задачей, закрываются сразу, а поток задачи останавливается в фоне.
$script:JobTools = @('dism.exe', 'dismhost.exe', 'sfc.exe', 'chkdsk.exe', 'cleanmgr.exe', 'mpcmdrun.exe', 'w32tm.exe', 'winget.exe', 'defrag.exe', 'compact.exe', 'netsh.exe', 'ipconfig.exe', 'cmd.exe', 'pnputil.exe', 'wsreset.exe', 'reg.exe', 'sc.exe', 'net.exe', 'net1.exe', 'bcdedit.exe', 'wevtutil.exe', 'robocopy.exe', 'vssadmin.exe', 'manage-bde.exe', 'powercfg.exe', 'wmic.exe', 'fsutil.exe', 'icacls.exe', 'takeown.exe', 'ping.exe', 'tracert.exe', 'nslookup.exe', 'curl.exe', 'mdsched.exe', 'cleanmgr.exe', 'certutil.exe')
function Stop-JobTools {
    try {
        foreach ($p in @(Get-CimInstance Win32_Process -Filter ('ParentProcessId=' + $PID) -Property ProcessId, Name -ErrorAction Stop)) {
            if ($script:JobTools -contains ([string]$p.Name).ToLowerInvariant()) {
                try { Start-Process -FilePath 'taskkill.exe' -ArgumentList ('/PID ' + $p.ProcessId + ' /T /F') -WindowStyle Hidden } catch {}
            }
        }
    } catch {}
}
function Request-JobStop {
    $j = $script:Job
    if ($null -eq $j -or $j.Done -or $j.StopAt) { return }
    $j.Cancel.Stop = $true
    $j.StopAt = Get-Date
    $script:UI.BtnStop.IsEnabled = $false
    Set-Status 'Останавливаю задачу...'
    Append-Log 'Остановка: закрываю запущенные утилиты...'
    Stop-JobTools
    try { [void]$j.PS.BeginStop($null, $null) } catch {}
}
# Задача не остановилась за 15 секунд: отпускаем её, окно снова свободно. Поток закроется сам.
function Abandon-Job {
    $j = $script:Job; $ui = $script:UI
    $line = $null; $n = 0
    while ($n -lt 2000 -and $j.Queue.TryDequeue([ref]$line)) { $n++; try { Process-Line $line } catch {} }
    $j.Done = $true
    $script:Timer.Stop()
    $ui.Prog.IsIndeterminate = $false; $ui.Prog.Visibility = 'Hidden'; $ui.Prog.Value = 0
    $ui.TbProg.Visibility = 'Collapsed'
    Finish-WebAnim $j.Title
    $ui.BtnStop.IsEnabled = $false
    $script:RecheckAfterJob = $false
    Set-Status 'Задача остановлена.'
    Show-Verdict 'info' 'Задача остановлена. То, что успело выполниться, сохранено. Можно запускать другие задачи.' ''
    Append-Log ('=== Остановлено: ' + $j.Title + ' ===')
}
# Долгая пауза без новых строк (DISM на 55-65 %, SFC, CHKDSK): строка состояния объясняет, что это нормально,
# и показывает, сколько прошло с последнего движения, чтобы задачу не останавливали зря.
function Update-StallHint($j) {
    if ($j.StopAt) { return }
    $lm = $j.LastMove; if (-not $lm) { $lm = $j.Start }
    $idle = ((Get-Date) - $lm).TotalSeconds
    if ($idle -lt 60) {
        if ($j.StallShown) { $j.StallShown = $false; Set-Status ('Выполняется: ' + $j.Title); try { $script:UI.TbStatus.ToolTip = $null } catch {} }
        return
    }
    $min = [int][math]::Floor($idle / 60)
    $c = [string]$j.CurCmd
    $why = 'Задача работает, просто давно не писала в журнал.'
    if ($c -match '(?i)dism') { $why = 'DISM проверяет файлы Windows. На 55-65 % он часто думает 10-20 минут, это нормально.' }
    elseif ($c -match '(?i)sfc') { $why = 'SFC проверяет системные файлы, это может занять 10-20 минут.' }
    elseif ($c -match '(?i)chkdsk') { $why = 'Проверка диска идёт долго на больших дисках, это нормально.' }
    elseif ($c -match '(?i)winget') { $why = 'Идёт загрузка или установка программ, скорость зависит от интернета.' }
    elseif ($c -match '(?i)mpcmdrun') { $why = 'Защитник Windows проверяет файлы, это может занять несколько минут.' }
    if (-not $j.StallShown) { Append-Log ((T 'Пауза в журнале:') + ' ' + (T $why) + ' ' + (T 'Не останавливайте задачу, она продолжится сама.')) }
    Set-Status ((T 'Выполняется:') + ' ' + $j.Title + ' ' + [char]0x00B7 + ' ' + (T 'без изменений') + ' ' + $min + ' ' + (T 'мин.') + ' ' + [char]0x00B7 + ' ' + (T 'это нормально, не останавливайте'))
    try { $script:UI.TbStatus.ToolTip = (T $why) } catch {}
    $j.StallShown = $true
}
function Tick-Job {
    try {
        $j = $script:Job
        if ($null -eq $j -or $j.Done) { return }
        $line = $null
        $n = 0
        while ($n -lt 500 -and $j.Queue.TryDequeue([ref]$line)) {
            $n++
            if (-not $line.StartsWith('@@')) { $j.LastMove = Get-Date; if ($line.StartsWith('> ')) { $j.CurCmd = $line } }
            Process-Line $line
        }
        Update-StallHint $j
        if (-not $j.RealProg -and $j.Est -and -not $j.Done) {
            $el = ((Get-Date) - $j.Start).TotalSeconds
            Set-JobProg ([int](95 * (1 - [math]::Exp(-1.6 * $el / $j.Est)))) $false
        }
        if ($j.StopAt -and -not $j.Handle.IsCompleted -and ((Get-Date) - $j.StopAt).TotalSeconds -gt 15) { Abandon-Job; return }
        if ($j.Handle.IsCompleted -and $j.Queue.IsEmpty) { Complete-Job }
    } catch {
        Append-Log ('Внутренняя ошибка: ' + $_.Exception.Message)
    }
}

# Запасной поток для следующей задачи: открывается в фоне (OpenAsync), окно не ждёт.
$script:SpareRs = $null
function Open-SpareRunspace {
    if ($script:SpareRs) { return }
    try {
        $r = [runspacefactory]::CreateRunspace()
        $r.ApartmentState = [System.Threading.ApartmentState]::MTA
        $r.OpenAsync()
        $script:SpareRs = $r
    } catch {}
}
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(200)
$script:Timer.Add_Tick({ Tick-Job })

function Start-WorkJob {
    param(
        [string]$Title,
        [object[]]$Steps,
        [string]$ActionId = '',
        [bool]$NeedAdmin = $false,
        [string]$Risk = 'low',
        [string]$Warn = '',
        [bool]$SkipVerdict = $false,
        [bool]$NoRestore = $false,
        [scriptblock]$OnDone = $null,
        [bool]$IsDryRun = $false
    )
    # Возвращает $true, если задача запущена, и $false, если нет (занято, нет прав, пользователь отказался).
    $ui = $script:UI
    if ($script:Job -and -not $script:Job.Done) {
        Show-Msg 'Сейчас выполняется другая задача. Дождитесь её завершения или нажмите «Остановить» в журнале.' '' 'Information'
        return $false
    }
    # Режим «Пробный прогон» действует на ВСЕ задачи (кнопки любых вкладок, мастера, отмену):
    # вместо реальных шагов выполняется только печать предпросмотра, в системе ничего не меняется.
    if ((-not $IsDryRun) -and $ui.ChkDryRun.IsChecked) {
        $Steps = @(ConvertTo-DryRunSteps -Steps $Steps)
        $Title = 'Пробный прогон: ' + $Title
        $NeedAdmin = $false; $Risk = 'low'; $SkipVerdict = $true; $NoRestore = $true; $ActionId = ''
        $OnDone = { Show-Verdict 'info' 'Это был пробный прогон: ничего не изменялось в системе.' '' }
    }
    if ($NeedAdmin -and -not $script:IsAdmin) {
        # Без лишних вопросов: сразу перезапускаемся с правами администратора (Windows сама покажет запрос UAC).
        $then = ''; if ($ActionId -match '^[a-z0-9-]+$') { $then = 'act:' + $ActionId }
        Restart-AsAdmin $false $then
        return $false
    }
    if ($Risk -ne 'low') {
        $riskRu = 'средний'; if ($Risk -eq 'high') { $riskRu = 'высокий' }
        # Подтверждение спрашиваем только для действий с высоким риском (удаление программ, перезагрузка):
        # остальное запускается сразу, перед изменениями создаётся точка восстановления.
        if ($Risk -eq 'high') {
            $msg = $Title + "`r`n`r`nРиск: " + $riskRu + ".`r`n" + $Warn + "`r`n`r`nПродолжить?"
            if (-not (Confirm-Msg $msg)) { return $false }
        }
        if ((-not $NoRestore) -and $ui.ChkRestore.IsChecked -and $script:IsAdmin -and $ActionId -ne 'restore-point') {
            $Steps = @($script:RestoreStep) + $Steps
        }
    }
    $queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $cancel = [hashtable]::Synchronized(@{ Stop = $false })
    # Ускорение: поток для задачи открыт заранее, в фоне (Open-SpareRunspace). Иначе окно замирает на время его открытия.
    $rs = $null
    $sp = $script:SpareRs; $script:SpareRs = $null
    if ($sp) { try { if ($sp.RunspaceStateInfo.State -eq 'Opened') { $rs = $sp } elseif ($sp.RunspaceStateInfo.State -eq 'Opening') { $script:SpareRs = $sp } } catch {} }
    if (-not $rs) {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = [System.Threading.ApartmentState]::MTA
        $rs.Open()
    }
    try { [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { Open-SpareRunspace }) } catch {}
    $rs.SessionStateProxy.SetVariable('IsAdmin', $script:IsAdmin)
    $rs.SessionStateProxy.SetVariable('IsWin11', $script:IsWin11)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:WorkerCode).AddArgument($Steps).AddArgument($queue).AddArgument($cancel)
    $handle = $ps.BeginInvoke()
    $script:Job = @{
        PS = $ps; RS = $rs; Handle = $handle; Queue = $queue; Cancel = $cancel; Done = $false
        Text = (New-Object System.Text.StringBuilder); Exits = (New-Object System.Collections.ArrayList)
        Verdict = $null; ActionId = $ActionId; OnDone = $OnDone; Title = $Title; SkipVerdict = $SkipVerdict
        NeedAdmin = $NeedAdmin; UndoCode = $null; Data = (New-Object System.Collections.ArrayList)
        IsDryRun = ($IsDryRun -or [bool]$ui.ChkDryRun.IsChecked)
    }
    $script:Job.Start = Get-Date; $script:Job.ProgVal = 0; $script:Job.RealProg = $false
    $script:Job.Est = 60; try { $script:Job.Est = (Get-JobEstSec $ActionId @($Steps).Count) } catch {}
    $script:Timer.Start(); $ui.BtnStop.IsEnabled = $true
    Hide-Verdict
    $ui.BtnUndoLast.Visibility = 'Collapsed'
    $script:LastUndo = $null
    $ui.Prog.Visibility = 'Visible'
    $ui.Prog.IsIndeterminate = $false
    $ui.Prog.Value = 0
    $ui.TbProg.Text = '0 %'; $ui.TbProg.Visibility = 'Visible'
    Start-WebAnim $Title
    $ui.BtnStop.IsEnabled = $true
    # Журнал-паутина раскрывается во всех режимах: видно, что и в каком порядке делается.
    $ui.ExpLog.IsExpanded = $true
    Set-Status ('Выполняется: ' + $Title)
    Append-Log ('=== ' + $Title + ' ===')
    $script:Timer.Start()
    return $true
}
