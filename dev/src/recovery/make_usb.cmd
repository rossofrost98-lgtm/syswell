@echo off
rem Supernova Recovery: загрузочный ISO или флешка с окном Supernova Recovery (основа: WinPE от Microsoft).
rem Нужны: права администратора и Windows ADK с надстройкой WinPE (если их нет, ставятся сами через winget).
rem Исходник в UTF-8; при сборке файл перекодируется в CP866.
chcp 866 >nul
setlocal EnableExtensions EnableDelayedExpansion
title Supernova Recovery: сборка ISO и флешки
set "ME=%~dp0"
rem Без вопросов: make_usb.cmd /iso ["путь\к\файлу.iso"]  (для автоматической сборки)
set "PAUSE=pause" & set "AUTO=" & set "ISO=%USERPROFILE%\Desktop\Supernova_Recovery.iso"
if /i "%~1"=="/iso" (
  set "AUTO=1" & set "PAUSE=rem"
  if not "%~2"=="" set "ISO=%~f2"
)

net session >nul 2>&1
if errorlevel 1 (
  echo Нужны права администратора. Нажмите на файл правой кнопкой - "Запуск от имени администратора".
  %PAUSE% & exit /b 1
)

set "ADK=%ProgramFiles(x86)%\Windows Kits\10\Assessment and Deployment Kit"
if not exist "%ADK%\Windows Preinstallation Environment\amd64\en-us\winpe.wim" (
  where winget >nul 2>&1 && (
    echo.
    echo  Устанавливаю Windows ADK и надстройку WinPE от Microsoft ^(около 4 ГБ, 10-30 минут^)...
    winget install --id Microsoft.WindowsADK -e --silent --accept-package-agreements --accept-source-agreements
    winget install --id Microsoft.ADKPEAddon -e --silent --accept-package-agreements --accept-source-agreements
  )
)
if not exist "%ADK%\Windows Preinstallation Environment\amd64\en-us\winpe.wim" (
  echo.
  echo  Не удалось найти или установить Windows ADK с надстройкой WinPE.
  echo.
  echo  1. Скачайте и установите "Windows ADK" ^(достаточно компонента "Deployment Tools"^):
  echo     https://learn.microsoft.com/windows-hardware/get-started/adk-install
  echo  2. Там же скачайте и установите "Надстройку WinPE для Windows ADK".
  echo  3. Запустите этот файл ещё раз.
  echo.
  start "" "https://learn.microsoft.com/windows-hardware/get-started/adk-install"
  %PAUSE% & exit /b 1
)
if not exist "%ME%recovery.cmd" (echo Рядом с этим файлом нет recovery.cmd. & %PAUSE% & exit /b 1)
if not exist "%ME%recovery.hta" (echo Рядом с этим файлом нет recovery.hta. & %PAUSE% & exit /b 1)

call "%ADK%\Deployment Tools\DandISetEnv.bat" >nul
set "WORK=%SystemDrive%\SupernovaPE"
set "OC=%WinPERoot%\amd64\WinPE_OCs"

echo.
echo  ==============================================================
echo   SUPERNOVA RECOVERY: ЗАГРУЗОЧНЫЙ ISO И ФЛЕШКА
echo  ==============================================================
echo   После загрузки сразу открывается окно Supernova Recovery:
echo   загрузчик, CHKDSK, SFC, DISM, безопасный режим, спасение файлов.
echo   Сборка занимает 10-20 минут.
echo.
echo   1. Создать файл Supernova_Recovery.iso ^(для Ventoy, Rufus, виртуальной машины^)
echo   2. Записать сразу на флешку ^(флешка будет ОТФОРМАТИРОВАНА^)
echo.
set "MODE="
if defined AUTO (set "MODE=1") else (set /p "MODE=  Ваш выбор (1 или 2): ")
if not "%MODE%"=="1" if not "%MODE%"=="2" exit /b 0
if "%MODE%"=="2" (
  echo.
  echo  Подключённые съёмные диски:
  powershell -NoProfile -Command "Get-Volume | Where-Object DriveType -eq 'Removable' | Format-Table DriveLetter,FileSystemLabel,@{n='Size GB';e={[math]::Round($_.Size/1GB,1)}} -AutoSize"
  set "USB="
  set /p "USB=  Буква флешки, например F: "
  if not defined USB exit /b 0
  set "USB=!USB::=!:"
  if /i "!USB!"=="%SystemDrive%" (echo Это системный диск. & %PAUSE% & exit /b 1)
  echo.
  echo  ВСЕ ДАННЫЕ НА !USB! БУДУТ УДАЛЕНЫ.
  set "OKF="
  set /p "OKF=  Для продолжения введите букву флешки ещё раз: "
  set "OKF=!OKF::=!:"
  if /i not "!OKF!"=="!USB!" (echo Отменено. & %PAUSE% & exit /b 0)
)

echo.
echo  [1/5] Готовлю файлы WinPE...
if exist "%WORK%" (
  dism /Unmount-Image /MountDir:"%WORK%\mount" /Discard >nul 2>&1
  rd /s /q "%WORK%"
)
call copype amd64 "%WORK%" >nul
if errorlevel 1 (echo Ошибка copype. & %PAUSE% & exit /b 1)

echo  [2/5] Подключаю образ...
dism /Mount-Image /ImageFile:"%WORK%\media\sources\boot.wim" /Index:1 /MountDir:"%WORK%\mount" >nul
if errorlevel 1 (echo Ошибка подключения образа. & %PAUSE% & exit /b 1)

echo  [3/5] Добавляю компоненты: окно HTA, WMI, сценарии, PowerShell, DISM, русский язык...
for %%P in (WinPE-HTA WinPE-WMI WinPE-Scripting WinPE-NetFX WinPE-PowerShell WinPE-StorageWMI WinPE-DismCmdlets WinPE-EnhancedStorage WinPE-SecureBootCmdlets) do (
  if exist "%OC%\%%P.cab" dism /Image:"%WORK%\mount" /Add-Package /PackagePath:"%OC%\%%P.cab" >nul
  if exist "%OC%\ru-ru\%%P_ru-ru.cab" dism /Image:"%WORK%\mount" /Add-Package /PackagePath:"%OC%\ru-ru\%%P_ru-ru.cab" >nul
)
if exist "%OC%\ru-ru\lp.cab" (
  dism /Image:"%WORK%\mount" /Add-Package /PackagePath:"%OC%\ru-ru\lp.cab" >nul
  dism /Image:"%WORK%\mount" /Set-AllIntl:ru-RU >nul
  dism /Image:"%WORK%\mount" /Set-InputLocale:0409:00000409;0419:00000419 >nul
)

echo  [4/5] Добавляю окно Supernova Recovery и автозапуск...
md "%WORK%\mount\Supernova" 2>nul
copy /y "%ME%recovery.cmd" "%WORK%\mount\Supernova\recovery.cmd" >nul
copy /y "%ME%recovery.hta" "%WORK%\mount\Supernova\recovery.hta" >nul
rem Команда syswell: открыть окно. Берётся копия с флешки ^(если есть^), иначе из образа.
set "SC=%WORK%\mount\Windows\System32\syswell.cmd"
>"%SC%" echo @echo off
>>"%SC%" echo set "SWR="
>>"%SC%" echo for %%%%D in ^(C D E F G H I J K L M N O P Q R S T U V W Y Z^) do if exist %%%%D:\Supernova\recovery.hta if exist %%%%D:\Supernova\recovery.cmd if not defined SWR set "SWR=%%%%D:\Supernova"
>>"%SC%" echo if not defined SWR set "SWR=X:\Supernova"
>>"%SC%" echo if exist "%%SystemRoot%%\System32\mshta.exe" ^(start "" mshta.exe "%%SWR%%\recovery.hta"^) else ^(call "%%SWR%%\recovery.cmd"^)
set "SN=%WORK%\mount\Windows\System32\startnet.cmd"
>"%SN%" echo wpeinit
>>"%SN%" echo wpeutil UpdateBootInfo
>>"%SN%" echo call syswell.cmd
>>"%SN%" echo echo Supernova Recovery. Open the window again: syswell
md "%WORK%\media\Supernova" 2>nul
copy /y "%ME%recovery.cmd" "%WORK%\media\Supernova\recovery.cmd" >nul
copy /y "%ME%recovery.hta" "%WORK%\media\Supernova\recovery.hta" >nul

dism /Unmount-Image /MountDir:"%WORK%\mount" /Commit >nul
if errorlevel 1 (echo Ошибка сохранения образа. & %PAUSE% & exit /b 1)

echo  [5/5] Записываю...
if "%MODE%"=="2" (
  call MakeWinPEMedia /UFD /F "%WORK%" %USB%
) else (
  call MakeWinPEMedia /ISO /F "%WORK%" "%ISO%"
)
if errorlevel 1 (echo Ошибка записи. & %PAUSE% & exit /b 1)
echo.
if "%MODE%"=="2" (echo  Готово. Флешка %USB% готова.) else (echo  Готово. Файл: %ISO%. Скопируйте его на флешку Ventoy.)
echo.
echo  Как пользоваться: вставьте флешку в сломанный ПК, при включении нажмите клавишу
echo  выбора загрузки ^(обычно F12, F11, F8 или Esc^) и выберите флешку ^(в Ventoy: Supernova_Recovery^).
echo  Окно Supernova Recovery откроется само. Журнал и спасённые файлы пишутся в папку Supernova
echo  на диске, выбранном внизу окна ^(по умолчанию на флешке^).
rd /s /q "%WORK%" 2>nul
%PAUSE%
exit /b 0
