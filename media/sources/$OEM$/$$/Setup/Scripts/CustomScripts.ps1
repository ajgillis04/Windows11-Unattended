# =====================================================================
# CustomScripts.ps1
# Runs after first logon, after CreateLocalUser.ps1
# =====================================================================

$LogFileName = "$env:TEMP\CustomScripts.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param ([string]$Message)
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] $Message"
    Add-Content -Path $LogFileName -Value "[$timestamp] $Message" -Force
}

Log-Event "Starting CustomScripts.ps1..."

Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\KillStartMenuLoop.ps1"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WinAPI {
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint esFlags);
}
"@

# Keep the PC awake for the whole build (this one process runs every step, through
# "Build complete" and the restart). The screen may still turn off. Nothing to undo:
# it ends with this process. (Specialize.ps1 turned sleep off for the setup screens;
# DefaultSettings.ps1 puts the normal timeouts back.)
# ES_CONTINUOUS | ES_SYSTEM_REQUIRED
[void][WinAPI]::SetThreadExecutionState([uint32]2147483649)
Log-Event "Sleep held off until the build finishes."

# Live build log: Specialize.ps1 registers the task; this makes it if that failed
$saveLog = "C:\Windows\Setup\Scripts\Save-BuildLog.ps1"
if ((Test-Path $saveLog) -and -not (Get-ScheduledTask -TaskName 'Win11Build-LiveLog' -ErrorAction SilentlyContinue)) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $saveLog -Install 2>&1 | ForEach-Object { Log-Event "  $_" }
}

# Taskbar alignment (left)
Log-Event "Setting taskbar alignment to left..."
$advPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
if (!(Test-Path $advPath)) { New-Item -Path $advPath -Force | Out-Null }
Set-ItemProperty -Path $advPath -Name "TaskbarAl" -Value 0 -Type DWord

# Bring PowerShell window to front
$process = Get-Process -Id $PID
Start-Sleep -Milliseconds 500
[WinAPI]::SetForegroundWindow($process.MainWindowHandle)

# Kill focus-stealing junk
Get-Process StartMenuExperienceHost, GetStarted, WhatsNew -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2
$junk = Get-Process StartMenuExperienceHost, GetStarted, WhatsNew -ErrorAction SilentlyContinue
if ($junk) {
    $junk | Stop-Process -Force
    Log-Event "Killed focus-stealing shell processes."
}



# =====================================================================
# WI-FI PROVISIONING (before the scripts, so app installs have internet on Wi-Fi-only PCs)
# =====================================================================

# Filled in by Build-Win11Iso.ps1 from settings.local.psd1 (leave WifiSsid empty to skip).
$WifiSsid     = '{{WIFI_SSID}}'
$WifiPassword = '{{WIFI_PASSWORD}}'

if ($WifiSsid -and $WifiSsid -notlike '{{*') {
    Log-Event "Preparing Wi-Fi profile..."
    $ssidXml = [Security.SecurityElement]::Escape($WifiSsid)
    $passXml = [Security.SecurityElement]::Escape($WifiPassword)
    $wifiXml = @"
<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
    <name>$ssidXml</name>
    <SSIDConfig>
        <SSID>
            <name>$ssidXml</name>
        </SSID>
    </SSIDConfig>
    <connectionType>ESS</connectionType>
    <connectionMode>auto</connectionMode>
    <MSM>
        <security>
            <authAlgorithm>WPA2PSK</authAlgorithm>
            <encryption>AES</encryption>
            <sharedKey>
                <keyType>passPhrase</keyType>
                <protected>false</protected>
                <keyMaterial>$passXml</keyMaterial>
            </sharedKey>
        </security>
    </MSM>
</WLANProfile>
"@
    $wifiFile = "C:\Windows\Setup\Scripts\Wifi.xml"
    Set-Content -Path $wifiFile -Value $wifiXml -Encoding UTF8
    netsh.exe wlan add profile filename="$wifiFile" user=all | Out-Null
    netsh.exe wlan connect name="$WifiSsid" ssid="$WifiSsid" | Out-Null
    Remove-Item $wifiFile -Force
    Log-Event "Wi-Fi profile applied."
} else {
    Log-Event "No Wi-Fi network set. Skipping Wi-Fi provisioning."
}

# =====================================================================
# SCRIPT EXECUTION LIST
# =====================================================================

$Scripts = @(
    @{ Path = "C:\Windows\Setup\Scripts\SetTimeZone.ps1"; Description = "Setting Time Zone" },
    @{ Path = "C:\Windows\Setup\Scripts\RemovePackages.ps1"; Description = "Removing Provisioned Apps" },
    @{ Path = "C:\Windows\Setup\Scripts\RemoveFeatures.ps1"; Description = "Removing Optional Features" },
    @{ Path = "C:\Windows\Setup\Scripts\SetStartPins.ps1"; Description = "Applying Start menu pin policy" },
    @{ Path = "C:\Windows\Setup\Scripts\ApplicationsInstaller.ps1"; Description = "Applications Installers" },
    @{ Path = "C:\Windows\Setup\Scripts\DefaultSettings.ps1"; Description = "Applying Default Settings" },
    @{ Path = "C:\Windows\Setup\Scripts\MakerDrivers.ps1"; Description = "Drivers from the PC maker" },
    @{ Path = "C:\Windows\Setup\Scripts\WindowsUpdate.ps1"; Description = "Windows Update" }
)

$TotalScripts = $Scripts.Count
$CurrentScript = 0

foreach ($ScriptEntry in $Scripts) {
    $CurrentScript++
    $ScriptPath = $ScriptEntry.Path
    $Description = $ScriptEntry.Description

    Write-Progress -Activity "Executing Setup Scripts" `
                    -Status "$Description" `
                    -PercentComplete (($CurrentScript / $TotalScripts) * 100)

    if (Test-Path $ScriptPath) {
        Write-Host "Running: $Description" -ForegroundColor Cyan
        Log-Event "Running $Description"

        try {
            & $ScriptPath -ErrorAction Stop
            if (!$?) { throw "Error executing $ScriptPath" }

            Log-Event "Completed: $Description"
            Write-Host "Completed: $Description" -ForegroundColor Green

        } catch {
            Write-Warning "Error running $Description $($_.Exception.Message)"
            Log-Event "Error running $Description $($_.Exception.Message)"
            $Global:ScriptError = $true
        }
    } else {
        Write-Warning "Script not found $ScriptPath. Skipping..."
        Log-Event "Script not found $ScriptPath. Skipping..."
        $Global:ScriptError = $true
    }
}

# =====================================================================
# HKCU TWEAKS — USER-LEVEL SETTINGS
# =====================================================================

Log-Event "Applying HKCU Tweaks..."

# Show This PC on Desktop
$desktopPaths = @(
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\ClassicStartMenu",
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel"
)

foreach ($path in $desktopPaths) {
    if (!(Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    Set-ItemProperty -Path $path -Name "{20D04FE0-3AEA-1069-A2D8-08002B30309D}" -Type DWord -Value 0
}

# Dark Mode
$personalizePath = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"
if (!(Test-Path $personalizePath)) { New-Item -Path $personalizePath -Force | Out-Null }
Set-ItemProperty -Path $personalizePath -Name "SystemUsesLightTheme" -Value 0 -Type DWord
Set-ItemProperty -Path $personalizePath -Name "AppsUseLightTheme" -Value 0 -Type DWord

# Remove "Learn about this picture"
$learnPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel"
if (!(Test-Path $learnPath)) { New-Item -Path $learnPath -Force | Out-Null }
Set-ItemProperty -Path $learnPath -Name "{2cc5ca98-6485-489a-920e-b3e88a6ccce3}" -Type DWord -Value 1

# Taskbar cleanup
Log-Event "Cleaning Taskbar..."
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Taskband' -Name '*' -ErrorAction SilentlyContinue

# Restart Explorer to apply HKCU changes
#Log-Event "Restarting Explorer..."
#Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
#Start-Process explorer.exe


# =====================================================================
# FINAL ERROR CHECK
# =====================================================================

Write-Host "Running CheckForErrors.ps1" -ForegroundColor Magenta
Log-Event "Running Checks"

try {
    & "C:\Windows\Setup\Scripts\CheckForErrors.ps1" -ErrorAction Stop
    if (!$?) { throw "Error executing CheckForErrors.ps1" }
    Log-Event "Checks are completed."
}
catch {
    Write-Error "Error executing CheckForErrors.ps1: $($_.Exception.Message)"
    Log-Event "Error executing Checks $($_.Exception.Message)"
}

Log-Event "CustomScripts.ps1 completed."
Write-Host "CustomScripts.ps1 completed." -ForegroundColor Green