import re, os
A = '/home/claude/app/'
p1 = open(A + 'p1.ps1', encoding='utf-8').read()
p2 = open(A + 'p2.ps1', encoding='utf-8').read()
p3 = open(A + 'p3.ps1', encoding='utf-8').read()

DASH = '# ------------------------------------------------------------------------------------\n'

def cut_idx(text, title):
    i = text.index(title)
    j = text.rfind(DASH, 0, i)
    return j

def balanced_end(text, start):
    """индекс сразу после закрывающей } для первой { после start (строки/комментарии пропускаются)"""
    n = len(text); i = text.index('{', start); depth = 0
    def skip_single(i):
        i += 1
        while i < n:
            if text[i] == "'":
                if i + 1 < n and text[i+1] == "'": i += 2; continue
                return i + 1
            i += 1
        return n
    def skip_double(i):
        i += 1
        while i < n:
            c = text[i]
            if c == '`': i += 2; continue
            if c == '"':
                if i + 1 < n and text[i+1] == '"': i += 2; continue
                return i + 1
            if c == '$' and i + 1 < n and text[i+1] == '(':
                d = 1; i += 2
                while i < n and d > 0:
                    if text[i] == "'": i = skip_single(i); continue
                    if text[i] == '"': i = skip_double(i); continue
                    if text[i] == '(': d += 1
                    elif text[i] == ')': d -= 1
                    i += 1
                continue
            i += 1
        return n
    while i < n:
        c = text[i]
        if c == '#':
            i = text.find('\n', i); 
            if i < 0: return n
            continue
        if c == "'": i = skip_single(i); continue
        if c == '"': i = skip_double(i); continue
        if c == '`': i += 2; continue
        if c == '{': depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0: return i + 1
        i += 1
    raise SystemExit('unbalanced')

def extract_func(text, name):
    m = re.search(r'(?m)^function\s+' + re.escape(name) + r'\b', text)
    if not m: raise SystemExit('no function ' + name)
    end = balanced_end(text, m.start())
    # включить хвостовой перевод строки
    if text[end:end+1] == '\n': end += 1
    return m.start(), end

def take_func(text, name):
    s, e = extract_func(text, name)
    body = text[s:e]
    return text[:s] + text[e:], body

# ---------- p1 ----------
i_globals = cut_idx(p1, '#  Глобальные значения')
i_data = cut_idx(p1, '#  Данные из документа')
i_steps = cut_idx(p1, '#  Шаги действий')
i_worker = cut_idx(p1, '#  Фоновый исполнитель')
header = p1[:i_data]
data = p1[i_data:i_steps]
actions = p1[i_steps:i_worker]
worker_blk = p1[i_worker:]
m = re.search(r"\$script:WorkerCode = @'\n(.*?)\n'@", worker_blk, re.S)
worker = m.group(1) + '\n'

# заголовок: параметр SelfTest, версия
i = header.index('#>') + 2
header = header[:i] + "\n\nparam([switch]$SelfTest)\n" + header[i:]
header = header.replace("$script:AppVersion = '1.0'", "$script:AppVersion = '1.1'")
header = header.replace('ПОМОЩНИК WINDOWS (WinHelper) 1.0', 'ПОМОЩНИК WINDOWS (WinHelper) 1.1')

# функции ядра из p1
core_parts = []
data, f = take_func(data, 'New-DT'); core_parts.append(f)
for nm in ('SB', 'S-Exe', 'S-Ps', 'S-Fn', 'Q'):
    actions, f = take_func(actions, nm); core_parts.append(f)

# маркер главного цикла воркера (для тестов)
assert "foreach ($st in $Steps) {" in worker
worker = worker.replace("foreach ($st in $Steps) {", "# ===== MAIN LOOP =====\nforeach ($st in $Steps) {", 1)

# в данные: индекс ошибок
data = data.replace("\nfunction New-DT", "\nfunction New-DT")
data += "\nInitialize-ErrorIndex -ErrorDb $script:ErrorDb\n"

# ---------- p2 -> xaml ----------
m = re.search(r"\$script:Xaml = @'\n(.*?)\n'@", p2, re.S)
xaml = m.group(1) + '\n'
anchor = '<Button x:Name="BtnLogClear"'
assert anchor in xaml
btn = '<Button x:Name="BtnReport" DockPanel.Dock="Right" Style="{StaticResource BtnGhost}" Padding="10,3" Margin="6,0,0,0" Content="Сообщить об ошибке"/>\n              '
xaml = xaml.replace(anchor, btn + anchor, 1)

# ---------- p3 ----------
ui = p3
for nm in ('Escape-Like', 'Format-Hint', 'Find-ErrorHints', 'Get-Verdict', 'ConvertFrom-WingetTable',
           'Test-IsStoreId', 'PsWith', 'Get-ScopeArgs', 'Build-InstallStep', 'Summarize-Install', 'Escape-Filter'):
    ui, f = take_func(ui, nm)
    if nm not in ('Get-ScopeArgs', 'Build-InstallStep', 'Summarize-Install', 'Escape-Filter'):
        core_parts.append(f)

# цикл построения индекса ошибок (переехал в Initialize-ErrorIndex)
a = ui.index('$script:ErrHex = @{}')
b = ui.index('function Format-Hint') if 'function Format-Hint' in ui else None
# после удаления функций цикл заканчивается перед следующим разделом
c = ui.index('# ------------------------------------------------------------------------------------\n#  Вердикты')
sec = ui.rfind(DASH, 0, a)
ui = ui[:sec] + ui[c:]
# пустой раздел «Вердикты» (функция уже вынесена): убираем заголовок
d = ui.index('#  Вердикты')
d0 = ui.rfind(DASH, 0, d)
d1 = ui.index('# ------------------------------------------------------------------------------------\n#  Запуск задач в фоне')
ui = ui[:d0] + ui[d1:]

wrappers = r'''function Build-InstallStep([string]$id, [string]$source) {
    $silent = [bool]$script:UI.ChkSilent.IsChecked
    $scopeIdx = [int]$script:UI.CmbScope.SelectedIndex
    $a = Build-InstallArgs -Id $id -Source $source -Silent $silent -ScopeIndex $scopeIdx
    return (S-Exe 'winget.exe' ([string[]]$a) 'utf8')
}

function Summarize-Install([string]$t, $exits, [string]$word) {
    $s = Get-InstallSummary -Text $t -Exits $exits -Word $word
    Show-Verdict $s.Level $s.Text $s.Hints
}

'''
assert 'function Get-CheckedRows' in ui
ui = ui.replace('function Get-CheckedRows', wrappers + 'function Get-CheckedRows', 1)

# необработанные исключения: полный текст
ui = ui.replace("try { Append-Log ('Внутренняя ошибка интерфейса: ' + $e.Exception.Message) } catch {}",
                "try { Append-Log ('Внутренняя ошибка интерфейса: ' + $e.Exception.ToString()) } catch {}")

# отчёт об ошибке
report = r'''
# ------------------------------------------------------------------------------------
#  Отчёт об ошибке (для отправки разработчику)
# ------------------------------------------------------------------------------------
function New-BugReport {
    try {
        $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
        $tmp = Join-Path $env:TEMP ('WinHelper_report_' + $ts)
        [void](New-Item -ItemType Directory -Force -Path $tmp)
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add('WinHelper ' + $script:AppVersion)
        [void]$lines.Add('Date: ' + (Get-Date).ToString('s'))
        try {
            $os = Get-CimInstance Win32_OperatingSystem
            [void]$lines.Add('OS: ' + $os.Caption + ' ' + $os.Version + ' build ' + $os.BuildNumber + ' ' + $os.OSArchitecture)
        } catch {}
        [void]$lines.Add('Culture: ' + (Get-Culture).Name + '; UI culture: ' + (Get-UICulture).Name)
        [void]$lines.Add('PowerShell: ' + $PSVersionTable.PSVersion + '; CLR: ' + $PSVersionTable.CLRVersion)
        [void]$lines.Add('Admin: ' + $script:IsAdmin)
        $wgv = ''
        if (Get-WingetPath) { try { $wgv = ((& winget --version 2>$null) | Out-String).Trim() } catch {} }
        [void]$lines.Add('winget: ' + $wgv)
        if ($null -ne $script:Job) {
            [void]$lines.Add('Last task: ' + $script:Job.Title + ' (id ' + $script:Job.ActionId + ')')
            $codes = @($script:Job.Exits | ForEach-Object { [string]$_.Code }) -join ', '
            [void]$lines.Add('Exit codes: ' + $codes)
        }
        Set-Content -Path (Join-Path $tmp 'info.txt') -Value (Protect-Text ($lines -join "`r`n")) -Encoding UTF8
        $log = ''
        if (Test-Path $script:LogFile) { $log = (Get-Content -Path $script:LogFile -Tail 500 -Encoding UTF8) -join "`r`n" }
        Set-Content -Path (Join-Path $tmp 'log_tail.txt') -Value (Protect-Text $log) -Encoding UTF8
        if ($null -ne $script:Job) {
            Set-Content -Path (Join-Path $tmp 'last_task_output.txt') -Value (Protect-Text $script:Job.Text.ToString()) -Encoding UTF8
        }
        $desk = [Environment]::GetFolderPath('Desktop')
        $zip = Join-Path $desk ('WinHelper_report_' + $ts + '.zip')
        Compress-Archive -Path (Join-Path $tmp '*') -DestinationPath $zip -Force
        Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
        Append-Log ('Отчёт об ошибке сохранён: ' + $zip)
        Show-Msg ('Отчёт сохранён на рабочем столе:' + "`r`n" + $zip + "`r`n`r`nВ нём: версия программы, сведения о системе, последние строки журнала и вывод последней задачи. Имя пользователя, имя ПК, IP- и MAC-адреса заменены. Откройте архив и проверьте содержимое перед отправкой.")
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $zip + '"')
    } catch {
        Show-Msg ('Не удалось создать отчёт: ' + $_.Exception.Message) '' 'Warning'
    }
}
$script:UI.BtnReport.Add_Click({ New-BugReport })

'''
marker = '# ------------------------------------------------------------------------------------\n#  Переключение разделов'
assert marker in ui
ui = ui.replace(marker, report + marker, 1)

# SelfTest
old_end = ui.index("[void]$script:Window.ShowDialog()")
selftest = r'''if ($SelfTest) {
    $problems = @(Test-AppIntegrity -Actions $script:Actions -WorkerCode $script:WorkerCode -ErrorDb $script:ErrorDb -WinRDb $script:WinRDb -AppDb $script:AppDb)
    Write-Host ('WinHelper ' + $script:AppVersion + ' SelfTest')
    Write-Host ('Actions: ' + $script:Actions.Count + ', error-db rows: ' + $script:ErrorDb.Count + ', WinR commands: ' + $script:WinRDb.Count + ', catalog apps: ' + $script:AppDb.Count)
    Write-Host ('Admin: ' + $script:IsAdmin + '; winget: ' + [bool](Get-Command winget -ErrorAction SilentlyContinue) + '; Windows build: ' + $script:OsBuild)
    foreach ($pr in $problems) { Write-Host ('PROBLEM: ' + $pr) }
    if ($problems.Count -eq 0) { Write-Host 'SelfTest OK'; exit 0 }
    Write-Host ('SelfTest FAILED: ' + $problems.Count + ' problem(s)')
    exit 1
}
'''
ui = ui[:old_end] + selftest + ui[old_end:]

# ---------- запись ----------
S = 'src/'
core_header = '''# =====================================================================================
#  ЯДРО (без интерфейса): чистые функции, которые можно тестировать отдельно
#  Зависимости: переменные $script:IsAdmin и $script:ErrorDb/$script:ErrHex/$script:ErrDec
#  (их задаёт вызывающий код или функция Initialize-ErrorIndex).
# =====================================================================================

'''
open(S + '00_header.ps1', 'w', encoding='utf-8').write(header)
open(S + '10_core.ps1', 'w', encoding='utf-8').write(core_header + '\n'.join(c.rstrip() + '\n' for c in core_parts) + '\n__CORE_NEW__\n')
open(S + '20_data.ps1', 'w', encoding='utf-8').write(data)
open(S + '30_actions.ps1', 'w', encoding='utf-8').write(actions)
open(S + '40_worker.ps1', 'w', encoding='utf-8').write(worker)
open(S + '50_ui.xaml', 'w', encoding='utf-8').write(xaml)
open(S + '60_ui.ps1', 'w', encoding='utf-8').write(ui)
for f in sorted(os.listdir(S)):
    if os.path.isfile(S + f): print(f, os.path.getsize(S + f))
