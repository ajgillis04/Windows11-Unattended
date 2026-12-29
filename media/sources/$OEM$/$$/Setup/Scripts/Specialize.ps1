# =====================================================================
# Specialize.ps1
# Runs during specialize phase (system-level configuration)
# =====================================================================
$ErrorActionPreference = "Continue"
$LogFileName = "$env:TEMP\Specialize.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

Log-Event "Starting Specialize.ps1..."

# =====================================================================
# ALLOW UPGRADES ON UNSUPPORTED HARDWARE
# =====================================================================
Log-Event "Enabling unsupported hardware upgrade flag..."
reg.exe add "HKLM\SYSTEM\Setup\MoSetup" /v AllowUpgradesWithUnsupportedTPMOrCPU /t REG_DWORD /d 1 /f

# =====================================================================
# REMOVE ONEDRIVE SETUP + OUTLOOK OOBE ENTRY
# =====================================================================
Log-Event "Removing OneDrive setup executables..."
Remove-Item "C:\Windows\System32\OneDriveSetup.exe" -ErrorAction SilentlyContinue
Remove-Item "C:\Windows\SysWOW64\OneDriveSetup.exe" -ErrorAction SilentlyContinue

Log-Event "Removing Outlook OOBE update entry..."
Set-ItemProperty "HKLM:\Software\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\OutlookUpdate" -Name "IsActive" -Value 0 -ErrorAction SilentlyContinue

# =====================================================================
# DISABLE TEAMS/CHAT AUTO-INSTALL
# =====================================================================
Log-Event "Disabling Teams/Chat auto-install..."
$teams = "HKLM:\SOFTWARE\Policies\Microsoft\Teams"
try {
    if (!(Test-Path $teams)) { New-Item -Path $teams -Force | Out-Null }
    Set-ItemProperty -Path $teams -Name PreventInstallation -Value 1 -ErrorAction Stop
    Log-Event "Teams auto-install disabled."
} catch {
    Log-Event "Failed to disable Teams auto-install: $($_.Exception.Message)"
}

# =====================================================================
# HKLM PRIVACY / POLICY HARDENING
# =====================================================================
Log-Event "Applying HKLM privacy policies..."

reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent" /v DisableConsumerFeatures /t REG_DWORD /d 1 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent" /v DisableWindowsSpotlightFeatures /t REG_DWORD /d 1 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent" /v DisableThirdPartySuggestions /t REG_DWORD /d 1 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent" /v DisableTailoredExperiencesWithDiagnosticData /t REG_DWORD /d 1 /f

# Disable Widgets + News & Interests
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Widgets" /v AllowWidgets /t REG_DWORD /d 0 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Dsh" /v AllowNewsAndInterests /t REG_DWORD /d 0 /f

# Disable Suggested Actions
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\System" /v DisableSuggestedActions /t REG_DWORD /d 1 /f

# Disable Timeline / Activity Feed
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\System" /v EnableActivityFeed /t REG_DWORD /d 0 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\System" /v PublishUserActivities /t REG_DWORD /d 0 /f
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\System" /v UploadUserActivities /t REG_DWORD /d 0 /f

# Disable Delivery Optimization
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" /v DODownloadMode /t REG_DWORD /d 0 /f

# Disable Location
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors" /v DisableLocation /t REG_DWORD /d 1 /f

# Disable Remote Assistance
reg.exe add "HKLM\SYSTEM\CurrentControlSet\Control\Remote Assistance" /v fAllowToGetHelp /t REG_DWORD /d 0 /f

# Disable Smart Card services
$smartCardServices = @("ScDeviceEnum","SCardSvr","SCPolicySvc")
foreach ($svc in $smartCardServices) {
    reg.exe add "HKLM\SYSTEM\CurrentControlSet\Services\$svc" /v Start /t REG_DWORD /d 4 /f
}

# Disable Insider service
reg.exe add "HKLM\SYSTEM\CurrentControlSet\Services\wisvc" /v Start /t REG_DWORD /d 4 /f

# Disable OEM Wi-Fi auto-connect
reg.exe add "HKLM\SOFTWARE\Microsoft\WcmSvc\wifinetworkmanager\config" /v AutoConnectAllowedOEM /t REG_DWORD /d 0 /f

# Disable App Telemetry
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy" /v LetAppsAccessTelemetry /t REG_DWORD /d 2 /f

# Disable App Diagnostics
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy" /v LetAppsAccessDiagnosticsInfo /t REG_DWORD /d 2 /f

# Disable Advertising ID
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo" /v DisabledByGroupPolicy /t REG_DWORD /d 1 /f

# Disable Feedback
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection" /v DoNotShowFeedbackNotifications /t REG_DWORD /d 1 /f

# Skip the Edge first-run screens (they pop up when a link opens during the build)
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Edge" /v HideFirstRunExperience /t REG_DWORD /d 1 /f

# Disable Account Suggestions
reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows\System" /v DisableAccountSuggestions /t REG_DWORD /d 1 /f

# =====================================================================
# NO AUTOMATIC DRIVE ENCRYPTION (BitLocker device encryption)
# =====================================================================
# Windows 11 encrypts the drive by itself during OOBE on most PCs. With a
# local account the recovery key is saved nowhere, so a motherboard swap
# or BIOS update can lock the owner out. This must be set before OOBE.
Log-Event "Turning off automatic device encryption..."
reg.exe add "HKLM\SYSTEM\CurrentControlSet\Control\BitLocker" /v PreventDeviceEncryption /t REG_DWORD /d 1 /f

# =====================================================================
# STAY AWAKE THROUGH THE SETUP SCREENS
# =====================================================================
# Nobody is watching once the questions are answered. Without this the PC can sleep
# or blank the screen during OOBE (a build was found on a black screen 2026-12-29).
# DefaultSettings.ps1 sets the normal timeouts at first logon, and CustomScripts.ps1
# keeps the PC awake from there until the build is done.
Log-Event "No sleep or screen-off until first logon..."
foreach ($t in 'standby-timeout-ac', 'standby-timeout-dc', 'monitor-timeout-ac', 'monitor-timeout-dc', 'hibernate-timeout-ac', 'hibernate-timeout-dc') {
    powercfg.exe /change $t 0
}

# =====================================================================
# LIVE BUILD LOG (copied to the build-log share every 5 minutes)
# =====================================================================
$saveLog = "C:\Windows\Setup\Scripts\Save-BuildLog.ps1"
if (Test-Path $saveLog) {
    Log-Event "Starting the live build log..."
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $saveLog -Install 2>&1 | ForEach-Object { Log-Event "  $_" }
}

# =====================================================================
# DONE
# =====================================================================
Log-Event "Specialize.ps1 completed."
