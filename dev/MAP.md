# Карта Supernova (что где лежит)

Сборка: `python build/build.py` склеивает `src/*` по порядку в `dist/WinHelper.ps1` и `dist/Supernova.min.ps1`. EXE-лаунчер (`exe/`) вшивает min-файл.
Проверки: `python tools/check_static.py`, `python tools/validate_logic.py`, `tests/Run-Tests.ps1` (Pester 5).

| Файл в `src/` | Размер | Что внутри | Искать здесь |
|---|---|---|---|
| 00_header.ps1 | 6 КБ | шапка, версия, константы | версия, пути |
| 10_core.ps1 | 27 КБ | хелперы: New-DT, SB, Q, Format-Hint, Get-Verdict, Protect-Text, ConvertTo-ReportHtml (конфиг `Get-Cfg`/`Save-Cfg`/`Set-CfgValue` — в 00_header.ps1; PIN и аудит-лог бота — в 69_ui_remote.ps1) | вспомогательные функции |
| 20_data.ps1 + data/*.json | 2 КБ | загрузка JSON-данных; `data/lang.json` — переводы | тексты кнопок/плиток (ru/kk/en) |
| 30_actions.ps1 | 62 КБ | все действия `Add-Action` (очистка, сеть, ремонт); группа `$gClean` — очистка | плитка «Чистый реестр» (`clean-registry`) |
| 40_worker.ps1 | 187 КБ | фоновый поток: диагностика, `Invoke-QuickDiag`, `Invoke-SpeedTest`, `Invoke-UserBackup`, `Invoke-SelfUpdate` | всё, что выполняется в фоне и пишет прогресс |
| 50_ui.xaml | 98 КБ | разметка окна WPF, все кнопки (`BtnListReg`, `BtnFixAll`…) | внешний вид, имена кнопок |
| 60_ui_dialog.ps1 | 8 КБ | диалоги | |
| 61_ui_headless.ps1 | 30 КБ | режим без окна (консоль/служба) | |
| 62_ui_core.ps1 | 22 КБ | общие функции UI, `Start-WorkJob` | запуск задач, прогресс-бар |
| 63_ui_tabs.ps1 | 67 КБ | вкладки, быстрая диагностика, `Invoke-FixAction`, список программ и удаление | удаление приложений (`BtnListReg`, `BtnUninstSel`) |
| 64_ui_tools.ps1 | 66 КБ | инструменты, оценка, `Start-FixAll` | «исправить всё» |
| 65_ui_start.ps1 | 5 КБ | стартовый экран | |
| 66_ui_net.ps1 | 41 КБ | сетевые настройки (`NetIps/NetUser/NetPass`) | |
| 67_ui_extras.ps1 | 42 КБ | простой режим, `BtnSimpleSpeed`, диалог Telegram (`MainPc`) | скорость интернета, настройка бота |
| 68_ui_eds.ps1 | 5 КБ | ЭЦП | |
| 69_ui_remote.ps1 | 59 КБ | Telegram-бот, команды «обслужи…», `Resolve-BotTarget` | команды бота |

## Правки по докладу (9 пунктов)
1. Быстрая проверка → `Invoke-QuickDiag` теперь привязывает исправления `temp-clean` (диск) и `services-fix` (службы); проверено статически.
2. Удаление приложений в Pro → `BtnListReg` (63_ui_tabs, 50_ui.xaml).
3. Скорость интернета → `Invoke-SpeedTest` (реальный замер, Мбит/с, %).
4. «Кнопки не работают» → обработчики проверены, битых нет.
5. Чистый реестр → `clean-registry` (30_actions, lang.json), с резервной копией `.reg`.
6. Процент 0–100 → `Invoke-SpeedTest`, `Invoke-UserBackup`, `clean-registry`.
7. Бот: главный ПК = ПК, где добавили (`MainPc`), `BotAllow` по умолчанию = `TgChat`; команда «обслужи» требует админа и PIN. «обслужи» / «обслужи свой IP» (свой/мой/этот/главный/локальный) → локальный ПК (`Resolve-BotTarget`).
8. Rust-порт (конфиг, PIN, 56 действий, апдейтер) заархивирован в `archive/rust_port` (не публикуется). Основная линия — PowerShell/Python; все правки идут в `src/`.
9. Дизайн: тёмные карточки с зелёным акцентом, сетка 4 колонки — уже соответствует документу; доп. правок не требовалось (вживую не проверено).

## Архив
Основная линия — PowerShell/Python (`src/` → `build/build.py`, `exe/`). Rust-порт заархивирован в `archive/rust_port` (в git не попадает). Полная копия PS-версии: `archive/Supernova_powershell_2026-11-30.zip`.

## Что где (подписи)
| Что | Язык | Статус |
|---|---|---|
| `src/`, `dist/`, `build/`, `exe/`, `tools/`, `tests/` | **PYTHON + PowerShell** | основная линия (Python собирает и проверяет, логика на PowerShell) |
| `archive/rust_port/` | Rust | **архив**, не развивается и не публикуется |
