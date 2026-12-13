#!/usr/bin/env python3
"""Собирает release/Supernova_Recovery.zip — флешка восстановления для скачивания с сайта и GitHub.

    python3 -I dev/tools/make_recovery_zip.py

Внутри папка Supernova/: recovery.cmd и make_usb.cmd (CP866, CRLF — как их пишет программа),
recovery.hta и «КАК ПОЛЬЗОВАТЬСЯ.txt» (текст из 67_ui_extras.ps1). Скопируйте папку на флешку.
"""
import os, re, zipfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
S = os.path.join(ROOT, 'dev', 'src')
OUT = os.path.join(ROOT, 'release', 'Supernova_Recovery.zip')
FIXED = (2026, 1, 1, 0, 0, 0)  # постоянная дата внутри архива: одинаковые исходники — одинаковый zip


def cmd(name):
    t = open(os.path.join(S, 'recovery', name), encoding='utf-8').read().replace('\r\n', '\n').replace('\n', '\r\n')
    return t.encode('cp866')


ui = open(os.path.join(S, '67_ui_extras.ps1'), encoding='utf-8-sig').read()
howto = re.search(r"\$script:RecoveryHowTo = @'\r?\n(.*?)\r?\n'@", ui, re.S).group(1)
howto = howto.replace('\r\n', '\n').replace('\n', '\r\n')
files = [('Supernova/recovery.cmd', cmd('recovery.cmd')),
         ('Supernova/make_usb.cmd', cmd('make_usb.cmd')),
         ('Supernova/recovery.hta', open(os.path.join(S, 'recovery', 'recovery.hta'), 'rb').read()),
         ('Supernova/КАК ПОЛЬЗОВАТЬСЯ.txt', b'\xef\xbb\xbf' + howto.encode('utf-8'))]
with zipfile.ZipFile(OUT, 'w', zipfile.ZIP_DEFLATED) as z:
    for name, data in files:
        zi = zipfile.ZipInfo(name, FIXED); zi.compress_type = zipfile.ZIP_DEFLATED
        zi.flag_bits |= 0x800  # имена в UTF-8
        z.writestr(zi, data)
print(OUT, os.path.getsize(OUT))
