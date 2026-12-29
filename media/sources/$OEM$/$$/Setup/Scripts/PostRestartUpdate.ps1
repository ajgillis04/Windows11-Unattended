# =====================================================================
# PostRestartUpdate.ps1
# One more Windows Update pass after the build's final restart.
#
# Windows nearly always has another batch of updates and drivers once
# the first batch is in and the PC has restarted. CheckForErrors.ps1
# registers this as a one-time startup task (SYSTEM); it installs what
# it finds (up to 3 rounds), never restarts the PC, adds an "After the
# restart" section to BuildResults.txt, and removes its own task.
#
# Log: C:\Windows\Temp\PostRestartUpdate.log
# =====================================================================
param([string]$BuildResults)

$TaskName    = "Win11Build-PostRestartUpdate"
$LogFileName = "$env:WINDIR\Temp\PostRestartUpdate.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
$ProgressPreference = 'SilentlyContinue'

function Log-Event {
    param([string]$Message)
    $msg = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

$summary = @()
Log-Event "Starting the after-restart update pass."

# Network can take a while after boot (Wi-Fi especially): wait up to 10 minutes
$online = $false
for ($i = 0; $i -lt 60 -and -not $online; $i++) {
    $tcp = New-Object System.Net.Sockets.TcpClient
    try { $online = $tcp.ConnectAsync("www.microsoft.com", 443).Wait(3000) -and $tcp.Connected } catch { } finally { $tcp.Dispose() }
    if (-not $online) { Start-Sleep -Seconds 10 }
}

if (-not $online) {
    Log-Event "WARNING: no internet after 10 minutes, so no updates were checked."
    $summary += "  No internet after the restart, so no updates were checked. Run Windows Update by hand."
} else {
    try {
        Import-Module PSWindowsUpdate -ErrorAction Stop
        $installed = @()
        $needsRestart = $false
        for ($round = 1; $round -le 3; $round++) {
            Log-Event "Round ${round}: searching Windows Update (Windows, Microsoft products, drivers)..."
            $found = @(Get-WindowsUpdate -MicrosoftUpdate -ErrorAction Stop)
            if ($found.Count -eq 0) { Log-Event "Nothing more to install."; break }
            Log-Event "Found $($found.Count): $(($found | ForEach-Object { $_.Title }) -join '; ')"
            $result = @(Install-WindowsUpdate -MicrosoftUpdate -AcceptAll -IgnoreReboot -ErrorAction Stop)
            foreach ($r in ($result | Sort-Object Title -Unique)) { Log-Event "  $($r.Result): $($r.Title)" }   # one line per update, not one per stage
            $installed += $found | ForEach-Object { $_.Title }
            if (Get-WURebootStatus -Silent) { $needsRestart = $true; Log-Event "A restart is needed before the next round; stopping here."; break }
        }
        if ($installed.Count) {
            $summary += "  Installed $($installed.Count) more update(s):"
            $summary += $installed | Select-Object -Unique | ForEach-Object { "    - $_" }
        } else {
            $summary += "  No more updates were needed."
        }
        if ($needsRestart) { $summary += "  Restart once more to finish them (Windows will also do it overnight)." }
    } catch {
        Log-Event "WARNING: the update pass stopped: $($_.Exception.Message)"
        $summary += "  The update pass stopped early: $($_.Exception.Message)"
    }
}

# Devices still without a working driver (22 = disabled, 45 = unplugged)
$missing = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
    Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 14, 22, 45 })
if ($missing.Count) {
    $summary += "  $($missing.Count) device(s) still without a working driver:"
    foreach ($d in $missing) {
        $hwid = if ($d.HardwareID) { @($d.HardwareID)[0] } else { $d.PNPDeviceID }
        $summary += "    - $(if ($d.Name) { $d.Name } else { 'Unknown device' }): $hwid"
    }
} else {
    $summary += "  Every device has a working driver."
}
foreach ($line in $summary) { Log-Event $line.Trim() }

if ($BuildResults -and (Test-Path $BuildResults)) {
    $section = "`r`n------------------------------------`r`nAfter the restart ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))`r`n" + ($summary -join "`r`n") + "`r`n"
    Add-Content -Path $BuildResults -Value $section -Encoding UTF8
}

# Updated BuildResults to the build-log share too; last use of the share password
$saveLog = Join-Path $PSScriptRoot "Save-BuildLog.ps1"
if (Test-Path $saveLog) {
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $saveLog -Path "$BuildResults,$LogFileName" -Scrub | ForEach-Object { Log-Event "  $_" } }
    catch { Log-Event "WARNING: build log not saved: $($_.Exception.Message)" }
}

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Log-Event "Done; startup task removed."
