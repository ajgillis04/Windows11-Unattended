# =====================================================================
# SetupIdentity.ps1
# Prompts for PC name + username during specialize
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

# Prompt for computer name
do {
    $ComputerName = Read-Host "Enter computer name"
} until ($ComputerName -and $ComputerName.Length -ge 1)

Log-Event "Computer name entered: $ComputerName"
Set-Content -Path "C:\Windows\Setup\Scripts\ComputerName.txt" -Value $ComputerName

# Prompt for username
#do {
#    $Username = Read-Host "Enter local username"
#} until ($Username -and $Username.Length -ge 1)

#Log "Username entered: $Username"
#Set-Content -Path "C:\Windows\Setup\Scripts\Username.txt" -Value $Username

Log-Event "SetupIdentity.ps1 completed."
