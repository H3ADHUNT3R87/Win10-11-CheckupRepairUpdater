@echo off
setlocal
title Windows 11 Checkup and Repair Starter

set "SCRIPT_DIR=%~dp0"
set "PS_FILE=%SCRIPT_DIR%Win11CheckupRepair.ps1"

if not exist "%PS_FILE%" (
    echo [FEHLER] Win11CheckupRepair.ps1 wurde nicht gefunden!
    echo Erwartet: "%PS_FILE%"
    pause
    exit /b 1
)

rem Check for Administrator privileges
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Fordere Administratorrechte an...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$q=[char]34; $p=$env:PS_FILE; Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ' + $q + $p + $q) -Verb RunAs"
    if %errorlevel% neq 0 (
        echo.
        echo Hinweis: Administratorrechte wurden abgelehnt oder fehlgeschlagen.
        echo Starte nun im eingeschraenkten Modus...
        start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%PS_FILE%"
    )
    exit /b 0
)

start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%PS_FILE%"
exit /b 0
