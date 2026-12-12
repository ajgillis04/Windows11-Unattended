# =====================================================================
# SetStartPins.ps1
# Applies custom Start menu pinned apps using PolicyManager
# =====================================================================

$LogFile = "$env:TEMP\SetStartPins.log"
Remove-Item $LogFile -Force -ErrorAction SilentlyContinue

function Log {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content $LogFile "[$ts] $Message"
    Write-Host "[$ts] $Message"
}

Log "Starting SetStartPins.ps1..."

# =====================================================================
# Clearing Start Menu Pins
# =====================================================================
Log "Clearing Start Menu pins..."
$key = "HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Start"
if (!(Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
Set-ItemProperty -LiteralPath $key -Name "ConfigureStartPins" -Value '{"pinnedList":[]}' -Type String

# =====================================================================
# DEFINE PINNED LIST
# =====================================================================

$pins = @{
    pinnedList = @(
        @{ desktopAppId = "Microsoft.WindowsTerminal_8wekyb3d8bbwe!App" }
        @{ desktopAppId = "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App" }
        @{ desktopAppId = "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App" }
    )
} | ConvertTo-Json -Depth 5

# =====================================================================
# APPLY POLICY
# =====================================================================

if (!(Test-Path $key)) {
    Log "Creating Start policy key..."
    New-Item -Path $key -Force | Out-Null
}

Log "Applying pinned list policy..."
Set-ItemProperty -LiteralPath $key -Name "ConfigureStartPins" -Value $pins -Type String

Log "SetStartPins.ps1 completed."
Write-Host "SetStartPins.ps1 completed." -ForegroundColor Green