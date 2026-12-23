@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0lib\Launcher.ps1" %*
set "EXIT_CODE=%errorlevel%"
if "%~1"=="" if not "%EXIT_CODE%"=="0" pause
exit /b %EXIT_CODE%
