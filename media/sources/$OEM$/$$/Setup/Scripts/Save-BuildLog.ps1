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
# =====================================================================
param(
    [string[]]$Path,          # files or folders to put in the log folder first
    [switch]$Scrub
)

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

# Same folder name every call, even if the date changes before the post-restart pass
New-Item -ItemType Directory -Force $Root | Out-Null
$nameFile = Join-Path $Root 'FolderName.txt'
if (Test-Path $nameFile) { $name = (Get-Content $nameFile -Raw).Trim() }
else {
    # the new PC name only takes effect at the restart after the build, so use the pending one
    $pc = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName
    if (-not $pc) { $pc = $env:COMPUTERNAME }
    $name = "$pc-$(Get-Date -Format yyyyMMdd)"; Set-Content $nameFile $name -Encoding ASCII
}
$local = Join-Path $Root $name
New-Item -ItemType Directory -Force $local | Out-Null

$Path = @($Path | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })   # -File passes one string
foreach ($p in $Path) {
    if (-not $p -or -not (Test-Path $p)) { continue }
    if ((Get-Item $p).PSIsContainer) { robocopy $p (Join-Path $local (Split-Path $p -Leaf)) /E /R:0 /W:0 /NFL /NDL /NJH /NJS /NP | Out-Null }
    else { Copy-Item $p $local -Force }
}
Log-Event "Local copy: $local"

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
Log-Event $(if ($saved) { "Build log saved to $saved" } else { "Build log kept on this PC only ($local)." })

if ($Scrub) {
    $me = $PSCommandPath
    $text = [IO.File]::ReadAllText($me)
    $text = [regex]::Replace($text, "(?m)^\`$Password = '[^\r\n]*'", "`$Password = ''")
    [IO.File]::WriteAllText($me, $text)
    Log-Event "Share password removed from $me."
}
if ($saved) { $saved } else { $local }
