@echo off
rem Supernova: восстановление Windows из среды восстановления (WinRE, WinPE, установочная флешка Windows).
rem Работает без PowerShell и .NET: только стандартные команды Windows.
rem Исходник в UTF-8; при сборке файл перекодируется в CP866 (кодировка русской консоли).
chcp 866 >nul
setlocal EnableExtensions EnableDelayedExpansion
title Supernova: восстановление Windows
set "ME=%~dp0"
set "STAMP=%date%_%time:~0,5%"
set "STAMP=%STAMP:/=-%"
set "STAMP=%STAMP:.=-%"
set "STAMP=%STAMP: =%"
set "STAMP=%STAMP::=-%"
rem Запуск из окна Supernova Recovery: recovery.cmd /do ДЕЙСТВИЕ /win C: /out "D:\Supernova" [/full]
set "DO=" & set "ARGWIN=" & set "OUT=" & set "CHKFULL="
:args
if "%~1"=="" goto argsdone
if /i "%~1"=="/do" (set "DO=%~2" & shift & shift & goto args)
if /i "%~1"=="/win" (set "ARGWIN=%~2" & shift & shift & goto args)
if /i "%~1"=="/out" (set "OUT=%~2" & shift & shift & goto args)
if /i "%~1"=="/full" (set "CHKFULL=1" & shift & goto args)
shift & goto args
:argsdone
rem Журнал, копия BCD и спасённые файлы: рядом с меню или в папке /out
set "BASE=%ME%"
if defined OUT (
  md "%OUT%" 2>nul
  if exist "%OUT%\" set "BASE=%OUT%\"
)
set "LOG=%BASE%Supernova_recovery_log.txt"
(echo.)>>"%LOG%" 2>nul || set "LOG=%TEMP%\Supernova_recovery_log.txt"
set "TMPD=%TEMP%"
if not defined TMPD set "TMPD=X:\Windows\Temp"
call :log "===== Supernova recovery: %date% %time% ====="

rem --- Тип загрузки: UEFI или BIOS ---
set "FW=BIOS"
for /f "tokens=3" %%A in ('reg query HKLM\System\CurrentControlSet\Control /v PEFirmwareType 2^>nul ^| find "PEFirmwareType"') do if "%%A"=="0x2" set "FW=UEFI"
if "%FW%"=="BIOS" (bcdedit 2>nul | find /i "winload.efi" >nul && set "FW=UEFI")
call :log "Тип загрузки: %FW%"

call :findwin
if not defined WIN goto nowin
if defined DO goto doone

:menu
cls
echo.
echo   ==================================================================
echo    SUPERNOVA: ВОССТАНОВЛЕНИЕ WINDOWS
echo   ==================================================================
echo    Windows: %WIN%  %WINNAME%
echo    Загрузка: %FW%     Журнал: %LOG%
echo   ------------------------------------------------------------------
echo    1. Диагностика: что сломано ^(ничего не меняет^)
echo    2. Исправить загрузку Windows ^(загрузчик и BCD^)
echo    3. Проверить и исправить диск ^(CHKDSK^)
echo    4. Проверить системные файлы ^(SFC^)
echo    5. Восстановить компоненты Windows ^(DISM^)
echo    6. Отменить зависшие обновления
echo    7. Безопасный режим при следующей загрузке: включить или выключить
echo    8. Откатить к точке восстановления
echo    9. Спасти личные файлы на флешку
echo   ------------------------------------------------------------------
echo    R. Полный ремонт по порядку: 2, 3, 4, 5 ^(рекомендуется^)
echo    W. Выбрать другую Windows     C. Командная строка     Q. Выход
echo   ==================================================================
set "CH="
set /p "CH=   Ваш выбор: "
if /i "%CH%"=="1" call :diag & goto pause
if /i "%CH%"=="2" call :fixboot & goto pause
if /i "%CH%"=="3" call :chk & goto pause
if /i "%CH%"=="4" call :sfc & goto pause
if /i "%CH%"=="5" call :dism & goto pause
if /i "%CH%"=="6" call :pending & goto pause
if /i "%CH%"=="7" call :safemode & goto pause
if /i "%CH%"=="8" call :restore & goto pause
if /i "%CH%"=="9" call :rescue & goto pause
if /i "%CH%"=="R" call :fullrepair & goto pause
if /i "%CH%"=="W" set "WIN=" & call :findwin & goto menu
if /i "%CH%"=="C" echo Чтобы вернуться в меню, введите exit. & cmd /k & goto menu
if /i "%CH%"=="Q" goto quit
goto menu

:pause
echo.
echo   Готово. Подробности в журнале: %LOG%
pause
goto menu

:quit
echo.
set "RB="
set /p "RB=   Перезагрузить компьютер сейчас? (Д/Н, Y/N): "
call :log "Выход"
call :yes "%RB%" && goto reboot
endlocal & exit /b 0
:reboot
if exist "%SystemRoot%\System32\wpeutil.exe" (wpeutil reboot) else (shutdown /r /t 0)
exit /b 0

rem ======================================================================
rem  Одно действие по команде из окна Supernova Recovery
:doone
if /i "%DO%"=="name" goto doname
set "OKDO="
for %%A in (diag fixboot chk sfc dism pending safemode restore rescue fullrepair) do if /i "%DO%"=="%%A" set "OKDO=1"
if not defined OKDO (echo Неизвестное действие: %DO% & endlocal & exit /b 2)
call :log "Из окна Supernova: %DO%"
call :%DO%
set "RCDO=%errorlevel%"
echo.
echo   Готово. Журнал: %LOG%
echo   Нажмите любую клавишу, чтобы вернуться в окно Supernova.
pause >nul
endlocal & exit /b %RCDO%

rem  Название Windows для окна (латиница, без перевода строки в консоли)
:doname
echo FW=%FW%
reg load HKLM\SW_OFF "%WIN%\Windows\System32\config\SOFTWARE" >nul 2>&1 || (endlocal & exit /b 0)
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v ProductName 2^>nul ^| find "ProductName"') do echo PN=%%B
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v DisplayVersion 2^>nul ^| find "DisplayVersion"') do echo DV=%%B
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v CurrentBuild 2^>nul ^| find "CurrentBuild"') do echo CB=%%B
reg unload HKLM\SW_OFF >nul 2>&1
endlocal & exit /b 0

rem ======================================================================
:nowin
echo.
echo   Не найден диск с Windows.
echo.
echo   Возможные причины:
echo    - диск зашифрован BitLocker. Разблокируйте его командой
echo      manage-bde -unlock C: -RecoveryPassword ВАШ-КЛЮЧ
echo      ^(ключ есть на account.microsoft.com/devicerecoverykey^), затем снова запустите recovery.cmd
echo    - Windows не видит диск: нужен драйвер дискового контроллера ^(RAID, Intel RST, VMD^)
echo    - диск неисправен: проверьте его в BIOS/UEFI
echo.
if exist "%SystemRoot%\System32\manage-bde.exe" manage-bde -status
call :log "Windows не найдена"
pause
endlocal & exit /b 1

rem ======================================================================
rem  Поиск установленной Windows на всех дисках, кроме диска среды восстановления
:findwin
if defined ARGWIN if exist "%ARGWIN%\Windows\System32\config\SYSTEM" (
  set "WIN=%ARGWIN%" & set "ARGWIN="
  goto winname
)
set "ARGWIN="
set "N=0"
for %%D in (C D E F G H I J K L M N O P R S T U V W Y Z) do (
  if exist "%%D:\Windows\System32\config\SYSTEM" if /i not "%%D:"=="%SystemDrive%" (
    set /a N+=1
    set "WD!N!=%%D:"
  )
)
if %N%==0 (set "WIN=" & exit /b 1)
if %N%==1 (set "WIN=%WD1%" & goto winname)
echo.
echo   Найдено несколько Windows:
for /l %%I in (1,1,%N%) do (
  call :readname !WD%%I!
  echo    %%I. !WD%%I!  !RN!
)
set "PK="
set /p "PK=   Номер нужной Windows: "
if not defined WD%PK% goto findwin
set "WIN=!WD%PK%!"
:winname
call :readname %WIN%
set "WINNAME=%RN%"
call :log "Windows: %WIN% %WINNAME%"
exit /b 0

rem  Название и версия Windows из реестра отключённой системы
:readname
set "RN="
reg load HKLM\SW_OFF "%~1\Windows\System32\config\SOFTWARE" >nul 2>&1 || exit /b 0
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v ProductName 2^>nul ^| find "ProductName"') do set "RN=%%B"
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v DisplayVersion 2^>nul ^| find "DisplayVersion"') do set "RN=!RN! %%B"
for /f "tokens=2,*" %%A in ('reg query "HKLM\SW_OFF\Microsoft\Windows NT\CurrentVersion" /v CurrentBuild 2^>nul ^| find "CurrentBuild"') do set "RN=!RN! (сборка %%B)"
reg unload HKLM\SW_OFF >nul 2>&1
exit /b 0

rem ======================================================================
rem  Свободная буква диска
:freeletter
set "%~1="
for %%L in (S T U V R Q P O N M) do (
  if not defined %~1 if not exist "%%L:\" set "%~1=%%L:"
)
exit /b 0

rem  Подключить системный раздел (EFI или 'Зарезервировано системой') и найти хранилище BCD
:mountsys
set "SYS=" & set "STORE=" & set "SYSMOUNTED="
if "%FW%"=="UEFI" (
  call :freeletter SYS
  mountvol !SYS! /S >nul 2>&1 && set "SYSMOUNTED=1"
  if not defined SYSMOUNTED (
    rem Раздел EFI уже может быть подключён под какой-то буквой
    set "SYS="
    for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if not defined SYS if exist "%%L:\EFI\Microsoft\Boot\" set "SYS=%%L:"
  )
  if defined SYS set "STORE=!SYS!\EFI\Microsoft\Boot\BCD"
) else (
  for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if not defined SYS if exist "%%L:\Boot\BCD" set "SYS=%%L:"
  if not defined SYS for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if not defined SYS if exist "%%L:\bootmgr" set "SYS=%%L:"
  if not defined SYS set "SYS=%WIN%"
  set "STORE=!SYS!\Boot\BCD"
)
exit /b 0
:umountsys
if defined SYSMOUNTED mountvol %SYS% /D >nul 2>&1
set "SYSMOUNTED="
exit /b 0

rem ======================================================================
:diag
call :log "--- Диагностика ---"
set "R=%TMPD%\sw_diag.txt"
(
echo ДИАГНОСТИКА SUPERNOVA  %date% %time%
echo Windows: %WIN% !WINNAME!
echo Тип загрузки: %FW%
echo.
echo [Свободное место на %WIN%]
fsutil volume diskfree %WIN%
echo.
echo [Диски и разделы]
) > "%R%" 2>&1
(echo list disk& echo list volume) > "%TMPD%\sw_dp.txt"
diskpart /s "%TMPD%\sw_dp.txt" >> "%R%" 2>&1
echo.>> "%R%"
echo [Состояние дисков по SMART]>> "%R%"
wmic diskdrive get model,status,size >> "%R%" 2>&1
if exist "%SystemRoot%\System32\manage-bde.exe" (echo [BitLocker]>> "%R%" & manage-bde -status %WIN% >> "%R%" 2>&1)
echo.>> "%R%"
echo [Загрузчик и BCD]>> "%R%"
call :mountsys
if defined STORE if exist "!STORE!" (
  echo Хранилище: !STORE!>> "%R%"
  bcdedit /store "!STORE!" /enum >> "%R%" 2>&1
  bcdedit /store "!STORE!" /enum {default} 2>nul | find /i "safeboot" >nul && echo ВНИМАНИЕ: включён безопасный режим ^(safeboot^)>> "%R%"
) else (
  echo ПРОБЛЕМА: хранилище загрузки BCD не найдено. Поможет пункт 2.>> "%R%"
)
call :umountsys
echo.>> "%R%"
echo [Незавершённые обновления]>> "%R%"
if exist "%WIN%\Windows\WinSxS\pending.xml" (echo ПРОБЛЕМА: есть незавершённые обновления ^(pending.xml^). Поможет пункт 6.>> "%R%") else (echo Нет.>> "%R%")
echo.>> "%R%"
echo [Последние синие экраны ^(дампы памяти^)]>> "%R%"
if exist "%WIN%\Windows\Minidump\*.dmp" (dir /b /o-d "%WIN%\Windows\Minidump\*.dmp" >> "%R%") else (echo Нет.>> "%R%")
echo.>> "%R%"
echo [Журнал автоматического восстановления Windows ^(SrtTrail^)]>> "%R%"
set "SRT=%WIN%\Windows\System32\LogFiles\Srt\SrtTrail.txt"
if exist "%SRT%" (type "%SRT%" | findstr /i /c:"Root cause" /c:"Основная причина" /c:"Repair action" /c:"Действие по восстановлению" /c:"Result" /c:"Результат" >> "%R%") else (echo Нет журнала.>> "%R%")
echo.>> "%R%"
echo [Файловая система %WIN% ^(только чтение, без исправлений^)]>> "%R%"
echo   Проверяю диск %WIN%, это может занять несколько минут...
chkdsk %WIN% >> "%R%" 2>&1
if errorlevel 1 (echo ПРОБЛЕМА: CHKDSK нашёл ошибки. Поможет пункт 3.>> "%R%") else (echo Ошибок файловой системы нет.>> "%R%")
type "%R%"
type "%R%" >> "%LOG%"
echo.
echo   Совет: если загрузка не работает - пункт 2, если синий экран или ошибки - пункт R.
exit /b 0

rem ======================================================================
:fixboot
call :log "--- Исправление загрузки ---"
echo.
echo   Восстанавливаю файлы загрузки Windows %WIN% ^(%FW%^)...
call :mountsys
if not defined SYS (
  echo   Не удалось найти системный раздел EFI. Откройте командную строку ^(C^) и проверьте diskpart: list volume.
  call :log "Системный раздел не найден"
  exit /b 1
)
rem Резервная копия старого BCD рядом с журналом
if exist "!STORE!" copy /y "!STORE!" "%BASE%BCD_backup_%STAMP%" >nul 2>&1
if "%FW%"=="UEFI" (
  bcdboot %WIN%\Windows /s %SYS% /f UEFI
  set "RC=!errorlevel!"
) else (
  bcdboot %WIN%\Windows /s %SYS% /f BIOS
  set "RC=!errorlevel!"
  if exist "%SystemRoot%\System32\bootrec.exe" (bootrec /fixmbr & bootrec /fixboot)
)
call :umountsys
if "!RC!"=="0" (echo   Загрузчик восстановлен. & call :log "bcdboot OK") else (echo   bcdboot завершился с ошибкой !RC!. & call :log "bcdboot ошибка !RC!")
exit /b 0

rem ======================================================================
:chk
call :log "--- CHKDSK ---"
echo.
echo   Обычная проверка: несколько минут. Полная ^(с поиском плохих секторов^): может занять часы.
set "OPT=/f"
if defined DO (
  if defined CHKFULL set "OPT=/f /r"
) else (
  set "FULL="
  set /p "FULL=   Сделать полную проверку? (Д/Н, Y/N): "
  call :yes "!FULL!" && set "OPT=/f /r"
)
chkdsk %WIN% %OPT% /x
call :log "chkdsk %OPT% код !errorlevel!"
exit /b 0

rem ======================================================================
:sfc
call :log "--- SFC ---"
echo.
echo   Проверяю системные файлы Windows %WIN%. Это займёт 10-30 минут...
sfc /scannow /offbootdir=%WIN%\ /offwindir=%WIN%\Windows
call :log "sfc код !errorlevel!"
exit /b 0

rem ======================================================================
:dism
call :log "--- DISM ---"
set "SRC="
for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
  if not defined SRC if exist "%%D:\sources\install.wim" set "SRC=/Source:WIM:%%D:\sources\install.wim:1 /LimitAccess"
  if not defined SRC if exist "%%D:\sources\install.esd" set "SRC=/Source:ESD:%%D:\sources\install.esd:1 /LimitAccess"
)
if defined SRC (echo   Источник файлов: установочная флешка Windows.) else (echo   Установочная флешка Windows не найдена: DISM попробует обойтись без неё.)
md "%WIN%\Windows\Temp\SupernovaDism" 2>nul
echo   Восстанавливаю компоненты Windows. Это может занять 15-40 минут...
dism /Image:%WIN%\ /Cleanup-Image /RestoreHealth %SRC% /ScratchDir:%WIN%\Windows\Temp\SupernovaDism
call :log "dism restorehealth код !errorlevel!"
exit /b 0

rem ======================================================================
:pending
call :log "--- Незавершённые обновления ---"
if not exist "%WIN%\Windows\WinSxS\pending.xml" (
  echo   Незавершённых обновлений нет.
)
md "%WIN%\Windows\Temp\SupernovaDism" 2>nul
dism /Image:%WIN%\ /Cleanup-Image /RevertPendingActions /ScratchDir:%WIN%\Windows\Temp\SupernovaDism
call :log "revertpendingactions код !errorlevel!"
echo   После загрузки Windows может показать 'Отмена изменений' - это нормально, дождитесь окончания.
exit /b 0

rem ======================================================================
:safemode
call :log "--- Безопасный режим ---"
call :mountsys
if not defined STORE (echo   Хранилище загрузки не найдено. Сначала пункт 2. & call :umountsys & exit /b 1)
if not exist "!STORE!" (echo   Хранилище загрузки не найдено. Сначала пункт 2. & call :umountsys & exit /b 1)
bcdedit /store "!STORE!" /enum {default} | find /i "safeboot" >nul
if errorlevel 1 (
  bcdedit /store "!STORE!" /set {default} safeboot minimal
  echo   Следующая загрузка будет в безопасном режиме. Чтобы вернуть обычный - выберите пункт 7 ещё раз
  echo   или в Windows запустите msconfig и снимите галочку 'Безопасный режим'.
  call :log "safeboot включён"
) else (
  bcdedit /store "!STORE!" /deletevalue {default} safeboot
  echo   Безопасный режим выключен: Windows загрузится как обычно.
  call :log "safeboot выключен"
)
call :umountsys
exit /b 0

rem ======================================================================
:restore
call :log "--- Точка восстановления ---"
if exist "%SystemRoot%\System32\rstrui.exe" (
  echo   Открываю восстановление системы для %WIN%...
  rstrui.exe /offline:%WIN%\Windows
) else (
  echo   В этой среде нет восстановления системы ^(rstrui^). Оно есть в среде восстановления самой Windows:
  echo   'Поиск и устранение неисправностей' - 'Дополнительные параметры' - 'Восстановление системы'.
)
exit /b 0

rem ======================================================================
:rescue
call :log "--- Спасение файлов ---"
set "DEST=%BASE%Спасённые_файлы_%STAMP%"
echo.
echo   Файлы будут скопированы в: %DEST%
echo   ^(Рабочий стол, Документы, Изображения, Загрузки, Видео, Музыка каждого пользователя^)
if not defined DO (
  set "OKC="
  set /p "OKC=   Начать? (Д/Н, Y/N): "
  call :yes "!OKC!" || exit /b 0
)
for /d %%U in ("%WIN%\Users\*") do (
  if /i not "%%~nxU"=="Public" if /i not "%%~nxU"=="Default" if /i not "%%~nxU"=="Default User" if /i not "%%~nxU"=="All Users" (
    for %%F in (Desktop Documents Pictures Downloads Videos Music) do (
      if exist "%%U\%%F" (
        echo   %%~nxU\%%F
        robocopy "%%U\%%F" "%DEST%\%%~nxU\%%F" /E /R:1 /W:1 /XJ /NFL /NDL /NP /NJH >nul
      )
    )
  )
)
echo   Готово: %DEST%
call :log "Файлы скопированы в %DEST%"
exit /b 0

rem ======================================================================
:fullrepair
call :log "=== Полный ремонт ==="
call :fixboot
call :chk
call :sfc
call :dism
echo.
if defined DO (echo   Полный ремонт закончен. Перезагрузите компьютер.) else (echo   Полный ремонт закончен. Выйдите ^(Q^) и перезагрузите компьютер.)
exit /b 0

rem ======================================================================
:log
>>"%LOG%" echo [%time:~0,8%] %~1
exit /b 0

rem  Ответ 'да': Д, д, Y, y
:yes
if "%~1"=="Д" exit /b 0
if "%~1"=="д" exit /b 0
if /i "%~1"=="Y" exit /b 0
exit /b 1
