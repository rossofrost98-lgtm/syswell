@echo off
rem Builds setup_supernova.exe (installer) next to Supernova.exe. Run build_exe.bat first.
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
"%CSC%" /nologo /target:winexe /optimize+ /win32icon:Supernova.ico /win32manifest:setup.manifest /r:System.Windows.Forms.dll /r:System.Drawing.dll /resource:..\..\Supernova.exe,Supernova.exe /out:..\..\setup_supernova.exe SupernovaSetup.cs
echo Exit code: %errorlevel%
pause
