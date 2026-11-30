@echo off
setlocal
cd /d "%~dp0"
echo ============================================================
echo  WinHelper checks (read-only, no administrator rights needed)
echo  Full variant: about 30-40 minutes.
echo  Do NOT close this window until it says DONE.
echo ============================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tests\Run-AllChecks.ps1" -Long
echo.
echo ============================================================
echo  DONE (if you see an error above, that is fine - send it to me too).
echo  Please send me the file run_log.txt from this folder.
echo ============================================================
if exist "%~dp0run_log.txt" explorer /select,"%~dp0run_log.txt"
echo.
pause
