@echo off
cd /d "%~dp0"
echo Running Supernova self-test (the window is NOT shown; loading and integrity are checked)...
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0dist\WinHelper.ps1" -SelfTest
echo.
echo Exit code: %errorlevel%
pause
