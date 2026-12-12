# RemoveFeatures.ps1
$LogFileName = "$env:TEMP\RemoveFeatures.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

$FeaturesToRemove = @(
    "MediaPlayback"
)

foreach ($feature in $FeaturesToRemove) {
    try {
        $found = Get-WindowsOptionalFeature -Online | Where-Object { $_.FeatureName -eq $feature -and $_.State -ne "Disabled" }
        if ($found) {
            Disable-WindowsOptionalFeature -Online -FeatureName $feature -Remove -NoRestart -ErrorAction Continue | Out-Null
            Log-Event "Removed: $feature"
        } else {
            Log-Event "Not installed: $feature"
        }
    } catch {
        Log-Event "Error removing $feature`: ${_}"
    }
}