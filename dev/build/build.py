#!/usr/bin/env python3
"""Сборка dist/WinHelper.ps1 из модулей src/ (UTF-8 с BOM, CRLF)."""
import os, re, sys, base64
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = os.path.join(ROOT, 'src')
# SYSWELL_MIN=1: та же сборка, но без строк-комментариев (dist/Syswell.min.ps1, встраивается в Syswell.exe).
MIN = os.environ.get('SYSWELL_MIN') == '1'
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
    names = sorted(f for f in os.listdir(S) if re.match(r'6\d_ui_.*\.ps1$', f))
    assert names, 'no src/6?_ui_*.ps1'
    return ''.join(rd(f).rstrip('\n') + '\n' for f in names)

def embed(var, body):
    body = body.rstrip('\n')
    assert not re.search(r"(?m)^'@", body), 'here-string terminator inside ' + var
    return "$script:%s = @'\n%s\n'@\n" % (var, body)

data = rd('20_data.ps1')
for ph, f in (('__ERRORDB__', 'data/err.json'), ('__WINRDB__', 'data/winr.json'), ('__APPDB__', 'data/apps.json')):
    assert ph in data
    j = open(os.path.join(S, f), encoding='utf-8').read().strip()
    assert not re.search(r"(?m)^'@", j)
    data = data.replace(ph, j)

icon_png = os.path.join(S, 'data', 'icon.png')
icon_part = ''
if os.path.exists(icon_png):
    icon_part = "# Иконка программы (PNG 256x256, base64)\n$script:IconB64 = '" + base64.b64encode(open(icon_png, 'rb').read()).decode('ascii') + "'\n"

lang_part = embed('LangJson', open(os.path.join(S, 'data', 'lang.json'), encoding='utf-8').read())
# Меню восстановления (WinPE/WinRE): .cmd в кодировке русской консоли CP866, CRLF, внутри base64.
def rec_b64(name):
    t = open(os.path.join(S, 'recovery', name), encoding='utf-8').read().replace('\r\n', '\n').replace('\n', '\r\n')
    return base64.b64encode(t.encode('cp866')).decode('ascii')
lang_part += "# Меню восстановления и сборщик флешки (CP866, base64)\n$script:RecoveryCmdB64 = '" + rec_b64('recovery.cmd') + "'\n$script:MakeUsbB64 = '" + rec_b64('make_usb.cmd') + "'\n"
# Сервер сетевой загрузки (C#, компилируется Add-Type при включении)
lang_part += embed('PxeCs', rd('pxe/SyswellPxe.cs'))
# Анимация «паутина» во время работы (C#, компилируется в фоне при старте)
lang_part += embed('WebCs', rd('web/SyswellWeb.cs'))
# Окно Syswell Recovery (HTA, UTF-8 с BOM) — как есть
lang_part += "$script:RecoveryHtaB64 = '" + base64.b64encode(open(os.path.join(S, 'recovery', 'recovery.hta'), 'rb').read()).decode('ascii') + "'\n"
parts = [rd('00_header.ps1').rstrip() + '\n', rd('10_core.ps1'), icon_part, data, lang_part, rd('30_actions.ps1'),
         '\n# ------------------------------------------------------------------------------------\n#  Фоновый исполнитель (отдельный поток)\n# ------------------------------------------------------------------------------------\n' + embed('WorkerCode', rd('40_worker.ps1')),
         '\n# ------------------------------------------------------------------------------------\n#  Интерфейс (XAML)\n# ------------------------------------------------------------------------------------\n' + embed('Xaml', rd('50_ui.xaml')),
         ui_src()]
full = '\n'.join(p.rstrip('\n') + '\n' for p in parts)
full = full.replace('\n', '\r\n')
out = os.path.join(ROOT, 'dist', 'Syswell.min.ps1' if MIN else 'WinHelper.ps1')
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, 'w', encoding='utf-8-sig', newline='') as f:
    f.write(full)
print('built', out, full.count('\r\n'), 'lines')
if not MIN:
    import subprocess
    subprocess.check_call([sys.executable, '-I', os.path.abspath(__file__)], env=dict(os.environ, SYSWELL_MIN='1'))
