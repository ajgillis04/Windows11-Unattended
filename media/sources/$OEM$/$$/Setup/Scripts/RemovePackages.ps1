# RemovePackages.ps1
$LogFileName = "$env:TEMP\RemovePackages.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

$PackagesToRemove = @(
    "Microsoft.BingSearch",
    "MicrosoftCorporationII.MicrosoftFamily",
    "Microsoft.WindowsFeedbackHub",
    "Microsoft.GetHelp",
    "microsoft.windowscommunicationsapps",
    "Microsoft.MicrosoftOfficeHub",
    "Microsoft.Office.OneNote",
    "Microsoft.OutlookForWindows",
    "Microsoft.People",
    "Microsoft.SkypeApp",
    "Microsoft.MicrosoftStickyNotes",
    "MicrosoftTeams",
    "MSTeams",
    "Microsoft.Todos",
    "Microsoft.YourPhone",
    "Microsoft.ZuneVideo"
)

foreach ($pkg in $PackagesToRemove) {
    try {
        $found = Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -eq $pkg }
        if ($found) {
            Remove-AppxProvisionedPackage -Online -AllUsers -PackageName $found.PackageName -ErrorAction Continue | Out-Null
            Log-Event "Removed: $pkg ($($found.PackageName))"
        } else {
            Log-Event "Not installed: $pkg"
        }
    } catch {
        Log-Event "Error removing $pkg`: ${_}"
    }
}