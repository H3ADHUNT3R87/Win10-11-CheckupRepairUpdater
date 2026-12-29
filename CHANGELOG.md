# Changelog — Windows 11 Checkup & Repair Suite

## v1.14.4 (21.12.2026)
- **NEU — Modul „Defragmentierung & TRIM“:**
  - Prüft die automatische Windows-Optimierung (Task `ScheduledDefrag`) und den TRIM-Status (`fsutil behavior query DisableDeleteNotify`).
  - **HDD:** Fragmentierung wird rein lesend gemessen (`defrag /A`) und in *OK (<15 %)*, *Hinweis (ab 15 %)* und *stark fragmentiert (ab 30 %)* eingestuft. Im Reparaturmodus wird ab 15 % automatisch defragmentiert (`defrag /O`) — aber nur bei mindestens 15 % freiem Speicher.
  - **SSD/NVMe:** niemals Defrag (schädlich) — stattdessen im Reparaturmodus `defrag /L` (TRIM/ReTrim).
- **NEU — Modul „Registry-Reste“ (bewusst konservativ, mit `.reg`-Backup):**
  - Findet **tote Autostart-Einträge** (`Run`/`RunOnce` in HKCU & HKLM inkl. `WOW6432Node`), deren Programmdatei nicht mehr existiert.
  - Findet **tote Programmlisten-Einträge** (`Uninstall`), deren `InstallLocation` bzw. `UninstallString` ins Leere zeigt.
  - **Nur-Lese-Modus** in der Diagnose; gelöscht wird **ausschließlich** im Reparaturmodus mit Adminrechten, **nur** bei Pfaden unter `Program Files`, `ProgramData` oder `AppData` — **nie** in `C:\Windows`, **nie** bei Windows-Updates/Runtimes/Systemkomponenten — und **immer erst nach `.reg`-Export** nach `Reports\Registry_Backups\`.
  - Zusätzlicher lesbarer Bericht: `Reports\Registry_Reste_<Datum>.txt` mit allen Funden und durchgeführten Änderungen.
- **Behoben — Checkbox „Erweiterte Systembereinigung (WER/WinSxS)“ hatte keine Wirkung:** Sie wird jetzt tatsächlich ausgeführt (WER-Berichte löschen, `DISM /Online /Cleanup-Image /StartComponentCleanup` ohne `/ResetBase` im Reparaturmodus; in der Diagnose nur Bewertung).
- **GUI:** Zwei neue Modul-Häkchen (*Defragmentierung & TRIM*, *Registry-Reste prüfen*), in den Profilen *Schnellcheck* (Defrag) und *Voll-Wartung* (beide) enthalten; Voll-Wartung meldet jetzt „alle 13 Module“.

## v1.14.3 (23.12.2026)
- **NEU — Automatische GitHub-Update-Prüfung auch beim PC-Start (Autostart im Tray / `-StartMinimized`):**
  - 20 Sekunden nach dem stillen Login-Start *(damit WLAN/LAN bereit sind)* prüft die Suite im Hintergrund auf neue GitHub-Releases.
  - **Mit „Gefundene Updates ohne Rückfrage installieren“ AN:** lädt & installiert still via `Updater.exe -Auto` und startet danach direkt wieder minimiert im Tray.
  - **Mit „ohne Rückfrage installieren“ AUS:** zeigt nur eine dezente **Tray-Benachrichtigung** (*„Update vX.Y.Z verfügbar“*), ohne ein Popup-Fenster über Spielen/Programmen aufzureißen.
  - Offline/Fehler beim Booten werden still ignoriert.

## v1.14.2 (23.12.2026)
- **NEU — Direkt ladbare Windows-Setup-/Update-EXE (`Win11CheckupRepair_Setup.exe`):**
  - Cross-kompiliert mit **Go 1.24** (`go-setup\main.go` → natives 64-Bit-Windows-GUI-Programm ohne externe Abhängigkeiten) und **direkt als Download auf GitHub Releases** verfügbar — zusätzlich liegt `exe_builder\Setup.cs` für lokalen C#-Build per `Build_EXE.bat` bei.
  - **Automatische Ordner-Erkennung** (eigener Ordner, laufende Instanz, Aufgaben `Win11CheckupRepair_TrayStart` / `Win11CheckupRepair_Auto`, Desktop-Verknüpfung & Standard-Ordner); falls nichts gefunden wird, öffnet sich ein Ordner-Auswahldialog.
  - **Lädt die neueste Release-ZIP direkt von GitHub** (`H3ADHUNT3R87/Win10-11-CheckupRepairUpdater`, TLS 1.2/1.3; offline auch lokale ZIP daneben).
  - **Zustandserhaltender Neustart:** erkennt, ob das Programm gerade **als Fenster offen**, **minimiert im System-Tray** oder **geschlossen** ist → schließt es kurz sauber → spielt das Update inkl. Backup (`_update_backup\`) ein, **behält `config\` & `Reports\`** → kompiliert **`Win11CheckupRepair.exe`, `Updater.exe` & `Uninstall.exe` komplett frisch** → startet es exakt im vorherigen Zustand wieder!
  - Optional: Desktop-Verknüpfung & Tray-Autostart direkt bei Neuinstallation einrichtbar.

## v1.14.1 (23.12.2026)
- **Verbessert — Neustart nach Update immer minimiert im System-Tray:**
  - `Updater.exe` startet `Win11CheckupRepair.exe` nach erfolgreichem Update automatisch mit `-StartMinimized`, sodass die Suite direkt lautlos minimiert im Infobereich (Tray) weiterläuft.
  - Hinweistexte in `Updater.exe` entsprechend aktualisiert.

## v1.14.0 (23.12.2026)
- **NEU — GitHub Auto-Update (`H3ADHUNT3R87/Win10-11-CheckupRepairUpdater`):**
  - Neuer Bereich **`GITHUB AUTO-UPDATE`** im Tab **`Automatik & Ausnahmen`** mit:
    - Konfigurierbarem GitHub-Repo *(vorausgefüllt mit `H3ADHUNT3R87/Win10-11-CheckupRepairUpdater`, gespeichert in `config\update.json`)*.
    - **`Nach Update suchen`** & **`Update installieren`** Buttons (nutzt die offizielle GitHub-Releases-API über TLS 1.2).
    - **`Bei Start & vor dem Checkup automatisch prüfen`** *(standardmäßig an)* und optional **`Gefundene Updates ohne Rückfrage installieren`** *(standardmäßig aus)*.
  - **`Updater.exe -Auto`**-Modus: installiert heruntergeladene GitHub-Releases vollautomatisch (schließt laufende Instanz inkl. Tray → Backup → entpackt → löscht temp. ZIP → baut `Win11CheckupRepair.exe` & `Uninstall.exe` neu → startet automatisch neu!).
  - Behandelt „Noch kein Release auf GitHub“ (HTTP 404) freundlich ohne Fehler.
- **NEU — `.gitignore` für GitHub:** Schützt automatisch `config\` (Webhook, Verlauf, Zeitplan), `Reports\`, `_update_backup\`, lokale `.exe`s und `.zip`s davor, jemals versehentlich auf GitHub hochgeladen zu werden.

## v1.13.2 (23.12.2026)
- **HOTFIX — WinGet-Ausnahme „Sperren / Entsperren“ bei genau 1 Treffer behoben (z. B. `aida`, `remote`):**
  - Zeile `2385` in `Win11CheckupRepair.ps1`: `"$verb?"` → `"${verb}?"` (PowerShell interpretierte `?` sonst als Teil des Variablennamens `$verb?`, was unter `Set-StrictMode` einen Fehler auslöste).
  - Gesamten Code auf weitere `$var?`-Stellen geprüft (keine weiteren vorhanden).

## v1.13.1 (23.12.2026)
- **VERBESSERT — `Updater.exe` schließt laufendes Programm & startet danach automatisch neu:**
  - Bestätigung kommt jetzt **zuerst** (bei „Nein“ bleibt alles offen).
  - Beendet eine laufende Suite (inkl. **`powershell.exe`-Instanz im Infobereich/Tray**!) gezielt anhand von Skriptpfad & Ordner, ohne andere PowerShell-Fenster anzufassen.
  - Baut neben `Win11CheckupRepair.exe` ab sofort auch **`Uninstall.exe`** automatisch neu.
  - Startet **`Win11CheckupRepair.exe`** nach erfolgreichem Update **automatisch direkt wieder**!
  - *(Hinweis: Einmal **`Build_EXE.bat`** ausführen, damit auch `Updater.exe` selbst aktualisiert wird.)*

## v1.13.0 (23.12.2026)
- **NEU — Windows-Autostart minimiert im Infobereich (Tray):**
  - Checkbox **„Autostart minimiert im Tray“** im Tab `Livedaten` legt eine saubere **Aufgabenplanungs-Logon-Aufgabe** (`Win11CheckupRepair_TrayStart`, `Highest` RunLevel, 10 s Startverzögerung) an — funktioniert im Gegensatz zu `HKCU\...\Run` **zuverlässig trotz Admin-UAC**!
  - Neuer CLI-Schalter **`-StartMinimized`** (funktioniert direkt über `Win11CheckupRepair.exe -StartMinimized`): startet ohne aufblitzendes Fenster direkt im Tray, startet AIDA64 minimiert mit und aktiviert den Live-Wächter automatisch.
- **NEU — Abfrage beim Klick auf `X` (Beenden oder Tray):**
  - Neues Dropdown **„Beim Schließen (X)“** im Tab `Livedaten` (**`Fragen`** / **`In den Tray`** / **`Beenden`**, Standard **`Fragen`**).
  - Bei **`Fragen`** erscheint ein dunkler 3-Button-Dialog (**„In den Tray minimieren“** / **„Programm beenden“** / **„Abbrechen“**) inkl. Häkchen **„Entscheidung merken“**.
  - Rechtsklick im Tray → **`Beenden`** schließt immer direkt ohne Rückfrage.
- **`Uninstall.exe`** entfernt jetzt automatisch auch die Autostart-Aufgabe `Win11CheckupRepair_TrayStart`.

## v1.12.4 (23.12.2026)
- **FIX — AIDA64 `NIC*` Netzwerk-Sensoren korrekt erkannt (keine falschen `%` und gelben Warnungen mehr!):**
  - `download` / `upload` enthielten das Wort `load` und wurden dadurch bisher fälschlich als `Auslastung (%)` eingestuft (wodurch Werte > 95 gelb aufleuchteten).
  - `Resolve-AidaSensorMeta` prüft `Netzwerk` jetzt **zuerst** (mit Wortgrenzen `\bload\b`) und unterscheidet sauber zwischen **`Download/Upload Rate` (`KB/s`)** und **`Total Download/Upload` (`MB`)**.

## v1.12.3 (23.12.2026)
- **HOTFIX — Crash beim Öffnen des Tabs `Livedaten` behoben!**
  - **Ursache:** `ToggleButton.CheckedEvent` + `TwoWay`-Binding feuerte während des WPF-Layouts für *jeden* angehakten Sensor (bei AIDA64 schnell 50–150× hintereinander!) und rief synchron `Refresh-LiveDataUI` auf → Re-Entrancy-/Layout-Absturz!
  - **Fix:**
    - `CheckBox.IsChecked` auf `Mode=OneWay` umgestellt und auf **`ButtonBase.ClickEvent`** gewechselt (feuert ausschließlich bei echtem Klick, niemals beim Laden/Layout!).
    - Re-Entrancy-Schutz (`$script:liveInRefresh`) + zwischengespeicherter Snapshot (`$script:liveLastSnap`) für verzögerungsfreies Umschalten von Häkchen / `Alle` / `Keine`.
    - Alle `MainTabs.Add_SelectionChanged`-Handler prüfen jetzt `OriginalSource -eq $ui.MainTabs` und starten die Erstabfrage per `Dispatcher.BeginInvoke` (nach Abschluss des Tab-Wechsels).
    - Globaler WPF-Crashhandler schreibt Fehlerdetails ab sofort automatisch nach **`Reports\last_crash.txt`**.

## v1.12.2 (23.12.2026)
- **NEU — Eigenes Schild-Icon in Taskleiste & Titelleiste (statt PowerShell-`>_`-Icon!):**
  - Setzt vor dem Erstellen des Fensters eine eigene Windows-`AppUserModelID` (`Win11CheckupRepair.Suite.v1`), damit Windows 11 das laufende Fenster nicht mehr unter PowerShell gruppiert.
  - Lädt `exe_builder\app.ico` sowohl als WPF-`$window.Icon` (`BitmapFrame`) als auch nativ per Win32 `WM_SETICON` (`ICON_SMALL` + `ICON_BIG` in `SourceInitialized`).
- **UI-Polish — Alle 7 Reiter sauber in einer einzigen Zeile:**
  - Kompaktere `TabItem`-Abstände (`FontSize="11.5"`, `Padding="9,7"`), sodass `Live-Protokoll` bis `Automatik & Ausnahmen` nicht mehr auf 2 Zeilen umbrechen!

## v1.12.1 (23.12.2026)
- **NEU — `AIDA64 Extreme` automatisch minimiert mitstarten:**
  - Neue Option **„AIDA64 minimiert mitstarten“** im Tab `Livedaten` (standardmäßig **an**, gespeichert in `config\livedaten_prefs.json`).
  - Sucht eine vorhandene `aida64.exe` (Standardpfade + Uninstall-Registry) und startet sie nur, wenn `aida64` noch **nicht** läuft.
  - Da **AIDA64 Extreme** laut Hersteller keine Kommandozeilen-Schalter auswertet, startet die Suite mit `-WindowStyle Minimized` und sendet beim Erscheinen des Fensters per `PostMessage` `WM_SYSCOMMAND / SC_MINIMIZE` — ist in AIDA64 *Minimieren → Infobereich* aktiviert, wandert es direkt in den System-Tray!

## v1.12.0 (23.12.2026)
- **NEU — `Uninstall.exe` (`exe_builder\Uninstaller.cs`) über `Build_EXE.bat`:**
  - Moderner Dark-Mode-Deinstaller mit **Sicherheitsprüfung** (verweigert System-/Laufwerks-Stammordner) und **Prüfung auf laufende `Win11CheckupRepair.exe`**.
  - **Wählbare Optionen:** Geplante Aufgabe (`Win11CheckupRepair_Auto`), Desktop-Verknüpfungen (`Win11 Checkup*.lnk`), Programmdateien (`exe_builder\`, `.exe`, `.ps1`, `.bat`, `.md`, Update-ZIPs) — **`config\`** und **`Reports\` / `_update_backup\`** bleiben standardmäßig geschützt und werden nur auf ausdrücklichen Wunsch gelöscht!
  - **Selbstlöschung** von `Uninstall.exe` nach Abschluss (und `rmdir` **ohne** `/s`, sodass der Hauptordner nur verschwindet, wenn er komplett leer ist).
  - WinGet-Pins und bereits erstellte System-Wiederherstellungspunkte bleiben unverändert.

## v1.11.1 (23.12.2026)
- **NEU — Vollbild- & Rahmenlos-Erkennung für Live-Popups:**
  - Neue Option **„Keine Popups bei Vollbild / Rahmenlos“** im Tab `Livedaten` (standardmäßig **an**, gespeichert in `config\livedaten_prefs.json`).
  - Erkennt **echtes Vollbild** (`SHQueryUserNotificationState`: Direct3D / Presentation / Busy) **und rahmenlosen Fenstermodus** (aktives Vordergrundfenster deckt die komplette Monitorfläche inkl. Taskleiste ab, mit 2 px Toleranz; Desktop/Explorer & eigenes Fenster ausgeschlossen).
  - **Kein verlorener Alarm:** Event-Log-Warnungen (`WHEA-Logger`, `disk`, `Kernel-Power 41`) werden während Vollbild automatisch gepuffert und **erst nach dem Verlassen** des Vollbilds angezeigt; Temperatur-Alarme verbrauchen im Vollbild keinen Cooldown.

## v1.11.0 (23.12.2026)
- **NEU — Tab `Livedaten` (echte Sensorliste mit Häkchen + Live-Karten):**
  - **Links:** durchsuchbare Liste **aller echt verfügbaren Werte** dieses PCs per Häkchen einzeln an-/ausschaltbar (gespeichert in `config\livedaten_prefs.json`, inkl. `Alle` / `Keine` / `Aktualisieren`).
  - **Rechts:** Live-Karten mit aktuellem Wert, Einheit, Quelle, farbcodierter Warnstufe (`OK` / `WARN` / `CRIT`) sowie **Min/Max** der laufenden Sitzung.
  - **Echte Quellen:** **AIDA64 Extreme** (*Registry* `HKCU:\Software\FinalWire\AIDA64\SensorValues` **und** *WMI* `root\wmi:AIDA64_SensorValues`, getestet gegen AIDA64 `8.35.8400`-Exportformat!), **LibreHardwareMonitor / OpenHardwareMonitor**, **NVIDIA-SMI** und **Windows-Livewerte** (CPU-Last, RAM, freier Laufwerksplatz, Akku, Laufzeit).
- **NEU — Optionaler Hintergrund-Wächter (System-Tray + kritische Popup-Meldungen):**
  - **Opt-in** über die Leiste unten im Tab `Livedaten` (mit konfigurierbaren Schwellen für CPU/GPU/Hotspot °C, **5-Minuten-Cooldown** gegen Popup-Spam und **Test-Popup**-Knopf).
  - Meldet beim Weiterlaufen im Tray sowohl **kritische Übertemperaturen** als auch **brandneue Windows-Event-Fehler** (`WHEA-Logger`, `disk`, `Kernel-Power 41`).

## v1.10.0 (23.12.2026)
- **NEU — Tab `Anleitungen` (echt geprüft, auf genau diesen PC zugeschnitten!):**
  - Liest Mainboard, BIOS-Version/-Datum, CPU, RAM-Slots/`PartNumber`/Takt, GPUs, Laptop-Akku, Secure Boot, AIDA64-Live-Export, Systemschutz, Spielmodus/Energieplan und LAN-/USB-Energiesparen **live** aus (nichts geraten!).
  - **Mainboard-spezifische BIOS-Pfade** nur für tatsächlich erkannte Hersteller (*ASUS*, *MSI*, *Gigabyte*, *ASRock* — bei unbekannten Boards/Laptops ehrlich gekennzeichnet statt geraten).
  - **Inkl. „Alle kopieren“-Knopf**, um die fertigen Anleitungen direkt per WhatsApp/Discord weiterzuschicken.
- **NEU — Echte `RAM-Fallback`-Erkennung über `config\history.json`:**
  - Speichert bei jedem Lauf zusätzlich `RamSpeedMTs`, `BiosVersion` und `GpuCount`.
  - Erkennt einen echten Takt-Abfall (z. B. `6000 -> 4800 MT/s`) automatisch und unterscheidet anhand der Messwerte zwischen **BIOS-Update**, **komplettem CMOS-/Batterie-Reset** (iGPU plötzlich wieder an) und **AM5/DDR5-Memory-Training-Fallback** — inkl. `Memory Context Restore` + `Power Down Enable`-Tipp!
- **NEU — `AIDA64 Extreme` Live-Sensor-Reader:**
  - Liest (sobald in AIDA64 *Datei → Einstellungen → Hardware-Überwachung → Externe Programme → Sensorenwerte in Registrierung schreiben* aktiv ist) **CPU-Package, Board, GPU-Core, GPU-Hotspot, GPU-VRAM und DDR5-DIMM-Temperaturen** live aus `HKCU:\Software\FinalWire\AIDA64\SensorValues` mit — ohne Zusatztools oder DLLs!

## v1.9.3 (23.12.2026)
- **Wichtiger Fix (Crash bei `WinGet-Ausnahmen` -> *Sperren* mit Programmname wie `remote`):**
  - **`Invoke-WinGetRaw`:** Async `ReadToEndAsync()` für stdout & stderr verhindert Deadlocks/Hänger und sicheres Timeout-Handling verhindert `ExitCode`-Exceptions.
  - **`ConvertFrom-WinGetTable`:** Entfernt ANSI-Steuerzeichen und Spinner-`\r`-Fragmente vor dem Parsen, nutzt `-q` statt `--query` und umgeht PowerShell-5.1-`StrictMode`-Fallen.
  - **`Show-WinGetPackagePicker`:** Sauberer Zustand über `.Tag` statt anfälliger Scope-Closures (`param($sender, $e)`), plus sichere `Owner`-Prüfung und `ResizeMode="CanResize"`.
  - **Fehler-Schutznetz:** Vollständige `try/catch`-Blöcke in allen Pin-Buttons sowie globales WPF-`Dispatcher.Add_UnhandledException`, damit das Programm nie wieder still abstürzt, sondern ggf. die genaue Fehlermeldung + Zeile anzeigt.

## v1.9.2 (23.12.2026)
- **Verbessert (`WinGet-Ausnahmen` — Smart-Suche per Programmname!):**
  - Unter *Automatik & Ausnahmen* muss man jetzt **keine kryptische Paket-ID mehr kennen**: einfach **`OBS`**, **`Epic`**, **`AIDA64`** oder **`Spotify`** eintippen und **„Sperren (Pin)“** (oder **„Entsperren“**) klicken!
  - **1 eindeutiger Treffer:** fragt kurz zur Bestätigung (Name + Paket-ID + Version) und setzt/entfernt den Pin sofort (`--exact`).
  - **Mehrere Treffer:** öffnet ein schlankes Dark-Mode-Auswahlfenster (Doppelklick oder *Auswählen*).
  - **Direkte Paket-ID** (z. B. `OBSProject.OBSStudio`) funktioniert weiterhin sofort ohne Umweg.

## v1.9.1 (23.12.2026)
- **Verbessert (`WinGet`-Zusammenfassung):** Meldet nach `winget upgrade --all` jetzt ehrlich, **wie viele Updates wirklich installiert** und wie viele von WinGet übersprungen wurden (inkl. Erkennung von *„wegen anderer Installationstechnologie blockiert“*), statt pauschal *„erfolgreich durchgeführt“* zu schreiben.
- **Neu (`Epic Games Launcher`-Hinweis):** Erkennt den bekannten WinGet-Versionskonflikt (`EpicGames.EpicGamesLauncher 0.139.x` → altes `1.3.x`-Paket) und empfiehlt direkt, `EpicGames.EpicGamesLauncher` in *Automatik & Ausnahmen* zu pinnen (kein versehentliches Downgrade!).

## v1.9.0 (23.12.2026)
- **NEU — Tab `Deinstallieren` (Sicherer Uninstaller & Reste-Detektiv für Laien):**
  - **Einfacher 3-Schritte-Workflow:** ① Programm auswählen (Win32, optional Store/AppX, Live-Suche) → ② offiziellen Deinstaller starten *(mit optionalem Wiederherstellungspunkt + MSI `/I`→`/X`-Korrektur)* oder direkt **„Nur nach Resten suchen“** für bereits entfernte Apps → ③ Reste prüfen & sicher bereinigen.
  - **Tiefen-Scan über alle relevanten Bereiche:** `Ordner` (`Program Files`, `Program Files (x86)`, `ProgramData`, `AppData\Local`, `AppData\Roaming`, `Local\Programs` + Installationsordner), `Registry` (`HKCU/HKLM\Software` + verwaiste `Uninstall`-Einträge), `Autostart` (`Run`/`RunOnce` + Startup-Ordner), `Verknüpfungen` (Desktop/Startmenü), `Geplante Aufgaben` (ohne `\Microsoft\*`), `Windows-Dienste` (ohne Systemdienste) und **nur lesend** `Treiberpakete (Info)` (`DriverStore`).
  - **Sicherheit geht vor:**
    - **Nur `Sicher`-Treffer vorab angehakt** (`Prüfen` und `Nur Info` bleiben bewusst **aus**!).
    - **Strenge Blockliste** gegen System-/Herstellerordner (`Windows`, `Microsoft`, `AMD`, `NVIDIA`, `Intel`, `Realtek` usw.) + Erkennung, ob andere installierte Programme noch denselben Hersteller nutzen.
    - **Ordner/Dateien gehen in den Papierkorb**, **Registry & Autostart erhalten vorher automatisch ein `.reg`-Backup** + vollständiges Protokoll unter `Reports\Uninstall_Backups\`.
    - **Warnhinweise** bei heiklen Paketen (Runtimes wie Visual C++, Anti-Cheat/Vanguard, Grafiktreiber, Office/Antivirus) und **keine automatische Löschung von DriverStore-Paketen**.
    - Nach dem Entfernen läuft automatisch ein **Kontroll-Scan**, ob wirklich alles weg ist.

## v1.8.5 (23.12.2026)
- **Verbessert (`Absturz-Pfad-Detektiv` mit Datum & Alter):** Zeigt jetzt im Log und im HTML-Kurzfazit hinter jeder abgestürzten App direkt den **letzten Zeitstempel und das Alter** an — z. B. `Discord.exe (2x, zuletzt: 20.12.2026 22:43, vor 3 Tg.)` (`heute` / `gestern` / `vor X Tg.`). So erkennt man sofort, ob ein Eintrag frisch ist oder nur noch aus dem 7-Tage-Rückblick stammt.

## v1.8.4 (23.12.2026)
- **Verbessert (HTML-Kurzfazit `Systemschutz / Schattenkopien`):** Statt des unklaren Standardtexts *„Siehe Tabelle unten (deaktivierter Computerschutz oder große Schattenkopien).“* unterscheidet der Bericht jetzt sauber und laienfreundlich:
  - **Deaktivierter Systemschutz:** landet unter *Empfohlene Checks* mit konkretem Klickpfad (`Win + R → sysdm.cpl → Computerschutz → Konfigurieren → aktivieren, ca. 5 %`).
  - **Große Schattenkopien (Systemschutz aktiv):** landet **grün** unter *Einordnung / Entwarnung* (*„Alles in Ordnung — dein PC ist geschützt“*) mit konkretem GB-Wert und optionalem Begrenzungstipp (`10–15 GB` bzw. `2–5 %`).
- **Verbessert (`Autostart`-Schwellenwert):** Warnt jetzt erst ab **mehr als `15` aktiven** Einträgen (vorher `> 10`), passend für moderne Windows-11-Gaming-PCs mit Launchern/Peripherie-Tools.

## v1.8.3 (23.12.2026)
- **Verbessert (`Neustart-Erkennung / PendingFileRenameOperations`):** Filtert neben `gamingservicesproxy_*.dll.*` jetzt auch harmlose verzögerte Aufräumreste von **`Microsoft\EdgeUpdate\<Version>`** sowie temporären **Inno-Setup-Deinstallern (`AppData\Local\Temp\iu-*.tmp`)** heraus — keine unnötige gelbe Neustart-Leiste mehr nach Browser-/Programm-Updates oder Downgrades (z. B. AIDA64).
- **Verbessert (HTML-Kurzfazit bei `DISM /CheckHealth`):** Im **Diagnosemodus** wird eine *reparierbare* `DISM /CheckHealth`-Markierung nun ruhig und klar als empfohlener Check eingeordnet (*„Einmal den Reparaturmodus starten — führt automatisch `DISM /RestoreHealth` aus“*), statt fälschlich nach „Tiefenreparatur erzwingen & CBS.log prüfen“ zu alarmieren.

## v1.8.2 (22.12.2026)
- **Wichtiger Fix (`DISM /CheckHealth` Deutsch):** Erkennt jetzt auch die echte deutsche Windows-11-Meldung **`„Der Komponentenspeicher kann repariert werden.“`** zuverlässig — statt sie als `OK` durchzuwinken, wird sie im Diagnosemodus korrekt gemeldet und im Repair-Smart-Modus automatisch mit **`DISM /RestoreHealth`** behoben.

## v1.8.1 (22.12.2026)
- **Neu — Erweiterte Systembereinigung (optional):**
  - **Diagnose-Modus (nur lesen):** Misst zusätzlich **`SoftwareDistribution\Download`**, alte **`WER`-Fehlerberichte** und erkennt ein evtl. altes **`C:\Windows.old`**.
  - **Repair-Modus (`ChkExtendedCleanup`, Standard: `aus`, CLI: `-ExtendedCleanup`, `schedule.json`):** Löscht sicher alte `WER`-Berichte, `SoftwareDistribution\Download` *(nur wenn kein Neustart aussteht!)* und führt **`DISM /Online /Cleanup-Image /StartComponentCleanup`** aus *(ohne `/ResetBase` — Updates bleiben sauber deinstallierbar)*.
- **Verbessert (`Dual-GPU`-Check):** Filtert Treiber-/Hintergrunddienste wie **`NVDisplay.Container.exe`** aus der `GpuPreference=1`-Warnung heraus, sodass nur echte Nutzerprogramme/Spiele gemeldet werden.

## v1.8.0 (22.12.2026)
- **Neu — Dual-GPU- / Laptop-Optimus-Check:** Erkennt automatisch Systeme mit **Onboard-GPU + dedizierter Grafikkarte** (z. B. Laptop mit Intel/AMD-iGPU + **RTX 4060**):
  - Warnt **rot**, falls die dedizierte GPU deaktiviert oder fehlerhaft ist (`Code != 0`, Fallback auf Onboard-Grafik).
  - Erkennt Apps, die in Windows (`UserGpuPreferences`) explizit auf **„Energiesparen“ (`GpuPreference=1`, Onboard-GPU)** festgenagelt sind, und verweist auf `Win + I → System → Bildschirm → Grafik → Hohe Leistung`.
  - Meldet bei Laptops im **Akkubetrieb**, dass die dedizierte GPU oft gedrosselt oder umgangen wird *(Desktop-PCs mit ungenutzter iGPU bleiben sauber ohne Warnung)*.

## v1.7.4 (22.12.2026)
- **Behoben (`LAN-Energiesparen` StrictMode-Bug):** Schützt Registry-Abfragen auf `NetCfgInstanceId` und `PnPCapabilities` jetzt sauber mit `PSObject.Properties` (pro Unterschlüssel gekapselt), damit kein fehlendes Feld auf anderen Miniport-/Adapter-Keys mehr die Schleife abbricht und fälschlich `deaktiviert (PnPCapabilities=0)` meldet. Falls ein Status nicht eindeutig lesbar ist, erscheint eine ehrliche Info-Meldung statt eines falschen `OK`.

## v1.7.3 (22.12.2026)
- **Verbessert (`WHEA-Logger` Alt vs. Neu):** Vergleicht die neueste WHEA-Meldung mit dem letzten Systemstart (`LastBootUpTime`). Liegen **alle** Einträge *vor* dem letzten Neustart (`0` neue seither), werden sie nur noch als gelber **Hinweis** *(„alle vor letztem Neustart, seither 0 neue“)* statt als roter **`Handlungsbedarf`** gewertet. Neue WHEA-Fehler *nach* dem Boot bleiben weiterhin **rot (`Dringend prüfen`)**.

## v1.7.2 (22.12.2026)
- **Behoben (Fehlalarm „Ausstehender Neustart“):** Filtert leere sowie die bekannten hängengebliebenen **Microsoft Gaming Services**-Einträge (`*1\??\...\gamingservicesproxy_*.dll.0`) aus `PendingFileRenameOperations` heraus — kein falscher Neustart-Hinweis mehr nach jedem Boot.

## v1.7.1 (22.12.2026)
- **Verbessert (`disk ID 154`):** Erkennt jetzt auch deutsche Windows-Meldungen mit Anführungszeichen (`Datenträger "0"`) und ordnet sie direkt dem passenden Festplattenmodell zu.
- **Neu (`WHEA-Logger` Klartext-Decoder):** Liest den `RawData`-Bereich (ASCII + UTF-16LE) automatisch aus und zeigt z. B. **`STORPORT / storahci / TOSHIBA MQ01ABD050V`** plus Uhrzeit der neuesten Meldung direkt im Log und in der HTML-Gesamtbewertung an.

## v1.7.0 (22.12.2026)
- **Neu — HDD/SSD-Temperatur-Warnschwellen:** Bewertet Laufwerkstemperaturen automatisch (`HDD`: Hinweis ab `46 °C`, Alarm ab `55 °C`; `SSD/NVMe`: Hinweis ab `66 °C`, Alarm ab `75 °C`) — inkl. Anzeige in der HTML-Gesamtbewertung.
- **Neu — CPU-Throttling & `WHEA-Logger`-Klartext-Check:** Schlüsselt **`Kernel-Processor-Power`**-Ereignisse nach Event-ID auf, prüft gezielt auf **`ID 37`** (reale Taktbegrenzung durch Hitze/Firmware/Energieplan, inkl. Warning-Level) und warnt bei **`WHEA-Logger`**-Hardwarefehlern der letzten 7 Tage.
- **Neu — Optionale Live-Temperaturen (CPU, AMD-GPU inkl. Hotspot, Mainboard):** Liest bei laufendem **`LibreHardwareMonitor`** oder **`OpenHardwareMonitor`** die Live-Sensoren sicher per lokalem WMI aus — inkl. AMD-RX-9000-gerechten Schwellen (`Core ≥ 80/90 °C`, `Hotspot ≥ 96/105 °C`) und **Hotspot-Delta-Warnung** ab `28 °C` Differenz. Ohne laufendes Monitor-Tool nur ein kurzer neutraler Hinweis, null Zwang / null Absturzrisiko.

## v1.6.1 (22.12.2026)
- **Verbessert (Textklarheit):** Log- und Berichtsmeldungen für **LAN-Energiesparen** und **USB-Energiesparen** lauten jetzt eindeutig `„dauerhaft deaktiviert — wird beim nächsten Neustart übernommen (bleibt aus)“`, damit es nicht nach einem vorübergehenden Zustand klingt.

## v1.6.0 (22.12.2026)
- **Neu — Absturz-Pfad-Detektiv (Ereignisprotokoll):** Liest zu den häufigsten `Application Error` (Event ID `1000`) direkt den **Dateipfad, Hersteller, Version, Signaturstatus** und prüft, ob das Programm im **Autostart** steht (inkl. Hinweis in der HTML-Gesamtbewertung).
- **Neu — Veränderungs-Leiste oben im HTML-Bericht („Seit letztem Lauf“):** Zeigt direkt unter der Gesamtbewertung den kompakten Trend zum letzten Lauf desselben PCs (`C:`-Freiplatz-Delta, `Fehler`, `Hinweise`, `WinGet-Updates`, `Disk-Fehler 7d`, `SMART-Zähler`) — inkl. Trendzeile im Discord-Webhook.
- **Neu — Systemwiederherstellung & Schattenkopien-Check:** Prüft auch im Diagnosemodus, ob der Computerschutz aktiv ist, wie viele Wiederherstellungspunkte vorhanden sind und wie viel Platz Schattenkopien (`vssadmin`) auf `C:` belegen (Warnung ab 15 GB).
- **Neu — BSOD-/Minidump- & Pagefile-Check:** Erkennt Bluescreen-Dumps der letzten 30 Tage (`C:\Windows\Minidump`) und prüft, ob die Auslagerungsdatei (`pagefile.sys`) sinnvoll aktiv ist.
- **Neu — Streamer-PC-Check (OBS-Pin-Warnung & USB-Energiesparen):**
  - Warnt, wenn **OBS Studio** installiert, aber **nicht** per `winget pin` (`OBSProject.OBSStudio`) geschützt ist.
  - Prüft USB-Hubs (`Root Hub` / `Generic USB Hub`) per Registry `PnPCapabilities` auf aktives Energiesparen — optional per neuer Checkbox **`USB-Energiesparen deaktivieren (Repair)`** (Standard: `aus`, CLI: `-DisableUsbPowerSave`, `schedule.json`) abschaltbar.

## v1.5.5 (22.12.2026)
- **Verbessert:** **`Synthetic Gamepad` (Code 28)** unter **Windows 10** (`Build < 22000`) wird jetzt als harmloser **Hinweis** statt als roter **Fehler** eingestuft (virtuelles Xbox-Gerät der Microsoft Gaming Services mit Win11-Treiber) — inkl. passender Entwarnung in der HTML-Gesamtbewertung.
- **Behoben:** Geräte-Fehler mit `Code XX` in der Meldungsspalte werden in der HTML-Gesamtbewertung jetzt immer zuverlässig unter **Empfohlene Checks** aufgeführt.

## v1.5.4 (22.12.2026)
- **Behoben:** **HTML-Gesamtbewertung** komplett inline direkt in `Export-CheckupReport` mit einfachem `foreach` + `if` + `StringBuilder` neu geschrieben (ohne separate Funktion, ohne `Where-Object`, ohne `List[string]`-Übergabe) — umgeht den PowerShell-5.1-Fehler *„Die Argumenttypen stimmen nicht überein“* (Zeile 1953)!
- **Verbessert:** Hinweis in der Gesamtbewertung bei mehrfachen `Remote-services.exe`-Abstürzen ergänzt.
- *(Enthält bereits den `PnPCapabilities`-Fix für Realtek-`LAN-Energiesparen` aus `v1.5.3`.)*

## v1.5.3 (22.12.2026)
- **Verbessert:** **`LAN-Energiesparen`** liest und setzt jetzt direkt das echte Windows-Geräte-Manager-Flag **`PnPCapabilities`** (`{4d36e972-e325-11ce-bfc1-08002be10318}`, Bit `0x10`/`0x18`) passend zur Adapter-GUID — plus zusätzlich `Set-NetAdapterPowerManagement` / `Disable-NetAdapterPowerManagement`. Entfernt den Haken *„Computer kann das Gerät ausschalten, um Energie zu sparen“* auch bei Realtek-Treibern zuverlässig (aktiv nach Neustart)!

## v1.5.2 (22.12.2026)
- **Behoben:** `New-ExecutiveSummaryHtml` vereinfacht (eigene Top-Level-Helper `HtmlEscText`, untypisierte Parameter, reine Arrays statt `List[string]` + verschachtelter Funktion) und in `try/catch` gekapselt — der HTML-Bericht wird ab sofort **immer** erstellt, selbst bei einem Fehler in der Zusammenfassung!
- **Verbessert:** Kritische Fehler im Ablauf zeigen ab sofort die **exakte Zeilennummer** (`Zeile X`).
- **Neu:** Optionale Checkbox **„LAN-Energiesparen deaktivieren (Repair)“** (Standard: aus; CLI `-DisableLanPowerSave`, auch in `config\schedule.json`).
- **Verbessert:** `disk ID 154` wird im Ereignisprotokoll direkt im Klartext erläutert *(„E/A-Fehler — oft SATA-Kabel/Port oder getrenntes Laufwerk“)*.

## v1.5.1 (22.12.2026)
- **Verbessert:** **`Build_EXE.bat`** übergibt jetzt explizite Vollpfade für `System.IO.Compression.FileSystem.dll` & `System.IO.Compression.dll`, nutzt flache `goto`-Struktur (keine verschachtelten `if/else`-Blöcke) und zeigt eindeutige Hinweise/Fehlercodes an, falls `exe_builder\Updater.cs` fehlt oder die Kompilierung scheitert.

## v1.5.0 (22.12.2026)
- **Neu:** **Ampel-Gesamtbewertung & Einordnung oben im HTML-Bericht** (`New-ExecutiveSummaryHtml`):
  - **Grün:** *„Passt alles — dein System ist in top Zustand!“*
  - **Gelb:** *„Fast alles gut — bitte kurz reinschauen“*
  - **Rot:** *„Handlungsbedarf — hier solltest du unbedingt nachschauen!“*
  - Sortiert Punkte klar in **Dringend prüfen**, **Empfohlene Checks** und **Einordnung / Entwarnung**.
  - Erkennt **bekannte legitime Alt-Treiber** (Intel-Chipsatz / `01.01.1970`-INF, `R9 390` `27.20.20913.2000`, `AMD HD Audio` `10.0.0.35`, `usbmmidd` / `spacedesk`) und gibt Entwarnung statt Fehlalarm!
  - Erklärt häufige **WinGet-Sonderfälle** (`FiveM` Hash-Mismatch, `Teams Classic` 404, `Epic Online Services` 1602, `OBS Studio` Exitcode 6) im Klartext.
  - Die Gesamtbewertung erscheint zusätzlich im **Live-Protokoll**, in der **`.log`-Datei** und in **Discord-Benachrichtigungen**.

## v1.4.2 (22.12.2026)
- **Neu:** **`Updater.exe`** (wird jetzt automatisch mit `Build_EXE.bat` erstellt!). Neue ZIP (`Win11-CheckupRepair_v*.zip`) einfach in den Hauptordner legen → `Updater.exe` starten → fertig!
  - Findet automatisch die **höchste Versionsnummer** im Ordner.
  - Sichert vorherige Dateien automatisch nach **`_update_backup\<Datum>\`**.
  - Lässt **`config\`** (Zeitplan, Discord-Webhook, Verlauf), **`Reports\`** und `Updater.exe` unangetastet.
  - Baut **`Win11CheckupRepair.exe`** danach direkt automatisch mit der neuen Versionsnummer neu!
  - Löscht die alte ZIP auf Wunsch direkt und bietet an, die App sofort zu starten.

## v1.4.1 (22.12.2026)
- **Verbessert:** Der **Autostart-Check** liest jetzt die Windows-`StartupApproved`-Schlüssel aus (`Run`, `Run32`, `StartupFolder`) und unterscheidet exakt zwischen **AKTIV** und **deaktiviert**.
- **Verbessert:** Eine Autostart-Warnung erscheint erst, wenn **mehr als 10 aktive** Einträge vorliegen (im Task-Manager deaktivierte Programme lösen keinen Fehlalarm mehr aus!).

## v1.4.0 (21.12.2026)
- **Neu:** **Klartext-Ereignisprotokoll** — ordnet `disk`/Storage-Fehler direkt dem echten `Datenträger X (Modell)` zu und listet abgestürzte `.exe`-Programme mit Häufigkeit.
- **Neu:** **Speicherplatz-Detektiv** — zeigt die größten Brocken auf `C:` (`hiberfil.sys`, `pagefile.sys`, `Downloads`, `SoftwareDistribution`, `Temp`, Papierkorb) inkl. Spartipps.
- **Neu:** **Leichen- & Reste-Finder** (rein lesend) — findet verwaiste Offline-AppX-Spiele, Programme auf fehlenden Laufwerksbuchstaben und ausgegraute `DiskDrive`-Leichen im Geräte-Manager.
- **Neu:** **Verlauf & Delta-Vergleich (`config\history.json`)** — vergleicht `C:`-Freispeicher, `disk`-Fehler (7 Tage) und optionale `smartctl`-Rohzähler (`05, A8, C5, C6, C7`) mit dem vorherigen Lauf.
- **Neu:** **Automatisches App-Backup (`winget export`)** nach `Reports\InstalledApps_Backup.json` (Notfall-Wiederherstellung per `winget import`).
- **Neu:** **Automatische Berichts-Bereinigung** (entfernt HTML/LOG/CSV älter als 90 Tage, behält aber mindestens die 30 neuesten Läufe).
- **Neu:** **1-Klick-Profile** in der Seitenleiste: *Schnell*, *Voll-Wartung* und *Gaming/Stream*.
- **Neu:** **Optionaler Discord-Webhook** im Tab *Automatik & Ausnahmen* inkl. *Test senden*-Button (benachrichtigt nur bei Fehlern oder Neustart-Hinweis).
- **Neu:** **Gaming-Settings-Check** (Energieplan, Spielmodus, HAGS, XMP/EXPO-Hinweis bei JEDEC-RAM-Takt).
- **Neu:** **Netzwerk-Latenz & Adapter-Check** (LAN-Link-Speed-Warnung bei 10/100 Mbit/s, Energiesparmodus, Ping/Paketverlust zu `1.1.1.1`).

## v1.3.2 (21.12.2026)
- **Neu:** **Smart-Modus für DISM & SFC** — auch im Reparaturmodus laufen zuerst `DISM /CheckHealth` (~1 Sek.) und `SFC /VERIFYONLY`. Die lange Tiefenreparatur (`DISM /RestoreHealth` / `SFC /SCANNOW`) startet **nur noch automatisch bei erkannten Fehlern** (spart bei gesunden PCs 3–6 Minuten pro Lauf!).
- **Neu:** Optionale Checkbox **„DISM & SFC Tiefenreparatur erzwingen“** (bzw. CLI `-ForceSystemRepair`).
- **Verbessert:** Das Eingabefeld für WinGet-Ausnahmen startet jetzt leer (mit Tooltip-Beispielen), damit nicht fälschlich der Eindruck entsteht, `OBS Studio` wäre bereits gepinnt.

## v1.3.1 (21.12.2026)
- **Behoben:** `Build_EXE.bat` schloss sich sofort wegen einer ungeschützten Klammer `(csc.exe)` in einem `if (...)`-Block.
- **Verbessert:** `/codepage:65001` beim `csc.exe`-Aufruf ergänzt (saubere UTF-8-Behandlung).

## v1.3.0 (21.12.2026)
- **Neu:** Tab **„Automatik & Ausnahmen“** mit einstellbarem Zeitplan (Täglich / 3 / 7 / 14 / 30 Tage, Uhrzeit, Modus, Modul-Auswahl über `config\schedule.json`, Hintergrundlauf, Nachholen bei verpasstem Termin, Fehler-Popup).
- **Neu:** **WinGet-Pin-Verwaltung** direkt in der GUI (`OBSProject.OBSStudio`, `Intel.IntelExtremeTuningUtility` usw. sperren/entsperren/auflisten).
- **Neu:** **1-Klick-EXE-Builder (`Build_EXE.bat`)** inkl. eigenem Schild-Icon (`app.ico`), UAC-Admin-Manifest (`app.manifest`) und optionaler Desktop-Verknüpfung.
- **Neu:** Versionsanzeige in Fenstertitel, Footer, EXE-Metadaten, README und ZIP-Dateiname.

## v1.2.1 (21.12.2026)
- **Verbessert:** Offline-AppX-Pakete (`PackageOffline`, `DataOffline`, `NotAvailable`) werden als Hinweis statt Fehler eingestuft und nicht blind neu registriert.
- **Verbessert:** Hinweis bei unrealistisch großen Windows-Update-Größenangaben (> 10 GB).
- **Verbessert:** Intel-INF-Platzhalterdatum (`01.01.1970`) wird klar gekennzeichnet.

## v1.2.0 (21.12.2026)
- **Neu:** Modul **„Hardware, GPU & Gaming-Check“** (GPU inkl. realem VRAM > 4 GB & NVIDIA `nvidia-smi`-Telemetrie, Mainboard/BIOS, Secure Boot, TPM 2.0, RAM-Takt, Visual C++/DirectX/.NET/GamingServices, Autostart-Check).
- **Neu:** Schnellzugriffe für `mdsched.exe`, `dxdiag.exe`, `msinfo32.exe`, Autostart (Task-Manager) und Microsoft Store Updates.
- **Verbessert:** Virtuelle Display-Treiber (`usbmmidd`, `spacedesk`, `Amyuni` usw.) lösen keine Alterswarnung mehr aus.

## v1.1.0 (21.12.2026)
- **Behoben:** DISM-CheckHealth-Fehlalarm bei deutschem Text *„keine Komponentenspeicherbeschädigung“*.
- **Behoben:** Doppelter Doppelpunkt (`Dateisystem F::`).
- **Verbessert:** SFC-/DISM-Fortschrittsdrosselung & Duplikatfilter im Live-Protokoll.
- **Neu:** Detaillierte Treiber-Logs + automatischer Export `Reports\Treiber_Dritthersteller_<Datum>.csv` + Button *Optionale Treiber-Updates*.

## v1.0.0 (21.12.2026)
- Erstveröffentlichung mit 10 Prüf-/Reparatur-/Update-Modulen, Dark-Mode-WPF-GUI, HTML-/TXT-Berichten, Hintergrund-Runspace und `.bat`-Startern.
