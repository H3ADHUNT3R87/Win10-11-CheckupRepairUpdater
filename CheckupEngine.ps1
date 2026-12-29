#requires -Version 5.1
<#
.SYNOPSIS
    Core engine for Windows 11 Checkup & Repair Suite.
.DESCRIPTION
    Provides read-only diagnosis and automated repair/update modules for:
    - System Restore Point
    - System Files (DISM & SFC)
    - Disk & SMART Health (PhysicalDisk, Volume, CHKDSK / Repair-Volume)
    - Drivers & PnP Devices (Device Manager error codes, unsigned drivers, rescan, restart)
    - Programs & Apps (WinGet upgrades, broken AppX/Store check)
    - Windows & Driver Updates (native Microsoft.Update.Session COM API)
    - Core Services & Network (Service health, DNS, Gateway, FlushDNS)
    - Security & Microsoft Defender (Signature update, Quick Scan)
    - Event Log Analysis (Critical/Error events in last 7 days)
    - Temp & Update Cache Cleanup (Safe temp cleanup, optional SoftwareDistribution reset)
    - HTML & TXT Report Generation
.NOTES
    Compatible with Windows PowerShell 5.1 and PowerShell 7+.
    Designed for Windows 11. Requires Administrator privileges for repair/update tasks.
#>

Set-StrictMode -Version Latest

function Get-DeviceErrorDescription {
    param([int]$Code)
    $map = @{
        0  = "OK - Geraet funktioniert einwandfrei."
        1  = "Nicht richtig konfiguriert (Treiber fehlt oder beschaedigt)."
        3  = "Treiber beschaedigt oder zu wenig Arbeitsspeicher."
        10 = "Geraet kann nicht gestartet werden."
        12 = "Nicht genuegend freie Systemressourcen."
        14 = "Neustart erforderlich, damit das Geraet funktioniert."
        18 = "Treiber fuer dieses Geraet neu installieren."
        19 = "Registrierungsinformationen unvollstaendig oder beschaedigt."
        21 = "Geraet wird von Windows entfernt."
        22 = "Geraet ist deaktiviert (manuell oder per Richtlinie)."
        24 = "Geraet nicht vorhanden, funktioniert nicht oder Treiber fehlt."
        28 = "Treiber fuer dieses Geraet sind nicht installiert."
        29 = "Geraet ist deaktiviert (Firmware hat keine Ressourcen zugewiesen)."
        31 = "Geraet funktioniert nicht ordnungsgemaess (Treiber konnte nicht geladen werden)."
        32 = "Startdienst (Treiber) wurde deaktiviert."
        37 = "Geraetetreiber konnte nicht initialisiert werden."
        39 = "Geraetetreiber kann nicht geladen werden (beschaedigt oder fehlt)."
        41 = "Treiber geladen, Geraet aber nicht gefunden."
        43 = "Geraet wurde wegen gemeldeter Probleme angehalten."
        45 = "Geraet ist derzeit nicht am Computer angeschlossen."
        47 = "Geraet ist zum sicheren Entfernen vorbereitet."
        48 = "Software/Treiber wurde von Windows blockiert."
        52 = "Digitale Signatur des Treibers konnte nicht ueberprueft werden."
    }
    if ($map.ContainsKey($Code)) {
        return $map[$Code]
    }
    return "Unbekannter Geraete-Manager-Fehlercode ($Code)."
}

function Test-IsAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Test-PendingReboot {
    $reasons = New-Object System.Collections.Generic.List[string]
    try {
        if (Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending") {
            $reasons.Add("Component Based Servicing (Windows-Komponenten)")
        }
        if (Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired") {
            $reasons.Add("Windows Update")
        }
        $pfr = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager" -Name "PendingFileRenameOperations" -ErrorAction SilentlyContinue
        if ($null -ne $pfr -and $null -ne $pfr.PendingFileRenameOperations -and $pfr.PendingFileRenameOperations.Count -gt 0) {
            # Filter known stale/benign delayed cleanup entries (e.g. Microsoft Gaming Services, EdgeUpdate old version folders, Inno Setup temp uninstallers)
            $realPfr = @($pfr.PendingFileRenameOperations | Where-Object {
                $entry = ([string]$_).Trim()
                $entry -ne "" -and
                $entry -notmatch "gamingservicesproxy[^\\]*\.dll\.\d+$" -and
                $entry -notmatch "\\AppData\\Local\\Temp\\iu-[A-Za-z0-9]+\.tmp(\\|$)" -and
                $entry -notmatch "\\Microsoft\\EdgeUpdate\\[\d\.]+(\\|$)"
            })
            if ($realPfr.Count -gt 0) {
                $reasons.Add("Ausstehende Dateiumbenennungen (Setup/Treiber)")
            }
        }
        $netKey = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName" -ErrorAction SilentlyContinue
        $pendKey = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName" -ErrorAction SilentlyContinue
        if ($netKey -and $pendKey -and $netKey.ComputerName -ne $pendKey.ComputerName) {
            $reasons.Add("Computername wurde geaendert")
        }
    } catch {
        # ignore registry access issues
    }
    return @{
        Pending = ($reasons.Count -gt 0)
        Reasons = ($reasons -join ", ")
    }
}

function Get-SystemOverviewInfo {
    $info = [ordered]@{
        ComputerName   = $env:COMPUTERNAME
        UserName       = "$env:USERDOMAIN\$env:USERNAME"
        IsAdmin        = (Test-IsAdmin)
        OSCaption      = "Windows"
        OSVersion      = ""
        OSBuild        = ""
        DisplayVersion = ""
        Architecture   = $env:PROCESSOR_ARCHITECTURE
        CPU            = "Unbekannt"
        RAMTotalGB     = 0
        RAMFreeGB      = 0
        SystemDrive    = $env:SystemDrive
        FreeSpaceGB    = 0
        TotalSpaceGB   = 0
        LastBoot       = "Unbekannt"
        UptimeText     = "Unbekannt"
        PendingReboot  = $false
        RebootReasons  = ""
        Win11Detected  = $false
        Timestamp      = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
    }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $info.OSCaption = $os.Caption
        $info.OSVersion = $os.Version
        $info.OSBuild = $os.BuildNumber
        $buildInt = 0
        if ([int]::TryParse($os.BuildNumber, [ref]$buildInt) -and $buildInt -ge 22000) {
            $info.Win11Detected = $true
        }
        $info.RAMTotalGB = [Math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $info.RAMFreeGB = [Math]::Round($os.FreePhysicalMemory / 1MB, 1)
        $info.LastBoot = $os.LastBootUpTime.ToString("dd.MM.yyyy HH:mm")
        $up = (Get-Date) - $os.LastBootUpTime
        $info.UptimeText = "{0}T {1}Std {2}Min" -f $up.Days, $up.Hours, $up.Minutes
    } catch {}

    try {
        $cv = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop
        if ($cv.PSObject.Properties["DisplayVersion"]) {
            $info.DisplayVersion = $cv.DisplayVersion
        }
        if ($cv.PSObject.Properties["UBR"]) {
            $info.OSBuild = "$($info.OSBuild).$($cv.UBR)"
        }
    } catch {}

    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        if ($cpu) { $info.CPU = $cpu.Name.Trim() }
    } catch {}

    try {
        $driveLetter = $env:SystemDrive.TrimEnd(':')
        $vol = Get-Volume -DriveLetter $driveLetter -ErrorAction Stop
        $info.FreeSpaceGB = [Math]::Round($vol.SizeRemaining / 1GB, 1)
        $info.TotalSpaceGB = [Math]::Round($vol.Size / 1GB, 1)
    } catch {
        try {
            $ld = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop
            $info.FreeSpaceGB = [Math]::Round($ld.FreeSpace / 1GB, 1)
            $info.TotalSpaceGB = [Math]::Round($ld.Size / 1GB, 1)
        } catch {}
    }

    $rb = Test-PendingReboot
    $info.PendingReboot = $rb.Pending
    $info.RebootReasons = $rb.Reasons

    return [PSCustomObject]$info
}

function Find-WinGetPath {
    $cmd = Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        return $cmd.Source
    }
    $localApp = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    if (Test-Path -LiteralPath $localApp) {
        return $localApp
    }
    $progApps = Join-Path $env:ProgramFiles "WindowsApps"
    if (Test-Path -LiteralPath $progApps) {
        $found = Get-ChildItem -Path $progApps -Filter "winget.exe" -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

function Invoke-NativeTool {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Arguments,
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [switch]$UnicodeOutput,
        [switch]$Utf8Output,
        [int]$TimeoutSeconds = 900,
        [switch]$StreamLines
    )

    $outputLines = New-Object System.Collections.Generic.List[string]
    $exitCode = -1

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    if ($UnicodeOutput) {
        $psi.StandardOutputEncoding = [System.Text.Encoding]::Unicode
        $psi.StandardErrorEncoding = [System.Text.Encoding]::Unicode
    } elseif ($Utf8Output) {
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    } else {
        try {
            $psi.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
            $psi.StandardErrorEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        } catch {
            $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
            $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        }
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    try {
        [void]$proc.Start()
        $Context.CurrentProcess = $proc

        $stdOutTask = $proc.StandardOutput.ReadLineAsync()
        $stdErrTask = $proc.StandardError.ReadLineAsync()
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        $outDone = $false
        $errDone = $false
        $lastProgressLog = (Get-Date).AddSeconds(-30)
        $lastProgressText = ""

        while (-not ($outDone -and $errDone) -or -not $proc.HasExited) {
            if ($Context.CancelRequested) {
                try {
                    if (-not $proc.HasExited) { $proc.Kill() }
                } catch {}
                Write-EngineLog -Context $Context -Level "WARN" -Message "Ausfuehrung abgebrochen: $FilePath $Arguments"
                $Context.CurrentProcess = $null
                return @{
                    ExitCode  = -999
                    Output    = ($outputLines -join "`r`n")
                    Lines     = $outputLines
                    Cancelled = $true
                }
            }

            if ((Get-Date) -gt $deadline) {
                try {
                    if (-not $proc.HasExited) { $proc.Kill() }
                } catch {}
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Zeitueberschreitung (${TimeoutSeconds}s): $FilePath"
                $Context.CurrentProcess = $null
                return @{
                    ExitCode  = -998
                    Output    = ($outputLines -join "`r`n")
                    Lines     = $outputLines
                    TimedOut  = $true
                }
            }

            $hadData = $false

            if (-not $outDone -and $stdOutTask.IsCompleted) {
                $line = $stdOutTask.Result
                if ($null -eq $line) {
                    $outDone = $true
                } else {
                    $clean = ($line -replace "`0", "").Trim()
                    if ($clean.Length -gt 0) {
                        $outputLines.Add($clean)
                        if ($StreamLines) {
                            # Throttle & deduplicate noisy progress bar lines (DISM / SFC German & English)
                            $isPctLine = ($clean -match '^\[[\s=]*[\d\.,]+%[\s=]*\]$') -or
                                         ($clean -match '^\[=+\s*[\d\.,]+%\s*.*\]$') -or
                                         ($clean -match '^(Überprüfung|Ueberpruefung|Verification)\s+\d+\s*%') -or
                                         ($clean -match '^\d+\s*%')
                            if (-not $isPctLine) {
                                Write-EngineLog -Context $Context -Level "DEBUG" -Message "  | $clean"
                            } elseif ($clean -ne $lastProgressText) {
                                $isFinalPct = ($clean -match '100([\.,]0+)?\s*%')
                                if ($isFinalPct -or ((Get-Date) - $lastProgressLog).TotalSeconds -ge 6) {
                                    Write-EngineLog -Context $Context -Level "DEBUG" -Message "  | $clean"
                                    $lastProgressLog = Get-Date
                                    $lastProgressText = $clean
                                }
                            }
                        }
                    }
                    $stdOutTask = $proc.StandardOutput.ReadLineAsync()
                    $hadData = $true
                }
            }

            if (-not $errDone -and $stdErrTask.IsCompleted) {
                $eline = $stdErrTask.Result
                if ($null -eq $eline) {
                    $errDone = $true
                } else {
                    $eclean = ($eline -replace "`0", "").Trim()
                    if ($eclean.Length -gt 0) {
                        $outputLines.Add($eclean)
                        if ($StreamLines) {
                            Write-EngineLog -Context $Context -Level "DEBUG" -Message "  | [ERR] $eclean"
                        }
                    }
                    $stdErrTask = $proc.StandardError.ReadLineAsync()
                    $hadData = $true
                }
            }

            if (-not $hadData) {
                Start-Sleep -Milliseconds 60
            }
        }

        $proc.WaitForExit(2000) | Out-Null
        $exitCode = $proc.ExitCode
    } catch {
        $outputLines.Add("Ausfuehrungsfehler: $($_.Exception.Message)")
        $exitCode = -1
    } finally {
        $Context.CurrentProcess = $null
        if ($null -ne $proc) {
            try { $proc.Dispose() } catch {}
        }
    }

    return @{
        ExitCode  = $exitCode
        Output    = ($outputLines -join "`r`n")
        Lines     = $outputLines
        Cancelled = $false
        TimedOut  = $false
    }
}

function Write-EngineLog {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [ValidateSet("INFO", "OK", "WARN", "ERROR", "FIX", "DEBUG", "STEP")]
        [string]$Level = "INFO",
        [Parameter(Mandatory = $true)][string]$Message
    )
    $ts = Get-Date -Format "HH:mm:ss"
    $entry = "[$ts] [$Level] $Message"
    $Context.LogLines.Enqueue($entry) | Out-Null
    $Context.FullLog.Add($entry)
    if ($Context.ConsoleOutput) {
        $color = "Gray"
        switch ($Level) {
            "OK"    { $color = "Green" }
            "WARN"  { $color = "Yellow" }
            "ERROR" { $color = "Red" }
            "FIX"   { $color = "Cyan" }
            "STEP"  { $color = "White" }
            "INFO"  { $color = "Gray" }
            "DEBUG" { $color = "DarkGray" }
        }
        Write-Host $entry -ForegroundColor $color
    }
}

function Add-EngineFinding {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [Parameter(Mandatory = $true)][string]$Module,
        [ValidateSet("OK", "Hinweis", "Fehler", "Repariert")]
        [string]$Status,
        [Parameter(Mandatory = $true)][string]$Area,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Action = "-"
    )
    $obj = [PSCustomObject]@{
        Zeit      = (Get-Date -Format "HH:mm:ss")
        Modul     = $Module
        Status    = $Status
        Bereich   = $Area
        Meldung   = $Message
        Massnahme = $Action
    }
    $Context.FindingsQueue.Enqueue($obj) | Out-Null
    $Context.Findings.Add($obj)

    switch ($Status) {
        "OK"        { $Context.Stats.OK++ }
        "Hinweis"   { $Context.Stats.Warnings++ }
        "Fehler"    { $Context.Stats.Errors++ }
        "Repariert" { $Context.Stats.Fixed++ }
    }
}

function Set-EngineProgress {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [int]$Percent,
        [string]$StepText
    )
    $Context.ProgressPercent = [Math]::Max(0, [Math]::Min(100, $Percent))
    $Context.CurrentStep = $StepText
}

# ==============================================================================
# MODULES
# ==============================================================================

function Invoke-ModuleRestorePoint {
    param([hashtable]$Context)
    $mod = "Wiederherstellungspunkt"

    # Systemwiederherstellung & Schattenkopien-Check (v1.6.0)
    Write-EngineLog -Context $Context -Level "STEP" -Message "Prüfe Systemwiederherstellung & Schattenkopien ($env:SystemDrive)..."
    try {
        $srEnabled = $null
        $srKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        if (Test-Path -LiteralPath $srKey) {
            $srProps = Get-ItemProperty -LiteralPath $srKey -ErrorAction SilentlyContinue
            if ($srProps -and $srProps.PSObject.Properties["RPSessionInterval"]) {
                $srEnabled = ([int]$srProps.RPSessionInterval -gt 0)
            }
            if ($srProps -and $srProps.PSObject.Properties["DisableSR"] -and [int]$srProps.DisableSR -eq 1) {
                $srEnabled = $false
            }
        }

        if ($Context.IsAdmin) {
            $rpInfoTxt = ""
            try {
                $rps = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue)
                if ($rps.Count -gt 0) {
                    $newestRp = $rps | Sort-Object SequenceNumber -Descending | Select-Object -First 1
                    $rpDate = try { ([System.Management.ManagementDateTimeConverter]::ToDateTime($newestRp.CreationTime)).ToString("dd.MM.yyyy") } catch { "-" }
                    $rpInfoTxt = "$($rps.Count) Punkt(e), neuester: $rpDate"
                } else {
                    $rpInfoTxt = "0 Punkte vorhanden"
                }
            } catch {
                $rpInfoTxt = "Anzahl nicht abrufbar"
            }

            $vssTxt = ""
            $vssUsedGb = 0.0
            try {
                $vssRes = Invoke-NativeTool -FilePath "vssadmin.exe" -Arguments "list shadowstorage /for=$env:SystemDrive" -Context $Context -TimeoutSeconds 20
                if ($vssRes.Output) {
                    $usedMatch = [regex]::Match($vssRes.Output, "(?:Used|Verwendet|Benutzt)[^:]*:\s*([\d,\.]+)\s*(Bytes|KB|MB|GB|TB)", "IgnoreCase")
                    $maxMatch  = [regex]::Match($vssRes.Output, "(?:Maximum|Maximal)[^:]*:\s*([\d,\.]+)\s*(Bytes|KB|MB|GB|TB)", "IgnoreCase")
                    if ($usedMatch.Success) {
                        $uNum = [double]($usedMatch.Groups[1].Value -replace ",", ".")
                        $uUnit = $usedMatch.Groups[2].Value.ToUpperInvariant()
                        $vssTxt = "Belegt: $($usedMatch.Groups[1].Value) $uUnit"
                        if ($uUnit -eq "GB") { $vssUsedGb = $uNum }
                        elseif ($uUnit -eq "TB") { $vssUsedGb = $uNum * 1024 }
                        elseif ($uUnit -eq "MB") { $vssUsedGb = [Math]::Round($uNum / 1024, 2) }
                        if ($maxMatch.Success) {
                            $vssTxt += " / Max: $($maxMatch.Groups[1].Value) $($maxMatch.Groups[2].Value.ToUpperInvariant())"
                        }
                    } else {
                        $vssTxt = "Keine Schattenkopien belegt"
                    }
                }
            } catch { }

            if ($srEnabled -eq $false) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Systemwiederherstellung ist auf $env:SystemDrive deaktiviert ($rpInfoTxt). $vssTxt"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Systemschutz & VSS" -Message "Systemwiederherstellung AUS ($rpInfoTxt) | $vssTxt" -Action "In Systemeigenschaften -> Computerschutz aktivieren"
            } elseif ($vssUsedGb -ge 15) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Schattenkopien belegen $vssUsedGb GB auf $env:SystemDrive ($rpInfoTxt | $vssTxt)."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Systemschutz & VSS" -Message "Schattenkopien groß: $vssTxt ($rpInfoTxt)" -Action "Max. Speicher unter Computerschutz begrenzen"
            } else {
                $stateTxt = if ($srEnabled -eq $true) { "Aktiv" } else { "Unbekannt" }
                $detailVss = if ($vssTxt) { " | $vssTxt" } else { "" }
                Write-EngineLog -Context $Context -Level "OK" -Message "Systemschutz ($env:SystemDrive): $stateTxt ($rpInfoTxt$detailVss)"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Systemschutz & VSS" -Message "$stateTxt — $rpInfoTxt$detailVss" -Action "Keine nötig"
            }
        } else {
            $stateTxt = if ($srEnabled -eq $true) { "Aktiv" } elseif ($srEnabled -eq $false) { "Deaktiviert" } else { "Unbekannt" }
            Write-EngineLog -Context $Context -Level "INFO" -Message "Systemschutz ($env:SystemDrive): $stateTxt (Schattenkopie-Details nur mit Adminrechten)."
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Systemschutz-Prüfung eingeschränkt: $($_.Exception.Message)"
    }

    if ($Context.Mode -ne "Repair") {
        Write-EngineLog -Context $Context -Level "INFO" -Message "Diagnosemodus aktiv - Wiederherstellungspunkt wird uebersprungen."
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Systemschutz" -Message "Im Nur-Pruefen-Modus wird kein Wiederherstellungspunkt erstellt." -Action "Uebersprungen"
        return
    }
    if (-not $Context.IsAdmin) {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Administratorrechte erforderlich fuer Wiederherstellungspunkt."
        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Berechtigung" -Message "Keine Administratorrechte vorhanden." -Action "Als Admin starten"
        return
    }

    Write-EngineLog -Context $Context -Level "STEP" -Message "Erstelle Systemwiederherstellungspunkt..."
    try {
        # Ensure System Restore is enabled on system drive
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        $desc = "Win11 Checkup & Repair $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
        # Bypass 24-hour frequency throttle safely only for warning handling
        Checkpoint-Computer -Description $desc -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop -WarningVariable rpWarn
        if ($rpWarn) {
            $warnText = ($rpWarn -join " ").Trim()
            Write-EngineLog -Context $Context -Level "WARN" -Message "Hinweis beim Wiederherstellungspunkt: $warnText"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Systemschutz" -Message "Windows hat innerhalb der letzten 24 Std. bereits einen Punkt erstellt: $warnText" -Action "Vorhandener Punkt genutzt"
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message "Wiederherstellungspunkt erstellt: $desc"
            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Systemschutz" -Message "Wiederherstellungspunkt erfolgreich angelegt." -Action $desc
        }
    } catch {
        $msg = $_.Exception.Message
        Write-EngineLog -Context $Context -Level "WARN" -Message "Wiederherstellungspunkt konnte nicht erstellt werden: $msg"
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Systemschutz" -Message "Konnte nicht erstellt werden: $msg" -Action "Systemschutz pruefen"
    }
}

function Invoke-ModuleSystemFiles {
    param([hashtable]$Context)
    $mod = "Systemdateien (DISM/SFC)"
    if (-not $Context.IsAdmin) {
        Write-EngineLog -Context $Context -Level "ERROR" -Message "DISM und SFC benoetigen Administratorrechte."
        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Berechtigung" -Message "Administratorrechte fehlen fuer DISM/SFC." -Action "Als Admin starten"
        return
    }

    $forceFull = $false
    if ($Context.ContainsKey("ForceSystemRepair")) { $forceFull = [bool]$Context.ForceSystemRepair }

    # Helper checks
    $runDismRepair = $false
    $runSfcRepair = $false

    if ($Context.Mode -eq "Check" -or -not $forceFull) {
        Write-EngineLog -Context $Context -Level "STEP" -Message "Prüfe Windows-Komponentenspeicher mit DISM /CheckHealth..."
        $dism = Invoke-NativeTool -FilePath "dism.exe" -Arguments "/Online /Cleanup-Image /CheckHealth" -Context $Context -TimeoutSeconds 180 -StreamLines
        if ($dism.Cancelled) { return }

        if ($dism.ExitCode -eq 0) {
            if ($dism.Output -match "keine\s+(Komponentenspeicher)?beschädigung|keine\s+(Komponentenspeicher)?beschaedigung|no component store corruption detected") {
                if ($Context.Mode -eq "Repair") {
                    Write-EngineLog -Context $Context -Level "OK" -Message "DISM CheckHealth (Smart-Modus): Komponentenspeicher ist sauber — /RestoreHealth wird übersprungen."
                } else {
                    Write-EngineLog -Context $Context -Level "OK" -Message "DISM CheckHealth: Keine Beschädigungen im Komponentenspeicher."
                }
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "DISM" -Message "Keine Beschädigungen im Windows-Image erkannt." -Action $(if ($Context.Mode -eq "Repair") { "Smart-Modus: /RestoreHealth übersprungen" } else { "Keine nötig" })
            } elseif ($dism.Output -match "kann repariert werden|repariert werden|reparierbar|repairable|beschädigung|beschaedigung|corruption") {
                if ($Context.Mode -eq "Repair") {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "DISM CheckHealth: Beschädigung erkannt — starte jetzt DISM /RestoreHealth!"
                    $runDismRepair = $true
                } else {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "DISM CheckHealth: Mögliche Beschädigung erkannt!"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "DISM" -Message "Komponentenspeicher meldet reparierbare Beschädigung." -Action "Reparaturmodus starten"
                }
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "DISM CheckHealth abgeschlossen (Code 0)."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "DISM" -Message "DISM CheckHealth erfolgreich (keine Fehler gemeldet)." -Action "Keine nötig"
            }
        } else {
            if ($Context.Mode -eq "Repair") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "DISM CheckHealth Fehlercode $($dism.ExitCode) — starte zur Sicherheit DISM /RestoreHealth."
                $runDismRepair = $true
            } else {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "DISM CheckHealth Fehlercode: $($dism.ExitCode)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "DISM" -Message "DISM CheckHealth meldete Exitcode $($dism.ExitCode)." -Action "Reparaturmodus prüfen"
            }
        }
    } else {
        Write-EngineLog -Context $Context -Level "INFO" -Message "Tiefenreparatur erzwungen: Starte DISM /RestoreHealth direkt."
        $runDismRepair = $true
    }

    if ($Context.CancelRequested) { return }

    if ($runDismRepair) {
        Write-EngineLog -Context $Context -Level "STEP" -Message "Repariere Windows-Image mit DISM /RestoreHealth (kann mehrere Minuten dauern)..."
        Write-EngineLog -Context $Context -Level "INFO" -Message "Hinweis: Eine kurze Pause bei ca. 62-63 % ist bei DISM völlig normal."
        $dism = Invoke-NativeTool -FilePath "dism.exe" -Arguments "/Online /Cleanup-Image /RestoreHealth" -Context $Context -TimeoutSeconds 1500 -StreamLines
        if ($dism.Cancelled) { return }

        if ($dism.ExitCode -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "DISM /RestoreHealth erfolgreich abgeschlossen."
            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "DISM" -Message "Komponentenspeicher geprüft und bei Bedarf repariert." -Action "DISM /RestoreHealth OK"
        } else {
            Write-EngineLog -Context $Context -Level "ERROR" -Message "DISM /RestoreHealth Fehlercode: $($dism.ExitCode)"
            Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "DISM" -Message "DISM /RestoreHealth fehlgeschlagen (Code $($dism.ExitCode))." -Action "CBS/DISM.log prüfen"
        }
    }

    if ($Context.CancelRequested) { return }

    if ($Context.Mode -eq "Check" -or -not $forceFull) {
        Write-EngineLog -Context $Context -Level "STEP" -Message "Prüfe geschützte Systemdateien mit SFC /VERIFYONLY..."
        $sfc = Invoke-NativeTool -FilePath "sfc.exe" -Arguments "/VERIFYONLY" -Context $Context -UnicodeOutput -TimeoutSeconds 900 -StreamLines
        if ($sfc.Cancelled) { return }

        if ($sfc.Output -match "keine Integritaetsverletzungen|no integrity violations|keine Integritätsverletzungen") {
            if ($Context.Mode -eq "Repair") {
                Write-EngineLog -Context $Context -Level "OK" -Message "SFC /VERIFYONLY (Smart-Modus): Alle Systemdateien sind integer — /SCANNOW wird übersprungen."
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "SFC /VERIFYONLY: Alle Systemdateien sind integer."
            }
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "SFC" -Message "Keine Integritätsverletzungen gefunden." -Action $(if ($Context.Mode -eq "Repair") { "Smart-Modus: /SCANNOW übersprungen" } else { "Keine nötig" })
        } elseif ($sfc.Output -match "Integritaetsverletzungen|Integritätsverletzungen|integrity violations") {
            if ($Context.Mode -eq "Repair") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "SFC /VERIFYONLY: Integritätsverletzungen erkannt — starte jetzt SFC /SCANNOW!"
                $runSfcRepair = $true
            } else {
                Write-EngineLog -Context $Context -Level "WARN" -Message "SFC /VERIFYONLY: Integritätsverletzungen gefunden!"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "SFC" -Message "Beschädigte Systemdateien erkannt." -Action "Reparaturmodus ausführen"
            }
        } else {
            if ($Context.Mode -eq "Repair") {
                Write-EngineLog -Context $Context -Level "INFO" -Message "SFC /VERIFYONLY Ergebnis unklar (Code $($sfc.ExitCode)) — starte zur Sicherheit SFC /SCANNOW."
                $runSfcRepair = $true
            } else {
                Write-EngineLog -Context $Context -Level "INFO" -Message "SFC /VERIFYONLY beendet (Exitcode $($sfc.ExitCode))."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "SFC" -Message "SFC-Prüfung beendet (Code $($sfc.ExitCode)). Siehe Protokoll." -Action "Log prüfen"
            }
        }
    } else {
        $runSfcRepair = $true
    }

    if ($Context.CancelRequested) { return }

    if ($runSfcRepair) {
        Write-EngineLog -Context $Context -Level "STEP" -Message "Prüfe und repariere Systemdateien mit SFC /SCANNOW..."
        $sfc = Invoke-NativeTool -FilePath "sfc.exe" -Arguments "/SCANNOW" -Context $Context -UnicodeOutput -TimeoutSeconds 1200 -StreamLines
        if ($sfc.Cancelled) { return }

        if ($sfc.Output -match "erfolgreich repariert|successfully repaired") {
            Write-EngineLog -Context $Context -Level "FIX" -Message "SFC hat beschädigte Dateien gefunden und erfolgreich repariert!"
            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "SFC" -Message "Beschädigte Systemdateien wurden repariert." -Action "Neustart empfohlen"
        } elseif ($sfc.Output -match "keine Integritaetsverletzungen|no integrity violations|keine Integritätsverletzungen") {
            Write-EngineLog -Context $Context -Level "OK" -Message "SFC /SCANNOW: Keine Integritätsverletzungen gefunden."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "SFC" -Message "Alle Systemdateien sind in Ordnung." -Action "Keine nötig"
        } elseif ($sfc.Output -match "einige davon konnten nicht repariert|unable to fix some") {
            Write-EngineLog -Context $Context -Level "ERROR" -Message "SFC konnte nicht alle beschädigten Dateien reparieren!"
            Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "SFC" -Message "Nicht alle Systemdateien konnten repariert werden." -Action "CBS.log prüfen & Neustart"
        } elseif ($sfc.ExitCode -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "SFC /SCANNOW abgeschlossen (Code 0)."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "SFC" -Message "SFC-Lauf beendet (Code 0)." -Action "Siehe Protokoll"
        } else {
            Write-EngineLog -Context $Context -Level "WARN" -Message "SFC /SCANNOW beendet (Code $($sfc.ExitCode))."
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "SFC" -Message "SFC beendet mit Code $($sfc.ExitCode)." -Action "CBS.log prüfen"
        }
    }
}

function Invoke-ModuleDiskHealth {
    param([hashtable]$Context)
    $mod = "Datentraeger & Speicher"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe physische Datentraeger (SMART/HealthStatus)..."

    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
        foreach ($d in $disks) {
            $sizeGB = [Math]::Round($d.Size / 1GB, 0)
            $label = "$($d.FriendlyName) ($($d.MediaType), ${sizeGB} GB)"
            $extra = ""
            $diskTempC = 0
            try {
                $rel = Get-StorageReliabilityCounter -PhysicalDisk $d -ErrorAction SilentlyContinue
                if ($rel) {
                    $parts = @()
                    if ($rel.PSObject.Properties["Temperature"] -and $null -ne $rel.Temperature -and $rel.Temperature -gt 0) {
                        $diskTempC = [int]$rel.Temperature
                        $parts += "Temp: ${diskTempC}°C"
                    }
                    if ($rel.PSObject.Properties["Wear"] -and $null -ne $rel.Wear -and $rel.Wear -ge 0) { $parts += "Verschleiss: $($rel.Wear)%" }
                    if ($rel.PSObject.Properties["ReadErrorsUncorrected"] -and $null -ne $rel.ReadErrorsUncorrected -and $rel.ReadErrorsUncorrected -gt 0) { $parts += "Lesefehler: $($rel.ReadErrorsUncorrected)" }
                    if ($parts.Count -gt 0) { $extra = " [" + ($parts -join ", ") + "]" }
                }
            } catch {}

            if ($d.HealthStatus -eq "Healthy") {
                Write-EngineLog -Context $Context -Level "OK" -Message "Datentraeger OK: $label$extra"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "SMART/Disk" -Message "$label - Status: Healthy$extra" -Action "Keine noetig"
            } elseif ($d.HealthStatus -eq "Warning") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Datentraeger-Warnung: $label$extra"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "SMART/Disk" -Message "$label - Status: Warning$extra" -Action "Backup erstellen & beobachten"
            } else {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Datentraeger kritisch: $label - $($d.HealthStatus)$extra"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "SMART/Disk" -Message "$label - Status: $($d.HealthStatus)$extra" -Action "Sofort Datensicherung!"
            }

            # Laufwerk-Temperatur-Warnschwellen (v1.7.0)
            if ($diskTempC -gt 0) {
                $isSsd = ([string]$d.MediaType -match "SSD|NVMe")
                $warnT = if ($isSsd) { 66 } else { 46 }
                $errT  = if ($isSsd) { 75 } else { 55 }
                if ($diskTempC -ge $errT) {
                    Write-EngineLog -Context $Context -Level "ERROR" -Message "HITZE-ALARM: $($d.FriendlyName) läuft bei ${diskTempC}°C (Grenze: ${errT}°C)!"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Laufwerk-Temperatur" -Message "$($d.FriendlyName) ist sehr heiß (${diskTempC}°C)!" -Action "Gehäuse-Airflow / Staub / Kühlkörper prüfen"
                } elseif ($diskTempC -ge $warnT) {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Temperatur-Hinweis: $($d.FriendlyName) läuft bei ${diskTempC}°C (Hinweis ab ${warnT}°C)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Laufwerk-Temperatur" -Message "$($d.FriendlyName) ist warm (${diskTempC}°C)." -Action "Airflow / Staubfilter bei Gelegenheit prüfen"
                }
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Get-PhysicalDisk nicht verfuegbar: $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "SMART/Disk" -Message "SMART-Status konnte nicht gelesen werden." -Action "Manuell pruefen"
    }

    if ($Context.CancelRequested) { return }

    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe Volumes, freien Speicherplatz und Dateisystem..."
    try {
        $vols = @(Get-Volume -ErrorAction Stop | Where-Object { $null -ne $_.DriveLetter -and $_.DriveType -eq "Fixed" })
        foreach ($v in $vols) {
            if ($Context.CancelRequested) { return }
            $dl = "$($v.DriveLetter):"
            $totalGB = [Math]::Round($v.Size / 1GB, 1)
            $freeGB = [Math]::Round($v.SizeRemaining / 1GB, 1)
            $freePct = if ($v.Size -gt 0) { [Math]::Round(($v.SizeRemaining / $v.Size) * 100, 1) } else { 0 }

            if ($freePct -lt 10 -or ($dl -eq $env:SystemDrive -and $freeGB -lt 15)) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Wenig Speicher auf $dl - $freeGB GB frei ($freePct% von $totalGB GB)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Speicher $dl" -Message "Nur $freeGB GB ($freePct%) frei auf $dl." -Action "Speicher bereinigen"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "Speicher $dl OK: $freeGB GB frei ($freePct% von $totalGB GB)"
            }

            if ($v.HealthStatus -ne "Healthy") {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Volume $dl meldet Zustand: $($v.HealthStatus)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dateisystem $dl" -Message "Volume-Status: $($v.HealthStatus)" -Action "Pruefung/Reparatur"
            }

            # Online NTFS scan if admin
            if ($Context.IsAdmin -and $v.FileSystem -eq "NTFS") {
                Write-EngineLog -Context $Context -Level "INFO" -Message "Starte Online-Dateisystemprüfung für $dl (Repair-Volume -Scan)..."
                try {
                    $scanResult = Repair-Volume -DriveLetter $v.DriveLetter -Scan -ErrorAction Stop
                    if ($scanResult -eq "NoErrorsFound") {
                        Write-EngineLog -Context $Context -Level "OK" -Message "Dateisystem $dl Keine Fehler gefunden."
                        Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Dateisystem $dl" -Message "NTFS-Prüfung ohne Fehler." -Action "Keine nötig"
                    } elseif ($scanResult -eq "ErrorsFound") {
                        Write-EngineLog -Context $Context -Level "WARN" -Message "Dateisystem $dl Fehler gefunden ($scanResult)!"
                        if ($Context.Mode -eq "Repair") {
                            Write-EngineLog -Context $Context -Level "FIX" -Message "Starte Online-Reparatur (SpotFix) für $dl..."
                            $fixRes = Repair-Volume -DriveLetter $v.DriveLetter -SpotFix -ErrorAction Stop
                            if ($fixRes -eq "NoErrorsFound") {
                                Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Dateisystem $dl" -Message "Dateisystemfehler wurden online behoben." -Action "SpotFix OK"
                            } else {
                                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dateisystem $dl" -Message "Offline-Reparatur nötig ($fixRes)." -Action "chkdsk $dl /f beim Neustart planen"
                            }
                        } else {
                            Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dateisystem $dl" -Message "NTFS-Dateisystemfehler erkannt." -Action "Reparaturmodus starten"
                        }
                    } else {
                        Write-EngineLog -Context $Context -Level "INFO" -Message "Dateisystem $dl $scanResult"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Dateisystem $dl" -Message "Ergebnis: $scanResult" -Action "Siehe Protokoll"
                    }
                } catch {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Repair-Volume auf $dl fehlgeschlagen: $($_.Exception.Message)"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Dateisystem $dl" -Message "Online-Scan fehlgeschlagen: $($_.Exception.Message)" -Action "chkdsk $dl /scan manuell"
                }
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "ERROR" -Message "Volume-Abfrage fehlgeschlagen: $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Volumes" -Message $_.Exception.Message -Action "Pruefen"
    }
}

function Invoke-ModuleDiskOptimize {
    param([hashtable]$Context)
    $mod = "Defragmentierung & TRIM"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe Fragmentierung (HDD), TRIM (SSD) und automatische Optimierung..."

    # --- 1) Windows-eigene automatische Optimierung --------------------------
    try {
        $task = Get-ScheduledTask -TaskName "ScheduledDefrag" -ErrorAction SilentlyContinue
        if ($task) {
            $state = [string]$task.State
            if ($state -eq "Disabled") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Automatische Laufwerksoptimierung ist deaktiviert (Task 'ScheduledDefrag')."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Auto-Optimierung" -Message "Windows optimiert Laufwerke nicht automatisch (Task 'ScheduledDefrag' deaktiviert)." -Action "Aufgabenplanung > ScheduledDefrag aktivieren"
            } else {
                $lastRun = "unbekannt"
                try {
                    $info = Get-ScheduledTaskInfo -TaskName "ScheduledDefrag" -ErrorAction Stop
                    if ($info -and $info.LastRunTime) { $lastRun = ([datetime]$info.LastRunTime).ToString("dd.MM.yyyy HH:mm") }
                } catch { }
                Write-EngineLog -Context $Context -Level "OK" -Message "Automatische Laufwerksoptimierung aktiv (Status: $state, letzter Lauf: $lastRun)."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Auto-Optimierung" -Message "Woechentliche Optimierung aktiv (letzter Lauf: $lastRun)." -Action "Keine noetig"
            }
        } else {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Task 'ScheduledDefrag' nicht gefunden."
        }
    } catch {
        Write-EngineLog -Context $Context -Level "INFO" -Message "Optimierungs-Task nicht lesbar: $($_.Exception.Message)"
    }

    if ($Context.CancelRequested) { return }

    # --- 2) TRIM-Status (SSD) ----------------------------------------------
    $trimDisabled = -1
    try {
        $ddn = (& "$env:SystemRoot\System32\fsutil.exe" behavior query DisableDeleteNotify 2>$null | Out-String)
        $tm = [regex]::Match($ddn, "DisableDeleteNotify\s*=\s*(\d)")
        if ($tm.Success) { $trimDisabled = [int]$tm.Groups[1].Value }
    } catch { }
    if ($trimDisabled -eq 1) {
        Write-EngineLog -Context $Context -Level "WARN" -Message "TRIM ist deaktiviert (DisableDeleteNotify = 1) - SSDs verlieren dadurch Leistung."
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "TRIM" -Message "TRIM ist systemweit deaktiviert (DisableDeleteNotify = 1)." -Action "fsutil behavior set DisableDeleteNotify 0"
    } elseif ($trimDisabled -eq 0) {
        Write-EngineLog -Context $Context -Level "OK" -Message "TRIM ist aktiv (DisableDeleteNotify = 0)."
    }

    if ($Context.CancelRequested) { return }

    # --- 3) Pro Laufwerk: Fragmentierung analysieren -----------------------
    $vols = @()
    try {
        $vols = @(Get-Volume -ErrorAction Stop | Where-Object { $null -ne $_.DriveLetter -and $_.DriveType -eq "Fixed" -and "$($_.FileSystem)" -match "NTFS|ReFS" })
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Volumes nicht lesbar: $($_.Exception.Message)"
    }

    foreach ($v in $vols) {
        if ($Context.CancelRequested) { return }
        $dl = "$($v.DriveLetter):"
        $mediaType = ""
        $isSsd = $false
        try {
            $part = Get-Partition -DriveLetter $v.DriveLetter -ErrorAction Stop
            $diskNum = "$($part.DiskNumber)"
            $pd = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { "$($_.DeviceId)" -eq $diskNum }) | Select-Object -First 1
            if ($pd) {
                $mediaType = [string]$pd.MediaType
                if ($mediaType -match "SSD|NVMe") { $isSsd = $true }
            }
        } catch { }
        if (-not $mediaType) { $mediaType = "Unbekannt" }

        $freePct = 0
        if ($v.Size -gt 0) { $freePct = [Math]::Round(($v.SizeRemaining / $v.Size) * 100, 1) }

        if ($isSsd) {
            # ---------------- SSD / NVMe ----------------
            Write-EngineLog -Context $Context -Level "OK" -Message "SSD/NVMe $dl ($mediaType): Fragmentierung ist unkritisch - Optimierung erfolgt per TRIM."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Fragmentierung $dl" -Message "SSD/NVMe ($mediaType): Defragmentierung nicht noetig, TRIM aktiv." -Action "Keine noetig"
            if ($Context.Mode -eq "Repair" -and $Context.IsAdmin) {
                Write-EngineLog -Context $Context -Level "FIX" -Message "Optimiere SSD $dl per TRIM (defrag /L)..."
                $rt = Invoke-NativeTool -FilePath "$env:SystemRoot\System32\defrag.exe" -Arguments "$dl /L" -Context $Context -TimeoutSeconds 900
                if ($rt.ExitCode -eq 0) {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "TRIM $dl" -Message "TRIM auf $dl erneut gesendet (ReTrim)." -Action "Erledigt"
                } else {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "TRIM $dl" -Message "ReTrim ExitCode $($rt.ExitCode)." -Action "Siehe Protokoll"
                }
            }
            continue
        }

        if ($mediaType -notmatch "HDD|Fixed hard disk|Hard Disk") {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Laufwerk $dl ($mediaType): Medientyp unklar - Fragmentierung wird uebersprungen."
            continue
        }

        # ---------------- HDD: Analyse (read-only) ----------------
        $fragPct = -1
        try {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Analysiere Fragmentierung auf $dl (defrag /A, nur Analyse)..."
            $raw = (& "$env:SystemRoot\System32\defrag.exe" $dl /A /V 2>&1 | Out-String)
            $fm = [regex]::Match($raw, "(?i)(?:Total fragmented space|Insgesamt fragmentierter Speicher|fragmentierter Speicher)[^\d]{0,40}(\d{1,3})\s*%")
            if ($fm.Success) {
                $fragPct = [int]$fm.Groups[1].Value
            } else {
                foreach ($h in [regex]::Matches($raw, "(\d{1,3})\s*%")) {
                    $val = [int]$h.Groups[1].Value
                    if ($val -gt $fragPct -and $val -le 100) { $fragPct = $val }
                }
            }
        } catch {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Fragmentierungs-Analyse auf $dl nicht moeglich: $($_.Exception.Message)"
        }

        if ($fragPct -lt 0) {
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Fragmentierung $dl" -Message "Fragmentierung auf $dl konnte nicht ermittelt werden." -Action "Manuell: defrag $dl /A"
            continue
        }

        if ($fragPct -ge 30) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "HDD $dl stark fragmentiert ($fragPct%, frei: $freePct%)."
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Fragmentierung $dl" -Message "HDD $dl ist stark fragmentiert (ca. $fragPct%)." -Action "Defragmentierung empfohlen (Reparaturmodus)"
        } elseif ($fragPct -ge 15) {
            Write-EngineLog -Context $Context -Level "INFO" -Message "HDD $dl fragmentiert ($fragPct%, frei: $freePct%)."
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Fragmentierung $dl" -Message "HDD $dl ist fragmentiert (ca. $fragPct%)." -Action "Defragmentierung bei Gelegenheit"
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message "HDD $dl kaum fragmentiert ($fragPct%)."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Fragmentierung $dl" -Message "HDD $dl kaum fragmentiert (ca. $fragPct%)." -Action "Keine noetig"
        }

        # ---------------- HDD: Defragmentieren (Repair) ----------------
        if ($Context.Mode -eq "Repair" -and $Context.IsAdmin -and $fragPct -ge 15) {
            if ($freePct -lt 15) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Defragmentierung von $dl uebersprungen: nur $freePct% frei (mind. 15% noetig)."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Defrag $dl" -Message "Zu wenig freier Speicher ($freePct%) fuer die Defragmentierung." -Action "Erst Speicher bereinigen"
            } elseif ($Context.CancelRequested) {
                return
            } else {
                Write-EngineLog -Context $Context -Level "FIX" -Message "Defragmentiere $dl - das kann bei grossen HDDs dauern (bitte laufen lassen)..."
                $opt = Invoke-NativeTool -FilePath "$env:SystemRoot\System32\defrag.exe" -Arguments "$dl /O" -Context $Context -TimeoutSeconds 1800
                if ($opt.ExitCode -eq 0) {
                    Write-EngineLog -Context $Context -Level "OK" -Message "Defragmentierung von $dl abgeschlossen."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Defrag $dl" -Message "HDD $dl wurde defragmentiert (vorher ca. $fragPct%)." -Action "Erledigt"
                } else {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Defragmentierung von $dl mit ExitCode $($opt.ExitCode) beendet."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Defrag $dl" -Message "Defragmentierung ExitCode $($opt.ExitCode)." -Action "Siehe Protokoll"
                }
            }
        } elseif ($Context.Mode -eq "Repair" -and $Context.IsAdmin -and $fragPct -lt 15) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Keine Defragmentierung noetig ($fragPct% auf $dl)."
        }
    }
}

function Invoke-ModuleDrivers {
    param([hashtable]$Context)
    $mod = "Treiber & Geraete"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe PnP-Geraete und Treiberstatus..."

    # Trigger device rescan in Repair mode
    if ($Context.Mode -eq "Repair" -and $Context.IsAdmin) {
        Write-EngineLog -Context $Context -Level "INFO" -Message "Scanne nach geaenderter Hardware (pnputil /scan-devices)..."
        $scan = Invoke-NativeTool -FilePath "pnputil.exe" -Arguments "/scan-devices" -Context $Context -TimeoutSeconds 120
        if ($scan.ExitCode -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Hardware-Rescan abgeschlossen."
        }
    }

    try {
        $pnpEntities = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop)
        $problemDevices = @($pnpEntities | Where-Object { $null -ne $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0 })

        if ($problemDevices.Count -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Alle $($pnpEntities.Count) erkannten Geraete melden Fehlercode 0."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Geraete-Manager" -Message "Keine fehlerhaften Geraete unter $($pnpEntities.Count) PnP-Geraeten." -Action "Keine noetig"
        } else {
            foreach ($dev in $problemDevices) {
                if ($Context.CancelRequested) { return }
                $code = [int]$dev.ConfigManagerErrorCode
                $desc = Get-DeviceErrorDescription -Code $code
                $name = if ($dev.Name) { $dev.Name } else { $dev.DeviceID }

                # Code 22 = manually disabled, Code 45 = disconnected -> warn only, do not touch
                if ($code -eq 22 -or $code -eq 45 -or $code -eq 47) {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Geraet '$name' (Code $code): $desc"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area $name -Message "Code ${code}: $desc" -Action "Keine automatische Aenderung"
                    continue
                }

                # Known Windows 10 GamingServices cosmetic entry: SWD\SyntheticGamepadEnum (Win11-only synthgpdriver.inf)
                $osBuildNum = [int][Environment]::OSVersion.Version.Build
                if ($code -eq 28 -and $osBuildNum -lt 22000 -and ($name -match "Synthetic Gamepad" -or $dev.DeviceID -match "SyntheticGamepad")) {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "Geraet '$name' (Code 28, Win10): Bekannter GamingServices-Hinweis (virtuelles Xbox-Geraet nutzt Win11-Treiber — harmlos, physische Controller nicht betroffen)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area $name -Message "Code 28 (Win10): Virtuelles Xbox-Geraet von Microsoft Gaming Services (harmlos)." -Action "Kein Eingriff nötig (oder im Geräte-Manager deaktivieren)"
                    continue
                }

                Write-EngineLog -Context $Context -Level "ERROR" -Message "Problemgeraet: '$name' (Code $code) - $desc"
                $actionTaken = "Treiber-Update ueber Windows Update / Hersteller"

                if ($Context.Mode -eq "Repair" -and $Context.IsAdmin -and ($code -in @(1, 10, 18, 31, 37, 43))) {
                    Write-EngineLog -Context $Context -Level "FIX" -Message "Versuche Geraet neu zu starten: $name"
                    $restart = Invoke-NativeTool -FilePath "pnputil.exe" -Arguments "/restart-device `"$($dev.DeviceID)`"" -Context $Context -TimeoutSeconds 60
                    Start-Sleep -Seconds 2
                    $recheck = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction SilentlyContinue | Where-Object { $_.DeviceID -eq $dev.DeviceID } | Select-Object -First 1
                    if ($recheck -and $recheck.ConfigManagerErrorCode -eq 0) {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "Geraet '$name' erfolgreich wiederhergestellt (Code 0)!"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area $name -Message "Code $code behoben durch Geraeteneustart." -Action "pnputil /restart-device OK"
                        continue
                    } else {
                        $actionTaken = "Neustart nicht erfolgreich - Treiber-Update erforderlich"
                    }
                }

                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area $name -Message "Code ${code}: $desc" -Action $actionTaken
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "ERROR" -Message "Fehler bei PnP-Geraetepruefung: $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Geraete-Manager" -Message $_.Exception.Message -Action "Pruefen"
    }

    if ($Context.CancelRequested) { return }

    # Check unsigned & very old drivers
    Write-EngineLog -Context $Context -Level "INFO" -Message "Pruefe Treibersignaturen und Treiberalter..."
    try {
        $signedDrivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop | Where-Object { $null -ne $_.DeviceName -and $_.DeviceName -ne "" })
        $unsigned = @($signedDrivers | Where-Object { $null -ne $_.IsSigned -and $_.IsSigned -eq $false })
        if ($unsigned.Count -gt 0) {
            $names = ($unsigned | Select-Object -ExpandProperty DeviceName -Unique | Select-Object -First 8) -join ", "
            Write-EngineLog -Context $Context -Level "WARN" -Message "$($unsigned.Count) unsignierte Treiber gefunden: $names"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Treibersignatur" -Message "$($unsigned.Count) nicht signierte Treiber: $names" -Action "Hersteller-Treiber pruefen"
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message "Alle $($signedDrivers.Count) geprueften Treiber sind digital signiert."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Treibersignatur" -Message "Alle $($signedDrivers.Count) Treiber sind signiert." -Action "Keine noetig"
        }

        $cutoff = (Get-Date).AddYears(-5)
        $thirdPartyDrivers = @(
            $signedDrivers | Where-Object {
                $_.DriverProviderName -and $_.DriverProviderName -notmatch "^Microsoft"
            } | Sort-Object DriverDate | Select-Object -Property DeviceName, DriverProviderName, DriverVersion, DriverDate, DeviceClass, InfName, HardWareID, IsSigned -Unique
        )

        # Export full third-party driver inventory CSV if ReportDir is known
        if ($Context.ContainsKey("ReportDir") -and $Context.ReportDir -and $thirdPartyDrivers.Count -gt 0) {
            try {
                if (-not (Test-Path -LiteralPath $Context.ReportDir)) {
                    New-Item -ItemType Directory -Path $Context.ReportDir -Force | Out-Null
                }
                $csvPath = Join-Path $Context.ReportDir "Treiber_Dritthersteller_$(Get-Date -Format 'yyyy-MM-dd_HH-mm-ss').csv"
                $thirdPartyDrivers | ForEach-Object {
                    $dStr = if ($_.DriverDate) { $_.DriverDate.ToString("yyyy-MM-dd") } else { "" }
                    [PSCustomObject]@{
                        Geraet      = $_.DeviceName
                        Hersteller  = $_.DriverProviderName
                        Version     = $_.DriverVersion
                        Datum       = $dStr
                        Klasse      = $_.DeviceClass
                        INF         = $_.InfName
                        Signiert    = $_.IsSigned
                        HardwareID  = $_.HardWareID
                    }
                } | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Delimiter ";" -Encoding UTF8
                Write-EngineLog -Context $Context -Level "INFO" -Message "Treiber-Übersicht exportiert: $csvPath ($($thirdPartyDrivers.Count) Dritthersteller-Treiber)"
            } catch {
                Write-EngineLog -Context $Context -Level "DEBUG" -Message "Treiber-CSV konnte nicht gespeichert werden: $($_.Exception.Message)"
            }
        }

        $virtualPattern = "usbmmidd|amyuni|parsec|spacedesk|virtual display|indirectdisplay|citrix|vmware|virtualbox|mirror"
        $oldDrivers = @(
            $thirdPartyDrivers | Where-Object {
                $_.DriverDate -and $_.DriverDate -lt $cutoff -and
                $_.DeviceClass -in @("DISPLAY", "NET", "MEDIA", "BLUETOOTH", "SYSTEM", "USB", "DISKDRIVE", "HDC", "SCSIADAPTER") -and
                -not (("$($_.DeviceName) $($_.DriverProviderName) $($_.HardWareID)") -match $virtualPattern)
            }
        )
        $oldVirtualDrivers = @(
            $thirdPartyDrivers | Where-Object {
                $_.DriverDate -and $_.DriverDate -lt $cutoff -and
                (("$($_.DeviceName) $($_.DriverProviderName) $($_.HardWareID)") -match $virtualPattern)
            }
        )
        foreach ($vd in $oldVirtualDrivers) {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Virtueller Treiber (übersprungen bei Alterswarnung): $($vd.DeviceName) ($($vd.DriverProviderName), v.$($vd.DriverVersion), $($vd.DriverDate.ToString('dd.MM.yyyy')))"
        }
        if ($oldDrivers.Count -gt 0) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "$($oldDrivers.Count) Dritthersteller-Treiber sind älter als 5 Jahre (nur Hinweis — nicht automatisch fehlerhaft):"
            foreach ($od in $oldDrivers) {
                $dDate = $od.DriverDate.ToString("dd.MM.yyyy")
                $dateNote = if ($od.DriverDate.Year -le 1980) { "$dDate (INF-Platzhalterdatum, meist Chipsatz)" } else { $dDate }
                $prov = if ($od.DriverProviderName) { $od.DriverProviderName } else { "Unbekannt" }
                $ver = if ($od.DriverVersion) { $od.DriverVersion } else { "-" }
                $inf = if ($od.InfName) { $od.InfName } else { "-" }
                $hwid = if ($od.HardWareID) { $od.HardWareID } else { "-" }
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> $($od.DeviceName) | Hersteller: $prov | Version: $ver | Datum: $dateNote | Klasse: $($od.DeviceClass) | INF: $inf | HWID: $hwid"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Alter Treiber: $($od.DeviceName)" -Message "Hersteller: $prov | Version: $ver | Datum: $dateNote | INF: $inf | HWID: $hwid" -Action "Optionale Updates oder $prov-Website prüfen"
            }
            Write-EngineLog -Context $Context -Level "INFO" -Message "Tipp: Prüfe Windows Update -> Erweiterte Optionen -> Optionale Updates oder die offizielle Hersteller-Seite. Keine Drittanbieter-'Driver Updater' nutzen."
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message "Keine Dritthersteller-Treiber älter als 5 Jahre in Kernklassen gefunden."
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Treibersignatur-Pruefung nicht moeglich: $($_.Exception.Message)"
    }
}

function Invoke-ModulePrograms {
    param([hashtable]$Context)
    $mod = "Programme & Apps"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe installierte Programme mit WinGet..."

    $wingetPath = Find-WinGetPath
    if (-not $wingetPath) {
        Write-EngineLog -Context $Context -Level "WARN" -Message "WinGet (App-Installer) wurde nicht gefunden."
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "WinGet" -Message "WinGet ist nicht verfuegbar. Bitte 'App-Installer' aus dem Microsoft Store aktualisieren." -Action "Microsoft Store pruefen"
    } else {
        Write-EngineLog -Context $Context -Level "INFO" -Message "WinGet gefunden: $wingetPath"
        $commonArgs = "--accept-source-agreements --disable-interactivity"
        if ($Context.IncludeUnknownPrograms) {
            $commonArgs += " --include-unknown"
        }

        Write-EngineLog -Context $Context -Level "INFO" -Message "Suche nach verfuegbaren Programm-Updates..."
        $wgCheck = Invoke-NativeTool -FilePath $wingetPath -Arguments "upgrade $commonArgs" -Context $Context -Utf8Output -TimeoutSeconds 240
        if ($wgCheck.Cancelled) { return }

        # Parse update lines (best-effort across localized WinGet outputs)
        $noUpdates = ($wgCheck.Output -match "Keine installierten Pakete gefunden|No installed package found|No applicable update")
        $updateLines = @()
        $afterDivider = $false
        foreach ($line in $wgCheck.Lines) {
            if ($line -match '^[-]{10,}') {
                $afterDivider = $true
                continue
            }
            if ($afterDivider) {
                if ($line -match '^\d+\s+(Aktualisierung|upgrade|Upgrades)' -or $line -match 'Die folgenden Pakete|The following packages') {
                    break
                }
                if ($line.Trim().Length -gt 10 -and $line -notmatch '^[\\|/\-\s]+$') {
                    $updateLines += $line.Trim()
                }
            }
        }

        if ($noUpdates -or ($updateLines.Count -eq 0 -and $wgCheck.ExitCode -eq 0)) {
            if ($Context.ContainsKey("Telemetry")) { $Context.Telemetry.WinGetUpdatesCount = 0 }
            Write-EngineLog -Context $Context -Level "OK" -Message "Alle von WinGet verwalteten Programme sind aktuell."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "WinGet-Updates" -Message "Keine ausstehenden Programm-Updates gefunden." -Action "Keine noetig"
        } else {
            if ($Context.ContainsKey("Telemetry")) { $Context.Telemetry.WinGetUpdatesCount = [int]$updateLines.Count }
            Write-EngineLog -Context $Context -Level "WARN" -Message "Gefundene Programm-Updates: $($updateLines.Count)"
            $hasEpicMismatch = $false
            foreach ($ul in ($updateLines | Select-Object -First 25)) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> $ul"
                if ($ul -match "EpicGames\.EpicGamesLauncher\s+0\.\d+.*\s+1\.\d+") {
                    $hasEpicMismatch = $true
                }
            }
            if ($hasEpicMismatch) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> Hinweis zu Epic Games Launcher: Bekanntes WinGet-Versionsproblem (0.139.x ist die NEUE Reihe; 1.3.x ist älter!). Nicht über WinGet erzwingen — am besten in 'Automatik & Ausnahmen' pinnen."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Epic Games (WinGet)" -Message "Bekannter Versions-Konflikt (0.x vs. altes 1.3.x-Paket im WinGet-Katalog) — bitte nicht über WinGet erzwingen." -Action "EpicGames.EpicGamesLauncher pinnen"
            }

            if ($Context.Mode -eq "Check") {
                $preview = ($updateLines | Select-Object -First 5) -join " | "
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "WinGet-Updates" -Message "$($updateLines.Count) Programm-Updates verfuegbar. $preview" -Action "Im Reparaturmodus aktualisieren"
            } else {
                Write-EngineLog -Context $Context -Level "STEP" -Message "Installiere alle Programm-Updates ueber WinGet (--all)..."
                $upgArgs = "upgrade --all --accept-source-agreements --accept-package-agreements --disable-interactivity"
                if ($Context.IncludeUnknownPrograms) {
                    $upgArgs += " --include-unknown"
                }
                $wgUpg = Invoke-NativeTool -FilePath $wingetPath -Arguments $upgArgs -Context $Context -Utf8Output -TimeoutSeconds 1800 -StreamLines
                if ($wgUpg.Cancelled) { return }

                $upgOut = [string]$wgUpg.Output
                $installedCount = ([regex]::Matches($upgOut, "Successfully installed|Die Installation war erfolgreich")).Count
                $blockedTechCount = 0
                if ($upgOut -match "(\d+)\s+(?:Paket|Pakete|package[s]?)\s+(?:sind\s+Upgrades\s+blockiert|are\s+blocked|have\s+upgrades\s+blocked).*?(?:andere\s+Installationstechnologie|different\s+install\s+technology)") {
                    $blockedTechCount = [int]$Matches[1]
                }
                $totalFound = [int]$updateLines.Count
                $skippedCount = [math]::Max(0, $totalFound - $installedCount)
                $blockNote = if ($blockedTechCount -gt 0) { " ($blockedTechCount wegen anderer Installationstechnologie blockiert)" } else { "" }

                if ($wgUpg.ExitCode -eq 0) {
                    if ($installedCount -ge $totalFound -and $totalFound -gt 0) {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "Alle $installedCount von $totalFound WinGet-Update(s) erfolgreich installiert."
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "WinGet-Updates" -Message "Alle $installedCount Programm-Update(s) erfolgreich installiert." -Action "Aktualisiert"
                    } elseif ($installedCount -gt 0) {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "$installedCount von $totalFound WinGet-Update(s) installiert — $skippedCount von WinGet übersprungen$blockNote (z. B. Pin, laufende App oder Installer-Wechsel)."
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "WinGet-Updates" -Message "$installedCount von $totalFound installiert, $skippedCount übersprungen$blockNote." -Action "Übersprungene bei Bedarf prüfen"
                    } elseif ($totalFound -gt 0) {
                        Write-EngineLog -Context $Context -Level "WARN" -Message "0 von $totalFound WinGet-Update(s) installiert — alle $totalFound von WinGet übersprungen$blockNote."
                        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "WinGet-Updates" -Message "0 von $totalFound installiert ($totalFound übersprungen$blockNote)." -Action "Log prüfen / manuell updaten"
                    } else {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "WinGet-Updates erfolgreich durchgefuehrt."
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "WinGet-Updates" -Message "WinGet-Update-Lauf abgeschlossen." -Action "Aktualisiert"
                    }
                } else {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "WinGet-Updates beendet mit Hinweisen/Fehlern (Code $($wgUpg.ExitCode)): $installedCount von $totalFound installiert, $skippedCount übersprungen/fehlgeschlagen$blockNote. Manche Apps laufen evtl. gerade."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "WinGet-Updates" -Message "$installedCount von $totalFound installiert, $skippedCount offen/fehlgeschlagen (Code $($wgUpg.ExitCode))$blockNote." -Action "Log pruefen / offene Apps schliessen"
                }
            }
        }
    }

    if ($Context.CancelRequested) { return }

    # Check Store / AppX package health
    Write-EngineLog -Context $Context -Level "INFO" -Message "Pruefe Microsoft Store & AppX-Paketstatus..."
    try {
        $badApps = @(Get-AppxPackage -ErrorAction Stop | Where-Object { $_.PSObject.Properties["Status"] -and $_.Status -and $_.Status -ne "Ok" })
        if ($badApps.Count -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Alle geprueften AppX-/Store-Pakete melden Status 'Ok'."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "AppX / Store" -Message "Keine beschaedigten AppX-Pakete erkannt." -Action "Keine noetig"
        } else {
            foreach ($app in $badApps) {
                $appName = $app.Name
                $appStatus = "$($app.Status)"
                if ($appStatus -match "PackageOffline|DataOffline|NotAvailable") {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "AppX-Paket offline (vermutlich externes/getrenntes Laufwerk): $appName ($appStatus)"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "AppX (offline): $appName" -Message "Status: $appStatus (Laufwerk derzeit nicht verbunden)" -Action "Kein Eingriff nötig"
                    continue
                }
                Write-EngineLog -Context $Context -Level "WARN" -Message "AppX-Paket mit Problem: $appName (Status: $appStatus)"
                if ($Context.Mode -eq "Repair" -and $app.InstallLocation) {
                    $manifest = Join-Path $app.InstallLocation "AppXManifest.xml"
                    if (Test-Path -LiteralPath $manifest) {
                        try {
                            Add-AppxPackage -DisableDevelopmentMode -Register $manifest -ErrorAction Stop
                            Write-EngineLog -Context $Context -Level "FIX" -Message "AppX-Paket neu registriert: $appName"
                            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "AppX: $appName" -Message "Status war '$appStatus'." -Action "Neu registriert"
                            continue
                        } catch {
                            Write-EngineLog -Context $Context -Level "ERROR" -Message "Neuregistrierung fehlgeschlagen fuer ${appName}: $($_.Exception.Message)"
                        }
                    }
                }
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "AppX: $appName" -Message "Paketstatus: $appStatus" -Action "Im Store reparieren/neu installieren"
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "AppX-Prüfung eingeschränkt: $($_.Exception.Message)"
    }

    # Streamer-PC-Check: OBS Studio Pin-Schutz (v1.6.0)
    try {
        $obsInstalled = $false
        if ((Test-Path -LiteralPath "C:\Program Files\obs-studio\bin\64bit\obs64.exe") -or
            (Test-Path -LiteralPath "C:\Program Files (x86)\obs-studio\bin\64bit\obs64.exe")) {
            $obsInstalled = $true
        } else {
            foreach ($up in @("HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*")) {
                $hit = Get-ItemProperty -Path $up -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties["DisplayName"] -and $_.DisplayName -and $_.DisplayName -match "^OBS Studio" } | Select-Object -First 1
                if ($hit) { $obsInstalled = $true; break }
            }
        }
        if ($obsInstalled -and $wingetPath) {
            $pinRes = Invoke-NativeTool -FilePath $wingetPath -Arguments "pin list --accept-source-agreements --disable-interactivity" -Context $Context -Utf8Output -TimeoutSeconds 30
            if ($pinRes.Output -match "OBSProject\.OBSStudio") {
                Write-EngineLog -Context $Context -Level "OK" -Message "OBS Studio ist installiert und per WinGet-Pin gegen ungewollte Updates geschützt."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "OBS Studio (Pin-Schutz)" -Message "OBSProject.OBSStudio ist gepinnt." -Action "Keine nötig"
            } else {
                Write-EngineLog -Context $Context -Level "WARN" -Message "OBS Studio ist installiert, aber NICHT per WinGet-Pin geschützt!"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "OBS Studio (Pin-Schutz)" -Message "Installiert, aber nicht gepinnt — Risiko ungewollter Updates." -Action "In 'Automatik & Ausnahmen' pinnen"
            }
        }
    } catch { }

    # Automatische App-Liste (winget export) als Notfall-Backup (v1.4.0)
    $doExport = $true
    if ($Context.ContainsKey("ExportAppList")) { $doExport = [bool]$Context.ExportAppList }
    if ($doExport -and $Context.ReportDir -and -not $Context.CancelRequested) {
        $wgExportPath = Find-WinGetPath
        if ($wgExportPath) {
            try {
                if (-not (Test-Path -LiteralPath $Context.ReportDir)) {
                    New-Item -ItemType Directory -Path $Context.ReportDir -Force | Out-Null
                }
                $backupJson = Join-Path $Context.ReportDir "InstalledApps_Backup.json"
                Write-EngineLog -Context $Context -Level "INFO" -Message "Erstelle aktuelles App-Backup (winget export)..."
                $exp = Invoke-NativeTool -FilePath $wgExportPath -Arguments "export -o `"$backupJson`" --accept-source-agreements" -Context $Context -Utf8Output -TimeoutSeconds 120
                if ($exp.ExitCode -eq 0 -and (Test-Path -LiteralPath $backupJson)) {
                    $sizeKb = [Math]::Round((Get-Item -LiteralPath $backupJson).Length / 1KB, 1)
                    Write-EngineLog -Context $Context -Level "OK" -Message "App-Backup gespeichert: $backupJson ($sizeKb KB)"
                    Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "App-Backup" -Message "InstalledApps_Backup.json ($sizeKb KB) aktualisiert." -Action "Wiederherstellen: winget import -i ..."
                } else {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "winget export übersprungen/Code $($exp.ExitCode)."
                }
            } catch {
                Write-EngineLog -Context $Context -Level "WARN" -Message "winget export fehlgeschlagen: $($_.Exception.Message)"
            }
        }
    }
}

function Invoke-ModuleWindowsUpdates {
    param([hashtable]$Context)
    $mod = "Windows & Treiber-Updates"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Suche nach Windows- und Treiber-Updates (Windows Update Agent)..."

    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $searcher.Online = $true

        $criteriaList = @(
            @{ Label = "Windows-/Sicherheits-Updates"; Query = "IsInstalled=0 and Type='Software' and IsHidden=0" },
            @{ Label = "Treiber-Updates"; Query = "IsInstalled=0 and Type='Driver' and IsHidden=0" }
        )

        $allUpdatesToInstall = New-Object -ComObject Microsoft.Update.UpdateColl
        $totalFound = 0

        foreach ($c in $criteriaList) {
            if ($Context.CancelRequested) { return }
            Write-EngineLog -Context $Context -Level "INFO" -Message "Durchsuche: $($c.Label)..."
            try {
                $result = $searcher.Search($c.Query)
                $count = $result.Updates.Count
                $totalFound += $count

                if ($count -eq 0) {
                    Write-EngineLog -Context $Context -Level "OK" -Message "$($c.Label): Keine Updates verfuegbar."
                    Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area $c.Label -Message "System ist auf dem neuesten Stand." -Action "Keine noetig"
                } else {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "$($c.Label): $count Update(s) gefunden!"
                    for ($i = 0; $i -lt $count; $i++) {
                        $u = $result.Updates.Item($i)
                        $rawSize = 0
                        try { if ($null -ne $u.MaxDownloadSize) { $rawSize = [double]$u.MaxDownloadSize } } catch {}
                        $sizeMB = [Math]::Round($rawSize / 1MB, 1)
                        $sizeHint = if ($sizeMB -gt 10240) { " (Update-API meldet Katalog-Obergrenze — real deutlich kleiner)" } elseif ($u.Title -match "KB2267602" -and $sizeMB -gt 100) { " (Delta-Download real nur wenige MB)" } else { "" }
                        Write-EngineLog -Context $Context -Level "INFO" -Message "  -> $($u.Title) (~${sizeMB} MB)$sizeHint"
                        if ($Context.Mode -eq "Check") {
                            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area $c.Label -Message "$($u.Title) (~${sizeMB} MB)$sizeHint" -Action "Im Reparaturmodus installieren"
                        } else {
                            if (-not $u.EulaAccepted) {
                                try { $u.AcceptEula() } catch {}
                            }
                            [void]$allUpdatesToInstall.Add($u)
                        }
                    }
                }
            } catch {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Suche nach '$($c.Label)' fehlgeschlagen: $($_.Exception.Message)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area $c.Label -Message "Windows Update Suche fehlgeschlagen: $($_.Exception.Message)" -Action "Internet & Update-Dienst pruefen"
            }
        }

        if ($Context.Mode -eq "Repair" -and $allUpdatesToInstall.Count -gt 0) {
            if (-not $Context.IsAdmin) {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Administratorrechte erforderlich, um Windows Updates zu installieren."
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Installation" -Message "$($allUpdatesToInstall.Count) Updates gefunden, aber keine Admin-Rechte." -Action "Als Admin starten"
                return
            }

            Write-EngineLog -Context $Context -Level "STEP" -Message "Lade $($allUpdatesToInstall.Count) Windows-/Treiber-Update(s) herunter..."
            $downloader = $session.CreateUpdateDownloader()
            $downloader.Updates = $allUpdatesToInstall
            $dlResult = $downloader.Download()
            Write-EngineLog -Context $Context -Level "INFO" -Message "Download-Ergebniscode: $($dlResult.ResultCode) (2 = OK, 3 = Teilweise, 4 = Fehler)"

            if ($Context.CancelRequested) { return }

            $downloadedUpdates = New-Object -ComObject Microsoft.Update.UpdateColl
            for ($i = 0; $i -lt $allUpdatesToInstall.Count; $i++) {
                $u = $allUpdatesToInstall.Item($i)
                if ($u.IsDownloaded) {
                    [void]$downloadedUpdates.Add($u)
                } else {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Download" -Message "Konnte nicht heruntergeladen werden: $($u.Title)" -Action "Update-Cache pruefen"
                }
            }

            if ($downloadedUpdates.Count -gt 0) {
                Write-EngineLog -Context $Context -Level "STEP" -Message "Installiere $($downloadedUpdates.Count) heruntergeladene Update(s)..."
                $installer = $session.CreateUpdateInstaller()
                $installer.Updates = $downloadedUpdates
                $instResult = $installer.Install()

                for ($i = 0; $i -lt $downloadedUpdates.Count; $i++) {
                    $u = $downloadedUpdates.Item($i)
                    $r = $instResult.GetUpdateResult($i)
                    if ($r.ResultCode -eq 2) {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "Installiert: $($u.Title)"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Update installiert" -Message $u.Title -Action $(if ($r.RebootRequired) { "Neustart erforderlich" } else { "Fertig" })
                    } elseif ($r.ResultCode -eq 3) {
                        Write-EngineLog -Context $Context -Level "WARN" -Message "Mit Warnung installiert: $($u.Title) (HR: $($r.HResult))"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Update" -Message "Mit Hinweisen installiert: $($u.Title)" -Action "Neustart & pruefen"
                    } else {
                        Write-EngineLog -Context $Context -Level "ERROR" -Message "Installation fehlgeschlagen: $($u.Title) (Code $($r.ResultCode), HR: $($r.HResult))"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Update fehlgeschlagen" -Message "$($u.Title) (Code $($r.ResultCode))" -Action "Update-Cache-Reset testen"
                    }
                }

                if ($instResult.RebootRequired) {
                    $Context.RebootRecommended = $true
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Mindestens ein Update erfordert einen Neustart!"
                }
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "ERROR" -Message "Windows Update Agent Fehler: $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Update-Agent" -Message $_.Exception.Message -Action "Dienste & Update-Cache pruefen"
    }
}

function Invoke-ModuleServicesNetwork {
    param([hashtable]$Context)
    $mod = "Dienste & Netzwerk"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe wichtige Windows-Systemdienste..."

    $criticalServices = @(
        @{ Name = "EventLog";  Label = "Windows-Ereignisprotokoll"; AutoStart = $true },
        @{ Name = "Winmgmt";   Label = "Windows-Verwaltungsinstrumentation (WMI)"; AutoStart = $true },
        @{ Name = "Schedule";  Label = "Aufgabenplanung"; AutoStart = $true },
        @{ Name = "Dnscache";  Label = "DNS-Client"; AutoStart = $true },
        @{ Name = "Dhcp";      Label = "DHCP-Client"; AutoStart = $true },
        @{ Name = "mpssvc";    Label = "Windows Defender Firewall"; AutoStart = $true },
        @{ Name = "cryptsvc";  Label = "Kryptografiedienste"; AutoStart = $true },
        @{ Name = "bits";      Label = "Intelligenter Hintergrunduebertragungsdienst"; AutoStart = $false },
        @{ Name = "wuauserv";  Label = "Windows Update"; AutoStart = $false },
        @{ Name = "msiserver"; Label = "Windows Installer"; AutoStart = $false }
    )

    $serviceIssues = 0
    foreach ($item in $criticalServices) {
        try {
            $svc = Get-Service -Name $item.Name -ErrorAction Stop
            if ($item.AutoStart -and $svc.Status -ne "Running") {
                $serviceIssues++
                Write-EngineLog -Context $Context -Level "WARN" -Message "Dienst gestoppt: $($item.Label) ($($item.Name))"
                if ($Context.Mode -eq "Repair" -and $Context.IsAdmin) {
                    try {
                        Start-Service -Name $item.Name -ErrorAction Stop
                        Write-EngineLog -Context $Context -Level "FIX" -Message "Dienst gestartet: $($item.Label)"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Dienst: $($item.Name)" -Message "$($item.Label) war gestoppt." -Action "Gestartet"
                    } catch {
                        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dienst: $($item.Name)" -Message "Konnte nicht gestartet werden: $($_.Exception.Message)" -Action "Manuell pruefen"
                    }
                } else {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dienst: $($item.Name)" -Message "$($item.Label) laeuft nicht." -Action "Im Reparaturmodus starten"
                }
            } elseif (-not $item.AutoStart -and $svc.StartType -eq "Disabled") {
                $serviceIssues++
                Write-EngineLog -Context $Context -Level "WARN" -Message "Dienst deaktiviert: $($item.Label) ($($item.Name))"
                if ($Context.Mode -eq "Repair" -and $Context.IsAdmin) {
                    try {
                        Set-Service -Name $item.Name -StartupType Manual -ErrorAction Stop
                        Write-EngineLog -Context $Context -Level "FIX" -Message "Starttyp auf 'Manuell' gesetzt: $($item.Label)"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Dienst: $($item.Name)" -Message "$($item.Label) war deaktiviert." -Action "Auf Manuell gesetzt"
                    } catch {
                        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dienst: $($item.Name)" -Message "Starttyp konnte nicht geaendert werden." -Action "Manuell pruefen"
                    }
                } else {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Dienst: $($item.Name)" -Message "$($item.Label) ist deaktiviert." -Action "Auf Manuell setzen"
                }
            }
        } catch {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Dienst nicht gefunden: $($item.Name)"
        }
    }
    if ($serviceIssues -eq 0) {
        Write-EngineLog -Context $Context -Level "OK" -Message "Alle geprueften Kerndienste sind einsatzbereit."
        Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Systemdienste" -Message "Alle 10 Kerndienste sind im Sollzustand." -Action "Keine noetig"
    }

    if ($Context.CancelRequested) { return }

    Write-EngineLog -Context $Context -Level "INFO" -Message "Pruefe Netzwerk- & DNS-Konnektivitaet..."
    if ($Context.Mode -eq "Repair") {
        $flush = Invoke-NativeTool -FilePath "ipconfig.exe" -Arguments "/flushdns" -Context $Context -TimeoutSeconds 30
        if ($flush.ExitCode -eq 0) {
            Write-EngineLog -Context $Context -Level "FIX" -Message "DNS-Resolver-Cache geleert."
            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "DNS-Cache" -Message "DNS-Cache wurde bereinigt." -Action "ipconfig /flushdns"
        }
    }

    try {
        $dnsOk = Resolve-DnsName -Name "www.microsoft.com" -QuickTimeout -ErrorAction Stop | Select-Object -First 1
        if ($dnsOk) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Internet-/DNS-Auflösung OK (www.microsoft.com)."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Internet/DNS" -Message "Namensauflösung funktioniert." -Action "Keine nötig"
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "DNS-Test fehlgeschlagen (evtl. offline oder Firewall): $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Internet/DNS" -Message "www.microsoft.com konnte nicht aufgelöst werden." -Action "Netzwerkverbindung prüfen"
    }

    if ($Context.CancelRequested) { return }

    # Adapter Link-Speed, Energiesparmodus & Ping-Latenz (v1.4.0)
    try {
        $upAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.Virtual -eq $false })
        foreach ($ad in $upAdapters) {
            $ls = [string]$ad.LinkSpeed
            Write-EngineLog -Context $Context -Level "INFO" -Message "Netzwerkadapter: $($ad.Name) ($($ad.InterfaceDescription)) — Link: $ls"
            $isWired = ($ad.PhysicalMediaType -match "802\.3" -or $ad.MediaType -match "802\.3")
            if ($isWired -and $ls -match "^(10|100)\s*Mbps") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "LAN-Adapter '$($ad.Name)' läuft nur mit $ls (evtl. defektes Netzwerkkabel oder alter Switch-Port!)."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "LAN-Speed" -Message "$($ad.Name) nur mit $ls verbunden." -Action "LAN-Kabel (Cat5e/6) & Port prüfen"
            } else {
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Adapter: $($ad.Name)" -Message "Verbunden mit $ls ($($ad.MediaType))." -Action "Keine nötig"
            }

            # Echte Geräte-Manager-Prüfung über PnPCapabilities (0x10 = "Computer darf Gerät nicht ausschalten")
            $nicClassKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}"
            $nicSubKeyPath = $null
            $curPnpCap = 0
            $pwrSaveActive = $false
            $pnpReadOk = $false
            try {
                $adGuid = [string]$ad.InterfaceGuid
                if ($adGuid) {
                    $subKeys = @(Get-ChildItem -Path $nicClassKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })
                    foreach ($sk in $subKeys) {
                        try {
                            $props = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
                            if ($props -and $props.PSObject.Properties["NetCfgInstanceId"] -and $props.NetCfgInstanceId -and ([string]$props.NetCfgInstanceId).ToLowerInvariant() -eq $adGuid.ToLowerInvariant()) {
                                $nicSubKeyPath = $sk.PSPath
                                if ($props.PSObject.Properties["PnPCapabilities"] -and $null -ne $props.PnPCapabilities) {
                                    $curPnpCap = [int]$props.PnPCapabilities
                                } else {
                                    $curPnpCap = 0
                                }
                                break
                            }
                        } catch { }
                    }
                }
                if ($nicSubKeyPath) {
                    # Bit 0x10 (16) == 0 bedeutet: Haken im Geräte-Manager ist GESETZT (Energiesparen aktiv!)
                    $pwrSaveActive = (($curPnpCap -band 0x10) -eq 0)
                    $pnpReadOk = $true
                } else {
                    $pm = Get-NetAdapterPowerManagement -Name $ad.Name -ErrorAction SilentlyContinue
                    if ($pm -and $pm.PSObject.Properties["AllowComputerToTurnOffDevice"]) {
                        $pnpReadOk = $true
                        if ($pm.AllowComputerToTurnOffDevice -eq "Enabled") { $pwrSaveActive = $true }
                    }
                }
            } catch { }

            if (-not $pnpReadOk) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> Energiesparstatus für '$($ad.Name)' konnte nicht eindeutig ausgelesen werden."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "LAN-Energiesparen" -Message "'$($ad.Name)' Energiesparstatus nicht eindeutig lesbar." -Action "Optional im Geräte-Manager prüfen"
            } elseif ($pwrSaveActive) {
                $fixLanPwr = $false
                if ($Context.ContainsKey("DisableLanPowerSave")) { $fixLanPwr = [bool]$Context.DisableLanPowerSave }
                if ($fixLanPwr -and $Context.Mode -eq "Repair" -and $Context.IsAdmin) {
                    $fixedOk = $false
                    if ($nicSubKeyPath) {
                        try {
                            # Setzt Bit 0x18 (24): "Computer darf Gerät nicht ausschalten" (0x10) + Wake-Sperre (0x08)
                            $newPnpCap = ($curPnpCap -bor 0x10) -bor 0x08
                            Set-ItemProperty -LiteralPath $nicSubKeyPath -Name "PnPCapabilities" -Value $newPnpCap -Type DWord -ErrorAction Stop
                            $fixedOk = $true
                        } catch {
                            Write-EngineLog -Context $Context -Level "WARN" -Message "  -> PnPCapabilities konnte nicht gesetzt werden: $($_.Exception.Message)"
                        }
                    }
                    # Zusätzlich PowerManagement-API abschalten (einige Realtek/Intel-Treiber ignorieren Einzelaufrufe)
                    try { Set-NetAdapterPowerManagement -Name $ad.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction SilentlyContinue } catch { }
                    try { Disable-NetAdapterPowerManagement -Name $ad.Name -NoRestart -ErrorAction SilentlyContinue } catch { }

                    if ($fixedOk) {
                        Write-EngineLog -Context $Context -Level "FIX" -Message "  -> Energiesparen für '$($ad.Name)' dauerhaft deaktiviert (PnPCapabilities = $newPnpCap). Wird beim nächsten Neustart übernommen (bleibt aus)!"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "LAN-Energiesparen" -Message "'$($ad.Name)' Energiesparen (Geräte-Manager-Haken) dauerhaft entfernt." -Action "Wird beim nächsten Neustart übernommen (bleibt aus)"
                        $Context.RebootRecommended = $true
                    } else {
                        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "LAN-Energiesparen" -Message "'$($ad.Name)' Energiesparen konnte nicht vollständig geändert werden." -Action "Manuell im Geräte-Manager deaktivieren"
                    }
                } else {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "  -> Energiesparen für '$($ad.Name)' ist aktiv (Geräte-Manager-Haken gesetzt, PnPCapabilities=$curPnpCap)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "LAN-Energiesparen" -Message "'$($ad.Name)' darf vom System ausgeschaltet werden." -Action "Haken 'LAN-Energiesparen deaktivieren' + Repair nutzen"
                }
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "  -> Energiesparen für '$($ad.Name)' ist deaktiviert (PnPCapabilities=$curPnpCap)."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "LAN-Energiesparen" -Message "'$($ad.Name)' Energiesparen ist aus." -Action "Keine nötig"
            }
        }
    } catch { }

    try {
        $pings = @(Test-Connection -ComputerName "1.1.1.1" -Count 4 -ErrorAction SilentlyContinue)
        if ($pings.Count -gt 0) {
            $lossPct = [int][Math]::Round(((4 - $pings.Count) / 4.0) * 100)
            $rtts = @($pings | ForEach-Object { if ($null -ne $_.ResponseTime) { [double]$_.ResponseTime } elseif ($null -ne $_.Latency) { [double]$_.Latency } else { 0 } })
            $avgMs = [Math]::Round((($rtts | Measure-Object -Average).Average), 1)
            if ($lossPct -gt 0 -or $avgMs -gt 80) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Ping 1.1.1.1: Ø ${avgMs} ms | Paketverlust: ${lossPct} % ($($pings.Count)/4 Antworten)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Latenz/Ping" -Message "Ø ${avgMs} ms, Paketverlust ${lossPct} %." -Action "Router/WLAN/Kabel prüfen"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "Ping 1.1.1.1: Ø ${avgMs} ms | 0 % Paketverlust"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Latenz/Ping" -Message "Stabile Verbindung (Ø ${avgMs} ms, 0 % Verlust)." -Action "Keine nötig"
            }
        }
    } catch { }

    # Streamer-PC-Check: USB-Hub Energiesparen (v1.6.0 — PS4-Controller / Mikrofon / Capture Card)
    try {
        $usbClassKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{36fc9e60-c465-11cf-8056-444553540000}"
        if (Test-Path -LiteralPath $usbClassKey) {
            $fixUsbPwr = $false
            if ($Context.ContainsKey("DisableUsbPowerSave")) { $fixUsbPwr = [bool]$Context.DisableUsbPowerSave }
            $usbHubsActive = @()
            $usbHubsTotal = 0
            $usbFixed = 0

            $usbSubKeys = @(Get-ChildItem -Path $usbClassKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })
            foreach ($usk in $usbSubKeys) {
                $uProps = Get-ItemProperty -LiteralPath $usk.PSPath -ErrorAction SilentlyContinue
                if (-not $uProps -or -not $uProps.PSObject.Properties["DriverDesc"] -or -not $uProps.DriverDesc) { continue }
                $uDesc = [string]$uProps.DriverDesc
                if ($uDesc -notmatch "Root Hub|USB-Root-Hub|Generic USB Hub|Generischer USB-Hub") { continue }
                $usbHubsTotal++
                $uCap = 0
                if ($uProps.PSObject.Properties["PnPCapabilities"] -and $null -ne $uProps.PnPCapabilities) { $uCap = [int]$uProps.PnPCapabilities }
                if (($uCap -band 0x10) -eq 0) {
                    $usbHubsActive += $uDesc
                    if ($fixUsbPwr -and $Context.Mode -eq "Repair" -and $Context.IsAdmin) {
                        try {
                            $newUCap = ($uCap -bor 0x10) -bor 0x08
                            Set-ItemProperty -LiteralPath $usk.PSPath -Name "PnPCapabilities" -Value $newUCap -Type DWord -ErrorAction Stop
                            $usbFixed++
                        } catch { }
                    }
                }
            }

            if ($usbHubsTotal -gt 0) {
                if ($usbFixed -gt 0) {
                    Write-EngineLog -Context $Context -Level "FIX" -Message "USB-Energiesparen für $usbFixed USB-Hub(s) dauerhaft deaktiviert (PnPCapabilities). Wird beim nächsten Neustart übernommen (bleibt aus)!"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "USB-Energiesparen" -Message "$usbFixed von $($usbHubsActive.Count) aktiven USB-Hubs dauerhaft abgeschaltet." -Action "Wird beim nächsten Neustart übernommen (bleibt aus)"
                    $Context.RebootRecommended = $true
                } elseif ($usbHubsActive.Count -gt 0) {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "USB-Energiesparen ist bei $($usbHubsActive.Count) von $usbHubsTotal USB-Hub(s) aktiv (kann bei Controller/Mikro/Capture-Card zu Aussetzern führen)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "USB-Energiesparen" -Message "$($usbHubsActive.Count) von $usbHubsTotal USB-Hub(s) dürfen schlafen." -Action "Optional: Haken 'USB-Energiesparen deaktivieren' + Repair"
                } else {
                    Write-EngineLog -Context $Context -Level "OK" -Message "USB-Energiesparen ist bei allen $usbHubsTotal geprüften USB-Hub(s) deaktiviert."
                    Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "USB-Energiesparen" -Message "Alle $usbHubsTotal USB-Hub(s) ohne Schlafmodus." -Action "Keine nötig"
                }
            }
        }
    } catch { }
}

function Invoke-ModuleSecurityDefender {
    param([hashtable]$Context)
    $mod = "Sicherheit & Defender"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe Windows-Sicherheit & Microsoft Defender..."

    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $rtStatus = $mp.RealTimeProtectionEnabled
        $sigAge = $mp.AntivirusSignatureAge

        if ($mp.AMRunningMode -ne "Normal") {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Defender laeuft im Modus '$($mp.AMRunningMode)' (evtl. Drittanbieter-Antivirus aktiv)."
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Defender-Modus" -Message "Modus: $($mp.AMRunningMode) (vermutlich anderes AV-Programm aktiv)." -Action "Kein Eingriff"
            return
        }

        if ($rtStatus) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Echtzeitschutz ist aktiv. Signaturalter: $sigAge Tag(e)."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Echtzeitschutz" -Message "Aktiv (Signaturen v.$($mp.AntivirusSignatureVersion), Alter: $sigAge Tage)." -Action "Keine noetig"
        } else {
            Write-EngineLog -Context $Context -Level "ERROR" -Message "Microsoft Defender Echtzeitschutz ist DEAKTIVIERT!"
            Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Echtzeitschutz" -Message "Echtzeitschutz ist ausgeschaltet." -Action "In Windows-Sicherheit aktivieren"
        }

        if ($sigAge -gt 3) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Defender-Signaturen sind $sigAge Tage alt."
        }

        if ($Context.Mode -eq "Repair") {
            if ($Context.CancelRequested) { return }
            Write-EngineLog -Context $Context -Level "INFO" -Message "Aktualisiere Defender-Virensignaturen..."
            try {
                Update-MpSignature -ErrorAction Stop
                Write-EngineLog -Context $Context -Level "FIX" -Message "Defender-Signaturen aktualisiert."
                Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Signaturen" -Message "Virensignaturen wurden aktualisiert." -Action "Update-MpSignature OK"
            } catch {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Signatur-Update fehlgeschlagen: $($_.Exception.Message)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Signaturen" -Message "Update fehlgeschlagen: $($_.Exception.Message)" -Action "Internet pruefen"
            }

            if ($Context.CancelRequested) { return }
            Write-EngineLog -Context $Context -Level "STEP" -Message "Starte Microsoft Defender Schnellpruefung (QuickScan)..."
            try {
                Start-MpScan -ScanType QuickScan -ErrorAction Stop
                Write-EngineLog -Context $Context -Level "OK" -Message "Defender-Schnellpruefung abgeschlossen."
                $threats = @(Get-MpThreatDetection -ErrorAction SilentlyContinue | Where-Object { $_.InitialDetectionTime -gt (Get-Date).AddHours(-1) })
                if ($threats.Count -gt 0) {
                    Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Bedrohungen" -Message "$($threats.Count) Bedrohung(en) erkannt!" -Action "Windows-Sicherheit oeffnen"
                } else {
                    Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "QuickScan" -Message "Keine aktuellen Bedrohungen gefunden." -Action "Keine noetig"
                }
            } catch {
                Write-EngineLog -Context $Context -Level "WARN" -Message "QuickScan fehlgeschlagen: $($_.Exception.Message)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "QuickScan" -Message $_.Exception.Message -Action "Manuell pruefen"
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Defender-Status nicht abrufbar: $($_.Exception.Message)"
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Defender" -Message "Status konnte nicht gelesen werden." -Action "Windows-Sicherheit pruefen"
    }
}

function Invoke-ModuleEventLog {
    param([hashtable]$Context)
    $mod = "Ereignisprotokoll"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Analysiere kritische Ereignisse der letzten 7 Tage (inkl. Klartext-Details)..."

    $diskModels = @{}
    try {
        foreach ($dk in @(Get-Disk -ErrorAction SilentlyContinue)) {
            $diskModels["$($dk.Number)"] = [string]$dk.FriendlyName
        }
    } catch { }

    $since = (Get-Date).AddDays(-7)
    foreach ($logName in @("System", "Application")) {
        if ($Context.CancelRequested) { return }
        try {
            $events = @(Get-WinEvent -FilterHashtable @{
                LogName   = $logName
                Level     = @(1, 2) # Critical, Error
                StartTime = $since
            } -MaxEvents 250 -ErrorAction SilentlyContinue)

            if ($events.Count -eq 0) {
                Write-EngineLog -Context $Context -Level "OK" -Message "Log '$logName': Keine kritischen Fehler in den letzten 7 Tagen."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Log: $logName" -Message "Keine kritischen Ereignisse oder Fehler." -Action "Keine nötig"
            } else {
                $critCount = @($events | Where-Object { $_.Level -eq 1 }).Count
                $topGroups = @($events | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 4)
                $summary = ($topGroups | ForEach-Object { "$($_.Name) ($($_.Count)x)" }) -join ", "
                $status = if ($critCount -ge 3) { "Fehler" } else { "Hinweis" }
                Write-EngineLog -Context $Context -Level "WARN" -Message "Log '$logName': $($events.Count) Fehler ($critCount kritisch). Häufigste Quellen: $summary"

                $extraDetail = ""
                if ($logName -eq "System") {
                    $diskEvs = @($events | Where-Object { $_.ProviderName -match "^(disk|storahci|iaStor|nvme|volmgr|Ntfs)$" })
                    if ($Context.ContainsKey("Telemetry")) { $Context.Telemetry.DiskErrors7d = $diskEvs.Count }
                    if ($diskEvs.Count -gt 0) {
                        $affected = @()
                        foreach ($de in $diskEvs) {
                            $msg = [string]$de.Message
                            $diskNum = $null
                            if ($msg -match 'Harddisk\s*(?:DR)?"?(\d+)"?') { $diskNum = $Matches[1] }
                            elseif ($msg -match '(?:Datenträger|Datentraeger|disk)\s+"?(\d+)"?') { $diskNum = $Matches[1] }
                            if ($null -ne $diskNum) {
                                $model = if ($diskModels.ContainsKey($diskNum)) { $diskModels[$diskNum] } else { "Unbekanntes Modell" }
                                $affected += "Datenträger $diskNum ($model)"
                            } elseif ($de.ProviderName -eq "disk" -and $de.Id -eq 154) {
                                $affected += "disk ID 154 (E/A-Fehler — oft SATA-Kabel/Port oder getrenntes Laufwerk)"
                            } else {
                                $affected += "$($de.ProviderName) ID $($de.Id)"
                            }
                        }
                        $topDisks = ($affected | Group-Object | Sort-Object Count -Descending | Select-Object -First 3 | ForEach-Object { "$($_.Name) [$($_.Count)x]" }) -join ", "
                        Write-EngineLog -Context $Context -Level "WARN" -Message "  -> Betroffene Laufwerke/Fehler: $topDisks"
                        $extraDetail = " | Laufwerke: $topDisks"
                    }

                    # Klartext-Aufschlüsselung für Kernel-Processor-Power (v1.7.0)
                    $kppEvs = @($events | Where-Object { $_.ProviderName -eq "Microsoft-Windows-Kernel-Processor-Power" })
                    if ($kppEvs.Count -gt 0) {
                        $kppIds = ($kppEvs | Group-Object Id | Sort-Object Count -Descending | Select-Object -First 4 | ForEach-Object { "ID $($_.Name) [$($_.Count)x]" }) -join ", "
                        Write-EngineLog -Context $Context -Level "INFO" -Message "  -> Kernel-Processor-Power Details: $kppIds"
                        $extraDetail += " | KPP: $kppIds"
                    }
                } elseif ($logName -eq "Application") {
                    $crashEvs = @($events | Where-Object { $_.ProviderName -match "Application Error|Application Hang|Windows Error Reporting" })
                    if ($Context.ContainsKey("Telemetry")) { $Context.Telemetry.AppErrors7d = $crashEvs.Count }
                    $apps = @()
                    $appPathsByName = @{}
                    $appLatestByName = @{}
                    foreach ($ce in $crashEvs) {
                        $msg = [string]$ce.Message
                        $exeName = $null
                        if ($msg -match "([A-Za-z0-9_\-\.]+\.exe)") {
                            $exeName = $Matches[1]
                            $apps += $exeName
                            $kExe = $exeName.ToLowerInvariant()
                            try {
                                if ($ce.TimeCreated) {
                                    $evDt = [datetime]$ce.TimeCreated
                                    if (-not $appLatestByName.ContainsKey($kExe) -or $evDt -gt $appLatestByName[$kExe]) {
                                        $appLatestByName[$kExe] = $evDt
                                    }
                                }
                            } catch { }
                        }
                        # Absturz-Pfad-Detektiv (v1.6.0): Pfad aus Event ID 1000 auslesen
                        $exePath = $null
                        if ($ce.Id -eq 1000) {
                            try {
                                if ($ce.Properties -and $ce.Properties.Count -ge 11) {
                                    $cand = [string]$ce.Properties[10].Value
                                    if ($cand -and $cand -match "\.exe$" -and $cand -match "\\") { $exePath = $cand.Trim() }
                                }
                            } catch { }
                            if (-not $exePath -and $msg -match "(?:Pfad der fehlerhaften Anwendung|Faulting application path):\s*([^\r\n]+?\.exe)") {
                                $exePath = $Matches[1].Trim()
                            }
                            if ($exePath) {
                                $kName = [System.IO.Path]::GetFileName($exePath).ToLowerInvariant()
                                if (-not $appPathsByName.ContainsKey($kName)) { $appPathsByName[$kName] = $exePath }
                            }
                        }
                    }
                    if ($apps.Count -gt 0) {
                        $todayDate = (Get-Date).Date
                        $topAppGroups = @($apps | Group-Object | Sort-Object Count -Descending | Select-Object -First 4)
                        $topApps = ($topAppGroups | ForEach-Object {
                            $gn = [string]$_.Name
                            $gk = $gn.ToLowerInvariant()
                            if ($appLatestByName.ContainsKey($gk)) {
                                $dt = [datetime]$appLatestByName[$gk]
                                $ageDays = [int][math]::Floor(($todayDate - $dt.Date).TotalDays)
                                $ageTxt = if ($ageDays -le 0) { "heute" } elseif ($ageDays -eq 1) { "gestern" } else { "vor $ageDays Tg." }
                                "$gn ($($_.Count)x, zuletzt: $($dt.ToString('dd.MM.yyyy HH:mm')), $ageTxt)"
                            } else {
                                "$gn ($($_.Count)x)"
                            }
                        }) -join ", "
                        Write-EngineLog -Context $Context -Level "INFO" -Message "  -> Häufigste Programm-Abstürze: $topApps"
                        $extraDetail = " | Abstürze: $topApps"

                        # Autostart-Quellen einmalig einsammeln
                        $startupBlob = ""
                        try {
                            foreach ($rk in @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Run", "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce", "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run")) {
                                if (Test-Path -LiteralPath $rk) {
                                    $rp = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
                                    if ($rp) {
                                        foreach ($pp in $rp.PSObject.Properties) {
                                            if ($pp.Name -notmatch "^PS") { $startupBlob += " $($pp.Name) $($pp.Value)" }
                                        }
                                    }
                                }
                            }
                            $wsSh = $null
                            try { $wsSh = New-Object -ComObject WScript.Shell } catch { }
                            foreach ($sf in @([Environment]::GetFolderPath("Startup"), [Environment]::GetFolderPath("CommonStartup"))) {
                                if ($sf -and (Test-Path -LiteralPath $sf)) {
                                    foreach ($lf in @(Get-ChildItem -LiteralPath $sf -File -ErrorAction SilentlyContinue)) {
                                        $startupBlob += " $($lf.Name)"
                                        if ($wsSh -and $lf.Extension -eq ".lnk") {
                                            try { $startupBlob += " $($wsSh.CreateShortcut($lf.FullName).TargetPath)" } catch { }
                                        }
                                    }
                                }
                            }
                        } catch { }

                        $clueList = @()
                        foreach ($grp in ($topAppGroups | Select-Object -First 3)) {
                            $gName = [string]$grp.Name
                            $gKey = $gName.ToLowerInvariant()
                            if ($appPathsByName.ContainsKey($gKey)) {
                                $p = [string]$appPathsByName[$gKey]
                                $meta = @()
                                if (Test-Path -LiteralPath $p) {
                                    try {
                                        $vi = (Get-Item -LiteralPath $p -ErrorAction Stop).VersionInfo
                                        if ($vi.CompanyName) { $meta += $vi.CompanyName.Trim() }
                                        if ($vi.FileVersion) { $meta += "v$($vi.FileVersion.Trim())" }
                                    } catch { }
                                    try {
                                        $sig = Get-AuthenticodeSignature -LiteralPath $p -ErrorAction SilentlyContinue
                                        if ($sig) { $meta += "Signatur: $($sig.Status)" }
                                    } catch { }
                                } else {
                                    $meta += "Datei nicht mehr vorhanden (Evtl. alter Rest)"
                                }
                                $baseNoExt = [System.IO.Path]::GetFileNameWithoutExtension($gName)
                                $inStartup = ($startupBlob -and ($startupBlob -match [regex]::Escape($gName) -or ($baseNoExt.Length -ge 4 -and $startupBlob -match [regex]::Escape($baseNoExt))))
                                if ($inStartup) { $meta += "IM AUTOSTART" }
                                $metaTxt = if ($meta.Count -gt 0) { " [" + ($meta -join ", ") + "]" } else { "" }
                                Write-EngineLog -Context $Context -Level "INFO" -Message "     Pfad ($gName): $p$metaTxt"
                                $timeSuffix = ""
                                if ($appLatestByName.ContainsKey($gKey)) {
                                    $dt = [datetime]$appLatestByName[$gKey]
                                    $ageDays = [int][math]::Floor(($todayDate - $dt.Date).TotalDays)
                                    $ageTxt = if ($ageDays -le 0) { "heute" } elseif ($ageDays -eq 1) { "gestern" } else { "vor $ageDays Tg." }
                                    $timeSuffix = ", zuletzt: $($dt.ToString('dd.MM.yyyy HH:mm')), $ageTxt"
                                }
                                $clueList += "$gName ($($grp.Count)x$timeSuffix): $p$metaTxt"
                            }
                        }
                        if ($clueList.Count -gt 0) {
                            $extraDetail += " | Details: " + ($clueList -join " ; ")
                            if ($Context.ContainsKey("Telemetry")) {
                                $Context.Telemetry.TopCrashClues = @($clueList)
                            }
                        }
                    }
                }

                Add-EngineFinding -Context $Context -Module $mod -Status $status -Area "Log: $logName" -Message "$($events.Count) Einträge ($critCount kritisch): $summary$extraDetail" -Action "Bei Problemen Ereignisanzeige prüfen"
            }
        } catch {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Log '$logName' nicht lesbar: $($_.Exception.Message)"
        }
    }

    # Hitze-/Throttling- & Hardwarefehler-Check (v1.7.0: KPP ID 37 + WHEA-Logger)
    if (-not $Context.CancelRequested) {
        try {
            $throttleEvs = @(Get-WinEvent -FilterHashtable @{
                LogName      = "System"
                ProviderName = "Microsoft-Windows-Kernel-Processor-Power"
                Id           = 37
                StartTime    = $since
            } -MaxEvents 50 -ErrorAction SilentlyContinue)
            if ($throttleEvs.Count -gt 0) {
                $tStatus = if ($throttleEvs.Count -ge 10) { "Hinweis" } else { "Hinweis" }
                Write-EngineLog -Context $Context -Level "WARN" -Message "CPU-Throttling erkannt: $($throttleEvs.Count)x Kernel-Processor-Power ID 37 in 7 Tagen (CPU-Takt durch Firmware/Hitze/Energieplan begrenzt)."
                Add-EngineFinding -Context $Context -Module $mod -Status $tStatus -Area "CPU-Throttling" -Message "$($throttleEvs.Count)x Event ID 37 (Taktbegrenzung durch Firmware/Temperatur)." -Action "CPU-Temperatur, Kühler & Energieplan prüfen"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "CPU-Throttling-Check: Keine Event-ID-37-Drosselungen in den letzten 7 Tagen."
            }
        } catch { }

        try {
            $wheaEvs = @(Get-WinEvent -FilterHashtable @{
                LogName      = "System"
                ProviderName = "Microsoft-Windows-WHEA-Logger"
                Level        = @(1, 2, 3)
                StartTime    = $since
            } -MaxEvents 50 -ErrorAction SilentlyContinue)
            if ($wheaEvs.Count -gt 0) {
                $wStatus = if (@($wheaEvs | Where-Object { $_.Level -le 2 }).Count -gt 0) { "Fehler" } else { "Hinweis" }
                $latestWhea = ($wheaEvs | Sort-Object TimeCreated -Descending | Select-Object -First 1)
                $latestWheaTime = if ($latestWhea -and $latestWhea.TimeCreated) { $latestWhea.TimeCreated.ToString("dd.MM.yyyy HH:mm") } else { "-" }

                # Nur nach dem letzten Neustart aufgetretene WHEA-Fehler als roten Fehler einstufen (v1.7.3)
                $lastBoot = $null
                try {
                    $osBoot = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
                    if ($osBoot -and $osBoot.LastBootUpTime) { $lastBoot = [datetime]$osBoot.LastBootUpTime }
                } catch { }
                $isPreBootOnly = ($null -ne $lastBoot -and $latestWhea -and $latestWhea.TimeCreated -and $latestWhea.TimeCreated -lt $lastBoot)
                $bootNote = ""
                if ($isPreBootOnly) {
                    $wStatus = "Hinweis"
                    $bootNote = " — alle vor letztem Neustart, seither 0 neue"
                }

                # WHEA RawData Klartext-Decoder (v1.7.1: erkennt z. B. STORPORT / storahci / Laufwerksmodell)
                $wheaClues = @()
                foreach ($we in ($wheaEvs | Select-Object -First 10)) {
                    try {
                        $xData = ([xml]$we.ToXml()).Event.EventData.Data | Where-Object { $_.Name -eq "RawData" } | Select-Object -First 1
                        if ($xData -and $xData.InnerText -and $xData.InnerText.Length -ge 32) {
                            $hex = [string]$xData.InnerText
                            $bytes = New-Object byte[] ([int]($hex.Length / 2))
                            for ($bi = 0; $bi -lt $bytes.Length; $bi++) {
                                $bytes[$bi] = [Convert]::ToByte($hex.Substring($bi * 2, 2), 16)
                            }
                            $asciiRaw = [System.Text.Encoding]::ASCII.GetString($bytes)
                            $utf16Raw = [System.Text.Encoding]::Unicode.GetString($bytes)
                            $hits = @()
                            foreach ($m in [regex]::Matches($asciiRaw, "STORPORT|[A-Z0-9][A-Z0-9\-_]{5,}(?:\s+[A-Z0-9\-_]{3,})?")) {
                                $tok = $m.Value.Trim()
                                if ($tok -notmatch "^(CPER|FFFFFF)" -and $tok -notmatch "^[0-9]+$") { $hits += $tok }
                            }
                            foreach ($m in [regex]::Matches($utf16Raw, "(?:storahci|stornvme|iaStor\w*|nvme\w*|disk|pci\w*)")) {
                                $hits += $m.Value.Trim()
                            }
                            if ($hits.Count -gt 0) {
                                $wheaClues += (($hits | Select-Object -Unique) -join " / ")
                            }
                        }
                    } catch { }
                }

                $clueText = ""
                $actionText = "Overclocking/XMP, Temperaturen & Netzteil prüfen"
                if ($wheaClues.Count -gt 0) {
                    $topClue = ($wheaClues | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
                    $clueText = " | Ursache/Pfad: $topClue"
                    if ($topClue -match "STORPORT|storahci|stornvme|iaStor|TOSHIBA|SAMSUNG|WDC|CT\d|WD\d") {
                        $actionText = "SATA-/NVMe-Kabel, Port & SMART prüfen (alte Einträge laufen nach 7 Tagen ab)"
                    }
                }

                Write-EngineLog -Context $Context -Level "WARN" -Message "WHEA-Logger: $($wheaEvs.Count) Hardware-/Stabilitäts-Meldung(en) in 7 Tagen (neueste: $latestWheaTime$bootNote)$clueText"
                Add-EngineFinding -Context $Context -Module $mod -Status $wStatus -Area "WHEA-Logger" -Message "$($wheaEvs.Count) Meldung(en) in 7 Tagen (neueste: $latestWheaTime$bootNote)$clueText" -Action $actionText
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "WHEA-Logger-Check: Keine Hardwarefehler in den letzten 7 Tagen."
            }
        } catch { }
    }
}

function Invoke-ModuleCleanup {
    param([hashtable]$Context)
    $mod = "Temp & Cache-Bereinigung"
    $totalBytes = [int64]0
    $targets = @($env:TEMP)
    if ($Context.IsAdmin) {
        $winTemp = Join-Path $env:WINDIR "Temp"
        if (Test-Path -LiteralPath $winTemp) { $targets += $winTemp }
    }
    $targets = @($targets | Select-Object -Unique)

    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe temporaere Dateien (>24 Std. alt)..."
    $cutoff = (Get-Date).AddHours(-24)

    foreach ($dir in $targets) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        try {
            $files = @(Get-ChildItem -LiteralPath $dir -File -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cutoff })
            $dirBytes = [int64]0
            if ($files.Count -gt 0) {
                $measured = $files | Measure-Object -Property Length -Sum
                if ($null -ne $measured -and $null -ne $measured.Sum) {
                    $dirBytes = [int64]$measured.Sum
                }
            }
            $dirMB = [Math]::Round($dirBytes / 1MB, 1)

            if ($Context.Mode -eq "Check") {
                $totalBytes += [int64]$dirBytes
                Write-EngineLog -Context $Context -Level "INFO" -Message "Bereinigbar in '$dir': $dirMB MB ($($files.Count) Dateien)"
            } else {
                $deleted = 0
                $freedBytes = [int64]0
                foreach ($f in $files) {
                    if ($Context.CancelRequested) { return }
                    try {
                        $len = $f.Length
                        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                        $freedBytes += $len
                        $deleted++
                    } catch {
                        # File likely in use by another process - safely skip
                    }
                }
                $totalBytes += $freedBytes
                $freedMB = [Math]::Round($freedBytes / 1MB, 1)
                Write-EngineLog -Context $Context -Level "FIX" -Message "Bereinigt in '$dir': $freedMB MB ($deleted Dateien entfernt)."
            }
        } catch {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Zugriffsfehler bei '$dir': $($_.Exception.Message)"
        }
    }

    $totalMB = [Math]::Round($totalBytes / 1MB, 1)
    if ($Context.Mode -eq "Check") {
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Temp-Dateien" -Message "Ca. $totalMB MB temporaere Dateien (>24 Std.) koennen bereinigt werden." -Action "Im Reparaturmodus bereinigen"
    } else {
        Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Temp-Dateien" -Message "$totalMB MB temporaere Dateien sicher bereinigt." -Action "Geloescht (gesperrte uebersprungen)"
    }

    # ------------------------------------------------------------------
    # Erweiterte Systembereinigung (WER & Komponentenspeicher) - v1.14.4
    # ------------------------------------------------------------------
    if ($Context.ExtendedCleanup) {
        if (-not $Context.IsAdmin) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Erweiterte Systembereinigung uebersprungen: Administratorrechte fehlen."
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Erweiterte Bereinigung" -Message "Ohne Administratorrechte nicht moeglich." -Action "Als Administrator starten"
        } else {
            Write-EngineLog -Context $Context -Level "STEP" -Message "Erweiterte Systembereinigung: WER-Berichte & Komponentenspeicher (WinSxS)..."

            # 1) Windows-Fehlerberichterstattung (WER)
            $werRoots = @(
                (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportQueue"),
                (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportArchive"),
                (Join-Path $env:LOCALAPPDATA "Microsoft\Windows\WER\ReportQueue"),
                (Join-Path $env:LOCALAPPDATA "Microsoft\Windows\WER\ReportArchive")
            )
            $werBytes = [int64]0
            $werFiles = 0
            foreach ($w in $werRoots) {
                if (-not (Test-Path -LiteralPath $w)) { continue }
                if ($Context.CancelRequested) { return }
                try {
                    $wf = @(Get-ChildItem -LiteralPath $w -File -Recurse -Force -ErrorAction SilentlyContinue)
                    if ($wf.Count -gt 0) {
                        $sum = $wf | Measure-Object -Property Length -Sum
                        if ($null -ne $sum -and $null -ne $sum.Sum) { $werBytes += [int64]$sum.Sum }
                        $werFiles += $wf.Count
                        if ($Context.Mode -eq "Repair") {
                            foreach ($f in $wf) {
                                if ($Context.CancelRequested) { return }
                                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop } catch { }
                            }
                            try {
                                Get-ChildItem -LiteralPath $w -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
                                    $inner = @(Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)
                                    if ($inner.Count -eq 0) { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
                                }
                            } catch { }
                        }
                    }
                } catch { }
            }
            $werMB = [Math]::Round($werBytes / 1MB, 1)
            if ($werFiles -gt 0) {
                if ($Context.Mode -eq "Repair") {
                    Write-EngineLog -Context $Context -Level "FIX" -Message "WER-Berichte bereinigt: $werMB MB ($werFiles Dateien)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "WER-Berichte" -Message "$werMB MB Windows-Fehlerberichte entfernt ($werFiles Dateien)." -Action "Erledigt"
                } else {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "WER-Berichte belegen $werMB MB ($werFiles Dateien)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "WER-Berichte" -Message "$werMB MB Windows-Fehlerberichte vorhanden ($werFiles Dateien)." -Action "Im Reparaturmodus bereinigen"
                }
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "WER: keine gespeicherten Fehlerberichte gefunden."
            }

            # 2) Komponentenspeicher (WinSxS) via DISM - ohne /ResetBase
            if ($Context.Mode -eq "Repair") {
                Write-EngineLog -Context $Context -Level "FIX" -Message "Bereinige Komponentenspeicher (DISM /StartComponentCleanup, ohne /ResetBase) - das dauert einige Minuten..."
                $dismRes = Invoke-NativeTool -FilePath "$env:SystemRoot\System32\Dism.exe" -Arguments "/Online /Cleanup-Image /StartComponentCleanup" -Context $Context -TimeoutSeconds 1800
                if ($dismRes.ExitCode -eq 0) {
                    Write-EngineLog -Context $Context -Level "OK" -Message "Komponentenspeicher (WinSxS) bereinigt."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Komponentenspeicher" -Message "WinSxS bereinigt (DISM /StartComponentCleanup)." -Action "Erledigt"
                } else {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "DISM StartComponentCleanup ExitCode $($dismRes.ExitCode)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Komponentenspeicher" -Message "DISM-Bereinigung mit ExitCode $($dismRes.ExitCode) beendet." -Action "Siehe Protokoll"
                }
            } else {
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Komponentenspeicher" -Message "WinSxS-Bereinigung moeglich (DISM /StartComponentCleanup)." -Action "Reparaturmodus starten"
            }
        }
    }

    # Optional: Reset Windows Update Cache (only if explicitly enabled AND in Repair mode!)
    if ($Context.ResetUpdateCache -and $Context.Mode -eq "Repair" -and $Context.IsAdmin) {
        Write-EngineLog -Context $Context -Level "STEP" -Message "Setze Windows Update-Cache zurueck (SoftwareDistribution & catroot2)..."
        $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
        $svcs = @("wuauserv", "bits", "cryptsvc")
        try {
            foreach ($s in $svcs) { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }
            Start-Sleep -Seconds 2

            $sdPath = Join-Path $env:WINDIR "SoftwareDistribution"
            if (Test-Path -LiteralPath $sdPath) {
                Rename-Item -LiteralPath $sdPath -NewName "SoftwareDistribution.old_$stamp" -ErrorAction Stop
            }
            $crPath = Join-Path $env:WINDIR "System32\catroot2"
            if (Test-Path -LiteralPath $crPath) {
                Rename-Item -LiteralPath $crPath -NewName "catroot2.old_$stamp" -ErrorAction Stop
            }
            Write-EngineLog -Context $Context -Level "FIX" -Message "Update-Cache erfolgreich umbenannt (.old_$stamp)."
            Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Update-Cache" -Message "SoftwareDistribution & catroot2 zurueckgesetzt." -Action "Backup .old_$stamp erstellt"
        } catch {
            Write-EngineLog -Context $Context -Level "ERROR" -Message "Update-Cache-Reset fehlgeschlagen: $($_.Exception.Message)"
            Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Update-Cache" -Message $_.Exception.Message -Action "Nach Neustart erneut testen"
        } finally {
            foreach ($s in @("cryptsvc", "bits", "wuauserv")) { Start-Service -Name $s -ErrorAction SilentlyContinue }
        }
    }

    if ($Context.CancelRequested) { return }

    # Speicherplatz-Detektiv (C:-Großverbraucher, rein lesend — v1.4.0)
    try {
        $sysDrive = if ($env:SystemDrive) { $env:SystemDrive } else { "C:" }
        $spaceItems = New-Object System.Collections.Generic.List[object]

        foreach ($sysFile in @("hiberfil.sys", "pagefile.sys", "swapfile.sys")) {
            $fp = Join-Path "$sysDrive\" $sysFile
            try {
                $fi = Get-Item -LiteralPath $fp -Force -ErrorAction SilentlyContinue
                if ($fi -and $fi.Length -gt 50MB) {
                    $spaceItems.Add([PSCustomObject]@{ Label = "$sysDrive\$sysFile"; SizeGB = [Math]::Round($fi.Length / 1GB, 2) })
                }
            } catch { }
        }

        $folderChecks = @(
            @{ Label = "Downloads"; Path = (Join-Path $env:USERPROFILE "Downloads") },
            @{ Label = "Windows\SoftwareDistribution\Download"; Path = (Join-Path $env:WINDIR "SoftwareDistribution\Download") },
            @{ Label = "AppData\Local\Temp"; Path = (Join-Path $env:LOCALAPPDATA "Temp") },
            @{ Label = "Papierkorb ($sysDrive)"; Path = "$sysDrive\`$Recycle.Bin" }
        )
        foreach ($fc in $folderChecks) {
            if (-not (Test-Path -LiteralPath $fc.Path)) { continue }
            try {
                $sum = (Get-ChildItem -LiteralPath $fc.Path -File -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                if ($sum -and $sum -gt 200MB) {
                    $spaceItems.Add([PSCustomObject]@{ Label = $fc.Label; SizeGB = [Math]::Round($sum / 1GB, 2) })
                }
            } catch { }
        }

        if ($spaceItems.Count -gt 0) {
            $topSpace = @($spaceItems | Sort-Object SizeGB -Descending | Select-Object -First 6)
            $spaceSummary = ($topSpace | ForEach-Object { "$($_.Label): $($_.SizeGB) GB" }) -join " | "
            Write-EngineLog -Context $Context -Level "INFO" -Message "Speicherplatz-Detektiv ($sysDrive): $spaceSummary"
            $hib = $topSpace | Where-Object { $_.Label -match "hiberfil\.sys" -and $_.SizeGB -gt 4 } | Select-Object -First 1
            if ($hib) {
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Speicher: hiberfil.sys" -Message "Ruhezustand belegt $($hib.SizeGB) GB auf $sysDrive." -Action "Falls ungenutzt: powercfg /h off"
            } else {
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Speicherplatz-Detektiv" -Message $spaceSummary -Action "Keine Aktion nötig"
            }
        }
    } catch { }

    if ($Context.CancelRequested) { return }

    # Leichen- & Reste-Finder (rein lesend — v1.4.0)
    try {
        $ghostCount = 0
        # 1. Offline/verwaiste AppX-Pakete
        $offlineAppx = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { "$($_.Status)" -match "PackageOffline|DataOffline|NotAvailable" })
        if ($offlineAppx.Count -gt 0) {
            $ghostCount += $offlineAppx.Count
            Write-EngineLog -Context $Context -Level "INFO" -Message "Reste-Finder: $($offlineAppx.Count) offline/verwaiste Store-/Xbox-Pakete:"
            foreach ($oa in ($offlineAppx | Select-Object -First 10)) {
                $loc = [string]$oa.InstallLocation
                $exists = if ($loc) { Test-Path -LiteralPath $loc } else { $false }
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> $($oa.Name) (ZielDa: $exists) [$loc]"
            }
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Reste: Offline-AppX" -Message "$($offlineAppx.Count) Store-/Xbox-Pakete auf nicht erreichbarem Laufwerk." -Action "Prüfen & ggf. Remove-AppxPackage"
        }

        # 2. Klassische Programme auf nicht existierenden Laufwerksbuchstaben
        $validDrives = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady } | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
        $orphanApps = New-Object System.Collections.Generic.List[string]
        $regUninst = @(
            "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )
        foreach ($rk in $regUninst) {
            foreach ($item in @(Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue)) {
                $loc = [string]$item.InstallLocation
                if ($item.DisplayName -and $loc -match '^([A-Za-z]):\\') {
                    $drv = $Matches[1].ToUpperInvariant()
                    if ($validDrives -notcontains $drv) {
                        $orphanApps.Add("$($item.DisplayName) ($drv`:)")
                    }
                }
            }
        }
        if ($orphanApps.Count -gt 0) {
            $uniqOrphan = @($orphanApps | Select-Object -Unique)
            $ghostCount += $uniqOrphan.Count
            $oList = ($uniqOrphan | Select-Object -First 6) -join ", "
            Write-EngineLog -Context $Context -Level "INFO" -Message "Reste-Finder: $($uniqOrphan.Count) Programm(e) auf fehlendem Laufwerk: $oList"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Reste: Tote Pfade" -Message "$($uniqOrphan.Count) Programm(e) verweisen auf fehlendes Laufwerk ($oList)." -Action "Bei Bedarf deinstallieren/bereinigen"
        }

        # 3. Versteckte/getrennte DiskDrive-Leichen im Geräte-Manager
        $ghostDisks = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { -not $_.Present -and $_.Class -eq "DiskDrive" })
        if ($ghostDisks.Count -gt 0) {
            $ghostCount += $ghostDisks.Count
            $gNames = ($ghostDisks | Select-Object -First 5 | ForEach-Object { $_.FriendlyName }) -join ", "
            Write-EngineLog -Context $Context -Level "INFO" -Message "Reste-Finder: $($ghostDisks.Count) getrennte/ausgegraute Laufwerke im Geräte-Manager: $gNames"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Reste: Geräte-Manager" -Message "$($ghostDisks.Count) getrennte Laufwerks-Einträge ($gNames)." -Action "Optional über 'Ausgeblendete Geräte anzeigen' entfernen"
        }

        if ($ghostCount -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Reste-Finder: Keine verwaisten Apps oder Laufwerksleichen gefunden."
        }
    } catch { }
}

# ----------------------------------------------------------------------------
# Registry-Reste (v1.14.4) - bewusst konservativ, niemals automatisch loeschen
# ----------------------------------------------------------------------------
function Get-RegTargetPath {
    param([string]$Command)
    if (-not $Command) { return "" }
    $c = ([string]$Command).Trim()
    if (-not $c) { return "" }
    try { $c = [System.Environment]::ExpandEnvironmentVariables($c) } catch { }
    if ($c.StartsWith('"')) {
        $end = $c.IndexOf('"', 1)
        if ($end -gt 1) { return $c.Substring(1, $end - 1).Trim() }
        return ""
    }
    $m = [regex]::Match($c, '(?i)^(.+?\.(exe|com|bat|cmd|vbs|ps1|scr|dll))(\s|,|$)')
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    $first = ($c -split '\s+')[0]
    return $first.Trim()
}

function Test-SafeRegistryFixTarget {
    param([string]$Target)
    if (-not $Target) { return $false }
    if ($Target -match '^(\\\\|\\\?)') { return $false }
    if ($Target -notmatch '^[A-Za-z]:\\') { return $false }
    # Windows-/System-Pfade niemals automatisch anfassen
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\').ToLowerInvariant()
    if ($sysRoot -and $Target.ToLowerInvariant().StartsWith($sysRoot + "\")) { return $false }
    $allowed = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA)
    foreach ($a in $allowed) {
        if (-not $a) { continue }
        $al = ([string]$a).TrimEnd('\').ToLowerInvariant()
        if ($al -and $Target.ToLowerInvariant().StartsWith($al + "\")) { return $true }
    }
    return $false
}

function Invoke-ModuleRegistryHygiene {
    param([hashtable]$Context)
    $mod = "Registry-Reste"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Pruefe Registry auf tote Autostart- und Uninstall-Eintraege (konservativ)..."

    $stamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
    $backupDir = ""
    if ($Context.ReportDir) { $backupDir = Join-Path $Context.ReportDir "Registry_Backups" }

    $canFix = ($Context.Mode -eq "Repair" -and $Context.IsAdmin)
    if ($Context.Mode -eq "Repair" -and -not $Context.IsAdmin) {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Registry-Bereinigung uebersprungen: keine Administratorrechte (nur Analyse)."
        $canFix = $false
    }

    $reportLines = New-Object System.Collections.Generic.List[string]
    $reportLines.Add("Registry-Reste Bericht - $stamp - Modus: $($Context.Mode) - Admin: $($Context.IsAdmin)")
    $deadRun = 0
    $deadUninst = 0
    $fixedRun = 0
    $fixedUninst = 0
    $backedUp = @{}

    # ---------------- 1) Autostart-Eintraege (Run / RunOnce) ----------------
    $runKeys = @(
        [PSCustomObject]@{ PS = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run";         Reg = "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" },
        [PSCustomObject]@{ PS = "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce";     Reg = "HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce" },
        [PSCustomObject]@{ PS = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run";         Reg = "HKLM\Software\Microsoft\Windows\CurrentVersion\Run" },
        [PSCustomObject]@{ PS = "HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce";     Reg = "HKLM\Software\Microsoft\Windows\CurrentVersion\RunOnce" },
        [PSCustomObject]@{ PS = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Reg = "HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run" }
    )

    foreach ($rk in $runKeys) {
        if ($Context.CancelRequested) { return }
        if (-not (Test-Path -LiteralPath $rk.PS)) { continue }
        $props = $null
        try { $props = Get-ItemProperty -Path $rk.PS -ErrorAction Stop } catch { continue }
        if (-not $props) { continue }
        $names = @($props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $_.Name })
        foreach ($n in $names) {
            if ($Context.CancelRequested) { return }
            $cmd = ""
            try { $cmd = [string]$props.$n } catch { continue }
            if (-not $cmd) { continue }
            $target = Get-RegTargetPath -Command $cmd
            if (-not $target) { continue }
            # Systemwerkzeuge / PATH-basierte Aufrufe nie bewerten
            if ($target -notmatch '^[A-Za-z]:\\') { continue }
            if (Test-Path -LiteralPath $target) { continue }

            $deadRun++
            $safe = Test-SafeRegistryFixTarget -Target $target
            $line = "AUTOSTART toter Eintrag: [$($rk.Reg)] '$n' -> '$target' (sicher entfernbar: $safe)"
            $reportLines.Add($line)
            Write-EngineLog -Context $Context -Level "WARN" -Message "Registry: toter Autostart-Eintrag '$n' in $($rk.Reg) (Ziel fehlt: $target)"

            if ($canFix -and $safe) {
                if (-not $backedUp.ContainsKey($rk.Reg)) {
                    if ($backupDir) {
                        try {
                            if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
                            $bk = Join-Path $backupDir ("Run_" + ($rk.Reg -replace '[\\:]', '_') + "_" + $stamp + ".reg")
                            $null = & "$env:SystemRoot\System32\reg.exe" export $rk.Reg $bk /y 2>&1
                            if (Test-Path -LiteralPath $bk) {
                                $backedUp[$rk.Reg] = $bk
                                Write-EngineLog -Context $Context -Level "INFO" -Message "Backup erstellt: $bk"
                            }
                        } catch { }
                    }
                }
                try {
                    Remove-ItemProperty -Path $rk.PS -Name $n -Force -ErrorAction Stop
                    $fixedRun++
                    $reportLines.Add("  -> ENTFERNT (Backup: $($backedUp[$rk.Reg]))")
                    Write-EngineLog -Context $Context -Level "FIX" -Message "Toter Autostart-Eintrag '$n' entfernt (Backup vorhanden)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Autostart" -Message "Toter Eintrag '$n' entfernt (Ziel fehlte: $target)." -Action "Backup unter Reports\Registry_Backups"
                } catch {
                    $reportLines.Add("  -> ENTFERNEN FEHLGESCHLAGEN: $($_.Exception.Message)")
                    Write-EngineLog -Context $Context -Level "WARN" -Message "Eintrag '$n' konnte nicht entfernt werden: $($_.Exception.Message)"
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Autostart" -Message "Toter Eintrag '$n' blieb erhalten (Zugriff verweigert)." -Action "Manuell pruefen"
                }
            } else {
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Autostart" -Message "Toter Eintrag '$n' ($($rk.Reg)) - Ziel fehlt: $target" -Action $(if ($safe) { "Reparaturmodus entfernt ihn sicher (mit .reg-Backup)" } else { "Nur pruefen - kein automatisches Loeschen" })
            }
        }
    }

    if ($Context.CancelRequested) { return }

    # ---------------- 2) Uninstall-Eintraege (Programmliste) ----------------
    $uninstRoots = @(
        [PSCustomObject]@{ PS = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall";         Reg = "HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall" },
        [PSCustomObject]@{ PS = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"; Reg = "HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" },
        [PSCustomObject]@{ PS = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall";         Reg = "HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall" }
    )
    # Never auto-clean: Windows-Updates, Runtimes, Systemkomponenten
    $protectPattern = "(?i)^(update for|security update|hotfix|kb\d+|microsoft visual c\+\+|microsoft \.net|microsoft edge|microsoft onedrive|microsoft windows|windows |microsoft corporation|webview2|microsoft store|microsoft xbox)"

    foreach ($root in $uninstRoots) {
        if ($Context.CancelRequested) { return }
        if (-not (Test-Path -LiteralPath $root.PS)) { continue }
        $subKeys = @()
        try { $subKeys = @(Get-ChildItem -LiteralPath $root.PS -ErrorAction Stop) } catch { continue }
        foreach ($sk in $subKeys) {
            if ($Context.CancelRequested) { return }
            $kv = $null
            try { $kv = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction Stop } catch { continue }
            if (-not $kv) { continue }
            $dn = ""
            try { $dn = ([string]$kv.DisplayName).Trim() } catch { }
            if (-not $dn) { continue }
            if ($dn -match $protectPattern) { continue }
            $sysComp = 0
            try { if ($null -ne $kv.SystemComponent) { $sysComp = [int]$kv.SystemComponent } } catch { }
            if ($sysComp -eq 1) { continue }
            $hasParent = $false
            try { if ([string]$kv.ParentKeyName) { $hasParent = $true } } catch { }
            if ($hasParent) { continue }

            $loc = ""
            $un = ""
            $icon = ""
            try { if ($kv.PSObject.Properties["InstallLocation"]) { $loc = ([string]$kv.InstallLocation).Trim().Trim('"').TrimEnd('\') } } catch { }
            try { if ($kv.PSObject.Properties["UninstallString"]) { $un = ([string]$kv.UninstallString).Trim() } } catch { }
            try { if ($kv.PSObject.Properties["DisplayIcon"]) { $icon = ([string]$kv.DisplayIcon).Trim() } } catch { }

            $evidence = ""
            $evidencePath = ""
            # a) InstallLocation vorhanden, aber Ordner weg
            if ($loc -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $loc)) {
                $evidence = "InstallLocation fehlt"
                $evidencePath = $loc
            } elseif (-not $loc) {
                # b) nur UninstallString vorhanden und dessen Programm weg
                $ut = Get-RegTargetPath -Command $un
                if ($ut -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $ut)) {
                    $evidence = "Deinstallations-Programm fehlt"
                    $evidencePath = $ut
                }
            }
            if (-not $evidence) { continue }

            $deadUninst++
            $safe = Test-SafeRegistryFixTarget -Target $evidencePath
            if (-not $safe -and $evidencePath -match '^[A-Za-z]:\\' -and $null -ne $env:ProgramData -and $evidencePath.ToLowerInvariant().StartsWith(([string]$env:ProgramData).TrimEnd('\').ToLowerInvariant() + "\")) { $safe = $true }
            $line = "UNINSTALL toter Eintrag: '$dn' [$($root.Reg)\$($sk.PSChildName)] (${evidence}: $evidencePath) (sicher entfernbar: $safe)"
            $reportLines.Add($line)
            Write-EngineLog -Context $Context -Level "WARN" -Message "Registry: toter Programmeintrag '$dn' (${evidence}: $evidencePath)"

            if ($canFix -and $safe) {
                if ($backupDir) {
                    try {
                        if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
                        $bk = Join-Path $backupDir ("Uninstall_" + ($dn -replace '[^A-Za-z0-9._-]', '_') + "_" + $stamp + ".reg")
                        $null = & "$env:SystemRoot\System32\reg.exe" export ($root.Reg + "\" + $sk.PSChildName) $bk /y 2>&1
                        if (Test-Path -LiteralPath $bk) { Write-EngineLog -Context $Context -Level "INFO" -Message "Backup erstellt: $bk" }
                    } catch { }
                }
                try {
                    Remove-Item -LiteralPath $sk.PSPath -Recurse -Force -ErrorAction Stop
                    $fixedUninst++
                    $reportLines.Add("  -> ENTFERNT (Key: $($root.Reg)\$($sk.PSChildName))")
                    Write-EngineLog -Context $Context -Level "FIX" -Message "Toter Programmeintrag '$dn' entfernt (Backup vorhanden)."
                    Add-EngineFinding -Context $Context -Module $mod -Status "Repariert" -Area "Programmliste" -Message "Toter Eintrag '$dn' entfernt ($evidence)." -Action "Backup unter Reports\Registry_Backups"
                } catch {
                    $reportLines.Add("  -> ENTFERNEN FEHLGESCHLAGEN: $($_.Exception.Message)")
                    Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Programmliste" -Message "Toter Eintrag '$dn' blieb erhalten (Zugriff verweigert)." -Action "Manuell pruefen"
                }
            } else {
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Programmliste" -Message "Toter Eintrag '$dn' ($evidence)." -Action $(if ($safe) { "Reparaturmodus entfernt ihn sicher (mit .reg-Backup)" } else { "Nur pruefen - manuell entfernen" })
            }
        }
    }

    # ---------------- 3) Zusammenfassung -----------------------------------
    if ($Context.CancelRequested) { return }
    $totalDead = $deadRun + $deadUninst
    if ($totalDead -eq 0) {
        Write-EngineLog -Context $Context -Level "OK" -Message "Registry: keine toten Autostart- oder Programmeintraege gefunden."
        Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Registry-Reste" -Message "Keine toten Registry-Eintraege gefunden (Run/RunOnce & Uninstall geprueft)." -Action "Keine noetig"
    } else {
        $msg = "$totalDead tote Eintraege: $deadRun Autostart, $deadUninst Programmliste."
        if ($fixedRun + $fixedUninst -gt 0) { $msg = $msg + " Entfernt: $($fixedRun + $fixedUninst) (mit .reg-Backup)." }
        Write-EngineLog -Context $Context -Level "INFO" -Message "Registry-Zusammenfassung: $msg"
        Add-EngineFinding -Context $Context -Module $mod -Status $(if (($fixedRun + $fixedUninst) -gt 0) { "Repariert" } else { "Hinweis" }) -Area "Registry-Reste" -Message $msg -Action $(if ($canFix) { "Details im Bericht" } else { "Reparaturmodus starten" })
    }

    # Bericht schreiben (nur lesbar, keine Registry-Aenderung)
    try {
        if ($Context.ReportDir) {
            if (-not (Test-Path -LiteralPath $Context.ReportDir)) { New-Item -ItemType Directory -Path $Context.ReportDir -Force | Out-Null }
            $rp = Join-Path $Context.ReportDir "Registry_Reste_$stamp.txt"
            [System.IO.File]::WriteAllLines($rp, $reportLines.ToArray(), [System.Text.Encoding]::UTF8)
            Write-EngineLog -Context $Context -Level "INFO" -Message "Registry-Bericht gespeichert: $rp"
        }
    } catch { }
}

function Invoke-ModuleHardwareGaming {
    param([hashtable]$Context)
    $mod = "Hardware, GPU & Gaming"
    Write-EngineLog -Context $Context -Level "STEP" -Message "Prüfe Grafikkarte(n), BIOS/UEFI, RAM, Runtimes & Autostart..."

    # ------------------------------------------------------------------
    # 1. Grafikkarte(n) (GPU) inkl. realem VRAM (>4 GB via Registry)
    # ------------------------------------------------------------------
    $virtualGpuPat = "usbmmidd|amyuni|parsec|spacedesk|virtual display|indirectdisplay|citrix|vmware|virtualbox|basic display|basic render"
    $vramByName = @{}
    try {
        $dispKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        $subKeys = @(Get-ChildItem -Path $dispKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })
        foreach ($sk in $subKeys) {
            $props = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
            if (-not $props) { continue }
            $desc = ""
            if ($props.PSObject.Properties["DriverDesc"] -and $props.DriverDesc) {
                $desc = $props.DriverDesc.ToString().Trim()
            }
            if (-not $desc) { continue }
            $qwBytes = [int64]0
            if ($props.PSObject.Properties["HardwareInformation.qwMemorySize"] -and $props."HardwareInformation.qwMemorySize") {
                try {
                    $rawVal = $props."HardwareInformation.qwMemorySize"
                    if ($rawVal -is [byte[]]) {
                        $qwBytes = [BitConverter]::ToInt64($rawVal, 0)
                    } else {
                        $qwBytes = [int64]$rawVal
                    }
                } catch {}
            }
            if ($qwBytes -gt 0 -and -not $vramByName.ContainsKey($desc)) {
                $vramByName[$desc] = [Math]::Round($qwBytes / 1GB, 1)
            }
        }
    } catch {}

    # Optional live GPU telemetry via nvidia-smi
    $nvInfo = @{}
    try {
        $nvSmi = Get-Command -Name "nvidia-smi.exe" -ErrorAction SilentlyContinue
        if ($nvSmi -and $nvSmi.Source) {
            $nvRes = Invoke-NativeTool -FilePath $nvSmi.Source -Arguments "--query-gpu=name,temperature.gpu,memory.used,memory.total,driver_version --format=csv,noheader,nounits" -Context $Context -TimeoutSeconds 15
            if ($nvRes.ExitCode -eq 0) {
                foreach ($line in $nvRes.Lines) {
                    $parts = $line -split ","
                    if ($parts.Count -ge 4) {
                        $gName = $parts[0].Trim()
                        $nvInfo[$gName] = "Temp: $($parts[1].Trim())°C, VRAM belegt: $($parts[2].Trim())/$($parts[3].Trim()) MiB"
                    }
                }
            }
        }
    } catch {}

    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        $physGpuCount = 0
        $physGpus = @()
        foreach ($gpu in $gpus) {
            $gName = if ($gpu.Name) { $gpu.Name.Trim() } else { "Unbekannte GPU" }
            $isVirt = ($gName -match $virtualGpuPat) -or ($gpu.AdapterCompatibility -and $gpu.AdapterCompatibility -match $virtualGpuPat)
            $gVer = if ($gpu.DriverVersion) { $gpu.DriverVersion } else { "-" }
            $gDateStr = "unbekannt"
            $ageDays = -1
            if ($gpu.DriverDate) {
                $gDateStr = $gpu.DriverDate.ToString("dd.MM.yyyy")
                $ageDays = [int][Math]::Floor(((Get-Date) - $gpu.DriverDate).TotalDays)
            }

            if ($isVirt) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "Virtueller Display-Adapter: $gName (v.$gVer, $gDateStr)"
                continue
            }

            $physGpuCount++
            $vramGB = 0
            if ($vramByName.ContainsKey($gName)) {
                $vramGB = $vramByName[$gName]
            } elseif ($gpu.AdapterRAM -and $gpu.AdapterRAM -gt 0) {
                $vramGB = [Math]::Round([double]$gpu.AdapterRAM / 1GB, 1)
            }
            $errCode = if ($gpu.PSObject.Properties["ConfigManagerErrorCode"] -and $null -ne $gpu.ConfigManagerErrorCode) { [int]$gpu.ConfigManagerErrorCode } else { 0 }
            $physGpus += [PSCustomObject]@{ Name = $gName; VramGB = $vramGB; ErrorCode = $errCode }
            $vramTxt = if ($vramGB -gt 0) { "${vramGB} GB VRAM" } else { "VRAM k. A." }

            $teleTxt = ""
            foreach ($k in $nvInfo.Keys) {
                if ($gName -like "*$k*" -or $k -like "*$gName*") {
                    $teleTxt = " | $($nvInfo[$k])"
                    break
                }
            }

            $vendorApp = "Hersteller-Treibertool"
            if ($gName -match "NVIDIA|GeForce|RTX|GTX|Quadro") { $vendorApp = "NVIDIA App" }
            elseif ($gName -match "AMD|Radeon") { $vendorApp = "AMD Software: Adrenalin Edition" }
            elseif ($gName -match "Intel|Arc|Iris|UHD") { $vendorApp = "Intel Driver & Support Assistant" }

            $ageTxt = if ($ageDays -ge 0) { "$ageDays Tage alt" } else { "Alter unbekannt" }
            $detail = "$gName ($vramTxt) | Treiber: $gVer ($gDateStr, $ageTxt)$teleTxt"

            if ($errCode -ne 0) {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "GPU-Problem: $detail (Code $errCode)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "GPU: $gName" -Message "Fehlercode $errCode | $detail" -Action "Treiber über $vendorApp neu installieren"
            } elseif ($ageDays -gt 180) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "GPU-Treiber älter als 6 Monate: $detail"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "GPU: $gName" -Message "$detail" -Action "Optional Update über $vendorApp prüfen"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "GPU OK: $detail"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "GPU: $gName" -Message "$detail" -Action "Aktuell über $vendorApp halten"
            }
        }
        if ($physGpuCount -eq 0) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Keine physische Grafikkarte eindeutig erkannt."
        }

        # Dual-GPU- / Laptop-Optimus-Check (v1.8.0: erkennt iGPU + dGPU & auf Energiesparen festgenagelte Apps)
        if ($physGpus.Count -ge 2) {
            $dGpus = @($physGpus | Where-Object { $_.Name -match "NVIDIA|GeForce|RTX|GTX|Radeon RX|Quadro" -or $_.VramGB -ge 4 })
            $iGpus = @($physGpus | Where-Object { $dGpus -notcontains $_ -and ($_.Name -match "Intel.*(UHD|Iris|HD|Graphics)|AMD Radeon\(TM\) Graphics|Vega|\b[678]\d0M\b" -or $_.VramGB -lt 2) })
            if ($dGpus.Count -gt 0 -and $iGpus.Count -gt 0) {
                $dNames = ($dGpus | ForEach-Object { $_.Name }) -join ", "
                $iNames = ($iGpus | ForEach-Object { $_.Name }) -join ", "
                Write-EngineLog -Context $Context -Level "INFO" -Message "Dual-GPU erkannt: Onboard ($iNames) + Dediziert ($dNames)."

                # 1) Prüfe, ob eine dGPU deaktiviert/fehlerhaft ist
                foreach ($dg in $dGpus) {
                    if ($dg.ErrorCode -ne 0) {
                        Write-EngineLog -Context $Context -Level "ERROR" -Message "Dual-GPU-Problem: '$($dg.Name)' meldet Code $($dg.ErrorCode) — System nutzt möglicherweise nur die Onboard-Grafik!"
                        Add-EngineFinding -Context $Context -Module $mod -Status "Fehler" -Area "Dual-GPU / MUX" -Message "'$($dg.Name)' nicht aktiv (Code $($dg.ErrorCode)) — Fallback auf Onboard ($iNames)." -Action "Treiber/Geräte-Manager & Hersteller-Tool (dGPU/Standard statt Eco) prüfen"
                    }
                }

                # 2) Prüfe Apps, die in Windows explizit auf 'Energiesparen' (GpuPreference=1) stehen
                try {
                    $gpuPrefKey = "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences"
                    if (Test-Path -LiteralPath $gpuPrefKey) {
                        $prefProps = Get-ItemProperty -LiteralPath $gpuPrefKey -ErrorAction SilentlyContinue
                        $ecoApps = @()
                        if ($prefProps) {
                            foreach ($pp in $prefProps.PSObject.Properties) {
                                if ($pp.Name -match "^PS") { continue }
                                if ([string]$pp.Value -match "GpuPreference=1\b") {
                                    $appExe = [System.IO.Path]::GetFileName($pp.Name)
                                    # System-/Treiber-Hintergrunddienste ignorieren (kein Spiel/Nutzerprogramm)
                                    if ($appExe -match "^(NVDisplay\.Container|nvcontainer|igfx|AMDRSServ|RadeonSoftware)\.exe$") { continue }
                                    $ecoApps += $appExe
                                }
                            }
                        }
                        if ($ecoApps.Count -gt 0) {
                            $ecoList = ($ecoApps | Select-Object -Unique | Select-Object -First 8) -join ", "
                            Write-EngineLog -Context $Context -Level "WARN" -Message "Dual-GPU-Hinweis: $($ecoApps.Count) App(s) sind fest auf Onboard/Energiesparen eingestellt: $ecoList"
                            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Dual-GPU / App-Zuordnung" -Message "Auf Onboard-GPU (Energiesparen) fixiert: $ecoList" -Action "Win+I -> System -> Bildschirm -> Grafik -> 'Hohe Leistung' wählen"
                        }
                    }
                } catch { }

                # 3) Prüfe, ob ein Laptop gerade auf Akku läuft (BatteryStatus 1 = discharging)
                try {
                    $bats = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
                    if ($bats.Count -gt 0) {
                        $onBattery = @($bats | Where-Object { $_.PSObject.Properties["BatteryStatus"] -and [int]$_.BatteryStatus -eq 1 }).Count -gt 0
                        if ($onBattery) {
                            Write-EngineLog -Context $Context -Level "WARN" -Message "Laptop läuft im Akkubetrieb — dedizierte GPU ($dNames) wird oft gedrosselt oder umgangen."
                            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Dual-GPU / Netzteil" -Message "Laptop läuft auf Akku — Gaming-Leistung/dGPU ggf. stark gedrosselt." -Action "Zum Zocken Netzteil anschließen; ggf. MUX-Switch auf 'dGPU' stellen"
                        } else {
                            Write-EngineLog -Context $Context -Level "INFO" -Message "Dual-GPU-Tipp (Laptop): Falls ein Spiel trotzdem die Onboard-GPU nutzt -> Win+I -> Grafik -> 'Hohe Leistung' oder im Hersteller-Tool/BIOS auf 'dGPU / MUX-Switch' stellen."
                        }
                    }
                } catch { }
            }
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "GPU-Abfrage fehlgeschlagen: $($_.Exception.Message)"
    }

    if ($Context.CancelRequested) { return }

    # ------------------------------------------------------------------
    # 2. Mainboard, BIOS/UEFI, Secure Boot, TPM 2.0 & RAM-Takt
    # ------------------------------------------------------------------
    try {
        $board = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop | Select-Object -First 1
        $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop | Select-Object -First 1
        $boardTxt = if ($board) { "$($board.Manufacturer) $($board.Product)".Trim() } else { "Unbekannt" }
        $biosVer = if ($bios -and $bios.SMBIOSBIOSVersion) { $bios.SMBIOSBIOSVersion.Trim() } else { "-" }
        $biosDateStr = "unbekannt"
        $biosAgeDays = -1
        if ($bios -and $bios.ReleaseDate) {
            $biosDateStr = $bios.ReleaseDate.ToString("dd.MM.yyyy")
            $biosAgeDays = [int][Math]::Floor(((Get-Date) - $bios.ReleaseDate).TotalDays)
        }
        $biosMsg = "Board: $boardTxt | BIOS: $biosVer ($biosDateStr)"
        if ($biosAgeDays -gt 730) {
            Write-EngineLog -Context $Context -Level "INFO" -Message "$biosMsg (älter als 2 Jahre)"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Mainboard & BIOS" -Message "$biosMsg — über 2 Jahre alt." -Action "Nur bei Bedarf/Sicherheitsfix auf Herstellerseite prüfen"
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message $biosMsg
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Mainboard & BIOS" -Message $biosMsg -Action "Keine nötig"
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Mainboard/BIOS nicht lesbar: $($_.Exception.Message)"
    }

    # Secure Boot & TPM 2.0
    $sbText = "Nicht prüfbar"
    try {
        $sb = Confirm-SecureBootUEFI -ErrorAction Stop
        $sbText = if ($sb) { "Aktiviert" } else { "Deaktiviert" }
    } catch {
        $sbText = "Nicht verfügbar / Legacy / keine Berechtigung"
    }

    $tpmText = "Nicht prüfbar"
    try {
        $tpm = Get-Tpm -ErrorAction Stop
        if ($tpm.TpmPresent -and $tpm.TpmReady) {
            $tpmText = "Bereit (TPM aktiv)"
        } elseif ($tpm.TpmPresent) {
            $tpmText = "Vorhanden, aber nicht bereit"
        } else {
            $tpmText = "Nicht erkannt"
        }
    } catch {}

    if ($sbText -eq "Aktiviert" -and $tpmText -like "Bereit*") {
        Write-EngineLog -Context $Context -Level "OK" -Message "Secure Boot: $sbText | TPM: $tpmText"
        Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "UEFI / Sicherheit" -Message "Secure Boot: $sbText | TPM: $tpmText" -Action "Keine nötig"
    } else {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Secure Boot: $sbText | TPM: $tpmText"
        Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "UEFI / Sicherheit" -Message "Secure Boot: $sbText | TPM: $tpmText" -Action "Für Anti-Cheat/Win11 im BIOS prüfen"
    }

    # RAM modules & configured speed (helps spot disabled XMP/EXPO!)
    try {
        $sticks = @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction Stop)
        if ($sticks.Count -gt 0) {
            $totalGB = [Math]::Round((($sticks | Measure-Object -Property Capacity -Sum).Sum) / 1GB, 0)
            $speeds = @($sticks | Where-Object { $_.ConfiguredClockSpeed } | Select-Object -ExpandProperty ConfiguredClockSpeed -Unique)
            $speedTxt = if ($speeds.Count -gt 0) { ($speeds -join "/") + " MT/s" } else { "Takt k. A." }
            $typeMap = @{ 24 = "DDR3"; 26 = "DDR4"; 34 = "DDR5" }
            $memType = ""
            if ($sticks[0].PSObject.Properties["SMBIOSMemoryType"] -and $typeMap.ContainsKey([int]$sticks[0].SMBIOSMemoryType)) {
                $memType = $typeMap[[int]$sticks[0].SMBIOSMemoryType] + " "
            }
            $ramSummary = "$($sticks.Count)x Riegel, ${totalGB} GB ${memType}@ $speedTxt"
            Write-EngineLog -Context $Context -Level "OK" -Message "RAM-Konfiguration: $ramSummary"
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Arbeitsspeicher" -Message "$ramSummary" -Action "Für Stabilitätstest: mdsched.exe (Schnellzugriff)"
        }
    } catch {}

    if ($Context.CancelRequested) { return }

    # ------------------------------------------------------------------
    # 3. Gaming- & System-Runtimes (VC++, .NET, DirectX, Gaming Services)
    # ------------------------------------------------------------------
    try {
        $uninstallPaths = @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )
        $apps = @()
        foreach ($up in $uninstallPaths) {
            $apps += @(Get-ItemProperty -Path $up -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties["DisplayName"] -and $_.DisplayName })
        }
        $vcX64 = @($apps | Where-Object { $_.DisplayName -match "Microsoft Visual C\+\+ (2015-2022|2015-2019|v14).*x64" })
        $vcX86 = @($apps | Where-Object { $_.DisplayName -match "Microsoft Visual C\+\+ (2015-2022|2015-2019|v14).*x86" })

        if ($vcX64.Count -gt 0 -and $vcX86.Count -gt 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Visual C++ 2015-2022 Runtimes vorhanden (x64 & x86)."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Visual C++ Runtimes" -Message "Beide aktuellen Pakete (x64 & x86) sind installiert." -Action "Keine nötig"
        } else {
            $missing = @()
            if ($vcX64.Count -eq 0) { $missing += "x64" }
            if ($vcX86.Count -eq 0) { $missing += "x86" }
            Write-EngineLog -Context $Context -Level "WARN" -Message "Visual C++ 2015-2022 Runtime fehlt: $($missing -join ', ')"
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Visual C++ Runtimes" -Message "Fehlende Architektur: $($missing -join ', ')." -Action "winget install Microsoft.VCRedist.2015+.x64 / .x86"
        }
    } catch {}

    # DirectX & .NET Framework
    try {
        $dxKey = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\DirectX" -ErrorAction SilentlyContinue
        $dxVer = if ($dxKey -and $dxKey.PSObject.Properties["Version"]) { $dxKey.Version } else { "unbekannt" }
        $netKey = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" -ErrorAction SilentlyContinue
        $netRel = if ($netKey -and $netKey.PSObject.Properties["Release"]) { [int]$netKey.Release } else { 0 }
        $netTxt = if ($netRel -ge 533320) { "4.8.1" } elseif ($netRel -ge 528040) { "4.8" } elseif ($netRel -gt 0) { "4.x (Release $netRel)" } else { "nicht erkannt" }
        Write-EngineLog -Context $Context -Level "INFO" -Message "DirectX-Version: $dxVer | .NET Framework: $netTxt"
    } catch {}

    # Xbox / Gaming Services (only check if installed)
    foreach ($gsName in @("GamingServices", "GamingServicesNet")) {
        $gs = Get-Service -Name $gsName -ErrorAction SilentlyContinue
        if ($gs) {
            if ($gs.Status -eq "Running") {
                Write-EngineLog -Context $Context -Level "OK" -Message "Gaming-Dienst läuft: $gsName"
            } else {
                Write-EngineLog -Context $Context -Level "INFO" -Message "Gaming-Dienst installiert, Status: $($gs.Status) ($gsName)"
            }
        }
    }

    # ------------------------------------------------------------------
    # 4. Autostart-Check (Registry + Startup-Ordner inkl. StartupApproved Aktiv-Status!)
    # ------------------------------------------------------------------
    try {
        $activeStartup = New-Object System.Collections.Generic.List[string]
        $disabledStartup = New-Object System.Collections.Generic.List[string]

        function Test-StartupEntryEnabled {
            param([string]$ApprovedPath, [string]$EntryName)
            if (-not $ApprovedPath -or -not (Test-Path -LiteralPath $ApprovedPath)) { return $true }
            try {
                $ap = Get-ItemProperty -LiteralPath $ApprovedPath -Name $EntryName -ErrorAction SilentlyContinue
                if ($null -eq $ap) { return $true }
                $bytes = $ap.$EntryName
                if ($null -eq $bytes -or $bytes.Length -eq 0) { return $true }
                # Windows Task-Manager: ungerades erstes Byte (z.B. 0x03, 0x01) = Deaktiviert; gerade (0x02, 0x06) = Aktiv
                return (($bytes[0] -band 1) -eq 0)
            } catch {
                return $true
            }
        }

        $regRuns = @(
            @{ Label = "HKCU";   Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run";            Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" },
            @{ Label = "HKLM";   Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run";            Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" },
            @{ Label = "HKLM32"; Path = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32" }
        )
        $skipProps = @("PSPath", "PSParentPath", "PSChildName", "PSDrive", "PSProvider")
        foreach ($rr in $regRuns) {
            if (Test-Path -LiteralPath $rr.Path) {
                $props = Get-ItemProperty -LiteralPath $rr.Path -ErrorAction SilentlyContinue
                if ($props) {
                    foreach ($p in $props.PSObject.Properties) {
                        if ($skipProps -contains $p.Name -or $p.Name -eq "(default)") { continue }
                        $isOn = Test-StartupEntryEnabled -ApprovedPath $rr.Approved -EntryName $p.Name
                        if ($isOn) { $activeStartup.Add("[$($rr.Label)] $($p.Name)") }
                        else { $disabledStartup.Add("[$($rr.Label)] $($p.Name)") }
                    }
                }
            }
        }
        $startupDirs = @(
            @{ Path = [Environment]::GetFolderPath("Startup");       Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder" },
            @{ Path = [Environment]::GetFolderPath("CommonStartup"); Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder" }
        )
        foreach ($sd in $startupDirs) {
            if ($sd.Path -and (Test-Path -LiteralPath $sd.Path)) {
                $files = @(Get-ChildItem -LiteralPath $sd.Path -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "desktop.ini" })
                foreach ($f in $files) {
                    $isOn = Test-StartupEntryEnabled -ApprovedPath $sd.Approved -EntryName $f.Name
                    if ($isOn) { $activeStartup.Add("[Ordner] $($f.Name)") }
                    else { $disabledStartup.Add("[Ordner] $($f.Name)") }
                }
            }
        }

        $totalStartup = $activeStartup.Count + $disabledStartup.Count
        if ($totalStartup -eq 0) {
            Write-EngineLog -Context $Context -Level "OK" -Message "Autostart: Keine zusätzlichen Einträge gefunden."
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Autostart" -Message "Keine zusätzlichen Autostart-Einträge." -Action "Keine nötig"
        } elseif ($activeStartup.Count -gt 15) {
            Write-EngineLog -Context $Context -Level "WARN" -Message "Autostart: $($activeStartup.Count) AKTIV / $($disabledStartup.Count) deaktiviert (über 15 aktive Einträge können den Boot verlängern):"
            foreach ($si in ($activeStartup | Select-Object -First 20)) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> [AKTIV] $si"
            }
            Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Autostart" -Message "$($activeStartup.Count) aktiv, $($disabledStartup.Count) deaktiviert." -Action "Task-Manager -> Autostart prüfen"
        } else {
            Write-EngineLog -Context $Context -Level "OK" -Message "Autostart: $($activeStartup.Count) aktiv, $($disabledStartup.Count) deaktiviert (sauber!)."
            foreach ($si in $activeStartup) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "  -> [AKTIV] $si"
            }
            foreach ($di in ($disabledStartup | Select-Object -First 15)) {
                Write-EngineLog -Context $Context -Level "DEBUG" -Message "  -> [aus] $di"
            }
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Autostart" -Message "$($activeStartup.Count) aktiv, $($disabledStartup.Count) deaktiviert." -Action "Keine nötig"
        }
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Autostart-Prüfung fehlgeschlagen: $($_.Exception.Message)"
    }

    # ------------------------------------------------------------------
    # 5. Gaming-Settings-Check (Energieplan, Game Mode, HAGS, XMP/EXPO — v1.4.0)
    # ------------------------------------------------------------------
    try {
        # Energieplan
        $pwrOut = (& powercfg.exe /getactivescheme 2>&1) -join " "
        if ($pwrOut -match "\((.+?)\)") {
            $planName = $Matches[1].Trim()
            if ($planName -match "Energiespar|Power saver") {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Energieplan: '$planName' (kann Gaming-Leistung drosseln!)"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Energieplan" -Message "Aktiver Plan: $planName" -Action "Auf 'Ausbalanciert' oder 'Höchstleistung' stellen"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "Energieplan: $planName"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Energieplan" -Message "Aktiv: $planName" -Action "Keine nötig"
            }
        }

        # Spielmodus (Game Mode)
        $gbKey = "HKCU:\Software\Microsoft\GameBar"
        $gmState = "Standard (Aktiv)"
        if (Test-Path -LiteralPath $gbKey) {
            $gb = Get-ItemProperty -LiteralPath $gbKey -ErrorAction SilentlyContinue
            if ($null -ne $gb.AutoGameModeEnabled -and [int]$gb.AutoGameModeEnabled -eq 0) {
                $gmState = "Deaktiviert"
            } elseif ($null -ne $gb.AllowAutoGameMode -and [int]$gb.AllowAutoGameMode -eq 0) {
                $gmState = "Deaktiviert"
            }
        }
        Write-EngineLog -Context $Context -Level "INFO" -Message "Windows-Spielmodus: $gmState"

        # HAGS (Hardware-accelerated GPU Scheduling)
        $hagsKey = "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"
        if (Test-Path -LiteralPath $hagsKey) {
            $hd = Get-ItemProperty -LiteralPath $hagsKey -Name "HwSchMode" -ErrorAction SilentlyContinue
            if ($null -ne $hd -and $null -ne $hd.HwSchMode) {
                $hagsText = if ([int]$hd.HwSchMode -eq 2) { "Aktiv" } else { "Aus" }
                Write-EngineLog -Context $Context -Level "INFO" -Message "Hardwarebeschleunigte GPU-Planung (HAGS): $hagsText"
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Gaming-Settings" -Message "Spielmodus: $gmState | HAGS: $hagsText" -Action "Optional in Grafik-Einstellungen anpassen"
            } else {
                Write-EngineLog -Context $Context -Level "INFO" -Message "Hardwarebeschleunigte GPU-Planung (HAGS): Standard (Windows-Default)"
            }
        }

        # XMP/EXPO-Plausibilitätsprüfung über RAM-Takt
        $rams = @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue)
        if ($rams.Count -gt 0) {
            $spd = [int](($rams | Measure-Object -Property ConfiguredClockSpeed -Maximum).Maximum)
            $smbios = [int]($rams[0].SMBIOSMemoryType)
            $isDdr5 = ($smbios -eq 34 -or $spd -ge 3800)
            $isDdr4 = ($smbios -eq 26 -or ($spd -ge 1800 -and $spd -lt 3800))
            if ($isDdr5 -and $spd -gt 0 -and $spd -le 4800) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "RAM-Takt-Hinweis: DDR5 läuft bei $spd MT/s (Standard-JEDEC — falls 5600/6000er Kit verbaut ist, EXPO/XMP im BIOS prüfen!)."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "RAM / EXPO" -Message "DDR5 bei $spd MT/s (Standard-JEDEC)." -Action "Falls schnelleres Kit: EXPO/XMP im BIOS prüfen"
            } elseif ($isDdr4 -and $spd -gt 0 -and $spd -le 2133) {
                Write-EngineLog -Context $Context -Level "INFO" -Message "RAM-Takt-Hinweis: DDR4 läuft bei $spd MT/s (Standard-JEDEC — falls 3200/3600er Kit verbaut ist, XMP im BIOS prüfen!)."
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "RAM / XMP" -Message "DDR4 bei $spd MT/s (Standard-JEDEC)." -Action "Falls schnelleres Kit: XMP im BIOS prüfen"
            }
        }
    } catch { }

    # ------------------------------------------------------------------
    # 6. BSOD-/Minidump- & Pagefile-Check (v1.6.0)
    # ------------------------------------------------------------------
    try {
        $dmpDir = Join-Path $env:SystemRoot "Minidump"
        if (Test-Path -LiteralPath $dmpDir) {
            $since30 = (Get-Date).AddDays(-30)
            $recentDmps = @(Get-ChildItem -LiteralPath $dmpDir -Filter "*.dmp" -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $since30 } | Sort-Object LastWriteTime -Descending)
            if ($recentDmps.Count -gt 0) {
                $latest = $recentDmps[0]
                $bsodStatus = if ($recentDmps.Count -ge 3) { "Fehler" } else { "Hinweis" }
                Write-EngineLog -Context $Context -Level "WARN" -Message "BSOD-/Minidump-Check: $($recentDmps.Count) Absturz-Dump(s) in den letzten 30 Tagen (neuester: $($latest.LastWriteTime.ToString('dd.MM.yyyy HH:mm')) — $($latest.Name))."
                Add-EngineFinding -Context $Context -Module $mod -Status $bsodStatus -Area "BSOD / Minidump" -Message "$($recentDmps.Count) Bluescreen-Dump(s) (30 Tage). Neuester: $($latest.Name) ($($latest.LastWriteTime.ToString('dd.MM.yyyy HH:mm')))." -Action "Treiber/RAM/Temperaturen prüfen (z. B. BlueScreenView / WinDbg)"
            } else {
                Write-EngineLog -Context $Context -Level "OK" -Message "BSOD-/Minidump-Check: Keine Bluescreen-Dumps in den letzten 30 Tagen."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "BSOD / Minidump" -Message "Keine Bluescreen-Dumps in den letzten 30 Tagen." -Action "Keine nötig"
            }
        }
    } catch { }

    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        $pfUsage = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction SilentlyContinue)
        $autoPf = if ($cs -and $cs.PSObject.Properties["AutomaticManagedPagefile"] -and $null -ne $cs.AutomaticManagedPagefile) { [bool]$cs.AutomaticManagedPagefile } else { $false }
        $totalRamGb = if ($cs -and $cs.PSObject.Properties["TotalPhysicalMemory"] -and $cs.TotalPhysicalMemory) { [Math]::Round([double]$cs.TotalPhysicalMemory / 1GB, 1) } else { 0 }

        if ($pfUsage.Count -eq 0) {
            if ($totalRamGb -le 32) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "Auslagerungsdatei (pagefile.sys) scheint deaktiviert zu sein ($totalRamGb GB RAM) — kann bei Spielen/Apps zu Abstürzen führen!"
                Add-EngineFinding -Context $Context -Module $mod -Status "Hinweis" -Area "Pagefile / RAM" -Message "Keine aktive Auslagerungsdatei erkannt ($totalRamGb GB RAM)." -Action "Systemverwaltete Auslagerungsdatei aktivieren"
            } else {
                Write-EngineLog -Context $Context -Level "INFO" -Message "Auslagerungsdatei: nicht aktiv ($totalRamGb GB RAM)."
                Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Pagefile / RAM" -Message "Nicht aktiv bei $totalRamGb GB RAM." -Action "Keine nötig"
            }
        } else {
            $pfParts = @()
            foreach ($pf in $pfUsage) {
                $allocMb = [int]$pf.AllocatedBaseSize
                $peakMb  = [int]$pf.PeakUsage
                $pfParts += "$($pf.Name) (${allocMb} MB, Spitze: ${peakMb} MB)"
            }
            $pfMode = if ($autoPf) { "systemverwaltet" } else { "manuell" }
            $pfStr = $pfParts -join " | "
            Write-EngineLog -Context $Context -Level "OK" -Message "Auslagerungsdatei ($pfMode): $pfStr"
            Add-EngineFinding -Context $Context -Module $mod -Status "OK" -Area "Pagefile / RAM" -Message "Aktiv ($pfMode): $pfStr" -Action "Keine nötig"
        }
    } catch { }

    # ------------------------------------------------------------------
    # 7. Optionale Live-Temperaturen (LibreHardwareMonitor / OpenHardwareMonitor) (v1.7.0)
    # ------------------------------------------------------------------
    try {
        $lhmNs = $null
        $tempSensors = @()
        foreach ($ns in @("root\LibreHardwareMonitor", "root\OpenHardwareMonitor")) {
            try {
                $found = @(Get-CimInstance -Namespace $ns -ClassName Sensor -Filter "SensorType='Temperature'" -ErrorAction Stop)
                if ($found.Count -gt 0) {
                    $lhmNs = $ns
                    $tempSensors = $found
                    break
                }
            } catch { }
        }

        if ($lhmNs -and $tempSensors.Count -gt 0) {
            $srcName = ($lhmNs -split "\\")[-1]
            Write-EngineLog -Context $Context -Level "INFO" -Message "Live-Sensoren über $srcName gefunden ($($tempSensors.Count) Temperatur-Sensoren)."

            $cpuVal = $null; $cpuName = ""
            $gpuCoreVal = $null; $gpuCoreName = ""
            $gpuHotVal = $null; $gpuHotName = ""
            $mbVal = $null; $mbName = ""

            foreach ($s in $tempSensors) {
                $sn = if ($s.PSObject.Properties["Name"] -and $s.Name) { [string]$s.Name } else { "" }
                $sp = if ($s.PSObject.Properties["Parent"] -and $s.Parent) { [string]$s.Parent } else { "" }
                $sv = if ($s.PSObject.Properties["Value"] -and $null -ne $s.Value) { [double]$s.Value } else { -1 }
                if ($sv -le 0 -or $sv -gt 150) { continue }
                $svR = [Math]::Round($sv, 1)

                if ($sp -match "cpu" -and ($sn -match "Package|Tctl|Tdie|Core Max|CPU Total|Average")) {
                    if ($null -eq $cpuVal -or $svR -gt $cpuVal) { $cpuVal = $svR; $cpuName = $sn }
                } elseif ($sp -match "gpu") {
                    if ($sn -match "Hot\s*Spot|Junction") {
                        if ($null -eq $gpuHotVal -or $svR -gt $gpuHotVal) { $gpuHotVal = $svR; $gpuHotName = $sn }
                    } elseif ($sn -match "^GPU Core$|^GPU Temperature$|Core") {
                        if ($null -eq $gpuCoreVal -or $svR -gt $gpuCoreVal) { $gpuCoreVal = $svR; $gpuCoreName = $sn }
                    }
                } elseif ($sp -match "lpc|mainboard|motherboard" -and $sn -match "Motherboard|System|Chipset|Temperature #1") {
                    if ($null -eq $mbVal) { $mbVal = $svR; $mbName = $sn }
                }
            }

            $summaryParts = @()
            $tempStatus = "OK"
            if ($null -ne $cpuVal) {
                $summaryParts += "CPU: ${cpuVal}°C ($cpuName)"
                if ($cpuVal -ge 92) { $tempStatus = "Fehler" }
                elseif ($cpuVal -ge 82 -and $tempStatus -eq "OK") { $tempStatus = "Hinweis" }
            }
            if ($null -ne $gpuCoreVal) {
                $summaryParts += "GPU Core: ${gpuCoreVal}°C"
                if ($gpuCoreVal -ge 90) { $tempStatus = "Fehler" }
                elseif ($gpuCoreVal -ge 80 -and $tempStatus -eq "OK") { $tempStatus = "Hinweis" }
            }
            if ($null -ne $gpuHotVal) {
                $summaryParts += "GPU Hotspot: ${gpuHotVal}°C"
                if ($gpuHotVal -ge 105) { $tempStatus = "Fehler" }
                elseif ($gpuHotVal -ge 96 -and $tempStatus -eq "OK") { $tempStatus = "Hinweis" }
            }
            if ($null -ne $mbVal) {
                $summaryParts += "Board: ${mbVal}°C"
            }

            if ($summaryParts.Count -gt 0) {
                $sLine = $summaryParts -join " | "
                $deltaNote = ""
                if ($null -ne $gpuCoreVal -and $null -ne $gpuHotVal) {
                    $delta = [Math]::Round($gpuHotVal - $gpuCoreVal, 1)
                    if ($delta -ge 28) {
                        $deltaNote = " (Hotspot-Delta ${delta}°C — Wärmeleitpaste/Kühlerkontakt prüfen!)"
                        if ($tempStatus -eq "OK") { $tempStatus = "Hinweis" }
                    }
                }
                $lvl = if ($tempStatus -eq "Fehler") { "ERROR" } elseif ($tempStatus -eq "Hinweis") { "WARN" } else { "OK" }
                $act = if ($tempStatus -eq "OK") { "Keine nötig" } else { "Lüfterkurve, Staub & Kühler prüfen" }
                Write-EngineLog -Context $Context -Level $lvl -Message "Live-Temperaturen ($srcName): $sLine$deltaNote"
                Add-EngineFinding -Context $Context -Module $mod -Status $tempStatus -Area "Hardware-Temperaturen" -Message "$sLine$deltaNote" -Action $act
            } else {
                Write-EngineLog -Context $Context -Level "INFO" -Message "$srcName läuft, aber keine passenden CPU/GPU-Temperatursensoren gemeldet."
            }
        } else {
            # Fallback: Check AIDA64 Extreme live Registry sensor export (v1.10.0)
            $aidaKey = "HKCU:\Software\FinalWire\AIDA64\SensorValues"
            $aidaLoaded = $false
            if (Test-Path -LiteralPath $aidaKey) {
                try {
                    $ap = Get-ItemProperty -LiteralPath $aidaKey -ErrorAction Stop
                    $aidaParts = @()
                    $aidaStatus = "OK"
                    $aCore = $null; $aHot = $null
                    $wantedIds = @(
                        @{ Id = "TCPUPKG";  Lbl = "CPU Pkg"; Warn = 85; Crit = 95 },
                        @{ Id = "TCPU";     Lbl = "CPU";     Warn = 85; Crit = 95 },
                        @{ Id = "TMOBO";    Lbl = "Board";   Warn = 65; Crit = 80 },
                        @{ Id = "TGPU1DIO"; Lbl = "GPU";     Warn = 83; Crit = 92 },
                        @{ Id = "TGPU1HOT"; Lbl = "GPU Hotspot"; Warn = 95; Crit = 106 },
                        @{ Id = "TGPU1MEM"; Lbl = "GPU VRAM"; Warn = 95; Crit = 105 }
                    )
                    $seenCpu = $false
                    foreach ($w in $wantedIds) {
                        $valProp = "Value.$($w.Id)"
                        if (-not $ap.PSObject.Properties[$valProp]) { continue }
                        if ($w.Id -eq "TCPU" -and $seenCpu) { continue }
                        $rawV = [string]$ap.$valProp
                        $numV = 0.0
                        if ([double]::TryParse(($rawV -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$numV) -and $numV -gt 0 -and $numV -lt 130) {
                            $v = [Math]::Round($numV, 0)
                            if ($w.Id -in @("TCPUPKG", "TCPU")) { $seenCpu = $true }
                            if ($w.Id -eq "TGPU1DIO") { $aCore = $numV }
                            if ($w.Id -eq "TGPU1HOT") { $aHot = $numV }
                            $aidaParts += "$($w.Lbl): ${v}°C"
                            if ($numV -ge $w.Crit) { $aidaStatus = "Fehler" }
                            elseif ($numV -ge $w.Warn -and $aidaStatus -ne "Fehler") { $aidaStatus = "Hinweis" }
                        }
                    }
                    # Also pick up DDR5 DIMM temp sensors if enabled in AIDA64
                    foreach ($pp in $ap.PSObject.Properties) {
                        if ($pp.Name -match '^Value\.(TDIMM\w+)$') {
                            $dv = 0.0
                            if ([double]::TryParse(([string]$pp.Value -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dv) -and $dv -gt 0 -and $dv -lt 110) {
                                $lblProp = "Label.$($Matches[1])"
                                $dLbl = if ($ap.PSObject.Properties[$lblProp]) { [string]$ap.$lblProp } else { $Matches[1] }
                                $aidaParts += "${dLbl}: $([Math]::Round($dv,0))°C"
                                if ($dv -ge 70 -and $aidaStatus -eq "OK") { $aidaStatus = "Hinweis" }
                            }
                        }
                    }
                    if ($aidaParts.Count -gt 0) {
                        $aidaLoaded = $true
                        $aLine = $aidaParts -join " | "
                        $aDelta = ""
                        if ($null -ne $aCore -and $null -ne $aHot) {
                            $dl = [Math]::Round($aHot - $aCore, 1)
                            if ($dl -ge 28) {
                                $aDelta = " (Hotspot-Delta ${dl}°C — Wärmeleitpaste/Kühlerkontakt prüfen!)"
                                if ($aidaStatus -eq "OK") { $aidaStatus = "Hinweis" }
                            }
                        }
                        $lvl = if ($aidaStatus -eq "Fehler") { "ERROR" } elseif ($aidaStatus -eq "Hinweis") { "WARN" } else { "OK" }
                        Write-EngineLog -Context $Context -Level $lvl -Message "Live-Temperaturen (AIDA64 Extreme): $aLine$aDelta"
                        Add-EngineFinding -Context $Context -Module $mod -Status $aidaStatus -Area "Hardware-Temperaturen" -Message "AIDA64: $aLine$aDelta" -Action $(if ($aidaStatus -eq "OK") { "Keine nötig" } else { "Lüfterkurve, Staub & Kühler prüfen" })
                    }
                } catch { }
            }
            if (-not $aidaLoaded) {
                # Also try AIDA64 WMI export (root\wmi:AIDA64_SensorValues)
                try {
                    $wmiRows = @(Get-CimInstance -Namespace "root\wmi" -ClassName "AIDA64_SensorValues" -ErrorAction Stop)
                    if ($wmiRows.Count -gt 0) {
                        $aidaParts = @(); $aidaStatus = "OK"
                        $mapWmi = @{ "TCPUPKG" = "CPU Pkg"; "TCPU" = "CPU"; "TMOBO" = "Board"; "TGPU1DIO" = "GPU"; "TGPU1HOT" = "GPU Hotspot"; "TGPU1MEM" = "GPU VRAM" }
                        $seenCpu = $false
                        foreach ($wr in $wmiRows) {
                            $id = [string]$wr.ID
                            if (-not $mapWmi.ContainsKey($id)) { continue }
                            if ($id -eq "TCPU" -and $seenCpu) { continue }
                            $dv = 0.0
                            if ([double]::TryParse(([string]$wr.Value -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dv) -and $dv -gt 0 -and $dv -lt 130) {
                                if ($id -in @("TCPUPKG", "TCPU")) { $seenCpu = $true }
                                $aidaParts += "$($mapWmi[$id]): $([Math]::Round($dv,0))°C"
                                if ($dv -ge 95) { $aidaStatus = "Fehler" }
                                elseif ($dv -ge 85 -and $aidaStatus -ne "Fehler") { $aidaStatus = "Hinweis" }
                            }
                        }
                        if ($aidaParts.Count -gt 0) {
                            $aidaLoaded = $true
                            $aLine = $aidaParts -join " | "
                            $lvl = if ($aidaStatus -eq "Fehler") { "ERROR" } elseif ($aidaStatus -eq "Hinweis") { "WARN" } else { "OK" }
                            Write-EngineLog -Context $Context -Level $lvl -Message "Live-Temperaturen (AIDA64 WMI): $aLine"
                            Add-EngineFinding -Context $Context -Module $mod -Status $aidaStatus -Area "Hardware-Temperaturen" -Message "AIDA64 (WMI): $aLine" -Action $(if ($aidaStatus -eq "OK") { "Keine nötig" } else { "Lüfterkurve, Staub & Kühler prüfen" })
                        }
                    }
                } catch { }
            }
            if (-not $aidaLoaded) {
                $hasAida = (Test-Path "${env:ProgramFiles}\FinalWire\AIDA64 Extreme\aida64.exe") -or (Test-Path "${env:ProgramFiles(x86)}\FinalWire\AIDA64 Extreme\aida64.exe")
                if ($hasAida) {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "Live-Temperaturen: AIDA64 Extreme gefunden! Für Live-Werte in AIDA64: Datei → Einstellungen → Hardware-Überwachung → Externe Programme → 'Sensorenwerte in Registrierung schreiben' aktivieren & 'Alle auswählen' (siehe Tab 'Anleitungen' / 'Livedaten')."
                } else {
                    Write-EngineLog -Context $Context -Level "INFO" -Message "Live-Temperaturen (CPU/AMD-GPU/Board): Optional — für Live-Werte AIDA64 Extreme (Registry-/WMI-Export) oder LibreHardwareMonitor vor dem Lauf starten."
                }
            }
        }
    } catch { }
}

# ==============================================================================
# HTML & TXT REPORT
# ==============================================================================

function Export-CheckupReport {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [Parameter(Mandatory = $true)][string]$ReportDir,
        [Parameter(Mandatory = $true)][PSCustomObject]$SystemInfo,
        [Parameter(Mandatory = $true)][timespan]$Duration
    )

    if (-not (Test-Path -LiteralPath $ReportDir)) {
        New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null
    }

    $stamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
    $htmlPath = Join-Path $ReportDir "Win11_Checkup_$stamp.html"
    $logPath = Join-Path $ReportDir "Win11_Checkup_$stamp.log"

    # Write plain-text log
    [System.IO.File]::WriteAllLines($logPath, $Context.FullLog.ToArray(), [System.Text.Encoding]::UTF8)

    # Escape helper
    function Esc([string]$s) {
        if ($null -eq $s) { return "" }
        return [System.Net.WebUtility]::HtmlEncode($s)
    }

    $rbInfo = Test-PendingReboot
    $needsReboot = ($rbInfo.Pending -or $Context.RebootRecommended)
    $rebootBanner = ""
    if ($needsReboot) {
        $reasonTxt = if ($rbInfo.Reasons) { $rbInfo.Reasons } else { "Installierte Updates oder Reparaturen" }
        $rebootBanner = "<div class='banner-warn'><strong>Neustart empfohlen:</strong> $(Esc $reasonTxt)</div>"
    }

    $summaryHtml = ""
    try {
        $hasSysErr = $false; $hasDismRepairableCheck = $false; $hasSysAny = $false
        $diskCritMsgs = @(); $hasDiskAny = $false
        $hasDefErr = $false; $hasThreatErr = $false
        $devErrMsgs = @()
        $hasProgErr = $false
        $hasHibWarn = $false; $hasLanWarn = $false
        $hasXmpWarn = $false; $hasPwrWarn = $false
        $hasAutoWarn = $false; $hasAutoOk = $false
        $hasSysLogErr = $false
        $hasSynthGamepadNote = $false
        $hasObsPinWarn = $false
        $hasUsbPwrWarn = $false
        $hasBsodWarn = $false
        $bsodMsg = ""
        $hasVssWarn = $false
        $vssWarnKind = ""
        $vssWarnDetail = ""
        $tempCritMsgs = @()
        $tempWarnMsgs = @()
        $hasThrottleWarn = $false
        $throttleMsg = ""
        $wheaCritMsg = ""
        $wheaWarnMsg = ""
        $dualGpuCritMsgs = @()
        $dualGpuWarnMsgs = @()

        foreach ($f in $Context.Findings) {
            $fm = [string]$f.Modul
            $fs = [string]$f.Status
            $fb = [string]$f.Bereich
            $ft = [string]$f.Meldung

            if ($fb -eq "DISM" -or $fb -eq "SFC") {
                $hasSysAny = $true
                if ($fs -eq "Fehler") {
                    if ($Context.Mode -eq "Check" -and $fb -eq "DISM" -and $ft -like "*reparierbar*") {
                        $hasDismRepairableCheck = $true
                    } else {
                        $hasSysErr = $true
                    }
                }
            }
            if ($fm -like "*Datentr*" -or $fm -like "*SMART*") {
                $hasDiskAny = $true
            }
            if ($fs -eq "Fehler" -and ($fm -like "*Datentr*" -or $fm -like "*SMART*" -or $fm -like "*Verlauf*" -or $fb -like "*SMART*" -or $fb -like "*Verschlei*" -or $fb -like "*Disk-Fehler*" -or $fb -like "*Dateisystem*")) {
                if ($diskCritMsgs.Count -lt 3) { $diskCritMsgs += (Esc "$fb`: $ft") }
            }
            if ($fb -eq "Echtzeitschutz" -and $fs -eq "Fehler") { $hasDefErr = $true }
            if ($fb -eq "Bedrohungen" -and $fs -eq "Fehler") { $hasThreatErr = $true }
            if ($fm -like "*Treiber*" -and $fs -eq "Fehler" -and ($fb -like "*Ger*" -or $fb -like "*Code*" -or $ft -like "*Code *")) {
                if ($devErrMsgs.Count -lt 3) { $devErrMsgs += (Esc "$fb ($ft)") }
            }
            if ($fb -like "*Synthetic Gamepad*" -and $fs -eq "Hinweis") {
                $hasSynthGamepadNote = $true
            }
            if ($fb -like "*OBS Studio (Pin-Schutz)*" -and $fs -eq "Hinweis") {
                $hasObsPinWarn = $true
            }
            if ($fb -like "*USB-Energiesparen*" -and $fs -eq "Hinweis") {
                $hasUsbPwrWarn = $true
            }
            if ($fb -like "*BSOD*" -and ($fs -eq "Fehler" -or $fs -eq "Hinweis")) {
                $hasBsodWarn = $true
                $bsodMsg = Esc $ft
            }
            if ($fb -like "*Systemschutz & VSS*" -and $fs -eq "Hinweis") {
                $hasVssWarn = $true
                if ($ft -like "*AUS*") {
                    $vssWarnKind = "disabled"
                } else {
                    $vssWarnKind = "large"
                }
                $vssWarnDetail = Esc $ft
            }
            if ($fb -eq "Laufwerk-Temperatur" -or $fb -eq "Hardware-Temperaturen") {
                if ($fs -eq "Fehler") { $tempCritMsgs += (Esc "$fb`: $ft") }
                elseif ($fs -eq "Hinweis") { $tempWarnMsgs += (Esc "$fb`: $ft") }
            }
            if ($fb -eq "CPU-Throttling" -and $fs -eq "Hinweis") {
                $hasThrottleWarn = $true
                $throttleMsg = Esc $ft
            }
            if ($fb -eq "WHEA-Logger") {
                if ($fs -eq "Fehler") { $wheaCritMsg = Esc $ft }
                elseif ($fs -eq "Hinweis") { $wheaWarnMsg = Esc $ft }
            }
            if ($fb -like "Dual-GPU*") {
                if ($fs -eq "Fehler") { $dualGpuCritMsgs += (Esc "$fb`: $ft") }
                elseif ($fs -eq "Hinweis") { $dualGpuWarnMsgs += (Esc "$fb`: $ft") }
            }
            if ($fm -like "*Programme*" -and $fs -eq "Fehler") { $hasProgErr = $true }
            if ($fb -eq "Speicher: hiberfil.sys") { $hasHibWarn = $true }
            if ($fb -eq "LAN-Speed" -and $fs -eq "Hinweis") { $hasLanWarn = $true }
            if ($fb -like "RAM / EXPO*" -or $fb -like "RAM / XMP*") { $hasXmpWarn = $true }
            if ($fb -eq "Energieplan" -and $fs -eq "Hinweis") { $hasPwrWarn = $true }
            if ($fb -eq "Autostart" -and $fs -eq "Hinweis") { $hasAutoWarn = $true }
            if ($fb -eq "Autostart" -and $fs -eq "OK") { $hasAutoOk = $true }
            if ($fb -eq "Log: System" -and $fs -eq "Fehler") { $hasSysLogErr = $true }
        }

        $fullText = ($Context.FullLog -join "`n")

        $criticalActions = @()
        $checkActions = @()
        $notes = @()

        if ($hasSysErr) {
            $criticalActions += "<strong>Systemdateien (DISM/SFC):</strong> Es wurden nicht behobene Besch&auml;digungen gemeldet &mdash; bitte Reparaturmodus mit Tiefenreparatur erzwingen und CBS.log pr&uuml;fen."
        } elseif ($hasDismRepairableCheck) {
            $checkActions += "<strong>Komponentenspeicher (DISM):</strong> Im Diagnosemodus wurde eine <em>reparierbare</em> Markierung erkannt (<code>CheckHealth</code>). Einmal den Reparaturmodus starten &mdash; er f&uuml;hrt automatisch <code>DISM /RestoreHealth</code> aus."
        } elseif ($hasSysAny) {
            $notes += "<strong>Systemdateien (DISM/SFC):</strong> Windows-Image und gesch&uuml;tzte Systemdateien sind sauber."
        }

        if ($diskCritMsgs.Count -gt 0) {
            $dList = $diskCritMsgs -join "; "
            $criticalActions += "<strong>Laufwerke / SMART dringend pr&uuml;fen:</strong> $dList &mdash; zeitnah Datensicherung pr&uuml;fen und CrystalDiskInfo / SATA-Kabel kontrollieren!"
        } elseif ($hasDiskAny) {
            $notes += "<strong>Laufwerke &amp; Dateisystem:</strong> Keine akuten SMART- oder Dateisystemfehler erkannt."
        }

        if ($hasThreatErr) {
            $criticalActions += "<strong>Sicherheitsalarm (Defender):</strong> Bedrohungen erkannt &mdash; sofort Windows-Sicherheit &ouml;ffnen und pr&uuml;fen!"
        } elseif ($hasDefErr) {
            $criticalActions += "<strong>Microsoft Defender:</strong> Echtzeitschutz ist ausgeschaltet! Bitte in Windows-Sicherheit aktivieren (falls kein anderes Antivirus-Programm l&auml;uft)."
        }

        foreach ($dm in $devErrMsgs) {
            $checkActions += "<strong>Ger&auml;te-Problem:</strong> $dm &mdash; falls nicht mehr genutzt, einfach im Ger&auml;te-Manager pr&uuml;fen oder deinstallieren."
        }
        if ($hasSynthGamepadNote) {
            $notes += "<strong>Synthetic Gamepad (Code 28, Win10):</strong> Harmloser Eintrag der <em>Microsoft Gaming Services</em> (virtuelles Xbox-Ger&auml;t mit Win11-Treiber) &mdash; dein PS4-Controller ist davon nicht betroffen."
        }

        if ($fullText -match "älter als 5 Jahre|ältere?.*Treiber|GPU-Treiber älter als 6 Monate") {
            $knownLegacy = @()
            if ($fullText -match "100 Series/C230|INF-Platzhalterdatum|01\.01\.1970|Z170|Host Bridge/DRAM") {
                $knownLegacy += (Esc "Intel-Chipsatz / INF-Platzhalterdatum (01.01.1970)")
            }
            if ($fullText -match "R9 390|27\.20\.20913\.2000") {
                $knownLegacy += (Esc "AMD Radeon R9 390 Legacy-Treiber (27.20.20913.2000 — offiziell final)")
            }
            if ($fullText -match "AMD High Definition Audio Controller.*10\.0\.0\.35") {
                $knownLegacy += (Esc "AMD HD Audio Controller (10.0.0.35 — offiziell final, nicht erzwingen!)")
            }
            if ($fullText -match "usbmmidd|Amyuni|spacedesk|Virtual Display") {
                $knownLegacy += (Esc "Virtuelle Display-Treiber (usbmmidd / spacedesk)")
            }

            if ($knownLegacy.Count -gt 0) {
                $kStr = $knownLegacy -join ", "
                $notes += "<strong>&Auml;ltere Treiber (Entwarnung):</strong> Erkannt wurden <em>$kStr</em>. Das sind <strong>zwar alte, aber die richtigen/letzten offiziellen Treiber</strong> &mdash; bitte in Ruhe lassen und <strong>keine</strong> Drittanbieter-&bdquo;Driver Updater&ldquo; nutzen."
            } else {
                $notes += "<strong>&Auml;ltere Treiber:</strong> Ein &auml;lteres Treiberdatum bedeutet bei Mainboards, Audio- oder USB-Chips oft einfach, dass der Hersteller seit Jahren keinen neueren n&ouml;tig hatte. Nur bei echten Problemen auf der Herstellerseite oder &uuml;ber Windows Update &rarr; Optionale Updates pr&uuml;fen."
            }
        }

        $wgCount = 0
        if ($fullText -match "Cfx\.re\.FiveM" -and $fullText -match "Hash stimmt nicht") {
            $checkActions += "<strong>FiveM (Hash-Mismatch):</strong> Harmlos &mdash; FiveM aktualisiert sich selbst, das WinGet-Manifest hinkt kurz hinterher. Bei Bedarf pinnen."
            $wgCount++
        }
        if ($fullText -match "Microsoft\.Teams\.Classic" -and $fullText -match "404") {
            $checkActions += "<strong>Teams Classic (404):</strong> Microsoft hat die alte Version eingestellt. Deinstallieren (und ggf. neues Teams nutzen) oder pinnen."
            $wgCount++
        }
        if ($fullText -match "EpicGames\.EpicOnlineServices" -and $fullText -match "1602") {
            $checkActions += "<strong>Epic Online Services (Code 1602):</strong> Deinstallation wurde abgebrochen (Epic lief evtl. im Hintergrund). Einzeln nachziehen nach Schlie&szlig;en von Epic."
            $wgCount++
        }
        if ($fullText -match "OBSProject\.OBSStudio" -and $fullText -match "Code 6|Exitcode:?\s*6") {
            $checkActions += "<strong>OBS Studio (Exitcode 6):</strong> Update fehlgeschlagen &mdash; bei gewollter Version einfach per Pin in &bdquo;Automatik &amp; Ausnahmen&ldquo; sperren."
            $wgCount++
        }
        if ($wgCount -eq 0 -and $hasProgErr) {
            $checkActions += "<strong>Programm-Updates (WinGet):</strong> Mindestens ein Update lief nicht sauber durch &mdash; h&auml;ufig l&auml;uft die App noch im Hintergrund. Details siehe Tabelle unten."
        }

        if ($fullText -match "Remote-services\.exe\s*\((\d+)x\)") {
            $checkActions += "<strong>Programm-Abst&uuml;rze (Remote-services.exe):</strong> Wurde im Ereignisprotokoll mehrfach als Absturzursache erkannt &mdash; Update pr&uuml;fen oder aus dem Autostart nehmen."
        }

        if ([double]$SystemInfo.FreeSpaceGB -lt 20) {
            $checkActions += "<strong>Wenig Speicherplatz:</strong> Auf $(Esc $SystemInfo.SystemDrive) sind nur noch $(Esc "$($SystemInfo.FreeSpaceGB)") GB frei &mdash; siehe &bdquo;Speicherplatz-Detektiv&ldquo; unten."
        }
        if ($hasHibWarn) {
            $checkActions += "<strong>Ruhezustand (hiberfil.sys):</strong> Belegt &uuml;ber 4 GB &mdash; falls ungenutzt, spart <code>powercfg /h off</code> sofort Platz."
        }
        if ($hasLanWarn) {
            $checkActions += "<strong>LAN-Verbindung langsam:</strong> Ein Kabelnetzwerk l&auml;uft nur mit 10/100 Mbit/s &mdash; Netzwerkkabel (Cat5e/6) oder Switch-Port pr&uuml;fen."
        }
        if ($hasXmpWarn) {
            $notes += "<strong>RAM-Takt (XMP/EXPO):</strong> L&auml;uft auf JEDEC-Standardtakt &mdash; falls ein schnelleres Kit verbaut ist, lohnt ein kurzer Blick ins BIOS."
        }
        if ($hasPwrWarn) {
            $checkActions += "<strong>Energieplan:</strong> Steht auf Energiesparmodus &mdash; f&uuml;r Gaming/Arbeit besser auf &bdquo;Ausbalanciert&ldquo; oder &bdquo;H&ouml;chstleistung&ldquo; stellen."
        }
        if ($hasAutoWarn) {
            $checkActions += "<strong>Autostart:</strong> Mehr als 15 <em>aktive</em> Eintr&auml;ge &mdash; im Task-Manager abschalten, was nicht direkt nach dem Boot gebraucht wird."
        } elseif ($hasAutoOk) {
            $notes += "<strong>Autostart:</strong> Sauber aufger&auml;umt (deaktivierte Eintr&auml;ge wurden nicht als Fehler gewertet)."
        }

        if ($needsReboot) {
            $checkActions += "<strong>Neustart ausstehend:</strong> Bitte den PC einmal normal neu starten, damit alle Updates/Dateiumbenennungen sauber abgeschlossen werden."
        }
        if ($hasSysLogErr) {
            $checkActions += "<strong>System-Ereignisprotokoll:</strong> Mehrere kritische Eintr&auml;ge in den letzten 7 Tagen &mdash; siehe Klartext-Details in der Tabelle unten."
        }
        if ($hasBsodWarn) {
            $checkActions += "<strong>BSOD / Bluescreens:</strong> $bsodMsg"
        }
        if ($hasObsPinWarn) {
            $checkActions += "<strong>OBS Studio (Pin-Schutz):</strong> Installiert, aber nicht per WinGet gepinnt &mdash; in &bdquo;Automatik &amp; Ausnahmen&ldquo; sperren, um ungewollte Updates zu verhindern."
        }
        if ($hasUsbPwrWarn) {
            $notes += "<strong>USB-Energiesparen:</strong> Ein oder mehrere USB-Hubs d&uuml;rfen von Windows abgeschaltet werden &mdash; bei Aussetzern von Controller/Mikro/Capture-Card optional per Haken &bdquo;USB-Energiesparen deaktivieren&ldquo; + Repair abschalten."
        }
        if ($hasVssWarn) {
            if ($vssWarnKind -eq "disabled") {
                $checkActions += "<strong>Systemschutz (Computerschutz) ist deaktiviert:</strong> Im Alltag kein Fehler, aber Windows kann nach einem fehlerhaften Update nicht einfach zur&uuml;ckspringen. <em>Empfehlung:</em> <code>Win + R</code> &rarr; <code>sysdm.cpl</code> &rarr; Reiter &bdquo;Computerschutz&ldquo; &rarr; <code>$env:SystemDrive</code> &rarr; &bdquo;Konfigurieren&hellip;&ldquo; &rarr; &bdquo;Computerschutz aktivieren&ldquo; (ca. 5&nbsp;% Speicherplatz)."
            } else {
                $notes += "<strong>Systemschutz / Schattenkopien ($vssWarnDetail):</strong> <strong>Alles in Ordnung</strong> &mdash; dein PC ist gesch&uuml;tzt, die Sicherungspunkte belegen nur etwas Speicher. <em>Tipp (optional, nur falls Platz knapp wird):</em> <code>Win + R</code> &rarr; <code>sysdm.cpl</code> &rarr; Reiter &bdquo;Computerschutz&ldquo; &rarr; <code>$env:SystemDrive</code> &rarr; &bdquo;Konfigurieren&hellip;&ldquo; &rarr; &bdquo;Maximale Belegung&ldquo; auf ca. 10&ndash;15&nbsp;GB (2&ndash;5&nbsp;%) setzen &mdash; &auml;ltere Punkte l&ouml;scht Windows dann automatisch."
            }
        }
        foreach ($tc in $tempCritMsgs) {
            $criticalActions += "<strong>Temperatur-Alarm:</strong> $tc"
        }
        foreach ($tw in $tempWarnMsgs) {
            $checkActions += "<strong>Temperatur-Hinweis:</strong> $tw"
        }
        if ($hasThrottleWarn) {
            $checkActions += "<strong>CPU-Throttling:</strong> $throttleMsg"
        }
        if ($wheaCritMsg) {
            $criticalActions += "<strong>WHEA-Hardwarefehler:</strong> $wheaCritMsg"
        } elseif ($wheaWarnMsg) {
            $checkActions += "<strong>WHEA-Hinweis:</strong> $wheaWarnMsg"
        }
        foreach ($dgc in $dualGpuCritMsgs) {
            $criticalActions += "<strong>Grafikkarte / Dual-GPU:</strong> $dgc"
        }
        foreach ($dgw in $dualGpuWarnMsgs) {
            $checkActions += "<strong>Laptop / Dual-GPU:</strong> $dgw"
        }
        if ($Context.ContainsKey("Telemetry") -and $Context.Telemetry.ContainsKey("TopCrashClues") -and $Context.Telemetry.TopCrashClues) {
            $clues = @($Context.Telemetry.TopCrashClues)
            if ($clues.Count -gt 0) {
                $firstClue = Esc ([string]$clues[0])
                $notes += "<strong>Absturz-Pfad-Detektiv:</strong> H&auml;ufigster Fund: <code>$firstClue</code>"
            }
        }

        if ($criticalActions.Count -gt 0) {
            $verdictTitle = "Handlungsbedarf — hier solltest du unbedingt nachschauen!"
            $verdictSub = "Es gibt mindestens einen wichtigen Punkt bei Systemdateien, Laufwerken/SMART oder Sicherheit."
            $borderCol = "#ef4444"
            $bgCol = "rgba(239,68,68,0.10)"
            $dotCol = "#f87171"
            $shortVerdict = "HANDLUNGSBEDARF"
        } elseif ($checkActions.Count -gt 0 -or [int]$Context.Stats.Errors -gt 0) {
            $verdictTitle = "Fast alles gut — bitte kurz reinschauen"
            $verdictSub = "Das Grundsystem wirkt gesund, aber es gibt ein paar kleinere Punkte zum Prüfen oder Abhaken."
            $borderCol = "#f59e0b"
            $bgCol = "rgba(245,158,11,0.10)"
            $dotCol = "#fbbf24"
            $shortVerdict = "KURZ PRÜFEN"
        } else {
            $verdictTitle = "Passt alles — dein System ist in top Zustand!"
            $verdictSub = "Keine kritischen Probleme, keine dringenden Maßnahmen nötig. Du kannst dich entspannt zurücklehnen."
            $borderCol = "#22c55e"
            $bgCol = "rgba(34,197,94,0.10)"
            $dotCol = "#4ade80"
            $shortVerdict = "ALLES OK"
        }

        $Context.VerdictText = "$shortVerdict — $verdictTitle"

        $sumSb = New-Object System.Text.StringBuilder
        [void]$sumSb.AppendLine("<div class='section' style='border-left:5px solid $borderCol;background:$bgCol;'>")
        [void]$sumSb.AppendLine("  <h2 style='margin:0 0 4px;color:$dotCol;font-size:18px;'>Gesamtbewertung: $(Esc $verdictTitle)</h2>")
        [void]$sumSb.AppendLine("  <p style='margin:0 0 12px;color:#cbd5e1;font-size:13.5px;'>$(Esc $verdictSub)</p>")
        if ($Context.ContainsKey("HistoryDeltaItems") -and $Context.HistoryDeltaItems) {
            $dItems = @($Context.HistoryDeltaItems)
            if ($dItems.Count -gt 0) {
                [void]$sumSb.AppendLine("  <div style='display:flex;flex-wrap:wrap;gap:6px;margin:0 0 12px;padding:8px 10px;border-radius:8px;background:rgba(15,23,42,0.55);border:1px solid #334155;'>")
                [void]$sumSb.AppendLine("    <span style='font-size:12px;color:#94a3b8;font-weight:600;margin-right:4px;'>Seit letztem Lauf:</span>")
                foreach ($di in $dItems) {
                    [void]$sumSb.AppendLine("    <span style='font-size:12px;color:#e2e8f0;background:#1e293b;border:1px solid #475569;padding:1px 8px;border-radius:999px;'>$(Esc ([string]$di))</span>")
                }
                [void]$sumSb.AppendLine("  </div>")
            }
        }
        if ($criticalActions.Count -gt 0) {
            [void]$sumSb.AppendLine("  <div style='margin-bottom:10px;'><strong style='color:#f87171;'>Dringend pr&uuml;fen:</strong><ul style='margin:5px 0 0;padding-left:20px;font-size:13px;'>")
            foreach ($ci in $criticalActions) { [void]$sumSb.AppendLine("    <li style='margin-bottom:4px;'>$ci</li>") }
            [void]$sumSb.AppendLine("  </ul></div>")
        }
        if ($checkActions.Count -gt 0) {
            [void]$sumSb.AppendLine("  <div style='margin-bottom:10px;'><strong style='color:#fbbf24;'>Empfohlene Checks:</strong><ul style='margin:5px 0 0;padding-left:20px;font-size:13px;'>")
            foreach ($ci in $checkActions) { [void]$sumSb.AppendLine("    <li style='margin-bottom:4px;'>$ci</li>") }
            [void]$sumSb.AppendLine("  </ul></div>")
        }
        if ($notes.Count -gt 0) {
            [void]$sumSb.AppendLine("  <div><strong style='color:#86efac;'>Einordnung / Entwarnung:</strong><ul style='margin:5px 0 0;padding-left:20px;font-size:13px;color:#cbd5e1;'>")
            foreach ($ci in $notes) { [void]$sumSb.AppendLine("    <li style='margin-bottom:4px;'>$ci</li>") }
            [void]$sumSb.AppendLine("  </ul></div>")
        }
        [void]$sumSb.AppendLine("</div>")
        $summaryHtml = $sumSb.ToString()
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        Write-EngineLog -Context $Context -Level "WARN" -Message "Gesamtbewertung konnte nicht erzeugt werden (Zeile $ln): $($_.Exception.Message)"
    }

    $rowsHtml = New-Object System.Text.StringBuilder
    foreach ($f in $Context.Findings) {
        $badgeClass = "badge-ok"
        switch ($f.Status) {
            "OK"        { $badgeClass = "badge-ok" }
            "Hinweis"   { $badgeClass = "badge-warn" }
            "Fehler"    { $badgeClass = "badge-err" }
            "Repariert" { $badgeClass = "badge-fix" }
        }
        [void]$rowsHtml.AppendLine("<tr><td>$(Esc $f.Zeit)</td><td>$(Esc $f.Modul)</td><td><span class='badge $badgeClass'>$(Esc $f.Status)</span></td><td>$(Esc $f.Bereich)</td><td>$(Esc $f.Meldung)</td><td>$(Esc $f.Massnahme)</td></tr>")
    }

    $logHtml = Esc ($Context.FullLog -join "`r`n")
    $modeText = if ($Context.Mode -eq "Repair") { "Pruefen & Reparieren" } else { "Nur Pruefen (Diagnose)" }
    $durText = "{0:D2}:{1:D2}:{2:D2}" -f [int][Math]::Floor($Duration.TotalHours), $Duration.Minutes, $Duration.Seconds

    $html = @"
<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Windows 11 Checkup &amp; Repair Bericht - $(Esc $stamp)</title>
<style>
  body { font-family: 'Segoe UI', system-ui, -apple-system, sans-serif; background:#0f1419; color:#e2e8f0; margin:0; padding:24px; line-height:1.5; }
  .wrap { max-width: 1180px; margin: 0 auto; }
  .header { background:#19212c; border:1px solid #2b3646; border-radius:12px; padding:20px 24px; margin-bottom:20px; display:flex; justify-content:space-between; align-items:center; flex-wrap:wrap; gap:12px; }
  .header h1 { margin:0; font-size:22px; color:#f8fafc; }
  .header p { margin:4px 0 0; color:#94a3b8; font-size:13px; }
  .cards { display:grid; grid-template-columns:repeat(auto-fit,minmax(160px,1fr)); gap:12px; margin-bottom:20px; }
  .card { background:#19212c; border:1px solid #2b3646; border-radius:10px; padding:16px; }
  .card .num { font-size:28px; font-weight:700; }
  .card .lbl { font-size:12px; color:#94a3b8; text-transform:uppercase; letter-spacing:0.04em; }
  .ok { color:#22c55e; } .warn { color:#f59e0b; } .err { color:#ef4444; } .fix { color:#38bdf8; }
  .banner-warn { background:rgba(245,158,11,0.14); border:1px solid #f59e0b; color:#fde68a; border-radius:10px; padding:12px 16px; margin-bottom:20px; }
  .section { background:#19212c; border:1px solid #2b3646; border-radius:12px; padding:18px 20px; margin-bottom:20px; }
  .section h2 { margin:0 0 12px; font-size:16px; color:#f8fafc; }
  .sysgrid { display:grid; grid-template-columns:repeat(auto-fit,minmax(260px,1fr)); gap:8px 20px; font-size:13px; }
  .sysgrid div span { color:#94a3b8; }
  table { width:100%; border-collapse:collapse; font-size:13px; }
  th { text-align:left; color:#94a3b8; border-bottom:1px solid #334155; padding:10px 8px; font-weight:600; }
  td { border-bottom:1px solid #232f3e; padding:9px 8px; vertical-align:top; }
  tr:hover td { background:#1e2937; }
  .badge { display:inline-block; padding:2px 9px; border-radius:999px; font-size:11px; font-weight:600; }
  .badge-ok { background:rgba(34,197,94,0.18); color:#4ade80; }
  .badge-warn { background:rgba(245,158,11,0.18); color:#fbbf24; }
  .badge-err { background:rgba(239,68,68,0.18); color:#f87171; }
  .badge-fix { background:rgba(56,189,248,0.18); color:#7dd3fc; }
  pre { background:#0b0f14; border:1px solid #232f3e; border-radius:8px; padding:14px; overflow-x:auto; font-family:'Cascadia Mono',Consolas,monospace; font-size:12px; color:#cbd5e1; max-height:460px; }
  summary { cursor:pointer; font-weight:600; color:#93c5fd; }
  @media print { body { background:#fff; color:#111; } .header,.card,.section { background:#fff; border-color:#ccc; } pre { background:#f5f5f5; color:#111; } }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div>
      <h1>Windows 11 Checkup &amp; Repair v1.14.4 &mdash; Bericht</h1>
      <p>Computer: $(Esc $SystemInfo.ComputerName) &bull; Modus: $(Esc $modeText) &bull; Dauer: $(Esc $durText)</p>
    </div>
    <div style="text-align:right;font-size:13px;color:#94a3b8;">
      Erstellt am $(Esc (Get-Date -Format 'dd.MM.yyyy HH:mm:ss'))
    </div>
  </div>

  $rebootBanner

  $summaryHtml

  <div class="cards">
    <div class="card"><div class="num ok">$($Context.Stats.OK)</div><div class="lbl">OK</div></div>
    <div class="card"><div class="num fix">$($Context.Stats.Fixed)</div><div class="lbl">Repariert / Aktualisiert</div></div>
    <div class="card"><div class="num warn">$($Context.Stats.Warnings)</div><div class="lbl">Hinweise</div></div>
    <div class="card"><div class="num err">$($Context.Stats.Errors)</div><div class="lbl">Fehler</div></div>
  </div>

  <div class="section">
    <h2>Systeminformationen</h2>
    <div class="sysgrid">
      <div><span>Betriebssystem:</span> $(Esc $SystemInfo.OSCaption) $(Esc $SystemInfo.DisplayVersion) (Build $(Esc $SystemInfo.OSBuild))</div>
      <div><span>Prozessor:</span> $(Esc $SystemInfo.CPU)</div>
      <div><span>Arbeitsspeicher:</span> $(Esc "$($SystemInfo.RAMTotalGB) GB gesamt ($($SystemInfo.RAMFreeGB) GB frei)")</div>
      <div><span>Systemlaufwerk ($($SystemInfo.SystemDrive)):</span> $(Esc "$($SystemInfo.FreeSpaceGB) GB frei von $($SystemInfo.TotalSpaceGB) GB")</div>
      <div><span>Letzter Neustart:</span> $(Esc $SystemInfo.LastBoot) (Uptime: $(Esc $SystemInfo.UptimeText))</div>
      <div><span>Administratorrechte:</span> $(if ($Context.IsAdmin) { "Ja" } else { "Nein" })</div>
    </div>
  </div>

  <div class="section">
    <h2>Ergebnisse &amp; Massnahmen ($($Context.Findings.Count) Eintraege)</h2>
    <table>
      <thead>
        <tr><th>Zeit</th><th>Modul</th><th>Status</th><th>Bereich</th><th>Meldung</th><th>Massnahme</th></tr>
      </thead>
      <tbody>
        $($rowsHtml.ToString())
      </tbody>
    </table>
  </div>

  <div class="section">
    <details>
      <summary>Vollstaendiges Protokoll anzeigen ($(Esc "$($Context.FullLog.Count) Zeilen"))</summary>
      <pre>$logHtml</pre>
    </details>
  </div>
</div>
</body>
</html>
"@

    [System.IO.File]::WriteAllText($htmlPath, $html, [System.Text.Encoding]::UTF8)

    # Automatische Berichts-Bereinigung (v1.4.0): älter als 90 Tage entfernen, aber min. 30 neueste behalten
    Invoke-ReportRetentionCleanup -ReportDir $ReportDir -KeepDays 90 -KeepMinCount 30

    return @{
        HtmlPath = $htmlPath
        LogPath  = $logPath
    }
}

function Invoke-ReportRetentionCleanup {
    param(
        [Parameter(Mandatory = $true)][string]$ReportDir,
        [int]$KeepDays = 90,
        [int]$KeepMinCount = 30
    )
    if (-not (Test-Path -LiteralPath $ReportDir)) { return }
    try {
        $cutoff = (Get-Date).AddDays(-$KeepDays)
        foreach ($pattern in @("Win11_Checkup_*.html", "Win11_Checkup_*.log", "Treiber_Dritthersteller_*.csv")) {
            $files = @(Get-ChildItem -LiteralPath $ReportDir -Filter $pattern -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($files.Count -le $KeepMinCount) { continue }
            $candidates = @($files | Select-Object -Skip $KeepMinCount | Where-Object { $_.LastWriteTime -lt $cutoff })
            foreach ($old in $candidates) {
                Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { }
}

function Update-CheckupHistory {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [Parameter(Mandatory = $true)][PSCustomObject]$SystemInfo,
        [Parameter(Mandatory = $true)][string]$HistoryPath
    )
    try {
        $dir = Split-Path -Parent $HistoryPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }

        $entries = @()
        if (Test-Path -LiteralPath $HistoryPath) {
            try {
                $raw = Get-Content -LiteralPath $HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($raw) { $entries = @($raw) }
            } catch { $entries = @() }
        }

        # Optional SMART raw counters via smartctl.exe if installed
        $smartSnap = @{}
        $smartCtl = Get-Command "smartctl.exe" -ErrorAction SilentlyContinue
        if ($smartCtl) {
            try {
                $scanOut = & $smartCtl.Source --scan 2>$null
                foreach ($line in @($scanOut)) {
                    if ($line -match "^(\S+)") {
                        $dev = $Matches[1]
                        $attrOut = & $smartCtl.Source -A $dev 2>$null
                        foreach ($al in @($attrOut)) {
                            if ($al -match "^\s*(5|168|197|198|199)\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+(\d+)") {
                                $id = $Matches[1]
                                $val = [int64]$Matches[2]
                                $smartSnap["${dev}_ID${id}"] = $val
                            }
                        }
                    }
                }
            } catch { }
        }

        $curDiskErr = if ($Context.ContainsKey("Telemetry") -and $null -ne $Context.Telemetry.DiskErrors7d) { [int]$Context.Telemetry.DiskErrors7d } else { -1 }
        $curAppErr  = if ($Context.ContainsKey("Telemetry") -and $null -ne $Context.Telemetry.AppErrors7d) { [int]$Context.Telemetry.AppErrors7d } else { -1 }
        $curWgUpd   = if ($Context.ContainsKey("Telemetry") -and $null -ne $Context.Telemetry.WinGetUpdatesCount) { [int]$Context.Telemetry.WinGetUpdatesCount } else { -1 }

        $curRamSpeed = 0
        try {
            $rm = @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue)
            if ($rm.Count -gt 0) {
                $curRamSpeed = [int](($rm | Measure-Object -Property ConfiguredClockSpeed -Maximum).Maximum)
            }
        } catch { }
        $curBiosVer = ""
        try {
            $cb = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
            if ($cb -and $cb.SMBIOSBIOSVersion) { $curBiosVer = [string]$cb.SMBIOSBIOSVersion }
        } catch { }
        $curGpuCount = 0
        try {
            $cg = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -and $_.Name -notmatch "Microsoft Basic|Remote|Parsec|Virtual" })
            $curGpuCount = $cg.Count
        } catch { }

        $current = [PSCustomObject]@{
            Timestamp          = (Get-Date -Format "o")
            ComputerName       = [string]$SystemInfo.ComputerName
            FreeGB_Sys         = [double]$SystemInfo.FreeSpaceGB
            DiskErrors7d       = $curDiskErr
            AppErrors7d        = $curAppErr
            WinGetUpdatesCount = $curWgUpd
            Errors             = [int]$Context.Stats.Errors
            Warnings           = [int]$Context.Stats.Warnings
            RamSpeedMTs        = $curRamSpeed
            BiosVersion        = $curBiosVer
            GpuCount           = $curGpuCount
            Smart              = $smartSnap
        }

        # Find previous run for THIS computer
        $prev = @($entries | Where-Object { $_.ComputerName -eq $SystemInfo.ComputerName }) | Select-Object -Last 1
        if ($prev) {
            $prevDateObj = $null
            $prevDate = try { $prevDateObj = [datetime]$prev.Timestamp; $prevDateObj.ToString("dd.MM.yyyy HH:mm") } catch { [string]$prev.Timestamp }
            $ageTxt = ""
            if ($prevDateObj) {
                $daysAgo = [int][Math]::Floor(((Get-Date) - $prevDateObj).TotalDays)
                if ($daysAgo -le 0) { $ageTxt = "heute" }
                elseif ($daysAgo -eq 1) { $ageTxt = "vor 1 Tag" }
                else { $ageTxt = "vor $daysAgo Tagen" }
            }
            $freeDelta = [Math]::Round($current.FreeGB_Sys - [double]$prev.FreeGB_Sys, 1)
            $sign = if ($freeDelta -ge 0) { "+" } else { "" }
            Write-EngineLog -Context $Context -Level "INFO" -Message "Verlauf vs. $prevDate -> Frei ($($SystemInfo.SystemDrive)): $($current.FreeGB_Sys) GB ($sign$freeDelta GB)"

            $deltaItems = @()
            $deltaLabel = if ($ageTxt) { "Seit letztem Lauf ($ageTxt, $prevDate)" } else { "Seit letztem Lauf ($prevDate)" }
            $deltaItems += "$($SystemInfo.SystemDrive) $($current.FreeGB_Sys) GB ($sign$freeDelta GB)"

            if ($prev.PSObject.Properties["Errors"] -and $null -ne $prev.Errors) {
                $prevErr = [int]$prev.Errors
                $deltaItems += "Fehler: $prevErr -> $($current.Errors)"
            }
            if ($prev.PSObject.Properties["Warnings"] -and $null -ne $prev.Warnings) {
                $prevWarn = [int]$prev.Warnings
                $deltaItems += "Hinweise: $prevWarn -> $($current.Warnings)"
            }
            if ($curWgUpd -ge 0 -and $prev.PSObject.Properties["WinGetUpdatesCount"] -and $null -ne $prev.WinGetUpdatesCount -and [int]$prev.WinGetUpdatesCount -ge 0) {
                $deltaItems += "WinGet-Updates: $([int]$prev.WinGetUpdatesCount) -> $curWgUpd"
            }
            if ($curDiskErr -ge 0 -and $prev.PSObject.Properties["DiskErrors7d"] -and $null -ne $prev.DiskErrors7d -and [int]$prev.DiskErrors7d -ge 0) {
                $deltaItems += "Disk-Fehler (7d): $([int]$prev.DiskErrors7d) -> $curDiskErr"
                $dDiff = $curDiskErr - [int]$prev.DiskErrors7d
                if ($dDiff -gt 0) {
                    Write-EngineLog -Context $Context -Level "WARN" -Message "VERLAUF-WARNUNG: Disk-Fehler (7 Tage) gestiegen: $($prev.DiskErrors7d) -> $curDiskErr (+$dDiff)!"
                    Add-EngineFinding -Context $Context -Module "Verlauf & Delta" -Status "Fehler" -Area "Disk-Fehler-Trend" -Message "Anstieg seit $prevDate`: $($prev.DiskErrors7d) -> $curDiskErr (+$dDiff)." -Action "SATA-Kabel & SMART prüfen!"
                } elseif ($dDiff -lt 0) {
                    Add-EngineFinding -Context $Context -Module "Verlauf & Delta" -Status "OK" -Area "Disk-Fehler-Trend" -Message "Verbessert seit $prevDate`: $($prev.DiskErrors7d) -> $curDiskErr." -Action "Keine nötig"
                }
            }

            # Real RAM-Fallback detection (v1.10.0)
            if ($curRamSpeed -gt 0 -and $prev.PSObject.Properties["RamSpeedMTs"] -and $null -ne $prev.RamSpeedMTs -and [int]$prev.RamSpeedMTs -gt 0) {
                $prevRam = [int]$prev.RamSpeedMTs
                if ($prevRam -gt ($curRamSpeed + 200)) {
                    $deltaItems += "RAM: $prevRam -> $curRamSpeed MT/s (FALLBACK!)"
                    $biosChanged = ($prev.PSObject.Properties["BiosVersion"] -and $prev.BiosVersion -and $curBiosVer -and $prev.BiosVersion -ne $curBiosVer)
                    $igpuBack = ($prev.PSObject.Properties["GpuCount"] -and $null -ne $prev.GpuCount -and [int]$prev.GpuCount -eq 1 -and $curGpuCount -ge 2)
                    $causeHint = if ($biosChanged) {
                        "BIOS-Update erkannt ($($prev.BiosVersion) -> $curBiosVer) — setzt EXPO/XMP planmäßig zurück."
                    } elseif ($igpuBack) {
                        "Auch die Onboard-GPU ist wieder aktiv — spricht für einen kompletten BIOS-/CMOS-Reset (oder leere BIOS-Batterie)."
                    } else {
                        "Andere BIOS-Settings blieben unverändert — spricht für fehlgeschlagenes Memory Training (AM5-Fallback nach Kaltstart/Absturz)."
                    }
                    Write-EngineLog -Context $Context -Level "WARN" -Message "RAM-FALLBACK erkannt seit $prevDate`: $prevRam -> $curRamSpeed MT/s! $causeHint"
                    Add-EngineFinding -Context $Context -Module "Verlauf & Delta" -Status "Hinweis" -Area "RAM-Fallback" -Message "$prevRam -> $curRamSpeed MT/s seit $prevDate. $causeHint" -Action "Im Tab 'Anleitungen' prüfen"
                } elseif ($curRamSpeed -gt ($prevRam + 200)) {
                    $deltaItems += "RAM: $prevRam -> $curRamSpeed MT/s"
                }
            }

            if ($freeDelta -le -10) {
                Add-EngineFinding -Context $Context -Module "Verlauf & Delta" -Status "Hinweis" -Area "Speicherplatz-Trend" -Message "Systemlaufwerk $($SystemInfo.SystemDrive) verlor $freeDelta GB seit $prevDate." -Action "Speicherplatz-Detektiv prüfen"
            }

            if ($smartSnap.Count -gt 0 -and $prev.Smart) {
                $smartChanged = $false
                foreach ($sk in $smartSnap.Keys) {
                    if ($prev.Smart.PSObject.Properties[$sk]) {
                        $oldVal = [int64]$prev.Smart.$sk
                        $newVal = [int64]$smartSnap[$sk]
                        if ($newVal -gt $oldVal) {
                            $smartChanged = $true
                            Write-EngineLog -Context $Context -Level "WARN" -Message "SMART-ALARM: $sk gestiegen ($oldVal -> $newVal)!"
                            Add-EngineFinding -Context $Context -Module "Verlauf & Delta" -Status "Fehler" -Area "SMART-Zähler" -Message "$sk stieg von $oldVal auf $newVal!" -Action "Datensicherung & Kabel/SSD prüfen!"
                        }
                    }
                }
                if (-not $smartChanged) { $deltaItems += "SMART-Zähler: stabil" }
                else { $deltaItems += "SMART-Zähler: GESTIEGEN!" }
            }

            $Context.HistoryDeltaItems = @($deltaItems)
            $Context.HistoryDeltaText = "$deltaLabel`: " + ($deltaItems -join " | ")
        } else {
            Write-EngineLog -Context $Context -Level "INFO" -Message "Verlauf gestartet: Erster Messpunkt für '$($SystemInfo.ComputerName)' gespeichert (Vergleich ab nächstem Lauf)."
            $Context.HistoryDeltaItems = @()
            $Context.HistoryDeltaText = "Erster Messpunkt gespeichert — Vergleich ab dem nächsten Lauf."
        }

        $entries = @($entries) + @($current)
        if ($entries.Count -gt 60) {
            $entries = @($entries | Select-Object -Last 60)
        }
        $json = $entries | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($HistoryPath, $json, [System.Text.Encoding]::UTF8)
    } catch {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Verlauf konnte nicht gespeichert werden: $($_.Exception.Message)"
    }
}

# ==============================================================================
# MAIN ORCHESTRATOR
# ==============================================================================

function New-CheckupContext {
    param(
        [ValidateSet("Check", "Repair")][string]$Mode = "Check",
        [bool]$ResetUpdateCache = $false,
        [bool]$IncludeUnknownPrograms = $false,
        [bool]$ForceSystemRepair = $false,
        [bool]$ExportAppList = $true,
        [bool]$DisableLanPowerSave = $false,
        [bool]$DisableUsbPowerSave = $false,
        [bool]$ExtendedCleanup = $false,
        [bool]$ConsoleOutput = $false
    )
    return [hashtable]::Synchronized(@{
        Mode                   = $Mode
        IsAdmin                = (Test-IsAdmin)
        ResetUpdateCache       = $ResetUpdateCache
        IncludeUnknownPrograms = $IncludeUnknownPrograms
        ForceSystemRepair      = $ForceSystemRepair
        ExportAppList          = $ExportAppList
        DisableLanPowerSave    = $DisableLanPowerSave
        DisableUsbPowerSave    = $DisableUsbPowerSave
        ExtendedCleanup        = $ExtendedCleanup
        ConsoleOutput          = $ConsoleOutput
        Telemetry              = [hashtable]::Synchronized(@{
            DiskErrors7d       = -1
            AppErrors7d        = -1
            WinGetUpdatesCount = -1
            TopCrashClues      = @()
        })
        CancelRequested        = $false
        CurrentProcess         = $null
        ProgressPercent        = 0
        CurrentStep            = "Bereit"
        RebootRecommended      = $false
        Running                = $true
        Done                   = $false
        HtmlReportPath         = ""
        LogReportPath          = ""
        ReportDir              = ""
        VerdictText            = ""
        HistoryDeltaText       = ""
        HistoryDeltaItems      = @()
        ErrorSummary           = ""
        LogLines               = (New-Object System.Collections.Concurrent.ConcurrentQueue[string])
        FindingsQueue          = (New-Object System.Collections.Concurrent.ConcurrentQueue[object])
        FullLog                = (New-Object System.Collections.Generic.List[string])
        Findings               = (New-Object System.Collections.Generic.List[object])
        Stats                  = [hashtable]::Synchronized(@{
            OK       = 0
            Warnings = 0
            Errors   = 0
            Fixed    = 0
        })
    })
}

function Invoke-CheckupSuite {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Context,
        [Parameter(Mandatory = $true)][string[]]$SelectedModules,
        [Parameter(Mandatory = $true)][string]$ReportDir
    )

    $startTime = Get-Date
    $Context.ReportDir = $ReportDir
    $sysInfo = Get-SystemOverviewInfo

    $modeLabel = if ($Context.Mode -eq "Repair") { "Pruefen & Reparieren" } else { "Nur Pruefen (Diagnose)" }
    Write-EngineLog -Context $Context -Level "STEP" -Message "=== Starte Win11 Checkup & Repair ($modeLabel) ==="
    Write-EngineLog -Context $Context -Level "INFO" -Message "System: $($sysInfo.OSCaption) $($sysInfo.DisplayVersion) (Build $($sysInfo.OSBuild)) | Admin: $($Context.IsAdmin)"

    if (-not $sysInfo.Win11Detected) {
        Write-EngineLog -Context $Context -Level "WARN" -Message "Hinweis: Build $($sysInfo.OSBuild) entspricht nicht Windows 11 (22000+). Skript laeuft dennoch im Kompatibilitaetsmodus."
    }

    $moduleMap = @{
        "RestorePoint"  = { param($c) Invoke-ModuleRestorePoint -Context $c }
        "SystemFiles"   = { param($c) Invoke-ModuleSystemFiles -Context $c }
        "DiskHealth"    = { param($c) Invoke-ModuleDiskHealth -Context $c }
        "Drivers"       = { param($c) Invoke-ModuleDrivers -Context $c }
        "Programs"      = { param($c) Invoke-ModulePrograms -Context $c }
        "WindowsUpdate" = { param($c) Invoke-ModuleWindowsUpdates -Context $c }
        "ServicesNet"   = { param($c) Invoke-ModuleServicesNetwork -Context $c }
        "Security"      = { param($c) Invoke-ModuleSecurityDefender -Context $c }
        "EventLog"       = { param($c) Invoke-ModuleEventLog -Context $c }
        "Cleanup"        = { param($c) Invoke-ModuleCleanup -Context $c }
        "HardwareGaming" = { param($c) Invoke-ModuleHardwareGaming -Context $c }
        "DiskOptimize"    = { param($c) Invoke-ModuleDiskOptimize -Context $c }
        "RegistryHygiene" = { param($c) Invoke-ModuleRegistryHygiene -Context $c }
    }

    $moduleTitles = @{
        "RestorePoint"   = "Wiederherstellungspunkt"
        "SystemFiles"    = "Systemdateien (DISM & SFC)"
        "DiskHealth"     = "Datenträger & SMART"
        "Drivers"        = "Treiber & Geräte"
        "Programs"       = "Programme & Apps (WinGet)"
        "WindowsUpdate"  = "Windows- & Treiber-Updates"
        "ServicesNet"    = "Dienste & Netzwerk"
        "Security"       = "Sicherheit & Defender"
        "EventLog"       = "Ereignisprotokoll"
        "Cleanup"        = "Temp & Cache-Bereinigung"
        "HardwareGaming" = "Hardware, GPU & Gaming-Check"
        "DiskOptimize"    = "Defragmentierung & TRIM"
        "RegistryHygiene" = "Registry-Reste"
    }

    # Execution order (RestorePoint always first, Cleanup & EventLog sensible order)
    $order = @("RestorePoint", "ServicesNet", "DiskHealth", "DiskOptimize", "SystemFiles", "Drivers", "HardwareGaming", "Cleanup", "RegistryHygiene", "WindowsUpdate", "Programs", "Security", "EventLog")
    $active = @($order | Where-Object { $SelectedModules -contains $_ })

    $total = $active.Count
    $idx = 0

    try {
        foreach ($key in $active) {
            if ($Context.CancelRequested) {
                Write-EngineLog -Context $Context -Level "WARN" -Message "=== Durchlauf vom Benutzer abgebrochen ==="
                break
            }
            $idx++
            $pct = [int][Math]::Round((($idx - 1) / [Math]::Max(1, $total)) * 95)
            $title = $moduleTitles[$key]
            Set-EngineProgress -Context $Context -Percent $pct -StepText "[$idx/$total] $title..."

            try {
                & $moduleMap[$key] $Context
            } catch {
                Write-EngineLog -Context $Context -Level "ERROR" -Message "Unerwarteter Fehler in Modul '$title': $($_.Exception.Message)"
                Add-EngineFinding -Context $Context -Module $title -Status "Fehler" -Area "Modul" -Message $_.Exception.Message -Action "Siehe Protokoll"
            }
        }

        $rb = Test-PendingReboot
        if ($rb.Pending) {
            $Context.RebootRecommended = $true
            Write-EngineLog -Context $Context -Level "WARN" -Message "Neustart empfohlen: $($rb.Reasons)"
        }

        $duration = (Get-Date) - $startTime
        $histPath = Join-Path (Split-Path -Parent $ReportDir) "config\history.json"
        if (-not $Context.CancelRequested) {
            Update-CheckupHistory -Context $Context -SystemInfo $sysInfo -HistoryPath $histPath
        }
        Set-EngineProgress -Context $Context -Percent 97 -StepText "Erstelle HTML-Bericht..."
        $reports = Export-CheckupReport -Context $Context -ReportDir $ReportDir -SystemInfo $sysInfo -Duration $duration
        $Context.HtmlReportPath = $reports.HtmlPath
        $Context.LogReportPath = $reports.LogPath

        Write-EngineLog -Context $Context -Level "OK" -Message "Bericht gespeichert: $($reports.HtmlPath)"
        if ($Context.VerdictText) {
            Write-EngineLog -Context $Context -Level "STEP" -Message "Gesamtbewertung: $($Context.VerdictText)"
        }
        Write-EngineLog -Context $Context -Level "STEP" -Message "=== Fertig! OK: $($Context.Stats.OK) | Repariert: $($Context.Stats.Fixed) | Hinweise: $($Context.Stats.Warnings) | Fehler: $($Context.Stats.Errors) ==="
        Set-EngineProgress -Context $Context -Percent 100 -StepText $(if ($Context.CancelRequested) { "Abgebrochen (Teilbericht erstellt)" } else { "Abgeschlossen!" })
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $Context.ErrorSummary = "$($_.Exception.Message) (Zeile $ln)"
        Write-EngineLog -Context $Context -Level "ERROR" -Message "Kritischer Fehler im Ablauf (Zeile $ln): $($_.Exception.Message)"
        Set-EngineProgress -Context $Context -Percent 100 -StepText "Fehler aufgetreten"
    } finally {
        $Context.Running = $false
        $Context.Done = $true
    }
}

function Send-DiscordNotification {
    param(
        [Parameter(Mandatory = $true)][string]$WebhookUrl,
        [Parameter(Mandatory = $true)][string]$Message
    )
    $cleanUrl = $WebhookUrl.Trim()
    if (-not ($cleanUrl -match "^https://(ptb\.|canary\.)?discord(app)?\.com/api/webhooks/[0-9]+/[A-Za-z0-9_\-]+$")) {
        throw "Ungültige Discord-Webhook-URL."
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    } catch { }
    $body = (@{ content = $Message } | ConvertTo-Json -Compress)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
    Invoke-RestMethod -Uri $cleanUrl -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 15 | Out-Null
}

# ==============================================================================
# v1.9.0: SICHERER UNINSTALLER & RESTE-DETEKTIV
# ==============================================================================

function Get-UninstallBlockTokens {
    return @(
        "windows", "microsoft", "system", "system32", "syswow64", "winsxs",
        "program files", "program files (x86)", "common files", "programdata",
        "appdata", "local", "roaming", "programs", "users", "public", "default",
        "packages", "temp", "cache", "logs", "backup", "backups", "data",
        "update", "updater", "updates", "setup", "install", "installer",
        "uninstall", "uninstaller", "launcher", "client", "server", "service",
        "services", "runtime", "runtimes", "redistributable", "redist", "driver",
        "drivers", "audio", "video", "media", "game", "games", "gaming", "app",
        "apps", "tool", "tools", "helper", "plugin", "plugins", "shared", "core",
        "bin", "lib", "config", "settings", "desktop", "documents", "downloads",
        "amd", "nvidia", "intel", "realtek", "asus", "asustek", "msi", "gigabyte",
        "asrock", "hp", "dell", "lenovo", "acer", "razer", "corsair", "logitech",
        "steelseries", "roccat", "google", "apple", "mozilla", "adobe", "valve",
        "steam", "epic", "epic games", "riot", "riot games", "rockstar", "ubisoft",
        "ea", "electronic arts", "oracle", "python", "node", "nodejs", "dotnet",
        "visual", "studio", "directx", "vulkan", "java", "software", "corp",
        "corporation", "inc", "ltd", "gmbh", "technologies", "technology",
        "international", "group", "studio", "studios", "digital", "interactive",
        "entertainment", "solutions", "systems", "networks", "labs", "online",
        "edition", "version", "home", "pro", "plus", "free", "lite", "mini",
        "standard", "premium", "ultimate", "extreme", "classic", "new", "beta",
        "x64", "x86", "win64", "win32", "amd64", "arm64", "64bit", "32bit", "bit"
    )
}

function Get-UninstallSearchTokens {
    param(
        [string]$AppName,
        [string]$Publisher
    )
    $blocked = Get-UninstallBlockTokens
    $primary = New-Object System.Collections.Generic.List[string]
    $vendor = New-Object System.Collections.Generic.List[string]

    $cleanName = ""
    if ($AppName) {
        $cleanName = $AppName -replace '\(.*?\)', ' '
        $cleanName = $cleanName -replace '\bv?\d+(\.\d+){1,4}\b', ' '
        $cleanName = $cleanName -replace '\b(x64|x86|win64|win32|64-bit|32-bit|64bit|32bit|deutsch|german|english|edition|build)\b', ' '
        $cleanName = ($cleanName -replace '[^A-Za-z0-9ÄÖÜäöüß\-\+\s\.]', ' ').Trim()
        $cleanName = ($cleanName -replace '\s+', ' ').Trim()
    }

    if ($cleanName -and $cleanName.Length -ge 4) {
        $lowFull = $cleanName.ToLowerInvariant()
        if ($blocked -notcontains $lowFull) {
            [void]$primary.Add($cleanName)
        }
        $compact = ($cleanName -replace '\s+', '')
        if ($compact.Length -ge 5 -and $compact.ToLowerInvariant() -ne $lowFull -and ($blocked -notcontains $compact.ToLowerInvariant())) {
            [void]$primary.Add($compact)
        }
        # First meaningful multi-char word (only if >= 5 chars and not generic)
        $parts = @($cleanName -split '\s+' | Where-Object { $_.Length -ge 5 -and ($blocked -notcontains $_.ToLowerInvariant()) })
        if ($parts.Count -eq 1 -and $parts[0] -notin $primary) {
            [void]$primary.Add($parts[0])
        } elseif ($parts.Count -ge 2) {
            $twoWord = "$($parts[0]) $($parts[1])"
            if ($twoWord.Length -ge 6 -and ($blocked -notcontains $twoWord.ToLowerInvariant()) -and $twoWord -notin $primary) {
                [void]$primary.Add($twoWord)
            }
            # Also add single word only if it's long & distinctive (>= 7 chars)
            if ($parts[0].Length -ge 7 -and $parts[0] -notin $primary) {
                [void]$primary.Add($parts[0])
            }
        }
    }

    if ($Publisher) {
        $cleanPub = $Publisher -replace '\b(Inc\.?|Ltd\.?|LLC|GmbH|AG|SE|Corp\.?|Corporation|Co\.?|Pty\.?|Pte\.?|S\.A\.?|B\.V\.?|Software|Technologies|Technology|Entertainment|Interactive|Studios?)\b', ' '
        $cleanPub = ($cleanPub -replace '[^A-Za-z0-9ÄÖÜäöüß\-\s]', ' ').Trim()
        $cleanPub = ($cleanPub -replace '\s+', ' ').Trim()
        if ($cleanPub.Length -ge 4 -and ($blocked -notcontains $cleanPub.ToLowerInvariant())) {
            [void]$vendor.Add($cleanPub)
        }
    }

    return [PSCustomObject]@{
        Primary = @($primary | Select-Object -Unique)
        Vendor  = @($vendor | Select-Object -Unique)
    }
}

function Test-UninstallNameMatch {
    param(
        [string]$Candidate,
        [string]$Token
    )
    if (-not $Candidate -or -not $Token) { return $false }
    $c = $Candidate.Trim().ToLowerInvariant()
    $t = $Token.Trim().ToLowerInvariant()
    if ($c.Length -lt 3 -or $t.Length -lt 4) { return $false }
    if ($c -eq $t) { return $true }
    $esc = [regex]::Escape($t)
    # Match whole token/phrase bounded by non-alphanumerics or start/end
    if ($c -match "(^|[\s\-_\.\(\)\\])$esc([\s\-_\.\(\)\\]|$)") { return $true }
    # Compact match (e.g. "EpicGames" vs "Epic Games") for longer tokens
    if ($t.Length -ge 7) {
        $cNoSp = $c -replace '[\s\-_\.]', ''
        $tNoSp = $t -replace '[\s\-_\.]', ''
        if ($tNoSp.Length -ge 7 -and $cNoSp -eq $tNoSp) { return $true }
    }
    return $false
}

function Get-UninstallRiskNote {
    param(
        [string]$Name,
        [string]$Publisher
    )
    $blob = "$Name $Publisher"
    if ($blob -match "Visual C\+\+|Windows App Runtime|\.NET Runtime|\.NET Desktop|Microsoft Edge WebView2|DirectX") {
        return "System-Runtime! Andere Spiele oder Programme benötigen dieses Paket häufig."
    }
    if ($blob -match "Riot Vanguard|EasyAntiCheat|BattlEye|Ricochet|Anti-Cheat|AntiCheat") {
        return "Anti-Cheat / Kernel-Treiber: bitte bevorzugt über den offiziellen Spiele-Launcher/Uninstaller entfernen."
    }
    if ($blob -match "NVIDIA.*(Driver|Treiber|PhysX)|AMD Software|AMD Chipset|Adrenalin|Realtek.*Audio|Intel.*(Graphics|Chipset|Wi-Fi|Bluetooth)") {
        return "Hardware-Treiber: nach dem Entfernen ggf. Hersteller-Neuinstallation oder Neustart nötig."
    }
    if ($blob -match "Microsoft 365|Microsoft Office|Norton|Kaspersky|Bitdefender|Avast|AVG|McAfee|ESET|Malwarebytes") {
        return "Große Suite / Sicherheitssoftware: offizielle Deinstallation + ggf. Hersteller-Removal-Tool nutzen."
    }
    return ""
}

function Get-InstalledProgramsList {
    param(
        [switch]$IncludeStoreApps
    )
    $results = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $regRoots = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )

    foreach ($root in $regRoots) {
        $entries = @(Get-ItemProperty -Path $root -ErrorAction SilentlyContinue)
        foreach ($e in $entries) {
            if (-not $e.PSObject.Properties["DisplayName"]) { continue }
            $name = ([string]$e.DisplayName).Trim()
            if (-not $name) { continue }

            # Skip hidden system components / Windows hotfixes / parent sub-items
            if ($e.PSObject.Properties["SystemComponent"] -and $e.SystemComponent -eq 1) { continue }
            if ($e.PSObject.Properties["ParentKeyName"] -and [string]$e.ParentKeyName) { continue }
            if ($e.PSObject.Properties["ReleaseType"] -and ([string]$e.ReleaseType -match "Update|Hotfix|Security")) { continue }

            $uninst = if ($e.PSObject.Properties["UninstallString"]) { ([string]$e.UninstallString).Trim() } else { "" }
            $qUninst = if ($e.PSObject.Properties["QuietUninstallString"]) { ([string]$e.QuietUninstallString).Trim() } else { "" }
            if (-not $uninst -and -not $qUninst) { continue }

            $pub = if ($e.PSObject.Properties["Publisher"]) { ([string]$e.Publisher).Trim() } else { "" }
            $ver = if ($e.PSObject.Properties["DisplayVersion"]) { ([string]$e.DisplayVersion).Trim() } else { "" }
            $loc = if ($e.PSObject.Properties["InstallLocation"]) { ([string]$e.InstallLocation).Trim() } else { "" }
            $sizeKb = 0
            if ($e.PSObject.Properties["EstimatedSize"] -and $e.EstimatedSize) {
                try { $sizeKb = [double]$e.EstimatedSize } catch { $sizeKb = 0 }
            }
            $sizeTxt = if ($sizeKb -gt 0) {
                if ($sizeKb -ge 1048576) { "{0:N1} GB" -f ($sizeKb / 1048576.0) } else { "{0:N0} MB" -f ($sizeKb / 1024.0) }
            } else { "—" }

            $dedupKey = "$($name.ToLowerInvariant())|$($ver.ToLowerInvariant())|$($pub.ToLowerInvariant())"
            if ($seen.ContainsKey($dedupKey)) { continue }
            $seen[$dedupKey] = $true

            $regPath = ""
            if ($e.PSObject.Properties["PSPath"]) {
                $regPath = ([string]$e.PSPath) -replace "^Microsoft\.PowerShell\.Core\\Registry::", ""
            }

            $results.Add([PSCustomObject]@{
                Name                 = $name
                Publisher            = $pub
                Version              = $ver
                SizeText             = $sizeTxt
                SizeKB               = $sizeKb
                Source               = "Win32"
                InstallLocation      = $loc
                UninstallString      = $uninst
                QuietUninstallString = $qUninst
                RegPath              = $regPath
                PackageFullName      = ""
                RiskNote             = (Get-UninstallRiskNote -Name $name -Publisher $pub)
            })
        }
    }

    if ($IncludeStoreApps) {
        try {
            $appx = @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object {
                -not $_.IsFramework -and -not $_.NonRemovable -and $_.SignatureKind -ne "System" -and $_.Name
            })
            foreach ($a in $appx) {
                $aName = [string]$a.Name
                $aPub = if ($a.Publisher) { ([string]$a.Publisher) -replace '^CN=([^,]+).*$', '$1' } else { "" }
                $aVer = [string]$a.Version
                $prettyName = $aName -replace '^Microsoft\.', 'Microsoft ' -replace '\.', ' '
                $dedupKey = "appx|$($aName.ToLowerInvariant())"
                if ($seen.ContainsKey($dedupKey)) { continue }
                $seen[$dedupKey] = $true
                $results.Add([PSCustomObject]@{
                    Name                 = $prettyName.Trim()
                    Publisher            = $aPub.Trim()
                    Version              = $aVer
                    SizeText             = "—"
                    SizeKB               = 0
                    Source               = "Store"
                    InstallLocation      = [string]$a.InstallLocation
                    UninstallString      = ""
                    QuietUninstallString = ""
                    RegPath              = ""
                    PackageFullName      = [string]$a.PackageFullName
                    RiskNote             = ""
                })
            }
        } catch { }
    }

    return @($results | Sort-Object Name)
}

function Get-DirectorySizeMB {
    param([string]$Path)
    try {
        $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { return 0.0 }
        return [math]::Round(($sum / 1MB), 1)
    } catch {
        return 0.0
    }
}

function Test-IsProtectedFolderPath {
    param([string]$Path)
    if (-not $Path) { return $true }
    $norm = $Path.Trim().TrimEnd('\').ToLowerInvariant()
    if ($norm.Length -lt 6) { return $true }
    $protectedExact = @(
        "c:", "c:\windows", "c:\windows\system32", "c:\windows\syswow64",
        "c:\program files", "c:\program files (x86)", "c:\program files\common files",
        "c:\program files (x86)\common files", "c:\programdata", "c:\users",
        $env:USERPROFILE.ToLowerInvariant().TrimEnd('\'),
        $env:LOCALAPPDATA.ToLowerInvariant().TrimEnd('\'),
        $env:APPDATA.ToLowerInvariant().TrimEnd('\'),
        "$($env:LOCALAPPDATA.ToLowerInvariant().TrimEnd('\'))\programs",
        $env:TEMP.ToLowerInvariant().TrimEnd('\')
    )
    if ($protectedExact -contains $norm) { return $true }
    if ($norm -match '^[a-z]:\\windows(\\|$)') { return $true }
    if ($norm -match '^[a-z]:\\program files( \(x86\))?\\microsoft(\\|$)') { return $true }
    if ($norm -match '^[a-z]:\\programdata\\microsoft(\\|$)') { return $true }
    return $false
}

function Find-ProgramLeftovers {
    param(
        [Parameter(Mandatory = $true)][string]$AppName,
        [string]$Publisher = "",
        [string]$InstallLocation = "",
        [object[]]$AllInstalledApps = @()
    )

    $findings = New-Object System.Collections.Generic.List[object]
    $seenTargets = @{}
    $tok = Get-UninstallSearchTokens -AppName $AppName -Publisher $Publisher
    $primaryTokens = @($tok.Primary)
    $vendorTokens = @($tok.Vendor)

    # Check whether other currently installed apps still belong to the same publisher
    $vendorStillUsed = $false
    if ($Publisher -and $AllInstalledApps.Count -gt 0) {
        $pubLow = $Publisher.Trim().ToLowerInvariant()
        $appLow = $AppName.Trim().ToLowerInvariant()
        $siblings = @($AllInstalledApps | Where-Object {
            $_.Publisher -and $_.Publisher.Trim().ToLowerInvariant() -eq $pubLow -and
            $_.Name.Trim().ToLowerInvariant() -ne $appLow
        })
        if ($siblings.Count -gt 0) { $vendorStillUsed = $true }
    }

    $addFinding = {
        param([bool]$Sel, [string]$Conf, [string]$Area, [string]$Target, [string]$Detail)
        $key = "$Area|$($Target.ToLowerInvariant())"
        if ($seenTargets.ContainsKey($key)) { return }
        $seenTargets[$key] = $true
        $findings.Add([PSCustomObject]@{
            Selected   = $Sel
            Confidence = $Conf
            Area       = $Area
            Target     = $Target
            Detail     = $Detail
        })
    }

    # 1) Exact InstallLocation (if still left behind and safe)
    if ($InstallLocation) {
        $cleanLoc = $InstallLocation.Trim().Trim('"').TrimEnd('\')
        if ($cleanLoc -and (Test-Path -LiteralPath $cleanLoc) -and -not (Test-IsProtectedFolderPath -Path $cleanLoc)) {
            $sz = Get-DirectorySizeMB -Path $cleanLoc
            & $addFinding $true "Sicher" "Ordner" $cleanLoc "Installationsordner ($sz MB)"
        }
    }

    # 2) Common program & data folders (top-level + 1 level inside vendor folder if vendor matches)
    $scanDirs = @(
        @{ Path = $env:ProgramFiles; Label = "Programme" },
        @{ Path = ${env:ProgramFiles(x86)}; Label = "Programme (x86)" },
        @{ Path = $env:ProgramData; Label = "ProgramData" },
        @{ Path = $env:LOCALAPPDATA; Label = "AppData\Local" },
        @{ Path = $env:APPDATA; Label = "AppData\Roaming" },
        @{ Path = (Join-Path $env:LOCALAPPDATA "Programs"); Label = "Local\Programs" }
    )

    foreach ($sd in $scanDirs) {
        if (-not $sd.Path -or -not (Test-Path -LiteralPath $sd.Path)) { continue }
        $dirs = @(Get-ChildItem -LiteralPath $sd.Path -Directory -ErrorAction SilentlyContinue)
        foreach ($d in $dirs) {
            if (Test-IsProtectedFolderPath -Path $d.FullName) { continue }
            $matchedPrimary = $false
            foreach ($pt in $primaryTokens) {
                if (Test-UninstallNameMatch -Candidate $d.Name -Token $pt) { $matchedPrimary = $true; break }
            }
            if ($matchedPrimary) {
                $sz = Get-DirectorySizeMB -Path $d.FullName
                & $addFinding $true "Sicher" "Ordner" $d.FullName "In $($sd.Label) ($sz MB)"
                continue
            }
            $matchedVendor = $false
            foreach ($vt in $vendorTokens) {
                if (Test-UninstallNameMatch -Candidate $d.Name -Token $vt) { $matchedVendor = $true; break }
            }
            if ($matchedVendor) {
                # Scan 1 level deeper for exact app subfolder
                $subHits = 0
                $subDirs = @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)
                foreach ($sub in $subDirs) {
                    if (Test-IsProtectedFolderPath -Path $sub.FullName) { continue }
                    foreach ($pt in $primaryTokens) {
                        if (Test-UninstallNameMatch -Candidate $sub.Name -Token $pt) {
                            $sz = Get-DirectorySizeMB -Path $sub.FullName
                            & $addFinding $true "Sicher" "Ordner" $sub.FullName "Unterordner von $($d.Name) ($sz MB)"
                            $subHits++
                            break
                        }
                    }
                }
                if ($subHits -eq 0 -and -not $vendorStillUsed) {
                    $sz = Get-DirectorySizeMB -Path $d.FullName
                    & $addFinding $false "Prüfen" "Ordner" $d.FullName "Hersteller-Ordner in $($sd.Label) ($sz MB) — bitte kurz prüfen"
                } elseif ($vendorStillUsed -and $subHits -eq 0) {
                    & $addFinding $false "Nur Info" "Ordner" $d.FullName "Hersteller wird noch von anderer installierter App genutzt"
                }
            }
        }
    }

    # 3) Registry Software keys (direct children + 1 level inside vendor key)
    $regBases = @(
        "HKCU:\Software",
        "HKLM:\SOFTWARE",
        "HKLM:\SOFTWARE\WOW6432Node"
    )
    foreach ($rb in $regBases) {
        if (-not (Test-Path -LiteralPath $rb)) { continue }
        $subKeys = @(Get-ChildItem -LiteralPath $rb -ErrorAction SilentlyContinue)
        foreach ($sk in $subKeys) {
            $kName = $sk.PSChildName
            if (-not $kName) { continue }
            $displayKey = $sk.Name
            if ($displayKey -match "\\(Microsoft|Classes|Policies|Clients|RegisteredApplications|Windows)(\\|$)") { continue }

            $matchedPrimary = $false
            foreach ($pt in $primaryTokens) {
                if (Test-UninstallNameMatch -Candidate $kName -Token $pt) { $matchedPrimary = $true; break }
            }
            if ($matchedPrimary) {
                & $addFinding $true "Sicher" "Registry" $displayKey "Programm-Eintrag (Backup wird vorher erstellt)"
                continue
            }
            $matchedVendor = $false
            foreach ($vt in $vendorTokens) {
                if (Test-UninstallNameMatch -Candidate $kName -Token $vt) { $matchedVendor = $true; break }
            }
            if ($matchedVendor) {
                $childHits = 0
                $children = @(Get-ChildItem -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue)
                foreach ($ch in $children) {
                    foreach ($pt in $primaryTokens) {
                        if (Test-UninstallNameMatch -Candidate $ch.PSChildName -Token $pt) {
                            & $addFinding $true "Sicher" "Registry" $ch.Name "Untereintrag von $kName (Backup wird vorher erstellt)"
                            $childHits++
                            break
                        }
                    }
                }
                if ($childHits -eq 0 -and -not $vendorStillUsed) {
                    & $addFinding $false "Prüfen" "Registry" $displayKey "Hersteller-Schlüssel — bitte nur entfernen, wenn keine andere App davon genutzt wird"
                }
            }
        }
    }

    # 4) Orphaned Uninstall registry entries matching exact app name (only if InstallLocation gone or scan-only)
    $uninstRoots = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"
    )
    foreach ($ur in $uninstRoots) {
        if (-not (Test-Path -LiteralPath $ur)) { continue }
        foreach ($uk in @(Get-ChildItem -LiteralPath $ur -ErrorAction SilentlyContinue)) {
            $props = Get-ItemProperty -LiteralPath $uk.PSPath -ErrorAction SilentlyContinue
            if (-not $props -or -not $props.PSObject.Properties["DisplayName"]) { continue }
            $dn = ([string]$props.DisplayName).Trim()
            if (-not $dn) { continue }
            $hit = ($dn.ToLowerInvariant() -eq $AppName.Trim().ToLowerInvariant())
            if (-not $hit) {
                foreach ($pt in $primaryTokens) {
                    if (Test-UninstallNameMatch -Candidate $dn -Token $pt) { $hit = $true; break }
                }
            }
            if ($hit) {
                & $addFinding $false "Prüfen" "Registry" $uk.Name "Uninstall-Eintrag: '$dn' (nur löschen, wenn App bereits deinstalliert ist!)"
            }
        }
    }

    # 5) Autostart (Run / RunOnce + Startup folders)
    $runKeys = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"
    )
    foreach ($rk in $runKeys) {
        if (-not (Test-Path -LiteralPath $rk)) { continue }
        $rp = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
        if (-not $rp) { continue }
        foreach ($pp in $rp.PSObject.Properties) {
            if ($pp.Name -match "^PS(Path|ParentPath|ChildName|Drive|Provider)$") { continue }
            $val = [string]$pp.Value
            $hit = $false
            foreach ($pt in $primaryTokens) {
                if ((Test-UninstallNameMatch -Candidate $pp.Name -Token $pt) -or ($val -and (Test-UninstallNameMatch -Candidate $val -Token $pt))) {
                    $hit = $true; break
                }
            }
            if (-not $hit -and $InstallLocation -and $val -and $val.ToLowerInvariant().Contains($InstallLocation.Trim().Trim('"').ToLowerInvariant())) {
                $hit = $true
            }
            if ($hit) {
                $regDisp = ($rk -replace '^HKCU:', 'HKEY_CURRENT_USER' -replace '^HKLM:', 'HKEY_LOCAL_MACHINE') + "::" + $pp.Name
                & $addFinding $true "Sicher" "Autostart" $regDisp "Autostart-Wert: $($pp.Value)"
            }
        }
    }

    foreach ($sf in @([Environment]::GetFolderPath("Startup"), [Environment]::GetFolderPath("CommonStartup"))) {
        if (-not $sf -or -not (Test-Path -LiteralPath $sf)) { continue }
        foreach ($lf in @(Get-ChildItem -LiteralPath $sf -File -ErrorAction SilentlyContinue)) {
            $hit = $false
            foreach ($pt in $primaryTokens) {
                if (Test-UninstallNameMatch -Candidate $lf.BaseName -Token $pt) { $hit = $true; break }
            }
            if ($hit) {
                & $addFinding $true "Sicher" "Autostart" $lf.FullName "Autostart-Verknüpfung (geht in Papierkorb)"
            }
        }
    }

    # 6) Desktop & Start Menu shortcuts (.lnk)
    $shortcutDirs = @(
        [Environment]::GetFolderPath("Desktop"),
        [Environment]::GetFolderPath("CommonDesktopDirectory"),
        [Environment]::GetFolderPath("StartMenu"),
        [Environment]::GetFolderPath("CommonStartMenu")
    )
    $wsShell = $null
    try { $wsShell = New-Object -ComObject WScript.Shell } catch { }
    foreach ($scd in $shortcutDirs) {
        if (-not $scd -or -not (Test-Path -LiteralPath $scd)) { continue }
        foreach ($lnk in @(Get-ChildItem -LiteralPath $scd -Recurse -Filter "*.lnk" -File -ErrorAction SilentlyContinue)) {
            $hit = $false
            $lnkTarget = ""
            foreach ($pt in $primaryTokens) {
                if (Test-UninstallNameMatch -Candidate $lnk.BaseName -Token $pt) { $hit = $true; break }
            }
            if (-not $hit -and $wsShell -and $InstallLocation) {
                try {
                    $lnkTarget = [string]$wsShell.CreateShortcut($lnk.FullName).TargetPath
                    if ($lnkTarget -and $lnkTarget.ToLowerInvariant().Contains($InstallLocation.Trim().Trim('"').ToLowerInvariant())) {
                        $hit = $true
                    }
                } catch { }
            }
            if ($hit) {
                & $addFinding $true "Sicher" "Verknüpfung" $lnk.FullName "Desktop-/Startmenü-Verknüpfung (geht in Papierkorb)"
            }
        }
    }

    # 7) Scheduled Tasks (non-Microsoft)
    try {
        $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike "\Microsoft\*" })
        foreach ($t in $tasks) {
            $tName = [string]$t.TaskName
            $tActs = ""
            try { $tActs = (@($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join " ") } catch { }
            $hit = $false
            foreach ($pt in $primaryTokens) {
                if ((Test-UninstallNameMatch -Candidate $tName -Token $pt) -or ($tActs -and (Test-UninstallNameMatch -Candidate $tActs -Token $pt))) {
                    $hit = $true; break
                }
            }
            if ($hit) {
                $fullTask = "$($t.TaskPath)$tName"
                & $addFinding $false "Prüfen" "Geplante Aufgabe" $fullTask "Aufgabe: $tActs"
            }
        }
    } catch { }

    # 8) Non-system Windows Services
    try {
        $svcs = @(Get-CimInstance -ClassName Win32_Service -ErrorAction SilentlyContinue)
        foreach ($sv in $svcs) {
            $sPath = [string]$sv.PathName
            if (-not $sPath -or $sPath -match "svchost\.exe|\\windows\\system32\\") { continue }
            $hit = $false
            foreach ($pt in $primaryTokens) {
                if ((Test-UninstallNameMatch -Candidate ([string]$sv.DisplayName) -Token $pt) -or (Test-UninstallNameMatch -Candidate $sPath -Token $pt)) {
                    $hit = $true; break
                }
            }
            if ($hit) {
                & $addFinding $false "Prüfen" "Windows-Dienst" ([string]$sv.Name) "$($sv.DisplayName) — Status: $($sv.State) ($sPath)"
            }
        }
    } catch { }

    # 9) Read-only DriverStore info check (never auto-checked!)
    try {
        $drvs = @(Get-WindowsDriver -Online -ErrorAction SilentlyContinue)
        foreach ($dr in $drvs) {
            $hit = $false
            foreach ($pt in ($primaryTokens + $vendorTokens)) {
                if ((Test-UninstallNameMatch -Candidate ([string]$dr.ProviderName) -Token $pt) -or (Test-UninstallNameMatch -Candidate ([string]$dr.OriginalFileName) -Token $pt)) {
                    $hit = $true; break
                }
            }
            if ($hit) {
                $dLeaf = [System.IO.Path]::GetFileName([string]$dr.OriginalFileName)
                & $addFinding $false "Nur Info" "Treiberpaket (Info)" "$($dr.Driver) ($dLeaf)" "Hersteller: $($dr.ProviderName), v$($dr.Version) — wird nicht automatisch gelöscht"
            }
        }
    } catch { }

    # Sort: Sicher first, then Prüfen, then Nur Info
    $orderMap = @{ "Sicher" = 1; "Prüfen" = 2; "Nur Info" = 3 }
    return @($findings | Sort-Object @{ Expression = { if ($orderMap.ContainsKey($_.Confidence)) { $orderMap[$_.Confidence] } else { 9 } } }, Area, Target)
}

function Invoke-SafeLeftoverCleanup {
    param(
        [Parameter(Mandatory = $true)][object[]]$Items,
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)][string]$BackupRoot
    )
    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue

    $safeName = ($AppName -replace '[^A-Za-z0-9_\-\.]', '_').Trim('_')
    if (-not $safeName) { $safeName = "Programm" }
    if ($safeName.Length -gt 40) { $safeName = $safeName.Substring(0, 40) }
    $ts = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
    $backupDir = Join-Path $BackupRoot "${safeName}_${ts}"
    New-Item -Path $backupDir -ItemType Directory -Force | Out-Null
    $logPath = Join-Path $backupDir "Uninstall_Protokoll.txt"
    $logLines = New-Object System.Collections.Generic.List[string]
    $logLines.Add("Win11 Checkup & Repair — Sichere Reste-Bereinigung ($ts)")
    $logLines.Add("Programm: $AppName")
    $logLines.Add("Backup-Ordner: $backupDir")
    $logLines.Add("------------------------------------------------------------")

    $removed = 0
    $skipped = 0
    $errors = 0
    $regIdx = 0

    foreach ($it in $Items) {
        if (-not $it.Selected) { continue }
        $area = [string]$it.Area
        $target = [string]$it.Target

        if ($it.Confidence -eq "Nur Info" -or $area -eq "Treiberpaket (Info)") {
            $skipped++
            $logLines.Add("[SKIP] $area | $target (Nur Info — wird nicht automatisch gelöscht)")
            continue
        }

        try {
            if ($area -eq "Ordner") {
                if (Test-IsProtectedFolderPath -Path $target) {
                    $skipped++
                    $logLines.Add("[BLOCK] Geschützter Ordner übersprungen: $target")
                    continue
                }
                if (Test-Path -LiteralPath $target) {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($target, 'OnlyErrorDialogs', 'SendToRecycleBin')
                    $removed++
                    $logLines.Add("[OK -> Papierkorb] Ordner: $target")
                } else {
                    $skipped++
                    $logLines.Add("[INFO] Nicht mehr vorhanden: $target")
                }
            } elseif ($area -eq "Verknüpfung" -or ($area -eq "Autostart" -and $target -notmatch "::")) {
                if (Test-Path -LiteralPath $target) {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($target, 'OnlyErrorDialogs', 'SendToRecycleBin')
                    $removed++
                    $logLines.Add("[OK -> Papierkorb] Datei: $target")
                } else {
                    $skipped++
                    $logLines.Add("[INFO] Nicht mehr vorhanden: $target")
                }
            } elseif ($area -eq "Autostart" -and $target -match "^(.+)::(.+)$") {
                $rkRaw = $Matches[1]
                $valName = $Matches[2]
                $regIdx++
                $bakFile = Join-Path $backupDir "Autostart_${regIdx}.reg"
                & reg.exe export "$rkRaw" "$bakFile" /y 2>$null | Out-Null
                $psKey = $rkRaw -replace '^HKEY_CURRENT_USER', 'HKCU:' -replace '^HKEY_LOCAL_MACHINE', 'HKLM:'
                if (Test-Path -LiteralPath $psKey) {
                    Remove-ItemProperty -LiteralPath $psKey -Name $valName -ErrorAction Stop
                    $removed++
                    $logLines.Add("[OK + Backup] Autostart-Wert entfernt: $target (Backup: Autostart_${regIdx}.reg)")
                } else {
                    $skipped++
                }
            } elseif ($area -eq "Registry") {
                $regIdx++
                $bakFile = Join-Path $backupDir "Registry_${regIdx}.reg"
                & reg.exe export "$target" "$bakFile" /y 2>$null | Out-Null
                $psKey = $target -replace '^HKEY_CURRENT_USER', 'HKCU:' -replace '^HKEY_LOCAL_MACHINE', 'HKLM:' -replace '^HKEY_USERS', 'Registry::HKEY_USERS'
                if ($psKey -match "^(HKCU:|HKLM:)\\(Software|SOFTWARE)\\?$") {
                    $skipped++
                    $logLines.Add("[BLOCK] Hauptzweig geschützt: $target")
                    continue
                }
                if (Test-Path -LiteralPath $psKey) {
                    Remove-Item -LiteralPath $psKey -Recurse -Force -ErrorAction Stop
                    $removed++
                    $logLines.Add("[OK + Backup] Registry entfernt: $target (Backup: Registry_${regIdx}.reg)")
                } else {
                    $skipped++
                    $logLines.Add("[INFO] Registry-Schlüssel nicht mehr vorhanden: $target")
                }
            } elseif ($area -eq "Geplante Aufgabe") {
                $splitIdx = $target.LastIndexOf('\')
                $tPath = if ($splitIdx -ge 0) { $target.Substring(0, $splitIdx + 1) } else { "\" }
                $tName = if ($splitIdx -ge 0) { $target.Substring($splitIdx + 1) } else { $target }
                Unregister-ScheduledTask -TaskPath $tPath -TaskName $tName -Confirm:$false -ErrorAction Stop
                $removed++
                $logLines.Add("[OK] Geplante Aufgabe entfernt: $target")
            } elseif ($area -eq "Windows-Dienst") {
                Stop-Service -Name $target -Force -ErrorAction SilentlyContinue
                $scOut = & sc.exe delete "$target" 2>&1
                if ($LASTEXITCODE -eq 0) {
                    $removed++
                    $logLines.Add("[OK] Dienst entfernt: $target")
                } else {
                    $errors++
                    $logLines.Add("[FEHLER] Dienst konnte nicht gelöscht werden ($target): $scOut")
                }
            }
        } catch {
            $errors++
            $logLines.Add("[FEHLER] $area | $target -> $($_.Exception.Message)")
        }
    }

    $logLines.Add("------------------------------------------------------------")
    $logLines.Add("Zusammenfassung: Entfernt=$removed | Übersprungen=$skipped | Fehler=$errors")
    [System.IO.File]::WriteAllLines($logPath, $logLines.ToArray(), [System.Text.Encoding]::UTF8)

    return [PSCustomObject]@{
        Removed   = $removed
        Skipped   = $skipped
        Errors    = $errors
        BackupDir = $backupDir
        LogPath   = $logPath
    }
}

function Start-ProgramUninstaller {
    param(
        [Parameter(Mandatory = $true)]$Program,
        [bool]$CreateRestorePoint = $true
    )
    if ($CreateRestorePoint) {
        try {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
            $desc = "Vor Deinstallation: $($Program.Name)"
            if ($desc.Length -gt 60) { $desc = $desc.Substring(0, 60) }
            Checkpoint-Computer -Description $desc -RestorePointType "APPLICATION_UNINSTALL" -ErrorAction SilentlyContinue
        } catch { }
    }

    if ($Program.Source -eq "Store" -and $Program.PackageFullName) {
        Remove-AppxPackage -Package $Program.PackageFullName -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Message = "Store-App '$($Program.Name)' wurde entfernt." }
    }

    $cmd = ([string]$Program.UninstallString).Trim()
    if (-not $cmd) {
        return [PSCustomObject]@{ Success = $false; Message = "Kein offizieller Deinstallations-Befehl hinterlegt." }
    }

    # Convert MSI /I{GUID} to /X{GUID} so it actually uninstalls instead of opening Modify/Repair
    if ($cmd -match "msiexec") {
        $cmd = $cmd -replace '/I(\s*\{)', '/X$1' -replace '/i(\s*\{)', '/X$1'
        $p = Start-Process -FilePath "cmd.exe" -ArgumentList "/c $cmd" -Wait -PassThru -ErrorAction Stop
        return [PSCustomObject]@{ Success = ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010); Message = "Deinstaller beendet (Exitcode $($p.ExitCode))." }
    }

    # Run official Win32 uninstaller visibly and wait for completion (avoid cmd.exe quote pitfalls)
    if ($cmd -match '^"([^"]+)"\s*(.*)$') {
        $exe = $Matches[1]
        $rest = $Matches[2].Trim()
        if (Test-Path -LiteralPath $exe) {
            if ($rest) {
                $p = Start-Process -FilePath $exe -ArgumentList $rest -Wait -PassThru -ErrorAction Stop
            } else {
                $p = Start-Process -FilePath $exe -Wait -PassThru -ErrorAction Stop
            }
            return [PSCustomObject]@{ Success = ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010); Message = "Deinstaller beendet (Exitcode $($p.ExitCode))." }
        }
    } elseif ($cmd -match '^([A-Za-z]:\\.+?\.exe)\s*(.*)$') {
        $exe = $Matches[1]
        $rest = $Matches[2].Trim()
        if (Test-Path -LiteralPath $exe) {
            if ($rest) {
                $p = Start-Process -FilePath $exe -ArgumentList $rest -Wait -PassThru -ErrorAction Stop
            } else {
                $p = Start-Process -FilePath $exe -Wait -PassThru -ErrorAction Stop
            }
            return [PSCustomObject]@{ Success = ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010); Message = "Deinstaller beendet (Exitcode $($p.ExitCode))." }
        }
    }

    $p = Start-Process -FilePath "cmd.exe" -ArgumentList "/c `"$cmd`"" -Wait -PassThru -ErrorAction Stop
    return [PSCustomObject]@{ Success = ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010); Message = "Deinstaller beendet (Exitcode $($p.ExitCode))." }
}

# ==============================================================================
# v1.10.0: HARDWARE-SPEZIFISCHE ANLEITUNGEN (ECHT GEPRÜFT, NICHT GERATEN!)
# ==============================================================================

function Get-BiosMenuInstructions {
    param(
        [string]$BoardVendor,
        [bool]$IsAmdCpu,
        [bool]$IsDdr5
    )
    $v = ($BoardVendor + "").ToLowerInvariant()
    $profileName = if ($IsAmdCpu -and $IsDdr5) { "EXPO I" } elseif ($IsAmdCpu) { "DOCP / XMP I" } else { "XMP I" }

    if ($v -match "asus|asustek") {
        return [PSCustomObject]@{
            Known      = $true
            Vendor     = "ASUS"
            EnterKey   = "Entf oder F2"
            RamPath    = "F7 (Advanced Mode) -> Ai Tweaker -> Ai Overclock Tuner -> $profileName"
            McrPath    = "Ai Tweaker -> DRAM Timing Control -> Memory Context Restore -> Enabled (Power Down Enable unbedingt auf Enabled lassen!)"
            BootPath   = "F7 -> Boot -> Secure Boot -> OS Type -> Windows UEFI mode"
            IgpuPath   = "F7 -> Advanced -> NB Configuration -> Integrated Graphics -> Disabled"
            SaveKey    = "F10 (Save & Reset)"
        }
    }
    if ($v -match "micro-star|msi") {
        $msiProf = if ($IsAmdCpu -and $IsDdr5) { "EXPO Profile 1" } else { "A-XMP Profile 1" }
        return [PSCustomObject]@{
            Known      = $true
            Vendor     = "MSI"
            EnterKey   = "Entf"
            RamPath    = "F7 (Advanced) -> OC -> $msiProf"
            McrPath    = "OC -> Memory Context Restore -> Enabled (Power Down Enable ebenfalls Enabled!)"
            BootPath   = "F7 -> Settings -> Advanced -> Windows OS Configuration -> Secure Boot -> Enabled"
            IgpuPath   = "F7 -> Settings -> Advanced -> Integrated Graphics Configuration -> Disabled"
            SaveKey    = "F10"
        }
    }
    if ($v -match "gigabyte") {
        return [PSCustomObject]@{
            Known      = $true
            Vendor     = "Gigabyte"
            EnterKey   = "Entf"
            RamPath    = "F2 (Advanced) -> Tweaker -> Extreme Memory Profile (X.M.P.) / EXPO -> Profile 1"
            McrPath    = "Tweaker -> Advanced Memory Settings -> Memory Context Restore (Power Down Enable ebenfalls Enabled!)"
            BootPath   = "F2 -> Boot -> Secure Boot -> Enabled (ggf. CSM Support = Disabled)"
            IgpuPath   = "F2 -> Settings -> IO Ports -> Internal Graphics -> Disabled"
            SaveKey    = "F10"
        }
    }
    if ($v -match "asrock") {
        return [PSCustomObject]@{
            Known      = $true
            Vendor     = "ASRock"
            EnterKey   = "F2 oder Entf"
            RamPath    = "OC Tweaker -> DRAM Profile Configuration -> $profileName"
            McrPath    = "OC Tweaker -> Memory Context Restore -> Enabled (Power Down Enable ebenfalls Enabled!)"
            BootPath   = "Security -> Secure Boot -> Enabled (vorher Boot -> CSM = Disabled)"
            IgpuPath   = "Advanced -> AMD CBS / Chipset Configuration -> Integrated Graphics -> Disabled"
            SaveKey    = "F10"
        }
    }
    return [PSCustomObject]@{
        Known      = $false
        Vendor     = $(if ($BoardVendor) { $BoardVendor } else { "Unbekannt" })
        EnterKey   = "F2 / Entf / F10 (je nach Hersteller)"
        RamPath    = "Kein gesicherter Menüpfad für '$BoardVendor' hinterlegt — im BIOS nach EXPO, XMP oder DOCP suchen (Laptops haben diese Option oft nicht!)."
        McrPath    = ""
        BootPath   = "Im BIOS unter 'Security' oder 'Boot' nach 'Secure Boot' suchen."
        IgpuPath   = "Bei Laptops über das Hersteller-Tool (z. B. Acer NitroSense / Armoury Crate / Lenovo Vantage) umstellen."
        SaveKey    = "F10"
    }
}

function Get-PcSpecificGuides {
    param(
        [string]$HistoryPath = ""
    )
    $guides = New-Object System.Collections.Generic.List[object]

    # --- Real hardware detection (zero guesses!) ---
    $boardMfg = ""; $boardModel = ""
    try {
        $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction SilentlyContinue
        if ($bb) {
            $boardMfg = ([string]$bb.Manufacturer).Trim()
            $boardModel = ([string]$bb.Product).Trim()
        }
    } catch { }

    $biosVer = ""; $biosDateObj = $null; $biosDateTxt = "unbekannt"
    try {
        $bi = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
        if ($bi) {
            $biosVer = ([string]$bi.SMBIOSBIOSVersion).Trim()
            if ($bi.ReleaseDate) {
                $biosDateObj = [datetime]$bi.ReleaseDate
                $biosDateTxt = $biosDateObj.ToString("dd.MM.yyyy")
            }
        }
    } catch { }

    $cpuName = ""; $isAmdCpu = $false
    try {
        $cp = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cp -and $cp.Name) {
            $cpuName = ([string]$cp.Name).Trim()
            $isAmdCpu = ($cpuName -match "AMD|Ryzen")
        }
    } catch { }

    $sticks = @()
    $ramCount = 0; $ramTotalGB = 0; $ramSpeed = 0; $ramType = ""; $ramParts = @(); $ramSlots = @()
    $isDdr5 = $false; $isDdr4 = $false
    try {
        $sticks = @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue)
        $ramCount = $sticks.Count
        if ($ramCount -gt 0) {
            $ramTotalGB = [Math]::Round((($sticks | Measure-Object -Property Capacity -Sum).Sum) / 1GB, 0)
            $ramSpeed = [int](($sticks | Measure-Object -Property ConfiguredClockSpeed -Maximum).Maximum)
            $smbios = [int]$sticks[0].SMBIOSMemoryType
            $isDdr5 = ($smbios -eq 34 -or $ramSpeed -ge 3800)
            $isDdr4 = ($smbios -eq 26 -or ($ramSpeed -ge 1800 -and $ramSpeed -lt 3800))
            $ramType = if ($isDdr5) { "DDR5" } elseif ($isDdr4) { "DDR4" } elseif ($smbios -eq 24) { "DDR3" } else { "RAM" }
            $ramParts = @($sticks | Where-Object { $_.PartNumber } | ForEach-Object { ([string]$_.PartNumber).Trim() } | Select-Object -Unique)
            $ramSlots = @($sticks | Where-Object { $_.DeviceLocator } | ForEach-Object { ([string]$_.DeviceLocator).Trim() })
        }
    } catch { }

    $gpus = @()
    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -and $_.Name -notmatch "Microsoft Basic|Remote|Parsec|Virtual" })
    } catch { }
    $isLaptop = $false
    try {
        $bats = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
        $isLaptop = ($bats.Count -gt 0)
    } catch { }

    # Check history.json for real RAM-Fallback / BIOS change / iGPU change!
    $prevEntry = $null; $bestRamSpeed = 0; $bestRamDate = ""
    if ($HistoryPath -and (Test-Path -LiteralPath $HistoryPath)) {
        try {
            $histRaw = @(Get-Content -LiteralPath $HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json)
            $myHist = @($histRaw | Where-Object { $_.ComputerName -eq $env:COMPUTERNAME })
            if ($myHist.Count -gt 0) {
                $prevEntry = $myHist | Select-Object -Last 1
                foreach ($he in $myHist) {
                    if ($he.PSObject.Properties["RamSpeedMTs"] -and $null -ne $he.RamSpeedMTs -and [int]$he.RamSpeedMTs -gt $bestRamSpeed) {
                        $bestRamSpeed = [int]$he.RamSpeedMTs
                        $bestRamDate = try { ([datetime]$he.Timestamp).ToString("dd.MM.yyyy HH:mm") } catch { "" }
                    }
                }
            }
        } catch { }
    }

    $biosInfo = Get-BiosMenuInstructions -BoardVendor $boardMfg -IsAmdCpu $isAmdCpu -IsDdr5 $isDdr5
    $partTxt = if ($ramParts.Count -gt 0) { ($ramParts -join ", ") } else { "unbekannt" }
    $slotTxt = if ($ramSlots.Count -gt 0) { ($ramSlots -join " + ") } else { "k. A." }

    # AIDA64 live status
    $aidaInstalled = (Test-Path "${env:ProgramFiles}\FinalWire\AIDA64 Extreme\aida64.exe") -or (Test-Path "${env:ProgramFiles(x86)}\FinalWire\AIDA64 Extreme\aida64.exe")
    $aidaKeyActive = (Test-Path "HKCU:\Software\FinalWire\AIDA64\SensorValues")

    $profileParts = @(
        "Board: $boardMfg $boardModel",
        "BIOS: $biosVer ($biosDateTxt)",
        "CPU: $cpuName",
        "RAM: ${ramCount}x (${ramTotalGB} GB $ramType @ $ramSpeed MT/s | Slots: $slotTxt | Kit: $partTxt)",
        "GPUs: $((@($gpus | ForEach-Object { $_.Name }) -join ' + '))",
        "Typ: $(if ($isLaptop) { 'Laptop' } else { 'Desktop' })",
        "AIDA64-Live-Export: $(if ($aidaKeyActive) { 'AKTIV' } elseif ($aidaInstalled) { 'installiert, Export aus' } else { 'nicht installiert' })"
    )
    $profileText = $profileParts -join "  |  "

    $addGuide = {
        param([string]$Severity, [string]$Title, [string]$Measured, [string]$Steps)
        $color = switch ($Severity) {
            "WICHTIG"   { "#F87171" }
            "EMPFOHLEN" { "#FBBF24" }
            "HINWEIS"   { "#38BDF8" }
            default     { "#4ADE80" }
        }
        $bg = switch ($Severity) {
            "WICHTIG"   { "#2B1418" }
            "EMPFOHLEN" { "#292111" }
            "HINWEIS"   { "#0F2233" }
            default     { "#11261B" }
        }
        $copy = "[$Severity] $Title`r`nEcht gemessen: $Measured`r`n$Steps"
        $guides.Add([PSCustomObject]@{
            Severity    = $Severity
            BadgeColor  = $color
            BadgeBg     = $bg
            Title       = $Title
            Measured    = $Measured
            Steps       = $Steps
            CopyText    = $copy
        })
    }

    # 1) RAM-FALLBACK (REAL historical proof!)
    $ramFallbackDetected = ($bestRamSpeed -gt ($ramSpeed + 200) -and $ramSpeed -gt 0)
    if ($ramFallbackDetected) {
        $biosChanged = ($prevEntry -and $prevEntry.PSObject.Properties["BiosVersion"] -and $prevEntry.BiosVersion -and $biosVer -and $prevEntry.BiosVersion -ne $biosVer)
        $igpuReturned = ($prevEntry -and $prevEntry.PSObject.Properties["GpuCount"] -and $null -ne $prevEntry.GpuCount -and [int]$prevEntry.GpuCount -eq 1 -and $gpus.Count -ge 2)
        $diagLine = if ($biosChanged) {
            "BIOS-Version hat sich geändert ($($prevEntry.BiosVersion) -> $biosVer) — ein BIOS-Update setzt EXPO/XMP immer auf Standard zurück."
        } elseif ($igpuReturned) {
            "Auch die Onboard-GPU ist wieder aktiv — spricht für einen kompletten BIOS-/CMOS-Reset (Stromverlust, Reset-Jumper oder schwache CR2032-Knopfzelle)."
        } else {
            "Andere BIOS-Settings wirken unverändert — klassisches AM5/DDR5-Training-Fallback (nach fehlgeschlagenem Kaltstart-Training oder Absturz/Steckdosenleiste)."
        }
        $stepTxt = "1. Ursache laut Verlauf: $diagLine`n" +
                   "2. Neu starten und beim Logo mehrfach '$($biosInfo.EnterKey)' drücken.`n" +
                   "3. Pfad ($($biosInfo.Vendor)): $($biosInfo.RamPath)`n" +
                   $(if ($biosInfo.McrPath) { "4. Gegen erneuten Fallback / langsamen Kaltstart: $($biosInfo.McrPath)`n" } else { "" }) +
                   "5. Mit $($biosInfo.SaveKey) speichern. Erster Start (Memory Training) kann 1–3 Min. schwarz bleiben — nicht ausschalten!`n" +
                   "6. Wenn es erneut auf $ramSpeed MT/s zurückfällt: BIOS-Update prüfen (aktuell $biosVer vom $biosDateTxt), PC nicht per Steckdosenleiste hart abschalten und ggf. 'EXPO II' statt 'EXPO I' testen."
        & $addGuide "WICHTIG" "RAM-Fallback erkannt ($bestRamSpeed -> $ramSpeed MT/s)" "Früher gemessen: $bestRamSpeed MT/s$(if($bestRamDate){" am $bestRamDate"}) | Aktuell: $ramSpeed MT/s | Kit: $partTxt | Slots: $slotTxt" $stepTxt
    } elseif ($ramCount -eq 1) {
        $stepTxt = "1. Aktuell ist nur 1 RAM-Riegel verbaut — der PC läuft dadurch im Single-Channel (verschenkt spürbar Gaming-Leistung).`n" +
                   "2. Empfehlung: einen zweiten identischen Riegel (Modell '$partTxt', ${ramTotalGB} GB $ramType) in den passenden Dual-Channel-Slot einsetzen.`n" +
                   "3. Danach im BIOS ($($biosInfo.Vendor)): $($biosInfo.RamPath) und mit $($biosInfo.SaveKey) speichern."
        & $addGuide "WICHTIG" "RAM läuft im Single-Channel (nur 1 Riegel)" "Gemessen: 1x $ramTotalGB GB $ramType @ $ramSpeed MT/s | Kit: $partTxt | Board: $boardMfg $boardModel" $stepTxt
    } elseif (($isDdr5 -and $ramSpeed -gt 0 -and $ramSpeed -le 4800) -or ($isDdr4 -and $ramSpeed -gt 0 -and $ramSpeed -le 2400)) {
        $profHint = if ($isDdr5) { "Falls dein Kit laut Aufkleber/Rechnung (Kit-Code: $partTxt) für 5600/6000 MT/s ausgelegt ist" } else { "Falls dein Kit laut Aufkleber/Rechnung (Kit-Code: $partTxt) für 3200/3600 MT/s ausgelegt ist" }
        $stepTxt = "1. $profHint, läuft es aktuell nur auf Standard-JEDEC ($ramSpeed MT/s).`n" +
                   "2. PC neu starten und direkt mehrfach '$($biosInfo.EnterKey)' drücken.`n" +
                   "3. Pfad ($($biosInfo.Vendor)): $($biosInfo.RamPath)`n" +
                   $(if ($isDdr5 -and $biosInfo.McrPath) { "4. Stabilitätstipp für DDR5: $($biosInfo.McrPath)`n" } else { "" }) +
                   "5. Mit $($biosInfo.SaveKey) speichern (Memory Training beim 1. Start einfach abwarten)."
        & $addGuide "EMPFOHLEN" "RAM-Takt prüfen (EXPO/XMP eventuell aus)" "Gemessen: ${ramCount}x (${ramTotalGB} GB $ramType) @ $ramSpeed MT/s | Slots: $slotTxt | Kit: $partTxt" $stepTxt
    }

    # 2) Secure Boot / BIOS age
    $sbEnabled = $null
    try { $sbEnabled = Confirm-SecureBootUEFI -ErrorAction Stop } catch { }
    if ($sbEnabled -eq $false) {
        $stepTxt = "1. Für Windows 11 & moderne Anti-Cheat-Spiele (z. B. Vanguard/Valorant) sollte Secure Boot aktiv sein.`n" +
                   "2. Vorher prüfen: Ist das Systemlaufwerk im GPT-Stil (bei Win11 fast immer ja)? Falls BitLocker aktiv ist, Recovery-Key bereithalten!`n" +
                   "3. BIOS öffnen ('$($biosInfo.EnterKey)') -> $($biosInfo.BootPath) -> mit $($biosInfo.SaveKey) speichern."
        & $addGuide "EMPFOHLEN" "Secure Boot ist deaktiviert" "Gemessen: Confirm-SecureBootUEFI = False | Board: $boardMfg $boardModel | BIOS: $biosVer ($biosDateTxt)" $stepTxt
    }
    if ($biosDateObj -and ((Get-Date) - $biosDateObj).TotalDays -gt 730) {
        $ageY = [Math]::Round(((Get-Date) - $biosDateObj).TotalDays / 365.0, 1)
        $stepTxt = "1. Auf der offiziellen $boardMfg-Supportseite exakt nach '$boardModel' suchen (keine Drittanbieter-Seiten!).`n" +
                   "2. Release-Notes prüfen (AGESA-/Sicherheits-/RAM-Stabilitäts-Updates).`n" +
                   "3. Hinweis: Ein BIOS-Update setzt EXPO/XMP zurück — danach die RAM-Anleitung hier erneut durchführen!"
        & $addGuide "HINWEIS" "BIOS ist älter als 2 Jahre ($ageY J.)" "Gemessen: BIOS $biosVer vom $biosDateTxt | Board: $boardMfg $boardModel" $stepTxt
    }

    # 3) Dual-GPU / Laptop MUX-Switch
    if ($gpus.Count -ge 2) {
        if ($isLaptop) {
            $toolHint = if ($boardMfg -match "Acer" -or $cpuName -match "Acer") { "Acer NitroSense -> GPU Betrieb -> 'Nur NVIDIA GPU' -> Neustart" }
                        elseif ($boardMfg -match "ASUS") { "Armoury Crate / G-Helper -> GPU Mode -> 'Ultimate' -> Neustart" }
                        elseif ($boardMfg -match "Lenovo") { "Lenovo Vantage -> GPU-Arbeitsmodus -> 'dGPU-Modus' -> Neustart" }
                        else { "Hersteller-Tool prüfen (MUX-Switch / Discrete GPU) — alternativ Win+I -> System -> Bildschirm -> Grafik -> Spiel auf 'Hohe Leistung'" }
            $stepTxt = "1. Schnellster Weg (Laptop): $toolHint.`n" +
                       "2. Einzelne Apps/Spiele fest zuweisen: Win + I -> System -> Bildschirm -> Grafik -> App wählen -> Optionen -> 'Hohe Leistung' -> Speichern.`n" +
                       "3. Hinweis: Am Netzteil spielen — im Akkubetrieb drosseln Laptops die dedizierte GPU automatisch."
            & $addGuide "HINWEIS" "Dual-GPU im Laptop erkannt (Optimus / MUX)" "Gemessen: $(@($gpus | ForEach-Object { $_.Name }) -join ' + ')" $stepTxt
        } else {
            $stepTxt = "1. Monitor-Kabel (DisplayPort/HDMI) hinten am PC prüfen: Es muss WAAGERECHT unten in der dedizierten Grafikkarte stecken — nicht oben am Mainboard!`n" +
                       "2. Einzelne Apps festlegen: Win + I -> System -> Bildschirm -> Grafik -> Spiel wählen -> 'Hohe Leistung'.`n" +
                       "3. Optional: Wenn du die Onboard-Grafik nie nutzt: BIOS ($($biosInfo.EnterKey)) -> $($biosInfo.IgpuPath) -> $($biosInfo.SaveKey)."
            & $addGuide "HINWEIS" "Zwei GPUs im Desktop erkannt (iGPU + Grafikkarte)" "Gemessen: $(@($gpus | ForEach-Object { $_.Name }) -join ' + ')" $stepTxt
        }
    }

    # 4) AIDA64 Extreme live sensor export
    if ($aidaInstalled -and -not $aidaKeyActive) {
        $stepTxt = "1. AIDA64 Extreme starten und geöffnet lassen (AIDA64 löscht den Export beim Schließen automatisch).`n" +
                   "2. Menü: Datei -> Einstellungen -> Hardware-Überwachung -> Externe Programme.`n" +
                   "3. Haken setzen bei: 'Sensorenwerte in Registrierung schreiben' (engl.: Enable writing sensor values to Registry).`n" +
                   "4. Unten auf 'Alle auswählen' (Select All) klicken -> 'OK'.`n" +
                   "5. Ab sofort liest diese Suite CPU-Pkg, Board, GPU-Hotspot, VRAM & DIMM-Temperaturen live aus AIDA64 mit!"
        & $addGuide "HINWEIS" "AIDA64 Extreme ist installiert — Live-Export noch aus" "Gemessen: aida64.exe vorhanden, Registry-Schlüssel HKCU\Software\FinalWire\AIDA64\SensorValues fehlt (AIDA64 geschlossen oder Export aus)." $stepTxt
    }

    # 5) System Protection / VSS
    try {
        $vssRaw = (& vssadmin list shadowstorage 2>$null) -join "`n"
        $hasSr = $false
        if ($vssRaw -match "Shadow Copy Storage|Schattenkopie-Speicher") { $hasSr = $true }
        if (-not $hasSr) {
            $stepTxt = "1. Win + R drücken -> 'sysdm.cpl' -> Enter.`n" +
                       "2. Reiter 'Computerschutz' -> Laufwerk $env:SystemDrive auswählen -> 'Konfigurieren…'.`n" +
                       "3. 'Computerschutz aktivieren' wählen -> Maximale Belegung auf ca. 5 % (ca. 15–30 GB) stellen -> OK."
            & $addGuide "EMPFOHLEN" "Systemschutz (Wiederherstellungspunkte) ist aus" "Gemessen: Keine aktive Schattenkopie-Zuordnung auf $env:SystemDrive." $stepTxt
        }
    } catch { }

    # 6) Windows Game Mode & Power Plan
    try {
        $gm = Get-ItemProperty -Path "HKCU:\Software\Microsoft\GameBar" -Name "AutoGameModeEnabled" -ErrorAction SilentlyContinue
        $gmOff = ($gm -and $gm.PSObject.Properties["AutoGameModeEnabled"] -and $gm.AutoGameModeEnabled -eq 0)
        $pwr = (& powercfg /getactivescheme 2>$null) -join " "
        $isPowerSaver = ($pwr -match "Energiesparmodus|Power saver")
        $isHighPerf = ($pwr -match "Höchstleistung|High performance")
        if ($gmOff -or $isPowerSaver -or ($isHighPerf -and $cpuName -match "Ryzen 9|7950|7900|9950|9900")) {
            $sLines = @()
            if ($gmOff) { $sLines += "• Windows-Spielmodus einschalten: Win + I -> Spielen -> Spielmodus -> Ein (verhindert Update-Neustarts & Hintergrund-Ruckler beim Zocken)." }
            if ($isPowerSaver) { $sLines += "• Energieplan umstellen: Win + R -> 'powercfg.cpl' -> 'Ausbalanciert' wählen (aktuell Energiesparmodus!)." }
            if ($isHighPerf -and $cpuName -match "Ryzen 9|7950|7900|9950|9900") { $sLines += "• Tipp für Dual-CCD Ryzen ($cpuName): 'Ausbalanciert' wird von AMD empfohlen, damit Boost & Core-Parking sauber arbeiten." }
            & $addGuide "HINWEIS" "Gaming- & Energieplan-Hinweis" "Gemessen: Spielmodus=$(if($gmOff){'Aus'}else{'Standard/Ein'}) | Energieplan=$pwr" ($sLines -join "`n")
        }
    } catch { }

    # 7) LAN / USB power saving check
    try {
        $lanOn = 0; $usbOn = 0
        $nics = @(Get-CimInstance -ClassName Win32_NetworkAdapter -Filter "PhysicalAdapter=True AND NetEnabled=True" -ErrorAction SilentlyContinue)
        foreach ($n in $nics) {
            $pnp = $n.PNPDeviceID
            if (-not $pnp) { continue }
            $regMatches = @(Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}\0*" -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties["NetCfgInstanceId"] -and $_.NetCfgInstanceId -eq $n.GUID })
            if ($regMatches.Count -gt 0) {
                $r = $regMatches[0]
                $val = if ($r.PSObject.Properties["PnPCapabilities"]) { [int]$r.PnPCapabilities } else { 0 }
                if (($val -band 24) -ne 24) { $lanOn++ }
            }
        }
        $hubs = @(Get-PnpDevice -Class USB -Status OK -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match "Root Hub|Stammhub" })
        foreach ($h in $hubs) {
            $pKey = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($h.InstanceId)\Device Parameters"
            if (Test-Path -LiteralPath $pKey) {
                $dp = Get-ItemProperty -LiteralPath $pKey -ErrorAction SilentlyContinue
                $v = if ($dp -and $dp.PSObject.Properties["PnPCapabilities"]) { [int]$dp.PnPCapabilities } else { 0 }
                if (($v -band 24) -ne 24) { $usbOn++ }
            }
        }
        if ($lanOn -gt 0 -or $usbOn -gt 0) {
            $sTxt = "1. Im Hauptfenster dieser Suite links 'Prüfen, reparieren & Updates installieren' wählen.`n" +
                    "2. Haken setzen bei: " + $(if ($lanOn -gt 0) { "'LAN-Energiesparen deaktivieren' ($lanOn Adapter aktiv) " } else { "" }) + $(if ($usbOn -gt 0) { "'USB-Energiesparen deaktivieren' ($usbOn Hub(s) aktiv)" } else { "" }) + "`n" +
                    "3. Starten und danach einmal neu starten — die Einstellung bleibt dauerhaft erhalten."
            & $addGuide "HINWEIS" "LAN-/USB-Energiesparen ist noch aktiv" "Gemessen: LAN-Adapter mit aktivem Energiesparen: $lanOn | USB-Hubs: $usbOn" $sTxt
        }
    } catch { }

    # Always show a green summary card if nothing urgent was detected
    if ($guides.Count -eq 0) {
        & $addGuide "OK" "Keine offenen BIOS- oder Einstellungs-Empfehlungen!" "Alle echt geprüften Werte auf $env:COMPUTERNAME sehen aktuell optimal aus ($boardMfg $boardModel | BIOS $biosVer | ${ramCount}x $ramTotalGB GB $ramType @ $ramSpeed MT/s)." "Du musst aktuell nichts umstellen. Klicke nach größeren Windows-/BIOS-Updates einfach erneut auf 'Jetzt echt prüfen'."
    }

    return [PSCustomObject]@{
        ProfileText = $profileText
        Guides      = @($guides.ToArray())
        CopyAllText = ("Win11 Checkup & Repair — PC-Anleitungen ($env:COMPUTERNAME)`r`n$profileText`r`n" + ("=" * 60) + "`r`n" + ((@($guides | ForEach-Object { $_.CopyText })) -join "`r`n`r`n"))
    }
}

# ==============================================================================
# v1.11.0: ECHTE LIVE-SENSOREN (AIDA64 Registry/WMI + LHM + nvidia-smi + Windows)
# ==============================================================================

function Resolve-AidaSensorMeta {
    param([string]$Id, [string]$Label)
    $u = ""; $cat = "System"
    $idU = ($Id + "").ToUpperInvariant()
    $lb = ($Label + "").ToLowerInvariant()
    if ($idU.StartsWith("T")) {
        $cat = "Temperatur"; $u = "°C"
    } elseif ($idU.StartsWith("F")) {
        $cat = "Lüfter"; $u = "RPM"
    } elseif ($idU.StartsWith("V")) {
        $cat = "Spannung"; $u = "V"
    } elseif ($idU.StartsWith("P")) {
        $cat = "Leistung"; $u = "W"
    } elseif ($idU.StartsWith("C")) {
        $cat = "Strom"; $u = "A"
    } elseif ($idU.StartsWith("R")) {
        $cat = "Lüfter"; $u = "%"
    } elseif ($idU.StartsWith("S")) {
        # Check Netzwerk FIRST so "download" / "upload" never falsely match "load"! (v1.12.4)
        if ($idU -match "^SNIC" -or $lb -match "\bnic\d*\b|download|upload|netzwerk|network") {
            $cat = "Netzwerk"
            if ($idU -match "TOT|TOTAL" -or $lb -match "\btotal\b|gesamt") {
                $u = "MB"
            } elseif ($idU -match "RATE|SPEED" -or $lb -match "\brate\b|speed|geschw") {
                $u = "KB/s"
            } else {
                $u = ""
            }
        } elseif ($idU -match "UTI$" -or $lb -match "\bauslastung\b|\butilization\b|\busage\b|\bload\b") {
            $cat = "Auslastung"; $u = "%"
        } elseif ($idU -match "CLK$|FSB$" -or $lb -match "\btakt\b|\bclock\b|\bfreq") {
            $cat = "Takt"; $u = "MHz"
        } elseif ($idU -match "MEM$" -or $lb -match "\bspeicher\b|\bmemory\b|\bvram\b") {
            $cat = "Speicher"; $u = "MB"
        } else {
            $cat = "System"; $u = ""
        }
    }
    return [PSCustomObject]@{ Category = $cat; Unit = $u }
}

function Get-LiveSensorAlertLevel {
    param([string]$Category, [string]$Name, [double]$NumValue, [bool]$HasNum, [int]$CpuTempAlert = 90, [int]$GpuTempAlert = 88, [int]$HotspotAlert = 102)
    if (-not $HasNum) { return "OK" }
    $n = ($Name + "").ToLowerInvariant()
    if ($Category -eq "Temperatur") {
        if ($n -match "hotspot|hot spot|junction") {
            if ($NumValue -ge $HotspotAlert) { return "CRIT" }
            if ($NumValue -ge ($HotspotAlert - 10)) { return "WARN" }
        } elseif ($n -match "gpu|grafik|vram") {
            if ($NumValue -ge $GpuTempAlert) { return "CRIT" }
            if ($NumValue -ge ($GpuTempAlert - 10)) { return "WARN" }
        } elseif ($n -match "cpu|ccd|tctl|tdie|package|core") {
            if ($NumValue -ge $CpuTempAlert) { return "CRIT" }
            if ($NumValue -ge ($CpuTempAlert - 10)) { return "WARN" }
        } elseif ($n -match "ssd|nvme|hdd|disk|drive|laufwerk") {
            if ($NumValue -ge 65) { return "CRIT" }
            if ($NumValue -ge 55) { return "WARN" }
        } else {
            if ($NumValue -ge 85) { return "CRIT" }
            if ($NumValue -ge 72) { return "WARN" }
        }
    } elseif ($Category -eq "Auslastung" -and $NumValue -ge 95) {
        return "WARN"
    }
    return "OK"
}

function Get-LiveSensorSnapshot {
    param(
        [int]$CpuTempAlert = 90,
        [int]$GpuTempAlert = 88,
        [int]$HotspotAlert = 102
    )
    $list = New-Object System.Collections.Generic.List[object]
    $seenIds = @{}
    $sources = New-Object System.Collections.Generic.List[string]

    $addSensor = {
        param([string]$Id, [string]$Name, [string]$Category, [string]$Unit, [string]$RawVal, [string]$Source)
        if (-not $Id -or $seenIds.ContainsKey($Id)) { return }
        $rv = ($RawVal + "").Trim()
        if (-not $rv -or $rv -eq "TRIAL" -or $rv -eq "[TRIAL]") { return }
        $num = 0.0
        $hasNum = [double]::TryParse(($rv -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)
        $disp = if ($hasNum) {
            if ($Unit -eq "V" -or $Unit -eq "A") { $num.ToString("0.00") }
            elseif ($Unit -eq "W" -or $Unit -eq "GB" -or $Unit -eq "Std.") { $num.ToString("0.0") }
            else { [Math]::Round($num, 0).ToString("0") }
        } else { $rv }
        $alert = Get-LiveSensorAlertLevel -Category $Category -Name $Name -NumValue $num -HasNum $hasNum -CpuTempAlert $CpuTempAlert -GpuTempAlert $GpuTempAlert -HotspotAlert $HotspotAlert
        $seenIds[$Id] = $true
        $list.Add([PSCustomObject]@{
            Id           = $Id
            Name         = $Name
            Category     = $Category
            Unit         = $Unit
            RawValue     = $rv
            DisplayValue = $disp
            NumValue     = $(if ($hasNum) { $num } else { [double]::NaN })
            HasNum       = $hasNum
            Source       = $Source
            AlertLevel   = $alert
        })
    }

    # 1) AIDA64 Extreme — Registry export (v8.35.8400 & all Extreme builds)
    $aidaFound = $false
    $aidaKey = "HKCU:\Software\FinalWire\AIDA64\SensorValues"
    if (Test-Path -LiteralPath $aidaKey) {
        try {
            $ap = Get-ItemProperty -LiteralPath $aidaKey -ErrorAction Stop
            $labels = @{}
            foreach ($p in $ap.PSObject.Properties) {
                if ($p.Name -match '^Label\.(.+)$') {
                    $labels[$Matches[1]] = [string]$p.Value
                }
            }
            $before = $list.Count
            foreach ($p in $ap.PSObject.Properties) {
                if ($p.Name -match '^Value\.(.+)$') {
                    $sid = $Matches[1]
                    $lbl = if ($labels.ContainsKey($sid)) { $labels[$sid] } else { $sid }
                    $meta = Resolve-AidaSensorMeta -Id $sid -Label $lbl
                    & $addSensor "AIDA_$sid" $lbl $meta.Category $meta.Unit ([string]$p.Value) "AIDA64"
                }
            }
            if ($list.Count -gt $before) { $aidaFound = $true; $sources.Add("AIDA64 (Registry)") }
        } catch { }
    }

    # 1b) AIDA64 Extreme — WMI fallback (root\wmi:AIDA64_SensorValues)
    if (-not $aidaFound) {
        try {
            $wmiRows = @(Get-CimInstance -Namespace "root\wmi" -ClassName "AIDA64_SensorValues" -ErrorAction Stop)
            if ($wmiRows.Count -gt 0) {
                $before = $list.Count
                foreach ($wr in $wmiRows) {
                    $sid = [string]$wr.ID
                    $lbl = if ($wr.Label) { [string]$wr.Label } else { $sid }
                    $meta = Resolve-AidaSensorMeta -Id $sid -Label $lbl
                    & $addSensor "AIDA_$sid" $lbl $meta.Category $meta.Unit ([string]$wr.Value) "AIDA64"
                }
                if ($list.Count -gt $before) { $aidaFound = $true; $sources.Add("AIDA64 (WMI)") }
            }
        } catch { }
    }

    # 2) LibreHardwareMonitor / OpenHardwareMonitor (if running)
    foreach ($ns in @("root\LibreHardwareMonitor", "root\OpenHardwareMonitor")) {
        try {
            $sens = @(Get-CimInstance -Namespace $ns -ClassName "Sensor" -ErrorAction Stop | Where-Object { $null -ne $_.Value })
            if ($sens.Count -gt 0) {
                $srcTag = if ($ns -match "Libre") { "LHM" } else { "OHM" }
                $before = $list.Count
                foreach ($s in $sens) {
                    $st = [string]$s.SensorType
                    $cat = $null; $u = ""
                    switch ($st) {
                        "Temperature" { $cat = "Temperatur"; $u = "°C" }
                        "Fan"         { $cat = "Lüfter";     $u = "RPM" }
                        "Load"        { $cat = "Auslastung"; $u = "%" }
                        "Clock"       { $cat = "Takt";       $u = "MHz" }
                        "Power"       { $cat = "Leistung";   $u = "W" }
                        "Voltage"     { $cat = "Spannung";   $u = "V" }
                        "Control"     { $cat = "Lüfter";     $u = "%" }
                        default       { continue }
                    }
                    $sid = "${srcTag}_" + ([string]$s.Identifier -replace '[^A-Za-z0-9_]', '_')
                    $dispName = ([string]$s.Name).Trim()
                    & $addSensor $sid $dispName $cat $u ([string]$s.Value) $srcTag
                }
                if ($list.Count -gt $before) { $sources.Add($srcTag) }
                break
            }
        } catch { }
    }

    # 3) NVIDIA nvidia-smi (if present — works even without AIDA64!)
    $nvSmi = $null
    $cmdNv = Get-Command "nvidia-smi.exe" -ErrorAction SilentlyContinue
    if ($cmdNv) { $nvSmi = $cmdNv.Source }
    elseif (Test-Path "$env:WINDIR\System32\nvidia-smi.exe") { $nvSmi = "$env:WINDIR\System32\nvidia-smi.exe" }
    elseif (Test-Path "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe") { $nvSmi = "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe" }
    if ($nvSmi) {
        try {
            $nvOut = & $nvSmi --query-gpu=index,name,temperature.gpu,utilization.gpu,utilization.memory,memory.used,memory.total,power.draw,fan.speed,clocks.gr --format=csv,noheader,nounits 2>$null
            $before = $list.Count
            foreach ($line in @($nvOut)) {
                if (-not $line -or $line -notmatch ",") { continue }
                $parts = @($line -split ",") | ForEach-Object { $_.Trim() }
                if ($parts.Count -lt 10) { continue }
                $gi = $parts[0]; $gn = $parts[1]
                & $addSensor "NV_${gi}_TEMP" "$gn Temp" "Temperatur" "°C" $parts[2] "NVIDIA"
                & $addSensor "NV_${gi}_LOAD" "$gn Last" "Auslastung" "%" $parts[3] "NVIDIA"
                & $addSensor "NV_${gi}_MEMLOAD" "$gn VRAM-Last" "Auslastung" "%" $parts[4] "NVIDIA"
                & $addSensor "NV_${gi}_VRAM" "$gn VRAM belegt" "Speicher" "MB" $parts[5] "NVIDIA"
                & $addSensor "NV_${gi}_PWR" "$gn Leistung" "Leistung" "W" $parts[7] "NVIDIA"
                if ($parts[8] -match '^\d') { & $addSensor "NV_${gi}_FAN" "$gn Lüfter" "Lüfter" "%" $parts[8] "NVIDIA" }
                if ($parts[9] -match '^\d') { & $addSensor "NV_${gi}_CLK" "$gn Takt" "Takt" "MHz" $parts[9] "NVIDIA" }
            }
            if ($list.Count -gt $before) { $sources.Add("NVIDIA-SMI") }
        } catch { }
    }

    # 4) Windows native real-time metrics (ALWAYS available!)
    $winBefore = $list.Count
    try {
        $cpuPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction SilentlyContinue
        if ($cpuPerf -and $null -ne $cpuPerf.PercentProcessorTime) {
            & $addSensor "WIN_CPU_LOAD" "CPU-Auslastung gesamt" "Auslastung" "%" ([string]$cpuPerf.PercentProcessorTime) "Windows"
        }
    } catch { }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
        if ($os -and $os.TotalVisibleMemorySize -gt 0) {
            $totGB = [double]$os.TotalVisibleMemorySize / 1MB
            $freeGB = [double]$os.FreePhysicalMemory / 1MB
            $usedGB = $totGB - $freeGB
            $pct = ($usedGB / $totGB) * 100.0
            & $addSensor "WIN_RAM_PCT" "RAM-Auslastung" "Auslastung" "%" ([string][Math]::Round($pct, 1)) "Windows"
            & $addSensor "WIN_RAM_USED" "RAM belegt" "Speicher" "GB" ([string][Math]::Round($usedGB, 1)) "Windows"
            if ($os.LastBootUpTime) {
                $upH = ((Get-Date) - ([datetime]$os.LastBootUpTime)).TotalHours
                & $addSensor "WIN_UPTIME_H" "System-Laufzeit" "System" "Std." ([string][Math]::Round($upH, 1)) "Windows"
            }
        }
    } catch { }
    try {
        $drives = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction SilentlyContinue)
        foreach ($d in $drives) {
            $dl = ([string]$d.DeviceID).TrimEnd(':')
            if ($d.FreeSpace) {
                $fGB = [Math]::Round(([double]$d.FreeSpace) / 1GB, 1)
                & $addSensor "WIN_FREE_$dl" "Laufwerk $($d.DeviceID) frei" "Speicher" "GB" ([string]$fGB) "Windows"
            }
        }
    } catch { }
    try {
        $bat = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($bat -and $null -ne $bat.EstimatedChargeRemaining) {
            & $addSensor "WIN_BAT_PCT" "Akku-Ladestand" "System" "%" ([string]$bat.EstimatedChargeRemaining) "Windows"
        }
    } catch { }
    if ($list.Count -gt $winBefore) { $sources.Add("Windows") }

    $catOrder = @{ "Temperatur" = 1; "Auslastung" = 2; "Leistung" = 3; "Lüfter" = 4; "Takt" = 5; "Speicher" = 6; "Spannung" = 7; "Strom" = 8; "Netzwerk" = 9; "System" = 10 }
    $sorted = @($list.ToArray() | Sort-Object @{ Expression = { if ($catOrder.ContainsKey($_.Category)) { $catOrder[$_.Category] } else { 99 } } }, Name)
    $aidaInstalled = (Test-Path "${env:ProgramFiles}\FinalWire\AIDA64 Extreme\aida64.exe") -or (Test-Path "${env:ProgramFiles(x86)}\FinalWire\AIDA64 Extreme\aida64.exe")

    return [PSCustomObject]@{
        Sensors        = $sorted
        Sources        = @($sources.ToArray())
        AidaActive     = $aidaFound
        AidaInstalled  = $aidaInstalled
        Timestamp      = Get-Date
    }
}

# ==============================================================================
# v1.14.0: GITHUB AUTO-UPDATE (Prüfung & Download über öffentliche Releases-API)
# ==============================================================================
$script:DefaultGitHubRepo = "H3ADHUNT3R87/Win10-11-CheckupRepairUpdater"

function ConvertTo-CleanVersion {
    param([string]$TagText)
    $t = ($TagText + "").Trim()
    if ($t -match '(\d+\.\d+(?:\.\d+){0,2})') {
        $vStr = $Matches[1]
        $parts = @($vStr -split '\.')
        while ($parts.Count -lt 3) { $parts += "0" }
        try { return [Version]($parts[0..2] -join ".") } catch { return $null }
    }
    return $null
}

function Test-GitHubUpdate {
    param(
        [string]$Repo = "H3ADHUNT3R87/Win10-11-CheckupRepairUpdater",
        [string]$CurrentVersion = "1.14.4",
        [int]$TimeoutSeconds = 8
    )
    $r = ($Repo + "").Trim().Trim('/')
    if ($r -match 'github\.com/([^/]+/[^/]+)') { $r = $Matches[1] -replace '\.git$', '' }
    if ($r -notmatch '^[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+$') {
        return [PSCustomObject]@{ Ok = $false; UpdateAvailable = $false; Message = "Ungültiger GitHub-Repo-Pfad (erwartet: Benutzer/Repo)."; LatestVersion = ""; DownloadUrl = ""; AssetName = ""; ReleaseUrl = "" }
    }

    $curV = ConvertTo-CleanVersion -TagText $CurrentVersion
    if (-not $curV) { $curV = [Version]"0.0.0" }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    $apiUrl = "https://api.github.com/repos/$r/releases/latest"
    $headers = @{
        "User-Agent" = "Win11-CheckupRepair/$CurrentVersion"
        "Accept"     = "application/vnd.github+json"
    }

    try {
        $rel = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec $TimeoutSeconds -ErrorAction Stop
        $tag = [string]$rel.tag_name
        $latV = ConvertTo-CleanVersion -TagText $tag
        if (-not $latV) {
            return [PSCustomObject]@{ Ok = $false; UpdateAvailable = $false; Message = "Release-Tag '$tag' enthält keine gültige Versionsnummer."; LatestVersion = $tag; DownloadUrl = ""; AssetName = ""; ReleaseUrl = [string]$rel.html_url }
        }

        $asset = $null
        $assets = @($rel.assets)
        if ($assets.Count -gt 0) {
            $asset = $assets | Where-Object { $_.name -match '^Win11-CheckupRepair.*\.zip$' } | Select-Object -First 1
            if (-not $asset) {
                $asset = $assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
            }
        }
        $dlUrl = if ($asset) { [string]$asset.browser_download_url } else { "" }
        $aName = if ($asset) { [string]$asset.name } else { "" }
        $isNew = ($latV -gt $curV)
        $msg = if ($isNew -and $dlUrl) {
            "Neue Version verfügbar: v$($latV.ToString()) (aktuell: v$($curV.ToString())) — Datei: $aName"
        } elseif ($isNew) {
            "Neue Version v$($latV.ToString()) gefunden, aber keine .zip-Datei am GitHub-Release angehängt."
        } else {
            "Du hast bereits die neueste Version (v$($curV.ToString()))."
        }

        return [PSCustomObject]@{
            Ok              = $true
            UpdateAvailable = ($isNew -and [bool]$dlUrl)
            LatestVersion   = $latV.ToString()
            TagName         = $tag
            DownloadUrl     = $dlUrl
            AssetName       = $aName
            ReleaseUrl      = [string]$rel.html_url
            Notes           = ([string]$rel.body)
            Message         = $msg
        }
    } catch {
        $statusCode = 0
        try {
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }
        } catch { }
        if ($statusCode -eq 404) {
            return [PSCustomObject]@{ Ok = $true; UpdateAvailable = $false; Message = "Auf GitHub ($r) wurde noch kein Release veröffentlicht (Tag + ZIP anhängen)."; LatestVersion = ""; DownloadUrl = ""; AssetName = ""; ReleaseUrl = "https://github.com/$r/releases" }
        }
        return [PSCustomObject]@{ Ok = $false; UpdateAvailable = $false; Message = "GitHub-Abfrage fehlgeschlagen: $($_.Exception.Message)"; LatestVersion = ""; DownloadUrl = ""; AssetName = ""; ReleaseUrl = "https://github.com/$r/releases" }
    }
}

function Invoke-GitHubSelfUpdate {
    param(
        [Parameter(Mandatory = $true)][string]$DownloadUrl,
        [Parameter(Mandatory = $true)][string]$AssetName,
        [Parameter(Mandatory = $true)][string]$InstallDir,
        [switch]$AutoMode
    )
    if ($AssetName -notmatch '^[A-Za-z0-9_.\-]+\.zip$') {
        $AssetName = "Win11-CheckupRepair_update.zip"
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    $destZip = Join-Path $InstallDir $AssetName
    $tmpZip = "$destZip.part"
    try {
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
        Invoke-WebRequest -Uri $DownloadUrl -OutFile $tmpZip -UseBasicParsing -Headers @{ "User-Agent" = "Win11-CheckupRepair" } -TimeoutSec 120 -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $tmpZip) -or (Get-Item -LiteralPath $tmpZip).Length -lt 10000) {
            throw "Heruntergeladene Datei ist zu klein oder leer."
        }
        Move-Item -LiteralPath $tmpZip -Destination $destZip -Force -ErrorAction Stop
    } catch {
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
        return [PSCustomObject]@{ Ok = $false; Message = "Download fehlgeschlagen: $($_.Exception.Message)" }
    }

    $updExe = Join-Path $InstallDir "Updater.exe"
    if (-not (Test-Path -LiteralPath $updExe)) {
        return [PSCustomObject]@{ Ok = $false; Message = "Update heruntergeladen nach '$destZip', aber Updater.exe fehlt. Bitte einmal Build_EXE.bat starten!" }
    }

    try {
        $argStr = if ($AutoMode) { "-Auto" } else { "" }
        Start-Process -FilePath $updExe -ArgumentList $argStr -WorkingDirectory $InstallDir -ErrorAction Stop | Out-Null
        return [PSCustomObject]@{ Ok = $true; Message = "Updater.exe gestartet — das Programm wird jetzt geschlossen, aktualisiert und automatisch neu gestartet." }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Message = "Updater.exe konnte nicht gestartet werden: $($_.Exception.Message)" }
    }
}
