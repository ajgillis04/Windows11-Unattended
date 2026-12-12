# =====================================================================
# WindowsUpdate.ps1
# =====================================================================

$LogFileName = "$env:TEMP\WindowsUpdate.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

function Test-NetworkConnection {
    # Test internet connection using ICMP ping to Google
    $testResult = Test-Connection -ComputerName "www.google.com" -Count 2 -Quiet -ErrorAction SilentlyContinue

    if ($testResult) {
        Log-Event "Internet connection found."
        return $true
    } else {
        Log-Event "No internet connection. Skipping Windows Update."
        Write-Warning "No internet connection. Skipping Windows Update."
        return $false
    }
}


# Ensure network connection before proceeding
if (-not (Test-NetworkConnection)) { return }

# ---------------------------------------------------------------------
# Global preferences
# ---------------------------------------------------------------------
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12


# ---------------------------------------------------------------------
# Ensure NuGet Provider (silent, no prompts)
# ---------------------------------------------------------------------
Log-Event "Checking for NuGet Provider..."

try {
    $nuget = Get-PackageProvider -Name NuGet -ForceBootstrap -ErrorAction SilentlyContinue

    if ($nuget) {
        Log-Event "NuGet Provider is installed and ready."
    }
    else {
        Log-Event "NuGet Provider could not be installed."
        return
    }
}
catch {
    Log-Event "Failed to ensure NuGet Provider: $($_.Exception.Message)"
    return
}



# ---------------------------------------------------------------------
# Ensure PowerShellGet (with ForceBootstrap) + PSGallery trust
# ---------------------------------------------------------------------
Log-Event "Ensuring PowerShellGet is available..."

try {
    # Trust PSGallery
    if (-not (Get-PSRepository -Name 'PSGallery' -ErrorAction SilentlyContinue)) {
        Register-PSRepository -Default -ErrorAction SilentlyContinue
    }
    Set-PSRepository -Name 'PSGallery' -InstallationPolicy Trusted

    # PowerShellGet
    if (-not (Get-Module -ListAvailable -Name PowerShellGet)) {
        Log-Event "PowerShellGet missing. Installing silently with ForceBootstrap..."
        Install-Module -Name PowerShellGet -Force -Scope AllUsers -Confirm:$false -AllowClobber -ForceBootstrap
        Log-Event "PowerShellGet installed."
    }
    Import-Module PowerShellGet -Force
    Log-Event "PowerShellGet imported successfully."
}
catch {
    Log-Event "Failed to ensure PowerShellGet: $($_.Exception.Message)"
    Write-Warning "PowerShellGet bootstrap failed: $($_.Exception.Message)"
}

# ---------------------------------------------------------------------
# Ensure PSWindowsUpdate
# ---------------------------------------------------------------------
Log-Event "Checking for PSWindowsUpdate module..."

try {
    if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
        Log-Event "Installing PSWindowsUpdate module..."
        Install-Module -Name PSWindowsUpdate -Force -Scope AllUsers -Confirm:$false
        Log-Event "PSWindowsUpdate module installed successfully."
    }
    Import-Module PSWindowsUpdate -Force
    Log-Event "PSWindowsUpdate module imported successfully."
}
catch {
    Log-Event "Failed to ensure PSWindowsUpdate module: $($_.Exception.Message)"
    return
}

# ---------------------------------------------------------------------
# Enable Microsoft Update
# ---------------------------------------------------------------------
function Enable-MicrosoftUpdate {
    Log-Event "Attempting to enable Microsoft Updates..."

    try {
        $UpdateServiceManager = New-Object -ComObject Microsoft.Update.ServiceManager
        $UpdateServiceManager.ClientApplicationID = "My App"
        $Service = $UpdateServiceManager.AddService("7971f918-a847-4430-9279-4a52d1efe18d", 7)
        Log-Event "Microsoft Update service added: $($Service.Name)"
    }
    catch {
        Log-Event "Failed to enable Microsoft Update via COM: $($_.Exception.Message)"
    }

    try {
        $WUPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update"
        if (-not (Test-Path $WUPath)) {
            New-Item -Path $WUPath -Force | Out-Null
            Log-Event "Created missing registry path: $WUPath"
        }
        Set-ItemProperty -Path $WUPath -Name "AUOptions" -Value 4 -Force
        Log-Event "Registry changes applied for Microsoft Updates."
    }
    catch {
        Log-Event "Failed to apply registry changes for Microsoft Updates: $($_.Exception.Message)"
    }

    try {
        Set-Service -Name wuauserv -StartupType Automatic
        Restart-Service -Name wuauserv -Force
        Log-Event "Windows Update service restarted."
    }
    catch {
        Log-Event "Failed to restart Windows Update service: $($_.Exception.Message)"
    }
}

Log-Event "Enabling Microsoft Updates..."
Enable-MicrosoftUpdate

# ---------------------------------------------------------------------
# Search + Install Updates
# ---------------------------------------------------------------------
Log-Event "Searching for updates (Windows, Microsoft products, drivers)..."

try {
    $Updates = Get-WindowsUpdate -MicrosoftUpdate -Category "Driver","Update"

    if ($Updates) {
        Log-Event "Found $($Updates.Count) updates."
        $Updates | Select-Object KBArticleIDs, Title, Size, RebootRequired |
            Format-Table -AutoSize | Out-String | ForEach-Object { Log-Event $_ }

        Log-Event "Installing updates..."
        # Let PSWindowsUpdate stream its own progress (Downloading/Installing lines)
        Install-WindowsUpdate -MicrosoftUpdate -AcceptAll -IgnoreReboot

        Log-Event "Updates installed successfully."
    }
    else {
        Log-Event "No updates found."
    }
}
catch {
    Log-Event "Failed to search for or install updates: $($_.Exception.Message)"
}

Log-Event "Script completed."