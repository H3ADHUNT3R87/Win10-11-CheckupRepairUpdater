# Windows 11 Checkup & Repair Suite (v1.14.4)

Ein vollständiges, **abhängigkeitsfreies Wartungs- und Reparaturprogramm für Windows 11** (native PowerShell + moderne Dark-Mode-WPF-Oberfläche). Es nutzt ausschließlich Windows-Bordmittel — keine Installation fremder Programme oder DLLs nötig.

---

## Download (immer die neueste Version)

### [Win11CheckupRepair_Setup.exe herunterladen & starten](https://github.com/H3ADHUNT3R87/Win10-11-CheckupRepairUpdater/releases/latest/download/Win11CheckupRepair_Setup.exe)

- **[ZIP direkt laden (`Win11-CheckupRepair_latest.zip`)](https://github.com/H3ADHUNT3R87/Win10-11-CheckupRepairUpdater/releases/latest/download/Win11-CheckupRepair_latest.zip)**
- **[Alle Releases & Änderungsnotizen](https://github.com/H3ADHUNT3R87/Win10-11-CheckupRepairUpdater/releases)**

> **Was macht `Win11CheckupRepair_Setup.exe`?**  
> Erkennt automatisch vorhandene Installationen *(sonst Ordner-Auswahl)*, lädt immer die neueste GitHub-Release, schließt ein laufendes Programm kurz sauber, spielt das Update inkl. Backup ein *(behält `config\` & `Reports\`)*, baut **`Win11CheckupRepair.exe`, `Updater.exe` & `Uninstall.exe`** lokal frisch und startet das Programm **exakt im vorherigen Zustand** *(offenes Fenster oder minimiert im Tray)* wieder!  
> *(Bei der Windows-SmartScreen-Meldung: „Weitere Informationen“ → „Trotzdem ausführen“.)*

> **Selbst-Update (ab `v1.14.0`):** Die Suite prüft beim Start & vor dem Checkup automatisch auf neue Releases unter `H3ADHUNT3R87/Win10-11-CheckupRepairUpdater` und aktualisiert sich über `Updater.exe -Auto` automatisch inkl. Backup & Neustart.  
> **Quelle des Setups:** `go-setup/main.go` *(cross-kompiliert mit Go für Windows 64-Bit)* und `exe_builder/Setup.cs` *(alternativ lokal per `Build_EXE.bat`)*.

---

## Enthaltene Dateien

| Datei | Zweck |
|---|---|
| `Start_CheckupRepair.bat` | **Empfohlener Start (Doppelklick):** Fordert automatisch Administratorrechte an und öffnet die grafische Oberfläche (ohne störendes Konsolenfenster). |
| `Build_EXE.bat` | **1-Klick EXE-Builder:** Erstellt lokal (mit Windows-eigenem `csc.exe`, ohne Download) die fertige **`Win11CheckupRepair.exe`** inkl. eigenem Schild-Icon, UAC-Admin-Manifest und optionaler Desktop-Verknüpfung. |
| `Start_CLI_Vollcheck.bat` | Konsolen-Starter mit Auswahlmenü (ideal für schnelle Läufe oder Wartungsroutinen). |
| `Win11CheckupRepair.ps1` | Die grafische Benutzeroberfläche (WPF Dark Mode) inkl. CLI-Parameter (`-Cli`). |
| `CheckupEngine.ps1` | Alle Prüf-, Reparatur-, Update- und Berichtsmodule (sauber getrennt & leicht prüfbar). |
| `Create_Desktop_Shortcut.ps1` | Optional: Legt eine Desktop-Verknüpfung an. |
| `Reports/` *(wird automatisch erstellt)* | Alle erzeugten HTML- und `.log`-Berichte. |

---

## Was wird geprüft, repariert & aktualisiert?

1. **Wiederherstellungspunkt erstellen**  
   Legt vor Reparaturen und Updates automatisch einen Windows-Wiederherstellungspunkt an (nur im Reparaturmodus).
2. **Dienste & Netzwerk**  
   Prüft 10 kritische Windows-Dienste (`EventLog`, `Winmgmt`, `Schedule`, `Dnscache`, `Dhcp`, `mpssvc`, `cryptsvc`, `bits`, `wuauserv`, `msiserver`), startet gestoppte Kerndienste, setzt fälschlich deaktivierte Update-Dienste zurück auf *Manuell*, leert im Reparaturmodus den DNS-Cache und testet die Namensauflösung.
3. **Datenträger & SMART-Status**  
   Liest den Gesundheitszustand physischer SSDs/HDDs (`Get-PhysicalDisk` inkl. Temperatur, Verschleiß, Lesefehlern sofern verfügbar), prüft freien Speicherplatz auf allen festen Laufwerken und führt einen sicheren Online-NTFS-Scan (`Repair-Volume -Scan` bzw. `-SpotFix`) durch.
4. **Defragmentierung & TRIM** *(neu in v1.14.4)*  
   - Prüft, ob die **automatische Laufwerksoptimierung** von Windows aktiv ist (Task `ScheduledDefrag`) und ob **TRIM** eingeschaltet ist (`fsutil behavior query DisableDeleteNotify`).
   - **HDD:** misst die Fragmentierung rein lesend (`defrag /A`) und stuft ein: *unter 15 % = OK*, *ab 15 % = Hinweis*, *ab 30 % = Wartung empfohlen*. Im Reparaturmodus wird ab 15 % **nur bei ausreichend freiem Speicher (≥ 15 %)** automatisch defragmentiert (`defrag /O`).
   - **SSD/NVMe:** wird **niemals** defragmentiert (schädlich) — stattdessen wird im Reparaturmodus die Optimierung per **TRIM** angestoßen (`defrag /L`).
5. **Systemdateien (DISM & SFC) — Smart-Modus**  
   - *Standard (Smart-Modus):* Prüft zuerst schnell mit `DISM /CheckHealth` (~1 Sek.) und `SFC /VERIFYONLY` (~30–40 Sek.). Die lange Reparatur (`DISM /RestoreHealth` / `SFC /SCANNOW`) läuft **nur dann automatisch**, wenn tatsächlich ein Fehler gefunden wurde!  
   - *Optional:* Checkbox **„DISM & SFC Tiefenreparatur erzwingen“** (bzw. CLI `-ForceSystemRepair`).  
   (Mit korrekter Dekodierung deutscher Ausgaben von `dism.exe` und `sfc.exe`.)
6. **Treiber & Geräte**  
   Prüft alle PnP-Geräte auf Geräte-Manager-Fehlercodes (inkl. verständlicher deutscher Erklärung für Code 1, 3, 10, 12, 14, 18, 19, 22, 24, 28, 31, 32, 37, 39, 43, 45, 48, 52), listet unsignierte sowie ältere echte Dritthersteller-Treiber (>5 Jahre, virtuelle Display-Treiber wie `usbmmidd` werden separat als Info protokolliert), exportiert eine vollständige `Treiber_Dritthersteller_<Datum>.csv` in `Reports/`, führt im Reparaturmodus `pnputil /scan-devices` aus und startet fehlerhafte Geräte neu (`pnputil /restart-device`).  
   *Hinweis:* Bewusst deaktivierte Geräte (Code 22) werden **nicht** eigenmächtig wieder eingeschaltet!
7. **Hardware, GPU & Gaming-Check** *(neu)*  
   - **Grafikkarte(n):** Modell, realer VRAM (auch > 4 GB via Registry), Treiberversion, Datum, Alter (Hinweis ab 6 Monaten mit Empfehlung für *NVIDIA App* / *AMD Adrenalin* / *Intel Driver & Support Assistant*), sowie Live-Temperatur & VRAM-Belegung bei NVIDIA-Karten (`nvidia-smi`).
   - **Mainboard, BIOS/UEFI, TPM 2.0 & Secure Boot:** Hersteller, Modell, BIOS-Version/-Alter, Secure-Boot- und TPM-Status sowie RAM-Konfiguration inkl. Takt (z. B. `2x Riegel, 32 GB DDR5 @ 6000 MT/s`).
   - **Gaming-Runtimes:** Prüft *Visual C++ 2015–2022 (x64 & x86)*, *DirectX*, *.NET Framework 4.8+* und *Gaming Services*.
   - **Autostart-Check:** Listet Registry- & Ordner-Autostart-Einträge auf und warnt bei > 15 Einträgen.
8. **Temp-Dateien & optionale Bereinigung**  
   Löscht sicher nur temporäre Dateien, die **älter als 24 Stunden** sind (gesperrte Dateien werden übersprungen). Optional per Checkbox: Windows-Update-Cache zurücksetzen (`SoftwareDistribution` & `catroot2` als Backup-Umbenennung `.old_<Datum>`) und **Erweiterte Systembereinigung** — jetzt wirklich aktiv *(v1.14.4)*: löscht Windows-Fehlerberichte (WER) und bereinigt den Komponentenspeicher (`DISM /Online /Cleanup-Image /StartComponentCleanup`, **ohne** `/ResetBase`, also weiterhin deinstallierbare Updates).
9. **Registry-Reste (Autostart & Programmliste)** *(neu in v1.14.4)*  
   Sucht **tote Registry-Einträge** — also Verweise auf Dateien, die es nicht mehr gibt:  
   - **Autostart:** `Run`/`RunOnce`-Einträge (HKCU & HKLM, inkl. `WOW6432Node`), deren Programmdatei fehlt.  
   - **Programmliste:** `Uninstall`-Einträge, deren `InstallLocation` (oder `UninstallString`) ins Leere zeigt.  
   **Sicherheitsregeln:** Im *Diagnose*-Modus wird **nur gelesen**. Gelöscht wird ausschließlich im *Reparaturmodus mit Adminrechten*, **nur** bei Pfaden unter `Program Files`, `ProgramData`, `AppData` — **niemals** in `C:\Windows`, **niemals** bei Windows-Updates/Runtimes, und **immer erst nach `.reg`-Export** nach `Reports\Registry_Backups\`. Jeder Fund landet zusätzlich in `Reports\Registry_Reste_<Datum>.txt`.
10. **Windows- & Treiber-Updates**  
   Nutzt den nativen Windows Update Agent (`Microsoft.Update.Session` COM-API) direkt — sowohl für **Windows-/Sicherheits-Updates** als auch für **Treiber-Updates**.
11. **Programme & Apps (WinGet & Store/AppX)**  
   Prüft und aktualisiert über `winget` alle installierten Programme (optional auch mit `--include-unknown`). Prüft zudem AppX-/Store-Pakete auf fehlerhaften Status und registriert defekte Pakete im Reparaturmodus neu.
12. **Sicherheit & Microsoft Defender**  
    Prüft Echtzeitschutz und Signaturalter (respektiert Drittanbieter-Virenscanner und greift dann nicht ein). Aktualisiert im Reparaturmodus Signaturen (`Update-MpSignature`) und führt eine Schnellprüfung (`QuickScan`) durch.
13. **Ereignisprotokoll (7 Tage)**  
    Fasst kritische Ereignisse und Fehler aus den Protokollen *System* und *Application* nach Quelle zusammen.

**Schnellzugriffe im Tab *System & Werkzeuge*:** Geräte-Manager, Windows Update, Optionale Treiber-Updates, Ereignisanzeige, Dienste, Windows-Sicherheit, Systemwiederherstellung, **RAM-Test (`mdsched.exe`)**, **DirectX-Diagnose (`dxdiag.exe`)**, **Systeminfo (`msinfo32.exe`)**, **Autostart (Task-Manager)** und **Microsoft Store Updates**.

---

## Schnellstart

1. Den gesamten Ordner `Win11-CheckupRepair` an einen beliebigen Ort entpacken (z. B. `C:\Tools\Win11-CheckupRepair`).
2. **`Start_CheckupRepair.bat`** per Doppelklick starten und die Windows-UAC-Abfrage mit **Ja** bestätigen.
3. Links den Modus wählen:
   - **Nur prüfen (Diagnose):** Nimmt keinerlei Änderungen vor — ideal für den ersten Check.
   - **Prüfen, reparieren & Updates installieren:** Erstellt zuerst einen Wiederherstellungspunkt, repariert erkannte Fehler und installiert alle verfügbaren Windows-, Treiber- und Programm-Updates.
4. Auf **Starten** klicken. Die Oberfläche bleibt dabei durchgehend bedienbar (Hintergrund-Runspace).
5. Am Ende öffnet sich automatisch ein übersichtlicher **HTML-Bericht** (gespeichert in `Reports/`).

---

## Automatik / Zeitplan & WinGet-Ausnahmen *(Tab „Automatik & Ausnahmen“)*

- **Einstellbarer Zeitplan** über die Windows-Aufgabenplanung (`Win11CheckupRepair_Auto` — kein dauerhaft laufender Hintergrunddienst!):
  - Intervall frei wählbar: *Täglich*, *Alle 3 Tage*, *Alle 7 Tage (wöchentlich)*, *Alle 14 Tage* oder *Alle 30 Tage (monatlich)* inkl. Uhrzeit (`HH:mm`).
  - Modus (*Nur prüfen* oder *Prüfen, reparieren & Updates*) und exakte Modul-Auswahl (wird aus den Häkchen links in `config/schedule.json` gespeichert).
  - Optionen für Hintergrundlauf (ohne Konsolenfenster), Nachholen bei verpasstem Termin (`StartWhenAvailable`) und Popup bei Fehlern / Neustart-Hinweis.
- **WinGet-Update-Ausnahmen (Pin-Liste):** Programme wie `OBSProject.OBSStudio` oder `Intel.IntelExtremeTuningUtility` direkt per Klick sperren (`pin add`), entsperren (`pin remove`) oder auflisten (`pin list`), damit sie bei automatischen Updates übersprungen werden.

---

## CLI-Verwendung (z. B. für Aufgabenplanung)

```powershell
# Nur prüfen + HTML-Bericht öffnen
.\Win11CheckupRepair.ps1 -Cli -Mode Check -OpenReport

# Vollständige Reparatur & Updates
.\Win11CheckupRepair.ps1 -Cli -Mode Repair -OpenReport

# Reparatur inkl. Update-Cache-Reset & WinGet --include-unknown
.\Win11CheckupRepair.ps1 -Cli -Mode Repair -ResetUpdateCache -IncludeUnknown
```

---

## Sicherheit & Datenschutz

- Es werden **keine Daten ins Internet gesendet** (außer den offiziellen Abfragen an Microsoft Update / WinGet).
- **Keine dauerhafte Änderung** der PowerShell-Ausführungsrichtlinie (`-ExecutionPolicy Bypass` gilt nur für den jeweiligen Startprozess).
- **Keine persönlichen Dateien**, Desktop-Dateien, Downloads oder Browser-Daten werden gelöscht.
- **Kein erzwungener Neustart:** Wenn Updates oder Reparaturen einen Neustart erfordern, erscheint oben ein gelbes Hinweisbanner und ein Hinweis im Bericht.
- *Tipp für SmartScreen/Defender:* Wenn Sie die Dateien aus dem Internet herunterladen (ZIP), klicken Sie vor dem Entpacken ggf. mit Rechtsklick auf die ZIP-Datei → **Eigenschaften** → **Zulassen** (Unblock).

---

## Optional: Als `.exe` verpacken

Falls Sie statt der `.bat` eine einzelne `.exe` bevorzugen, können Sie auf Windows 11 das offizielle PowerShell-Gallery-Modul `PS2EXE` nutzen:

```powershell
Install-Module ps2exe -Scope CurrentUser
Invoke-ps2exe -inputFile .\Win11CheckupRepair.ps1 -outputFile .\Win11CheckupRepair.exe -requireAdmin -noConsole
```

*(Die Datei `CheckupEngine.ps1` muss dabei im selben Ordner wie die `.exe` liegen.)*
