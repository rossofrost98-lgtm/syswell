#!/usr/bin/env python3
"""Создаёт образцы вывода (en/ru) для тестов вердиктов и разбора таблиц winget.
Образцы составлены по документации и типичному выводу; настоящие образцы снимает tests/Capture-Fixtures.ps1."""
import json, os
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
F = os.path.join(ROOT, 'tests', 'fixtures')
os.makedirs(F, exist_ok=True)

C = []  # (name, id, text, level, admin, exitcode)
def case(name, id_, text, level, admin=True, code=None):
    C.append({'name': name, 'id': id_, 'text': text.strip('\n'), 'level': level, 'admin': admin, 'code': code})

# ---- SFC ----
case('sfc: нет нарушений (en)', 'sfc', """Beginning system scan.  This process will take some time.

Beginning verification phase of system scan.
Verification 100% complete.

Windows Resource Protection did not find any integrity violations.""", 'ok')
case('sfc: нет нарушений (ru)', 'sfc', """Начато сканирование системы. Этот процесс может занять некоторое время.

Начало этапа проверки при сканировании системы.
Проверка 100% завершена.

Защита ресурсов Windows не обнаружила нарушений целостности.""", 'ok')
case('sfc: исправлено (en)', 'sfc', """Verification 100% complete.

Windows Resource Protection found corrupt files and successfully repaired them.
For online repairs, details are included in the CBS log file located at
C:\\Windows\\Logs\\CBS\\CBS.log.""", 'ok')
case('sfc: исправлено (ru)', 'sfc', """Проверка 100% завершена.

Защита ресурсов Windows обнаружила поврежденные файлы и успешно их восстановила.
Для оперативного ремонта подробности см. в файле журнала CBS, расположенном по адресу
C:\\Windows\\Logs\\CBS\\CBS.log.""", 'ok')
case('sfc: не исправлено (en)', 'sfc', """Verification 100% complete.

Windows Resource Protection found corrupt files but was unable to fix some of them.
For online repairs, details are included in the CBS log file located at""", 'bad')
case('sfc: не исправлено (ru)', 'sfc', """Проверка 100% завершена.

Защита ресурсов Windows обнаружила поврежденные файлы, но не может восстановить некоторые из них.""", 'bad')
case('sfc: не удалось начать (en)', 'sfc', "Windows Resource Protection could not perform the requested operation.", 'bad')
case('sfc: не удалось начать (ru)', 'sfc', "Защите ресурсов Windows не удается выполнить запрошенную операцию.", 'bad')
case('sfc: ждёт перезагрузки (en)', 'sfc', "There is a system repair pending which requires reboot to complete.  Restart Windows and run sfc again.", 'warn')
case('sfc: ждёт перезагрузки (ru)', 'sfc', "Ожидается восстановление системы, для завершения которого требуется перезагрузка. Перезапустите Windows и повторно запустите sfc.", 'warn')
case('sfc: нет прав (en), без админа', 'sfc', "You must be an administrator running a console session in order to use the sfc utility.", 'bad', admin=False)
case('sfc: нет прав (ru), без админа', 'sfc', "Для использования программы sfc необходимо быть администратором, запустившим сеанс консоли.", 'bad', admin=False)

# ---- DISM ----
case('dism-check: чисто (en)', 'dism-check', """Deployment Image Servicing and Management tool
Version: 10.0.22621.1

Image Version: 10.0.22621.2428

No component store corruption detected.
The operation completed successfully.""", 'ok')
case('dism-check: чисто (ru)', 'dism-check', """Средство обслуживания образов развертывания и управления ими
Версия: 10.0.22621.1

Версия образа: 10.0.22621.2428

Повреждение хранилища компонентов не обнаружено.
Операция успешно завершена.""", 'ok')
case('dism-check: можно восстановить (en)', 'dism-check', "The component store is repairable.\nThe operation completed successfully.", 'warn')
case('dism-check: можно восстановить (ru)', 'dism-check', "Хранилище компонентов подлежит восстановлению.\nОперация успешно завершена.", 'warn')
case('dism-check: нельзя восстановить (en)', 'dism-check', "The component store is not repairable.\nThe operation completed successfully.", 'bad')
case('dism-restore: успех (en)', 'dism-restore', "[==========================100.0%==========================]\nThe restore operation completed successfully.\nThe operation completed successfully.\nWindows Resource Protection did not find any integrity violations.", 'ok')
case('dism-restore: успех (ru)', 'dism-restore', "Операция восстановления успешно завершена.\nОперация успешно завершена.\nЗащита ресурсов Windows не обнаружила нарушений целостности.", 'ok')
case('dism-restore: нет источника (en)', 'dism-restore', "Error: 0x800f081f\n\nThe source files could not be found.\nUse the \"Source\" option to specify the location of the files that are required to restore the feature.", 'bad')
case('dism-restore: после DISM sfc не справился (en)', 'dism-restore', "The restore operation completed successfully.\nWindows Resource Protection found corrupt files but was unable to fix some of them.", 'bad')

# ---- CHKDSK ----
case('chkdsk: нет проблем (en)', 'chkdsk-scan', "The type of the file system is NTFS.\n\nStage 1: Examining basic file system structure ...\nWindows has scanned the file system and found no problems.\nNo further action is required.", 'ok')
case('chkdsk: нет проблем (ru)', 'chkdsk-scan', "Тип файловой системы: NTFS.\n\nЭтап 1. Проверка базовой структуры файловой системы...\nWindows просканировала файловую систему и не обнаружила проблем.\nДополнительные действия не требуются.", 'ok')
case('chkdsk: есть проблемы (en)', 'chkdsk-scan', "Windows has scanned the file system and found problems.\nRun CHKDSK with the /F (fix) option to correct these.", 'warn')
case('chkdsk: RAW (en)', 'chkdsk-scan', "The type of the file system is RAW.\nCHKDSK is not available for RAW drives.", 'bad')
case('chkdsk: RAW (ru)', 'chkdsk-scan', "Тип файловой системы: RAW.\nCHKDSK недоступен для дисков RAW.", 'bad')

# ---- WMI ----
case('wmi: согласован (en)', 'wmi-verify', "WMI repository is consistent", 'ok')
case('wmi: согласован (ru)', 'wmi-verify', "Репозиторий WMI согласован", 'ok')
case('wmi: не согласован (en)', 'wmi-verify', "WMI repository is inconsistent", 'bad')
case('wmi: не согласован (ru)', 'wmi-verify', "Репозиторий WMI не согласован", 'bad')

# ---- TRIM ----
case('trim: включён (en)', 'trimq', "NTFS DisableDeleteNotify = 0  (Allows TRIM operations to be sent to the storage device)\nReFS DisableDeleteNotify = 0  (Allows TRIM operations to be sent to the storage device)", 'ok')
case('trim: включён (ru)', 'trimq', "NTFS DisableDeleteNotify = 0 (Разрешает отправку операций TRIM на устройство хранения)", 'ok')
case('trim: выключен', 'trimq', "NTFS DisableDeleteNotify = 1  (Disallows TRIM operations to be sent to the storage device)", 'warn')
case('trim: не задан', 'trimq', "NTFS DisableDeleteNotify is not currently set", 'ok')

# ---- время ----
case('time-sync: успех (en)', 'time-sync', "Sending resync command to local computer\nThe command completed successfully.", 'ok')
case('time-sync: успех (ru)', 'time-sync', "Отправка команды повторной синхронизации на локальный компьютер\nКоманда выполнена успешно.", 'ok')
case('time-sync: неудача (en)', 'time-sync', "Sending resync command to local computer\nThe computer did not resync because no time data was available.", 'warn')
case('time-sync: неудача (ru)', 'time-sync', "Отправка команды повторной синхронизации на локальный компьютер\nКомпьютер не синхронизирован, так как данные о времени недоступны.", 'warn')

# ---- общие ----
case('общее: код возврата не 0', 'dns-flush', "Windows IP Configuration", 'warn', code=1)
case('общее: чисто', 'dns-flush', "Windows IP Configuration\n\nSuccessfully flushed the DNS Resolver Cache.", 'ok', code=0)
case('общее: строка ОШИБКА', 'temp-clean', "Очистка: C:\\Temp\nОШИБКА: Отказано в доступе", 'warn')
case('общее: нет прав, без админа', 'dns-flush', "Could not flush the DNS Resolver Cache: Function failed during execution. Access is denied.", 'bad', admin=False)
case('сброс обновлений всегда просит перезагрузку', 'wu-reset', "Готово.", 'warn')
case('сброс сети всегда просит перезагрузку', 'net-reset', "Successfully reset the Winsock Catalog.", 'warn')

json.dump(C, open(os.path.join(F, 'verdict_cases.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

# ---- winget: таблицы (выравнивание считаем по символам, как это делает winget) ----
def table(cols, widths, rows, junk_before=True, footer=None):
    def line(vals):
        out = ''
        for v, w in zip(vals, widths): out += v.ljust(w)
        return out.rstrip()
    L = []
    if junk_before: L += ['   - ', '   \\ ', '   | ', '   / ']
    L.append(line(cols))
    L.append('-' * (sum(widths) - 1))
    for r in rows: L.append(line(r))
    if footer: L += ['', footer]
    return '\n'.join(L) + '\n'

w = [28, 29, 15, 15, 8]
open(os.path.join(F, 'winget_search_en.txt'), 'w', encoding='utf-8').write(table(
    ['Name', 'Id', 'Version', 'Match', 'Source'], w, [
    ['7-Zip', '7zip.7zip', '24.09', 'Moniker: 7zip', 'winget'],
    ['7-Zip Alpha (Preview)', '7zip.7zip.Alpha', '24.01.0.0', 'Tag: 7zip', 'winget'],
    ['PeaZip', 'Giorgiotani.Peazip', '10.0.0', 'Tag: 7zip', 'winget'],
    ['NanaZip', '9N8G7TSCL18R', 'Unknown', 'Tag: 7zip', 'msstore']]))
w = [28, 31, 15, 18, 8]
open(os.path.join(F, 'winget_search_ru.txt'), 'w', encoding='utf-8').write(table(
    ['Имя', 'Идентификатор', 'Версия', 'Соответствие', 'Источник'], w, [
    ['7-Zip', '7zip.7zip', '24.09', 'Moniker: 7zip', 'winget'],
    ['Яндекс Браузер', 'Yandex.Browser', '24.10.1.601', 'Tag: браузер', 'winget'],
    ['Блокнот++', 'Notepad++.Notepad++', '8.6.2', 'Tag: editor', 'winget']]))
w = [30, 32, 15, 12, 8]
open(os.path.join(F, 'winget_list_en.txt'), 'w', encoding='utf-8').write(table(
    ['Name', 'Id', 'Version', 'Available', 'Source'], w, [
    ['Microsoft Edge', 'Microsoft.Edge', '120.0.2210.91', '', 'winget'],
    ['Git', 'Git.Git', '2.43.0', '2.44.0', 'winget'],
    ['Some Local App', 'ARP\\Machine\\X64\\SomeApp', '1.0', '', ''],
    ['Notepad++ (64-bit x64)', 'Notepad++.Notepad++', '8.6.2', '8.6.4', 'winget']]))
w = [30, 28, 15, 13, 8]
open(os.path.join(F, 'winget_upgrade_ru.txt'), 'w', encoding='utf-8').write(table(
    ['Имя', 'Идентификатор', 'Версия', 'Доступно', 'Источник'], w, [
    ['Git', 'Git.Git', '2.43.0', '2.44.0', 'winget'],
    ['VLC media player', 'VideoLAN.VLC', '3.0.18', '3.0.20', 'winget']],
    footer='Обновлений доступно: 2.'))
open(os.path.join(F, 'winget_empty_en.txt'), 'w', encoding='utf-8').write("No package found matching input criteria.\n")

expect = [
 {'file': 'winget_search_en.txt', 'mode': 'search', 'ids': ['7zip.7zip', '7zip.7zip.Alpha', 'Giorgiotani.Peazip', '9N8G7TSCL18R'], 'last': ['winget', 'winget', 'winget', 'msstore']},
 {'file': 'winget_search_ru.txt', 'mode': 'search', 'ids': ['7zip.7zip', 'Yandex.Browser', 'Notepad++.Notepad++'], 'last': ['winget', 'winget', 'winget']},
 {'file': 'winget_list_en.txt', 'mode': 'list', 'ids': ['Microsoft.Edge', 'Git.Git', 'Notepad++.Notepad++'], 'last': ['winget', 'winget', 'winget']},
 {'file': 'winget_upgrade_ru.txt', 'mode': 'upgrade', 'ids': ['Git.Git', 'VideoLAN.VLC'], 'last': ['winget', 'winget']},
 {'file': 'winget_empty_en.txt', 'mode': 'search', 'ids': [], 'last': []},
]
json.dump(expect, open(os.path.join(F, 'winget_expect.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('cases', len(C), 'winget fixtures', len(expect))
