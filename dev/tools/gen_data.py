import re, json
L = open('/home/claude/merged3.txt', encoding='utf-8').read().split('\n')
n = len(L)

def ind(s): return len(s) - len(s.lstrip(' '))
H2 = re.compile(r'^---\s+(.+?)\s+-{3,}\s*$')
ARROW = re.compile(r'^\s{2}(\S.*?)\s+→\s+(.+)$')

def h1_index(prefix):
    for i in range(n - 2):
        if re.match(r'^={20,}$', L[i].strip()) and L[i+1].strip().startswith(prefix) and re.match(r'^={20,}$', L[i+2].strip()):
            return i + 1
    raise SystemExit('H1 not found: ' + prefix)

def next_h1(start):
    for i in range(start + 2, n - 2):
        if re.match(r'^={20,}$', L[i].strip()) and L[i+1].strip() and re.match(r'^={20,}$', L[i+2].strip()):
            return i + 1
    return n

# ---------- Win+R ----------
s10 = h1_index('10. WIN+R'); e10 = h1_index('11. WINGET')
winr = []; grp = None; last = None
for i in range(s10, e10):
    t = L[i]
    m = H2.match(t.strip())
    if m and ind(t) <= 1:
        title = m.group(1)
        mm = re.match(r'^10\.(\d+)\s+(.+)$', title)
        if mm and 1 <= int(mm.group(1)) <= 7:
            grp = mm.group(2); last = None
        else:
            grp = None; last = None
        continue
    if grp is None: continue
    a = ARROW.match(t)
    if a and ind(t) == 2:
        last = {'g': grp, 'c': a.group(1).strip(), 'd': a.group(2).strip()}
        winr.append(last); continue
    if last and ind(t) >= 12 and t.strip():
        last['d'] += ' ' + t.strip(); continue
    if not t.strip(): last = None
# чистка
for r in winr:
    r['g'] = re.sub(r'\s+', ' ', r['g'])

# ---------- Каталог winget ----------
s11 = h1_index('11. WINGET'); e11 = next_h1(s11)
apps = []; cat = None
for i in range(s11, e11):
    t = L[i]
    m = H2.match(t.strip())
    if m:
        mm = re.match(r'^11\.(\d+)\s+Каталог:\s*(.+)$', m.group(1))
        cat = mm.group(2) if mm else None
        continue
    if cat is None: continue
    a = ARROW.match(t)
    if a and ind(t) == 2:
        apps.append({'k': cat, 'i': a.group(1).strip(), 'n': a.group(2).strip()})

# ---------- Справочник ошибок ----------
errs = []
def add(g, code, meaning, action):
    errs.append({'g': g, 'c': code.strip(), 'm': meaning.strip(), 'a': action.strip(), 'p': (not action.strip())})

DICT = [
  re.compile(r'^\s{2}(0x[0-9A-Fa-f]{4,8}(?:,\s*0x[0-9A-Fa-f]+)*)\s{2,}(.+)$'),
  re.compile(r'^\s{2}(Error \d+)\s{2,}(.+)$'),
  re.compile(r'^\s{2}(\d{4})\s{2,}(.+)$'),
]
def split_ma(text):
    p = text.find(' -> ')
    if p > 0: return (text[:p], text[p+4:])
    if text.rstrip().endswith(' ->'): return (text.rstrip()[:-3], '')
    return (text, '')

# D
sD = h1_index('D. СЛОВАРЬ'); eD = h1_index('E. РАЗБОР')
g = 'Общие'; last = None
for i in range(sD, eD):
    t = L[i]
    m = H2.match(t.strip())
    if m and ind(t) <= 1:
        g = m.group(1); g = re.sub(r'\s*\(.*?\)\s*$', '', g); last = None; continue
    row = None
    for rx in DICT:
        row = rx.match(t)
        if row: break
    if row:
        codes = [c.strip() for c in row.group(1).split(',')]
        mean, act = split_ma(row.group(2))
        last = []
        for c in codes:
            if re.fullmatch(r'\d{4}', c): c = 'MSI ' + c
            add(g, c, mean, act); last.append(errs[-1])
        continue
    if last and ind(t) >= 12 and t.strip():
        for e in last:
            if e['a'] or e.get('p'): e['a'] = (e['a'] + ' ' + t.strip()).strip()
            else: e['m'] += ' ' + t.strip()
        continue
    if not t.strip(): last = None

# 10.10 принтеры
sP = None
for i in range(s10, e10):
    m = H2.match(L[i].strip())
    if m and m.group(1).startswith('10.10'): sP = i; break
eP = e10
for i in range(sP + 1, e10):
    if H2.match(L[i].strip()): eP = i; break
last = None
for i in range(sP + 1, eP):
    t = L[i]
    row = re.match(r'^\s{2}(0x[0-9A-Fa-f]{8})\s{2,}(.+)$', t)
    if row:
        mean, act = split_ma(row.group(2)); add('Принтеры', row.group(1), mean, act); last = errs[-1]; continue
    row = re.match(r'^\s{2}(Событие PrintService 808)\s+(.+)$', t)
    if row:
        mean, act = split_ma(row.group(2)); add('Принтеры', 'PrintService 808', mean, act); last = errs[-1]; continue
    if last and ind(t) >= 12 and t.strip():
        if last['a'] or last.get('p'): last['a'] = (last['a'] + ' ' + t.strip()).strip()
        else: last['m'] += ' ' + t.strip()
        continue
    if not t.strip(): last = None

# J (BSOD)
sJ = h1_index('J. КОДЫ'); eJ = h1_index('K. КОДЫ')
last = None; pending = None
for i in range(sJ, eJ):
    t = L[i]
    row = re.match(r'^\s{2}([A-Z][A-Z0-9_]{5,}(?: \(0x[0-9A-Fa-f]+\))?)\s{3,}(.+)$', t)
    if row:
        mean, act = split_ma(row.group(2)); add('BSOD и загрузка', row.group(1), mean, act); last = errs[-1]; pending = None; continue
    row = re.match(r'^\s{2}([A-Z][A-Z0-9_]{5,}.*\))\s*$', t)
    if row and ind(L[i+1]) >= 30 and L[i+1].strip():
        mean, act = split_ma(L[i+1].strip()); add('BSOD и загрузка', row.group(1), mean, act); last = errs[-1]; continue
    row = re.match(r'^\s{2}(0x[cC][0-9A-Fa-f]{7})\s{2,}(.+)$', t)
    if row:
        mean, act = split_ma(row.group(2)); add('BSOD и загрузка', row.group(1), mean, act); last = errs[-1]; continue
    row = re.match(r'^\s{2}(«[^»]+»(?:\s*/\s*«[^»]+»)?)\s*(.*)$', t)
    if row and L[i].strip().startswith('«'):
        mean, act = split_ma(row.group(2) if row.group(2) else '')
        add('BSOD и загрузка', row.group(1), mean, act); last = errs[-1]; continue
    if last and ind(t) >= 12 and t.strip() and not t.strip().startswith('Шаг'):
        if last['a']: last['a'] += ' ' + t.strip()
        else: last['a'] = t.strip().lstrip('-> ').strip()
        continue
    if not t.strip(): last = None

# K
sK = h1_index('K. КОДЫ'); eK = next_h1(sK)
for i in range(sK, eK):
    row = re.match(r'^\s{2}(Код \d+)\s{2,}(.+)$', L[i])
    if row:
        mean, act = split_ma(row.group(2)); add('Диспетчер устройств', row.group(1), mean, act)

# C (универсальные)
sC = None
for i in range(n):
    if L[i].startswith('C. УНИВЕРСАЛЬНЫЕ') or (L[i].strip().startswith('C. УНИВЕРСАЛЬНЫЕ')): sC = i; break
eC = h1_index('D. СЛОВАРЬ')
cur = None; body = []
def flush_c():
    global cur, body
    if cur:
        text = ' '.join(b.strip() for b in body if b.strip())
        m = re.split(r'\s(?=Что делать)', text, maxsplit=1)
        mean = m[0]; act = m[1] if len(m) > 1 else ''
        mean = re.sub(r'^Простыми словами:\s*', '', mean)
        add('Универсальные ошибки', cur, mean, act or text)
    cur = None; body = []
for i in range(sC, eC):
    t = L[i]
    m = re.match(r'^C-(\d+)\.\s+(.+)$', t)
    if m:
        flush_c(); cur = m.group(2); continue
    if cur is not None: body.append(t)
flush_c()

# вручную: частые сообщения
manual = [
 ('Системные файлы (SFC)', 'Windows Resource Protection did not find any integrity violations', 'Защита ресурсов Windows не обнаружила нарушений целостности: системные файлы в порядке.', 'Ничего делать не нужно.'),
 ('Системные файлы (SFC)', 'Windows Resource Protection found corrupt files and successfully repaired them', 'Повреждённые файлы найдены и восстановлены.', 'Перезагрузите ПК.'),
 ('Системные файлы (SFC)', 'Windows Resource Protection found corrupt files but was unable to fix some of them', 'Часть повреждений исправить не удалось.', 'Запустите «Полное восстановление (DISM + SFC)», затем снова SFC; если не помогло - SFC в безопасном режиме или обновление Windows «поверх».'),
 ('Системные файлы (SFC)', 'Windows Resource Protection could not perform the requested operation', 'Проверка не началась.', 'Запустите от администратора и/или в безопасном режиме; проверьте службу TrustedInstaller; выполните chkdsk.'),
 ('Системные файлы (SFC)', 'There is a system repair pending which requires reboot to complete', 'Ожидается перезагрузка для завершения ремонта.', 'Перезагрузите ПК и повторите.'),
 ('Сеть', 'Request timed out', 'Узел не ответил на ping.', 'Узел выключен, нет маршрута или ping запрещён (это не всегда ошибка). Проверьте другой адрес, например 8.8.8.8.'),
 ('Сеть', 'Destination host unreachable', 'Нет маршрута к узлу.', 'Проверьте кабель/Wi-Fi, IP, маску и шлюз (ipconfig /all).'),
 ('Сеть', 'Ping request could not find host', 'Имя не превращается в адрес: проблема DNS.', 'Проверьте ping 8.8.8.8; если он идёт - смените DNS (действие «Задать публичный DNS»).'),
 ('Сеть', 'IP-адрес 169.254.x.x', 'ПК не получил адрес от роутера (DHCP не отвечает).', 'Перезагрузите роутер, проверьте кабель, ipconfig /release и /renew, перезапустите адаптер.'),
 ('robocopy', 'Код завершения 0-7', 'Это НЕ ошибки: 0 - нечего копировать, 1 - скопировано, 2 - есть лишние файлы, 4 - несовпадения.', 'Только коды 8 и выше означают ошибки копирования.'),
 ('robocopy', 'Код завершения 8 и больше', 'Часть файлов не скопирована.', 'Смотрите журнал: ERROR 5 - нет прав, ERROR 32 - файл занят, ERROR 112 - нет места.'),
 ('chkdsk', 'The type of the file system is RAW', 'Windows не распознаёт файловую систему диска.', 'НЕ форматируйте, если данные нужны: проверьте кабель, SMART, используйте утилиты восстановления (TestDisk и др.).'),
 ('winget', 'Failed in attempting to update the source: winget', 'Не удалось обновить источник пакетов.', 'Проверьте интернет, время и прокси; выполните «Исправить winget» (сброс источников).'),
 ('winget', 'No package found matching input criteria', 'Пакет с таким ID/именем не найден.', 'Выполните поиск (winget search), возьмите точный ID; обновите источники.'),
 ('winget', 'Installer hash does not match', 'Хэш скачанного файла не совпал с каталогом.', 'Подождите обновления каталога или скачайте программу с сайта разработчика; не отключайте проверку хэша без необходимости.'),
]
for g, c, m, a in manual: add(g, c, m, a)
winget_codes = [
 ('0x8A15000F', 'Данные, нужные источнику, отсутствуют (SOURCE_DATA_MISSING).', 'Сбросьте и обновите источники: winget source reset --force (от админа), затем winget source update; проверьте интернет, время, прокси.'),
 ('0x8A150010', 'Ни один установщик пакета не подходит для этой системы (NO_APPLICABLE_INSTALLER).', 'Пакет не для вашей архитектуры или версии Windows. Проверьте winget show --id <ID>, попробуйте --architecture x64 или другой пакет.'),
 ('0x8A150011', 'Хэш скачанного установщика не совпал с манифестом (INSTALLER_HASH_MISMATCH).', 'Файл на сервере изменился или повреждён при скачивании: подождите обновления каталога или скачайте программу с сайта разработчика; проверку хэша не отключайте без необходимости.'),
 ('0x8A150014', 'Пакеты не найдены (NO_APPLICATIONS_FOUND).', 'Проверьте запрос и ID: winget search <название>; обновите источники.'),
 ('0x8A15001C', 'Приложение Microsoft Store заблокировано политикой (MSSTORE_APP_BLOCKED_BY_POLICY).', 'Политика организации блокирует Store: обратитесь к администратору или используйте источник winget.'),
 ('0x8A15001E', 'Не удалось установить приложение Microsoft Store (MSSTORE_INSTALL_FAILED).', 'Проверьте вход в Microsoft Store, сбросьте кэш (wsreset), повторите; либо ставьте через источник winget.'),
 ('0x8A15002A', 'Манифест пакета недействителен (INVALID_MANIFEST).', 'Проблема в описании пакета в каталоге: подождите исправления или установите программу с сайта разработчика.'),
 ('0x8A15002B', 'Подходящее обновление не найдено (UPDATE_NOT_APPLICABLE).', 'Это не ошибка: установлена последняя версия (или версия закреплена командой pin).'),
 ('0x8A15002C', 'winget upgrade --all завершился с ошибками (UPDATE_ALL_HAS_FAILURE).', 'Часть программ не обновилась: смотрите журнал по каждому пакету, обновите проблемные по одному.'),
 ('0x8A15002D', 'Установщик не прошёл проверку безопасности (INSTALLER_SECURITY_CHECK_FAILED).', 'Не запускайте этот установщик: получите программу с официального сайта и сверьте хэш.'),
 ('0x8A15004F', 'Версия для обновления не новее установленной (UPGRADE_VERSION_NOT_NEWER).', 'Не ошибка: обновлять нечего.'),
 ('0x8A15008E', 'Доступное обновление использует другую технологию установки (UPDATE_INSTALL_TECHNOLOGY_MISMATCH).', 'Удалите старую версию и установите заново, либо обновите программу её собственным обновлятором.'),
 ('0x8A150101', 'Приложение сейчас запущено (INSTALL_PACKAGE_IN_USE).', 'Закройте программу и повторите установку или обновление.'),
]
for c, m, a in winget_codes: add('winget', c, m, a)



# ---------- ручная правка: аккуратные записи вместо автоматического разбора прозы ----------
errs[:] = [e for e in errs if e['g'] != 'Универсальные ошибки' and not (e['g'] == 'BSOD и загрузка' and e['c'].startswith('«'))]
for e in errs:
    if e['c'] == 'MSI 1641' and not e['a']:
        e['a'] = 'Ничего делать не нужно: установка завершена, система сама перезагружается.'
U = 'Универсальные ошибки'
curated = [
 (U, '«Access is denied» / «Отказано в доступе» / Error 5 / 0x80070005', 'Windows не разрешает операцию: нет прав администратора, объект защищён или занят.', 'Откройте консоль от администратора; закройте программу, использующую файл; возьмите файл во владение (takeown /f "<путь>" /a и icacls "<путь>" /grant *S-1-5-32-544:F); для защищённых системных ключей - безопасный режим или PsExec -s; в домене - обратитесь к администратору.'),
 (U, '«is not recognized as an internal or external command» / «не является внутренней или внешней командой»', 'Консоль не знает такую команду.', 'Проверьте опечатку; установите программу и перезапустите консоль (PATH обновляется только в новой консоли); запустите по полному пути в кавычках. wmic удалён из Windows 11 24H2+, а gpedit.msc нет в Home. В PowerShell для файлов из текущей папки пишите .\\xxx.exe.'),
 (U, '«The requested operation requires elevation» / Error 740 / «требуется повышение»', 'Нужна консоль с правами администратора.', 'Запустите CMD или PowerShell от имени администратора (Пуск, поиск, Ctrl+Shift+Enter).'),
 (U, '«The parameter is incorrect» / «Параметр задан неверно» / Error 87 / 0x80070057', 'В команде есть ошибка.', 'Проверьте пробелы и дефисы (длинное тире из Word ломает ключи), кавычки, для sc - пробел после «=» (start= demand); справка: команда /? или Get-Help.'),
 (U, '«The system cannot find the file specified» / Error 2 / 0x80070002 / «path specified» / Error 3 / 0x80070003', 'Файла или пути нет там, где указано.', 'Проверьте путь и кавычки вокруг путей с пробелами, букву диска (в среде восстановления буквы другие), создайте папку заранее.'),
 (U, '«used by another process» / Error 32 / 0x80070020', 'Файл занят другой программой.', 'Закройте программу (найдите её в Process Explorer: Ctrl+F по имени файла), перезагрузитесь или удалите файл в безопасном режиме; проверьте, не держит ли его антивирус.'),
 (U, '«There is not enough space on the disk» / Error 112 / 0x80070070', 'Нет места на диске.', 'Освободите место (очистка диска, DISM /StartComponentCleanup, WizTree); для обновлений Windows нужно 20+ ГБ свободного места.'),
 (U, '«Running scripts is disabled on this system» (PSSecurityException)', 'PowerShell запрещает запуск файлов .ps1.', 'Set-ExecutionPolicy RemoteSigned -Scope CurrentUser; если политика задана через GPO (MachinePolicy/UserPolicy в Get-ExecutionPolicy -List) - нужен администратор домена; разово: powershell -ExecutionPolicy Bypass -File "скрипт.ps1".'),
 (U, '«The filename, directory name, or volume label syntax is incorrect»', 'В пути недопустимый символ или сломанные кавычки.', 'Перепечатайте кавычки, уберите лишние символы; путь, заканчивающийся на \\ перед закрывающей кавычкой ("D:\\"), экранирует кавычку - пишите "D:\\\\" или D:\\. .'),
 (U, '«The RPC server is unavailable» / Error 1722 / 0x800706BA', 'Не работает RPC/WMI либо нет связи с удалённым ПК.', 'Проверьте службы RpcSs и Winmgmt, затем winmgmt /verifyrepository; для удалённых ПК - имя и DNS, брандмауэр (WMI, удалённое управление службами), службы на той стороне.'),
 (U, '«A required privilege is not held by the client» / Error 1314', 'Нужны права администратора (reg load, shutdown /o).', 'Запустите консоль от имени администратора.'),
 (U, '«the file contains a virus or potentially unwanted software» / 0x800700E1', 'Защитник Windows заблокировал файл.', 'Проверьте источник и контрольную сумму (certutil -hashfile); скачивайте только с официального сайта; журнал: Get-MpThreatDetection; исключения добавляйте только осознанно.'),
 ('Службы', 'Error 1058', 'Служба отключена или нет связанных с ней устройств.', 'sc config <служба> start= demand, затем net start <служба> (или действие «Включить отключённые важные службы»).'),
 ('Службы', 'Error 1060', 'Такой службы нет (опечатка в имени).', 'Имена смотрите командой sc query state= all; нужно «Имя службы», а не отображаемое.'),
 ('Службы', 'Error 1068', 'Не запустилась зависимая служба.', 'sc qc <служба> (строка DEPENDENCIES), запустите зависимости по очереди.'),
 ('Службы', 'Error 1053', 'Служба не ответила на запуск вовремя.', 'Перезагрузка, затем sfc /scannow: возможно, повреждён файл службы.'),
 ('Службы', 'Error 1056', 'Служба уже запущена.', 'Это не ошибка, ничего делать не нужно.'),
 ('Общие', 'Error 740', 'Операция требует повышения прав.', 'Запустите консоль от имени администратора.'),
 ('Общие', 'Error 1314', 'Требуемая привилегия не предоставлена клиенту.', 'Запустите консоль от имени администратора.'),
 ('Общие', 'Error 32', 'Файл занят другим процессом.', 'Закройте программу, держащую файл, или перезагрузитесь.'),
 ('Общие', 'Error 112', 'Недостаточно места на диске.', 'Освободите место на диске.'),
 ('Общие', 'Error 1722', 'Сервер RPC недоступен.', 'Проверьте службы RpcSs и Winmgmt, брандмауэр, имя и DNS удалённого ПК.'),
 ('BSOD и загрузка', '«Reboot and Select proper Boot device or Insert Boot Media in selected Boot device and press a key»', 'BIOS/UEFI не нашёл загрузочный диск или раздел.', 'Проверьте порядок загрузки и режим UEFI/Legacy (GPT - UEFI, MBR - Legacy), виден ли диск в BIOS (если нет - диск или кабель), затем bootrec/bcdboot из среды восстановления.'),
 ('BSOD и загрузка', '«Operating System not found» / «No bootable device»', 'Загрузчик или загрузочный диск не найден.', 'То же, что выше: порядок загрузки, режим UEFI/Legacy, виден ли диск, затем bcdboot.'),
 ('BSOD и загрузка', '«A disk read error occurred. Press Ctrl+Alt+Del to restart»', 'При загрузке не удалось прочитать диск.', 'Проверьте диск и кабель (SMART), затем bootrec /fixmbr (для MBR) или bcdboot.'),
 ('BSOD и загрузка', '«Your PC/Device needs to be repaired»', 'Экран восстановления: Windows не смогла загрузиться (код вида 0xc000...).', 'Нажмите Enter/F1, «Устранение неполадок», «Командная строка», затем bcdboot и chkdsk; см. сценарий «Не загружается Windows» в документе.'),
]
for g, c, m, a in curated: add(g, c, m, a)
for e in errs: e.pop('p', None)
json.dump(errs, open('data_err.json', 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
json.dump(winr, open('data_winr.json', 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
# dedupe-apps
_seen=set(); apps=[a for a in apps if not (a['i'] in _seen or _seen.add(a['i']))]
json.dump(apps, open('data_apps.json', 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
print('winr', len(winr), 'apps', len(apps), 'errs', len(errs))
from collections import Counter
print(Counter(e['g'] for e in errs))
print(Counter(a['k'] for a in apps))
print(Counter(r['g'] for r in winr))
