# =====================================================================
# CheckForErrors.ps1
# Aggregates logs and reports errors in a single BuildResults.txt
# =====================================================================

# Logs in the order the build runs them. SetupIdentity and Specialize run as SYSTEM
# during setup, before any user exists, so their logs are in C:\Windows\Temp.
$SystemTemp = "$env:WINDIR\Temp"
$LogFiles = [ordered]@{
    "SetupIdentity"         = "$SystemTemp\SetupIdentity.log"
    "ApplicationsSelect"    = "$SystemTemp\ApplicationsSelect.log"
    "Specialize"            = "$SystemTemp\Specialize.log"
    "CustomScripts"         = "$env:TEMP\CustomScripts.log"
    "SetTimeZone"           = "$env:TEMP\SetTimeZone.log"
    "RemovePackages"        = "$env:TEMP\RemovePackages.log"
    "RemoveFeatures"        = "$env:TEMP\RemoveFeatures.log"
    "SetStartPins"          = "$env:TEMP\SetStartPins.log"
    "ApplicationsInstaller" = "$env:TEMP\ApplicationsInstaller.log"
    "InstallOffice"         = "$env:TEMP\InstallOffice.log"
    "DefaultSettings"       = "$env:TEMP\DefaultSettings.log"
    "MakerDrivers"          = "$env:TEMP\MakerDrivers.log"
    "WindowsUpdate"         = "$env:TEMP\WindowsUpdate.log"
}
$OptionalLogs = @("InstallOffice", "ApplicationsSelect")   # only there when that app was picked / on older media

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

# Devices still without a working driver, with the hardware ID to search for.
# 22 = disabled on purpose and 45 = not plugged in, so those are left out.
$ProblemText = @{
    1 = "not set up correctly"; 3 = "driver may be damaged"; 10 = "cannot start"; 12 = "not enough resources"
    14 = "needs a restart"; 18 = "driver needs reinstalling"; 19 = "registry problem"; 24 = "not all drivers installed"
    28 = "no driver installed"; 31 = "not working properly"; 32 = "driver disabled"; 37 = "driver failed to start"
    39 = "driver missing or damaged"; 43 = "stopped after reporting a problem"; 48 = "driver blocked"; 52 = "driver signature not verified"
}
$cs = Get-CimInstance Win32_ComputerSystem
$problems = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
    Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 22, 45 } | Sort-Object Name)
$restartOnly = @($problems | Where-Object { $_.ConfigManagerErrorCode -eq 14 })
$missing     = @($problems | Where-Object { $_.ConfigManagerErrorCode -ne 14 })
$pcMaker = "$($cs.Manufacturer)".Trim(); $pcModel = "$($cs.Model)".Trim()
$friendly = "$((Get-CimInstance Win32_ComputerSystemProduct).Version)".Trim()   # Lenovo keeps the real model name here
if ($pcMaker -match 'Lenovo' -and $friendly) { $pcModel = "$friendly ($pcModel)" }
$board = Get-CimInstance Win32_BaseBoard
$DriversSection = "------------------------------------`nDrivers`n  Computer: $pcMaker $pcModel`n" +
    "  Motherboard: $("$($board.Manufacturer)".Trim()) $("$($board.Product)".Trim())   (search this on home-built PCs)`n"
if ($missing.Count -eq 0) {
    $DriversSection += "  Every device has a working driver.`n"
} else {
    $DriversSection += "  $($missing.Count) device(s) without a working driver. Search the maker's site or the web for the hardware ID:`n"
    foreach ($d in $missing) {
        $name = if ($d.Name) { $d.Name } else { "Unknown device" }
        $why  = if ($ProblemText.ContainsKey([int]$d.ConfigManagerErrorCode)) { $ProblemText[[int]$d.ConfigManagerErrorCode] } else { "problem code $($d.ConfigManagerErrorCode)" }
        $hwid = if ($d.HardwareID) { @($d.HardwareID)[0] } else { $d.PNPDeviceID }
        $DriversSection += "    - ${name}: $why`n        $hwid`n"
    }
}
if ($restartOnly.Count) {
    $DriversSection += "  $($restartOnly.Count) more device(s) finish installing after the restart: $(($restartOnly | ForEach-Object { $_.Name }) -join ', ')`n"
}
$DriversSection += "`n"

foreach ($logName in $LogFiles.Keys) {
    $logFile = $LogFiles[$logName]
    $section = "------------------------------------`n$logName`n"

    if (Test-Path $logFile) {
        $logContent = Get-Content -Path $logFile -ErrorAction SilentlyContinue

        # Match typical error patterns
        # Lines indented 4+ spaces are an installer's own output, copied into the log (winget,
        # msiexec). They aren't counted: the script's own line after them says whether the step
        # failed. (winget's "Installer failed with exit code: 1008" was counted as an error on
        # 2026-12-29 although the fallback installer then worked.)
        $errors = $logContent | Select-String -Pattern "error:", "^error", "failed", "exception" -CaseSensitive:$false |
            Where-Object { $_.Line -notmatch 'WARNING:' -and $_.Line -notmatch '^\s{4}' }   # warnings are listed, not counted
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
    $Summary = "Build Completed with 0 errors. A reboot should be performed...`n"
} else {
    $Summary = "Build Completed with $ErrorCount error(s).`n"
}
if ($missing.Count) { $Summary += "$($missing.Count) device(s) still need a driver; see Drivers below.`n" }
$Summary += "`n"

# One more Windows Update pass after the restart (PostRestartUpdate.ps1, runs once as SYSTEM)
$OutputFilePath = "$env:TEMP\BuildResults.txt"
$AfterNote = ""
try {
    $post   = Join-Path $PSScriptRoot "PostRestartUpdate.ps1"
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$post`" -BuildResults `"$OutputFilePath`""
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $trigger.Delay = "PT2M"
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName "Win11Build-PostRestartUpdate" -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    $AfterNote = "After the restart, one more Windows Update pass runs by itself; its results are added to the end of this file.`n`n"
} catch {
    $AfterNote = "WARNING: the after-restart update pass could not be scheduled: $($_.Exception.Message)`n`n"
}

# Combine everything
$FinalMessage = $Header + $Summary + $AfterNote + $AppsSection + $DriversSection + ($MessageParts -join "`n")

$FinalMessage | Out-File -FilePath $OutputFilePath -Encoding UTF8 -Force

# =====================================================================
# Build log + hardware summary (no keys or accounts), saved locally and to the
# build-log share (or the USB stick) by Save-BuildLog.ps1
# =====================================================================
$SaveLog = Join-Path $PSScriptRoot "Save-BuildLog.ps1"
if (Test-Path $SaveLog) {
    try {
        $hw = "$env:TEMP\Hardware.md"
        $hwScript = Join-Path $PSScriptRoot "Get-HardwareSummary.ps1"
        if (Test-Path $hwScript) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hwScript -Path $hw *> "$env:TEMP\Get-HardwareSummary.log" }
        $logs = @($OutputFilePath, $hw) + @($LogFiles.Values) + @(Get-ChildItem $env:TEMP -Filter 'Enable-Support*.log' -ErrorAction SilentlyContinue | ForEach-Object FullName)
        # the share password is only needed again by the after-restart pass; blank it now if that isn't coming
        # (powershell -File can't take -Scrub:$false, so add the switch only when wanted)
        $saveArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $SaveLog, '-Path', ($logs -join ','))
        if ($AfterNote -like 'WARNING*') { $saveArgs += '-Scrub' }
        $where = & powershell.exe @saveArgs 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ } | Select-Object -Last 1
        if ($where -and (Test-Path $where)) { Add-Content -Path $OutputFilePath -Value "`r`nBuild log and hardware summary saved to: $where" -Encoding UTF8 }
        else { Add-Content -Path $OutputFilePath -Value "`r`nWARNING: the build log could not be saved: $where" -Encoding UTF8 }
    } catch {
        Add-Content -Path $OutputFilePath -Value "`r`nWARNING: the build log could not be saved: $($_.Exception.Message)" -Encoding UTF8
    }
}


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