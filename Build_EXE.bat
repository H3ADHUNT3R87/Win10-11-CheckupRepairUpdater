@echo off
setlocal EnableExtensions
title Win11 Checkup and Repair - EXE erstellen

set "ROOT_DIR=%~dp0"
set "BUILD_DIR=%ROOT_DIR%exe_builder"
set "CS_FILE=%BUILD_DIR%\Launcher.cs"
set "UPD_CS_FILE=%BUILD_DIR%\Updater.cs"
set "UNINST_CS_FILE=%BUILD_DIR%\Uninstaller.cs"
set "SETUP_CS_FILE=%BUILD_DIR%\Setup.cs"
set "ICO_FILE=%BUILD_DIR%\app.ico"
set "MAN_FILE=%BUILD_DIR%\app.manifest"
set "OUT_EXE=%ROOT_DIR%Win11CheckupRepair.exe"
set "OUT_UPD_EXE=%ROOT_DIR%Updater.exe"
set "OUT_UNINST_EXE=%ROOT_DIR%Uninstall.exe"
set "OUT_SETUP_EXE=%ROOT_DIR%Win11CheckupRepair_Setup.exe"

echo ============================================================
echo   Windows 11 Checkup and Repair Suite v1.14.4 - EXE-Builder
echo ============================================================
echo.

if not exist "%CS_FILE%" (
    echo [FEHLER] exe_builder\Launcher.cs wurde nicht gefunden!
    echo Bitte ZIP vollstaendig entpacken und in diesen Ordner kopieren.
    pause
    exit /b 1
)

set "CSC_DIR=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319"
if not exist "%CSC_DIR%\csc.exe" set "CSC_DIR=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319"
set "CSC_EXE=%CSC_DIR%\csc.exe"
if not exist "%CSC_EXE%" (
    echo [FEHLER] .NET Framework Compiler csc.exe wurde nicht gefunden.
    pause
    exit /b 1
)

echo Verwende Compiler: "%CSC_EXE%"
echo Erstelle: "%OUT_EXE%"
echo.

"%CSC_EXE%" /nologo /target:winexe /optimize+ /codepage:65001 /out:"%OUT_EXE%" /win32icon:"%ICO_FILE%" /win32manifest:"%MAN_FILE%" /r:System.Windows.Forms.dll /r:System.dll "%CS_FILE%"
if errorlevel 1 (
    echo.
    echo [FEHLER] Kompilierung von Win11CheckupRepair.exe fehlgeschlagen!
    pause
    exit /b 1
)
echo [OK] Win11CheckupRepair.exe wurde erfolgreich erstellt!
echo.

if not exist "%UPD_CS_FILE%" goto NO_UPDATER_SRC

echo Erstelle: "%OUT_UPD_EXE%"
set "REF_ZIP1=%CSC_DIR%\System.IO.Compression.FileSystem.dll"
set "REF_ZIP2=%CSC_DIR%\System.IO.Compression.dll"
if not exist "%REF_ZIP1%" (
    echo [WARN] System.IO.Compression.FileSystem.dll nicht gefunden in "%CSC_DIR%".
    goto AFTER_UPDATER
)

"%CSC_EXE%" /nologo /target:winexe /optimize+ /codepage:65001 /out:"%OUT_UPD_EXE%" /win32icon:"%ICO_FILE%" /win32manifest:"%MAN_FILE%" /r:System.Windows.Forms.dll /r:System.dll /r:"%REF_ZIP1%" /r:"%REF_ZIP2%" "%UPD_CS_FILE%"
if not errorlevel 1 goto UPDATER_OK
echo [WARN] Updater.exe konnte nicht erstellt werden. Fehlercode: %errorlevel%
echo        Bitte Screenshot dieser Meldung schicken!
goto AFTER_UPDATER

:UPDATER_OK
echo [OK] Updater.exe wurde erfolgreich erstellt!
goto AFTER_UPDATER

:NO_UPDATER_SRC
echo [INFO] exe_builder\Updater.cs nicht gefunden - Updater.exe uebersprungen.
echo        Bitte den Ordner exe_builder aus dem ZIP mit kopieren!

:AFTER_UPDATER
echo.
if not exist "%UNINST_CS_FILE%" goto NO_UNINST_SRC

echo Erstelle: "%OUT_UNINST_EXE%"
"%CSC_EXE%" /nologo /target:winexe /optimize+ /codepage:65001 /out:"%OUT_UNINST_EXE%" /win32icon:"%ICO_FILE%" /win32manifest:"%MAN_FILE%" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.dll "%UNINST_CS_FILE%"
if not errorlevel 1 goto UNINST_OK
echo [WARN] Uninstall.exe konnte nicht erstellt werden. Fehlercode: %errorlevel%
goto AFTER_UNINST

:UNINST_OK
echo [OK] Uninstall.exe wurde erfolgreich erstellt!
goto AFTER_UNINST

:NO_UNINST_SRC
echo [INFO] exe_builder\Uninstaller.cs nicht gefunden - Uninstall.exe uebersprungen.

:AFTER_UNINST
echo.
if not exist "%SETUP_CS_FILE%" goto NO_SETUP_SRC

echo Erstelle: "%OUT_SETUP_EXE%"
set "REF_ZIP1=%CSC_DIR%\System.IO.Compression.FileSystem.dll"
set "REF_ZIP2=%CSC_DIR%\System.IO.Compression.dll"
if not exist "%REF_ZIP1%" (
    echo [WARN] System.IO.Compression.FileSystem.dll nicht gefunden - Setup uebersprungen.
    goto AFTER_SETUP
)

"%CSC_EXE%" /nologo /target:winexe /optimize+ /codepage:65001 /out:"%OUT_SETUP_EXE%" /win32icon:"%ICO_FILE%" /win32manifest:"%MAN_FILE%" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.dll /r:"%REF_ZIP1%" /r:"%REF_ZIP2%" "%SETUP_CS_FILE%"
if not errorlevel 1 goto SETUP_OK
echo [WARN] Win11CheckupRepair_Setup.exe konnte nicht erstellt werden. Fehlercode: %errorlevel%
goto AFTER_SETUP

:SETUP_OK
echo [OK] Win11CheckupRepair_Setup.exe wurde erfolgreich erstellt!
goto AFTER_SETUP

:NO_SETUP_SRC
echo [INFO] exe_builder\Setup.cs nicht gefunden - Setup-EXE uebersprungen.

:AFTER_SETUP
echo.
choice /C JN /N /M "Desktop-Verknuepfung jetzt erstellen? (J/N): "
if errorlevel 2 goto DONE

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ws=New-Object -ComObject WScript.Shell; $lnk=Join-Path ([Environment]::GetFolderPath('Desktop')) 'Win11 Checkup & Repair.lnk'; $s=$ws.CreateShortcut($lnk); $s.TargetPath=$env:OUT_EXE; $s.WorkingDirectory=$env:ROOT_DIR; $s.IconLocation=($env:OUT_EXE + ',0'); $s.Description='Windows 11 Checkup & Repair Suite'; $s.Save(); Write-Host ('[OK] Verknuepfung erstellt: ' + $lnk) -ForegroundColor Green"

:DONE
echo.
echo Hinweis: Win11CheckupRepair.exe, Updater.exe und Uninstall.exe muessen im Ordner bleiben.
echo          Win11CheckupRepair_Setup.exe kann einzeln weitergegeben / auf GitHub hochgeladen werden!
echo.
pause
exit /b 0
