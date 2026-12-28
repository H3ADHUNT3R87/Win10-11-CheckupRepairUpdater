@echo off
setlocal
title Windows 11 Checkup and Repair - Konsole

set "SELF_BAT=%~f0"
set "SCRIPT_DIR=%~dp0"
set "PS_FILE=%SCRIPT_DIR%Win11CheckupRepair.ps1"

if not exist "%PS_FILE%" (
    echo [FEHLER] Win11CheckupRepair.ps1 wurde nicht gefunden!
    pause
    exit /b 1
)

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Fordere Administratorrechte an...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$q=[char]34; Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c ' + $q + $env:SELF_BAT + $q) -Verb RunAs"
    exit /b 0
)

cls
echo ============================================================
echo   Windows 11 Checkup and Repair Suite (Konsolenmodus)
echo ============================================================
echo.
echo   [1] Nur pruefen (Diagnose - sicher, keine Aenderungen)
echo   [2] Pruefen, reparieren und alle Updates installieren
echo   [3] Reparatur + Windows Update-Cache zuruecksetzen
echo   [0] Beenden
echo.
choice /C 1230 /N /M "Bitte Modus waehlen (1/2/3/0): "

if errorlevel 4 exit /b 0
if errorlevel 3 goto RUN_RESET
if errorlevel 2 goto RUN_REPAIR
if errorlevel 1 goto RUN_CHECK

:RUN_CHECK
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_FILE%" -Cli -Mode Check -OpenReport
goto END

:RUN_REPAIR
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_FILE%" -Cli -Mode Repair -OpenReport
goto END

:RUN_RESET
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_FILE%" -Cli -Mode Repair -ResetUpdateCache -OpenReport
goto END

:END
echo.
echo Durchlauf beendet.
pause
exit /b 0
