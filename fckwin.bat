@echo off
setlocal EnableExtensions
set "PSModulePath="
title FCKWIN - Windows Debloat ^& Self-Healing
cd /d "%~dp0"

set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
set "PS51=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "ENGINE=%SCRIPT_DIR%\fckwin.ps1"

if not exist "%ENGINE%" (
    echo [ERROR] Engine not found: "%ENGINE%"
    pause
    exit /b 1
)

:: Self-elevate preserving arguments; omit -ArgumentList when no args are passed
net session >nul 2>&1
if %errorlevel% neq 0 (
    if "%~1"=="" (
        "%PS51%" -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    ) else (
        "%PS51%" -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    )
    exit /b %errorlevel%
)

:: Support both friendly (--audit) and native PowerShell (-Audit) flags
set "PS_ARGS="
:parse_args
if "%~1"=="" goto run_engine
if /I "%~1"=="--audit"            set "PS_ARGS=%PS_ARGS% -Audit"
if /I "%~1"=="-Audit"             set "PS_ARGS=%PS_ARGS% -Audit"
if /I "%~1"=="--dryrun"           set "PS_ARGS=%PS_ARGS% -DryRun"
if /I "%~1"=="-DryRun"            set "PS_ARGS=%PS_ARGS% -DryRun"
if /I "%~1"=="--apply"            set "PS_ARGS=%PS_ARGS% -Apply"
if /I "%~1"=="-Apply"             set "PS_ARGS=%PS_ARGS% -Apply"
if /I "%~1"=="--now"              set "PS_ARGS=%PS_ARGS% -Apply -Silent"
if /I "%~1"=="--silent"           set "PS_ARGS=%PS_ARGS% -Silent"
if /I "%~1"=="-Silent"            set "PS_ARGS=%PS_ARGS% -Silent"
if /I "%~1"=="--undo"             set "PS_ARGS=%PS_ARGS% -Undo"
if /I "%~1"=="-Undo"              set "PS_ARGS=%PS_ARGS% -Undo"
if /I "%~1"=="--unlock-edge"      set "PS_ARGS=%PS_ARGS% -UnlockEdge"
if /I "%~1"=="-UnlockEdge"        set "PS_ARGS=%PS_ARGS% -UnlockEdge"
if /I "%~1"=="--install-watchdog" set "PS_ARGS=%PS_ARGS% -InstallWatchdog"
if /I "%~1"=="-InstallWatchdog"   set "PS_ARGS=%PS_ARGS% -InstallWatchdog"
if /I "%~1"=="--remove-watchdog"  set "PS_ARGS=%PS_ARGS% -RemoveWatchdog"
if /I "%~1"=="-RemoveWatchdog"    set "PS_ARGS=%PS_ARGS% -RemoveWatchdog"
if /I "%~1"=="--install-webview2" set "PS_ARGS=%PS_ARGS% -InstallWebView2"
if /I "%~1"=="-InstallWebView2"   set "PS_ARGS=%PS_ARGS% -InstallWebView2"
if /I "%~1"=="--remove-webview2"  set "PS_ARGS=%PS_ARGS% -RemoveWebView2"
if /I "%~1"=="-RemoveWebView2"    set "PS_ARGS=%PS_ARGS% -RemoveWebView2"
if /I "%~1"=="--maintenance"      set "PS_ARGS=%PS_ARGS% -Apply -Module Maintenance"
if /I "%~1"=="--module" (
    set "PS_ARGS=%PS_ARGS% -Module %~2"
    shift
)
if /I "%~1"=="-Module" (
    set "PS_ARGS=%PS_ARGS% -Module %~2"
    shift
)
shift
goto parse_args

:run_engine
"%PS51%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0fckwin.ps1" %PS_ARGS%
set "EXIT_CODE=%errorlevel%"
if not defined PS_ARGS pause
exit /b %EXIT_CODE%
