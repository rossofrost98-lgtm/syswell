#!/usr/bin/env python3
"""Собирает сайт Supernova в папку site/ из исходников dev/site/.

    python3 -I dev/tools/build_site.py

Исходники:
  dev/site/index.tpl.html  — главная (русский текст + data-i18n ключи)
  dev/site/i18n.json       — переводы en/kk (+ общие строки ru)
  dev/site/problems.json   — страницы «Что делать, если…» на трёх языках
  dev/src/data/err.json    — справочник кодов ошибок программы (русский)
Выход: site/index.html, site/en/, site/kk/, site/<lang>/problems/<slug>/, site/errors/…, site/sitemap.xml.
Статика (style.css, app.js, img/) лежит прямо в site/ и не генерируется.
"""
import datetime
import html
import json
import os
import re
import shutil
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
SRC = os.path.join(ROOT, 'dev', 'site')
OUT = os.path.join(ROOT, 'site')
BASE = 'https://rossofrost98-lgtm.github.io/syswell/'
REPO = 'https://github.com/rossofrost98-lgtm/syswell'
RAW = 'https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/'
LEGAL = REPO + '/blob/main/docs/legal/'
LANGS = ['ru', 'kk', 'en']
LOCALE = {'ru': 'ru_RU', 'kk': 'kk_KZ', 'en': 'en_US'}
TODAY = datetime.date.today().isoformat()

esc = lambda s: html.escape(str(s), quote=True)


def load(p):
    with open(p, encoding='utf-8-sig') as f:
        return json.load(f)


T = load(os.path.join(SRC, 'i18n.json'))
PROBLEMS = load(os.path.join(SRC, 'problems.json'))
ERRORS = load(os.path.join(ROOT, 'dev', 'src', 'data', 'err.json'))
TPL = open(os.path.join(SRC, 'index.tpl.html'), encoding='utf-8').read()
VERSION = load(os.path.join(ROOT, 'release', 'version.json')).get('version', '')

# Русские строки главной берём из самого шаблона.
RU_TPL = {}
for m in re.finditer(r'data-i18n="(\w+)"[^>]*>([^<]*)<', TPL):
    RU_TPL[m.group(1)] = html.unescape(m.group(2))
for m in re.finditer(r'alt="([^"]*)"\s+data-i18n-alt="(\w+)"', TPL):
    RU_TPL[m.group(2)] = html.unescape(m.group(1))
for m in re.finditer(r'aria-label="([^"]*)"[^>]*?data-i18n-aria="(\w+)"', TPL):
    RU_TPL[m.group(2)] = html.unescape(m.group(1))


def tr(lang, key):
    if lang != 'ru' and key in T.get(lang, {}):
        return T[lang][key]
    if key in T.get('ru', {}):
        return T['ru'][key]
    return RU_TPL.get(key, '')


def lang_home(lang):
    return '' if lang == 'ru' else lang + '/'


def legal(lang, doc):
    return LEGAL + doc + ('.en.md' if lang == 'en' else '.ru.md')


# ---------- Коды ошибок ----------
TRANS = dict(zip('абвгдеёжзийклмнопрстуфхцчшщъыьэюя',
                 ['a', 'b', 'v', 'g', 'd', 'e', 'e', 'zh', 'z', 'i', 'y', 'k', 'l', 'm', 'n', 'o', 'p', 'r', 's', 't', 'u', 'f',
                  'h', 'ts', 'ch', 'sh', 'sch', '', 'y', '', 'e', 'yu', 'ya']))
GROUP_SLUG = {
    'Диспетчер устройств': 'device-manager', 'Казахстан: ЭЦП, NCALayer, ЭСФ, Kundelik': 'kz-eds',
    'robocopy': 'robocopy', 'winget': 'winget', 'chkdsk': 'chkdsk', 'Установка программ': 'install',
}
# Что Supernova делает для каждой группы ошибок.
GROUP_NOVA = {
    'Общие': 'Supernova сама запрашивает права администратора, проверяет системные файлы (SFC и DISM) и создаёт точку восстановления перед исправлениями.',
    'Центр обновления Windows': 'Мастер «Не обновляется Windows» синхронизирует время, сбрасывает Центр обновления и восстанавливает системные файлы через DISM.',
    'Установка программ': 'В Supernova программы ставятся и обновляются через winget одной кнопкой, а «Глубокая починка» восстанавливает службы и файлы Windows.',
    'Принтеры': 'Мастер «Не печатает» перезапускает службу печати и очищает зависшую очередь; в разделе «Принтеры» есть исправление сетевого принтера.',
    'BSOD и загрузка': 'Мастер «Синий экран или внезапные перезагрузки» находит следы сбоев, проверяет драйверы, диск, системные файлы и память. Если Windows не загружается, поможет Supernova Recovery на флешке.',
    'Диспетчер устройств': 'Supernova находит устройства с ошибками драйверов и показывает, что с ними не так, простыми словами; «Глубокая починка» проверяет все устройства сразу.',
    'Казахстан: ЭЦП, NCALayer, ЭСФ, Kundelik': 'В разделе «ЭЦП» Supernova чинит NCALayer, проверяет сертификаты и время, напоминает о сроке действия ключа.',
    'Универсальные ошибки': 'Supernova проверяет диск, системные файлы и службы и подсказывает следующий шаг понятным языком.',
    'DISM / восстановление хранилища компонентов': '«Глубокая починка» в Supernova запускает DISM и SFC в правильном порядке и показывает результат простыми словами.',
    'Системные файлы (SFC)': '«Глубокая починка» запускает SFC и DISM в правильном порядке и объясняет результат.',
    'Службы': 'Supernova проверяет состояние важных служб Windows и запускает остановленные.',
    'Диск и ввод-вывод': 'Supernova проверяет здоровье дисков (SSD и HDD) и запускает проверку ошибок файловой системы.',
    'Сеть': 'Мастер «Нет интернета» проверяет сеть и DNS, сбрасывает сетевые настройки и ставит сетевой драйвер даже без интернета.',
    'winget': 'Supernova сама разбирает вывод winget и показывает понятную причину вместо кода.',
    'robocopy': 'Резервные копии в Supernova сами читают коды robocopy и пишут, всё ли скопировалось.',
    'chkdsk': 'Supernova запускает проверку диска и объясняет результат простыми словами.',
}
GROUP_PROBLEM = {'Центр обновления Windows': 'windows-update-error', 'Принтеры': 'printer-not-printing', 'BSOD и загрузка': 'blue-screen',
                 'Сеть': 'no-internet', 'DISM / восстановление хранилища компонентов': 'windows-update-error',
                 'Системные файлы (SFC)': 'start-menu-not-working', 'Диск и ввод-вывод': 'low-disk-space'}


def slugify(s):
    s = s.lower()
    s = ''.join(TRANS.get(ch, ch) for ch in s)
    s = re.sub(r'[^a-z0-9]+', '-', s).strip('-')
    return s[:70].strip('-') or 'error'


# Ответы, которые в программе ссылаются на внутреннюю памятку, переписаны для сайта.
ANSWER_FIX = {
    '0x80070020': 'закройте программу, которая держит файл (часто антивирус или облако); перезагрузите компьютер; если не помогло — удалите или замените файл в безопасном режиме.',
    '0x80070070': 'освободите место на диске C: — удалите временные файлы и старые обновления (cleanmgr → «Очистить системные файлы»); для обновлений Windows нужно 20 ГБ и больше.',
    '0x800706BA': 'проверьте, что запущены службы «Удалённый вызов процедур (RPC)» и «Сопоставитель конечных точек RPC»; для сетевого ПК проверьте сеть и брандмауэр; перезагрузите компьютер.',
    '0x800F081F': 'укажите DISM источник: install.wim или install.esd из ISO той же версии и сборки Windows, с ключами /Source и /LimitAccess.',
    'PrintService 808': 'повреждена библиотека драйвера или монитора порта принтера (часто код 0x7e): удалите принтер и его драйвер, затем установите свежий драйвер с сайта производителя.',
    '«Your PC/Device needs to be repaired»': 'нажмите Enter или F1, выберите «Устранение неполадок» → «Командная строка»; восстановите загрузчик командой bcdboot C:\\Windows и проверьте диск chkdsk C: /f.',
}


def clean_answer(a, code=None):
    if code in ANSWER_FIX:
        a = ANSWER_FIX[code]
    # Убираем ссылки на разделы внутренней памятки: (B-1), (раздел 2.3), (см. 6.1, шаг 8)
    a = re.sub(r'\s*\((?:[A-Z]-\d+|раздел [\d.]+|см\.[^)]*)\)', '', a)
    a = re.sub(r';\s*см\. [^;.]*в документе', '', a)
    a = re.sub(r'\s*,\s*(?=[.;])', '', a)
    return a.strip()


for e in ERRORS:
    base = slugify(e['c'])
    pre = GROUP_SLUG.get(e['g'])
    if pre and not base.startswith(pre):
        base = pre + '-' + base
    e['slug'] = base
seen = {}
for e in ERRORS:
    s = e['slug']
    if s in seen:
        seen[s] += 1
        e['slug'] = s + '-' + str(seen[s])
    else:
        seen[s] = 1
GROUPS = []
for e in ERRORS:
    if e['g'] not in GROUPS:
        GROUPS.append(e['g'])


def find_error(code):
    for e in ERRORS:
        if e['c'] == code:
            return e
    for e in ERRORS:
        if code.lower() in e['c'].lower():
            return e
    return None


# ---------- Общие куски страницы ----------
ICON = '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="{}"/></svg>'


def head(lang, root, title, desc, path, alts=None, jsonld=None, og_type='website', noindex=False):
    url = BASE + path
    out = ['<!DOCTYPE html>', '<html lang="{}">'.format(lang), '<head>', '<meta charset="utf-8">',
           '<meta name="viewport" content="width=device-width, initial-scale=1">',
           '<title>{}</title>'.format(esc(title)),
           '<meta name="description" content="{}">'.format(esc(desc)),
           '<meta name="theme-color" content="#0B0E0D">', '<meta name="color-scheme" content="dark">',
           '<!-- Никаких cookie, счётчиков и внешних шрифтов: страница ничего о посетителе не сохраняет. -->',
           '<meta name="referrer" content="strict-origin-when-cross-origin">',
           '<meta name="robots" content="{}">'.format('noindex' if noindex else 'index, follow, max-image-preview:large'),
           '<link rel="canonical" href="{}">'.format(url)]
    for l, p in (alts or {}).items():
        out.append('<link rel="alternate" hreflang="{}" href="{}">'.format(l, BASE + p))
    if alts:
        out.append('<link rel="alternate" hreflang="x-default" href="{}">'.format(BASE + alts.get('ru', path)))
    out += ['<meta property="og:type" content="{}">'.format(og_type),
            '<meta property="og:site_name" content="Supernova">',
            '<meta property="og:locale" content="{}">'.format(LOCALE[lang]),
            '<meta property="og:title" content="{}">'.format(esc(title)),
            '<meta property="og:description" content="{}">'.format(esc(desc)),
            '<meta property="og:url" content="{}">'.format(url),
            '<meta property="og:image" content="{}img/og.jpg">'.format(BASE),
            '<meta name="twitter:card" content="summary_large_image">',
            '<link rel="icon" type="image/png" href="{}img/icon-64.png">'.format(root),
            '<link rel="apple-touch-icon" href="{}img/icon-180.png">'.format(root),
            '<link rel="stylesheet" href="{}style.css">'.format(root)]
    for j in (jsonld or []):
        out.append('<script type="application/ld+json">{}</script>'.format(
            json.dumps(j, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/')))
    out.append('</head>')
    return '\n'.join(out)


def header(lang, root, here_alts=None, on_home=False):
    home = root + lang_home(lang)
    sec = '' if on_home else home
    if not sec:
        sec = './'
    links = [('#features', 'navFeatures'), ('#tour', 'navTour'), ('#problems', 'navProblems')]
    nav = ''.join('<a href="{}{}">{}</a>'.format('' if on_home else home, h, esc(tr(lang, k))) for h, k in links)
    nav += '<a href="{}errors/">{}</a>'.format(root, esc(tr(lang, 'navErrors')))
    names = {'ru': ('RU', 'Русский'), 'kk': ('KZ', 'Қазақша'), 'en': ('EN', 'English')}
    sw = []
    for l in LANGS:
        target = (here_alts or {}).get(l)
        href = root + (target if target is not None else lang_home(l))
        cur = ' aria-current="page"' if l == lang else ''
        sw.append('<a href="{}" hreflang="{}" lang="{}"{} aria-label="{}">{}</a>'.format(
            esc(href or './'), l, l, cur, names[l][1], names[l][0]))
    return '''<body>
<a class="skip" href="#main">{skip}</a>
<div class="nebula" aria-hidden="true"><span class="n1"></span><span class="n2"></span><span class="n3"></span><span class="n4"></span></div>
<canvas class="stars" aria-hidden="true"></canvas>
<header class="nav" id="top">
  <div class="wrap nav-in">
    <a class="brand" href="{home}" aria-label="{brand}">
      <img src="{root}img/icon-64.png" alt="" width="32" height="32">
      <span class="brand-t"><b>SUPERNOVA</b><small>ENGINE</small></span>
    </a>
    <nav class="links" aria-label="{navaria}">{nav}</nav>
    <div class="nav-r">
      <nav class="lang" aria-label="{langaria}">{sw}</nav>
      <a class="btn btn-sm" href="{dl}">{dltxt}</a>
    </div>
  </div>
</header>'''.format(skip=esc(tr(lang, 'skip')), home=esc(home or './'), brand=esc(tr(lang, 'brandAria')), root=root,
                     navaria=esc(tr(lang, 'navAria')), nav=nav, langaria=esc(tr(lang, 'langAria')), sw=''.join(sw),
                     dl=('#download' if on_home else esc((home or './') + '#download')), dltxt=esc(tr(lang, 'navDownload')))


def footer(lang, root):
    return '''<footer class="foot">
  <div class="wrap foot-in">
    <div class="foot-brand">
      <img src="{root}img/icon-64.png" alt="" width="28" height="28">
      <span><b>SUPERNOVA ENGINE</b><br><small>{by}</small></span>
    </div>
    <nav class="foot-links" aria-label="{aria}">
      <a href="{eula}">{eulat}</a>
      <a href="{priv}">{privt}</a>
      <a href="{lic}">{lict}</a>
      <a href="{root}errors/">{errt}</a>
      <a href="{repo}">GitHub</a>
    </nav>
    <p class="foot-mail">{mail}: <a class="js-mail" data-u="rossofrost98" data-d="gmail.com" href="{repo}/issues">rossofrost98 [at] gmail.com</a></p>
    <p class="foot-note small muted">{note}</p>
  </div>
</footer>
<script src="{root}app.js" defer></script>
</body>
</html>
'''.format(root=root, by=esc(tr(lang, 'footBy')), aria=esc(tr(lang, 'footAria')), eula=legal(lang, 'EULA'),
           eulat=esc(tr(lang, 'eula')), priv=legal(lang, 'PRIVACY'), privt=esc(tr(lang, 'privacy')),
           lic=LEGAL + 'THIRD_PARTY_NOTICES.md', lict=esc(tr(lang, 'thirdParty')), errt=esc(tr(lang, 'errorsHub')),
           repo=REPO, mail=esc(tr(lang, 'mailLabel')), note=esc(tr(lang, 'footNote')))


def cta(lang, root):
    return '''<aside class="art-cta">
  <img src="{root}img/icon-64.png" alt="" width="48" height="48">
  <div><b>Supernova</b><p>{lead}</p></div>
  <a class="btn" href="{raw}setup_supernova.exe">{icon}<span>{t}</span></a>
</aside>'''.format(root=root, lead=esc(tr(lang, 'heroLead')), raw=RAW, t=esc(tr(lang, 'tryNova')),
                   icon=ICON.format('M12 3v12m0 0-5-5m5 5 5-5M4 19h16'))


def crumbs(items):
    li = []
    for i, (name, href) in enumerate(items):
        if href:
            li.append('<li><a href="{}">{}</a></li>'.format(esc(href), esc(name)))
        else:
            li.append('<li aria-current="page">{}</li>'.format(esc(name)))
    return '<nav class="crumbs" aria-label="Breadcrumb"><ol>{}</ol></nav>'.format(''.join(li))


def crumbs_ld(items):
    return {'@context': 'https://schema.org', '@type': 'BreadcrumbList',
            'itemListElement': [{'@type': 'ListItem', 'position': i + 1, 'name': n, 'item': BASE + p}
                                for i, (n, p) in enumerate(items)]}


SOFTWARE_LD = lambda lang: {
    '@context': 'https://schema.org', '@type': 'SoftwareApplication', 'name': 'Supernova Engine',
    'alternateName': ['Supernova', 'Syswell'], 'operatingSystem': 'Windows 10, Windows 11',
    'applicationCategory': 'UtilitiesApplication', 'softwareVersion': VERSION,
    'description': tr(lang, 'desc'), 'url': BASE + lang_home(lang), 'downloadUrl': RAW + 'setup_supernova.exe',
    'image': BASE + 'img/og.jpg', 'screenshot': BASE + 'img/hero-{}.webp'.format('en' if lang == 'en' else 'ru'),
    'inLanguage': ['ru', 'kk', 'en'], 'isAccessibleForFree': True,
    'offers': {'@type': 'Offer', 'price': '0', 'priceCurrency': 'USD'},
    'author': {'@type': 'Person', 'name': 'Альберт Краснов' if lang != 'en' else 'Albert Krasnov', 'email': 'mailto:rossofrost98@gmail.com'},
}


def write(path, text):
    full = os.path.join(OUT, path, 'index.html') if not path.endswith('.html') and not path.endswith('.xml') else os.path.join(OUT, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)


PAGES = []  # (path, lastmod, priority)


# ---------- Главная ----------
def render_home(lang):
    root = '' if lang == 'ru' else '../'
    s = TPL
    if lang != 'ru':
        s = re.sub(r'(data-i18n="(\w+)"[^>]*>)([^<]*)(<)', lambda m: m.group(1) + esc(tr(lang, m.group(2))) + m.group(4), s)
        s = re.sub(r'alt="[^"]*"(\s+data-i18n-alt="(\w+)")', lambda m: 'alt="{}"'.format(esc(tr(lang, m.group(2)))) + m.group(1), s)
        s = re.sub(r'aria-label="[^"]*"([^>]*?data-i18n-aria="(\w+)")', lambda m: 'aria-label="{}"'.format(esc(tr(lang, m.group(2)))) + m.group(1), s)
    if lang == 'en':
        s = s.replace('-ru.webp', '-en.webp')
    s = re.sub(r'href="https://github.com/rossofrost98-lgtm/syswell/blob/main/docs/legal/EULA\.ru\.md"', 'href="{}"'.format(legal(lang, 'EULA')), s)
    s = s.replace('src="img/', 'src="{}img/'.format(root))
    s = s.replace('<span class="pill" id="ver">3.1.7</span>', '<span class="pill" id="ver">{}</span>'.format(esc(VERSION)))
    # Карточки проблем и поиск по кодам
    cards = ['<div class="pgrid">']
    for p in PROBLEMS:
        d = p[lang]
        cards.append('<a class="pcard reveal" style="--c:{c}" href="{href}"><span class="ic">{icon}</span><b>{t}</b><span>{more}</span></a>'.format(
            c=p['color'], href=esc('problems/{}/'.format(p['slug'])), icon=ICON.format(p['icon']), t=esc(d['card']), more=esc(tr(lang, 'readMore'))))
    cards.append('</div>')
    s = s.replace('{{PROBLEM_CARDS}}', '\n'.join(cards))
    search = '''<form class="errsearch reveal" action="{root}errors/" method="get" role="search">
    <h3>{t}</h3>
    <div class="errsearch-row"><label class="sr" for="q">{lab}</label><input id="q" name="q" type="search" placeholder="{lab}" autocomplete="off" spellcheck="false"><button class="btn" type="submit">{btn}</button></div>
    <p class="muted small">{note} <a href="{root}errors/">{hub} →</a></p>
  </form>'''.format(root=root, t=esc(tr(lang, 'errSearchTitle')), lab=esc(tr(lang, 'errSearchLabel')), btn=esc(tr(lang, 'errSearchBtn')),
                    note=esc(tr(lang, 'errSearchNote').replace('{n}', str(len(ERRORS)))), hub=esc(tr(lang, 'errorsHub')))
    s = s.replace('{{ERROR_SEARCH}}', search)
    # FAQ для структурированных данных
    faq = []
    for i in range(1, 7):
        faq.append({'@type': 'Question', 'name': tr(lang, 'q%d' % i), 'acceptedAnswer': {'@type': 'Answer', 'text': tr(lang, 'a%d' % i)}})
    alts = {l: lang_home(l) for l in LANGS}
    top = head(lang, root, tr(lang, 'title'), tr(lang, 'desc'), lang_home(lang), alts,
               [SOFTWARE_LD(lang), {'@context': 'https://schema.org', '@type': 'FAQPage', 'mainEntity': faq}])
    s = s.replace('{{TOP}}', top + '\n' + header(lang, root, alts, on_home=True))
    s = s.replace('{{BOTTOM}}', footer(lang, root))
    write(lang_home(lang), s)
    PAGES.append((lang_home(lang), TODAY, '1.0', alts))


# ---------- Страницы проблем ----------
def render_problem(p, lang):
    d = p[lang]
    path = lang_home(lang) + 'problems/{}/'.format(p['slug'])
    root = '../../' if lang == 'ru' else '../../../'
    home = root + lang_home(lang)
    alts = {l: lang_home(l) + 'problems/{}/'.format(p['slug']) for l in LANGS}
    rel = [find_error(c) for c in p.get('related', [])]
    rel = [e for e in rel if e]
    others = [q for q in PROBLEMS if q is not p]
    body = ['<main id="main" tabindex="-1" class="art wrap">',
            crumbs([(tr(lang, 'home'), home or './'), (tr(lang, 'problemsHub'), (home or './') + '#problems'), (d['card'], None)]),
            '<article>',
            '<header class="art-head" style="--c:{}"><span class="ic big" aria-hidden="true">{}</span><h1>{}</h1><p class="lead">{}</p></header>'.format(
                p['color'], ICON.format(p['icon']), esc(d['h1']), esc(d['lead'])),
            '<section><h2>{}</h2><ul class="ticks">{}</ul></section>'.format(esc(tr(lang, 'causesTitle')), ''.join('<li>{}</li>'.format(esc(c)) for c in d['causes'])),
            '<section><h2>{}</h2><ol class="steps">{}</ol><p class="note-inline">{}</p></section>'.format(
                esc(tr(lang, 'stepsTitle')), ''.join('<li>{}</li>'.format(esc(c)) for c in d['steps']), esc(tr(lang, 'backupNote'))),
            '<section class="nova"><h2>{}</h2><p>{}</p></section>'.format(esc(tr(lang, 'novaTitle')), esc(d['nova'])),
            cta(lang, root),
            '<section><h2>{}</h2><p>{}</p></section>'.format(esc(tr(lang, 'proTitle')), esc(d['pro']))]
    if rel:
        body.append('<section><h2>{}</h2><ul class="chips">{}</ul></section>'.format(esc(tr(lang, 'relatedErrors')), ''.join(
            '<li><a href="{}errors/{}/">{}</a></li>'.format(root, e['slug'], esc(e['c'])) for e in rel)))
    body.append('<section><h2>{}</h2><div class="pgrid small">{}</div></section>'.format(esc(tr(lang, 'otherProblems')), ''.join(
        '<a class="pcard" style="--c:{}" href="../{}/"><span class="ic">{}</span><b>{}</b></a>'.format(
            q['color'], q['slug'], ICON.format(q['icon']), esc(q[lang]['card'])) for q in others)))
    body.append('</article></main>')
    ld = [{'@context': 'https://schema.org', '@type': 'TechArticle', 'headline': d['h1'], 'description': d['desc'],
           'inLanguage': lang, 'dateModified': TODAY, 'url': BASE + path,
           'author': {'@type': 'Person', 'name': 'Albert Krasnov' if lang == 'en' else 'Альберт Краснов'},
           'about': {'@type': 'SoftwareApplication', 'name': 'Supernova Engine', 'operatingSystem': 'Windows 10, Windows 11', 'applicationCategory': 'UtilitiesApplication'}},
          crumbs_ld([(tr(lang, 'home'), lang_home(lang)), (d['card'], path)])]
    html_ = head(lang, root, d['title'] + ' | Supernova', d['desc'], path, alts, ld, 'article') + '\n' + header(lang, root, alts) + '\n' + '\n'.join(body) + '\n' + footer(lang, root)
    write(path, html_)
    PAGES.append((path, TODAY, '0.8', alts))


# ---------- Коды ошибок (русский) ----------
def render_error(e):
    path = 'errors/{}/'.format(e['slug'])
    root = '../../'
    same = [x for x in ERRORS if x['g'] == e['g'] and x is not e][:10]
    answer = clean_answer(e['a'], e['c'])
    parts = [x.strip() for x in re.split(r';\s+', answer) if x.strip()]
    meaning = e['m'].rstrip('.')
    title = 'Ошибка {} — {}: как исправить'.format(e['c'], meaning)
    if len(title) > 75:
        title = 'Ошибка {}: что значит и как исправить'.format(e['c'])
    desc = '{}: {}. Как исправить в Windows 10 и 11: {}'.format(e['c'], meaning, answer)
    if len(desc) > 220:
        desc = desc[:220].rsplit(' ', 1)[0].rstrip(',;:(') + '…'
    prob = GROUP_PROBLEM.get(e['g'])
    body = ['<main id="main" tabindex="-1" class="art wrap">',
            crumbs([('Главная', root), ('Коды ошибок', root + 'errors/'), (e['c'], None)]),
            '<article>',
            '<header class="art-head" style="--c:#FF5FA8"><p class="eyebrow">{}</p><h1>Ошибка {}</h1><p class="lead">{}</p></header>'.format(
                esc(e['g']), esc(e['c']), esc(meaning) + '.'),
            '<section><h2>Что означает</h2><p>Код <code>{}</code> относится к разделу «{}». {}. Ниже — что сделать по шагам и как исправить это автоматически.</p></section>'.format(esc(e['c']), esc(e['g']), esc(meaning)),
            '<section><h2>Как исправить</h2>{}<p class="note-inline">Перед изменениями в системе создайте точку восстановления. Supernova делает это сама.</p></section>'.format(
                ('<ol class="steps">' + ''.join('<li>{}</li>'.format(esc(x[0].upper() + x[1:])) for x in parts) + '</ol>') if len(parts) > 1 else '<p>{}</p>'.format(esc(answer[0].upper() + answer[1:]))),
            '<section class="nova"><h2>Как Supernova поможет</h2><p>{}</p>{}</section>'.format(
                esc(GROUP_NOVA.get(e['g'], GROUP_NOVA['Универсальные ошибки'])),
                ('<p><a href="{}problems/{}/">Подробная инструкция: {} →</a></p>'.format(root, prob, esc(next(q['ru']['card'] for q in PROBLEMS if q['slug'] == prob))) if prob else '')),
            cta('ru', root)]
    if same:
        body.append('<section><h2>Похожие ошибки</h2><ul class="errlist">{}</ul></section>'.format(''.join(
            '<li><a href="../{}/"><code>{}</code> <span>{}</span></a></li>'.format(x['slug'], esc(x['c']), esc(x['m'])) for x in same)))
    body.append('<p><a href="{}errors/">← Все коды ошибок</a></p>'.format(root))
    body.append('</article></main>')
    ld = [{'@context': 'https://schema.org', '@type': 'TechArticle', 'headline': title, 'description': desc, 'inLanguage': 'ru',
           'dateModified': TODAY, 'url': BASE + path, 'author': {'@type': 'Person', 'name': 'Альберт Краснов'}},
          crumbs_ld([('Главная', ''), ('Коды ошибок', 'errors/'), (e['c'], path)])]
    html_ = head('ru', root, title + ' | Supernova', desc, path, None, ld, 'article') + '\n' + header('ru', root) + '\n' + '\n'.join(body) + '\n' + footer('ru', root)
    write(path, html_)
    PAGES.append((path, TODAY, '0.6', None))


def render_error_index():
    root = '../'
    path = 'errors/'
    title = 'Коды ошибок Windows 10 и 11: справочник с решениями'
    desc = 'Справочник {} кодов ошибок Windows: Центр обновления, синий экран (BSOD), Диспетчер устройств, принтеры, установка программ, winget, ЭЦП и NCALayer. Что означает код и как исправить.'.format(len(ERRORS))
    body = ['<main id="main" tabindex="-1" class="art wrap">',
            crumbs([('Главная', root), ('Коды ошибок', None)]),
            '<header class="art-head" style="--c:#FF5FA8"><h1>Коды ошибок Windows</h1><p class="lead">{} кодов: что означает ошибка и как её исправить. Начните вводить код или слова из сообщения.</p></header>'.format(len(ERRORS)),
            '<form class="errsearch" role="search" onsubmit="return false"><div class="errsearch-row"><label class="sr" for="errq">Код или текст ошибки</label><input id="errq" name="q" type="search" placeholder="Например, 0x80070005 или «принтер»" autocomplete="off" spellcheck="false"></div><p class="muted small" id="errcount" aria-live="polite"></p></form>',
            '<nav class="chips-nav" aria-label="Разделы справочника"><ul class="chips">{}</ul></nav>'.format(''.join(
                '<li><a href="#g-{}">{}</a></li>'.format(slugify(g), esc(g)) for g in GROUPS))]
    for g in GROUPS:
        items = [e for e in ERRORS if e['g'] == g]
        body.append('<section class="errgroup" id="g-{}"><h2>{} <small>{}</small></h2><ul class="errlist">{}</ul></section>'.format(
            slugify(g), esc(g), len(items), ''.join('<li data-s="{}"><a href="{}/"><code>{}</code> <span>{}</span></a></li>'.format(
                esc((e['c'] + ' ' + e['m'] + ' ' + e['g']).lower()), e['slug'], esc(e['c']), esc(e['m'])) for e in items)))
    body.append(cta('ru', root))
    body.append('</main>')
    ld = [{'@context': 'https://schema.org', '@type': 'CollectionPage', 'name': title, 'description': desc, 'inLanguage': 'ru', 'url': BASE + path},
          crumbs_ld([('Главная', ''), ('Коды ошибок', path)])]
    html_ = head('ru', root, title + ' | Supernova', desc, path, None, ld) + '\n' + header('ru', root) + '\n' + '\n'.join(body) + '\n' + footer('ru', root)
    write(path, html_)
    PAGES.append((path, TODAY, '0.8', None))


def render_sitemap():
    out = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">']
    for path, lastmod, prio, alts in PAGES:
        out.append('  <url><loc>{}</loc><lastmod>{}</lastmod><priority>{}</priority>'.format(BASE + path, lastmod, prio))
        for l, p in (alts or {}).items():
            out.append('    <xhtml:link rel="alternate" hreflang="{}" href="{}"/>'.format(l, BASE + p))
        out.append('  </url>')
    out.append('</urlset>')
    write('sitemap.xml', '\n'.join(out) + '\n')


def main():
    # Чистим только сгенерированное, статику не трогаем.
    for d in ('en', 'kk', 'problems', 'errors'):
        shutil.rmtree(os.path.join(OUT, d), ignore_errors=True)
    for lang in LANGS:
        render_home(lang)
        for p in PROBLEMS:
            render_problem(p, lang)
    render_error_index()
    for e in ERRORS:
        render_error(e)
    render_sitemap()
    print('pages:', len(PAGES))


if __name__ == '__main__':
    sys.exit(main())
