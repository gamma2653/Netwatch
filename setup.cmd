@echo off
rem Double-click to set Netwatch up. Passes any arguments on to setup.ps1 (see its help).
rem Windows PowerShell 5.1 is on every Windows computer; setup installs PowerShell 7 itself.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
set code=%errorlevel%
if not "%code%"=="0" pause
exit /b %code%
