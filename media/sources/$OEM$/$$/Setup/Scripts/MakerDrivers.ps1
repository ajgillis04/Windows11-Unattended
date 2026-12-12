# =====================================================================
# MakerDrivers.ps1
# Installs drivers with the PC maker's own tool, then removes the tool.
#
#   Dell    Dell Command Update  (dcu-cli, drivers only)
#   Lenovo  Lenovo System Update (tvsu command mode, drivers only)
#   HP      HP Image Assistant   (HPIA, drivers only)
#
# Any other maker (custom builds, ASUS, MSI, Acer, Microsoft, virtual
# machines) is skipped: Windows Update, which runs next, covers those.
# BIOS and firmware are never touched, so nothing here can brick a PC
# or trip BitLocker. Problems are logged as WARNING lines, so they show
# in BuildResults without counting as build errors.
#
# Run by hand to see what it would do:  MakerDrivers.ps1 -WhatIf
# =====================================================================
param([switch]$WhatIf)

# Set to $false to keep the maker's tool installed for later updates.
$RemoveToolAfter = $true

$LogFileName = "$env:TEMP\MakerDrivers.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue

function Log-Event {
    param([string]$Message)
    $msg = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

# Devices that are present but have no working driver. 22 = disabled
# on purpose, 45 = not plugged in; neither is a missing driver.
function Get-DriverProblems {
    @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
        Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 22, 45 })
}

function Get-Winget {
    $alias = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    if (Test-Path $alias) { return $alias }
    (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
}

function Invoke-Winget {
    param([string]$Verb, [string]$Id)
    $wargs = @($Verb, "--id", $Id, "--exact", "--silent", "--disable-interactivity")
    if ($Verb -eq "install") { $wargs += "--source", "winget", "--accept-package-agreements", "--accept-source-agreements" }
    Log-Event "winget $($wargs -join ' ')"
    & $script:Winget @wargs 2>&1 | ForEach-Object { "$_".Trim() } |
        Where-Object { $_ -and $_ -notmatch '^[-\\|/]$' -and $_ -notmatch '[\u2580-\u259F]' } |
        ForEach-Object { Add-Content -Path $LogFileName -Value "    $_" }
    return $LASTEXITCODE
}

# ---------------------------------------------------------------------
# Which maker?
# ---------------------------------------------------------------------
$cs      = Get-CimInstance Win32_ComputerSystem
$maker   = "$($cs.Manufacturer)".Trim()
$model   = "$($cs.Model)".Trim()
$friendly = "$((Get-CimInstance Win32_ComputerSystemProduct).Version)".Trim()   # Lenovo puts the real name here
if ($maker -match 'Lenovo' -and $friendly) { $model = "$friendly ($model)" }
Log-Event "Computer: $maker $model"

$tool = switch -Regex ($maker) {
    '^Dell'                 { 'Dell' }
    '^Lenovo'               { 'Lenovo' }
    '^(HP|Hewlett-Packard)' { 'HP' }
    default                 { $null }
}

$before = Get-DriverProblems
Log-Event "Devices without a working driver before: $($before.Count)"

if (-not $tool) {
    Log-Event "No driver tool for this maker. Skipping (Windows Update handles the drivers)."
    return
}

$Tools = @{
    Dell   = @{ Id = "Dell.CommandUpdate";  Name = "Dell Command Update" }
    Lenovo = @{ Id = "Lenovo.SystemUpdate"; Name = "Lenovo System Update" }
    HP     = @{ Id = "HP.ImageAssistant";   Name = "HP Image Assistant" }
}
$t = $Tools[$tool]

if ($WhatIf) {
    Log-Event "WhatIf: would install $($t.Name) ($($t.Id)), install its drivers, then $(if ($RemoveToolAfter) { 'remove it' } else { 'keep it' })."
    return
}

$script:Winget = Get-Winget
if (-not $script:Winget) {
    Log-Event "WARNING: winget is not available, so $($t.Name) could not be installed. Windows Update will still look for drivers."
    return
}

# ---------------------------------------------------------------------
# Install the tool
# ---------------------------------------------------------------------
Log-Event "Installing $($t.Name)..."
$code = Invoke-Winget -Verb install -Id $t.Id
# 1168 is HP's "extracted" code; the others are winget's "installed / already there / reboot to finish"
if ($code -notin 0, 1168, -1978335189, -1978335135, -1978334967) {
    Log-Event "WARNING: $($t.Name) did not install (winget exit $code). Windows Update will still look for drivers."
    return
}

# ---------------------------------------------------------------------
# Run it: drivers only, no reboot
# ---------------------------------------------------------------------
switch ($tool) {
    'Dell' {
        $dcu = @("$env:ProgramFiles\Dell\CommandUpdate\dcu-cli.exe",
                 "${env:ProgramFiles(x86)}\Dell\CommandUpdate\dcu-cli.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $dcu) { Log-Event "WARNING: dcu-cli.exe not found after installing Dell Command Update."; break }
        $dcuLog = "$env:TEMP\DellCommandUpdate.log"
        Log-Event "Running Dell Command Update (drivers only)..."
        $p = Start-Process $dcu -ArgumentList "/applyUpdates", "-updateType=driver", "-reboot=disable", "-silent", "-outputLog=`"$dcuLog`"" -Wait -PassThru -WindowStyle Hidden
        switch ($p.ExitCode) {
            0       { Log-Event "Dell Command Update installed the drivers." }
            1       { Log-Event "Dell Command Update installed the drivers; a restart finishes them." }
            500     { Log-Event "Dell Command Update found no driver updates." }
            5       { Log-Event "WARNING: Dell Command Update wants a restart first (exit 5). Run it again after the build if devices are missing drivers." }
            default { Log-Event "WARNING: Dell Command Update ended with exit $($p.ExitCode). Details in $dcuLog" }
        }
    }
    'Lenovo' {
        $tvsu = "${env:ProgramFiles(x86)}\Lenovo\System Update\tvsu.exe"
        if (-not (Test-Path $tvsu)) { Log-Event "WARNING: tvsu.exe not found after installing Lenovo System Update."; break }
        # Command mode reads its options from this policy value. 2 = drivers;
        # reboot type 3 = "needs a restart", which we leave to the end of the build.
        $pol = "HKLM:\SOFTWARE\Policies\Lenovo\System Update\UserSettings\General"
        New-Item -Path $pol -Force | Out-Null
        Set-ItemProperty -Path $pol -Name AdminCommandLine -Value "/CM -search A -action INSTALL -packagetypes 2 -includerebootpackages 3 -noicon -noreboot -nolicense"
        Log-Event "Running Lenovo System Update (drivers only)..."
        Start-Process $tvsu -ArgumentList "/CM" -Wait -WindowStyle Hidden
        # tvsu hands the work to Tvsukernel and returns, so wait for that (up to 60 minutes).
        $deadline = (Get-Date).AddMinutes(60)
        Start-Sleep -Seconds 10
        while ((Get-Process Tvsukernel -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 10 }
        if (Get-Process Tvsukernel -ErrorAction SilentlyContinue) {
            Log-Event "WARNING: Lenovo System Update was still running after 60 minutes; moving on."
        } else {
            Log-Event "Lenovo System Update finished. Its log is in C:\ProgramData\Lenovo\SystemUpdate\logs."
        }
        Remove-Item -Path "HKLM:\SOFTWARE\Policies\Lenovo\System Update" -Recurse -Force -ErrorAction SilentlyContinue
    }
    'HP' {
        $hpia = "C:\SWSetup\HPImageAssistant\HPImageAssistant.exe"
        if (-not (Test-Path $hpia)) { Log-Event "WARNING: HPImageAssistant.exe not found after installing HP Image Assistant."; break }
        Log-Event "Running HP Image Assistant (drivers only)..."
        $p = Start-Process $hpia -ArgumentList "/Operation:Analyze", "/Action:Install", "/Category:Drivers", "/Selection:All",
                "/Silent", "/Noninteractive", "/ReportFolder:C:\SWSetup\HPIA-Report", "/SoftpaqDownloadFolder:C:\SWSetup\HPIA-Softpaqs" -Wait -PassThru -WindowStyle Hidden
        switch ($p.ExitCode) {
            0       { Log-Event "HP Image Assistant installed the drivers." }
            256     { Log-Event "HP Image Assistant found no driver updates." }
            257     { Log-Event "HP Image Assistant found no driver updates." }
            3010    { Log-Event "HP Image Assistant installed the drivers; a restart finishes them." }
            3020    { Log-Event "WARNING: HP Image Assistant could not install some drivers (exit 3020)." }
            4096    { Log-Event "HP Image Assistant does not support this model (consumer HP models aren't covered). Windows Update handles the drivers." }
            16386   { Log-Event "HP Image Assistant does not support this model. Windows Update handles the drivers." }
            default { Log-Event "WARNING: HP Image Assistant ended with exit $($p.ExitCode)." }
        }
    }
}

# ---------------------------------------------------------------------
# Remove the tool so nothing extra stays on the PC
# ---------------------------------------------------------------------
if ($RemoveToolAfter) {
    Log-Event "Removing $($t.Name)..."
    if ($tool -eq 'HP') {
        Remove-Item "C:\SWSetup\HPImageAssistant", "C:\SWSetup\HPIA-Report", "C:\SWSetup\HPIA-Softpaqs" -Recurse -Force -ErrorAction SilentlyContinue
        if ((Test-Path C:\SWSetup) -and -not (Get-ChildItem C:\SWSetup -Force)) { Remove-Item C:\SWSetup -Force }
    } else {
        $code = Invoke-Winget -Verb uninstall -Id $t.Id
        if ($code -ne 0) { Log-Event "WARNING: $($t.Name) is still installed (winget exit $code); uninstall it from Settings > Apps if you don't want it." }
    }
}

$after = Get-DriverProblems
Log-Event "Devices without a working driver after: $($after.Count) (was $($before.Count))"
