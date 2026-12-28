#requires -Version 5.1
<#
.SYNOPSIS
    Erstellt eine Desktop-Verknüpfung für die Windows 11 Checkup & Repair Suite.
#>
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$TargetBat = Join-Path $ScriptDir "Start_CheckupRepair.bat"

if (-not (Test-Path -LiteralPath $TargetBat)) {
    Write-Host "FEHLER: Start_CheckupRepair.bat nicht gefunden." -ForegroundColor Red
    pause
    exit 1
}

$Desktop = [Environment]::GetFolderPath("Desktop")
$ShortcutPath = Join-Path $Desktop "Win11 Checkup & Repair.lnk"

$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($ShortcutPath)
$Shortcut.TargetPath = $TargetBat
$Shortcut.WorkingDirectory = $ScriptDir
$Shortcut.Description = "Windows 11 Checkup & Repair Suite (prüfen, reparieren & aktualisieren)"
$Shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,238"
$Shortcut.Save()

Write-Host "Desktop-Verknüpfung erstellt: $ShortcutPath" -ForegroundColor Green
