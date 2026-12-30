<#
.SYNOPSIS
  The monthly rebuild: gets this month's Windows and .NET updates, builds them into the
  image, publishes to the NAS and network-install targets, and emails how it went.

.DESCRIPTION
  Steps, each logged to build\monthly\<date>.log:
    1. git pull (fast-forward only; a dirty or diverged repo is left as it is)
    2. tools\Get-WindowsUpdates.ps1
       If those are the updates the last monthly run already built, it stops here
       (and says so in the email) unless -Force.
    3. tools\Build-Win11Iso.ps1 (a Hyper-V VM that has the output ISO attached is
       detached first, or oscdimg can't replace the file)
    4. tools\Publish-Build.ps1 -Target Nas,Pxe (and Usb if -Usb: the stick has to be
       plugged in, so usually tools\Update-UsbStick.cmd does that part by hand)
  Then one email to NotifyTo with the result, the update titles and the end of the log.

  Email: NotifyCommand in settings.local.psd1 is a command line that sends a message given
  on standard input with To/Subject headers, like "sendmail -t" (for example an ssh command
  that runs sendmail on another machine). Without it, nothing is sent and the result is
  only in the log.

  -Register creates the Windows task Win11Build-Monthly: the Wednesday after Patch Tuesday
  (second Wednesday) at 03:00, as you, elevated, whether or not you're signed in. Run that
  once from an elevated PowerShell.

.EXAMPLE
  .\Invoke-MonthlyBuild.ps1 -Register      # once
  .\Invoke-MonthlyBuild.ps1                # what the task runs
  .\Invoke-MonthlyBuild.ps1 -Force         # rebuild even with no new updates
#>
param(
    [switch]$Register,
    [string]$At = '03:00',
    [switch]$Force,
    [switch]$Usb,
    [switch]$NoEmail
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$settingsFile = Join-Path $repo 'settings.local.psd1'
if (-not (Test-Path $settingsFile)) { throw "No settings.local.psd1." }
$cfg = Import-PowerShellDataFile $settingsFile
function Get-RepoPath([string]$p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $repo $p } }

if ($Register) {
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name   # USERDOMAIN reads WORKGROUP over SSH
    $sec = [Security.SecurityElement]
    # S4U: runs whether or not you're signed in, without storing your password (local files
    # and ssh keys only, which is all this needs). schtasks /NP still asks for a password, so
    # the task is registered from XML. Monthly, second Wednesday.
    $start = (Get-Date).Date.AddHours([int]($At -split ':')[0]).AddMinutes([int]($At -split ':')[1]).ToString('s')
    $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Windows 11 build: monthly updates, rebuild, publish, email</Description></RegistrationInfo>
  <Triggers><CalendarTrigger><StartBoundary>$start</StartBoundary><Enabled>true</Enabled>
    <ScheduleByMonthDayOfWeek><Weeks><Week>2</Week></Weeks><DaysOfWeek><Wednesday /></DaysOfWeek>
    <Months><January /><February /><March /><April /><May /><June /><July /><August /><September /><October /><November /><December /></Months>
    </ScheduleByMonthDayOfWeek></CalendarTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>$($sec::Escape($me))</UserId><LogonType>S4U</LogonType><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><StartWhenAvailable>true</StartWhenAvailable>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <WakeToRun>true</WakeToRun><ExecutionTimeLimit>PT6H</ExecutionTimeLimit><Enabled>true</Enabled></Settings>
  <Actions Context="Author"><Exec><Command>powershell.exe</Command>
    <Arguments>$($sec::Escape("-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""))</Arguments></Exec></Actions>
</Task>
"@
    Register-ScheduledTask -TaskName 'Win11Build-Monthly' -Xml $xml -Force | Out-Null
    Write-Host "Task Win11Build-Monthly: second Wednesday of each month at $At. Run it now with: schtasks /Run /TN Win11Build-Monthly"
    return
}

$logDir = Join-Path $repo 'build\monthly'
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir "$(Get-Date -Format 'yyyyMMdd-HHmm').log"
function Log([string]$m) { $line = "[$(Get-Date -Format 'HH:mm:ss')] $m"; Write-Host $line; Add-Content -Path $log -Value $line -Encoding UTF8 }
# runs a repo script in its own PowerShell, every output line into the log; returns its exit code
function Invoke-Step([string]$name, [string]$script, [string[]]$arguments = @()) {
    Log "--- $name"
    # Continue here: in Windows PowerShell 5.1 a line on the child's stderr becomes an error
    # record, and with Stop the first one (DISM progress) ended the whole run (2026-12-29).
    # Lines are logged as they come, so a long build shows its progress in the log.
    $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $script) @arguments 2>&1 |
        ForEach-Object { $t = "$_".TrimEnd(); if ($t -and $t -notmatch '^\s*[\d.]+% complete$' -and $t -ne 'System.Management.Automation.RemoteException') { Log "    $t" } }
    $code = $LASTEXITCODE
    if ($code) { Log "$name exited with $code" }
    return $code
}

$result = $null; $titles = @(); $started = Get-Date
$stateFile = Join-Path $repo 'build\monthly\last-built.txt'
try {
    Log "Monthly build on $env:COMPUTERNAME, repo $repo"
    if (Test-Path (Join-Path $repo '.git')) {
        $pull = & git -C $repo pull --ff-only 2>&1
        Log "git pull: $(($pull | Out-String).Trim())"
    }

    if (Invoke-Step 'Get updates' 'Get-WindowsUpdates.ps1') { throw "Getting the updates failed." }
    $updates = Get-RepoPath $(if ($cfg.UpdatesFolder) { $cfg.UpdatesFolder } else { 'updates' })
    $titles = @(Get-Content (Join-Path $updates 'current.txt') -ErrorAction SilentlyContinue)
    $before = if (Test-Path $stateFile) { (Get-Content $stateFile -Raw).Trim() } else { '' }
    if (-not $Force -and $before -and $before -eq ($titles -join "`n").Trim()) {
        $result = 'No new updates'
        Log "Same updates as the last monthly build; nothing rebuilt (use -Force to rebuild anyway)."
        return
    }

    $outIso = Get-RepoPath $cfg.OutputIso
    if (Get-Command Get-VM -ErrorAction SilentlyContinue) {
        Get-VM | Get-VMDvdDrive | Where-Object { $_.Path -and (Resolve-Path $_.Path -ErrorAction SilentlyContinue).Path -eq $outIso } | ForEach-Object {
            Log "Detaching the ISO from VM $($_.VMName)."
            Set-VMDvdDrive -VMName $_.VMName -ControllerNumber $_.ControllerNumber -ControllerLocation $_.ControllerLocation -Path $null
        }
    }
    if (Invoke-Step 'Build ISO' 'Build-Win11Iso.ps1') { throw "Building the ISO failed." }
    $targets = 'Nas,Pxe' + $(if ($Usb) { ',Usb' } else { '' })
    if (Invoke-Step "Publish ($targets)" 'Publish-Build.ps1' @('-Target', $targets)) { throw "Publishing failed." }
    Set-Content $stateFile ($titles -join "`n") -Encoding UTF8
    $result = 'OK'
} catch {
    $why = "$($_.Exception.Message)".Trim()
    if (-not $why) { $why = ($_ | Out-String).Trim() }
    $result = "FAILED: $why"
    Log $result
} finally {
    $mins = [int]((Get-Date) - $started).TotalMinutes
    Log "Result: $result ($mins min)"
    if (-not $NoEmail -and $cfg.NotifyTo -and $cfg.NotifyCommand) {
        $subject = "Windows build ($env:COMPUTERNAME): " + $(switch -Wildcard ($result) { 'OK' { 'updated and published' } 'No new*' { 'no new updates' } default { 'FAILED' } })
        $body = @("Result: $result ($mins minutes)", '', 'Updates in the image:') + ($titles | ForEach-Object { "  $_" })
        if ($result -eq 'OK') { $body += '', 'Published to the NAS and the network-install share.', 'The USB stick is not updated: plug it in and run tools\Update-UsbStick.cmd.' }
        $body += '', "Log: $log", '', '--- end of the log ---'
        $body += @(Get-Content $log -Tail 40)
        $msg = @("To: $($cfg.NotifyTo)", "Subject: $subject", 'Content-Type: text/plain; charset=utf-8', '') + $body
        $mf = [IO.Path]::GetTempFileName()
        [IO.File]::WriteAllLines($mf, [string[]]$msg, (New-Object Text.UTF8Encoding($false)))
        cmd /c "$($cfg.NotifyCommand) < `"$mf`"" 2>&1 | ForEach-Object { Log "    mail: $_" }
        Log $(if ($LASTEXITCODE) { "WARNING: the email wasn't sent (exit $LASTEXITCODE)." } else { "Email sent to $($cfg.NotifyTo)." })
        Remove-Item $mf -Force
    }
    # keep a year of logs
    Get-ChildItem $logDir -Filter *.log | Sort-Object Name -Descending | Select-Object -Skip 12 | Remove-Item -Force
}
if ($result -like 'FAILED*') { exit 1 }
