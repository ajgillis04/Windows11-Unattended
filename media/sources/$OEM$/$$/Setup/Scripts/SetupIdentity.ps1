# =====================================================================
# SetupIdentity.ps1
# Runs first in specialize: asks for the PC name and the username, and
# creates that account here: a local administrator with no password, signed
# in to once by itself. The answer file hides Windows' account pages
# (HideLocalAccountScreen), so after these questions and the app checklist
# nobody is needed until "Build complete". A password (for Remote Desktop)
# is set at first logon by the "Remote Desktop + shadow" item.
#
# Why not the answer file: Setup rewrites C:\Windows\Panther\unattend.xml from
# its own copy before OOBE, so accounts added to it here are lost (tested 2026-12-28).
# =====================================================================

$LogFileName = "$env:TEMP\SetupIdentity.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

Log-Event "Starting SetupIdentity.ps1..."

# --- PC name (applied from ComputerName.txt by DefaultSettings.ps1)
do {
    $ComputerName = (Read-Host "Enter computer name").Trim()
} until ($ComputerName -and $ComputerName.Length -ge 1)
Log-Event "Computer name entered: $ComputerName"
Set-Content -Path "C:\Windows\Setup\Scripts\ComputerName.txt" -Value $ComputerName

# --- Username: required (Windows' account pages are hidden, so an account must exist)
function Test-UserName([string]$u) {
    if (-not $u)                          { return "A username is needed." }
    if ($u.Length -gt 20)                 { return "Up to 20 characters, please." }
    if ($u -notmatch '^[A-Za-z0-9 ._-]+$') { return "Letters, digits, spaces, dots, dashes and underscores only." }
    if ($u.EndsWith('.'))                 { return "It can't end with a dot." }
    if ($u -ieq $ComputerName)            { return "It can't be the same as the PC name." }
    if ($u -in 'Administrator', 'Guest', 'DefaultAccount', 'WDAGUtilityAccount', 'defaultuser0') { return "That name is taken by Windows." }
    return $null
}

while ($true) {
    $Username = (Read-Host "Enter the username for this PC").Trim()
    $why = Test-UserName $Username
    if ($why) { Write-Host "  $why" -ForegroundColor Yellow; continue }
    try {
        if (-not (Get-LocalUser -Name $Username -ErrorAction SilentlyContinue)) {
            New-LocalUser -Name $Username -FullName $Username -NoPassword -ErrorAction Stop | Out-Null
        }
        Set-LocalUser -Name $Username -PasswordNeverExpires $true -ErrorAction Stop
        $admins = Get-LocalGroup -SID 'S-1-5-32-544'
        if (-not (Get-LocalGroupMember -Group $admins -ErrorAction SilentlyContinue | Where-Object { $_.Name -match ('\\' + [regex]::Escape($Username) + '$') })) {
            Add-LocalGroupMember -Group $admins -Member $Username -ErrorAction Stop
        }
        break
    } catch {
        Write-Host "  Could not create '$Username': $($_.Exception.Message)" -ForegroundColor Red
        Log-Event "WARNING: could not create '$Username': $($_.Exception.Message)"
    }
}
Log-Event "Account created: $Username (local administrator, no password yet)"
Set-Content -Path "C:\Windows\Setup\Scripts\Username.txt" -Value $Username

# --- Tell OOBE an account already exists. Without this OOBE decides "accountNeeded", signs in
# as defaultuser0 to show the account pages, and with those pages hidden it sits on
# "Just a moment..." for ever (seen in a VM test 2026-12-28). This is the flag Setup itself
# sets when the answer file creates the user.
$oobeKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\OOBE'
New-Item -Path $oobeKey -Force | Out-Null
Set-ItemProperty $oobeKey -Name UnattendCreatedUser -Value 1 -Type DWord
Log-Event "OOBE told the account exists (UnattendCreatedUser = 1)."

# --- Sign in to it once by itself, so the build (FirstLogonCommands) starts without anyone
$wl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $wl -Name AutoAdminLogon   -Value '1'
Set-ItemProperty $wl -Name DefaultUserName  -Value $Username
Set-ItemProperty $wl -Name DefaultDomainName -Value '.'
Set-ItemProperty $wl -Name DefaultPassword  -Value ''        # the account has no password yet
Set-ItemProperty $wl -Name AutoLogonCount   -Value 1 -Type DWord
Log-Event "Automatic sign-in set for one logon."

Log-Event "SetupIdentity.ps1 completed."
