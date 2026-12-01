@echo off
rem Builds ..\..\Supernova.exe with the C# compiler that ships with Windows (.NET Framework 4).
rem Run build\Build.ps1 first if you changed anything in src\.
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
set SRC=..\dist\WinHelper.ps1
if exist ..\dist\Supernova.min.ps1 set SRC=..\dist\Supernova.min.ps1
"%CSC%" /nologo /target:winexe /optimize+ /r:System.Windows.Forms.dll /r:System.Drawing.dll /win32icon:Supernova.ico /resource:%SRC%,Supernova.ps1 /resource:..\dist\Supernova.dat,Supernova.dat /out:..\..\Supernova.exe SupernovaLauncher.cs SupernovaUpdate.cs UpdateKey.cs
echo Exit code: %errorlevel%
pause
