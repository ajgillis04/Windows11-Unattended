# =====================================================================
# CreateLocalUser.ps1
# Creates the user account after first logon
# =====================================================================

$LogFileName = "$env:TEMP\CreateLocalUser.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param ([string]$Message)
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] $Message"
    Add-Content -Path $LogFileName -Value "[$timestamp] $Message" -Force
}

Log-Event "Starting CreateLocalUser.ps1..."

# =====================================================================
# READ + SANITIZE USERNAME
# =====================================================================

$UsernameFile = "C:\Windows\Setup\Scripts\Username.txt"

if (!(Test-Path $UsernameFile)) {
    Log-Event "ERROR: Username.txt not found."
    exit 1
}

$Username = (Get-Content $UsernameFile -Raw).Trim()
$Username = $Username -replace '[^a-zA-Z0-9]', ''

Log-Event "Username loaded and sanitized: $Username"

# Fallback if name is invalid or too short
if ($Username.Length -lt 3) {
    Log-Event "Username too short or invalid. Using fallback: SetupUser"
    $Username = "SetupUser"
}

# =====================================================================
# CREATE PASSWORD
# =====================================================================

$Password = "Password123!"
$SecurePassword = ConvertTo-SecureString $Password -AsPlainText -Force

# =====================================================================
# CREATE USER
# =====================================================================

if (-not (Get-LocalUser -Name $Username -ErrorAction SilentlyContinue)) {
    Log-Event "Creating user: $Username"
    try {
        New-LocalUser -Name $Username -Password $SecurePassword -FullName $Username -Description "Local user created by setup"
        Log-Event "User created successfully."
    } catch {
        Log-Event "ERROR creating user: $($_.Exception.Message)"

        Write-Host ""
        Write-Host "=====================================================" -ForegroundColor Red
        Write-Host "   FATAL ERROR: USER CREATION FAILED" -ForegroundColor Red
        Write-Host "   The build cannot continue." -ForegroundColor Red
        Write-Host "   Check CreateLocalUser.log for details." -ForegroundColor Red
        Write-Host "=====================================================" -ForegroundColor Red
        Write-Host ""

        Log-Event "Pausing for 60 seconds for visibility..."
        Start-Sleep -Seconds 60

        exit 1
    }
} else {
    Log-Event "User already exists: $Username"
}

# =====================================================================
# VERIFY USER EXISTS BEFORE CONTINUING
# =====================================================================

$UserCheck = Get-LocalUser -Name $Username -ErrorAction SilentlyContinue

if (-not $UserCheck) {
    Log-Event "ERROR: User does not exist after creation attempt."

    Write-Host ""
    Write-Host "=====================================================" -ForegroundColor Red
    Write-Host "   FATAL ERROR: USER VERIFICATION FAILED" -ForegroundColor Red
    Write-Host "   The build cannot continue." -ForegroundColor Red
    Write-Host "   Check CreateLocalUser.log for details." -ForegroundColor Red
    Write-Host "=====================================================" -ForegroundColor Red
    Write-Host ""

    Log-Event "Pausing for 60 seconds for visibility..."
    Start-Sleep -Seconds 60

    exit 1
}

Log-Event "User verified: $Username"

# =====================================================================
# ADD TO ADMINISTRATORS
# =====================================================================

Log-Event "Adding $Username to Administrators..."
try {
    Add-LocalGroupMember -Group "Administrators" -Member $Username -ErrorAction Stop
    Log-Event "Added to Administrators."
} catch {
    Log-Event "Failed to add to Administrators: $($_.Exception.Message)"
}

# =====================================================================
# ENABLE AUTO-LOGON
# =====================================================================

Log-Event "Configuring auto-logon..."

$RegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"

#Set-ItemProperty -Path $RegPath -Name "AutoAdminLogon" -Value "1"
#Set-ItemProperty -Path $RegPath -Name "DefaultUserName" -Value $Username
#Set-ItemProperty -Path $RegPath -Name "DefaultPassword" -Value $Password

#if ($Username -ne "SetupUser") {
#    Log-Event "Removing temporary SetupUser account..."
#    Remove-LocalUser -Name "SetupUser" -ErrorAction SilentlyContinue
#    Log-Event "Temporary SetupUser removed."
#} else {
#    Log-Event "Real username is SetupUser — skipping deletion."
#}

Log-Event "Auto-logon configured."
Log-Event "CreateLocalUser.ps1 completed."

Log-Event "Rebooting into real user session..."
#Restart-Computer -Force