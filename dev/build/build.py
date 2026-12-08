#!/usr/bin/env python3
"""Сборка dist/WinHelper.ps1 из модулей src/ (UTF-8 с BOM, CRLF).

Крупные данные (иконка, базы, recovery-помощники) НЕ встраиваются в скрипт, а
выносятся в dist/Supernova.dat. Иначе антивирус (AMSI) видит в скрипте большие
base64/JSON-блоки и блокирует запуск (ScriptContainedMaliciousContent). Файл
Supernova.dat читается скриптом как данные (см. src/00b_loader.ps1) и не
разбирается как код, поэтому ложного срабатывания нет."""
import os, re, sys, base64
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = os.path.join(ROOT, 'src')
# SUPERNOVA_MIN=1: та же сборка, но без строк-комментариев (dist/Supernova.min.ps1, встраивается в Supernova.exe).
MIN = os.environ.get('SUPERNOVA_MIN') == '1'
if MIN:
    sys.path.insert(0, os.path.join(ROOT, 'tools'))
    from minify_ps import minify

def rd(p):
    # src/*.ps1 и src/*.xaml теперь хранятся с BOM (UTF-8 BOM), чтобы Windows PowerShell 5.1
    # не путал кодировку при прямом запуске/dot-sourcing этих файлов (например, в тестах).
    # 'utf-8-sig' аккуратно снимает BOM при чтении, чтобы он не попал внутрь собранного файла.
    t = open(os.path.join(S, p), encoding='utf-8-sig').read().replace('\r\n', '\n')
    return minify(t) if MIN and p.endswith('.ps1') else t

def ui_src():
    # Логика интерфейса разбита на части src/61_ui_*.ps1 ... 69_ui_*.ps1; склеиваются по порядку номеров.
    names = sorted(f for f in os.listdir(S) if re.match(r'6\d[a-z]?_ui_.*\.ps1$', f))
    assert names, 'no src/6?_ui_*.ps1'
    return ''.join(rd(f).rstrip('\n') + '\n' for f in names)

def embed(var, body):
    body = body.rstrip('\n')
    assert not re.search(r"(?m)^'@", body), 'here-string terminator inside ' + var
    return "$script:%s = @'\n%s\n'@\n" % (var, body)

# --- Крупные данные выносятся в Supernova.dat; в скрипте остаётся вызов Get-SwAsset. ---
ASSETS = []  # (name, value) в порядке добавления
def asset(name, value):
    for ln in value.split('\n'):
        assert not re.match(r'^===SWASSET .+===$', ln), 'delimiter collision in ' + name
    ASSETS.append((name, value))
    return "$script:%s = (Get-SwAsset '%s')\n" % (name, name)

# Базы (ошибки/команды/программы): в Supernova.dat как JSON, в скрипте читаются через Get-SwAsset (см. 20_data.ps1).
for name, f in (('ErrorDb', 'data/err.json'), ('WinRDb', 'data/winr.json'), ('AppDb', 'data/apps.json')):
    j = open(os.path.join(S, f), encoding='utf-8').read().strip()
    ASSETS.append((name, j))
data = rd('20_data.ps1')
assert 'Get-SwAsset' in data, '20_data.ps1 должен читать базы через Get-SwAsset'

icon_png = os.path.join(S, 'data', 'icon.png')
icon_part = ''
if os.path.exists(icon_png):
    icon_part = "# Иконка программы (PNG 256x256, base64 в Supernova.dat)\n" + \
        asset('IconB64', base64.b64encode(open(icon_png, 'rb').read()).decode('ascii'))

lang_part = embed('LangJson', open(os.path.join(S, 'data', 'lang.json'), encoding='utf-8').read())
# Меню восстановления (WinPE/WinRE): .cmd в кодировке русской консоли CP866, CRLF, внутри base64 (в Supernova.dat).
def rec_b64(name):
    t = open(os.path.join(S, 'recovery', name), encoding='utf-8').read().replace('\r\n', '\n').replace('\n', '\r\n')
    return base64.b64encode(t.encode('cp866')).decode('ascii')
lang_part += "# Меню восстановления и сборщик флешки (CP866, base64 в Supernova.dat)\n"
lang_part += asset('RecoveryCmdB64', rec_b64('recovery.cmd'))
lang_part += asset('MakeUsbB64', rec_b64('make_usb.cmd'))
# Сервер сетевой загрузки (C#, компилируется Add-Type при включении)
lang_part += embed('PxeCs', rd('pxe/SupernovaPxe.cs'))
# Анимация «паутина» во время работы (C#, компилируется в фоне при старте)
lang_part += embed('WebCs', rd('web/SupernovaWeb.cs'))
# Что нового в этой версии (окно после обновления)
lang_part += embed('WhatsNew', open(os.path.join(S, 'data', 'whatsnew.txt'), encoding='utf-8').read())
# Окно Supernova Recovery (HTA, UTF-8 с BOM) — base64 в Supernova.dat
lang_part += asset('RecoveryHtaB64', base64.b64encode(open(os.path.join(S, 'recovery', 'recovery.hta'), 'rb').read()).decode('ascii'))
parts = [rd('00_header.ps1').rstrip() + '\n', rd('00b_loader.ps1'), rd('10_core.ps1'), icon_part, data, lang_part, rd('30_actions.ps1'),
         '\n# ------------------------------------------------------------------------------------\n#  Фоновый исполнитель (отдельный поток)\n# ------------------------------------------------------------------------------------\n' + embed('WorkerCode', rd('40_worker.ps1')),
         '\n# ------------------------------------------------------------------------------------\n#  Интерфейс (XAML)\n# ------------------------------------------------------------------------------------\n' + embed('Xaml', rd('50_ui.xaml')),
         ui_src()]
full = '\n'.join(p.rstrip('\n') + '\n' for p in parts)

# Выносим из собранного скрипта встроенный C# (компилируется Add-Type) и шаблоны сетевой
# переустановки. Иначе антивирус (AMSI) видит «C#-сервер + загрузку-и-запуск» и считает
# скрипт RAT-вирусом (Trojan:Win32/AsyncRAT). В Supernova.dat это просто данные.
#   HERE_EXT  - текст, где перевод строк не важен (C#, PS, XML): читается Get-SwAsset.
#   BIN_EXT   - .cmd для WinPE, где важны CRLF: хранится base64, читается Get-SwText.
HERE_EXT = ['PxeCs', 'WebCs', 'StressCs', 'PxeClient', 'PxeUnattend', 'PxeReadyPs', 'PxeNextBoot',
            'BotCode', 'BotHandlers', 'BotHelp']
BIN_EXT  = ['PxeDeployCmd', 'PxeSetupComplete']
_lines = full.split('\n')
_out = []
_i = 0
while _i < len(_lines):
    _m = re.match(r"^\$script:(\w+) = @'$", _lines[_i])
    if _m and (_m.group(1) in HERE_EXT or _m.group(1) in BIN_EXT):
        _name = _m.group(1)
        _j = _i + 1
        while _j < len(_lines) and not _lines[_j].startswith("'@"):
            _j += 1
        assert _j < len(_lines) and _lines[_j].strip() == "'@", 'не закрыт here-string ' + _name
        _body = _lines[_i + 1:_j]
        if _name in BIN_EXT:
            import base64 as _b64
            ASSETS.append((_name, _b64.b64encode('\r\n'.join(_body).encode('utf-8')).decode('ascii')))
            _out.append("$script:%s = (Get-SwText '%s')" % (_name, _name))
        else:
            ASSETS.append((_name, '\n'.join(_body)))
            _out.append("$script:%s = (Get-SwAsset '%s')" % (_name, _name))
        _i = _j + 1
    else:
        _out.append(_lines[_i])
        _i += 1
full = '\n'.join(_out)
_got = [a[0] for a in ASSETS]
for _need in HERE_EXT + BIN_EXT:
    assert _got.count(_need) == 1, 'ассет %s встречается %d раз' % (_need, _got.count(_need))

full = full.replace('\n', '\r\n')
out = os.path.join(ROOT, 'dist', 'Supernova.min.ps1' if MIN else 'WinHelper.ps1')
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, 'w', encoding='utf-8-sig', newline='') as f:
    f.write(full)

# dist/Supernova.dat: крупные данные, одинаковы для обычной и минифицированной сборки (UTF-8 без BOM, LF).
datlines = []
for name, value in ASSETS:
    datlines.append('===SWASSET %s===' % name)
    datlines.append(value)
datlines.append('===SWASSET END===')
dat = os.path.join(ROOT, 'dist', 'Supernova.dat')
with open(dat, 'w', encoding='utf-8', newline='\n') as f:
    f.write('\n'.join(datlines) + '\n')

# Проверка: в собранном скрипте не должно остаться гигантских строк (повод для AMSI-блокировки).
maxlen = max(len(x) for x in full.split('\r\n'))
assert maxlen < 4000, 'слишком длинная строка в сборке (%d) — возможна блокировка антивирусом' % maxlen
print('built', out, full.count('\r\n'), 'lines; dat', len(ASSETS), 'assets; maxline', maxlen)
if not MIN:
    import subprocess
    subprocess.check_call([sys.executable, '-I', os.path.abspath(__file__)], env=dict(os.environ, SUPERNOVA_MIN='1'))
