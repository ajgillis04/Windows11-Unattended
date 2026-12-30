# =====================================================================
# Save-BuildLog.ps1
# Copies this PC's build log folder somewhere it can be found later.
#
#   Local (always): C:\Windows\Setup\BuildLog\<NAME>-<yyyyMMdd>\
#   Then the first of these that works:
#     1. the network share from settings (BuildLogShare, with BuildLogUser/BuildLogPassword)
#     2. a BuildLogs folder on the install USB stick (volume label from settings)
#
# CheckForErrors.ps1 calls it at "Build complete" and PostRestartUpdate.ps1 calls it
# again after the last update pass (with -Scrub, which blanks the share password in
# this file, since nothing needs it after that).
#
# Live copies while the build runs (added 2026-12-29, after a build went to a black
# screen with nothing on the share to say where):
#   -Install  registers the task Win11Build-LiveLog (SYSTEM, at startup and every
#             5 minutes) and does a first -Live run. Specialize.ps1 calls it right
#             after the questions; CustomScripts.ps1 calls it again in case the task
#             couldn't be made during Setup.
#   -Live     copies the Setup and build logs so far into <folder>\Live, writes
#             Progress.txt (what the PC is doing now) and adds one line to
#             Progress-history.txt. A gap in the history means the PC was asleep,
#             off or hung. The -Scrub run removes the task.
# =====================================================================
param(
    [string[]]$Path,          # files or folders to put in the log folder first
    [switch]$Scrub,
    [switch]$Live,
    [switch]$Install
)
$LiveTask = 'Win11Build-LiveLog'

# Filled in by tools\Build-Win11Iso.ps1 from settings.local.psd1. Empty share = no network copy.
$Share    = '{{BUILDLOG_SHARE}}'
$User     = '{{BUILDLOG_USER}}'
$Password = '{{BUILDLOG_PASSWORD}}'
$UsbLabel = '{{BUILDLOG_USB_LABEL}}'

$Root    = "$env:WINDIR\Setup\BuildLog"
$LogFile = "$env:WINDIR\Temp\Save-BuildLog.log"
function Log-Event([string]$Message) {
    $msg = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
    Write-Host $msg
    Add-Content -Path $LogFile -Value $msg
}

$shareOn = $Share -and $Share -notlike '{{*'
if ($Install) {
    if (-not $shareOn -and -not ($UsbLabel -and $UsbLabel -notlike '{{*')) { Log-Event "No build-log share or USB label set; no live log."; return }
    if (-not (Get-ScheduledTask -TaskName $LiveTask -ErrorAction SilentlyContinue)) {
        try {
            $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Live"
            $every     = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
            $boot      = New-ScheduledTaskTrigger -AtStartup
            $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
            $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName $LiveTask -Action $action -Trigger $every, $boot -Settings $settings -Principal $principal -Force | Out-Null
            Log-Event "Live log task $LiveTask registered (every 5 minutes)."
        } catch { Log-Event "WARNING: live log task not registered: $($_.Exception.Message)" }
    }
    $Live = $true
}
if ($Live -and $Scrub) { $Scrub = $false }   # a live run never blanks the password
if ($Scrub) { Unregister-ScheduledTask -TaskName $LiveTask -Confirm:$false -ErrorAction SilentlyContinue; Log-Event "Live log task removed." }
if ($Live -and $shareOn -and $User -and $User -notlike '{{*' -and -not $Password) {
    # the password was already scrubbed: the build is finished, so the task has nothing left to do
    Unregister-ScheduledTask -TaskName $LiveTask -Confirm:$false -ErrorAction SilentlyContinue
    return
}

# one copy at a time (the live task and the end-of-build calls can overlap)
$mutex = New-Object System.Threading.Mutex($false, 'Global\Win11BuildLog')
try { if (-not $mutex.WaitOne($(if ($Live) { 0 } else { 120000 }))) { if ($Live) { return } } } catch [System.Threading.AbandonedMutexException] { }

# Same folder name every call, even if the date changes before the post-restart pass
New-Item -ItemType Directory -Force $Root | Out-Null
$nameFile = Join-Path $Root 'FolderName.txt'
if (Test-Path $nameFile) { $name = (Get-Content $nameFile -Raw).Trim() }
else {
    # the name typed at the questions (SetupIdentity), else the pending one: a new name
    # only takes effect at the restart after the build
    $pc = $null
    $typed = "$env:WINDIR\Setup\Scripts\ComputerName.txt"
    if (Test-Path $typed) { $pc = (Get-Content $typed -Raw -ErrorAction SilentlyContinue).Trim() }
    if (-not $pc) { $pc = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName }
    if (-not $pc) { $pc = $env:COMPUTERNAME }
    $name = "$pc-$(Get-Date -Format yyyyMMdd)"; Set-Content $nameFile $name -Encoding ASCII
}
$local = Join-Path $Root $name
New-Item -ItemType Directory -Force $local | Out-Null

if ($Live) {
    $liveDir = Join-Path $local 'Live'
    New-Item -ItemType Directory -Force $liveDir | Out-Null
    $since = (Get-Date).AddDays(-2)
    function Copy-Live([string]$file, [string]$as) {
        try {
            $f = Get-Item -LiteralPath $file -ErrorAction Stop
            if ($f.Length -gt 30MB -or $f.LastWriteTime -lt $since) { return }
            Copy-Item -LiteralPath $file (Join-Path $liveDir $as) -Force -ErrorAction Stop
        } catch { }
    }
    Copy-Live "$env:WINDIR\Panther\setupact.log" 'Panther-setupact.log'
    Copy-Live "$env:WINDIR\Panther\setuperr.log" 'Panther-setuperr.log'
    Copy-Live "$env:WINDIR\Panther\UnattendGC\setupact.log" 'UnattendGC-setupact.log'
    Get-ChildItem "$env:WINDIR\Temp" -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.log', '.txt' } |
        ForEach-Object { Copy-Live $_.FullName "WindowsTemp-$($_.Name)" }
    Get-ChildItem "$env:SystemDrive\Users\*\AppData\Local\Temp" -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.log', '.txt', '.md' } |
        ForEach-Object { Copy-Live $_.FullName "$($_.FullName.Split('\')[2])-$($_.Name)" }

    # what the PC is doing right now
    $now   = Get-Date
    $os    = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $boot  = if ($os) { $os.LastBootUpTime } else { $null }
    $state = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State' -ErrorAction SilentlyContinue).ImageState
    $signedIn  = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).UserName
    $oobe  = @(Get-Process msoobe, CloudExperienceHostBroker, WWAHost -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object -Unique) -join ','
    $busy  = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -gt 4 -and $_.Name -notin 'Idle', 'System' } | Sort-Object CPU -Descending | Select-Object -First 5)
    $newest = Get-ChildItem $liveDir -File | Where-Object Name -notlike 'Progress*' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $phase = switch -Wildcard ($state) {
        # Windows reports this from specialize on, so tell them apart by the setup screens' processes
        '*SPECIALIZE_RESEAL_TO_OOBE' { if ($oobe) { 'OOBE (setup screens)' } else { 'Specialize (questions, settings)' } }
        '*UNDEPLOYABLE'              { 'Specialize' }
        '*COMPLETE'                  { if ($signedIn -match 'defaultuser0') { 'OOBE (setup screens, first sign-in)' } elseif ($signedIn) { 'Desktop' } else { 'Setup done, nobody signed in' } }
        default                      { "$state" }
    }
    $p = New-Object System.Collections.Generic.List[string]
    $p.Add("Updated:   $($now.ToString('yyyy-MM-dd HH:mm:ss'))")
    $p.Add("Phase:     $phase   (ImageState $state)")
    $p.Add("Booted:    $(if ($boot) { $boot.ToString('yyyy-MM-dd HH:mm:ss') + ', up ' + [int]($now - $boot).TotalMinutes + ' min' })")
    $p.Add("Signed in: $(if ($signedIn) { $signedIn } else { 'nobody' })$(if ($oobe) { "   (setup screens running: $oobe)" })")
    if ($newest) {
        $p.Add("Newest log: $($newest.Name), changed $($newest.LastWriteTime.ToString('HH:mm:ss'))")
        Get-Content -LiteralPath $newest.FullName -Tail 8 -ErrorAction SilentlyContinue | ForEach-Object { $p.Add("    $_") }
    }
    $p.Add('Busiest processes (CPU seconds since they started):')
    foreach ($b in $busy) { $p.Add(('    {0,-32} {1,8:N0} s  {2,6:N0} MB' -f $b.Name, $b.CPU, ($b.WorkingSet64 / 1MB))) }
    if ($boot) {
        # sleep, wake, display-off and hard resets since this boot, to tell a sleep from a hang
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $boot.AddMinutes(-1); Id = 41, 42, 107, 506, 507, 1074, 6008 } -MaxEvents 20 -ErrorAction SilentlyContinue)
        $ev += @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $boot.AddMinutes(-1); ProviderName = 'Microsoft-Windows-Power-Troubleshooter' } -MaxEvents 5 -ErrorAction SilentlyContinue)
        if ($ev) {
            $p.Add('Power events since boot:')
            $ev | Sort-Object TimeCreated | ForEach-Object { $p.Add("    $($_.TimeCreated.ToString('HH:mm:ss'))  $($_.ProviderName) $($_.Id): $((($_.Message -split "`n")[0]).Trim())") }
        }
    }
    [IO.File]::WriteAllLines((Join-Path $liveDir 'Progress.txt'), $p)
    $top = if ($busy) { "$($busy[0].Name) $([int]$busy[0].CPU)s" } else { '' }
    Add-Content -Path (Join-Path $liveDir 'Progress-history.txt') -Value ("{0}  {1,-30} up {2,4} min  user={3}  newest={4}  top={5}" -f $now.ToString('yyyy-MM-dd HH:mm'), $phase, $(if ($boot) { [int]($now - $boot).TotalMinutes } else { '?' }), $(if ($signedIn) { $signedIn } else { '-' }), $(if ($newest) { $newest.Name } else { '-' }), $top)
}

$Path = @($Path | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })   # -File passes one string
foreach ($p in $Path) {
    if (-not $p -or -not (Test-Path $p)) { continue }
    if ((Get-Item $p).PSIsContainer) { robocopy $p (Join-Path $local (Split-Path $p -Leaf)) /E /R:0 /W:0 /NFL /NDL /NJH /NJS /NP | Out-Null }
    else { Copy-Item $p $local -Force }
}
if (-not $Live) { Log-Event "Local copy: $local" }

function Copy-Out([string]$dest) {
    robocopy $local (Join-Path $dest $name) /E /R:1 /W:2 /NFL /NDL /NJH /NJS /NP | Out-Null
    return $LASTEXITCODE -lt 8
}

$saved = $null
if ($Share -and $Share -notlike '{{*') {
    $shareRoot = "\\" + ((($Share -split '\\') | Where-Object { $_ })[0..1] -join '\')
    try {
        $server = ($shareRoot -split '\\' | Where-Object { $_ })[0]
        $tcp = New-Object System.Net.Sockets.TcpClient
        $reach = try { $tcp.ConnectAsync($server, 445).Wait(4000) -and $tcp.Connected } catch { $false } finally { $tcp.Dispose() }
        if (-not $reach) { throw "$server is not reachable from here" }
        if ($User -and $User -notlike '{{*') {
            $u = if ($User -match '\\') { $User } else { "$server\$User" }
            net use $shareRoot /delete /y 2>$null | Out-Null
            $out = net use $shareRoot $Password /user:$u /persistent:no 2>&1
            if ($LASTEXITCODE -ne 0) { throw "net use failed: $(($out | Out-String).Trim())" }
        }
        if (Copy-Out $Share) { $saved = Join-Path $Share $name } else { throw "robocopy exit $LASTEXITCODE" }
    } catch {
        Log-Event "WARNING: build log not copied to $Share`: $($_.Exception.Message)"
    } finally {
        if ($User -and $User -notlike '{{*') { net use $shareRoot /delete /y 2>$null | Out-Null }
    }
}
if (-not $saved -and $UsbLabel -and $UsbLabel -notlike '{{*') {
    $vol = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -eq $UsbLabel -and $_.DriveLetter } | Select-Object -First 1
    if ($vol) {
        $dest = "$($vol.DriveLetter):\BuildLogs"
        if (Copy-Out $dest) { $saved = Join-Path $dest $name } else { Log-Event "WARNING: build log not copied to $dest (robocopy exit $LASTEXITCODE)" }
    }
}
# a live run logs only problems (it runs every 5 minutes)
if (-not $Live) { Log-Event $(if ($saved) { "Build log saved to $saved" } else { "Build log kept on this PC only ($local)." }) }

if ($Scrub) {
    $me = $PSCommandPath
    $text = [IO.File]::ReadAllText($me)
    $text = [regex]::Replace($text, "(?m)^\`$Password = '[^\r\n]*'", "`$Password = ''")
    [IO.File]::WriteAllText($me, $text)
    Log-Event "Share password removed from $me."
}
try { $mutex.ReleaseMutex() } catch { }
if ($saved) { $saved } else { $local }
