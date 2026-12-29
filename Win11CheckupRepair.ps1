#requires -Version 5.1
<#
.SYNOPSIS
    Windows 11 Checkup & Repair Suite (WPF GUI & CLI)
.DESCRIPTION
    Moderne Desktop-Oberfläche (Dark Mode) zum Prüfen, Reparieren und Aktualisieren
    von Windows 11 Systemdateien, Treibern, Programmen, Diensten und Sicherheit.
.PARAMETER Cli
    Startet im Konsolenmodus ohne GUI (z.B. für Aufgabenplanung).
.PARAMETER Mode
    Check (nur prüfen, sicher) oder Repair (prüfen, reparieren & Updates installieren).
.PARAMETER ResetUpdateCache
    Setzt im Reparaturmodus zusätzlich SoftwareDistribution & catroot2 zurück.
.PARAMETER IncludeUnknown
    Aktualisiert über WinGet auch Programme mit unbekannter Versionsnummer.
.PARAMETER OpenReport
    Öffnet den HTML-Bericht nach Abschluss automatisch.
.PARAMETER ConfigPath
    Pfad zu einer JSON-Konfigurationsdatei (wird von der automatischen Zeitplan-Routine verwendet).
.PARAMETER NotifyOnIssues
    Zeigt im CLI-Modus am Ende ein Popup bei Fehlern oder Neustart-Hinweis.
.PARAMETER ForceSystemRepair
    Erzwingt DISM /RestoreHealth & SFC /SCANNOW auch ohne erkannte Fehler (deaktiviert den Smart-Modus).
.PARAMETER DiscordWebhookUrl
    Optionale Discord-Webhook-URL für Benachrichtigungen bei Fehlern oder Neustart-Hinweis.
.PARAMETER DisableLanPowerSave
    Deaktiviert im Reparaturmodus optional den Energiesparmodus physischer Netzwerkadapter.
.PARAMETER DisableUsbPowerSave
    Deaktiviert im Reparaturmodus optional den Energiesparmodus von USB-Hubs (Streamer-/Controller-Stabilität).
.PARAMETER ExtendedCleanup
    Führt im Reparaturmodus optional die erweiterte Systembereinigung aus (WER, Update-Downloads & DISM /StartComponentCleanup).
#>

param(
    [switch]$Cli,
    [ValidateSet("Check", "Repair")][string]$Mode = "Check",
    [switch]$ResetUpdateCache,
    [switch]$IncludeUnknown,
    [switch]$OpenReport,
    [string]$ConfigPath = "",
    [switch]$NotifyOnIssues,
    [switch]$ForceSystemRepair,
    [switch]$DisableLanPowerSave,
    [switch]$DisableUsbPowerSave,
    [switch]$ExtendedCleanup,
    [string]$DiscordWebhookUrl = "",
    [switch]$StartMinimized
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Paths
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$EnginePath = Join-Path $ScriptDir "CheckupEngine.ps1"
$ReportDir = Join-Path $ScriptDir "Reports"
$ConfigDir = Join-Path $ScriptDir "config"
$ScheduleConfigPath = Join-Path $ConfigDir "schedule.json"
$ScheduleTaskName = "Win11CheckupRepair_Auto"
$TrayAutostartTaskName = "Win11CheckupRepair_TrayStart"

if (-not (Test-Path -LiteralPath $EnginePath)) {
    $msg = "FEHLER: CheckupEngine.ps1 wurde nicht gefunden!`nErwarteter Pfad: $EnginePath"
    if ($Cli) {
        Write-Host $msg -ForegroundColor Red
    } else {
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show($msg, "Win11 Checkup & Repair", "OK", "Error") | Out-Null
    }
    exit 1
}

. $EnginePath

# ==============================================================================
# CLI MODE
# ==============================================================================
if ($Cli) {
    $selectedModules = @("RestorePoint", "ServicesNet", "DiskHealth", "DiskOptimize", "SystemFiles", "Drivers", "HardwareGaming", "Cleanup", "RegistryHygiene", "WindowsUpdate", "Programs", "Security", "EventLog")
    $runMode = $Mode
    $doResetWu = [bool]$ResetUpdateCache
    $doIncludeUnknown = [bool]$IncludeUnknown
    $doOpenReport = [bool]$OpenReport
    $doNotify = [bool]$NotifyOnIssues
    $doForceSys = [bool]$ForceSystemRepair
    $doDisableLanPwr = [bool]$DisableLanPowerSave
    $doDisableUsbPwr = [bool]$DisableUsbPowerSave
    $doExtClean = [bool]$ExtendedCleanup
    $webhookUrl = [string]$DiscordWebhookUrl

    if ($ConfigPath -and (Test-Path -LiteralPath $ConfigPath)) {
        try {
            $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfg.PSObject.Properties["Mode"] -and $cfg.Mode -in @("Check", "Repair")) { $runMode = [string]$cfg.Mode }
            if ($cfg.PSObject.Properties["Modules"] -and $cfg.Modules) { $selectedModules = @($cfg.Modules | ForEach-Object { [string]$_ }) }
            if ($cfg.PSObject.Properties["ResetUpdateCache"]) { $doResetWu = [bool]$cfg.ResetUpdateCache }
            if ($cfg.PSObject.Properties["IncludeUnknown"]) { $doIncludeUnknown = [bool]$cfg.IncludeUnknown }
            if ($cfg.PSObject.Properties["OpenReport"]) { $doOpenReport = [bool]$cfg.OpenReport }
            if ($cfg.PSObject.Properties["NotifyOnIssues"]) { $doNotify = [bool]$cfg.NotifyOnIssues }
            if ($cfg.PSObject.Properties["ForceSystemRepair"]) { $doForceSys = [bool]$cfg.ForceSystemRepair }
            if ($cfg.PSObject.Properties["DisableLanPowerSave"]) { $doDisableLanPwr = [bool]$cfg.DisableLanPowerSave }
            if ($cfg.PSObject.Properties["DisableUsbPowerSave"]) { $doDisableUsbPwr = [bool]$cfg.DisableUsbPowerSave }
            if ($cfg.PSObject.Properties["ExtendedCleanup"]) { $doExtClean = [bool]$cfg.ExtendedCleanup }
            if ($cfg.PSObject.Properties["DiscordWebhook"] -and $cfg.DiscordWebhook) { $webhookUrl = [string]$cfg.DiscordWebhook }
        } catch {
            Write-Host "WARNUNG: Konfigurationsdatei konnte nicht gelesen werden: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    $ctx = New-CheckupContext -Mode $runMode -ResetUpdateCache $doResetWu -IncludeUnknownPrograms $doIncludeUnknown -ForceSystemRepair $doForceSys -DisableLanPowerSave $doDisableLanPwr -DisableUsbPowerSave $doDisableUsbPwr -ExtendedCleanup $doExtClean -ConsoleOutput $true

    if (-not $ctx.IsAdmin -and $runMode -eq "Repair") {
        Write-Host "WARNUNG: Nicht als Administrator gestartet! Einige Reparaturen und Updates werden übersprungen." -ForegroundColor Yellow
    }

    Invoke-CheckupSuite -Context $ctx -SelectedModules $selectedModules -ReportDir $ReportDir

    if ($webhookUrl -and ($ctx.Stats.Errors -gt 0 -or $ctx.RebootRecommended)) {
        try {
            $verdictLine = if ($ctx.VerdictText) { "`n**Bewertung:** $($ctx.VerdictText)" } else { "" }
            $deltaLine = if ($ctx.HistoryDeltaText) { "`n**Trend:** $($ctx.HistoryDeltaText)" } else { "" }
            $rbTxt = if ($ctx.RebootRecommended) { "`n**Neustart empfohlen!**" } else { "" }
            $msg = "**Win11 Checkup & Repair ($env:COMPUTERNAME)**$verdictLine$deltaLine`nOK: $($ctx.Stats.OK) | Repariert/Update: $($ctx.Stats.Fixed) | Hinweise: $($ctx.Stats.Warnings) | Fehler: $($ctx.Stats.Errors)$rbTxt`nBericht: ``$($ctx.HtmlReportPath)``"
            Send-DiscordNotification -WebhookUrl $webhookUrl -Message $msg
            Write-Host "[OK] Discord-Benachrichtigung gesendet." -ForegroundColor Green
        } catch {
            Write-Host "WARNUNG: Discord-Webhook fehlgeschlagen: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if ($doOpenReport -and $ctx.HtmlReportPath -and (Test-Path -LiteralPath $ctx.HtmlReportPath)) {
        Start-Process -FilePath $ctx.HtmlReportPath
    } elseif ($doNotify -and ($ctx.Stats.Errors -gt 0 -or $ctx.RebootRecommended)) {
        try {
            $ws = New-Object -ComObject WScript.Shell
            $nl = [Environment]::NewLine
            $rbLine = if ($ctx.RebootRecommended) { $nl + "Neustart empfohlen!" } else { "" }
            $txt = "Automatischer Checkup abgeschlossen:" + $nl + $nl +
                   "OK: $($ctx.Stats.OK) | Repariert/Update: $($ctx.Stats.Fixed)" + $nl +
                   "Hinweise: $($ctx.Stats.Warnings) | Fehler: $($ctx.Stats.Errors)" + $rbLine + $nl + $nl +
                   "HTML-Bericht jetzt öffnen?"
            $ans = $ws.Popup($txt, 0, "Win11 Checkup & Repair — Automatik", 4 + 48 + 4096)
            if ($ans -eq 6 -and $ctx.HtmlReportPath -and (Test-Path -LiteralPath $ctx.HtmlReportPath)) {
                Start-Process -FilePath $ctx.HtmlReportPath
            }
        } catch {}
    }

    if ($ctx.Stats.Errors -gt 0) { exit 2 } else { exit 0 }
}

# ==============================================================================
# GUI MODE (WPF Dark Theme)
# ==============================================================================
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$xamlString = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows 11 Checkup &amp; Repair Suite v1.14.4"
        Width="1240" Height="800"
        MinWidth="1000" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        Background="#0F1419"
        Foreground="#F1F5F9"
        FontFamily="Segoe UI">

    <Window.Resources>
        <!-- Primary Button -->
        <Style x:Key="PrimaryBtn" TargetType="Button">
            <Setter Property="Background" Value="#2563EB"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="13.5"/>
            <Setter Property="Padding" Value="16,10"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#3B82F6"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#1D4ED8"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="Bd" Property="Background" Value="#1E293B"/>
                                <Setter Property="Foreground" Value="#64748B"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Secondary Button -->
        <Style x:Key="SecondaryBtn" TargetType="Button">
            <Setter Property="Background" Value="#1E293B"/>
            <Setter Property="Foreground" Value="#E2E8F0"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Padding" Value="12,7"/>
            <Setter Property="BorderBrush" Value="#334155"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="7" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#2A384D"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#172030"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Foreground" Value="#475569"/>
                                <Setter TargetName="Bd" Property="Background" Value="#131B24"/>
                                <Setter TargetName="Bd" Property="BorderBrush" Value="#1E293B"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Danger / Cancel Button -->
        <Style x:Key="DangerBtn" TargetType="Button" BasedOn="{StaticResource SecondaryBtn}">
            <Setter Property="Background" Value="#3B1A20"/>
            <Setter Property="BorderBrush" Value="#7F1D1D"/>
            <Setter Property="Foreground" Value="#FCA5A5"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Background" Value="#5C1E28"/>
                </Trigger>
            </Style.Triggers>
        </Style>

        <!-- Link-style small button -->
        <Style x:Key="LinkBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#60A5FA"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Padding" Value="4,2"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <TextBlock Text="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}" TextDecorations="Underline"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Dark CheckBox -->
        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="#E2E8F0"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <!-- Dark RadioButton -->
        <Style TargetType="RadioButton">
            <Setter Property="Foreground" Value="#E2E8F0"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <!-- Dark ComboBox & ComboBoxItem (guarantees crisp contrast) -->
        <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#19212C"/>
            <Setter Property="Foreground" Value="#F1F5F9"/>
            <Setter Property="Padding" Value="10,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBoxItem">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
                            <ContentPresenter/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#2563EB"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="#1E3A5F"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="ComboBox">
            <Setter Property="Background" Value="#111821"/>
            <Setter Property="Foreground" Value="#F1F5F9"/>
            <Setter Property="BorderBrush" Value="#334155"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="8,4"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <ToggleButton x:Name="ToggleBtn" Focusable="False" ClickMode="Press"
                                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                                <ToggleButton.Template>
                                    <ControlTemplate TargetType="ToggleButton">
                                        <Border x:Name="Bd" Background="#111821" BorderBrush="#334155" BorderThickness="1" CornerRadius="6">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="22"/>
                                                </Grid.ColumnDefinitions>
                                                <Path Grid.Column="1" Data="M0,0 L4,4 L8,0 Z" Fill="#94A3B8" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </Grid>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsMouseOver" Value="True">
                                                <Setter TargetName="Bd" Property="BorderBrush" Value="#60A5FA"/>
                                            </Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </ToggleButton.Template>
                            </ToggleButton>
                            <ContentPresenter IsHitTestVisible="False"
                                              Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                              Margin="10,4,26,4"
                                              VerticalAlignment="Center" HorizontalAlignment="Left"/>
                            <Popup x:Name="Popup" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}" AllowsTransparency="True" Focusable="False" PopupAnimation="Slide">
                                <Border Background="#19212C" BorderBrush="#334155" BorderThickness="1" CornerRadius="6" Margin="0,2,0,0"
                                        MinWidth="{Binding ActualWidth, ElementName=ToggleBtn}">
                                    <ScrollViewer MaxHeight="240" SnapsToDevicePixels="True">
                                        <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Contained"/>
                                    </ScrollViewer>
                                </Border>
                            </Popup>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Dark TabControl (single-row compact fit for all 7 tabs) -->
        <Style TargetType="TabItem">
            <Setter Property="Foreground" Value="#94A3B8"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="9,7"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TabItem">
                        <Border x:Name="TabBd" Background="Transparent" BorderThickness="0,0,0,2" BorderBrush="Transparent" Padding="{TemplateBinding Padding}" Margin="0,0,2,0">
                            <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="TabBd" Property="BorderBrush" Value="#3B82F6"/>
                                <Setter Property="Foreground" Value="#F8FAFC"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Foreground" Value="#E2E8F0"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- DataGrid Dark Theme -->
        <Style TargetType="DataGrid">
            <Setter Property="Background" Value="#111821"/>
            <Setter Property="Foreground" Value="#E2E8F0"/>
            <Setter Property="BorderBrush" Value="#2B3646"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="RowBackground" Value="#111821"/>
            <Setter Property="AlternatingRowBackground" Value="#161F2B"/>
            <Setter Property="HorizontalGridLinesBrush" Value="#1E293B"/>
            <Setter Property="VerticalGridLinesBrush" Value="Transparent"/>
            <Setter Property="HeadersVisibility" Value="Column"/>
            <Setter Property="AutoGenerateColumns" Value="False"/>
            <Setter Property="IsReadOnly" Value="True"/>
            <Setter Property="SelectionMode" Value="Single"/>
            <Setter Property="RowHeaderWidth" Value="0"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
        <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="#19212C"/>
            <Setter Property="Foreground" Value="#94A3B8"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="10,8"/>
            <Setter Property="BorderBrush" Value="#2B3646"/>
            <Setter Property="BorderThickness" Value="0,0,0,1"/>
        </Style>
        <Style TargetType="DataGridCell">
            <Setter Property="Padding" Value="8,6"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="DataGridCell">
                        <Border Padding="{TemplateBinding Padding}" Background="{TemplateBinding Background}">
                            <ContentPresenter VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="IsSelected" Value="True">
                    <Setter Property="Background" Value="#1E3A5F"/>
                    <Setter Property="Foreground" Value="#FFFFFF"/>
                </Trigger>
            </Style.Triggers>
        </Style>
    </Window.Resources>

    <Grid Margin="16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- HEADER -->
        <Border Grid.Row="0" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="18,13" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <!-- Shield Vector Icon -->
                <Border Grid.Column="0" Width="42" Height="42" CornerRadius="10" Background="#1E3A5F" Margin="0,0,14,0" VerticalAlignment="Center">
                    <Path Data="M12,2 L4,5 V11 C4,16.55 7.41,21.74 12,23 C16.59,21.74 20,16.55 20,11 V5 L12,2 Z M10,17 L6,13 L7.41,11.59 L10,14.17 L16.59,7.58 L18,9 L10,17 Z"
                          Fill="#60A5FA" Stretch="Uniform" Width="22" Height="22" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>

                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock Text="Windows 11 Checkup &amp; Repair Suite" FontSize="19" FontWeight="Bold" Foreground="#F8FAFC"/>
                    <TextBlock x:Name="TxtSysHeader" Text="Lade Systeminformationen..." FontSize="12" Foreground="#94A3B8" Margin="0,2,0,0"/>
                </StackPanel>

                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border x:Name="BadgeAdmin" CornerRadius="999" Padding="12,5" Background="#14532D" BorderBrush="#22C55E" BorderThickness="1" Margin="0,0,8,0">
                        <TextBlock x:Name="TxtAdminBadge" Text="ADMINISTRATOR" FontSize="11" FontWeight="Bold" Foreground="#86EFAC"/>
                    </Border>
                    <Button x:Name="BtnElevate" Content="Als Admin neu starten" Style="{StaticResource SecondaryBtn}" Visibility="Collapsed"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- REBOOT WARNING BANNER (hidden unless needed) -->
        <Border x:Name="BannerReboot" Grid.Row="1" Background="#3B2A12" BorderBrush="#D97706" BorderThickness="1" CornerRadius="8" Padding="14,9" Margin="0,0,0,12" Visibility="Collapsed">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="TxtRebootBanner" Text="Ein Neustart wird empfohlen, um ausstehende Updates oder Reparaturen abzuschliessen." Foreground="#FDE68A" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                <Button x:Name="BtnOpenWinUpdate" Grid.Column="1" Content="Windows Update öffnen" Style="{StaticResource SecondaryBtn}" Padding="10,4" FontSize="11.5"/>
            </Grid>
        </Border>

        <!-- MAIN CONTENT -->
        <Grid Grid.Row="2">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="360"/>
                <ColumnDefinition Width="14"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- LEFT SIDEBAR: OPTIONS & MODULES -->
            <Border Grid.Column="0" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <!-- Mode selector -->
                    <Border Grid.Row="0" Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="11,9" Margin="0,0,0,12">
                        <StackPanel>
                            <TextBlock Text="BETRIEBSMODUS" FontSize="10.5" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,6"/>
                            <RadioButton x:Name="RbModeCheck" Content="Nur prüfen (Diagnose — sicher)" IsChecked="False" Margin="0,0,0,6"/>
                            <RadioButton x:Name="RbModeRepair" Content="Prüfen, reparieren &amp; Updates installieren" IsChecked="True" FontWeight="SemiBold"/>
                        </StackPanel>
                    </Border>

                    <!-- Mode & Quick Profiles -->
                    <StackPanel Grid.Row="1" Margin="0,0,0,6">
                        <TextBlock Text="PROFILE (1-KLICK)" FontSize="10" FontWeight="Bold" Foreground="#64748B" Margin="2,0,0,4"/>
                        <UniformGrid Columns="3" Margin="0,0,0,8">
                            <Button x:Name="BtnProfileQuick" Content="Schnell" Style="{StaticResource SecondaryBtn}" Padding="6,4" FontSize="11.5" Margin="0,0,3,0"/>
                            <Button x:Name="BtnProfileFull" Content="Voll-Wartung" Style="{StaticResource SecondaryBtn}" Padding="6,4" FontSize="11.5" Margin="2,0,2,0"/>
                            <Button x:Name="BtnProfileGaming" Content="Gaming/Stream" Style="{StaticResource SecondaryBtn}" Padding="6,4" FontSize="11.5" Margin="3,0,0,0"/>
                        </UniformGrid>
                        <Grid Margin="2,0,2,0">
                            <TextBlock Text="PRÜF- &amp; REPARATURMODULE" FontSize="10.5" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center"/>
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                            <Button x:Name="BtnSelAll" Content="Alle" Style="{StaticResource LinkBtn}" Margin="0,0,8,0"/>
                            <Button x:Name="BtnSelDefault" Content="Standard" Style="{StaticResource LinkBtn}" Margin="0,0,8,0"/>
                                <Button x:Name="BtnSelNone" Content="Keine" Style="{StaticResource LinkBtn}"/>
                            </StackPanel>
                        </Grid>
                    </StackPanel>

                    <!-- Module List -->
                    <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto" Padding="0,0,4,0">
                        <StackPanel>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkRestorePoint" Content="Wiederherstellungspunkt erstellen" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Sicherung vor Änderungen (Reparaturmodus)" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkServicesNet" Content="Dienste &amp; Netzwerk prüfen" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Update-Dienste, DNS-Cache &amp; Verbindung" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkDiskHealth" Content="Datenträger &amp; SMART-Status" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="SSD/HDD-Gesundheit, Speicher &amp; NTFS-Scan" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkDiskOptimize" Content="Defragmentierung &amp; TRIM" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="HDD-Fragmentierung analysieren, SSD-TRIM prüfen" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkSystemFiles" Content="Systemdateien (DISM &amp; SFC)" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Smart-Modus: repariert nur bei Bedarf" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkDrivers" Content="Treiber &amp; Geräte prüfen" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Fehlercodes, Signaturen, Rescan &amp; Neustart" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkHardwareGaming" Content="Hardware, GPU &amp; Gaming-Check" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="GPU/VRAM, BIOS, TPM, RAM, VC++ &amp; Autostart" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkCleanup" Content="Temp-Dateien bereinigen" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Nur sichere Temp-Dateien (&gt;24 Std. alt)" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkRegistryHygiene" Content="Registry-Reste prüfen" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Tote Autostart- &amp; Uninstall-Einträge (Backup vor Löschung)" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkWindowsUpdate" Content="Windows- &amp; Treiber-Updates" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Über nativen Windows Update Agent" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkPrograms" Content="Programme &amp; Apps (WinGet)" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Updates &amp; beschädigte Store-/AppX-Pakete" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,5">
                                <StackPanel>
                                    <CheckBox x:Name="ChkSecurity" Content="Sicherheit &amp; Defender" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Echtzeitschutz, Signaturen &amp; QuickScan" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                            <Border Background="#131B24" CornerRadius="7" Padding="9,7" Margin="0,0,0,4">
                                <StackPanel>
                                    <CheckBox x:Name="ChkEventLog" Content="Ereignisprotokoll (7 Tage)" IsChecked="True" FontWeight="SemiBold"/>
                                    <TextBlock Text="Kritische System- &amp; Anwendungsfehler" FontSize="11" Foreground="#64748B" Margin="21,1,0,0"/>
                                </StackPanel>
                            </Border>
                        </StackPanel>
                    </ScrollViewer>

                    <!-- Extra Options -->
                    <Border Grid.Row="3" BorderBrush="#2B3646" BorderThickness="0,1,0,0" Padding="2,10,2,8" Margin="0,6,0,4">
                        <StackPanel>
                            <CheckBox x:Name="ChkForceSystemRepair" Content="DISM &amp; SFC Tiefenreparatur erzwingen" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkDisableLanPowerSave" Content="LAN-Energiesparen deaktivieren (Repair)" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkDisableUsbPowerSave" Content="USB-Energiesparen deaktivieren (Repair)" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkExtendedCleanup" Content="Erweiterte Systembereinigung (WER/WinSxS)" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkResetWuCache" Content="Update-Cache zurücksetzen (bei Problemen)" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkIncludeUnknown" Content="WinGet: unbekannte Versionen einbeziehen" IsChecked="False" FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                            <CheckBox x:Name="ChkOpenReport" Content="HTML-Bericht am Ende automatisch öffnen" IsChecked="True" FontSize="11.5" Foreground="#CBD5E1"/>
                        </StackPanel>
                    </Border>

                    <!-- Action Buttons -->
                    <StackPanel Grid.Row="4">
                        <Button x:Name="BtnStart" Content="Prüfen &amp; Reparieren starten" Style="{StaticResource PrimaryBtn}" Margin="0,0,0,8"/>
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="8"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Button x:Name="BtnCancel" Grid.Column="0" Content="Abbrechen" Style="{StaticResource DangerBtn}" IsEnabled="False"/>
                            <Button x:Name="BtnOpenReports" Grid.Column="2" Content="Berichte-Ordner" Style="{StaticResource SecondaryBtn}"/>
                        </Grid>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- RIGHT PANEL: KPI, PROGRESS & TABS -->
            <Grid Grid.Column="2">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- KPI Cards -->
                <Grid Grid.Row="0" Margin="0,0,0,12">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>

                    <Border Grid.Column="0" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14,10">
                        <StackPanel>
                            <TextBlock x:Name="StatOK" Text="0" FontSize="26" FontWeight="Bold" Foreground="#22C55E"/>
                            <TextBlock Text="OK" FontSize="11" FontWeight="SemiBold" Foreground="#94A3B8"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Column="2" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14,10">
                        <StackPanel>
                            <TextBlock x:Name="StatFixed" Text="0" FontSize="26" FontWeight="Bold" Foreground="#38BDF8"/>
                            <TextBlock Text="REPARIERT / UPDATE" FontSize="11" FontWeight="SemiBold" Foreground="#94A3B8"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Column="4" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14,10">
                        <StackPanel>
                            <TextBlock x:Name="StatWarn" Text="0" FontSize="26" FontWeight="Bold" Foreground="#F59E0B"/>
                            <TextBlock Text="HINWEISE" FontSize="11" FontWeight="SemiBold" Foreground="#94A3B8"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Column="6" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14,10">
                        <StackPanel>
                            <TextBlock x:Name="StatErr" Text="0" FontSize="26" FontWeight="Bold" Foreground="#EF4444"/>
                            <TextBlock Text="FEHLER" FontSize="11" FontWeight="SemiBold" Foreground="#94A3B8"/>
                        </StackPanel>
                    </Border>
                </Grid>

                <!-- Progress Card -->
                <Border Grid.Row="1" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="14,11" Margin="0,0,0,12">
                    <StackPanel>
                        <Grid Margin="0,0,0,6">
                            <TextBlock x:Name="TxtStep" Text="Bereit. Wählen Sie links die gewünschten Module und starten Sie den Durchlauf." FontSize="12.5" FontWeight="SemiBold" Foreground="#E2E8F0"/>
                            <TextBlock x:Name="TxtElapsed" Text="00:00" FontSize="12" Foreground="#94A3B8" HorizontalAlignment="Right"/>
                        </Grid>
                        <ProgressBar x:Name="ProgressBarMain" Height="8" Minimum="0" Maximum="100" Value="0" Background="#0F1419" Foreground="#3B82F6" BorderThickness="0"/>
                    </StackPanel>
                </Border>

                <!-- Tabs Card -->
                <Border Grid.Row="2" Background="#19212C" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="10" Padding="10">
                    <TabControl x:Name="MainTabs" Background="Transparent" BorderThickness="0">
                        <!-- Tab 1: Live Log -->
                        <TabItem Header="Live-Protokoll">
                            <Grid Margin="2,8,2,2">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                </Grid.RowDefinitions>
                                <Grid Grid.Row="0" Margin="0,0,0,8">
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="Filter:" Foreground="#94A3B8" FontSize="12" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                        <ComboBox x:Name="CmbLogFilter" Width="160" SelectedIndex="0" FontSize="12">
                                            <ComboBoxItem Content="Alle (inkl. Details)"/>
                                            <ComboBoxItem Content="Ohne Detailzeilen"/>
                                            <ComboBoxItem Content="Nur Fehler &amp; Warnungen"/>
                                            <ComboBoxItem Content="Nur Reparaturen &amp; OK"/>
                                        </ComboBox>
                                    </StackPanel>
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                                        <Button x:Name="BtnCopyLog" Content="Log kopieren" Style="{StaticResource SecondaryBtn}" Padding="10,4" FontSize="11.5" Margin="0,0,6,0"/>
                                        <Button x:Name="BtnClearLog" Content="Ansicht leeren" Style="{StaticResource SecondaryBtn}" Padding="10,4" FontSize="11.5"/>
                                    </StackPanel>
                                </Grid>
                                <TextBox x:Name="TxtLog" Grid.Row="1"
                                         Background="#0B0F14" Foreground="#CBD5E1"
                                         BorderBrush="#2B3646" BorderThickness="1"
                                         FontFamily="Cascadia Mono, Consolas, Courier New" FontSize="11.5"
                                         IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap"
                                         VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                                         Padding="10"/>
                            </Grid>
                        </TabItem>

                        <!-- Tab 2: Findings Table -->
                        <TabItem Header="Ergebnisse &amp; Probleme">
                            <Grid Margin="2,8,2,2">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                </Grid.RowDefinitions>
                                <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,8">
                                    <TextBlock Text="Status-Filter:" Foreground="#94A3B8" FontSize="12" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                    <ComboBox x:Name="CmbFindFilter" Width="150" SelectedIndex="0" FontSize="12">
                                        <ComboBoxItem Content="Alle Einträge"/>
                                        <ComboBoxItem Content="Fehler"/>
                                        <ComboBoxItem Content="Hinweis"/>
                                        <ComboBoxItem Content="Repariert"/>
                                        <ComboBoxItem Content="OK"/>
                                    </ComboBox>
                                    <Button x:Name="BtnOpenLastReport" Content="Letzten HTML-Bericht öffnen" Style="{StaticResource SecondaryBtn}" Padding="10,4" FontSize="11.5" Margin="12,0,0,0" IsEnabled="False"/>
                                </StackPanel>
                                <DataGrid x:Name="GridFindings" Grid.Row="1">
                                    <DataGrid.Columns>
                                        <DataGridTextColumn Header="Zeit" Binding="{Binding Zeit}" Width="70"/>
                                        <DataGridTextColumn Header="Modul" Binding="{Binding Modul}" Width="145"/>
                                        <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="82">
                                            <DataGridTextColumn.ElementStyle>
                                                <Style TargetType="TextBlock">
                                                    <Setter Property="FontWeight" Value="Bold"/>
                                                    <Style.Triggers>
                                                        <DataTrigger Binding="{Binding Status}" Value="OK">
                                                            <Setter Property="Foreground" Value="#4ADE80"/>
                                                        </DataTrigger>
                                                        <DataTrigger Binding="{Binding Status}" Value="Repariert">
                                                            <Setter Property="Foreground" Value="#38BDF8"/>
                                                        </DataTrigger>
                                                        <DataTrigger Binding="{Binding Status}" Value="Hinweis">
                                                            <Setter Property="Foreground" Value="#FBBF24"/>
                                                        </DataTrigger>
                                                        <DataTrigger Binding="{Binding Status}" Value="Fehler">
                                                            <Setter Property="Foreground" Value="#F87171"/>
                                                        </DataTrigger>
                                                    </Style.Triggers>
                                                </Style>
                                            </DataGridTextColumn.ElementStyle>
                                        </DataGridTextColumn>
                                        <DataGridTextColumn Header="Bereich" Binding="{Binding Bereich}" Width="140"/>
                                        <DataGridTextColumn Header="Meldung" Binding="{Binding Meldung}" Width="*"/>
                                        <DataGridTextColumn Header="Maßnahme" Binding="{Binding Massnahme}" Width="165"/>
                                    </DataGrid.Columns>
                                </DataGrid>
                            </Grid>
                        </TabItem>

                        <!-- Tab 3: System Overview & Shortcuts -->
                        <TabItem Header="System &amp; Werkzeuge">
                            <ScrollViewer VerticalScrollBarVisibility="Auto" Margin="4,10,4,4">
                                <StackPanel>
                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                                        <StackPanel>
                                            <TextBlock Text="SYSTEMÜBERSICHT" FontSize="11" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,8"/>
                                            <TextBlock x:Name="TxtSysDetails" FontSize="12.5" Foreground="#E2E8F0" LineHeight="22" TextWrapping="Wrap"/>
                                        </StackPanel>
                                    </Border>

                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                                        <StackPanel>
                                            <TextBlock Text="SCHNELLZUGRIFF AUF WINDOWS-WERKZEUGE" FontSize="11" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,10"/>
                                            <WrapPanel>
                                                <Button x:Name="BtnToolDevMgmt" Content="Geräte-Manager" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolWinUpdate" Content="Windows Update" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolOptUpdates" Content="Optionale Treiber-Updates" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolEventVwr" Content="Ereignisanzeige" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolServices" Content="Dienste (services.msc)" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolSecurity" Content="Windows-Sicherheit" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolRestore" Content="Wiederherstellung" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolMemDiag" Content="RAM-Test (mdsched)" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolDxDiag" Content="DirectX-Diagnose (dxdiag)" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolMsInfo" Content="Systeminfo (msinfo32)" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolStartup" Content="Autostart (Task-Manager)" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                                <Button x:Name="BtnToolStoreUpd" Content="Microsoft Store Updates" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,8"/>
                                            </WrapPanel>
                                        </StackPanel>
                                    </Border>

                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14">
                                        <StackPanel>
                                            <TextBlock Text="SICHERHEITSHINWEISE" FontSize="11" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,6"/>
                                            <TextBlock TextWrapping="Wrap" FontSize="12" Foreground="#94A3B8" LineHeight="19"
                                                       Text="• Alle Prüfungen und Reparaturen nutzen ausschließlich Windows-Bordmittel (DISM, SFC, Repair-Volume, pnputil, WinGet, Windows Update Agent, Defender).&#x0a;• Persönliche Dateien, Downloads, Desktop oder Browser-Daten werden niemals gelöscht.&#x0a;• Deaktivierte Geräte (Code 22) werden nicht eigenmächtig aktiviert.&#x0a;• Der PC wird niemals automatisch neu gestartet — Sie erhalten einen deutlichen Hinweis."/>
                                        </StackPanel>
                                    </Border>
                                </StackPanel>
                            </ScrollViewer>
                        </TabItem>

                        <!-- Tab 4: Sicherer Uninstaller & Reste-Detektiv (v1.9.0) -->
                        <TabItem Header="Deinstallieren">
                            <Grid Margin="2,8,2,2">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="1.15*" MinHeight="160"/>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="1*" MinHeight="140"/>
                                </Grid.RowDefinitions>

                                <!-- Top Banner: Einfache 3-Schritte-Anleitung -->
                                <Border Grid.Row="0" Background="#0F1D2C" BorderBrush="#2563EB" BorderThickness="1" CornerRadius="8" Padding="12,8" Margin="0,0,0,8">
                                    <TextBlock TextWrapping="Wrap" FontSize="12" Foreground="#CBD5E1"
                                               Text="Einfach in 3 Schritten:   ① Programm auswählen   →   ② Normal deinstallieren (oder direkt nach Resten suchen)   →   ③ Reste prüfen &amp; sicher entfernen (Papierkorb + Registry-Backup)."/>
                                </Border>

                                <!-- Schritt 1: Programmauswahl -->
                                <Border Grid.Row="1" Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10" Margin="0,0,0,8">
                                    <Grid>
                                        <Grid.RowDefinitions>
                                            <RowDefinition Height="Auto"/>
                                            <RowDefinition Height="*"/>
                                        </Grid.RowDefinitions>
                                        <Grid Grid.Row="0" Margin="0,0,0,8">
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="Auto"/>
                                                <ColumnDefinition Width="10"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="10"/>
                                                <ColumnDefinition Width="Auto"/>
                                                <ColumnDefinition Width="10"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <TextBlock Grid.Column="0" Text="SCHRITT 1: PROGRAMM" FontSize="11" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center"/>
                                            <TextBox x:Name="TxtUninstSearch" Grid.Column="2" ToolTip="Programmname eingeben (z. B. Discord, CCleaner, VB-Audio) — auch für 'Nur nach Resten suchen' nutzbar"
                                                     Background="#0B0F14" Foreground="#F1F5F9" BorderBrush="#334155" BorderThickness="1" Padding="8,4" FontSize="12" VerticalContentAlignment="Center"/>
                                            <CheckBox x:Name="ChkUninstStore" Grid.Column="4" Content="Store-Apps zeigen" Foreground="#CBD5E1" FontSize="11.5" VerticalAlignment="Center"/>
                                            <Button x:Name="BtnUninstRefresh" Grid.Column="6" Content="Liste laden" Style="{StaticResource SecondaryBtn}" Padding="10,4" FontSize="11.5"/>
                                        </Grid>
                                        <DataGrid x:Name="GridUninstApps" Grid.Row="1" SelectionMode="Single" IsReadOnly="True">
                                            <DataGrid.Columns>
                                                <DataGridTextColumn Header="Programm" Binding="{Binding Name}" Width="1.8*"/>
                                                <DataGridTextColumn Header="Hersteller" Binding="{Binding Publisher}" Width="1.1*"/>
                                                <DataGridTextColumn Header="Version" Binding="{Binding Version}" Width="110"/>
                                                <DataGridTextColumn Header="Größe" Binding="{Binding SizeText}" Width="78"/>
                                                <DataGridTextColumn Header="Quelle" Binding="{Binding Source}" Width="62"/>
                                            </DataGrid.Columns>
                                        </DataGrid>
                                    </Grid>
                                </Border>

                                <!-- Aktionsleiste zwischen Schritt 1 und 2/3 -->
                                <Border Grid.Row="2" Background="#0F172A" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10,8" Margin="0,0,0,8">
                                    <Grid>
                                        <Grid.RowDefinitions>
                                            <RowDefinition Height="Auto"/>
                                            <RowDefinition Height="Auto"/>
                                        </Grid.RowDefinitions>
                                        <WrapPanel Grid.Row="0" VerticalAlignment="Center">
                                            <Button x:Name="BtnUninstRun" Content="Deinstallieren &amp; Reste suchen" Style="{StaticResource PrimaryBtn}" Padding="14,7" Margin="0,0,8,0"/>
                                            <Button x:Name="BtnUninstScanOnly" Content="Nur nach Resten suchen" Style="{StaticResource SecondaryBtn}" Padding="12,7" Margin="0,0,12,0"/>
                                            <CheckBox x:Name="ChkUninstRestorePt" Content="Vorher Wiederherstellungspunkt (empfohlen)" IsChecked="True" Foreground="#CBD5E1" FontSize="11.5" VerticalAlignment="Center"/>
                                        </WrapPanel>
                                        <TextBlock x:Name="TxtUninstStatus" Grid.Row="1" Text="Klicke auf 'Liste laden', um alle installierten Programme anzuzeigen — oder tippe oben einen Namen ein und klicke 'Nur nach Resten suchen'."
                                                   FontSize="11.5" Foreground="#94A3B8" Margin="0,6,0,0" TextWrapping="Wrap"/>
                                    </Grid>
                                </Border>

                                <!-- Schritt 2 & 3: Gefundene Reste prüfen & sicher entfernen -->
                                <Border Grid.Row="3" Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10">
                                    <Grid>
                                        <Grid.RowDefinitions>
                                            <RowDefinition Height="Auto"/>
                                            <RowDefinition Height="*"/>
                                        </Grid.RowDefinitions>
                                        <Grid Grid.Row="0" Margin="0,0,0,8">
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <TextBlock Grid.Column="0" Text="SCHRITT 2 &amp; 3: GEFUNDENE RESTE (NUR 'SICHER' IST VORAB ANGEHAKT)" FontSize="11" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center"/>
                                            <StackPanel Grid.Column="1" Orientation="Horizontal">
                                                <Button x:Name="BtnUninstSelSafe" Content="Nur Sichere" Style="{StaticResource SecondaryBtn}" Padding="8,4" FontSize="11" Margin="0,0,5,0"/>
                                                <Button x:Name="BtnUninstSelNone" Content="Keine" Style="{StaticResource SecondaryBtn}" Padding="8,4" FontSize="11" Margin="0,0,5,0"/>
                                                <Button x:Name="BtnUninstOpenBackup" Content="Backup-Ordner" Style="{StaticResource SecondaryBtn}" Padding="8,4" FontSize="11" Margin="0,0,8,0"/>
                                                <Button x:Name="BtnUninstClean" Content="Markierte Reste entfernen" Style="{StaticResource DangerBtn}" Padding="11,4" FontSize="11.5" IsEnabled="False"/>
                                            </StackPanel>
                                        </Grid>
                                        <DataGrid x:Name="GridUninstLeftovers" Grid.Row="1" CanUserAddRows="False" CanUserDeleteRows="False">
                                            <DataGrid.Columns>
                                                <DataGridCheckBoxColumn Header="✓" Binding="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Width="38"/>
                                                <DataGridTextColumn Header="Einstufung" Binding="{Binding Confidence}" Width="78" IsReadOnly="True">
                                                    <DataGridTextColumn.ElementStyle>
                                                        <Style TargetType="TextBlock">
                                                            <Setter Property="FontWeight" Value="Bold"/>
                                                            <Style.Triggers>
                                                                <DataTrigger Binding="{Binding Confidence}" Value="Sicher">
                                                                    <Setter Property="Foreground" Value="#4ADE80"/>
                                                                </DataTrigger>
                                                                <DataTrigger Binding="{Binding Confidence}" Value="Prüfen">
                                                                    <Setter Property="Foreground" Value="#FBBF24"/>
                                                                </DataTrigger>
                                                                <DataTrigger Binding="{Binding Confidence}" Value="Nur Info">
                                                                    <Setter Property="Foreground" Value="#94A3B8"/>
                                                                </DataTrigger>
                                                            </Style.Triggers>
                                                        </Style>
                                                    </DataGridTextColumn.ElementStyle>
                                                </DataGridTextColumn>
                                                <DataGridTextColumn Header="Bereich" Binding="{Binding Area}" Width="125" IsReadOnly="True"/>
                                                <DataGridTextColumn Header="Pfad / Eintrag" Binding="{Binding Target}" Width="1.6*" IsReadOnly="True"/>
                                                <DataGridTextColumn Header="Hinweis / Größe" Binding="{Binding Detail}" Width="1.2*" IsReadOnly="True"/>
                                            </DataGrid.Columns>
                                        </DataGrid>
                                    </Grid>
                                </Border>
                            </Grid>
                        </TabItem>

                        <!-- Tab 5: Hardware-spezifische Anleitungen (v1.10.0) -->
                        <TabItem Header="Anleitungen">
                            <Grid Margin="2,8,2,2">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                </Grid.RowDefinitions>

                                <!-- Top Info Banner -->
                                <Border Grid.Row="0" Background="#0F1D2C" BorderBrush="#2563EB" BorderThickness="1" CornerRadius="8" Padding="12,9" Margin="0,0,0,8">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel Grid.Column="0" Margin="0,0,12,0">
                                            <TextBlock Text="ECHT GEPRÜFTE, AUF DIESEN PC ZUGESCHNITTENE ANLEITUNGEN" FontSize="11" FontWeight="Bold" Foreground="#60A5FA" Margin="0,0,0,3"/>
                                            <TextBlock x:Name="TxtGuidesProfile" Text="Klicke auf 'Jetzt echt prüfen', um Mainboard, BIOS, RAM-Slots/Takt/Fallbacks, GPUs, AIDA64 &amp; Einstellungen live auszulesen."
                                                       FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap"/>
                                        </StackPanel>
                                        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                            <Button x:Name="BtnGuidesRefresh" Content="Jetzt echt prüfen" Style="{StaticResource PrimaryBtn}" Padding="13,6" Margin="0,0,6,0"/>
                                            <Button x:Name="BtnGuidesCopy" Content="Alle kopieren" Style="{StaticResource SecondaryBtn}" Padding="11,6"/>
                                        </StackPanel>
                                    </Grid>
                                </Border>

                                <TextBlock x:Name="TxtGuidesStatus" Grid.Row="1" Text="Nichts geraten: Alle Schritte basieren direkt auf den aktuell erkannten Hardware-Daten und deinem Verlauf (config\history.json)."
                                           FontSize="11.5" Foreground="#94A3B8" Margin="2,0,2,8" TextWrapping="Wrap"/>

                                <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto">
                                    <ItemsControl x:Name="ListGuides">
                                        <ItemsControl.ItemTemplate>
                                            <DataTemplate>
                                                <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,10">
                                                    <StackPanel>
                                                        <DockPanel Margin="0,0,0,6">
                                                            <Border DockPanel.Dock="Left" Background="{Binding BadgeBg}" BorderBrush="{Binding BadgeColor}" BorderThickness="1" CornerRadius="999" Padding="8,2" Margin="0,0,10,0" VerticalAlignment="Center">
                                                                <TextBlock Text="{Binding Severity}" FontSize="10" FontWeight="Bold" Foreground="{Binding BadgeColor}"/>
                                                            </Border>
                                                            <TextBlock Text="{Binding Title}" FontSize="13.5" FontWeight="SemiBold" Foreground="#F1F5F9" TextWrapping="Wrap" VerticalAlignment="Center"/>
                                                        </DockPanel>
                                                        <TextBlock Text="{Binding Measured}" FontSize="11.5" Foreground="#38BDF8" TextWrapping="Wrap" Margin="0,0,0,8"/>
                                                        <TextBlock Text="{Binding Steps}" FontSize="12" Foreground="#CBD5E1" LineHeight="19" TextWrapping="Wrap"/>
                                                    </StackPanel>
                                                </Border>
                                            </DataTemplate>
                                        </ItemsControl.ItemTemplate>
                                    </ItemsControl>
                                </ScrollViewer>
                            </Grid>
                        </TabItem>

                        <!-- Tab 6: Live-Sensordaten & Hintergrund-Wächter (v1.11.0) -->
                        <TabItem Header="Livedaten">
                            <Grid Margin="2,8,2,2">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                    <RowDefinition Height="Auto"/>
                                </Grid.RowDefinitions>

                                <!-- Top toolbar -->
                                <Border Grid.Row="0" Background="#0F1D2C" BorderBrush="#2563EB" BorderThickness="1" CornerRadius="8" Padding="10,8" Margin="0,0,0,8">
                                    <DockPanel LastChildFill="True">
                                        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                            <TextBlock Text="Intervall:" FontSize="11.5" Foreground="#CBD5E1" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                            <ComboBox x:Name="CmbLiveInterval" Width="68" Height="26" SelectedIndex="1" Margin="0,0,8,0">
                                                <ComboBoxItem Content="1 s" Tag="1"/>
                                                <ComboBoxItem Content="2 s" Tag="2"/>
                                                <ComboBoxItem Content="5 s" Tag="5"/>
                                                <ComboBoxItem Content="10 s" Tag="10"/>
                                            </ComboBox>
                                            <Button x:Name="BtnLiveToggle" Content="Starten" Style="{StaticResource PrimaryBtn}" Padding="12,5" Margin="0,0,6,0"/>
                                            <Button x:Name="BtnLiveRefresh" Content="Aktualisieren" Style="{StaticResource SecondaryBtn}" Padding="10,5"/>
                                        </StackPanel>
                                        <StackPanel Margin="0,0,10,0">
                                            <TextBlock Text="ECHTE LIVE-SENSORDATEN (AIDA64 Registry/WMI • LHM • NVIDIA-SMI • Windows)" FontSize="10.5" FontWeight="Bold" Foreground="#60A5FA"/>
                                            <TextBlock x:Name="TxtLiveSources" Text="Öffne diesen Tab oder klicke auf 'Aktualisieren', um alle echt verfügbaren Werte dieses PCs einzulesen."
                                                       FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap" Margin="0,2,0,0"/>
                                        </StackPanel>
                                    </DockPanel>
                                </Border>

                                <!-- Main 2-column area -->
                                <Grid Grid.Row="1">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="320"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>

                                    <!-- Left: Checkbox list of REAL sensors -->
                                    <Border Grid.Column="0" Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10">
                                        <Grid>
                                            <Grid.RowDefinitions>
                                                <RowDefinition Height="Auto"/>
                                                <RowDefinition Height="Auto"/>
                                                <RowDefinition Height="Auto"/>
                                                <RowDefinition Height="*"/>
                                            </Grid.RowDefinitions>
                                            <TextBlock Grid.Row="0" Text="VERFÜGBARE WERTE (AN/AUS)" FontSize="10.5" FontWeight="Bold" Foreground="#94A3B8" Margin="0,0,0,6"/>
                                            <TextBox x:Name="TxtLiveFilter" Grid.Row="1" Height="26" Margin="0,0,0,6" Padding="6,2"
                                                     ToolTip="Nach Sensorname, Kategorie oder Quelle filtern (z. B. CPU, GPU, Temp, Lüfter, AIDA64)"/>
                                            <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,0,0,6">
                                                <Button x:Name="BtnLiveAll" Content="Alle" Style="{StaticResource SecondaryBtn}" Padding="9,3" FontSize="11" Margin="0,0,5,0"/>
                                                <Button x:Name="BtnLiveNone" Content="Keine" Style="{StaticResource SecondaryBtn}" Padding="9,3" FontSize="11" Margin="0,0,8,0"/>
                                                <TextBlock x:Name="TxtLiveCount" Text="0 / 0 aktiv" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center"/>
                                            </StackPanel>
                                            <ScrollViewer Grid.Row="3" VerticalScrollBarVisibility="Auto">
                                                <ItemsControl x:Name="ListLiveSelect">
                                                    <ItemsControl.ItemTemplate>
                                                        <DataTemplate>
                                                            <Border BorderBrush="#1E293B" BorderThickness="0,0,0,1" Padding="2,4">
                                                                <CheckBox IsChecked="{Binding IsChecked, Mode=OneWay}" Tag="{Binding Id}" VerticalContentAlignment="Center">
                                                                    <StackPanel Margin="4,0,0,0">
                                                                        <TextBlock Text="{Binding Name}" FontSize="11.5" Foreground="#E2E8F0" TextWrapping="Wrap"/>
                                                                        <TextBlock Text="{Binding MetaLine}" FontSize="10" Foreground="#64748B"/>
                                                                    </StackPanel>
                                                                </CheckBox>
                                                            </Border>
                                                        </DataTemplate>
                                                    </ItemsControl.ItemTemplate>
                                                </ItemsControl>
                                            </ScrollViewer>
                                        </Grid>
                                    </Border>

                                    <!-- Right: Live telemetry cards -->
                                    <Border Grid.Column="2" Background="#0D131A" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10">
                                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                                            <ItemsControl x:Name="ListLiveCards">
                                                <ItemsControl.ItemsPanel>
                                                    <ItemsPanelTemplate>
                                                        <WrapPanel Orientation="Horizontal"/>
                                                    </ItemsPanelTemplate>
                                                </ItemsControl.ItemsPanel>
                                                <ItemsControl.ItemTemplate>
                                                    <DataTemplate>
                                                        <Border Width="210" Background="#131C27" BorderBrush="{Binding BorderHex}" BorderThickness="1.2" CornerRadius="8" Padding="12,10" Margin="0,0,10,10">
                                                            <StackPanel>
                                                                <DockPanel Margin="0,0,0,4">
                                                                    <Border DockPanel.Dock="Right" Background="#1E293B" CornerRadius="4" Padding="5,1" VerticalAlignment="Top">
                                                                        <TextBlock Text="{Binding Source}" FontSize="9.5" Foreground="#94A3B8"/>
                                                                    </Border>
                                                                    <TextBlock Text="{Binding Category}" FontSize="10" FontWeight="SemiBold" Foreground="#60A5FA"/>
                                                                </DockPanel>
                                                                <TextBlock Text="{Binding Name}" FontSize="11.5" Foreground="#CBD5E1" TextTrimming="CharacterEllipsis" ToolTip="{Binding Name}" Margin="0,0,0,6"/>
                                                                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                                                                    <TextBlock Text="{Binding DisplayValue}" FontSize="24" FontWeight="Bold" Foreground="{Binding ValueHex}"/>
                                                                    <TextBlock Text="{Binding Unit}" FontSize="12.5" Foreground="#94A3B8" VerticalAlignment="Bottom" Margin="4,0,0,4"/>
                                                                </StackPanel>
                                                                <TextBlock Text="{Binding MinMaxText}" FontSize="10" Foreground="#64748B"/>
                                                            </StackPanel>
                                                        </Border>
                                                    </DataTemplate>
                                                </ItemsControl.ItemTemplate>
                                            </ItemsControl>
                                        </ScrollViewer>
                                    </Border>
                                </Grid>

                                <!-- Bottom: Opt-in Background Watchdog & Popups -->
                                <Border Grid.Row="2" Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="10,7" Margin="0,8,0,0">
                                    <WrapPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <CheckBox x:Name="ChkLivePopups" Content="Kritische Popups (5 Min. Cooldown)" Foreground="#E2E8F0" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,12,0"/>
                                        <CheckBox x:Name="ChkLiveNoFullscreen" Content="Keine Popups bei Vollbild / Rahmenlos" IsChecked="True" Foreground="#E2E8F0" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,12,0"
                                                  ToolTip="Erkennt echtes Vollbild (Direct3D/SHQueryUserNotificationState) und rahmenlose Vollbild-Fenster (Monitor-Abdeckung) — Explorer/Desktop wird ignoriert."/>
                                        <CheckBox x:Name="ChkLiveAutoAida" Content="AIDA64 minimiert mitstarten" IsChecked="True" Foreground="#E2E8F0" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,12,0"
                                                  ToolTip="Startet eine vorhandene AIDA64-Installation beim Programmstart automatisch minimiert mit, falls es noch nicht läuft. (In AIDA64 unter Allgemein 'Minimieren -> Infobereich' aktivieren für reines Tray-Symbol.)"/>
                                        <CheckBox x:Name="ChkLiveAutostart" Content="Autostart minimiert im Tray" Foreground="#E2E8F0" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,12,0"
                                                  ToolTip="Legt eine Aufgabenplanungs-Logon-Aufgabe (Win11CheckupRepair_TrayStart) mit Admin-Rechten an, damit das Programm beim Windows-Start lautlos im Tray startet."/>
                                        <TextBlock Text="Beim X:" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,4,0"/>
                                        <ComboBox x:Name="CmbLiveCloseAction" Width="108" Height="23" SelectedIndex="0" Margin="0,0,12,0" ToolTip="Verhalten beim Klick auf das rote Schließen-X.">
                                            <ComboBoxItem Content="Immer fragen" Tag="Ask"/>
                                            <ComboBoxItem Content="In den Tray" Tag="Tray"/>
                                            <ComboBoxItem Content="Beenden" Tag="Exit"/>
                                        </ComboBox>
                                        <TextBlock Text="Alarm ab: CPU" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,4,0"/>
                                        <TextBox x:Name="TxtLiveCpuCrit" Text="90" Width="34" Height="22" Padding="3,0" VerticalContentAlignment="Center" Margin="0,0,8,0"/>
                                        <TextBlock Text="GPU" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,4,0"/>
                                        <TextBox x:Name="TxtLiveGpuCrit" Text="88" Width="34" Height="22" Padding="3,0" VerticalContentAlignment="Center" Margin="0,0,8,0"/>
                                        <TextBlock Text="Hotspot °C" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,4,0"/>
                                        <TextBox x:Name="TxtLiveHotCrit" Text="102" Width="38" Height="22" Padding="3,0" VerticalContentAlignment="Center" Margin="0,0,10,0"/>
                                        <Button x:Name="BtnLiveTestPopup" Content="Test-Popup" Style="{StaticResource SecondaryBtn}" Padding="9,3" FontSize="11"/>
                                    </WrapPanel>
                                </Border>
                            </Grid>
                        </TabItem>

                        <!-- Tab 7: Automatik / Zeitplan & WinGet-Ausnahmen -->
                        <TabItem Header="Automatik &amp; Ausnahmen">
                            <ScrollViewer VerticalScrollBarVisibility="Auto" Margin="4,10,4,4">
                                <StackPanel>
                                    <!-- Card 1: Status -->
                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                                        <StackPanel>
                                            <Grid Margin="0,0,0,8">
                                                <TextBlock Text="STATUS DER AUTOMATISCHEN ROUTINE" FontSize="11" FontWeight="Bold" Foreground="#64748B" VerticalAlignment="Center"/>
                                                <Border x:Name="BadgeSched" HorizontalAlignment="Right" CornerRadius="999" Padding="10,3" Background="#1E293B" BorderBrush="#475569" BorderThickness="1">
                                                    <TextBlock x:Name="TxtSchedBadge" Text="NICHT EINGERICHTET" FontSize="10.5" FontWeight="Bold" Foreground="#94A3B8"/>
                                                </Border>
                                            </Grid>
                                            <TextBlock x:Name="TxtSchedStatus" Text="Lade Status aus der Windows-Aufgabenplanung..." FontSize="12" Foreground="#CBD5E1" LineHeight="19" TextWrapping="Wrap" Margin="0,0,0,10"/>
                                            <WrapPanel>
                                                <Button x:Name="BtnSchedRefresh" Content="Status aktualisieren" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,4"/>
                                                <Button x:Name="BtnSchedTest" Content="Jetzt einmal ausführen" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,4"/>
                                                <Button x:Name="BtnSchedTaskMgr" Content="Aufgabenplanung öffnen" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,4"/>
                                                <Button x:Name="BtnSchedDelete" Content="Zeitplan löschen" Style="{StaticResource DangerBtn}" Margin="0,0,0,4"/>
                                            </WrapPanel>
                                        </StackPanel>
                                    </Border>

                                    <!-- Card 2: Schedule settings -->
                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                                        <StackPanel>
                                            <TextBlock Text="ZEITPLAN EINRICHTEN" FontSize="11" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,10"/>

                                            <Grid Margin="0,0,0,10">
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="210"/>
                                                    <ColumnDefinition Width="24"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="90"/>
                                                </Grid.ColumnDefinitions>
                                                <TextBlock Grid.Column="0" Text="Intervall:" Foreground="#CBD5E1" FontSize="12.5" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                                <ComboBox x:Name="CmbSchedInterval" Grid.Column="1" SelectedIndex="2" FontSize="12">
                                                    <ComboBoxItem Content="Täglich" Tag="1"/>
                                                    <ComboBoxItem Content="Alle 3 Tage" Tag="3"/>
                                                    <ComboBoxItem Content="Alle 7 Tage (wöchentlich)" Tag="7"/>
                                                    <ComboBoxItem Content="Alle 14 Tage" Tag="14"/>
                                                    <ComboBoxItem Content="Alle 30 Tage (monatlich)" Tag="30"/>
                                                </ComboBox>
                                                <TextBlock Grid.Column="3" Text="Uhrzeit (HH:mm):" Foreground="#CBD5E1" FontSize="12.5" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                                <TextBox x:Name="TxtSchedTime" Grid.Column="4" Text="19:00" Background="#0B0F14" Foreground="#F1F5F9" BorderBrush="#334155" BorderThickness="1" Padding="8,5" FontSize="12.5" VerticalContentAlignment="Center"/>
                                            </Grid>

                                            <StackPanel Orientation="Horizontal" Margin="0,0,0,10">
                                                <TextBlock Text="Modus:" Foreground="#CBD5E1" FontSize="12.5" VerticalAlignment="Center" Margin="0,0,12,0"/>
                                                <RadioButton x:Name="RbSchedCheck" Content="Nur prüfen (Diagnose)" IsChecked="False" Margin="0,0,18,0"/>
                                                <RadioButton x:Name="RbSchedRepair" Content="Prüfen, reparieren &amp; Updates" IsChecked="True"/>
                                            </StackPanel>

                                            <CheckBox x:Name="ChkSchedHidden" Content="Im Hintergrund ausführen (kein Konsolenfenster)" IsChecked="True" FontSize="12" Margin="0,0,0,6"/>
                                            <CheckBox x:Name="ChkSchedCatchUp" Content="Bei verpasstem Termin beim nächsten PC-Start nachholen" IsChecked="True" FontSize="12" Margin="0,0,0,6"/>
                                            <CheckBox x:Name="ChkSchedNotify" Content="Popup anzeigen, wenn Fehler oder Neustart-Hinweis auftreten" IsChecked="True" FontSize="12" Margin="0,0,0,6"/>
                                            <CheckBox x:Name="ChkSchedOpenHtml" Content="HTML-Bericht nach jedem automatischen Lauf direkt öffnen" IsChecked="False" FontSize="12" Margin="0,0,0,10"/>

                                            <TextBlock Text="Optionaler Discord-Webhook (Benachrichtigung bei Fehlern / Neustart):" FontSize="11.5" Foreground="#CBD5E1" Margin="0,2,0,4"/>
                                            <Grid Margin="0,0,0,10">
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="8"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <TextBox x:Name="TxtDiscordWebhook" Grid.Column="0" Text="" ToolTip="https://discord.com/api/webhooks/..." Background="#0B0F14" Foreground="#F1F5F9" BorderBrush="#334155" BorderThickness="1" Padding="8,5" FontSize="11.5" VerticalContentAlignment="Center"/>
                                                <Button x:Name="BtnDiscordTest" Grid.Column="2" Content="Test senden" Style="{StaticResource SecondaryBtn}" Padding="10,5" FontSize="11.5"/>
                                            </Grid>

                                            <TextBlock Text="Hinweis: Beim Speichern werden genau die Module übernommen, die links angehakt sind (plus 'unbekannte WinGet-Versionen' &amp; 'Tiefenreparatur'). Speicherung benötigt Administratorrechte."
                                                       FontSize="11.5" Foreground="#94A3B8" TextWrapping="Wrap" Margin="0,0,0,10"/>

                                            <Button x:Name="BtnSchedSave" Content="Zeitplan speichern &amp; aktivieren" Style="{StaticResource PrimaryBtn}" HorizontalAlignment="Left" Padding="18,9"/>
                                        </StackPanel>
                                    </Border>

                                    <!-- Card 3: WinGet Pin / Exclude List -->
                                    <Border Background="#111821" BorderBrush="#2B3646" BorderThickness="1" CornerRadius="8" Padding="14">
                                        <StackPanel>
                                            <TextBlock Text="WINGET-AUSNAHMEN (UPDATES SPERREN / PINNEN)" FontSize="11" FontWeight="Bold" Foreground="#64748B" Margin="0,0,0,6"/>
                                            <TextBlock Text="Einfach den Programmnamen eingeben (z. B. OBS, Epic, AIDA64) — oder direkt eine Paket-ID. Das Tool sucht die richtige WinGet-Ausnahme selbst heraus!"
                                                       FontSize="11.5" Foreground="#94A3B8" TextWrapping="Wrap" Margin="0,0,0,10"/>
                                            <Grid Margin="0,0,0,8">
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="8"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="6"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="6"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <TextBox x:Name="TxtPinId" Grid.Column="0" Text="" ToolTip="Programmname (z. B. OBS, Epic, AIDA64) oder Paket-ID (z. B. OBSProject.OBSStudio) eingeben" Background="#0B0F14" Foreground="#F1F5F9" BorderBrush="#334155" BorderThickness="1" Padding="8,5" FontSize="12" VerticalContentAlignment="Center"/>
                                                <Button x:Name="BtnPinAdd" Grid.Column="2" Content="Sperren (Pin)" Style="{StaticResource SecondaryBtn}" Padding="11,6"/>
                                                <Button x:Name="BtnPinRemove" Grid.Column="4" Content="Entsperren" Style="{StaticResource SecondaryBtn}" Padding="11,6"/>
                                                <Button x:Name="BtnPinList" Grid.Column="6" Content="Liste laden" Style="{StaticResource SecondaryBtn}" Padding="11,6"/>
                                            </Grid>
                                            <TextBox x:Name="TxtPinOutput" Height="92" Background="#0B0F14" Foreground="#CBD5E1" BorderBrush="#2B3646" BorderThickness="1"
                                                     FontFamily="Cascadia Mono, Consolas, Courier New" FontSize="11" IsReadOnly="True" TextWrapping="Wrap"
                                                     VerticalScrollBarVisibility="Auto" Padding="8" Text="Tipp: Tippe oben z. B. 'OBS' oder 'AIDA' ein und klicke 'Sperren (Pin)' — oder klicke 'Liste laden' für alle aktiven Ausnahmen."/>
                                        </StackPanel>
                                    </Border>

                                    <!-- GitHub Auto-Update Card (v1.14.0) -->
                                    <Border Background="#111821" BorderBrush="#2563EB" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,12,0,0">
                                        <StackPanel>
                                            <TextBlock Text="GITHUB AUTO-UPDATE (SELBST-AKTUALISIERUNG)" FontSize="11" FontWeight="Bold" Foreground="#60A5FA" Margin="0,0,0,4"/>
                                            <TextBlock Text="Prüft beim Start &amp; vor jedem Checkup auf neue Releases auf GitHub und installiert diese automatisch über Updater.exe (inkl. Backup &amp; Neustart)."
                                                       FontSize="11.5" Foreground="#94A3B8" TextWrapping="Wrap" Margin="0,0,0,8"/>
                                            <Grid Margin="0,0,0,8">
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="8"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                    <ColumnDefinition Width="6"/>
                                                    <ColumnDefinition Width="Auto"/>
                                                </Grid.ColumnDefinitions>
                                                <TextBox x:Name="TxtGhRepo" Grid.Column="0" Text="H3ADHUNT3R87/Win10-11-CheckupRepairUpdater"
                                                         ToolTip="GitHub-Repository im Format Benutzer/Repo"
                                                         Background="#0B0F14" Foreground="#F1F5F9" BorderBrush="#334155" BorderThickness="1" Padding="8,5" FontSize="12" VerticalContentAlignment="Center"/>
                                                <Button x:Name="BtnGhCheck" Grid.Column="2" Content="Nach Update suchen" Style="{StaticResource SecondaryBtn}" Padding="11,6"/>
                                                <Button x:Name="BtnGhInstall" Grid.Column="4" Content="Update installieren" Style="{StaticResource PrimaryBtn}" Padding="11,6" IsEnabled="False"/>
                                            </Grid>
                                            <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
                                                <CheckBox x:Name="ChkGhAutoCheck" Content="Bei Start &amp; vor dem Checkup automatisch prüfen" IsChecked="True" Margin="0,0,16,0"/>
                                                <CheckBox x:Name="ChkGhAutoInstall" Content="Gefundene Updates ohne Rückfrage installieren" Margin="0,0,0,0"/>
                                            </StackPanel>
                                            <TextBlock x:Name="TxtGhStatus" Text="Installierte Version: v1.14.4 — Bereit." FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap"/>
                                        </StackPanel>
                                    </Border>
                                </StackPanel>
                            </ScrollViewer>
                        </TabItem>
                    </TabControl>
                </Border>
            </Grid>
        </Grid>

        <!-- FOOTER -->
        <Grid Grid.Row="3" Margin="2,10,2,0">
            <TextBlock x:Name="TxtFooter" Text="Windows 11 Checkup &amp; Repair Suite • Berichte werden im Unterordner 'Reports' gespeichert." FontSize="11.5" Foreground="#64748B"/>
            <TextBlock Text="v1.14.4 • PowerShell / WPF • Keine externen Abhängigkeiten" FontSize="11.5" Foreground="#475569" HorizontalAlignment="Right"/>
        </Grid>
    </Grid>
</Window>
'@

# v1.12.2: Replace PowerShell's taskbar/titlebar icon with app.ico via AppUserModelID + WPF Icon + Win32 WM_SETICON
try {
    if (-not ("Win11Checkup.TaskbarIconHelper" -as [type])) {
        Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace Win11Checkup
{
    public static class TaskbarIconHelper
    {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadImage(IntPtr hInst, string lpszName, uint uType, int cxDesired, int cyDesired, uint fuLoad);

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern int GetSystemMetrics(int nIndex);

        public static void SetAppId(string appId)
        {
            try { SetCurrentProcessExplicitAppUserModelID(appId); } catch { }
        }

        public static void ApplyWindowIcon(IntPtr hWnd, string icoPath)
        {
            if (hWnd == IntPtr.Zero || string.IsNullOrEmpty(icoPath)) return;
            try
            {
                const uint IMAGE_ICON = 1;
                const uint LR_LOADFROMFILE = 0x0010;
                const uint WM_SETICON = 0x0080;
                int smW = GetSystemMetrics(49); // SM_CXSMICON
                int smH = GetSystemMetrics(50); // SM_CYSMICON
                int lgW = GetSystemMetrics(11); // SM_CXICON
                int lgH = GetSystemMetrics(12); // SM_CYICON
                IntPtr hSmall = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, smW, smH, LR_LOADFROMFILE);
                IntPtr hLarge = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, lgW, lgH, LR_LOADFROMFILE);
                if (hSmall != IntPtr.Zero) SendMessage(hWnd, WM_SETICON, new IntPtr(0), hSmall);
                if (hLarge != IntPtr.Zero) SendMessage(hWnd, WM_SETICON, new IntPtr(1), hLarge);
            }
            catch { }
        }
    }
}
"@
    }
    [Win11Checkup.TaskbarIconHelper]::SetAppId("Win11CheckupRepair.Suite.v1")
} catch { }

# Parse XAML
$xmlReader = New-Object System.Xml.XmlNodeReader ([xml]$xamlString)
$window = [Windows.Markup.XamlReader]::Load($xmlReader)

# Apply custom shield icon to both Titlebar and Taskbar (replaces PowerShell '>_')
$script:appIconPath = Join-Path $ScriptDir "exe_builder\app.ico"
if (Test-Path -LiteralPath $script:appIconPath) {
    try {
        $icoUri = New-Object System.Uri($script:appIconPath)
        $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create($icoUri)
    } catch { }
    $window.Add_SourceInitialized({
        try {
            $helper = New-Object System.Windows.Interop.WindowInteropHelper($window)
            if ("Win11Checkup.TaskbarIconHelper" -as [type]) {
                [Win11Checkup.TaskbarIconHelper]::ApplyWindowIcon($helper.Handle, $script:appIconPath)
            }
        } catch { }
    })
}

# Bind controls
$ctrlNames = @(
    "TxtSysHeader", "BadgeAdmin", "TxtAdminBadge", "BtnElevate",
    "BannerReboot", "TxtRebootBanner", "BtnOpenWinUpdate",
    "RbModeCheck", "RbModeRepair",
    "BtnProfileQuick", "BtnProfileFull", "BtnProfileGaming",
    "BtnSelAll", "BtnSelDefault", "BtnSelNone",
    "ChkRestorePoint", "ChkServicesNet", "ChkDiskHealth", "ChkSystemFiles",
    "ChkDrivers", "ChkHardwareGaming", "ChkCleanup", "ChkWindowsUpdate", "ChkPrograms",
    "ChkDiskOptimize", "ChkRegistryHygiene",
    "ChkSecurity", "ChkEventLog",
    "ChkForceSystemRepair", "ChkDisableLanPowerSave", "ChkDisableUsbPowerSave", "ChkExtendedCleanup", "ChkResetWuCache", "ChkIncludeUnknown", "ChkOpenReport",
    "BtnStart", "BtnCancel", "BtnOpenReports",
    "StatOK", "StatFixed", "StatWarn", "StatErr",
    "TxtStep", "TxtElapsed", "ProgressBarMain",
    "MainTabs", "CmbLogFilter", "BtnCopyLog", "BtnClearLog", "TxtLog",
    "CmbFindFilter", "BtnOpenLastReport", "GridFindings",
    "TxtSysDetails",
    "BtnToolDevMgmt", "BtnToolWinUpdate", "BtnToolOptUpdates", "BtnToolEventVwr", "BtnToolServices",
    "BtnToolSecurity", "BtnToolRestore", "BtnToolMemDiag", "BtnToolDxDiag", "BtnToolMsInfo",
    "BtnToolStartup", "BtnToolStoreUpd",
    "BadgeSched", "TxtSchedBadge", "TxtSchedStatus",
    "BtnSchedRefresh", "BtnSchedTest", "BtnSchedTaskMgr", "BtnSchedDelete",
    "CmbSchedInterval", "TxtSchedTime", "RbSchedCheck", "RbSchedRepair",
    "ChkSchedHidden", "ChkSchedCatchUp", "ChkSchedNotify", "ChkSchedOpenHtml", "TxtDiscordWebhook", "BtnDiscordTest", "BtnSchedSave",
    "TxtPinId", "BtnPinAdd", "BtnPinRemove", "BtnPinList", "TxtPinOutput",
    "TxtGhRepo", "BtnGhCheck", "BtnGhInstall", "ChkGhAutoCheck", "ChkGhAutoInstall", "TxtGhStatus",
    "TxtUninstSearch", "ChkUninstStore", "BtnUninstRefresh", "GridUninstApps",
    "BtnUninstRun", "BtnUninstScanOnly", "ChkUninstRestorePt", "TxtUninstStatus",
    "BtnUninstSelSafe", "BtnUninstSelNone", "BtnUninstOpenBackup", "BtnUninstClean", "GridUninstLeftovers",
    "TxtGuidesProfile", "BtnGuidesRefresh", "BtnGuidesCopy", "TxtGuidesStatus", "ListGuides",
    "CmbLiveInterval", "BtnLiveToggle", "BtnLiveRefresh", "TxtLiveSources",
    "TxtLiveFilter", "BtnLiveAll", "BtnLiveNone", "TxtLiveCount", "ListLiveSelect", "ListLiveCards",
    "ChkLivePopups", "ChkLiveNoFullscreen", "ChkLiveAutoAida", "ChkLiveAutostart", "CmbLiveCloseAction", "TxtLiveCpuCrit", "TxtLiveGpuCrit", "TxtLiveHotCrit", "BtnLiveTestPopup",
    "TxtFooter"
)
$ui = @{}
foreach ($n in $ctrlNames) {
    $ui[$n] = $window.FindName($n)
}

# Module checkbox map
$moduleCheckboxes = @{
    "RestorePoint"  = $ui.ChkRestorePoint
    "ServicesNet"   = $ui.ChkServicesNet
    "DiskHealth"    = $ui.ChkDiskHealth
    "SystemFiles"   = $ui.ChkSystemFiles
    "Drivers"        = $ui.ChkDrivers
    "HardwareGaming" = $ui.ChkHardwareGaming
    "Cleanup"        = $ui.ChkCleanup
    "WindowsUpdate" = $ui.ChkWindowsUpdate
    "Programs"      = $ui.ChkPrograms
    "Security"      = $ui.ChkSecurity
    "EventLog"      = $ui.ChkEventLog
    "DiskOptimize"    = $ui.ChkDiskOptimize
    "RegistryHygiene" = $ui.ChkRegistryHygiene
}

# Populate System Overview
$sysInfo = Get-SystemOverviewInfo
$winVer = "$($sysInfo.OSCaption) $($sysInfo.DisplayVersion) (Build $($sysInfo.OSBuild))"
$ui.TxtSysHeader.Text = "$($sysInfo.ComputerName)  •  $winVer  •  RAM: $($sysInfo.RAMTotalGB) GB  •  $($sysInfo.SystemDrive) frei: $($sysInfo.FreeSpaceGB) GB"

$detailsText = @(
    "Computername:        $($sysInfo.ComputerName)"
    "Benutzer:            $($sysInfo.UserName)"
    "Betriebssystem:      $winVer"
    "Architektur:         $($sysInfo.Architecture)"
    "Prozessor:           $($sysInfo.CPU)"
    "Arbeitsspeicher:     $($sysInfo.RAMTotalGB) GB gesamt ($($sysInfo.RAMFreeGB) GB frei)"
    "Systemlaufwerk:      $($sysInfo.SystemDrive) — $($sysInfo.FreeSpaceGB) GB frei von $($sysInfo.TotalSpaceGB) GB"
    "Letzter Neustart:    $($sysInfo.LastBoot) (Uptime: $($sysInfo.UptimeText))"
    "Administratorrechte: $(if ($sysInfo.IsAdmin) { 'Ja (vollständig)' } else { 'Nein (eingeschränkt)' })"
    "Ausstehender Reboot: $(if ($sysInfo.PendingReboot) { 'Ja — ' + $sysInfo.RebootReasons } else { 'Nein' })"
) -join "`r`n"
$ui.TxtSysDetails.Text = $detailsText

if ($sysInfo.IsAdmin) {
    $ui.TxtAdminBadge.Text = "ADMINISTRATOR"
} else {
    $ui.BadgeAdmin.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#451A03")
    $ui.BadgeAdmin.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F59E0B")
    $ui.TxtAdminBadge.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FDE68A")
    $ui.TxtAdminBadge.Text = "OHNE ADMIN-RECHTE"
    $ui.BtnElevate.Visibility = "Visible"
}

if ($sysInfo.PendingReboot) {
    $ui.BannerReboot.Visibility = "Visible"
    $ui.TxtRebootBanner.Text = "Ausstehender Neustart erkannt: $($sysInfo.RebootReasons)"
}

# State variables
$script:ActiveContext = $null
$script:ActiveRunspace = $null
$script:ActivePS = $null
$script:ActiveAsync = $null
$script:RunStartTime = $null
$script:AllLogEntries = New-Object System.Collections.Generic.List[string]
$script:AllFindings = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$script:FilteredFindings = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$script:LastReportPath = ""

$ui.GridFindings.ItemsSource = $script:FilteredFindings

function Test-LogMatchesFilter {
    param([string]$Line, [int]$FilterIdx)
    switch ($FilterIdx) {
        0 { return $true }
        1 { return ($Line -notmatch "\[DEBUG\]") }
        2 { return ($Line -match "\[ERROR\]|\[WARN\]|\[STEP\]") }
        3 { return ($Line -match "\[FIX\]|\[OK\]|\[STEP\]") }
        default { return $true }
    }
}

function Refresh-LogView {
    $idx = $ui.CmbLogFilter.SelectedIndex
    $sb = New-Object System.Text.StringBuilder
    foreach ($l in $script:AllLogEntries) {
        if (Test-LogMatchesFilter -Line $l -FilterIdx $idx) {
            [void]$sb.AppendLine($l)
        }
    }
    $ui.TxtLog.Text = $sb.ToString()
    $ui.TxtLog.ScrollToEnd()
}

function Refresh-FindingsView {
    $filterText = ""
    if ($ui.CmbFindFilter.SelectedItem) {
        $filterText = $ui.CmbFindFilter.SelectedItem.Content.ToString()
    }
    $script:FilteredFindings.Clear()
    foreach ($f in $script:AllFindings) {
        if ($filterText -eq "Alle Einträge" -or $filterText -eq "" -or $f.Status -eq $filterText) {
            $script:FilteredFindings.Add($f)
        }
    }
}

function Update-StartButtonText {
    if ($ui.RbModeCheck.IsChecked) {
        $ui.BtnStart.Content = "Diagnose starten (nur prüfen)"
    } else {
        $ui.BtnStart.Content = "Prüfen & Reparieren starten"
    }
}

function Set-ControlsBusy {
    param([bool]$Busy)
    $ui.BtnStart.IsEnabled = (-not $Busy)
    $ui.BtnCancel.IsEnabled = $Busy
    $ui.BtnProfileQuick.IsEnabled = (-not $Busy)
    $ui.BtnProfileFull.IsEnabled = (-not $Busy)
    $ui.BtnProfileGaming.IsEnabled = (-not $Busy)
    $ui.RbModeCheck.IsEnabled = (-not $Busy)
    $ui.RbModeRepair.IsEnabled = (-not $Busy)
    $ui.ChkForceSystemRepair.IsEnabled = (-not $Busy)
    $ui.ChkDisableLanPowerSave.IsEnabled = (-not $Busy)
    $ui.ChkDisableUsbPowerSave.IsEnabled = (-not $Busy)
    $ui.ChkExtendedCleanup.IsEnabled = (-not $Busy)
    $ui.ChkResetWuCache.IsEnabled = (-not $Busy)
    $ui.ChkIncludeUnknown.IsEnabled = (-not $Busy)
    foreach ($cb in $moduleCheckboxes.Values) {
        $cb.IsEnabled = (-not $Busy)
    }
}

# Wire UI Events
$ui.RbModeCheck.Add_Checked({ Update-StartButtonText })
$ui.RbModeRepair.Add_Checked({ Update-StartButtonText })
$ui.CmbLogFilter.Add_SelectionChanged({ Refresh-LogView })
$ui.CmbFindFilter.Add_SelectionChanged({ Refresh-FindingsView })

# 1-Klick-Profile (v1.4.0)
$ui.BtnProfileQuick.Add_Click({
    $ui.RbModeCheck.IsChecked = $true
    $quick = @("ServicesNet", "DiskHealth", "DiskOptimize", "Drivers", "Security", "EventLog")
    foreach ($k in $moduleCheckboxes.Keys) { $moduleCheckboxes[$k].IsChecked = ($quick -contains $k) }
    $ui.ChkForceSystemRepair.IsChecked = $false
    $ui.ChkResetWuCache.IsChecked = $false
    $ui.ChkIncludeUnknown.IsChecked = $false
    $ui.TxtStep.Text = "Profil geladen: Schnellcheck (Diagnose, 6 Kernmodule)"
})
$ui.BtnProfileFull.Add_Click({
    $ui.RbModeRepair.IsChecked = $true
    foreach ($cb in $moduleCheckboxes.Values) { $cb.IsChecked = $true }
    $ui.ChkForceSystemRepair.IsChecked = $false
    $ui.ChkResetWuCache.IsChecked = $false
    $ui.ChkIncludeUnknown.IsChecked = $false
    $ui.TxtStep.Text = "Profil geladen: Voll-Wartung (Smart-Modus aktiv, alle 13 Module)"
})
$ui.BtnProfileGaming.Add_Click({
    $ui.RbModeRepair.IsChecked = $true
    $gaming = @("RestorePoint", "ServicesNet", "DiskHealth", "DiskOptimize", "Drivers", "HardwareGaming", "Cleanup", "WindowsUpdate", "Programs", "EventLog")
    foreach ($k in $moduleCheckboxes.Keys) { $moduleCheckboxes[$k].IsChecked = ($gaming -contains $k) }
    $ui.ChkForceSystemRepair.IsChecked = $false
    $ui.ChkResetWuCache.IsChecked = $false
    $ui.ChkIncludeUnknown.IsChecked = $false
    $ui.TxtStep.Text = "Profil geladen: Gaming & Streaming (GPU, LAN, Updates & Cleanup)"
})

$ui.BtnSelAll.Add_Click({
    foreach ($cb in $moduleCheckboxes.Values) { $cb.IsChecked = $true }
})
$ui.BtnSelNone.Add_Click({
    foreach ($cb in $moduleCheckboxes.Values) { $cb.IsChecked = $false }
})
$ui.BtnSelDefault.Add_Click({
    foreach ($cb in $moduleCheckboxes.Values) { $cb.IsChecked = $true }
    $ui.ChkForceSystemRepair.IsChecked = $false
    $ui.ChkResetWuCache.IsChecked = $false
    $ui.ChkIncludeUnknown.IsChecked = $false
})

$ui.BtnCopyLog.Add_Click({
    if ($ui.TxtLog.Text.Length -gt 0) {
        [System.Windows.Clipboard]::SetText($ui.TxtLog.Text)
        $ui.TxtFooter.Text = "Protokoll in die Zwischenablage kopiert."
    }
})
$ui.BtnClearLog.Add_Click({
    $ui.TxtLog.Clear()
})

$ui.BtnElevate.Add_Click({
    try {
        $exe = (Get-Process -Id $PID).Path
        $argList = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
        Start-Process -FilePath $exe -ArgumentList $argList -Verb RunAs
        $window.Close()
    } catch {
        [System.Windows.MessageBox]::Show("Administrator-Start wurde abgebrochen oder schlug fehl: $($_.Exception.Message)", "Hinweis", "OK", "Warning") | Out-Null
    }
})

$ui.BtnOpenReports.Add_Click({
    if (-not (Test-Path -LiteralPath $ReportDir)) {
        New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null
    }
    Start-Process -FilePath "explorer.exe" -ArgumentList "`"$ReportDir`""
})

$ui.BtnOpenLastReport.Add_Click({
    if ($script:LastReportPath -and (Test-Path -LiteralPath $script:LastReportPath)) {
        Start-Process -FilePath $script:LastReportPath
    }
})

# Quick tools
$ui.BtnOpenWinUpdate.Add_Click({ Start-Process "ms-settings:windowsupdate" })
$ui.BtnToolWinUpdate.Add_Click({ Start-Process "ms-settings:windowsupdate" })
$ui.BtnToolOptUpdates.Add_Click({ Start-Process "ms-settings:windowsupdate-optionalupdates" })
$ui.BtnToolDevMgmt.Add_Click({ Start-Process "devmgmt.msc" })
$ui.BtnToolEventVwr.Add_Click({ Start-Process "eventvwr.msc" })
$ui.BtnToolServices.Add_Click({ Start-Process "services.msc" })
$ui.BtnToolSecurity.Add_Click({ Start-Process "windowsdefender:" })
$ui.BtnToolRestore.Add_Click({ Start-Process "rstrui.exe" })
$ui.BtnToolMemDiag.Add_Click({ Start-Process "mdsched.exe" })
$ui.BtnToolDxDiag.Add_Click({ Start-Process "dxdiag.exe" })
$ui.BtnToolMsInfo.Add_Click({ Start-Process "msinfo32.exe" })
$ui.BtnToolStartup.Add_Click({ Start-Process "taskmgr.exe" -ArgumentList "/0 /startup" })
$ui.BtnToolStoreUpd.Add_Click({
    try { Start-Process "ms-windows-store://downloadsandupdates" } catch {
        [System.Windows.MessageBox]::Show("Microsoft Store konnte nicht geöffnet werden.", "Hinweis", "OK", "Information") | Out-Null
    }
})

# Polling timer for live updates from background runspace
$pollTimer = New-Object System.Windows.Threading.DispatcherTimer
$pollTimer.Interval = [TimeSpan]::FromMilliseconds(150)
$pollTimer.Add_Tick({
    $ctx = $script:ActiveContext
    if ($null -eq $ctx) { return }

    # Drain log queue
    $filterIdx = $ui.CmbLogFilter.SelectedIndex
    $logSb = New-Object System.Text.StringBuilder
    $dequeuedLine = $null
    while ($ctx.LogLines.TryDequeue([ref]$dequeuedLine)) {
        $script:AllLogEntries.Add($dequeuedLine)
        if (Test-LogMatchesFilter -Line $dequeuedLine -FilterIdx $filterIdx) {
            [void]$logSb.AppendLine($dequeuedLine)
        }
    }
    if ($logSb.Length -gt 0) {
        $ui.TxtLog.AppendText($logSb.ToString())
        $ui.TxtLog.ScrollToEnd()
    }

    # Drain findings queue
    $findFilterText = ""
    if ($ui.CmbFindFilter.SelectedItem) {
        $findFilterText = $ui.CmbFindFilter.SelectedItem.Content.ToString()
    }
    $dequeuedFinding = $null
    while ($ctx.FindingsQueue.TryDequeue([ref]$dequeuedFinding)) {
        $script:AllFindings.Add($dequeuedFinding)
        if ($findFilterText -eq "Alle Einträge" -or $findFilterText -eq "" -or $dequeuedFinding.Status -eq $findFilterText) {
            $script:FilteredFindings.Add($dequeuedFinding)
        }
    }

    # Update KPIs & Progress
    $ui.StatOK.Text = $ctx.Stats.OK.ToString()
    $ui.StatFixed.Text = $ctx.Stats.Fixed.ToString()
    $ui.StatWarn.Text = $ctx.Stats.Warnings.ToString()
    $ui.StatErr.Text = $ctx.Stats.Errors.ToString()
    $ui.ProgressBarMain.Value = $ctx.ProgressPercent
    $ui.TxtStep.Text = $ctx.CurrentStep

    if ($script:RunStartTime) {
        $elapsed = (Get-Date) - $script:RunStartTime
        $ui.TxtElapsed.Text = "{0:D2}:{1:D2}" -f [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
    }

    # Finished?
    if ($ctx.Done -or ($script:ActiveAsync -and $script:ActiveAsync.IsCompleted)) {
        $pollTimer.Stop()

        try {
            if ($script:ActivePS -and $script:ActiveAsync) {
                $null = $script:ActivePS.EndInvoke($script:ActiveAsync)
            }
        } catch {
            $errLine = "[$(Get-Date -Format 'HH:mm:ss')] [ERROR] Runspace-Fehler: $($_.Exception.Message)"
            $script:AllLogEntries.Add($errLine)
            $ui.TxtLog.AppendText($errLine + "`r`n")
            $ui.TxtLog.ScrollToEnd()
        } finally {
            if ($script:ActivePS) { try { $script:ActivePS.Dispose() } catch {}; $script:ActivePS = $null }
            if ($script:ActiveRunspace) { try { $script:ActiveRunspace.Close(); $script:ActiveRunspace.Dispose() } catch {}; $script:ActiveRunspace = $null }
            $script:ActiveAsync = $null
        }

        Set-ControlsBusy -Busy $false

        if ($ctx.RebootRecommended) {
            $ui.BannerReboot.Visibility = "Visible"
            $ui.TxtRebootBanner.Text = "Neustart empfohlen! Einige Updates oder Systemreparaturen werden erst nach einem Neustart vollständig aktiv."
        }

        if ($ctx.HtmlReportPath -and (Test-Path -LiteralPath $ctx.HtmlReportPath)) {
            $script:LastReportPath = $ctx.HtmlReportPath
            $ui.BtnOpenLastReport.IsEnabled = $true
            $ui.TxtFooter.Text = "Fertig! Bericht gespeichert: $($ctx.HtmlReportPath)"
            if ($ui.ChkOpenReport.IsChecked) {
                Start-Process -FilePath $ctx.HtmlReportPath
            }
        }
    }
})

# Start Run
$ui.BtnStart.Add_Click({
    $selected = @()
    foreach ($kv in $moduleCheckboxes.GetEnumerator()) {
        if ($kv.Value.IsChecked) { $selected += $kv.Key }
    }
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Bitte mindestens ein Modul auswählen.", "Hinweis", "OK", "Information") | Out-Null
        return
    }

    # Check for newer GitHub release before starting the checkup (v1.14.0)
    if ($ui.ChkGhAutoCheck.IsChecked -eq $true) {
        try {
            $updatingNow = Invoke-GitHubCheckUI -PromptIfAvailable -AllowAutoInstall
            if ($updatingNow) { return }
        } catch { }
    }

    $runMode = if ($ui.RbModeRepair.IsChecked) { "Repair" } else { "Check" }

    if ($runMode -eq "Repair" -and -not $sysInfo.IsAdmin) {
        $ans = [System.Windows.MessageBox]::Show(
            "Das Programm läuft aktuell OHNE Administratorrechte.`nSystemreparaturen (DISM/SFC), Treiber-Neustarts und Windows Updates funktionieren nur als Administrator.`n`nTrotzdem im eingeschränkten Modus starten?",
            "Administratorrechte fehlen",
            "YesNo",
            "Warning"
        )
        if ($ans -ne "Yes") { return }
    }

    if ($ui.ChkResetWuCache.IsChecked -and $runMode -eq "Repair") {
        $ans = [System.Windows.MessageBox]::Show(
            "Sie haben 'Update-Cache zurücksetzen' aktiviert.`nDabei werden SoftwareDistribution & catroot2 umbenannt (Backup bleibt erhalten).`n`nFortfahren?",
            "Update-Cache zurücksetzen",
            "YesNo",
            "Question"
        )
        if ($ans -ne "Yes") { return }
    }

    # Reset UI
    $script:AllLogEntries.Clear()
    $script:AllFindings.Clear()
    $script:FilteredFindings.Clear()
    $ui.TxtLog.Clear()
    $ui.StatOK.Text = "0"
    $ui.StatFixed.Text = "0"
    $ui.StatWarn.Text = "0"
    $ui.StatErr.Text = "0"
    $ui.ProgressBarMain.Value = 0
    $ui.TxtElapsed.Text = "00:00"
    $ui.TxtStep.Text = "Initialisiere..."
    $ui.MainTabs.SelectedIndex = 0
    Set-ControlsBusy -Busy $true

    $script:ActiveContext = New-CheckupContext -Mode $runMode `
        -ResetUpdateCache ([bool]$ui.ChkResetWuCache.IsChecked) `
        -IncludeUnknownPrograms ([bool]$ui.ChkIncludeUnknown.IsChecked) `
        -ForceSystemRepair ([bool]$ui.ChkForceSystemRepair.IsChecked) `
        -DisableLanPowerSave ([bool]$ui.ChkDisableLanPowerSave.IsChecked) `
        -DisableUsbPowerSave ([bool]$ui.ChkDisableUsbPowerSave.IsChecked) `
        -ExtendedCleanup ([bool]$ui.ChkExtendedCleanup.IsChecked) `
        -ConsoleOutput $false
    $script:RunStartTime = Get-Date

    # Background Runspace (keeps WPF UI responsive!)
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = "STA"
    $rs.ThreadOptions = "ReuseThread"
    $rs.Open()

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($EngineFile, $Ctx, $Modules, $OutDir)
        . $EngineFile
        Invoke-CheckupSuite -Context $Ctx -SelectedModules $Modules -ReportDir $OutDir
    }).AddArgument($EnginePath).AddArgument($script:ActiveContext).AddArgument($selected).AddArgument($ReportDir)

    $script:ActiveRunspace = $rs
    $script:ActivePS = $ps
    $script:ActiveAsync = $ps.BeginInvoke()
    $pollTimer.Start()
})

# Cancel Run
$ui.BtnCancel.Add_Click({
    if ($script:ActiveContext) {
        $script:ActiveContext.CancelRequested = $true
        $ui.TxtStep.Text = "Abbruch wird durchgeführt (beende laufenden Schritt)..."
        $ui.BtnCancel.IsEnabled = $false
        try {
            if ($script:ActiveContext.CurrentProcess -and -not $script:ActiveContext.CurrentProcess.HasExited) {
                $script:ActiveContext.CurrentProcess.Kill()
            }
        } catch {}
    }
})

function Get-CloseActionSetting {
    try {
        if ($ui.CmbLiveCloseAction -and $ui.CmbLiveCloseAction.SelectedItem -and $ui.CmbLiveCloseAction.SelectedItem.Tag) {
            return [string]$ui.CmbLiveCloseAction.SelectedItem.Tag
        }
    } catch { }
    return "Ask"
}

function Set-CloseActionSetting {
    param([string]$Action)
    try {
        if (-not $ui.CmbLiveCloseAction) { return }
        for ($i = 0; $i -lt $ui.CmbLiveCloseAction.Items.Count; $i++) {
            if ([string]$ui.CmbLiveCloseAction.Items[$i].Tag -eq $Action) {
                $ui.CmbLiveCloseAction.SelectedIndex = $i
                break
            }
        }
    } catch { }
}

function Show-CloseChoiceDialog {
    $dlgXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Schließen oder im Tray lassen?" Width="470" Height="215"
        WindowStartupLocation="CenterOwner" ResizeMode="NoResize"
        Background="#0F161F" Foreground="#E2E8F0" FontFamily="Segoe UI">
    <Grid Margin="20,18,20,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="Was soll beim Schließen passieren?" FontSize="15" FontWeight="Bold" Foreground="#F8FAFC" Margin="0,0,0,6"/>
        <TextBlock Grid.Row="1" Text="Im Infobereich (Tray) läuft die Live-Überwachung lautlos weiter und warnt bei kritischen Temperaturen oder Hardware-Fehlern."
                   FontSize="12" Foreground="#94A3B8" TextWrapping="Wrap" Margin="0,0,0,12"/>
        <CheckBox x:Name="ChkRemember" Grid.Row="2" Content="Entscheidung merken (jederzeit im Tab 'Livedaten' unter 'Beim X' änderbar)"
                  FontSize="11.5" Foreground="#CBD5E1" Margin="0,0,0,14"/>
        <StackPanel Grid.Row="4" Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="BtnDlgTray" Content="In den Tray minimieren" Padding="14,7" Margin="0,0,8,0"
                    Background="#2563EB" Foreground="#FFFFFF" BorderThickness="0" FontWeight="SemiBold" Cursor="Hand"/>
            <Button x:Name="BtnDlgExit" Content="Programm beenden" Padding="13,7" Margin="0,0,8,0"
                    Background="#DC2626" Foreground="#FFFFFF" BorderThickness="0" FontWeight="SemiBold" Cursor="Hand"/>
            <Button x:Name="BtnDlgCancel" Content="Abbrechen" Padding="12,7"
                    Background="#1E293B" Foreground="#E2E8F0" BorderBrush="#334155" BorderThickness="1" Cursor="Hand"/>
        </StackPanel>
    </Grid>
</Window>
"@
    $xr = New-Object System.Xml.XmlNodeReader ([xml]$dlgXaml)
    $dlg = [Windows.Markup.XamlReader]::Load($xr)
    if ($window.IsLoaded -and $window.IsVisible) { $dlg.Owner = $window }
    $btnTray = $dlg.FindName("BtnDlgTray")
    $btnExit = $dlg.FindName("BtnDlgExit")
    $btnCan  = $dlg.FindName("BtnDlgCancel")
    $chkRem  = $dlg.FindName("ChkRemember")
    $st = @{ Choice = "Cancel"; Remember = $false; Chk = $chkRem }
    $btnTray.Tag = $st; $btnExit.Tag = $st; $btnCan.Tag = $st
    $btnTray.Add_Click({ param($s,$e) $s.Tag.Choice = "Tray"; $s.Tag.Remember = ($s.Tag.Chk.IsChecked -eq $true); [Windows.Window]::GetWindow($s).Close() })
    $btnExit.Add_Click({ param($s,$e) $s.Tag.Choice = "Exit"; $s.Tag.Remember = ($s.Tag.Chk.IsChecked -eq $true); [Windows.Window]::GetWindow($s).Close() })
    $btnCan.Add_Click({  param($s,$e) $s.Tag.Choice = "Cancel"; [Windows.Window]::GetWindow($s).Close() })
    [void]$dlg.ShowDialog()
    return [PSCustomObject]@{ Choice = [string]$st.Choice; Remember = [bool]$st.Remember }
}

# Safe cleanup / Tray-or-Exit choice on window close (v1.13.0)
$window.Add_Closing({
    param($s, $e)
    if ($script:trayExitRequested -ne $true) {
        $act = Get-CloseActionSetting
        if ($act -eq "Ask") {
            $res = Show-CloseChoiceDialog
            if ($res.Choice -eq "Cancel") {
                $e.Cancel = $true
                return
            }
            if ($res.Remember) {
                Set-CloseActionSetting -Action $res.Choice
                Save-LivePrefs
            }
            $act = $res.Choice
        }
        if ($act -eq "Tray") {
            $e.Cancel = $true
            Ensure-TrayIcon
            $window.ShowInTaskbar = $false
            $window.Hide()
            if (-not $script:trayHintShown) {
                $script:trayHintShown = $true
                [void](Show-TrayPopup -Title "Win11 Checkup & Repair läuft weiter" -Message "Live-Überwachung aktiv im Infobereich (Tray). Doppelklick zum Öffnen oder Rechtsklick -> Beenden." -Icon "Info" -AllowDuringFullscreen)
            }
            return
        }
    }
    if ($script:ActiveContext -and $script:ActiveContext.Running) {
        $ans = [System.Windows.MessageBox]::Show(
            "Ein Checkup/Reparatur-Lauf ist noch aktiv. Wirklich abbrechen und schließen?",
            "Lauf beenden?",
            "YesNo",
            "Warning"
        )
        if ($ans -ne "Yes") {
            $e.Cancel = $true
            return
        }
        $script:ActiveContext.CancelRequested = $true
        try {
            if ($script:ActiveContext.CurrentProcess -and -not $script:ActiveContext.CurrentProcess.HasExited) {
                $script:ActiveContext.CurrentProcess.Kill()
            }
        } catch {}
    }
    $pollTimer.Stop()
    if ($script:liveTimer) { try { $script:liveTimer.Stop() } catch {} }
    if ($script:aidaMinTimer) { try { $script:aidaMinTimer.Stop() } catch {} }
    if ($script:trayIcon) { try { $script:trayIcon.Visible = $false; $script:trayIcon.Dispose(); $script:trayIcon = $null } catch {} }
    if ($script:ActivePS) { try { $script:ActivePS.Stop(); $script:ActivePS.Dispose() } catch {} }
    if ($script:ActiveRunspace) { try { $script:ActiveRunspace.Close(); $script:ActiveRunspace.Dispose() } catch {} }
})

# ==============================================================================
# AUTOMATIK / ZEITPLAN & WINGET-AUSNAHMEN
# ==============================================================================

function Update-ScheduleStatusUI {
    param([switch]$LoadSavedIntoControls)
    $bc = [System.Windows.Media.BrushConverter]::new()
    $task = $null
    $tInfo = $null
    try {
        $task = Get-ScheduledTask -TaskName $ScheduleTaskName -ErrorAction SilentlyContinue
        if ($task) {
            $tInfo = Get-ScheduledTaskInfo -TaskName $ScheduleTaskName -ErrorAction SilentlyContinue
        }
    } catch {}

    $cfg = $null
    if (Test-Path -LiteralPath $ScheduleConfigPath) {
        try {
            $cfg = Get-Content -LiteralPath $ScheduleConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {}
    }

    if ($LoadSavedIntoControls -and $cfg) {
        try {
            if ($cfg.PSObject.Properties["IntervalDays"]) {
                $targetDays = "$($cfg.IntervalDays)"
                for ($i = 0; $i -lt $ui.CmbSchedInterval.Items.Count; $i++) {
                    if ($ui.CmbSchedInterval.Items[$i].Tag -eq $targetDays) {
                        $ui.CmbSchedInterval.SelectedIndex = $i
                        break
                    }
                }
            }
            if ($cfg.PSObject.Properties["Time"] -and $cfg.Time) { $ui.TxtSchedTime.Text = [string]$cfg.Time }
            if ($cfg.PSObject.Properties["Mode"]) {
                if ($cfg.Mode -eq "Check") { $ui.RbSchedCheck.IsChecked = $true } else { $ui.RbSchedRepair.IsChecked = $true }
            }
            if ($cfg.PSObject.Properties["Hidden"]) { $ui.ChkSchedHidden.IsChecked = [bool]$cfg.Hidden }
            if ($cfg.PSObject.Properties["CatchUp"]) { $ui.ChkSchedCatchUp.IsChecked = [bool]$cfg.CatchUp }
            if ($cfg.PSObject.Properties["NotifyOnIssues"]) { $ui.ChkSchedNotify.IsChecked = [bool]$cfg.NotifyOnIssues }
            if ($cfg.PSObject.Properties["OpenReport"]) { $ui.ChkSchedOpenHtml.IsChecked = [bool]$cfg.OpenReport }
            if ($cfg.PSObject.Properties["DiscordWebhook"] -and $cfg.DiscordWebhook) { $ui.TxtDiscordWebhook.Text = [string]$cfg.DiscordWebhook }
        } catch {}
    }

    if ($task) {
        $ui.BadgeSched.Background = $bc.ConvertFromString("#14532D")
        $ui.BadgeSched.BorderBrush = $bc.ConvertFromString("#22C55E")
        $ui.TxtSchedBadge.Foreground = $bc.ConvertFromString("#86EFAC")
        $ui.TxtSchedBadge.Text = "AKTIV ($($task.State))"
        $ui.BtnSchedTest.IsEnabled = $true
        $ui.BtnSchedDelete.IsEnabled = $true

        $nextTxt = if ($tInfo -and $tInfo.NextRunTime -and $tInfo.NextRunTime.Year -gt 2000) { $tInfo.NextRunTime.ToString("dd.MM.yyyy HH:mm") } else { "unbekannt" }
        $lastTxt = if ($tInfo -and $tInfo.LastRunTime -and $tInfo.LastRunTime.Year -gt 2000) { $tInfo.LastRunTime.ToString("dd.MM.yyyy HH:mm") + " (Code $($tInfo.LastTaskResult))" } else { "noch nicht gelaufen" }
        $cfgTxt = ""
        if ($cfg) {
            $mLabel = if ($cfg.Mode -eq "Repair") { "Prüfen, reparieren & Updates" } else { "Nur prüfen (Diagnose)" }
            $modCount = if ($cfg.PSObject.Properties["Modules"] -and $cfg.Modules) { @($cfg.Modules).Count } else { 0 }
            $cfgTxt = "`r`nIntervall: alle $($cfg.IntervalDays) Tag(e) um $($cfg.Time) Uhr  •  Modus: $mLabel  •  Module: $modCount"
        }
        $ui.TxtSchedStatus.Text = "Nächster Lauf: $nextTxt`r`nLetzter Lauf:  $lastTxt$cfgTxt"
    } else {
        $ui.BadgeSched.Background = $bc.ConvertFromString("#1E293B")
        $ui.BadgeSched.BorderBrush = $bc.ConvertFromString("#475569")
        $ui.TxtSchedBadge.Foreground = $bc.ConvertFromString("#94A3B8")
        $ui.TxtSchedBadge.Text = "NICHT EINGERICHTET"
        $ui.BtnSchedTest.IsEnabled = $false
        $ui.BtnSchedDelete.IsEnabled = $false
        $ui.TxtSchedStatus.Text = "Aktuell ist keine automatische Wartungsroutine in der Windows-Aufgabenplanung eingerichtet."
    }
}

$ui.BtnSchedRefresh.Add_Click({ Update-ScheduleStatusUI })
$ui.BtnSchedTaskMgr.Add_Click({ Start-Process "taskschd.msc" })

$ui.BtnDiscordTest.Add_Click({
    $url = $ui.TxtDiscordWebhook.Text.Trim()
    if (-not $url) {
        [System.Windows.MessageBox]::Show("Bitte zuerst eine Discord-Webhook-URL eintragen.", "Hinweis", "OK", "Information") | Out-Null
        return
    }
    try {
        Send-DiscordNotification -WebhookUrl $url -Message "**Test erfolgreich!** Win11 Checkup & Repair v1.14.4 ($env:COMPUTERNAME) ist mit diesem Discord-Kanal verbunden."
        [System.Windows.MessageBox]::Show("Test-Nachricht erfolgreich an Discord gesendet!", "Erfolg", "OK", "Information") | Out-Null
    } catch {
        [System.Windows.MessageBox]::Show("Discord-Test fehlgeschlagen: $($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
    }
})

$ui.BtnSchedSave.Add_Click({
    if (-not $sysInfo.IsAdmin) {
        [System.Windows.MessageBox]::Show(
            "Um eine automatische Wartungsaufgabe mit Administratorrechten anzulegen, starte das Programm bitte zuerst als Administrator.",
            "Administratorrechte erforderlich",
            "OK",
            "Warning"
        ) | Out-Null
        return
    }

    $timeStr = $ui.TxtSchedTime.Text.Trim()
    if ($timeStr -notmatch '^(?:[01]\d|2[0-3]):[0-5]\d$') {
        [System.Windows.MessageBox]::Show("Bitte eine gültige Uhrzeit im Format HH:mm eingeben (z. B. 19:00 oder 03:30).", "Ungültige Uhrzeit", "OK", "Warning") | Out-Null
        return
    }

    $selectedMods = @()
    foreach ($kv in $moduleCheckboxes.GetEnumerator()) {
        if ($kv.Value.IsChecked) { $selectedMods += $kv.Key }
    }
    if ($selectedMods.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Bitte links mindestens ein Modul für den automatischen Lauf anhaken.", "Keine Module gewählt", "OK", "Warning") | Out-Null
        return
    }

    $days = 7
    if ($ui.CmbSchedInterval.SelectedItem -and $ui.CmbSchedInterval.SelectedItem.Tag) {
        $days = [int]$ui.CmbSchedInterval.SelectedItem.Tag
    }
    $sMode = if ($ui.RbSchedRepair.IsChecked) { "Repair" } else { "Check" }
    $isHidden = [bool]$ui.ChkSchedHidden.IsChecked
    $isCatchUp = [bool]$ui.ChkSchedCatchUp.IsChecked
    $isNotify = [bool]$ui.ChkSchedNotify.IsChecked
    $isOpenHtml = [bool]$ui.ChkSchedOpenHtml.IsChecked
    $webhookVal = $ui.TxtDiscordWebhook.Text.Trim()
    if ($webhookVal -and -not ($webhookVal -match "^https://(ptb\.|canary\.)?discord(app)?\.com/api/webhooks/[0-9]+/[A-Za-z0-9_\-]+$")) {
        [System.Windows.MessageBox]::Show("Die Discord-Webhook-URL sieht ungültig aus (erwartet: https://discord.com/api/webhooks/...). Bitte korrigieren oder leer lassen.", "Ungültige Webhook-URL", "OK", "Warning") | Out-Null
        return
    }

    try {
        if (-not (Test-Path -LiteralPath $ConfigDir)) {
            New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
        }
        $cfgObj = [ordered]@{
            IntervalDays      = $days
            Time              = $timeStr
            Mode              = $sMode
            Modules           = $selectedMods
            ResetUpdateCache  = $false
            IncludeUnknown    = [bool]$ui.ChkIncludeUnknown.IsChecked
            ForceSystemRepair   = [bool]$ui.ChkForceSystemRepair.IsChecked
            DisableLanPowerSave = [bool]$ui.ChkDisableLanPowerSave.IsChecked
            DisableUsbPowerSave = [bool]$ui.ChkDisableUsbPowerSave.IsChecked
            ExtendedCleanup     = [bool]$ui.ChkExtendedCleanup.IsChecked
            Hidden              = $isHidden
            CatchUp           = $isCatchUp
            NotifyOnIssues    = $isNotify
            OpenReport        = $isOpenHtml
            DiscordWebhook    = $webhookVal
            SavedAt           = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
        }
        $json = $cfgObj | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($ScheduleConfigPath, $json, [System.Text.Encoding]::UTF8)

        $tParts = $timeStr -split ":"
        $atTime = (Get-Date).Date.AddHours([int]$tParts[0]).AddMinutes([int]$tParts[1])
        $winStyle = if ($isHidden) { " -WindowStyle Hidden" } else { "" }
        $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        $argStr = "-NoProfile -ExecutionPolicy Bypass$winStyle -File `"$PSCommandPath`" -Cli -ConfigPath `"$ScheduleConfigPath`""

        $action = New-ScheduledTaskAction -Execute $psExe -Argument $argStr -WorkingDirectory $ScriptDir
        $trigger = New-ScheduledTaskTrigger -Daily -DaysInterval $days -At $atTime
        $settingsParams = @{
            AllowStartIfOnBatteries    = $true
            DontStopIfGoingOnBatteries = $true
            ExecutionTimeLimit         = (New-TimeSpan -Hours 2)
        }
        if ($isCatchUp) { $settingsParams["StartWhenAvailable"] = $true }
        $settings = New-ScheduledTaskSettingsSet @settingsParams
        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Highest

        Register-ScheduledTask -TaskName $ScheduleTaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description "Automatischer Lauf der Windows 11 Checkup & Repair Suite (alle $days Tage um $timeStr)" -Force | Out-Null

        Update-ScheduleStatusUI
        [System.Windows.MessageBox]::Show(
            "Automatische Routine wurde aktiviert!`n`nIntervall: alle $days Tag(e) um $timeStr Uhr`nModule: $($selectedMods.Count)`nModus: $sMode",
            "Zeitplan gespeichert",
            "OK",
            "Information"
        ) | Out-Null
    } catch {
        [System.Windows.MessageBox]::Show("Fehler beim Einrichten der Aufgabe:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
    }
})

$ui.BtnSchedTest.Add_Click({
    try {
        Start-ScheduledTask -TaskName $ScheduleTaskName -ErrorAction Stop
        $ui.TxtFooter.Text = "Geplante Aufgabe '$ScheduleTaskName' wurde gestartet."
        Start-Sleep -Milliseconds 600
        Update-ScheduleStatusUI
    } catch {
        [System.Windows.MessageBox]::Show("Konnte Aufgabe nicht starten:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
    }
})

$ui.BtnSchedDelete.Add_Click({
    $ans = [System.Windows.MessageBox]::Show("Automatischen Zeitplan wirklich löschen?", "Zeitplan entfernen", "YesNo", "Question")
    if ($ans -ne "Yes") { return }
    try {
        Unregister-ScheduledTask -TaskName $ScheduleTaskName -Confirm:$false -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $ScheduleConfigPath) {
            Remove-Item -LiteralPath $ScheduleConfigPath -Force -ErrorAction SilentlyContinue
        }
        Update-ScheduleStatusUI
        $ui.TxtFooter.Text = "Automatischer Zeitplan wurde entfernt."
    } catch {
        [System.Windows.MessageBox]::Show("Fehler beim Löschen:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
    }
})

# WinGet Pin helpers (v1.9.3: deadlock- & crash-safe Smart-Suche per Programmname)
function Invoke-WinGetRaw {
    param([string]$ArgsText, [int]$TimeoutMs = 25000)
    $wg = Find-WinGetPath
    if (-not $wg) { return $null }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $wg
    $psi.Arguments = $ArgsText
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $p = $null
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
        # Async reads prevent stdout/stderr deadlocks
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        $exited = $p.WaitForExit($TimeoutMs)
        if (-not $exited) {
            try { $p.Kill() } catch { }
            return [PSCustomObject]@{
                ExitCode = -1
                Output   = ""
                Error    = "Zeitüberschreitung nach $([int]($TimeoutMs / 1000)) Sekunden."
                Combined = "WinGet hat nicht rechtzeitig geantwortet (Timeout)."
            }
        }
        $p.WaitForExit()
        $out = if ($outTask.Wait(3000)) { [string]$outTask.Result } else { "" }
        $err = if ($errTask.Wait(3000)) { [string]$errTask.Result } else { "" }
        $exitCode = try { [int]$p.ExitCode } catch { -1 }
        return [PSCustomObject]@{
            ExitCode = $exitCode
            Output   = $out
            Error    = $err
            Combined = ($out + "`r`n" + $err).Trim()
        }
    } finally {
        if ($p) { try { $p.Dispose() } catch { } }
    }
}

function Invoke-WinGetPinCommand {
    param([string]$ArgsText)
    try {
        $res = Invoke-WinGetRaw -ArgsText $ArgsText
        if ($null -eq $res) {
            $ui.TxtPinOutput.Text = "WinGet wurde auf diesem System nicht gefunden."
            return
        }
        $ui.TxtPinOutput.Text = if ($res.Combined) { $res.Combined } else { "(Keine Ausgabe — Exitcode $($res.ExitCode))" }
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $ui.TxtPinOutput.Text = "Fehler (Zeile $ln): $($_.Exception.Message)"
    }
}

function ConvertFrom-WinGetTable {
    param([string]$RawOutput)
    $items = New-Object System.Collections.Generic.List[object]
    if (-not $RawOutput) { return @() }

    # Strip ANSI escape sequences and collapse spinner \r updates to the final visible text per line
    $clean = [regex]::Replace($RawOutput, "\x1B\[[0-9;]*[A-Za-z]", "")
    $rawLines = $clean -split "\n"
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($rl in $rawLines) {
        $segs = @($rl -split "\r" | Where-Object { $_.Trim() -ne "" })
        if ($segs.Count -gt 0) {
            $lines.Add([string]$segs[$segs.Count - 1])
        } else {
            $lines.Add("")
        }
    }

    $sepIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^-{10,}\s*$") { $sepIdx = $i; break }
    }
    if ($sepIdx -lt 1) { return @() }

    $hdr = [string]$lines[$sepIdx - 1]
    $colIdMatch = [regex]::Match($hdr, "\s(Id|ID)\s")
    if (-not $colIdMatch.Success) { return @() }
    $idStart = $colIdMatch.Index + 1

    $colVerMatch = [regex]::Match($hdr, "\s(Version|Ver\.)\s")
    $verStart = if ($colVerMatch.Success -and $colVerMatch.Index -gt $idStart) { $colVerMatch.Index + 1 } else { -1 }

    $colSrcMatch = [regex]::Match($hdr, "\s(Source|Quelle|Pin type|Pin-Typ)")
    $srcStart = if ($colSrcMatch.Success -and $colSrcMatch.Index -gt $idStart) { $colSrcMatch.Index + 1 } else { -1 }

    $seen = @{}
    for ($i = $sepIdx + 1; $i -lt $lines.Count; $i++) {
        $ln = [string]$lines[$i]
        if (-not $ln -or $ln.Trim().Length -lt 5) { continue }
        $trim = $ln.Trim()
        if ($trim -match "^(No installed|Keine installierten|There are no|Es sind keine|\d+\s+upgrades?|\d+\s+Aktualisierung)") { break }

        $name = ""
        $pkgId = ""
        $ver = ""
        $src = ""

        if ($ln.Length -gt $idStart) {
            $name = $ln.Substring(0, [math]::Min($idStart, $ln.Length)).Trim()
            $idEnd = if ($verStart -gt $idStart) { $verStart } elseif ($srcStart -gt $idStart) { $srcStart } else { $ln.Length }
            $idLen = [math]::Max(0, [math]::Min($idEnd, $ln.Length) - $idStart)
            if ($idLen -gt 0) {
                $pkgId = $ln.Substring($idStart, $idLen).Trim()
            }
        }
        if (-not $pkgId -or $pkgId -match "\s") {
            if ($ln -match "([A-Za-z0-9\-_]+\.[A-Za-z0-9\-_\.+]+)") {
                $pkgId = $Matches[1]
                if (-not $name) {
                    $idx = $ln.IndexOf($pkgId)
                    if ($idx -gt 0) { $name = $ln.Substring(0, $idx).Trim() }
                }
            } else {
                continue
            }
        }
        if ($verStart -gt 0 -and $ln.Length -gt $verStart) {
            $verEnd = if ($srcStart -gt $verStart) { $srcStart } else { $ln.Length }
            $verLen = [math]::Max(0, [math]::Min($verEnd, $ln.Length) - $verStart)
            if ($verLen -gt 0) {
                $verPart = $ln.Substring($verStart, $verLen).Trim()
                if ($verPart) { $ver = ($verPart -split "\s+")[0] }
            }
        }
        if ($srcStart -gt 0 -and $ln.Length -gt $srcStart) {
            $src = $ln.Substring($srcStart).Trim()
        }

        $key = $pkgId.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $items.Add([PSCustomObject]@{
            Name    = $name
            Id      = $pkgId
            Version = $ver
            Source  = $src
        })
    }
    return @($items.ToArray())
}

function Show-WinGetPackagePicker {
    param(
        [string]$Title,
        [string]$Hint,
        [object[]]$Packages
    )
    $dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Programm auswählen" Height="390" Width="700"
        WindowStartupLocation="CenterOwner" Background="#0B0F14" Foreground="#F1F5F9"
        ResizeMode="CanResize">
    <Grid Margin="14">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock x:Name="DlgHint" Grid.Row="0" FontSize="12" Foreground="#CBD5E1" TextWrapping="Wrap" Margin="0,0,0,10"/>
        <DataGrid x:Name="DlgGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Single"
                  Background="#111821" Foreground="#F1F5F9" BorderBrush="#2B3646" BorderThickness="1"
                  RowBackground="#111821" AlternatingRowBackground="#16202C" GridLinesVisibility="Horizontal"
                  HorizontalGridLinesBrush="#1F2937" HeadersVisibility="Column" FontSize="12">
            <DataGrid.Columns>
                <DataGridTextColumn Header="Programm" Binding="{Binding Name}" Width="210"/>
                <DataGridTextColumn Header="Paket-ID" Binding="{Binding Id}" Width="235"/>
                <DataGridTextColumn Header="Version" Binding="{Binding Version}" Width="105"/>
                <DataGridTextColumn Header="Quelle / Typ" Binding="{Binding Source}" Width="105"/>
            </DataGrid.Columns>
        </DataGrid>
        <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="DlgCancel" Content="Abbrechen" Padding="14,6" Margin="0,0,8,0"
                    Background="#1E293B" Foreground="#E2E8F0" BorderBrush="#334155" BorderThickness="1"/>
            <Button x:Name="DlgOk" Content="Auswählen" Padding="16,6" FontWeight="SemiBold"
                    Background="#2563EB" Foreground="#FFFFFF" BorderThickness="0"/>
        </StackPanel>
    </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$dlgXaml)
    $dlg = [Windows.Markup.XamlReader]::Load($reader)
    if ($window -and $window.IsLoaded) { $dlg.Owner = $window }
    $dlg.Title = $Title
    $dlg.FindName("DlgHint").Text = $Hint
    $grid = $dlg.FindName("DlgGrid")
    $btnOk = $dlg.FindName("DlgOk")
    $btnCancel = $dlg.FindName("DlgCancel")
    $pkgArray = @($Packages)
    $grid.ItemsSource = $pkgArray
    if ($pkgArray.Count -gt 0) { $grid.SelectedIndex = 0 }

    $state = [hashtable]@{ Dlg = $dlg; Grid = $grid; Picked = $null }
    $dlg.Tag = $state
    $btnOk.Tag = $state
    $btnCancel.Tag = $state
    $grid.Tag = $state

    $btnOk.Add_Click({
        param($sender, $e)
        $st = $sender.Tag
        if ($st -and $st.Grid -and $st.Grid.SelectedItem) {
            $st.Picked = $st.Grid.SelectedItem
            $st.Dlg.DialogResult = $true
        }
    })
    $btnCancel.Add_Click({
        param($sender, $e)
        $st = $sender.Tag
        if ($st -and $st.Dlg) { $st.Dlg.DialogResult = $false }
    })
    $grid.Add_MouseDoubleClick({
        param($sender, $e)
        $st = $sender.Tag
        if ($st -and $st.Grid -and $st.Grid.SelectedItem) {
            $st.Picked = $st.Grid.SelectedItem
            $st.Dlg.DialogResult = $true
        }
    })
    [void]$dlg.ShowDialog()
    return $state.Picked
}

function Resolve-WinGetPinTarget {
    param(
        [string]$UserInput,
        [ValidateSet("Add", "Remove")][string]$Mode
    )
    $q = $UserInput.Trim()
    if (-not $q) {
        [System.Windows.MessageBox]::Show("Bitte einen Programmnamen (z. B. OBS, Epic, AIDA64) oder eine WinGet-Paket-ID eingeben.", "Eingabe fehlt", "OK", "Information") | Out-Null
        return $null
    }
    if ($q -match '^[A-Za-z0-9\-_+]+(\.[A-Za-z0-9\-_+]+)+$') {
        return $q
    }

    $ui.TxtPinOutput.Text = "Suche passendes WinGet-Paket für '$q'..."
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)

    $matchesList = @()
    if ($Mode -eq "Remove") {
        $res = Invoke-WinGetRaw -ArgsText "pin list --accept-source-agreements --disable-interactivity"
        if (-not $res) { $ui.TxtPinOutput.Text = "WinGet nicht gefunden."; return $null }
        $all = @(ConvertFrom-WinGetTable -RawOutput $res.Output)
        $ql = $q.ToLowerInvariant()
        $matchesList = @($all | Where-Object {
            ($_.Name -and $_.Name.ToLowerInvariant().Contains($ql)) -or
            ($_.Id -and $_.Id.ToLowerInvariant().Contains($ql))
        })
    } else {
        $safeQ = $q -replace '"', ''
        $res = Invoke-WinGetRaw -ArgsText "list -q `"$safeQ`" --accept-source-agreements --disable-interactivity"
        if (-not $res) { $ui.TxtPinOutput.Text = "WinGet nicht gefunden."; return $null }
        $matchesList = @(ConvertFrom-WinGetTable -RawOutput $res.Output)
        $ellipsis = [string][char]0x2026
        $wingetHits = @($matchesList | Where-Object { $_.Id -and $_.Id.Contains('.') -and (-not $_.Id.EndsWith($ellipsis)) })
        if ($wingetHits.Count -gt 0) { $matchesList = $wingetHits }
    }

    if ($matchesList.Count -eq 0) {
        $msg = if ($Mode -eq "Remove") {
            "Keine aktive Ausnahme (Pin) passend zu '$q' gefunden.`nKlicke auf 'Liste laden', um alle gesperrten Pakete zu sehen."
        } else {
            "Kein passendes installiertes WinGet-Paket für '$q' gefunden.`nPrüfe die Schreibweise oder gib direkt die Paket-ID ein."
        }
        $ui.TxtPinOutput.Text = $msg
        [System.Windows.MessageBox]::Show($msg, "Nichts gefunden", "OK", "Information") | Out-Null
        return $null
    }

    if ($matchesList.Count -eq 1) {
        $one = $matchesList[0]
        $verb = if ($Mode -eq "Remove") { "entsperren (Pin entfernen)" } else { "sperren (gegen Updates pinnen)" }
        $ask = "Passendes Paket gefunden — jetzt ${verb}?`n`n  • Programm: $($one.Name)`n  • Paket-ID: $($one.Id)`n  • Version: $($one.Version)"
        if ([System.Windows.MessageBox]::Show($ask, "Ausnahme bestätigen", "YesNo", "Question") -ne "Yes") { return $null }
        $ui.TxtPinId.Text = [string]$one.Id
        return [string]$one.Id
    }

    $title = if ($Mode -eq "Remove") { "Ausnahme zum Entsperren auswählen" } else { "Programm zum Sperren auswählen" }
    $hint = "Mehrere Treffer für '$q' gefunden. Wähle das gewünschte Programm per Klick oder Doppelklick:"
    $picked = Show-WinGetPackagePicker -Title $title -Hint $hint -Packages $matchesList
    if (-not $picked) { return $null }
    $ui.TxtPinId.Text = [string]$picked.Id
    return [string]$picked.Id
}

$ui.BtnPinList.Add_Click({
    try {
        Invoke-WinGetPinCommand -ArgsText "pin list --accept-source-agreements --disable-interactivity"
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $ui.TxtPinOutput.Text = "Fehler (Zeile $ln): $($_.Exception.Message)"
    }
})
$ui.BtnPinAdd.Add_Click({
    try {
        $resolvedId = Resolve-WinGetPinTarget -UserInput $ui.TxtPinId.Text -Mode "Add"
        if (-not $resolvedId) { return }
        if ($resolvedId -notmatch '^[A-Za-z0-9\.\-_+]+$') {
            [System.Windows.MessageBox]::Show("Die ermittelte ID '$resolvedId' ist nicht gültig.", "Ungültige ID", "OK", "Warning") | Out-Null
            return
        }
        Invoke-WinGetPinCommand -ArgsText "pin add --id `"$resolvedId`" --exact --accept-source-agreements --disable-interactivity"
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $errMsg = "Fehler beim Sperren (Zeile $ln): $($_.Exception.Message)"
        $ui.TxtPinOutput.Text = $errMsg
        [System.Windows.MessageBox]::Show($errMsg, "Fehler", "OK", "Error") | Out-Null
    }
})
$ui.BtnPinRemove.Add_Click({
    try {
        $resolvedId = Resolve-WinGetPinTarget -UserInput $ui.TxtPinId.Text -Mode "Remove"
        if (-not $resolvedId) { return }
        if ($resolvedId -notmatch '^[A-Za-z0-9\.\-_+]+$') {
            [System.Windows.MessageBox]::Show("Die ermittelte ID '$resolvedId' ist nicht gültig.", "Ungültige ID", "OK", "Warning") | Out-Null
            return
        }
        Invoke-WinGetPinCommand -ArgsText "pin remove --id `"$resolvedId`" --exact --accept-source-agreements --disable-interactivity"
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $errMsg = "Fehler beim Entsperren (Zeile $ln): $($_.Exception.Message)"
        $ui.TxtPinOutput.Text = $errMsg
        [System.Windows.MessageBox]::Show($errMsg, "Fehler", "OK", "Error") | Out-Null
    }
})

# ==============================================================================
# v1.9.0: SICHERER UNINSTALLER & RESTE-DETEKTIV (GUI-Logik)
# ==============================================================================
$script:uninstAllApps = @()
$script:uninstCurrentAppName = ""
$script:uninstLeftovers = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$ui.GridUninstLeftovers.ItemsSource = $script:uninstLeftovers
$script:uninstBackupRoot = Join-Path $ReportDir "Uninstall_Backups"

function Update-UninstAppFilter {
    $q = $ui.TxtUninstSearch.Text.Trim().ToLowerInvariant()
    if (-not $q) {
        $ui.GridUninstApps.ItemsSource = @($script:uninstAllApps)
    } else {
        $filtered = @($script:uninstAllApps | Where-Object {
            ($_.Name -and $_.Name.ToLowerInvariant().Contains($q)) -or
            ($_.Publisher -and $_.Publisher.ToLowerInvariant().Contains($q))
        })
        $ui.GridUninstApps.ItemsSource = $filtered
    }
}

function Load-UninstAppList {
    $ui.TxtUninstStatus.Text = "Lade installierte Programme..."
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
    try {
        $inclStore = [bool]$ui.ChkUninstStore.IsChecked
        $script:uninstAllApps = @(Get-InstalledProgramsList -IncludeStoreApps:$inclStore)
        Update-UninstAppFilter
        $ui.TxtUninstStatus.Text = "$($script:uninstAllApps.Count) Programme geladen. Wähle ein Programm aus und starte 'Deinstallieren & Reste suchen' — oder 'Nur nach Resten suchen'."
    } catch {
        $ui.TxtUninstStatus.Text = "Fehler beim Laden der Programmliste: $($_.Exception.Message)"
    }
}

function Invoke-UninstLeftoverScanUI {
    param(
        [string]$AppName,
        [string]$Publisher = "",
        [string]$InstallLocation = ""
    )
    if (-not $AppName -or $AppName.Trim().Length -lt 3) {
        [System.Windows.MessageBox]::Show("Bitte zuerst ein Programm in der Liste auswählen oder oben einen Programmnamen (mind. 3 Zeichen) ins Suchfeld eingeben.", "Kein Programm ausgewählt", "OK", "Information") | Out-Null
        return
    }
    $script:uninstCurrentAppName = $AppName.Trim()
    $ui.TxtUninstStatus.Text = "Suche gründlich nach Resten von '$($script:uninstCurrentAppName)' (Ordner, Registry, Autostart, Aufgaben, Dienste, Verknüpfungen, Treiber-Info)..."
    $ui.BtnUninstScanOnly.IsEnabled = $false
    $ui.BtnUninstRun.IsEnabled = $false
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)

    try {
        $found = @(Find-ProgramLeftovers -AppName $script:uninstCurrentAppName -Publisher $Publisher -InstallLocation $InstallLocation -AllInstalledApps $script:uninstAllApps)
        $script:uninstLeftovers.Clear()
        foreach ($item in $found) {
            $script:uninstLeftovers.Add($item)
        }
        $nSafe = @($found | Where-Object { $_.Confidence -eq "Sicher" }).Count
        $nCheck = @($found | Where-Object { $_.Confidence -eq "Prüfen" }).Count
        $nInfo = @($found | Where-Object { $_.Confidence -eq "Nur Info" }).Count
        $ui.BtnUninstClean.IsEnabled = ($found.Count -gt 0)
        if ($found.Count -eq 0) {
            $ui.TxtUninstStatus.Text = "Sauber! Keine Reste von '$($script:uninstCurrentAppName)' gefunden."
        } else {
            $ui.TxtUninstStatus.Text = "Gefunden für '$($script:uninstCurrentAppName)': $($found.Count) Eintrag/Einträge  |  Sicher (vorab angehakt): $nSafe  |  Prüfen: $nCheck  |  Nur Info: $nInfo"
        }
    } catch {
        $ui.TxtUninstStatus.Text = "Fehler bei der Reste-Suche: $($_.Exception.Message)"
    } finally {
        $ui.BtnUninstScanOnly.IsEnabled = $true
        $ui.BtnUninstRun.IsEnabled = $true
    }
}

$ui.BtnUninstRefresh.Add_Click({ Load-UninstAppList })
$ui.ChkUninstStore.Add_Click({ Load-UninstAppList })
$ui.TxtUninstSearch.Add_TextChanged({ Update-UninstAppFilter })

# Lazy-load program list automatically when the user opens the Deinstallieren tab the first time
$ui.MainTabs.Add_SelectionChanged({
    param($s, $e)
    try {
        if ($e -and $e.OriginalSource -ne $ui.MainTabs) { return }
        $sel = $ui.MainTabs.SelectedItem
        if ($sel -and [string]$sel.Header -eq "Deinstallieren" -and -not $script:uninstLoaded) {
            [void]$window.Dispatcher.BeginInvoke([Action]{
                try { Load-UninstAppList } catch { }
            }, [System.Windows.Threading.DispatcherPriority]::Background)
        }
    } catch { }
})

$ui.BtnUninstScanOnly.Add_Click({
    $selApp = $ui.GridUninstApps.SelectedItem
    if ($selApp) {
        Invoke-UninstLeftoverScanUI -AppName ([string]$selApp.Name) -Publisher ([string]$selApp.Publisher) -InstallLocation ([string]$selApp.InstallLocation)
    } else {
        $manualName = $ui.TxtUninstSearch.Text.Trim()
        Invoke-UninstLeftoverScanUI -AppName $manualName -Publisher "" -InstallLocation ""
    }
})

$ui.BtnUninstRun.Add_Click({
    $selApp = $ui.GridUninstApps.SelectedItem
    if (-not $selApp) {
        [System.Windows.MessageBox]::Show("Bitte zuerst ein Programm in der Liste oben anklicken.", "Kein Programm ausgewählt", "OK", "Information") | Out-Null
        return
    }
    if (-not (Test-IsAdmin)) {
        [System.Windows.MessageBox]::Show("Zum Deinstallieren und Bereinigen bitte das Programm als Administrator starten.", "Administratorrechte nötig", "OK", "Warning") | Out-Null
        return
    }

    $msg = "Programm jetzt deinstallieren?`n`n  • Name: $($selApp.Name)`n  • Hersteller: $($selApp.Publisher)`n  • Version: $($selApp.Version)`n`nNach dem offiziellen Deinstaller sucht das Tool automatisch nach übrig gebliebenen Resten. Es wird NICHTS ohne deine Freigabe gelöscht!"
    if ($selApp.RiskNote) {
        $msg = "ACHTUNG: $($selApp.RiskNote)`n`n" + $msg
    }
    $ans = [System.Windows.MessageBox]::Show($msg, "Deinstallation starten", "YesNo", $(if ($selApp.RiskNote) { "Warning" } else { "Question" }))
    if ($ans -ne "Yes") { return }

    $ui.BtnUninstRun.IsEnabled = $false
    $ui.BtnUninstScanOnly.IsEnabled = $false
    $createRp = [bool]$ui.ChkUninstRestorePt.IsChecked
    $ui.TxtUninstStatus.Text = "Starte Deinstallation von '$($selApp.Name)'..." + $(if ($createRp) { " (ggf. zuerst Wiederherstellungspunkt)" } else { "" })
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)

    try {
        $res = Start-ProgramUninstaller -Program $selApp -CreateRestorePoint $createRp
        $ui.TxtUninstStatus.Text = "$($res.Message) — Starte Reste-Suche..."
        [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
        $savedName = [string]$selApp.Name
        $savedPub = [string]$selApp.Publisher
        $savedLoc = [string]$selApp.InstallLocation
        Load-UninstAppList
        Invoke-UninstLeftoverScanUI -AppName $savedName -Publisher $savedPub -InstallLocation $savedLoc
    } catch {
        [System.Windows.MessageBox]::Show("Fehler beim Starten des Deinstallers:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
        $ui.TxtUninstStatus.Text = "Fehler: $($_.Exception.Message)"
    } finally {
        $ui.BtnUninstRun.IsEnabled = $true
        $ui.BtnUninstScanOnly.IsEnabled = $true
    }
})

$ui.BtnUninstSelSafe.Add_Click({
    foreach ($it in $script:uninstLeftovers) {
        $it.Selected = ($it.Confidence -eq "Sicher")
    }
    $ui.GridUninstLeftovers.Items.Refresh()
})

$ui.BtnUninstSelNone.Add_Click({
    foreach ($it in $script:uninstLeftovers) {
        $it.Selected = $false
    }
    $ui.GridUninstLeftovers.Items.Refresh()
})

$ui.BtnUninstOpenBackup.Add_Click({
    if (-not (Test-Path -LiteralPath $script:uninstBackupRoot)) {
        New-Item -Path $script:uninstBackupRoot -ItemType Directory -Force | Out-Null
    }
    Start-Process "explorer.exe" -ArgumentList "`"$($script:uninstBackupRoot)`""
})

$ui.BtnUninstClean.Add_Click({
    if (-not (Test-IsAdmin)) {
        [System.Windows.MessageBox]::Show("Zum sicheren Entfernen von Resten bitte als Administrator starten.", "Administratorrechte nötig", "OK", "Warning") | Out-Null
        return
    }
    $toClean = @($script:uninstLeftovers | Where-Object { $_.Selected -and $_.Confidence -ne "Nur Info" })
    if ($toClean.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Es sind aktuell keine entfernbaren Reste angehakt.", "Nichts ausgewählt", "OK", "Information") | Out-Null
        return
    }
    $ask = "Sollen $($toClean.Count) markierte Reste jetzt sicher entfernt werden?`n`n• Ordner & Dateien werden in den Papierkorb verschoben.`n• Registry-Einträge & Autostart-Werte werden vorher als .reg-Backup gesichert.`n• Treiberpakete ('Nur Info') werden niemals automatisch gelöscht."
    if ([System.Windows.MessageBox]::Show($ask, "Reste sicher entfernen", "YesNo", "Question") -ne "Yes") { return }

    try {
        $cleanRes = Invoke-SafeLeftoverCleanup -Items $toClean -AppName $script:uninstCurrentAppName -BackupRoot $script:uninstBackupRoot
        $ui.TxtUninstStatus.Text = "Fertig! Entfernt: $($cleanRes.Removed)  |  Übersprungen: $($cleanRes.Skipped)  |  Fehler: $($cleanRes.Errors)  (Backup: $($cleanRes.BackupDir))"
        [System.Windows.MessageBox]::Show("Bereinigung abgeschlossen!`n`n• Entfernt: $($cleanRes.Removed)`n• Übersprungen: $($cleanRes.Skipped)`n• Fehler: $($cleanRes.Errors)`n`nBackup & Protokoll liegen in:`n$($cleanRes.BackupDir)", "Reste entfernt", "OK", $(if ($cleanRes.Errors -gt 0) { "Warning" } else { "Information" })) | Out-Null
        # Re-scan to confirm everything really is gone!
        Invoke-UninstLeftoverScanUI -AppName $script:uninstCurrentAppName -Publisher "" -InstallLocation ""
    } catch {
        [System.Windows.MessageBox]::Show("Fehler beim Entfernen:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
    }
})

# ==============================================================================
# v1.10.0: HARDWARE-SPEZIFISCHE ANLEITUNGEN (GUI-Logik)
# ==============================================================================
$script:guidesLoaded = $false
$script:guidesCopyAll = ""
$script:guidesHistoryPath = Join-Path $ScriptDir "config\history.json"

function Load-PcGuidesUI {
    $ui.TxtGuidesStatus.Text = "Prüfe Mainboard, BIOS, RAM-Slots/Takt, Verlauf, GPUs, AIDA64, Systemschutz und Energiesparen live..."
    $ui.BtnGuidesRefresh.IsEnabled = $false
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
    try {
        $res = Get-PcSpecificGuides -HistoryPath $script:guidesHistoryPath
        $ui.TxtGuidesProfile.Text = [string]$res.ProfileText
        $ui.ListGuides.ItemsSource = @($res.Guides)
        $script:guidesCopyAll = [string]$res.CopyAllText
        $script:guidesLoaded = $true
        $ui.TxtGuidesStatus.Text = "Live geprüft am $(Get-Date -Format 'dd.MM.yyyy HH:mm:ss') — $($res.Guides.Count) Karte(n) erstellt (keine geratenen Werte!)."
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $ui.TxtGuidesStatus.Text = "Fehler bei der Prüfung (Zeile $ln): $($_.Exception.Message)"
    } finally {
        $ui.BtnGuidesRefresh.IsEnabled = $true
    }
}

$ui.BtnGuidesRefresh.Add_Click({ Load-PcGuidesUI })
$ui.BtnGuidesCopy.Add_Click({
    try {
        if (-not $script:guidesCopyAll) { Load-PcGuidesUI }
        if ($script:guidesCopyAll) {
            [System.Windows.Clipboard]::SetText($script:guidesCopyAll)
            $ui.TxtGuidesStatus.Text = "Alle Anleitungen wurden in die Zwischenablage kopiert!"
        }
    } catch {
        $ui.TxtGuidesStatus.Text = "Konnte nicht kopieren: $($_.Exception.Message)"
    }
})

# ==============================================================================
# v1.11.0: LIVE-SENSORDATEN, AUSWAHLLISTE & TRAY/POPUP-WÄCHTER
# ==============================================================================
$script:livePrefsPath = Join-Path $ScriptDir "config\livedaten_prefs.json"
$script:liveLoaded = $false
$script:liveRunning = $false
$script:liveAllItems = @()       # Full sensor selector models (stable across filter)
$script:liveSelectedIds = @{}    # Set of enabled Sensor IDs
$script:liveLastSnap = $null     # Cached last snapshot for instant checkbox toggling (v1.12.3)
$script:liveInRefresh = $false   # Re-entrancy guard (v1.12.3)
$script:liveStats = @{}          # Id -> @{ Min = double; Max = double }
$script:liveCooldowns = @{}      # Key -> [datetime] last alert
$script:liveLastEvtCheck = Get-Date
$script:liveWatchStart = Get-Date
$script:liveUpdatingChecks = $false
$script:trayIcon = $null
$script:trayExitRequested = $false
$script:trayHintShown = $false
$script:liveDeferredPopups = New-Object System.Collections.Generic.List[object]

# C# 5.0 helper for real Fullscreen & Borderless-Fullscreen detection (v1.11.1)
try {
    if (-not ("Win11Checkup.FullscreenDetector" -as [type])) {
        Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace Win11Checkup
{
    public static class FullscreenDetector
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [DllImport("shell32.dll")]
        private static extern int SHQueryUserNotificationState(out int pquns);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern IntPtr GetShellWindow();

        [DllImport("user32.dll")]
        private static extern IntPtr GetDesktopWindow();

        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        public static void MinimizeWindowToTray(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero) return;
            try
            {
                // WM_SYSCOMMAND (0x0112) + SC_MINIMIZE (0xF020): triggers AIDA64's 'Minimize to System Tray' if enabled, else normal minimize
                if (!PostMessage(hWnd, 0x0112, new IntPtr(0xF020), IntPtr.Zero))
                {
                    ShowWindow(hWnd, 6);
                }
            }
            catch { }
        }

        public static bool IsFullscreenActive(uint ownPid)
        {
            try
            {
                int quns = 0;
                if (SHQueryUserNotificationState(out quns) == 0)
                {
                    // 2 = QUNS_BUSY, 3 = QUNS_RUNNING_D3D_FULL_SCREEN, 4 = QUNS_PRESENTATION_MODE
                    if (quns == 2 || quns == 3 || quns == 4)
                        return true;
                }
            }
            catch { }

            try
            {
                IntPtr fg = GetForegroundWindow();
                if (fg == IntPtr.Zero || fg == GetShellWindow() || fg == GetDesktopWindow())
                    return false;

                uint pid = 0;
                GetWindowThreadProcessId(fg, out pid);
                if (pid == 0 || pid == ownPid)
                    return false;

                StringBuilder cls = new StringBuilder(128);
                if (GetClassName(fg, cls, cls.Capacity) > 0)
                {
                    string c = cls.ToString();
                    if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd")
                        return false;
                }

                RECT r;
                if (!GetWindowRect(fg, out r))
                    return false;

                System.Windows.Forms.Screen scr = System.Windows.Forms.Screen.FromHandle(fg);
                System.Drawing.Rectangle b = scr.Bounds;
                // Borderless fullscreen or maximized-over-taskbar covers full monitor bounds (2 px tolerance)
                bool covers = (r.Left <= b.Left + 2) && (r.Top <= b.Top + 2) &&
                              (r.Right >= b.Right - 2) && (r.Bottom >= b.Bottom - 2);
                return covers;
            }
            catch { return false; }
        }
    }
}
"@ -ReferencedAssemblies @("System.Windows.Forms", "System.Drawing")
    }
} catch { }

function Test-IsFullscreenAppActive {
    try {
        if (-not ("Win11Checkup.FullscreenDetector" -as [type])) { return $false }
        return [Win11Checkup.FullscreenDetector]::IsFullscreenActive([uint32]$PID)
    } catch {
        return $false
    }
}

function Get-LiveThresholds {
    $cpu = 90; $gpu = 88; $hot = 102
    [void][int]::TryParse(($ui.TxtLiveCpuCrit.Text -replace '\D',''), [ref]$cpu)
    [void][int]::TryParse(($ui.TxtLiveGpuCrit.Text -replace '\D',''), [ref]$gpu)
    [void][int]::TryParse(($ui.TxtLiveHotCrit.Text -replace '\D',''), [ref]$hot)
    if ($cpu -lt 50 -or $cpu -gt 120) { $cpu = 90 }
    if ($gpu -lt 50 -or $gpu -gt 120) { $gpu = 88 }
    if ($hot -lt 60 -or $hot -gt 130) { $hot = 102 }
    return @{ Cpu = $cpu; Gpu = $gpu; Hot = $hot }
}

function Load-LivePrefs {
    if (-not (Test-Path -LiteralPath $script:livePrefsPath)) { return }
    try {
        $p = Get-Content -LiteralPath $script:livePrefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($p.PSObject.Properties["SelectedIds"] -and $p.SelectedIds) {
            $script:liveSelectedIds = @{}
            foreach ($id in @($p.SelectedIds)) {
                if ($id) { $script:liveSelectedIds[[string]$id] = $true }
            }
        }
        if ($p.PSObject.Properties["IntervalSec"] -and $p.IntervalSec) {
            $sec = [string]$p.IntervalSec
            for ($i = 0; $i -lt $ui.CmbLiveInterval.Items.Count; $i++) {
                if ([string]$ui.CmbLiveInterval.Items[$i].Tag -eq $sec) {
                    $ui.CmbLiveInterval.SelectedIndex = $i; break
                }
            }
        }
        if ($p.PSObject.Properties["Popups"]) { $ui.ChkLivePopups.IsChecked = [bool]$p.Popups }
        if ($p.PSObject.Properties["NoFullscreen"]) { $ui.ChkLiveNoFullscreen.IsChecked = [bool]$p.NoFullscreen }
        if ($p.PSObject.Properties["CloseAction"] -and $p.CloseAction) { Set-CloseActionSetting -Action ([string]$p.CloseAction) }
        elseif ($p.PSObject.Properties["Tray"] -and [bool]$p.Tray) { Set-CloseActionSetting -Action "Tray" }
        if ($p.PSObject.Properties["AutoStartAida"]) { $ui.ChkLiveAutoAida.IsChecked = [bool]$p.AutoStartAida }
        if ($p.PSObject.Properties["CpuCrit"] -and $p.CpuCrit) { $ui.TxtLiveCpuCrit.Text = [string]$p.CpuCrit }
        if ($p.PSObject.Properties["GpuCrit"] -and $p.GpuCrit) { $ui.TxtLiveGpuCrit.Text = [string]$p.GpuCrit }
        if ($p.PSObject.Properties["HotCrit"] -and $p.HotCrit) { $ui.TxtLiveHotCrit.Text = [string]$p.HotCrit }
    } catch { }
}

function Save-LivePrefs {
    try {
        $dir = Split-Path -Parent $script:livePrefsPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
        $th = Get-LiveThresholds
        $selItem = $ui.CmbLiveInterval.SelectedItem
        $sec = if ($selItem -and $selItem.Tag) { [int]$selItem.Tag } else { 2 }
        $obj = [PSCustomObject]@{
            SelectedIds   = @($script:liveSelectedIds.Keys | Sort-Object)
            IntervalSec   = $sec
            Popups        = ($ui.ChkLivePopups.IsChecked -eq $true)
            NoFullscreen  = ($ui.ChkLiveNoFullscreen.IsChecked -eq $true)
            CloseAction   = (Get-CloseActionSetting)
            AutoStartAida = ($ui.ChkLiveAutoAida.IsChecked -eq $true)
            CpuCrit       = $th.Cpu
            GpuCrit       = $th.Gpu
            HotCrit       = $th.Hot
        }
        $obj | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:livePrefsPath -Encoding UTF8
    } catch { }
}

function Restore-MainWindowFromTray {
    try {
        $window.ShowInTaskbar = $true
        $window.Show()
        $window.WindowState = "Normal"
        [void]$window.Activate()
    } catch { }
}

function Ensure-TrayIcon {
    if ($script:trayIcon) { return }
    try {
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $icoPath = Join-Path $ScriptDir "exe_builder\app.ico"
        if (Test-Path -LiteralPath $icoPath) {
            $ni.Icon = New-Object System.Drawing.Icon($icoPath)
        } else {
            $ni.Icon = [System.Drawing.SystemIcons]::Shield
        }
        $ni.Text = "Win11 Checkup & Repair — Live-Wächter"
        $ni.Visible = $true

        $cms = New-Object System.Windows.Forms.ContextMenuStrip
        $miOpen = $cms.Items.Add("Fenster öffnen")
        $miOpen.add_Click({ Restore-MainWindowFromTray })
        $miExit = $cms.Items.Add("Beenden")
        $miExit.add_Click({
            try {
                $script:trayExitRequested = $true
                $window.Close()
            } catch { }
        })
        $ni.ContextMenuStrip = $cms
        $ni.add_DoubleClick({ Restore-MainWindowFromTray })
        $script:trayIcon = $ni
    } catch { }
}

function Show-TrayPopup {
    param([string]$Title, [string]$Message, [string]$Icon = "Warning", [switch]$AllowDuringFullscreen, [switch]$DeferIfFullscreen)
    try {
        if (-not $AllowDuringFullscreen -and $ui.ChkLiveNoFullscreen -and $ui.ChkLiveNoFullscreen.IsChecked -eq $true) {
            if (Test-IsFullscreenAppActive) {
                if ($DeferIfFullscreen -and $script:liveDeferredPopups.Count -lt 3) {
                    $script:liveDeferredPopups.Add([PSCustomObject]@{ Title = $Title; Message = $Message; Icon = $Icon })
                }
                return $false
            }
        }
        Ensure-TrayIcon
        if (-not $script:trayIcon) { return $false }
        $ti = switch ($Icon) {
            "Error" { [System.Windows.Forms.ToolTipIcon]::Error }
            "Info"  { [System.Windows.Forms.ToolTipIcon]::Info }
            default { [System.Windows.Forms.ToolTipIcon]::Warning }
        }
        $script:trayIcon.ShowBalloonTip(7000, $Title, $Message, $ti)
        return $true
    } catch { return $false }
}

function Apply-LiveFilter {
    $q = ($ui.TxtLiveFilter.Text + "").Trim().ToLowerInvariant()
    if (-not $q) {
        $ui.ListLiveSelect.ItemsSource = @($script:liveAllItems)
    } else {
        $ui.ListLiveSelect.ItemsSource = @($script:liveAllItems | Where-Object {
            $_.Name.ToLowerInvariant().Contains($q) -or
            $_.Category.ToLowerInvariant().Contains($q) -or
            $_.Source.ToLowerInvariant().Contains($q)
        })
    }
    $onCnt = @($script:liveAllItems | Where-Object { $_.IsChecked }).Count
    $ui.TxtLiveCount.Text = "$onCnt / $($script:liveAllItems.Count) aktiv"
}

function Update-LiveCardsFromSnapshot {
    param($Snap)
    $cards = New-Object System.Collections.Generic.List[object]
    $now = Get-Date
    $popupsOn = ($ui.ChkLivePopups.IsChecked -eq $true)
    $th = Get-LiveThresholds

    foreach ($s in @($Snap.Sensors)) {
        if ($s.HasNum) {
            if (-not $script:liveStats.ContainsKey($s.Id)) {
                $script:liveStats[$s.Id] = @{ Min = $s.NumValue; Max = $s.NumValue }
            } else {
                $st = $script:liveStats[$s.Id]
                if ($s.NumValue -lt $st.Min) { $st.Min = $s.NumValue }
                if ($s.NumValue -gt $st.Max) { $st.Max = $s.NumValue }
            }
        }

        # Watchdog popup check (5-min cooldown per sensor; respects Fullscreen/Borderless suppression)
        if ($popupsOn -and $s.AlertLevel -eq "CRIT") {
            $lastA = if ($script:liveCooldowns.ContainsKey($s.Id)) { $script:liveCooldowns[$s.Id] } else { [datetime]::MinValue }
            if (($now - $lastA).TotalMinutes -ge 5) {
                $shown = Show-TrayPopup -Title "Kritischer Live-Wert ($($s.Source))" -Message "$($s.Name): $($s.DisplayValue) $($s.Unit)!" -Icon "Error"
                if ($shown) { $script:liveCooldowns[$s.Id] = $now }
            }
        }

        if (-not $script:liveSelectedIds.ContainsKey($s.Id)) { continue }

        $vHex = switch ($s.AlertLevel) { "CRIT" { "#F87171" } "WARN" { "#FBBF24" } default { "#4ADE80" } }
        $bHex = switch ($s.AlertLevel) { "CRIT" { "#EF4444" } "WARN" { "#F59E0B" } default { "#243244" } }
        $mmTxt = if ($s.HasNum -and $script:liveStats.ContainsKey($s.Id)) {
            $st = $script:liveStats[$s.Id]
            $fmt = if ($s.Unit -eq "V" -or $s.Unit -eq "A") { "0.00" } elseif ($s.Unit -eq "W" -or $s.Unit -eq "GB" -or $s.Unit -eq "Std.") { "0.0" } else { "0" }
            "Min: $($st.Min.ToString($fmt)) $($s.Unit)   |   Max: $($st.Max.ToString($fmt)) $($s.Unit)"
        } else { "Live-Wert" }

        $cards.Add([PSCustomObject]@{
            Name         = $s.Name
            Category     = $s.Category
            Source       = $s.Source
            DisplayValue = $s.DisplayValue
            Unit         = $s.Unit
            ValueHex     = $vHex
            BorderHex    = $bHex
            MinMaxText   = $mmTxt
        })
    }
    $ui.ListLiveCards.ItemsSource = @($cards.ToArray())

    # Flush deferred Event-Log popups once the user leaves fullscreen
    if ($popupsOn -and $script:liveDeferredPopups.Count -gt 0) {
        $isFs = ($ui.ChkLiveNoFullscreen.IsChecked -eq $true -and (Test-IsFullscreenAppActive))
        if (-not $isFs) {
            $def = $script:liveDeferredPopups[0]
            $script:liveDeferredPopups.RemoveAt(0)
            [void](Show-TrayPopup -Title "$($def.Title) (nach Vollbild)" -Message $def.Message -Icon $def.Icon -AllowDuringFullscreen)
        }
    }

    # Background Event Log check every 30 s while popups enabled
    if ($popupsOn -and ($now - $script:liveLastEvtCheck).TotalSeconds -ge 30) {
        $since = $script:liveLastEvtCheck
        $script:liveLastEvtCheck = $now
        try {
            $evts = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = @('Microsoft-Windows-WHEA-Logger', 'disk', 'Microsoft-Windows-Kernel-Power'); Level = 1,2; StartTime = $since } -MaxEvents 3 -ErrorAction SilentlyContinue)
            foreach ($ev in $evts) {
                $ek = "EVT_$($ev.ProviderName)_$($ev.Id)"
                $lastE = if ($script:liveCooldowns.ContainsKey($ek)) { $script:liveCooldowns[$ek] } else { [datetime]::MinValue }
                if (($now - $lastE).TotalMinutes -ge 5) {
                    $script:liveCooldowns[$ek] = $now
                    $msgShort = ([string]$ev.Message -replace '\s+', ' ')
                    if ($msgShort.Length -gt 130) { $msgShort = $msgShort.Substring(0, 127) + "..." }
                    [void](Show-TrayPopup -Title "Windows-Warnung: $($ev.ProviderName) (ID $($ev.Id))" -Message $msgShort -Icon "Error" -DeferIfFullscreen)
                }
            }
        } catch { }
    }
}

function Refresh-LiveDataUI {
    param([switch]$RebuildList)
    if ($script:liveInRefresh) { return }
    $script:liveInRefresh = $true
    try {
        $th = Get-LiveThresholds
        $snap = Get-LiveSensorSnapshot -CpuTempAlert $th.Cpu -GpuTempAlert $th.Gpu -HotspotAlert $th.Hot
        $script:liveLastSnap = $snap
        $srcTxt = if ($snap.Sources.Count -gt 0) { "Quellen: " + ($snap.Sources -join " • ") } else { "Keine Sensoren gefunden" }
        $aidaHint = if ($snap.AidaInstalled -and -not $snap.AidaActive) {
            "  |  Hinweis: AIDA64 ist installiert, Export ist aus (Einstellungen → Hardware-Überwachung → Externe Programme → Registry)"
        } else { "" }
        $ui.TxtLiveSources.Text = "$srcTxt  |  $($snap.Sensors.Count) Werte  |  Stand: $(Get-Date -Format 'HH:mm:ss')$aidaHint"

        if ($RebuildList -or $script:liveAllItems.Count -eq 0) {
            $script:liveUpdatingChecks = $true
            $hadPrefs = ($script:liveSelectedIds.Count -gt 0)
            $items = New-Object System.Collections.Generic.List[object]
            foreach ($s in @($snap.Sensors)) {
                $isOn = if ($hadPrefs) {
                    $script:liveSelectedIds.ContainsKey($s.Id)
                } else {
                    # Sensible default selection on first ever run: Temps + Loads + Power + key Windows metrics
                    ($s.Category -in @("Temperatur", "Auslastung", "Leistung") -or $s.Id -in @("WIN_CPU_LOAD", "WIN_RAM_PCT", "WIN_RAM_USED"))
                }
                if ($isOn) { $script:liveSelectedIds[$s.Id] = $true }
                $items.Add([PSCustomObject]@{
                    Id        = $s.Id
                    Name      = $s.Name
                    Category  = $s.Category
                    Source    = $s.Source
                    MetaLine  = "$($s.Category) • $($s.Source)$(if($s.Unit){" • $($s.Unit)"})"
                    IsChecked = $isOn
                })
            }
            $script:liveAllItems = @($items.ToArray())
            $script:liveUpdatingChecks = $false
            Apply-LiveFilter
            $script:liveLoaded = $true
            if (-not $hadPrefs -and $script:liveSelectedIds.Count -gt 0) { Save-LivePrefs }
        }

        Update-LiveCardsFromSnapshot -Snap $snap
    } catch {
        $ln = if ($_.InvocationInfo) { $_.InvocationInfo.ScriptLineNumber } else { "?" }
        $ui.TxtLiveSources.Text = "Live-Sensor-Fehler (Zeile $ln): $($_.Exception.Message)"
    } finally {
        $script:liveInRefresh = $false
    }
}

$script:liveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:liveTimer.Interval = [TimeSpan]::FromSeconds(2)
$script:liveTimer.Add_Tick({
    if ($script:liveRunning) {
        Refresh-LiveDataUI
    }
})

function Set-LiveRunning {
    param([bool]$Run)
    $script:liveRunning = $Run
    if ($Run) {
        $selItem = $ui.CmbLiveInterval.SelectedItem
        $sec = if ($selItem -and $selItem.Tag) { [int]$selItem.Tag } else { 2 }
        $script:liveTimer.Interval = [TimeSpan]::FromSeconds($sec)
        $script:liveWatchStart = Get-Date
        $script:liveLastEvtCheck = $script:liveWatchStart
        Refresh-LiveDataUI -RebuildList:(-not $script:liveLoaded)
        $script:liveTimer.Start()
        $ui.BtnLiveToggle.Content = "Pause"
    } else {
        $script:liveTimer.Stop()
        $ui.BtnLiveToggle.Content = "Starten"
    }
}

# v1.12.3 FIX: Use ButtonBase.ClickEvent (NEVER CheckedEvent/UncheckedEvent, which fires for EVERY bound item during WPF layout!)
$onLiveCheckClicked = [System.Windows.RoutedEventHandler]{
    param($s, $e)
    try {
        if ($script:liveUpdatingChecks) { return }
        $cb = $e.OriginalSource -as [System.Windows.Controls.CheckBox]
        if (-not $cb -or -not $cb.Tag) { return }
        $sid = [string]$cb.Tag
        $checked = ($cb.IsChecked -eq $true)
        if ($checked) {
            $script:liveSelectedIds[$sid] = $true
        } else {
            if ($script:liveSelectedIds.ContainsKey($sid)) { $script:liveSelectedIds.Remove($sid) }
        }
        foreach ($it in $script:liveAllItems) {
            if ($it.Id -eq $sid) { $it.IsChecked = $checked; break }
        }
        $onCnt = @($script:liveAllItems | Where-Object { $_.IsChecked }).Count
        $ui.TxtLiveCount.Text = "$onCnt / $($script:liveAllItems.Count) aktiv"
        Save-LivePrefs
        # Instant card redraw from cached snapshot (zero WMI/layout re-entrancy!)
        if ($script:liveLastSnap) {
            Update-LiveCardsFromSnapshot -Snap $script:liveLastSnap
        }
    } catch { }
}
$ui.ListLiveSelect.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $onLiveCheckClicked)

$ui.TxtLiveFilter.Add_TextChanged({ Apply-LiveFilter })
$ui.BtnLiveRefresh.Add_Click({ Refresh-LiveDataUI -RebuildList })
$ui.BtnLiveToggle.Add_Click({ Set-LiveRunning -Run (-not $script:liveRunning) })
$ui.CmbLiveInterval.Add_SelectionChanged({
    try {
        if ($script:liveLoaded) {
            $selItem = $ui.CmbLiveInterval.SelectedItem
            $sec = if ($selItem -and $selItem.Tag) { [int]$selItem.Tag } else { 2 }
            $script:liveTimer.Interval = [TimeSpan]::FromSeconds($sec)
            Save-LivePrefs
        }
    } catch { }
})
$ui.BtnLiveAll.Add_Click({
    $script:liveUpdatingChecks = $true
    foreach ($it in $script:liveAllItems) {
        $it.IsChecked = $true
        $script:liveSelectedIds[$it.Id] = $true
    }
    $script:liveUpdatingChecks = $false
    Apply-LiveFilter; Save-LivePrefs
    if ($script:liveLastSnap) { Update-LiveCardsFromSnapshot -Snap $script:liveLastSnap }
})
$ui.BtnLiveNone.Add_Click({
    $script:liveUpdatingChecks = $true
    foreach ($it in $script:liveAllItems) { $it.IsChecked = $false }
    $script:liveSelectedIds = @{}
    $script:liveUpdatingChecks = $false
    Apply-LiveFilter; Save-LivePrefs
    if ($script:liveLastSnap) { Update-LiveCardsFromSnapshot -Snap $script:liveLastSnap }
})
function Get-TrayAutostartEnabled {
    try {
        $t = Get-ScheduledTask -TaskName $TrayAutostartTaskName -ErrorAction SilentlyContinue
        return ($null -ne $t)
    } catch { return $false }
}

function Set-TrayAutostartEnabled {
    param([bool]$Enable)
    if (-not $Enable) {
        try { Unregister-ScheduledTask -TaskName $TrayAutostartTaskName -Confirm:$false -ErrorAction SilentlyContinue } catch { }
        return $true
    }
    if (-not (Test-IsAdmin)) {
        [System.Windows.MessageBox]::Show(
            "Um den Autostart mit Admin-Rechten anzulegen, bitte das Programm als Administrator starten.",
            "Administratorrechte nötig", "OK", "Warning"
        ) | Out-Null
        return $false
    }
    try {
        $exePath = Join-Path $ScriptDir "Win11CheckupRepair.exe"
        if (Test-Path -LiteralPath $exePath) {
            $action = New-ScheduledTaskAction -Execute $exePath -Argument "-StartMinimized" -WorkingDirectory $ScriptDir
        } else {
            $psScript = Join-Path $ScriptDir "Win11CheckupRepair.ps1"
            $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$psScript`" -StartMinimized" -WorkingDirectory $ScriptDir
        }
        $userId = "$env:USERDOMAIN\$env:USERNAME"
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $userId
        $trigger.Delay = "PT10S"
        $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $TrayAutostartTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description "Startet die Win11 Checkup & Repair Suite beim Windows-Login minimiert im Infobereich (Tray)." -Force | Out-Null
        return $true
    } catch {
        [System.Windows.MessageBox]::Show("Autostart konnte nicht eingerichtet werden:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
        return $false
    }
}

$ui.ChkLivePopups.Add_Click({ Save-LivePrefs; if ($ui.ChkLivePopups.IsChecked -eq $true -and -not $script:liveRunning) { Set-LiveRunning -Run $true } })
$ui.ChkLiveNoFullscreen.Add_Click({ Save-LivePrefs })
$ui.ChkLiveAutoAida.Add_Click({ Save-LivePrefs })
$ui.CmbLiveCloseAction.Add_SelectionChanged({
    try {
        if ($script:liveLoaded -or $window.IsLoaded) {
            Save-LivePrefs
            if ((Get-CloseActionSetting) -eq "Tray") { Ensure-TrayIcon }
        }
    } catch { }
})
$ui.ChkLiveAutostart.Add_Click({
    $want = ($ui.ChkLiveAutostart.IsChecked -eq $true)
    $ok = Set-TrayAutostartEnabled -Enable $want
    if (-not $ok) {
        $ui.ChkLiveAutostart.IsChecked = (Get-TrayAutostartEnabled)
    } else {
        $msg = if ($want) {
            "Autostart aktiv! Beim nächsten Windows-Login startet die Suite lautlos minimiert im Infobereich (Task: $TrayAutostartTaskName)."
        } else {
            "Autostart wurde deaktiviert und die Aufgabe '$TrayAutostartTaskName' entfernt."
        }
        $ui.TxtLiveSources.Text = $msg
    }
})
$ui.BtnLiveTestPopup.Add_Click({
    Save-LivePrefs
    [void](Show-TrayPopup -Title "Test-Benachrichtigung" -Message "Live-Wächter funktioniert! Im Vollbild-/Rahmenlos-Modus werden Popups automatisch unterdrückt." -Icon "Info" -AllowDuringFullscreen)
})

# ==============================================================================
# v1.12.1: AIDA64 EXTREME BEIM PROGRAMMSTART MINIMIERT MITSTARTEN (falls installiert)
# ==============================================================================
$script:aidaMinTimer = $null
$script:aidaMinTries = 0

function Find-Aida64ExePath {
    $candidates = @(
        "${env:ProgramFiles}\FinalWire\AIDA64 Extreme\aida64.exe",
        "${env:ProgramFiles(x86)}\FinalWire\AIDA64 Extreme\aida64.exe",
        "${env:ProgramFiles}\FinalWire\AIDA64 Engineer\aida64.exe",
        "${env:ProgramFiles(x86)}\FinalWire\AIDA64 Engineer\aida64.exe"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    try {
        foreach ($rk in @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )) {
            $hit = Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue |
                Where-Object { $_.PSObject.Properties["DisplayName"] -and $_.DisplayName -match "AIDA64" } |
                Select-Object -First 1
            if ($hit) {
                if ($hit.PSObject.Properties["InstallLocation"] -and $hit.InstallLocation) {
                    $p = Join-Path ([string]$hit.InstallLocation).Trim('"') "aida64.exe"
                    if (Test-Path -LiteralPath $p) { return $p }
                }
                if ($hit.PSObject.Properties["DisplayIcon"] -and $hit.DisplayIcon) {
                    $ic = ([string]$hit.DisplayIcon -split ',')[0].Trim('"')
                    if ($ic -match 'aida64\.exe$' -and (Test-Path -LiteralPath $ic)) { return $ic }
                }
            }
        }
    } catch { }
    return $null
}

function Start-Aida64MinimizedIfNeeded {
    try {
        if ($ui.ChkLiveAutoAida.IsChecked -ne $true) { return }
        if (Get-Process -Name "aida64" -ErrorAction SilentlyContinue) { return }
        $exe = Find-Aida64ExePath
        if (-not $exe) { return }

        # AIDA64 Extreme ignores CLI flags, so start minimized + post WM_SYSCOMMAND/SC_MINIMIZE once its main window appears
        $proc = Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) -WindowStyle Minimized -PassThru -ErrorAction Stop
        if (-not $proc) { return }

        $script:aidaMinTries = 0
        $script:aidaMinTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:aidaMinTimer.Interval = [TimeSpan]::FromMilliseconds(500)
        $script:aidaMinTimer.Add_Tick({
            $script:aidaMinTries++
            try {
                $ap = Get-Process -Name "aida64" -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($ap -and $ap.MainWindowHandle -ne [IntPtr]::Zero) {
                    if ("Win11Checkup.FullscreenDetector" -as [type]) {
                        [Win11Checkup.FullscreenDetector]::MinimizeWindowToTray($ap.MainWindowHandle)
                    }
                    # Wait 1 extra tick after sending minimize, then stop timer
                    if ($script:aidaMinTries -ge 2) {
                        $script:aidaMinTimer.Stop()
                        if ($script:liveLoaded) { Refresh-LiveDataUI -RebuildList }
                        return
                    }
                }
            } catch { }
            if ($script:aidaMinTries -ge 30) {
                $script:aidaMinTimer.Stop()
            }
        })
        $script:aidaMinTimer.Start()
    } catch { }
}

Load-LivePrefs
$ui.ChkLiveAutostart.IsChecked = (Get-TrayAutostartEnabled)
Start-Aida64MinimizedIfNeeded
if ($StartMinimized) {
    $window.ShowInTaskbar = $false
    $window.WindowState = "Minimized"
    Ensure-TrayIcon
    Set-LiveRunning -Run $true
    $window.Add_ContentRendered({
        try {
            if ($StartMinimized -and $script:trayIcon) {
                $window.Hide()
            }
        } catch { }
    })
} elseif ((Get-CloseActionSetting) -eq "Tray" -and $ui.ChkLivePopups.IsChecked -eq $true) {
    Ensure-TrayIcon
    Set-LiveRunning -Run $true
}

$ui.MainTabs.Add_SelectionChanged({
    param($s, $e)
    try {
        if ($e -and $e.OriginalSource -ne $ui.MainTabs) { return }
        $sel = $ui.MainTabs.SelectedItem
        if ($sel -and [string]$sel.Header -eq "Anleitungen" -and -not $script:guidesLoaded) {
            [void]$window.Dispatcher.BeginInvoke([Action]{
                try { Load-PcGuidesUI } catch { }
            }, [System.Windows.Threading.DispatcherPriority]::Background)
        } elseif ($sel -and [string]$sel.Header -eq "Livedaten" -and -not $script:liveLoaded) {
            # Defer first live sensor load until after WPF finishes switching the tab (prevents re-entrancy crash!)
            [void]$window.Dispatcher.BeginInvoke([Action]{
                try { Set-LiveRunning -Run $true } catch { }
            }, [System.Windows.Threading.DispatcherPriority]::Background)
        }
    } catch { }
})

# ==============================================================================
# v1.14.0: GITHUB AUTO-UPDATE (GUI-Logik & config\update.json)
# ==============================================================================
$script:SuiteVersion = "1.14.4"
$script:updatePrefsPath = Join-Path $ScriptDir "config\update.json"
$script:lastGhCheck = $null

function Load-UpdatePrefs {
    if (-not (Test-Path -LiteralPath $script:updatePrefsPath)) { return }
    try {
        $p = Get-Content -LiteralPath $script:updatePrefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($p.PSObject.Properties["Repo"] -and $p.Repo) { $ui.TxtGhRepo.Text = [string]$p.Repo }
        if ($p.PSObject.Properties["AutoCheck"]) { $ui.ChkGhAutoCheck.IsChecked = [bool]$p.AutoCheck }
        if ($p.PSObject.Properties["AutoInstall"]) { $ui.ChkGhAutoInstall.IsChecked = [bool]$p.AutoInstall }
    } catch { }
}

function Save-UpdatePrefs {
    try {
        $dir = Split-Path -Parent $script:updatePrefsPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
        [PSCustomObject]@{
            Repo        = ($ui.TxtGhRepo.Text + "").Trim()
            AutoCheck   = ($ui.ChkGhAutoCheck.IsChecked -eq $true)
            AutoInstall = ($ui.ChkGhAutoInstall.IsChecked -eq $true)
        } | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $script:updatePrefsPath -Encoding UTF8
    } catch { }
}

function Invoke-GitHubCheckUI {
    param([switch]$PromptIfAvailable, [switch]$AllowAutoInstall, [switch]$NotifyInTrayOnly)
    $repo = ($ui.TxtGhRepo.Text + "").Trim()
    if (-not $repo) { $repo = "H3ADHUNT3R87/Win10-11-CheckupRepairUpdater" }
    $ui.TxtGhStatus.Text = "Prüfe GitHub ($repo)..."
    $ui.BtnGhCheck.IsEnabled = $false
    try {
        $res = Test-GitHubUpdate -Repo $repo -CurrentVersion $script:SuiteVersion -TimeoutSeconds 6
        $script:lastGhCheck = $res
        $ui.TxtGhStatus.Text = [string]$res.Message
        $ui.BtnGhInstall.IsEnabled = [bool]$res.UpdateAvailable

        if ($res.UpdateAvailable) {
            if ($AllowAutoInstall -and $ui.ChkGhAutoInstall.IsChecked -eq $true) {
                $inst = Invoke-GitHubSelfUpdate -DownloadUrl $res.DownloadUrl -AssetName $res.AssetName -InstallDir $ScriptDir -AutoMode
                $ui.TxtGhStatus.Text = [string]$inst.Message
                return $inst.Ok
            }
            if ($NotifyInTrayOnly) {
                try {
                    if ($script:trayIcon) {
                        $script:trayIcon.ShowBalloonTip(
                            8000,
                            "Update verfügbar (v$($res.LatestVersion))",
                            "Eine neue Version liegt auf GitHub bereit (aktuell: v$($script:SuiteVersion)). Klicke auf das Tray-Symbol, um sie zu installieren.",
                            [System.Windows.Forms.ToolTipIcon]::Info
                        )
                    }
                } catch { }
                return $false
            }
            if ($PromptIfAvailable) {
                $ans = [System.Windows.MessageBox]::Show(
                    "Eine neue Version ist auf GitHub verfügbar!`n`n" +
                    "• Installiert: v$($script:SuiteVersion)`n" +
                    "• Neu auf GitHub: v$($res.LatestVersion)`n" +
                    "• Datei: $($res.AssetName)`n`n" +
                    "Jetzt herunterladen und installieren?`n(Das Programm wird dafür automatisch geschlossen und danach neu gestartet.)",
                    "Update verfügbar", "YesNo", "Question"
                )
                if ($ans -eq "Yes") {
                    $inst = Invoke-GitHubSelfUpdate -DownloadUrl $res.DownloadUrl -AssetName $res.AssetName -InstallDir $ScriptDir -AutoMode
                    $ui.TxtGhStatus.Text = [string]$inst.Message
                    if (-not $inst.Ok) {
                        [System.Windows.MessageBox]::Show($inst.Message, "Update-Hinweis", "OK", "Warning") | Out-Null
                    }
                    return $inst.Ok
                }
            }
        }
        return $false
    } catch {
        $ui.TxtGhStatus.Text = "Update-Prüfung fehlgeschlagen: $($_.Exception.Message)"
        return $false
    } finally {
        $ui.BtnGhCheck.IsEnabled = $true
    }
}

$ui.BtnGhCheck.Add_Click({
    Save-UpdatePrefs
    [void](Invoke-GitHubCheckUI -PromptIfAvailable)
})
$ui.BtnGhInstall.Add_Click({
    Save-UpdatePrefs
    if (-not $script:lastGhCheck -or -not $script:lastGhCheck.UpdateAvailable) {
        [void](Invoke-GitHubCheckUI -PromptIfAvailable)
        return
    }
    $inst = Invoke-GitHubSelfUpdate -DownloadUrl $script:lastGhCheck.DownloadUrl -AssetName $script:lastGhCheck.AssetName -InstallDir $ScriptDir -AutoMode
    $ui.TxtGhStatus.Text = [string]$inst.Message
    if (-not $inst.Ok) {
        [System.Windows.MessageBox]::Show($inst.Message, "Update-Hinweis", "OK", "Warning") | Out-Null
    }
})
$ui.ChkGhAutoCheck.Add_Click({ Save-UpdatePrefs })
$ui.ChkGhAutoInstall.Add_Click({ Save-UpdatePrefs })
$ui.TxtGhRepo.Add_LostFocus({ Save-UpdatePrefs })

Load-UpdatePrefs
if ($ui.ChkGhAutoCheck.IsChecked -eq $true) {
    if ($StartMinimized) {
        # Beim PC-Start (Tray) 20 s warten, bis WLAN/LAN bereit ist, dann lautlos prüfen (v1.14.3)
        $script:ghBootTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:ghBootTimer.Interval = [TimeSpan]::FromSeconds(20)
        $script:ghBootTimer.Add_Tick({
            try { $script:ghBootTimer.Stop() } catch { }
            try { [void](Invoke-GitHubCheckUI -AllowAutoInstall -NotifyInTrayOnly) } catch { }
        })
        $script:ghBootTimer.Start()
    } else {
        [void]$window.Dispatcher.BeginInvoke([Action]{
            try { [void](Invoke-GitHubCheckUI -PromptIfAvailable -AllowAutoInstall) } catch { }
        }, [System.Windows.Threading.DispatcherPriority]::Background)
    }
}

# Initialize Automatik status on startup
Update-ScheduleStatusUI -LoadSavedIntoControls

# Global WPF safety net + crash log so unexpected errors never silently close the app
$window.Dispatcher.Add_UnhandledException({
    param($sender, $e)
    try {
        $ex = $e.Exception
        $ln = if ($ex -and $ex.PSObject.Properties["ErrorRecord"] -and $ex.ErrorRecord -and $ex.ErrorRecord.InvocationInfo) {
            $ex.ErrorRecord.InvocationInfo.ScriptLineNumber
        } else { "?" }
        $msg = if ($ex) { $ex.Message } else { "Unbekannter UI-Fehler" }
        try {
            $repDir = Join-Path $ScriptDir "Reports"
            if (-not (Test-Path -LiteralPath $repDir)) { New-Item -Path $repDir -ItemType Directory -Force | Out-Null }
            $crashTxt = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Zeile $ln | $msg`r`n$($ex | Out-String)"
            Set-Content -LiteralPath (Join-Path $repDir "last_crash.txt") -Value $crashTxt -Encoding UTF8
        } catch { }
        [System.Windows.MessageBox]::Show("Ein unerwarteter Fehler ist aufgetreten (Zeile $ln):`n$msg`n`nDetails gespeichert in: Reports\last_crash.txt", "Hinweis", "OK", "Warning") | Out-Null
        $e.Handled = $true
    } catch { }
})

[void]$window.ShowDialog()
