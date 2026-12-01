#!/usr/bin/env python3
"""Выпуск обновления Supernova.

1) python3 tools/make_release.py bump 2.0.1
   Ставит номер версии в exe/SupernovaLauncher.cs и src/00_header.ps1. Потом соберите Supernova.exe.
2) python3 tools/make_release.py sign --exe ../Supernova.exe --key "<папка ключа>/update_private.xml" \
       --download https://github.com/<имя>/syswell/releases/download/v2.0.1/Supernova.exe --notes "Что нового"
   Пишет подписанный version.json рядом с exe. Его и Supernova.exe выкладывают в интернет.
3) python3 tools/make_release.py verify --manifest version.json --exe ../Supernova.exe --pub update_public.xml

Подпись: RSA PKCS#1 v1.5 + SHA-256 над строкой
  syswell-update|1|<version>|<sha256>|<size>|<exe url>
Ту же строку проверяет exe/SupernovaUpdate.cs открытым ключом из exe/UpdateKey.cs.
"""
import argparse
import base64
import hashlib
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _int(el, tag):
    return int.from_bytes(base64.b64decode(el.find(tag).text), 'big')


def load_private(path):
    el = ET.parse(path).getroot()
    pub = rsa.RSAPublicNumbers(_int(el, 'Exponent'), _int(el, 'Modulus'))
    return rsa.RSAPrivateNumbers(_int(el, 'P'), _int(el, 'Q'), _int(el, 'D'), _int(el, 'DP'),
                                 _int(el, 'DQ'), _int(el, 'InverseQ'), pub).private_key()


def load_public(path_or_xml):
    text = path_or_xml if path_or_xml.lstrip().startswith('<') else open(path_or_xml, encoding='utf-8').read()
    el = ET.fromstring(text)
    return rsa.RSAPublicNumbers(_int(el, 'Exponent'), _int(el, 'Modulus')).public_key()


def signed_text(version, sha, size, exe):
    return 'syswell-update|1|%s|%s|%d|%s' % (version, sha.lower(), size, exe)


def file_info(path):
    data = open(path, 'rb').read()
    return hashlib.sha256(data).hexdigest(), len(data)


def launcher_version():
    s = open(os.path.join(ROOT, 'exe', 'SupernovaLauncher.cs'), encoding='utf-8').read()
    return re.search(r'AppVer = "([^"]+)"', s).group(1)


def cmd_bump(a):
    if not re.fullmatch(r'\d+\.\d+\.\d+', a.version):
        sys.exit('Номер версии: три числа через точку, например 2.0.1')
    p = os.path.join(ROOT, 'exe', 'SupernovaLauncher.cs')
    s = open(p, encoding='utf-8').read()
    s = re.sub(r'AppVer = "[^"]+"', 'AppVer = "%s"' % a.version, s)
    s = re.sub(r'(Assembly(?:File)?Version\(")[^"]+', r'\g<1>%s.0' % a.version, s)
    s = re.sub(r'(AssemblyInformationalVersion\(")[^"]+', r'\g<1>%s' % a.version, s)
    open(p, 'w', encoding='utf-8').write(s)
    # Установщик показывает ту же версию (окно установки и «Приложения» Windows).
    sp = os.path.join(ROOT, 'exe', 'SupernovaSetup.cs')
    sraw = open(sp, 'rb').read(); sbom = sraw.startswith(b'\xef\xbb\xbf'); st = sraw.decode('utf-8-sig')
    st = re.sub(r'const string Version = "[^"]+"', 'const string Version = "%s"' % a.version, st)
    st = re.sub(r'(Assembly(?:File)?Version\(")[^"]+', r'\g<1>%s.0' % a.version, st)
    st = re.sub(r'(AssemblyInformationalVersion\(")[^"]+', r'\g<1>%s' % a.version, st)
    open(sp, 'wb').write((b'\xef\xbb\xbf' if sbom else b'') + st.encode('utf-8'))
    h = os.path.join(ROOT, 'src', '00_header.ps1')
    raw = open(h, 'rb').read()
    bom = raw.startswith(b'\xef\xbb\xbf')
    t = raw.decode('utf-8-sig')
    t = re.sub(r"\$script:AppVersion = '[^']*'", "$script:AppVersion = '%s'" % a.version, t, count=1)
    open(h, 'wb').write((b'\xef\xbb\xbf' if bom else b'') + t.encode('utf-8'))
    print('Версия %s записана. Теперь соберите Supernova.exe и запустите sign.' % a.version)


def cmd_sign(a):
    version = a.version or launcher_version()
    if not a.download.startswith('https://'):
        sys.exit('Ссылка на Supernova.exe должна начинаться с https://')
    sha, size = file_info(a.exe)
    key = load_private(a.key)
    sig = key.sign(signed_text(version, sha, size, a.download).encode('utf-8'), padding.PKCS1v15(), hashes.SHA256())
    m = {'version': version, 'exe': a.download, 'sha256': sha, 'size': size,
         'url': a.page or a.download.rsplit('/download/', 1)[0], 'notes': a.notes,
         'sig': base64.b64encode(sig).decode()}
    out = a.out or os.path.join(os.path.dirname(os.path.abspath(a.exe)), 'version.json')
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(m, f, ensure_ascii=False, indent=2)
    print('Готово: %s (версия %s, %d байт)' % (out, version, size))


def verify(manifest, exe, pub):
    m = json.load(open(manifest, encoding='utf-8-sig'))
    sha, size = file_info(exe)
    if sha != m['sha256'].lower() or size != m['size']:
        return 'файл не совпадает с version.json'
    try:
        load_public(pub).verify(base64.b64decode(m['sig']),
                                signed_text(m['version'], m['sha256'], m['size'], m['exe']).encode('utf-8'),
                                padding.PKCS1v15(), hashes.SHA256())
    except Exception:
        return 'подпись не подходит'
    return ''


def cmd_verify(a):
    err = verify(a.manifest, a.exe, a.pub)
    print('OK' if not err else 'ОШИБКА: ' + err)
    sys.exit(1 if err else 0)


def main():
    ap = argparse.ArgumentParser(description='Выпуск обновления Supernova')
    sub = ap.add_subparsers(dest='cmd', required=True)
    b = sub.add_parser('bump'); b.add_argument('version'); b.set_defaults(fn=cmd_bump)
    s = sub.add_parser('sign')
    s.add_argument('--exe', required=True); s.add_argument('--key', required=True)
    s.add_argument('--download', required=True); s.add_argument('--version')
    s.add_argument('--notes', default=''); s.add_argument('--page'); s.add_argument('--out')
    s.set_defaults(fn=cmd_sign)
    v = sub.add_parser('verify')
    v.add_argument('--manifest', required=True); v.add_argument('--exe', required=True); v.add_argument('--pub', required=True)
    v.set_defaults(fn=cmd_verify)
    a = ap.parse_args(); a.fn(a)


if __name__ == '__main__':
    main()
