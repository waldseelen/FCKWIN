@echo off
setlocal EnableExtensions
title FCKWIN - Personal Anti-Microsoft & Self-Healing Engine

set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
set "PS51=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "ENGINE=%SCRIPT_DIR%\fckwin.ps1"

if not exist "%ENGINE%" (
    echo [ERROR] Engine not found: "%ENGINE%"
    pause
    exit /b 1
)

:: Check Administrator privileges; self-elevate preserving arguments
net session >nul 2>&1
if %errorlevel% neq 0 (
    "%PS51%" -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    exit /b %errorlevel%
)

:: Translate friendly --flags to PowerShell parameters
set "PS_ARGS="
:parse_args
if "%~1"=="" goto run_engine
if /I "%~1"=="--audit"            set "PS_ARGS=%PS_ARGS% -Audit"
if /I "%~1"=="--dryrun"           set "PS_ARGS=%PS_ARGS% -DryRun"
if /I "%~1"=="--apply"            set "PS_ARGS=%PS_ARGS% -Apply"
if /I "%~1"=="--now"              set "PS_ARGS=%PS_ARGS% -Apply -Silent"
if /I "%~1"=="--silent"           set "PS_ARGS=%PS_ARGS% -Silent"
if /I "%~1"=="--undo"             set "PS_ARGS=%PS_ARGS% -Undo"
if /I "%~1"=="--unlock-edge"      set "PS_ARGS=%PS_ARGS% -UnlockEdge"
if /I "%~1"=="--install-watchdog" set "PS_ARGS=%PS_ARGS% -InstallWatchdog"
if /I "%~1"=="--remove-watchdog"  set "PS_ARGS=%PS_ARGS% -RemoveWatchdog"
if /I "%~1"=="--maintenance"      set "PS_ARGS=%PS_ARGS% -Apply -Module Maintenance"
if /I "%~1"=="--module" (
    shift
    set "PS_ARGS=%PS_ARGS% -Module %~1"
)
shift
goto parse_args

:run_engine
"%PS51%" -NoProfile -ExecutionPolicy Bypass -File "%ENGINE%" %PS_ARGS%
set "EXIT_CODE=%errorlevel%"
if "%PS_ARGS%"=="" pause
exit /b %EXIT_CODE%
