#!/usr/bin/env python3
"""Проверка логики ядра без PowerShell: регулярные выражения вердиктов берутся ПРЯМО из src/10_core.ps1,
разбор таблиц winget и поиск подсказок портированы на Python. Это не замена Pester-тестам на Windows,
но ловит ошибки в шаблонах и в образцах."""
import re, json, os, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
core = open(os.path.join(ROOT, 'src/10_core.ps1'), encoding='utf-8').read()
FX = os.path.join(ROOT, 'tests/fixtures')
fails = 0
def check(cond, msg):
    global fails
    if not cond: fails += 1; print('FAIL:', msg)

SQ = r"'((?:[^']|'')*)'"
def unq(s): return s.replace("''", "'")

# ---------- Get-Verdict ----------
m = re.search(r'(?ms)^function Get-Verdict\b.*?(?=^function )', core)
fn = m.group(0)
perm = re.search(r"if \(\$t -match " + SQ + r"\) \{\s*if \(-not \$IsAdmin\)", fn)
perm_pat = re.compile(unq(perm.group(1)), re.I)
blocks = {}
for bm in re.finditer(r"(?ms)^        '([\w-]+)' \{(.*?)^        \}", fn):
    rules = []
    for line in bm.group(2).split('\n'):
        c = re.search(r"if \(\$t -match " + SQ + r"\) \{ return @\{ Level = '(\w+)'", line)
        if c: rules.append(('cond', re.compile(unq(c.group(1)), re.I), c.group(2))); continue
        r = re.search(r"^\s*return @\{ Level = '(\w+)'", line)
        if r: rules.append(('ret', None, r.group(1)))
    # однострочные блоки вида 'wu-reset' { return @{ ... } }
    blocks[bm.group(1)] = rules
for om in re.finditer(r"(?m)^        '([\w-]+)' \{ return @\{ Level = '(\w+)'", fn):
    blocks.setdefault(om.group(1), [('ret', None, om.group(2))])
err_line = re.search(r"if \(\$t -match '(\(\?im\)\^\([^']*\))'\)", fn)
err_pat = re.compile(unq(err_line.group(1)).replace('(?im)', ''), re.I | re.M)

def verdict(id_, text, admin, code):
    if perm_pat.search(text) and not admin: return 'bad'
    for kind, pat, lvl in blocks.get(id_, []):
        if kind == 'ret': return lvl
        if pat.search(text): return lvl
    if code not in (None, 0): return 'warn'
    if err_pat.search(text): return 'warn'
    return 'ok'

cases = json.load(open(os.path.join(FX, 'verdict_cases.json'), encoding='utf-8'))
for c in cases:
    got = verdict(c['id'], c['text'], c['admin'], c['code'])
    check(got == c['level'], 'verdict "%s": expected %s, got %s' % (c['name'], c['level'], got))
print('verdict cases:', len(cases), '| rule blocks parsed:', len(blocks))

# ---------- ConvertFrom-WingetTable + Fill-WingetGrid ----------
def is_winget_id(s):
    return bool(re.match(r'^[\w\-+]+(\.[\w\-+]+)+$', s) or re.match(r'^9[A-Z0-9]{11}$', s))
def split_line(ln, starts):
    cells = []
    for c, s in enumerate(starts):
        if s >= len(ln): cells.append(''); continue
        if c < len(starts) - 1:
            e = min(starts[c + 1], len(ln)); cells.append(ln[s:e].strip())
        else: cells.append(ln[s:].strip())
    return cells
def parse_table(text):
    lines = [re.sub(r'[\x00-\x08\x0b\x0c\x0e-\x1f]', '', l.lstrip('﻿'))
             for l in re.split(r'\n', text.replace('\r', '\n'))]
    lines = [l for l in lines if l.strip() and not re.match(r'^[-\\/|]$', l.strip())]
    if len(lines) < 2: return []
    sep = -1
    for i in range(1, len(lines)):
        if re.match(r'^[-─]{8,}\s*$', lines[i]): sep = i; break
    if sep >= 1:
        hdr_idx, data_start = sep - 1, sep + 1
    else:
        hdr_idx = -1
        for i in range(len(lines) - 1):
            st = [m.start() for m in re.finditer(r'\S+(?:\s\S+)*', lines[i])]
            if len(st) < 3: continue
            probe = split_line(lines[i + 1], st)
            if len(probe) >= 2 and is_winget_id(probe[1]): hdr_idx = i; break
        if hdr_idx < 0: return []
        data_start = hdr_idx + 1
    starts = [m.start() for m in re.finditer(r'\S+(?:\s\S+)*', lines[hdr_idx])]
    if len(starts) < 3: return []
    rows = []
    for ln in lines[data_start:]:
        cells = split_line(ln, starts)
        if is_winget_id(cells[1]): rows.append(cells)
    return rows
def fill(text, mode):
    out = []
    for c in parse_table(text):
        last = c[-1]
        if mode == 'search': src = last
        else: src = last if last in ('winget', 'msstore') else ''
        out.append((c[1], src))
    return out
for e in json.load(open(os.path.join(FX, 'winget_expect.json'), encoding='utf-8')):
    text = open(os.path.join(FX, e['file']), encoding='utf-8').read()
    got = fill(text, e['mode'])
    check([g[0] for g in got] == e['ids'], '%s ids: %s != %s' % (e['file'], [g[0] for g in got], e['ids']))
    check([g[1] for g in got] == e['last'], '%s sources: %s != %s' % (e['file'], [g[1] for g in got], e['last']))
print('winget fixtures parsed OK' if fails == 0 else 'winget fixtures: problems above')

# ---------- Find-ErrorHints ----------
db = json.load(open(os.path.join(ROOT, 'src/data/err.json'), encoding='utf-8'))
hexmap, decmap = {}, {}
for r in db:
    c = r['c']
    mm = re.fullmatch(r'0x([0-9A-Fa-f]{1,8})', c)
    if mm: hexmap.setdefault(int(mm.group(1), 16), r)
    mm = re.fullmatch(r'(?:Error|MSI) (\d+)', c)
    if mm: decmap.setdefault(int(mm.group(1)), r)
def hints(text):
    out = []
    for m in re.finditer(r'0x[0-9A-Fa-f]{4,8}', text):
        k = int(m.group(0)[2:], 16)
        if k in hexmap and hexmap[k] not in out: out.append(hexmap[k])
    for m in re.finditer(r'(?<![\w.])-?\d{9,10}(?![\w.])', text):
        n = int(m.group(0)); n = n + 4294967296 if n < 0 else n
        if n in hexmap and hexmap[n] not in out: out.append(hexmap[n])
    for m in re.finditer(r'(?:error|ошибка|код ошибки|error code|system error)[^0-9\r\n]{0,14}(\d{2,5})\b', text, re.I):
        k = int(m.group(1))
        if k in decmap and decmap[k] not in out: out.append(decmap[k])
    for r in db:
        if len(r['c']) > 14 and not r['c'].startswith('0x') and r['c'].lower() in text.lower() and r not in out: out.append(r)
    return out
def has(text, code): return any(r['c'].lower() == code.lower() for r in hints(text))
check(has('Error: 0x80070005', '0x80070005'), '0x80070005 not found')
check(has('exit code -1978335189', '0x8A15002B'), 'negative winget code not mapped')
check(has('Installer failed, 0x8a150011', '0x8A150011'), 'lowercase hex not found')
check(has('DISM Error: 87', 'Error 87'), 'Error 87 not found')
check(has('Fatal error. Error code 1603.', 'MSI 1603'), 'MSI 1603 not found')
check(has('The type of the file system is RAW.', 'The type of the file system is RAW'), 'RAW phrase not found')
check(len(hints('nothing to see here 12345')) == 0, 'false positive on plain text')
print('hint checks done; db rows:', len(db), '| hex keys:', len(hexmap), '| dec keys:', len(decmap))

# ---------- Protect-Text ----------
def protect(t, user='alice', pc='LAB-PC01'):
    for v in (r'C:\Users\alice', user, pc):
        t = re.sub(re.escape(v), '<X>', t, flags=re.I)
    t = re.sub(r'\b(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b', r'\1.\2.x.x', t)
    t = re.sub(r'\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', 'xx:xx:xx:xx:xx:xx', t)
    return t
p = protect(r'C:\Users\alice\log ip 192.168.10.25 mac AA-BB-CC-DD-EE-FF host LAB-PC01 build 10.0.22631.4602')
check('alice' not in p and 'LAB-PC01' not in p and '10.25' not in p and 'AA-BB' not in p, 'protect: leak -> ' + p)
check('10.0.22631.4602' in p, 'protect: Windows build mangled -> ' + p)


# ---------- целостность данных (то же, что проверяют Data.Tests.ps1) ----------
E = db
check(len(E) > 100, 'error db too small')
bad = [r['c'] for r in E if not r['c'] or len(r['m']) < 5]
check(not bad, 'err rows without code/meaning: %s' % bad)
bad = [r['c'] for r in E if r['g'] != 'Универсальные ошибки' and not r['a']]
check(not bad, 'err rows without action: %s' % bad)
bad = [r['c'] for r in E if r['c'].startswith('0x') and not re.fullmatch(r'0x[0-9A-Fa-f]{1,8}', r['c'])]
check(not bad, 'bad hex codes: %s' % bad)
W = json.load(open(os.path.join(ROOT, 'src/data/winr.json'), encoding='utf-8'))
check(len(W) > 100 and all(r['c'] and r['d'] for r in W), 'winr data problem')
A = json.load(open(os.path.join(ROOT, 'src/data/apps.json'), encoding='utf-8'))
check(len(A) > 200, 'apps too small')
check(all(re.fullmatch(r'[\w.\-+]+', a['i']) for a in A), 'bad app id: %s' % [a['i'] for a in A if not re.fullmatch(r'[\w.\-+]+', a['i'])])
check(len({a['i'] for a in A}) == len(A), 'duplicate app ids')
check(all(a['n'] and a['k'] for a in A), 'app without name/category')
# описания действий
acts = open(os.path.join(ROOT, 'src/30_actions.ps1'), encoding='utf-8').read()
for m in re.finditer(r"(?m)^Add-Action\s+('[^']+')\s+(\$\w+)\s+('(?:[^']|'')*')\s+('(?:[^']|'')*')\s+(\$\w+)\s+'(\w+)'", acts):
    d = m.group(4)[1:-1]
    check(len(d) >= 40 and (m.group(6) == 'low' or len(d) >= 60), 'short action description: %s (%d)' % (m.group(1), len(d)))
print('data integrity checks done')

print('\nRESULT:', 'FAILED (%d)' % fails if fails else 'ALL LOGIC CHECKS PASSED')
sys.exit(1 if fails else 0)
