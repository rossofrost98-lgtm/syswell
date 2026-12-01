@echo off
rem Builds ..\..\Syswell.exe with the C# compiler that ships with Windows (.NET Framework 4).
rem Run build\Build.ps1 first if you changed anything in src\.
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
set SRC=..\dist\WinHelper.ps1
if exist ..\dist\Syswell.min.ps1 set SRC=..\dist\Syswell.min.ps1
"%CSC%" /nologo /target:winexe /optimize+ /r:System.Windows.Forms.dll /r:System.Drawing.dll /win32icon:Syswell.ico /resource:%SRC%,Syswell.ps1 /resource:..\dist\Syswell.dat,Syswell.dat /out:..\..\Syswell.exe SyswellLauncher.cs SyswellUpdate.cs UpdateKey.cs
echo Exit code: %errorlevel%
pause
