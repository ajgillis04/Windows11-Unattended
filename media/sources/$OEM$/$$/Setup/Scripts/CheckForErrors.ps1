# =====================================================================
# CheckForErrors.ps1
# Aggregates logs and reports errors in a single BuildResults.txt
# =====================================================================

# Logs in the order the build runs them. SetupIdentity and Specialize run as SYSTEM
# during setup, before any user exists, so their logs are in C:\Windows\Temp.
$SystemTemp = "$env:WINDIR\Temp"
$LogFiles = [ordered]@{
    "SetupIdentity"         = "$SystemTemp\SetupIdentity.log"
    "Specialize"            = "$SystemTemp\Specialize.log"
    "CustomScripts"         = "$env:TEMP\CustomScripts.log"
    "SetTimeZone"           = "$env:TEMP\SetTimeZone.log"
    "RemovePackages"        = "$env:TEMP\RemovePackages.log"
    "RemoveFeatures"        = "$env:TEMP\RemoveFeatures.log"
    "SetStartPins"          = "$env:TEMP\SetStartPins.log"
    "ApplicationsInstaller" = "$env:TEMP\ApplicationsInstaller.log"
    "InstallOffice"         = "$env:TEMP\InstallOffice.log"
    "DefaultSettings"       = "$env:TEMP\DefaultSettings.log"
    "WindowsUpdate"         = "$env:TEMP\WindowsUpdate.log"
}
$OptionalLogs = @("InstallOffice")   # only there when that app was picked

$ErrorCount = 0
$MessageParts = @()

$Header = @"
============================================================
 Windows Build Summary
 Generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
============================================================

"@

# What the applications installer did, copied from the end of its log
$AppsSection = ""
$appsLog = $LogFiles["ApplicationsInstaller"]
if (Test-Path $appsLog) {
    $appLines = Get-Content $appsLog
    $start = [array]::IndexOf(@($appLines | ForEach-Object { $_ -match '----- Summary -----' }), $true)
    if ($start -ge 0) {
        $AppsSection = "------------------------------------`nApplications`n" +
            (($appLines[($start + 1)..($appLines.Count - 1)] | ForEach-Object { "  " + ($_ -replace '^\[[^\]]+\]\s*', '') }) -join "`n") + "`n`n"
    } else {
        $last = $appLines | Select-Object -Last 1
        $AppsSection = "------------------------------------`nApplications`n  " + ($last -replace '^\[[^\]]+\]\s*', '') + "`n`n"
    }
}

foreach ($logName in $LogFiles.Keys) {
    $logFile = $LogFiles[$logName]
    $section = "------------------------------------`n$logName`n"

    if (Test-Path $logFile) {
        $logContent = Get-Content -Path $logFile -ErrorAction SilentlyContinue

        # Match typical error patterns
        $errors = $logContent | Select-String -Pattern "error:", "^error", "failed", "exception" -CaseSensitive:$false |
            Where-Object { $_.Line -notmatch 'WARNING:' }   # warnings are listed, not counted
        $warnings = $logContent | Select-String -Pattern 'WARNING:'

        if ($errors -and $errors.Count -gt 0) {
            $ErrorCount += $errors.Count
            $section += "  $($errors.Count) error(s) found`n"
            $section += ($errors | ForEach-Object { "    - $($_.Line)" }) -join "`n"
        } else {
            $section += "  0 errors found.`n"
        }
        if ($warnings) {
            $section += "  $(@($warnings).Count) warning(s), not counted:`n"
            $section += (($warnings | ForEach-Object { "    - $($_.Line)" }) -join "`n") + "`n"
        }
    } elseif ($OptionalLogs -contains $logName) {
        $section += "  Not run (not selected).`n"
    } else {
        $ErrorCount++
        $section += "  ERROR: log not found, so this step may not have run.`n"
    }

    $MessageParts += $section
}

# Final summary
if ($ErrorCount -eq 0) {
    $Summary = "Build Completed with 0 errors. A reboot should be performed...`n`n"
} else {
    $Summary = "Build Completed with $ErrorCount error(s).`n`n"
}

# Combine everything
$FinalMessage = $Header + $Summary + $AppsSection + ($MessageParts -join "`n")

# Output file
$OutputFilePath = "$env:TEMP\BuildResults.txt"
$FinalMessage | Out-File -FilePath $OutputFilePath -Encoding UTF8 -Force


# =====================================================================
# User Notification + Controlled Reboot
# =====================================================================

Add-Type -AssemblyName System.Windows.Forms

[System.Windows.Forms.MessageBox]::Show(
    "The build process has completed. Review the results in Notepad. The system will reboot once you close Notepad.",
    "Build Complete",
    [System.Windows.Forms.MessageBoxButtons]::OK,
    [System.Windows.Forms.MessageBoxIcon]::Information
)

# Open results
Start-Process notepad.exe -ArgumentList $OutputFilePath

# Wait for Notepad to close before rebooting
$notepad = Get-Process -Name notepad -ErrorAction SilentlyContinue
if ($notepad) {
    $notepad.WaitForExit()
}

Restart-Computer -Force