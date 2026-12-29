# =====================================================================
# DefaultSettings.ps1
# System-level tweaks (HKLM) applied during first logon
# =====================================================================

$LogFileName = "$env:TEMP\DefaultSettings.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param ([string]$Message)
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] $Message"
    Add-Content -Path $LogFileName -Value "[$timestamp] $Message" -Force
}

Log-Event "Starting DefaultSettings.ps1..."

# =====================================================================
# APPLY COMPUTER NAME (SAFE POST-OOBE)
# =====================================================================

$ComputerNameFile = "C:\Windows\Setup\Scripts\ComputerName.txt"

if (Test-Path $ComputerNameFile) {
    $NewName = (Get-Content $ComputerNameFile -Raw).Trim()
    $CurrentName = $env:COMPUTERNAME

    Log-Event "Current computer name: $CurrentName"
    Log-Event "Requested computer name: $NewName"

    if ($NewName -and ($NewName -ne $CurrentName)) {
        Log-Event "Renaming computer to: $NewName"

        try {
            Rename-Computer -NewName $NewName -Force -ErrorAction Stop
            Log-Event "Rename scheduled. Will apply on next reboot."
        } catch {
            Log-Event "Rename failed: $($_.Exception.Message)"
        }
    } else {
        Log-Event "Computer name already matches. No rename needed."
    }
}


# =====================================================================
# PASSWORD + POWERSHELL SETTINGS
# =====================================================================

Log-Event "Disabling password expiration..."
net.exe accounts /maxpwage:UNLIMITED

#Log-Event "Setting PowerShell execution policy..."
#try {
#    Set-ExecutionPolicy RemoteSigned -Scope LocalMachine -Force
#    Log-Event "Execution policy set successfully (LocalMachine)."
#} catch {
#    Log-Event "Failed to set LocalMachine execution policy: $($_.Exception.Message)"
#    try {
#        Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force
#        Log-Event "Execution policy set successfully (CurrentUser)."
#    } catch {
#        Log-Event "Failed to set execution policy at any scope: $($_.Exception.Message)"
#    }
#}

# =====================================================================
# Disable First Logon Animation & Signin Screens
# =====================================================================
Log-Event "Disable First Logon Animation..."

# System-wide
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" `
    -Name "EnableFirstLogonAnimation" -Value 0 -Type DWord

# Per-user (ContentDeliveryManager tweaks)
$cdmPath = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
if (Test-Path $cdmPath) {
    Set-ItemProperty -Path $cdmPath -Name "SubscribedContent-310093Enabled" -Value 0
    Set-ItemProperty -Path $cdmPath -Name "SubscribedContent-338387Enabled" -Value 0
    Set-ItemProperty -Path $cdmPath -Name "SubscribedContent-353694Enabled" -Value 0
    Set-ItemProperty -Path $cdmPath -Name "SubscribedContent-338388Enabled" -Value 0
    Set-ItemProperty -Path $cdmPath -Name "SubscribedContent-338389Enabled" -Value 0
} else {
    Write-Warning "ContentDeliveryManager key not found under HKCU. Skipping tweaks."
}

# No auto-login: it needs the password stored in plain text in the registry. Without one
# (the old "clear the password" step is off) Windows tried a blank password at every start,
# showed "The user name or password is incorrect" and a second account tile under the old
# computer name (tested 2026-12-12). The after-restart update pass runs as SYSTEM, so it
# doesn't need anyone signed in.

# =====================================================================
# FIREWALL RULES
# =====================================================================

Log-Event "Enabling Remote Desktop firewall rules..."
try {
    Enable-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction Stop
} catch {
    Log-Event "Failed to enable RDP firewall rules: $($_.Exception.Message)"
}

# Windows makes every new network Public. The network the PC is built on is
# a home network, so make it Private (file sharing, discovery, printers work).
Log-Event "Setting connected networks to Private..."
try {
    Get-NetConnectionProfile -ErrorAction Stop | Where-Object NetworkCategory -eq 'Public' | ForEach-Object {
        Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
        Log-Event "  $($_.Name) ($($_.InterfaceAlias)) is now Private."
    }
} catch {
    Log-Event "WARNING: could not set the network to Private: $($_.Exception.Message)"
}

Log-Event "Enabling Network Discovery firewall rules..."
try {
    Enable-NetFirewallRule -DisplayGroup "Network Discovery" -ErrorAction Stop
} catch {
    Log-Event "Failed to enable Network Discovery rules: $($_.Exception.Message)"
}

# =====================================================================
# UAC SETTINGS
# =====================================================================

Log-Event "Lowering UAC level..."
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name "ConsentPromptBehaviorAdmin" -Type DWord -Value 0
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name "PromptOnSecureDesktop" -Type DWord -Value 0

# =====================================================================
# POWER SETTINGS
# =====================================================================

Log-Event "Applying power settings..."
powercfg.exe /hibernate off
powercfg -change -monitor-timeout-ac 15
powercfg -change -standby-timeout-ac 30
powercfg -change -disk-timeout-ac 25
# on battery (Specialize.ps1 set every timeout to never for the setup screens)
powercfg -change -monitor-timeout-dc 5
powercfg -change -standby-timeout-dc 15

# =====================================================================
# WAKE ON LAN (wired cards): a magic packet wakes the PC, other traffic doesn't
# =====================================================================
# Needs the card's own driver: Windows' built-in Realtek driver reports wake as
# unsupported (seen 2026-12-29), so on those PCs this only works after the maker's
# network driver is installed. The firmware must allow it too (often "Wake on LAN" or
# "Power On by PCI-E"). Wi-Fi is left alone.
Log-Event "Wake on LAN for wired network cards..."
foreach ($nic in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.NdisPhysicalMedium -eq 14 -or $_.MediaType -eq '802.3' })) {
    try {
        $pm = Get-NetAdapterPowerManagement -Name $nic.Name -ErrorAction Stop
        if ($pm.WakeOnMagicPacket -eq 'Unsupported') { Log-Event "  $($nic.InterfaceDescription): driver $($nic.DriverVersion) doesn't support it (install the maker's network driver)."; continue }
        Set-NetAdapterPowerManagement -Name $nic.Name -WakeOnMagicPacket Enabled -WakeOnPattern Disabled -ErrorAction Stop
        foreach ($p in @{ 'Wake on Magic Packet' = 'Enabled'; 'Wake on pattern match' = 'Disabled'; 'Shutdown Wake-On-Lan' = 'Enabled' }.GetEnumerator()) {
            if (Get-NetAdapterAdvancedProperty -Name $nic.Name -DisplayName $p.Key -ErrorAction SilentlyContinue) {
                Set-NetAdapterAdvancedProperty -Name $nic.Name -DisplayName $p.Key -DisplayValue $p.Value -NoRestart -ErrorAction SilentlyContinue
            }
        }
        Log-Event "  $($nic.InterfaceDescription): wake on magic packet on, wake on other traffic off."
    } catch { Log-Event "  WARNING: $($nic.InterfaceDescription): $($_.Exception.Message)" }
}

# =====================================================================
# FILE SHARING + NETWORK DISCOVERY (Private networks only)
# =====================================================================
# The build sets the network to Private; Public networks stay closed.
Log-Event "Turning on file and printer sharing and network discovery for Private networks..."
foreach ($g in '@FirewallAPI.dll,-28502', '@FirewallAPI.dll,-32752') {   # File and Printer Sharing, Network Discovery (any language)
    try { Get-NetFirewallRule -Group $g -ErrorAction Stop | Where-Object { $_.Profile -match 'Private|Any' } | Enable-NetFirewallRule -ErrorAction Stop }
    catch { Log-Event "  WARNING: firewall group $g`: $($_.Exception.Message)" }
}
foreach ($svc in 'FDResPub', 'fdPHost', 'SSDPSRV', 'upnphost') {   # discovery: this PC shows up in File Explorer's Network
    Set-Service -Name $svc -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name $svc -ErrorAction SilentlyContinue
}

# =====================================================================
# "RECEIVE UPDATES FOR OTHER MICROSOFT PRODUCTS" (Office and the like)
# =====================================================================
# WindowsUpdate.ps1 registers the Microsoft Update service; this is the Settings switch.
Log-Event "Turning on updates for other Microsoft products..."
$mu = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
if (-not (Test-Path $mu)) { New-Item -Path $mu -Force | Out-Null }
Set-ItemProperty -Path $mu -Name AllowMUUpdateService -Value 1 -Type DWord

# =====================================================================
# CREATE C:\TEMP
# =====================================================================

Log-Event "Ensuring C:\Temp exists..."
if (-not (Test-Path "C:\Temp")) {
    New-Item -Path "C:\Temp" -ItemType Directory | Out-Null
}

# =====================================================================
# Delete C:\Windows.old
# =====================================================================
Log-Event "Deleting Windows.old..."
if (Test-Path "C:\Windows.old") {
    Remove-Item "C:\Windows.old" -Recurse -Force
}

# =====================================================================
# Configure Terminal as Admin
# =====================================================================
Log-Event "Configuring Windows Terminal to run as Administrator..."

$terminalPath = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"

if (Test-Path $terminalPath) {
    $json = Get-Content $terminalPath -Raw | ConvertFrom-Json

    foreach ($profile in $json.profiles.list) {
        if ($profile.name -match "PowerShell|Command Prompt") {
            # most profiles have no "elevate" yet, and setting a missing property throws
            $profile | Add-Member -NotePropertyName elevate -NotePropertyValue $true -Force
        }
    }

    $json | ConvertTo-Json -Depth 10 | Set-Content $terminalPath -Encoding UTF8
    Log-Event "Windows Terminal elevation enabled."
} else {
    Log-Event "Windows Terminal settings.json not found. Skipping Terminal elevation."
}

# =====================================================================
# DISABLE IPV6
# =====================================================================

Log-Event "Disabling IPv6 on all adapters..."
Get-NetAdapter | ForEach-Object {
    Disable-NetAdapterBinding -Name $_.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
}

# =====================================================================
# FIREWALL LOGGING
# =====================================================================

Log-Event "Enabling firewall blocked traffic logging..."
Set-NetFirewallProfile -Profile Domain -LogBlocked "True" -LogAllowed "True" -LogIgnored "False"
Set-NetFirewallProfile -Profile Public -LogBlocked "True" -LogAllowed "True" -LogIgnored "False"
Set-NetFirewallProfile -Profile Private -LogBlocked "True" -LogAllowed "True" -LogIgnored "False"

# =====================================================================
# CLOUDCONTENT / PRIVACY POLICIES
# =====================================================================

$cloud = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
if (!(Test-Path $cloud)) { New-Item -Path $cloud -Force | Out-Null }

Log-Event "Applying CloudContent privacy policies..."
Set-ItemProperty -Path $cloud -Name DisableSoftLanding -Value 1
Set-ItemProperty -Path $cloud -Name DisableConsumerFeatures -Value 1
Set-ItemProperty -Path $cloud -Name DisableWindowsSpotlightFeatures -Value 1
Set-ItemProperty -Path $cloud -Name DisableThirdPartySuggestions -Value 1
Set-ItemProperty -Path $cloud -Name DisableTailoredExperiencesWithDiagnosticData -Value 1
Set-ItemProperty -Path $cloud -Name DisableWindowsBackupPrompts -Value 1

# =====================================================================
# ONEDRIVE / TEAMS / OUTLOOK SUPPRESSION
# =====================================================================

Log-Event "Disabling OneDrive pre-sign-in traffic..."
$oneDrive = "HKLM:\SOFTWARE\Policies\Microsoft\OneDrive"
if (!(Test-Path $oneDrive)) { New-Item -Path $oneDrive -Force | Out-Null }
Set-ItemProperty -Path $oneDrive -Name PreventNetworkTrafficPreUserSignIn -Value 1

Log-Event "Preventing Microsoft Teams auto-install..."
$teams = "HKLM:\SOFTWARE\Policies\Microsoft\Teams"
if (!(Test-Path $teams)) { New-Item -Path $teams -Force | Out-Null }
Set-ItemProperty -Path $teams -Name PreventInstallation -Value 1

Log-Event "Preventing new Outlook auto-install..."
$outlook = "HKLM:\SOFTWARE\Policies\Microsoft\Office\16.0\Outlook"
if (!(Test-Path $outlook)) { New-Item -Path $outlook -Force | Out-Null }
Set-ItemProperty -Path $outlook -Name DisableNewOutlook -Value 1

# =====================================================================
# SERVICE DISABLING
# =====================================================================

$servicesToDisable = @(
    "RemoteRegistry",
    "Fax",
    "CSC",
    "ScDeviceEnum",
    "SCardSvr",
    "SCPolicySvc",
    "wisvc"
)

foreach ($svc in $servicesToDisable) {
    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc"
    if (Test-Path $path) {
        try {
            Set-ItemProperty -Path $path -Name "Start" -Value 4 -ErrorAction Stop
            Log-Event "Service '$svc' disabled successfully"
        } catch {
            Log-Event ("Failed to disable {0}: {1}" -f $svc, $_.Exception.Message)
            Write-Warning ("Failed to disable {0}: {1}" -f $svc, $_.Exception.Message)
        }
    } else {
        Log-Event "Service '$svc' not found. Skipping."
        Write-Warning "Service '$svc' not found. Skipping."
    }
}

# =====================================================================
# DISPLAY REFRESH RATE OPTIMIZATION
# =====================================================================

Log-Event "Optimizing display refresh rate..."
try {
    $displaySettings = Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorListedSupportedSourceModes

    foreach ($display in $displaySettings) {
        $supportedModes = $display.SourceModes | ForEach-Object { $_.VerticalRefreshRate }
        if ($supportedModes) {
            $maxRefreshRate = ($supportedModes | Sort-Object -Descending)[0]
            $desiredModes = $display.SourceModes | Where-Object { $_.VerticalRefreshRate -eq $maxRefreshRate } |
                            Sort-Object -Descending { $_.HorizontalResolution * $_.VerticalResolution }
            $desiredMode = $desiredModes | Select-Object -First 1
            if ($desiredMode) {
                $desiredMode.RequestedState = 2
                Set-CimInstance -InputObject $desiredMode
                Log-Event "Set display to $maxRefreshRate Hz"
            }
        }
    }
} catch {
    Log-Event "Display refresh optimization failed: $($_.Exception.Message)"
}

# =====================================================================
# DECRYPT THE DRIVE IF WINDOWS ENCRYPTED IT ANYWAY
# =====================================================================
# Specialize.ps1 stops automatic encryption; this catches a PC that was
# encrypted before that (or by firmware policy). Decrypting runs in the
# background and the PC can be used meanwhile.
if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
    # Home edition: no BitLocker cmdlets, but manage-bde is there (English output)
    $st = (manage-bde.exe -status $env:SystemDrive) -join "`n"
    if ($st -match 'Fully Decrypted' -or $st -notmatch 'Conversion Status') {
        Log-Event "Drive is not encrypted (BitLocker off)."
    } else {
        Log-Event "Drive is encrypted; turning BitLocker off with manage-bde (decrypts in the background)..."
        manage-bde.exe -off $env:SystemDrive | Out-Null
        Log-Event "manage-bde -off exit code $LASTEXITCODE."
    }
} else { try {
    $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
    if ($bl.VolumeStatus -eq 'FullyDecrypted') {
        Log-Event "Drive is not encrypted (BitLocker off)."
    } else {
        Log-Event "Drive is $($bl.VolumeStatus) by BitLocker; turning it off (decrypts in the background)..."
        Disable-BitLocker -MountPoint $env:SystemDrive -ErrorAction Stop | Out-Null
        Log-Event "BitLocker turned off; decryption started."
    }
} catch {
    Log-Event "WARNING: could not check or turn off BitLocker: $($_.Exception.Message)"
} }

# =====================================================================
# FINAL PASSWORD CLEAR
# =====================================================================
#Log-Event "Clearing password for $env:USERNAME..."
#net user $env:USERNAME "" | Out-Null

# =====================================================================
# DONE
# ================================================================
Log-Event "DefaultSettings.ps1 completed."
Write-Host "DefaultSettings.ps1 completed." -ForegroundColor Green