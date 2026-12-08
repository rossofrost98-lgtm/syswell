#!/usr/bin/env python3
"""Статические проверки dist/WinHelper.ps1 и модулей src/ (без запуска PowerShell)."""
import re, sys, os
import xml.etree.ElementTree as ET
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fails = []
def fail(m): fails.append(m); print('FAIL:', m)
def ok(m): print('ok  :', m)

src = open(os.path.join(ROOT, 'dist/WinHelper.ps1'), encoding='utf-8-sig').read().replace('\r\n', '\n')

# --- XAML ---
xaml = re.search(r"\$script:Xaml = @'\n(.*?)\n'@", src, re.S).group(1)
try: ET.fromstring(xaml); ok('XAML well-formed')
except Exception as e: fail('XAML: ' + str(e))
names = re.findall(r'x:Name="([^"]+)"', xaml)
# PART_* - обязательные имена частей шаблонов WPF (Track, ProgressBar): в разных шаблонах они повторяются законно.
d = {n for n in names if names.count(n) > 1 and not n.startswith('PART_')}
(fail('duplicate x:Name: %s' % d) if d else ok('x:Name unique (%d)' % len(names)))
refs = set(re.findall(r'\$script:UI\.([A-Za-z_]\w*)', src)) | set(re.findall(r'\$ui\.([A-Za-z_]\w*)', src))
miss = sorted(r for r in refs if r not in names)
(fail('UI refs missing in XAML: %s' % miss) if miss else ok('all %d UI refs exist in XAML' % len(refs)))

# --- lang.json: PowerShell 5.1 ConvertFrom-Json не читает ключи, различающиеся только регистром ---
import json as _json
try:
    _lj = _json.load(open(os.path.join(ROOT, 'src/data/lang.json'), encoding='utf-8'))
    _dups = []
    for _lg, _tab in _lj.items():
        _seen = {}
        for _k in _tab:
            _seen.setdefault(_k.lower(), []).append(_k)
        _dups += ['%s: %s' % (_lg, v) for v in _seen.values() if len(v) > 1]
    (fail('lang.json keys differ only by case (PowerShell cannot read it): %s' % _dups) if _dups else ok('lang.json keys unique ignoring case'))
except Exception as e: fail('lang.json: ' + str(e))

# --- баланс скобок ---
def balance(text, label):
    i = 0; n = len(text); line = 1; stack = []; errs = []
    pairs = {')': '(', '}': '{', ']': '['}
    def sq(i):
        i += 1
        while i < n:
            if text[i] == "'":
                if i + 1 < n and text[i+1] == "'": i += 2; continue
                return i + 1
            i += 1
        return n
    def dq(i):
        i += 1
        while i < n:
            c = text[i]
            if c == '`': i += 2; continue
            if c == '"':
                if i + 1 < n and text[i+1] == '"': i += 2; continue
                return i + 1
            if c == '$' and i + 1 < n and text[i+1] == '(': i = sub(i + 2); continue
            i += 1
        return n
    def sub(i):
        d = 1
        while i < n and d > 0:
            c = text[i]
            if c == "'": i = sq(i); continue
            if c == '"': i = dq(i); continue
            if c == '(': d += 1
            elif c == ')': d -= 1
            i += 1
        return i
    while i < n:
        c = text[i]
        if c == '\n': line += 1; i += 1; continue
        if text.startswith('<#', i):
            j = text.find('#>', i + 2); line += text.count('\n', i, j); i = j + 2; continue
        if c == '#':
            j = text.find('\n', i)
            if j < 0: break
            i = j; continue
        if c == '@' and text[i+1:i+2] in ("'", '"') and text[i+2:i+3] == '\n':
            q = text[i+1]; j = text.find('\n' + q + '@', i + 2)
            if j < 0: errs.append(('unterminated here-string', line)); break
            line += text.count('\n', i, j + 1); i = j + 3; continue
        if c == "'": j = sq(i); line += text.count('\n', i, j); i = j; continue
        if c == '"': j = dq(i); line += text.count('\n', i, j); i = j; continue
        if c == '`': i += 2; continue
        if c in '({[': stack.append((c, line))
        elif c in ')}]':
            if not stack or stack[-1][0] != pairs[c]:
                errs.append(('unexpected ' + c, line)); 
                if stack: stack.pop()
            else: stack.pop()
        i += 1
    errs += [('unclosed ' + s[0], s[1]) for s in stack]
    (fail('%s brackets: %s' % (label, errs[:5])) if errs else ok('%s brackets balanced' % label))

balance(src, 'MAIN')
worker = re.search(r"\$script:WorkerCode = @'\n(.*?)\n'@", src, re.S).group(1)
balance(worker, 'WORKER')
for f in sorted(os.listdir(os.path.join(ROOT, 'src'))):
    if f.endswith('.ps1') and f not in ('20_data.ps1',):
        balance(open(os.path.join(ROOT, 'src', f), encoding='utf-8').read(), 'src/' + f)

# --- here-string, ловушка "$var:" ---
opens = len(re.findall(r"@'\n", src)) + len(re.findall(r'@"\n', src))
closes = len(re.findall(r"\n'@", src)) + len(re.findall(r'\n"@', src))
(ok('here-strings paired (%d)' % opens) if opens == closes else fail('here-string mismatch %d/%d' % (opens, closes)))
bad = []
for k, l in enumerate(src.split('\n'), 1):
    for mm in re.finditer(r'"([^"\n]*)"', l):
        for v in re.finditer(r'\$(?!script:|global:|env:|using:|local:|private:)([A-Za-z_]\w*):(?!\s*[\\/])', mm.group(1)):
            bad.append(k)
(fail('"$var:" traps at lines %s' % bad[:5]) if bad else ok('no "$var:" interpolation traps'))

# --- действия ---
tok = r"(?:'(?:[^']|'')*'|\$\w+)"
calls = [m.start() for m in re.finditer(r'(?m)^Add-Action\s', src)]
good = sum(1 for p in calls if re.match(r'Add-Action\s+' + r'\s+'.join([tok]*7) + r'\s+@\(', src[p:p+4000]))
(ok('Add-Action well-formed: %d/%d' % (good, len(calls))) if good == len(calls) else fail('Add-Action malformed: %d/%d' % (good, len(calls))))
ids = re.findall(r"(?m)^Add-Action\s+'([^']+)'", src)
(ok('action ids unique (%d)' % len(ids)) if len(ids) == len(set(ids)) else fail('duplicate action ids'))
used = set(re.findall(r"Invoke-FixAction\s+'([^']+)'", src))
m_ = [u for u in used if u not in ids]
(fail('Invoke-FixAction unknown ids: %s' % m_) if m_ else ok('Invoke-FixAction ids exist'))
wf = set(re.findall(r'(?m)^function\s+([\w-]+)', worker))
fns = set(re.findall(r"S-Fn\s+'([^']+)'", src))
mf = [f for f in fns if f not in wf]
(fail('S-Fn targets missing in worker: %s' % mf) if mf else ok('S-Fn targets exist in worker (%d)' % len(fns)))
(ok('worker MAIN LOOP marker present') if '# ===== MAIN LOOP =====' in worker else fail('worker marker missing'))

# --- ядро не должно знать про интерфейс ---
core = open(os.path.join(ROOT, 'src/10_core.ps1'), encoding='utf-8').read()
leak = re.findall(r'\$script:(?:UI|Window|Job|Timer)\b|System\.Windows\.', core)
(fail('core references UI/runtime: %s' % set(leak)) if leak else ok('core has no UI/runtime references'))

# --- функции ---
defined = set(re.findall(r'(?im)^\s*function\s+([A-Za-z][\w-]*)', src))
# Функции, вынесенные в Supernova.dat как данные (бот-команды): определяются из текста
# при включённом боте, поэтому в dist/WinHelper.ps1 их как function нет — читаем из .dat.
try:
    dat = open(os.path.join(ROOT, 'dist/Supernova.dat'), encoding='utf-8').read()
    defined |= set(re.findall(r'(?im)^\s*function\s+(?:script:)?([A-Za-z][\w-]*)', dat))
except OSError:
    pass
called = set(re.findall(r'(?m)(?:^|[\s({;|])((?:Show|Confirm|Append|Set|Start|Update|Refresh|Apply|Build|Fill|Install|Need|Invoke|Open|Restart|Process|Complete|Tick|Find|Format|Add|Convert|Escape|Test|Summarize|Hide|New|Initialize|Protect)-[A-Za-z]+)\b', src))
std = set('''Add-AppxProvisionedPackage New-LocalUser Set-LocalUser New-SmbShare Start-Service Stop-Service Restart-Service Start-Process Stop-Process Test-Path New-Item New-Object Add-Type Add-Content Format-Table Set-ItemProperty Get-ItemProperty Set-DnsClientServerAddress Add-PrinterPort Add-Printer Set-Printer Remove-Printer Add-AppxPackage Update-MpSignature Start-MpScan Enable-ComputerRestore Start-Sleep Set-Content Test-Connection Test-NetConnection Set-ExecutionPolicy Add-Capability Add-Action Optimize-Volume Format-List Format-Hint Initialize-ErrorIndex Set-Service Invoke-RestMethod New-ItemProperty New-ScheduledTaskAction New-ScheduledTaskSettingsSet New-ScheduledTaskTrigger New-TimeSpan Add-Member Add-PrinterDriver Invoke-WebRequest New-NetFirewallRule New-SelfSignedCertificate Set-AuthenticodeSignature New-ScheduledTaskPrincipal Start-ScheduledTask Set-NetConnectionProfile Enable-NetFirewallRule New-PSDrive Confirm-SecureBootUEFI Get-StorageReliabilityCounter Set-WinUserLanguageList'''.split())
unk = sorted(c for c in called if c not in defined and c not in std)
(fail('functions called but not defined: %s' % unk) if unk else ok('all custom function calls resolve'))


# --- защита от повторения "кракозябр": лишний символ BOM внутри файла, либо отсутствие BOM
# у отдельно запускаемых .ps1 файлов (это и была причина поломки 2026-xx-xx) ---
stray = [i for i, ch in enumerate(src) if ch == '\ufeff']
if stray: fail('stray BOM character(s) inside dist/WinHelper.ps1 at %s' % stray[:5])
else: ok('no stray BOM characters inside dist/WinHelper.ps1')

ROOT2 = os.path.dirname(ROOT)
no_bom = []
for base in ('src', 'tests', 'lab', 'build'):
    bdir = os.path.join(ROOT, base)
    if not os.path.isdir(bdir): continue
    for dirpath, _, files in os.walk(bdir):
        for f in files:
            if not f.endswith('.ps1'): continue
            fp = os.path.join(dirpath, f)
            with open(fp, 'rb') as fh:
                if fh.read(3) != b'\xef\xbb\xbf': no_bom.append(os.path.relpath(fp, ROOT))
if no_bom:
    fail('*.ps1 files without UTF-8 BOM (Windows PowerShell 5.1 will garble Cyrillic text in them): %s' % no_bom)
else:
    ok('all standalone *.ps1 files (src/tests/lab/build) have UTF-8 BOM')


# --- защита от повторения класса ошибок "return ,$x.ToArray()" (PowerShell не разворачивает такой массив
# при обращении через @(...), из-за чего функция с одним результатом "рассыпается" на поля, а с несколькими
# результатами @() даёт массив из одного элемента вместо настоящего списка). Разрешено только в New-DT,
# где это специально нужно (DataTable сам перечисляем построчно, и без запятой пришлось бы хуже). ---
suspicious = []
UI_PARTS = sorted('src/' + f for f in os.listdir(os.path.join(ROOT, 'src')) if re.match(r'6\d[a-z]?_ui_.*\.ps1$', f))
for fname in ['src/10_core.ps1', 'src/30_actions.ps1', 'src/40_worker.ps1'] + UI_PARTS:
    text = open(os.path.join(ROOT, fname), encoding='utf-8').read()
    for m in re.finditer(r'(?m)^\s*return\s+,', text):
        line_no = text.count('\n', 0, m.start()) + 1
        line = text.splitlines()[line_no - 1]
        if 'return ,$dt' in line:
            continue
        suspicious.append('%s:%d: %s' % (fname, line_no, line.strip()))
if suspicious:
    fail('suspicious "return ,X.ToArray()" pattern found (likely breaks @() at call site): %s' % suspicious)
else:
    ok('no suspicious "return ,X.ToArray()" patterns outside New-DT')

# --- защита от повторения регресса "потерялся фильтр строк-спиннеров при рефакторинге" ---
worker = open(os.path.join(ROOT, 'src/40_worker.ps1'), encoding='utf-8').read()
markers = ["'^[\\|/-]+$'", "'^[\\s█▒░▓]+$'"]
missing_m = [m for m in markers if m not in worker]
if missing_m:
    fail('worker is missing spinner/progress-bar filter pattern(s): %s' % missing_m)
else:
    ok('worker still filters spinner/progress-bar characters')


# --- защита от повторения регресса "потерялся вызов Undo при правке действия". Этот же список
# ПОВТОРНО проверяется настоящим Pester-тестом (tests/Actions.Tests.ps1) на реальной Windows -
# здесь, без Windows, дополнительная быстрая страховка. ---
actions_src = open(os.path.join(ROOT, 'src/30_actions.ps1'), encoding='utf-8').read()
undoable_ids = ['dns-public', 'proxy-user-off', 'highperf', 'hibernate-off', 'show-ext', 'reboot-now']
missing_undo = []
for aid in undoable_ids:
    m = re.search(r"Add-Action '" + re.escape(aid) + r"'.*?(?=\r?\nAdd-Action '|\Z)", actions_src, re.S)
    if not m or not re.search(r'(?<![\w-])Undo(?![\w-])', m.group(0)):
        missing_undo.append(aid)
if missing_undo:
    fail('actions missing a call to Undo (lost "undo" capability): %s' % missing_undo)
else:
    ok('all 5 "undoable" actions still call Undo (%s)' % ', '.join(undoable_ids))


# --- мастера сценариев: каждый шаг должен ссылаться на реально существующий Id действия
# (та же проверка встроена в Test-AppIntegrity и реально выполняется тестами/SelfTest на Windows -
# здесь, без Windows, быстрая дополнительная страховка на уровне текста файла). ---
actions_src2 = open(os.path.join(ROOT, 'src/30_actions.ps1'), encoding='utf-8').read()
all_ids = set(re.findall(r"(?m)^Add-Action\s+'([^']+)'", actions_src2))
wiz_problems = []
for wm in re.finditer(r"Add-Wizard\s+'([^']+)'.*?@\((.*?)\n\)\r?\n", actions_src2, re.S):
    wid = wm.group(1)
    step_ids = re.findall(r"ActionId\s*=\s*'([^']+)'", wm.group(2))
    if not step_ids:
        wiz_problems.append('wizard %s: no steps found' % wid)
    for said in step_ids:
        if said not in all_ids:
            wiz_problems.append('wizard %s: unknown action id %s' % (wid, said))
if wiz_problems:
    fail('wizard step problems: %s' % wiz_problems)
else:
    ok('all wizard steps reference existing action ids')


# --- защита от "кракозябр" в диагностике прокси: вывод netsh.exe идёт в кодировке OEM консоли, и
# в оконном приложении без консоли выставить [Console]::OutputEncoding не удаётся - русский текст
# превращается в "кракозябры". Поэтому прокси WinHTTP читается ИЗ РЕЕСТРА (Get-WinHttpProxy), а не
# из вывода netsh. Эта проверка не даёт вернуть старый способ в будущем. ---
worker_src = open(os.path.join(ROOT, 'src/40_worker.ps1'), encoding='utf-8').read()
if 'netsh.exe winhttp show proxy' in worker_src:
    fail('worker reads netsh winhttp output directly - в оконном приложении это даёт "кракозябры"; читайте прокси из реестра через Get-WinHttpProxy')
elif 'function Get-WinHttpProxy' not in worker_src:
    fail('helper Get-WinHttpProxy not found (test itself is stale)')
else:
    ok('WinHTTP proxy read from registry (Get-WinHttpProxy), no netsh OEM output - no garbled-text risk')

# --- исправления 1.8.1: эти проверки не дают вернуться найденным ошибкам ---
ui_src = ''.join(open(os.path.join(ROOT, f), encoding='utf-8-sig').read() for f in UI_PARTS)
act_src = open(os.path.join(ROOT, 'src/30_actions.ps1'), encoding='utf-8-sig').read()
# 1) обработчики мастера не должны использовать GetNewClosure(): у замыкания своя область $script:
(fail('GetNewClosure() used in UI (wizard callbacks lose $script: scope)') if re.search(r'\}\s*\.GetNewClosure\(', ui_src) else ok('no GetNewClosure() in UI'))
# 2) «Пробный прогон» должен обрабатываться централизованно в Start-WorkJob
m = re.search(r'function Start-WorkJob \{(.*?)\n\}', ui_src, re.S)
(ok('Start-WorkJob handles dry-run for every task') if m and 'ChkDryRun' in m.group(1) and 'ConvertTo-DryRunSteps' in m.group(1) else fail('Start-WorkJob does not handle ChkDryRun'))
# 3) вывод sfc.exe читается как Unicode
sfc_steps = re.findall(r"S-Exe 'sfc\.exe' @\('/scannow'\)( '\w+')?\)", act_src)
(ok('all sfc.exe steps read output as unicode (%d)' % len(sfc_steps)) if sfc_steps and all(x == " 'unicode'" for x in sfc_steps) else fail('sfc.exe step without unicode encoding'))
# 4) в тексте shutdown /c нет двойных кавычек (PowerShell 5.1 рвёт такой аргумент)
sh = re.search(r"shutdown /r /t 30 /c '([^']*)'", act_src)
(ok('shutdown comment has no double quotes') if sh and '"' not in sh.group(1) else fail('shutdown /c comment contains double quotes or not found'))

print('\nRESULT:', 'FAILED (%d)' % len(fails) if fails else 'ALL STATIC CHECKS PASSED')
sys.exit(1 if fails else 0)
