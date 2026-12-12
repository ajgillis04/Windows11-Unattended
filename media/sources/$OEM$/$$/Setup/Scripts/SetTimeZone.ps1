# =====================================================================
# SetTimeZone.ps1
# =====================================================================

$LogFile = "$env:TEMP\SetTimeZone.log"
Remove-Item $LogFile -Force -ErrorAction SilentlyContinue

function Log {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $LogFile -Value "[$ts] $Message"
    Write-Host "[$ts] $Message"
}

Log "Starting timezone configuration..."

try {
    Log "Stopping Windows Time service (if running)..."
    Stop-Service w32time -Force -ErrorAction SilentlyContinue

    Log "Setting timezone to {{TIME_ZONE}}..."
    Set-TimeZone -Id "{{TIME_ZONE}}"

    Log "Attempting to start Windows Time service..."
    try {
        Start-Service w32time -ErrorAction Stop
        Log "Windows Time service started."
    }
    catch {
        Log "Windows Time service could not be started (likely because script is not running as SYSTEM)."
    }

    Log "Attempting immediate time sync..."
    try {
        w32tm /resync /force | Out-Null
        Log "Time sync completed."
    }
    catch {
        Log "Time sync could not be forced (service may not be running yet)."
    }

    Log "Timezone configuration completed."
}
catch {
    Log "Error setting timezone: $($_.Exception.Message)"
}
