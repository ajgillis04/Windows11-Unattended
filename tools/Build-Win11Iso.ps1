<#
  Build-Win11Iso.ps1 - makes the custom Windows 11 ISO.

  1. Copies a stock Microsoft ISO into WorkFolder (fresh every time), and builds this month's
     updates into the image if tools\Get-WindowsUpdates.ps1 has downloaded them.
  2. Lays media\ over it: autounattend.xml, ReadmeWin11.txt, sources\$OEM$ (the scripts).
  3. Fills in the {{PLACEHOLDERS}} from settings.local.psd1 (keys, time zone, Wi-Fi, remote-help SSH keys).
  4. Builds the bootable ISO with oscdimg (BIOS + UEFI).

  Run in an elevated PowerShell (mounting an ISO needs admin):
    powershell -ExecutionPolicy Bypass -File tools\Build-Win11Iso.ps1
#>
param([string]$Settings)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (-not $Settings) { $Settings = Join-Path $repo 'settings.local.psd1' }
if (-not (Test-Path $Settings)) { throw "No settings file. Copy settings.example.psd1 to settings.local.psd1 and fill it in." }
$cfg = Import-PowerShellDataFile $Settings
function Get-RepoPath([string]$p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $repo $p } }

$iso     = Get-RepoPath $cfg.StockIso
$outIso  = Get-RepoPath $cfg.OutputIso
$work    = Get-RepoPath $cfg.WorkFolder
$oscdimg = Get-RepoPath $cfg.Oscdimg
foreach ($f in $iso, $oscdimg) { if (-not (Test-Path $f)) { throw "Not found: $f" } }
if (-not $cfg.ProductKey) { throw 'ProductKey is empty (Setup would stop and ask for one).' }

# --- 1. fresh copy of the stock ISO
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force $work, (Split-Path $outIso) | Out-Null
$img = Mount-DiskImage -ImagePath $iso -PassThru
try {
    $dl = ($img | Get-Volume).DriveLetter
    robocopy "$($dl):\" $work /E /NFL /NDL /NJH /NP /R:1 /W:1 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy from the ISO failed: $LASTEXITCODE" }
} finally { Dismount-DiskImage -ImagePath $iso | Out-Null }
attrib -r "$work\*" /s /d

# --- 1b. this month's updates built into the image (tools\Get-WindowsUpdates.ps1 fetches them)
# Only the editions in UpdateEditions are kept (default: Windows 11 Pro), since each one takes
# as long again to update. The updated install.wim is cached next to the output ISO and used
# again while the stock ISO and the update files are the same, so a rebuild for a script
# change doesn't redo the slow part (about 30-60 minutes).
$updates = Get-RepoPath $(if ($cfg.UpdatesFolder) { $cfg.UpdatesFolder } else { 'updates' })
$msus = @(Get-ChildItem $updates -Filter *.msu -File -ErrorAction SilentlyContinue | Sort-Object Name)
if ($msus) {
    $editions = @($(if ($cfg.UpdateEditions) { $cfg.UpdateEditions } elseif ($cfg.PxeEdition) { $cfg.PxeEdition } else { 'Windows 11 Pro' }))
    $cacheWim = Join-Path (Split-Path $outIso) 'install-updated.wim'
    $stockItem = Get-Item $iso
    $key = (@("$($stockItem.Name) $($stockItem.Length) $($stockItem.LastWriteTimeUtc.Ticks)") + ($editions | Sort-Object) + ($msus | ForEach-Object { "$($_.Name) $($_.Length)" })) -join "`n"
    if ((Test-Path $cacheWim) -and (Test-Path "$cacheWim.key") -and ((Get-Content "$cacheWim.key" -Raw).Trim() -eq $key.Trim())) {
        Write-Host "Updates: using the cached updated image ($($msus.Count) update file(s))."
        Copy-Item $cacheWim "$work\sources\install.wim" -Force
    } else {
        Write-Host "Updates: building $($msus.Count) update file(s) into $($editions -join ', ') (30-60 minutes)..."
        $tmp = Join-Path (Split-Path $outIso) 'install-work'
        $mountW = "$tmp\mount"
        foreach ($old in @("$tmp\mount")) { if (Test-Path $old) { dism /English /Unmount-Image /MountDir:$old /Discard | Out-Null } }
        dism /English /Cleanup-Mountpoints | Out-Null
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        New-Item -ItemType Directory -Force $mountW | Out-Null
        $src = "$work\sources\install.wim"
        $one = "$tmp\one.wim"
        foreach ($e in $editions) {
            $img = Get-WindowsImage -ImagePath $src | Where-Object ImageName -eq $e
            if (-not $img) { throw "Edition '$e' isn't in $src (see UpdateEditions)." }
            Export-WindowsImage -SourceImagePath $src -SourceIndex $img.ImageIndex -DestinationImagePath $one -CompressionType max | Out-Null
        }
        $n = @(Get-WindowsImage -ImagePath $one).Count
        # How the updates go in (worked out 2026-12-29):
        #  - Newer Windows updates are .msu files in WIM format, carrying their own servicing stack
        #    (SSU-*.cab). The image's older stack can't read them (dism error 552 / 0x80070228,
        #    "XML parse error" in ModelCompDB.xml), so that SSU goes in first, taken out of the .msu.
        #  - Then only the newest Windows update (highest KB) with dism.exe; a "checkpoint" .msu in
        #    the same folder is used by DISM itself if the image needs it. (Add-WindowsPackage with
        #    the whole folder failed with 0x80070228.)
        #  - Then .NET (the ndp .msu, an ordinary cabinet).
        $winMsus = @($msus | Where-Object Name -notmatch 'ndp')
        $netMsus = @($msus | Where-Object Name -match 'ndp')
        $latest  = $winMsus | Sort-Object { [int]([regex]::Match($_.Name, 'kb(\d+)').Groups[1].Value) } | Select-Object -Last 1
        $ssuDir  = "$tmp\ssu"; New-Item -ItemType Directory -Force $ssuDir | Out-Null
        if ($latest) {
            $b = New-Object byte[] 5; $fs = [IO.File]::OpenRead($latest.FullName); [void]$fs.Read($b, 0, 5); $fs.Close()
            if ([Text.Encoding]::ASCII.GetString($b) -eq 'MSWIM') {
                # DISM won't mount a file named .msu (error 87), but it unpacks one
                $ux = "$tmp\msu-unpack"; New-Item -ItemType Directory -Force $ux | Out-Null
                dism /English /Apply-Image /ImageFile:"$($latest.FullName)" /Index:1 /ApplyDir:$ux | Out-Null
                if ($LASTEXITCODE) { throw "Couldn't unpack $($latest.Name) (dism exit $LASTEXITCODE)" }
                Copy-Item "$ux\SSU-*.cab" $ssuDir -Force -ErrorAction SilentlyContinue
                Remove-Item $ux -Recurse -Force
            }
        }
        $ssu = Get-ChildItem $ssuDir -Filter 'SSU-*.cab' | Sort-Object { [version](($_.BaseName -replace '^SSU-', '') -replace '-.*$', '') } | Select-Object -Last 1
        $steps = @(); if ($ssu) { $steps += $ssu }; if ($latest) { $steps += $latest }; $steps += $netMsus
        function Add-Pkg([string]$file) {
            Write-Host "  adding $(Split-Path $file -Leaf) ..."
            $o = dism /English /Image:$mountW /Add-Package /PackagePath:"$file" /ScratchDir:$tmp 2>&1
            if ($LASTEXITCODE -notin 0, 3010) { throw "dism /Add-Package $(Split-Path $file -Leaf) exit $LASTEXITCODE`: $(($o | Where-Object { "$_".Trim() } | Select-Object -Last 3) -join ' ')" }
        }
        try {
            foreach ($i in 1..$n) {
                Mount-WindowsImage -ImagePath $one -Index $i -Path $mountW -ScratchDirectory $tmp | Out-Null
                foreach ($st in $steps) { Add-Pkg $st.FullName }
                Dismount-WindowsImage -Path $mountW -Save -ScratchDirectory $tmp | Out-Null
                Write-Host "  index $i of $n updated."
            }
        } catch { Dismount-WindowsImage -Path $mountW -Discard -ErrorAction SilentlyContinue | Out-Null; throw "Updating the image failed: $($_.Exception.Message)" }
        # export again: drops the space the old files took, so the ISO and USB split stay smaller
        $final = "$tmp\install.wim"
        foreach ($i in 1..$n) { Export-WindowsImage -SourceImagePath $one -SourceIndex $i -DestinationImagePath $final -CompressionType max | Out-Null }
        Move-Item $final $cacheWim -Force
        Set-Content "$cacheWim.key" $key -Encoding UTF8
        Remove-Item $tmp -Recurse -Force
        Copy-Item $cacheWim "$work\sources\install.wim" -Force
    }
    $built = Get-WindowsImage -ImagePath "$work\sources\install.wim" -Index 1
    Write-Host "Updates: image is now $($built.ImageName), version $($built.Version)."
} else {
    Write-Host "Updates: none in $updates (run tools\Get-WindowsUpdates.ps1 to add this month's); the image is stock."
}

# --- 2. our files on top
robocopy (Join-Path $repo 'media') $work /E /NFL /NDL /NJH /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy of media failed: $LASTEXITCODE" }
$scripts = "$work\sources\`$OEM`$\`$`$\Setup\Scripts"
# Office Deployment Tool for the media: the current one from Microsoft, so the offline
# fallback is never stale (InstallOffice.ps1 also downloads the newest at install time).
# OfficeSetupExe is used only when the download doesn't work.
$odt = "$scripts\Office\setup.exe"
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri "https://officecdn.microsoft.com/pr/wsus/setup.exe" -OutFile $odt -UseBasicParsing
    $sig = Get-AuthenticodeSignature $odt
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "signature is $($sig.Status)" }
    Write-Host "Office Deployment Tool $((Get-Item $odt).VersionInfo.FileVersion) downloaded."
} catch {
    Remove-Item $odt -Force -ErrorAction SilentlyContinue
    if ($cfg.OfficeSetupExe) {
        Copy-Item (Get-RepoPath $cfg.OfficeSetupExe) $odt -Force
        Write-Warning "Office Deployment Tool download failed ($($_.Exception.Message)); used $($cfg.OfficeSetupExe)."
    } else {
        Write-Warning "Office Deployment Tool download failed ($($_.Exception.Message)); the media has none, so Office needs internet at install time."
    }
}

# --- 3. placeholders (each file keeps its encoding)
function Set-Tokens([string]$path, [hashtable]$values, [string]$remove) {
    $bytes = [IO.File]::ReadAllBytes($path)
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $text = [Text.Encoding]::UTF8.GetString($bytes, [int]$bom * 3, $bytes.Length - [int]$bom * 3)
    if ($remove) { $text = $text.Replace($remove, '') }
    foreach ($k in $values.Keys) { $text = $text.Replace("{{$k}}", $values[$k]) }
    if ($text -match '\{\{[A-Z_]+\}\}') { throw "Unfilled placeholder $($Matches[0]) in $path" }
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($bom)))
}
$xml = { param($v) [Security.SecurityElement]::Escape([string]$v) }
$ps1 = { param($v) ([string]$v).Replace("'", "''") }          # inside '...'
Set-Tokens "$work\autounattend.xml" @{ PRODUCT_KEY = (& $xml $cfg.ProductKey) }
Set-Tokens "$scripts\SetTimeZone.ps1" @{ TIME_ZONE = ($cfg.TimeZone -replace '[^A-Za-z0-9 ()+\-.]', '') }
Set-Tokens "$scripts\CustomScripts.ps1" @{ WIFI_SSID = (& $ps1 $cfg.WifiSsid); WIFI_PASSWORD = (& $ps1 $cfg.WifiPassword) }
Set-Tokens "$scripts\ApplicationsInstaller.ps1" @{                # remote help: no keys = item hidden
    SUPPORT_SSH_KEYS     = (& $ps1 ((@($cfg.SupportSshKeys) | Where-Object { $_ }) -join ';'))
    SUPPORT_SSH_NETWORKS = (& $ps1 ($cfg.SupportSshNetworks -replace '[^0-9./,:a-fA-F]', '')) }
Set-Tokens "$scripts\Save-BuildLog.ps1" @{                       # build log share: empty = local + USB only
    BUILDLOG_SHARE     = (& $ps1 $cfg.BuildLogShare)
    BUILDLOG_USER      = (& $ps1 $cfg.BuildLogUser)
    BUILDLOG_PASSWORD  = (& $ps1 $cfg.BuildLogPassword)
    BUILDLOG_USB_LABEL = (& $ps1 $cfg.PublishUsbLabel) }
# Chipset installers for the "Intel/AMD chipset drivers" checklist items (not in winget)
# Where to get them (no winget package for either):
#   Intel: https://www.intel.com/content/www/us/en/download/19347/chipset-inf-utility.html
#   AMD:   https://www.amd.com/en/support/downloads/drivers.html/chipsets/am5/x870e.html (any Ryzen board), or
#          https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/ (same AMD-signed file, mirror)
foreach ($c in @(@{ Key = 'IntelChipsetExe'; Dest = 'Drivers\Intel\SetupChipset.exe'; Signer = 'O=Intel Corporation' }, @{ Key = 'AmdChipsetExe'; Dest = 'Drivers\AMD\AMD_Chipset_Software.exe'; Signer = 'O=Advanced Micro Devices' })) {
    if (-not $cfg[$c.Key]) { continue }
    # wildcards allowed: the newest matching file wins, so updating = dropping a new download in
    $src = Get-ChildItem (Get-RepoPath $cfg[$c.Key]) -File -ErrorAction SilentlyContinue |
        Sort-Object { [version]($_.VersionInfo.FileVersion -replace '[^0-9.].*$', '') }, LastWriteTime | Select-Object -Last 1 -ExpandProperty FullName
    if (-not $src) { Write-Warning "$($c.Key) not found: $($cfg[$c.Key]) (item left off the checklist)"; continue }
    if ((Get-Item $src).LastWriteTime -lt (Get-Date).AddYears(-1)) { Write-Warning "$($c.Key): $src is over a year old; a newer one may be out." }
    $sig = Get-AuthenticodeSignature $src
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch [regex]::Escape($c.Signer)) { Write-Warning "$($c.Key) is not validly signed by $($c.Signer): $src (item left off the checklist)"; continue }
    $dst = Join-Path $scripts $c.Dest
    New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
    Copy-Item $src $dst -Force
    Write-Host "$($c.Key): $((Get-Item $dst).VersionInfo.FileVersion) added."
}
$office = "$scripts\Office\office.xml"
if ($cfg.OfficeKey) { Set-Tokens $office @{ OFFICE_KEY = (& $xml $cfg.OfficeKey) } }
else { Set-Tokens $office @{} ' PIDKEY="{{OFFICE_KEY}}"' }
$null = [xml](Get-Content "$work\autounattend.xml" -Raw)
$null = [xml](Get-Content $office -Raw)

# --- 3b. one empty internal disk = no disk page (USB stick and ISO)
# Setup's image (boot.wim index 2) gets autodisk.cmd as its shell: it ignores USB disks
# (the stick itself) and, when exactly one other disk is left and it has no partitions,
# starts Setup with autounattend-wipe-<disk>.xml. Anything else, or any doubt, starts
# Setup with autounattend-run.xml, which stops at the disk page as before.
. (Join-Path $PSScriptRoot 'AnswerFiles.ps1')
$edition = $(if ($cfg.PxeEdition) { $cfg.PxeEdition } else { 'Windows 11 Pro' })
New-RunAnswerFile -Build $work -Path "$work\autounattend-run.xml" -Edition $edition
foreach ($n in 0..3) { New-RunAnswerFile -Build $work -Path "$work\autounattend-wipe-$n.xml" -Edition $edition -WipeDisk $n }
Set-Content "$work\sources\win11-custom.tag" 'Marks the custom build media for autodisk.cmd.' -Encoding ASCII
$mount = Join-Path (Split-Path $outIso) 'bootwim-mount'
if (Test-Path $mount) { dism /English /Unmount-Image /MountDir:$mount /Discard | Out-Null; Remove-Item $mount -Recurse -Force }
New-Item -ItemType Directory -Force $mount | Out-Null
dism /English /Mount-Image /ImageFile:"$work\sources\boot.wim" /Index:2 /MountDir:$mount | Out-Null
if ($LASTEXITCODE) { throw "boot.wim mount failed $LASTEXITCODE" }
try {
    $sys = "$mount\Windows\System32"
    Set-Content -LiteralPath "$sys\winpeshl.ini" -Encoding ASCII -Value @(
        '[LaunchApps]', '%SYSTEMROOT%\System32\wpeinit.exe', '%SYSTEMROOT%\System32\cmd.exe, /c %SYSTEMROOT%\System32\autodisk.cmd')
    Set-Content -LiteralPath "$sys\autodisk.cmd" -Encoding ASCII -Value @'
@echo off
setlocal enabledelayedexpansion
title Windows 11 install (custom build)
set MEDIA=
for %%d in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%d:\sources\win11-custom.tag set MEDIA=%%d:
if not defined MEDIA goto plain
set UA=!MEDIA!\autounattend-run.xml
set COUNT=0
set TARGET=
for /l %%n in (0,1,7) do call :disk %%n
if not "!COUNT!"=="1" goto run
if !TARGET! gtr 3 goto run
(echo select disk !TARGET!& echo list partition)> X:\ad-p.txt
diskpart /s X:\ad-p.txt > X:\ad-p-out.txt
find "There are no partitions" X:\ad-p-out.txt >nul && set UA=!MEDIA!\autounattend-wipe-!TARGET!.xml
:run
echo.
echo   Internal disks found: !COUNT!
if "!UA:wipe=!"=="!UA!" (echo   Setup will stop at the disk page so you can choose.) else (echo   One empty disk ^(disk !TARGET!^): it will be partitioned and installed automatically.)
echo.
X:\sources\setup.exe /unattend:!UA!
goto :eof

:plain
rem not our media (or not found): normal Setup, which finds autounattend.xml itself
X:\sources\setup.exe
goto :eof

:disk
(echo select disk %1& echo detail disk)> X:\ad-d.txt
diskpart /s X:\ad-d.txt > X:\ad-d-out.txt
find "Disk %1 is now the selected disk" X:\ad-d-out.txt >nul || exit /b
find /i "USB" X:\ad-d-out.txt >nul && exit /b
set /a COUNT+=1
set TARGET=%1
exit /b
'@
} catch { dism /English /Unmount-Image /MountDir:$mount /Discard | Out-Null; throw }
dism /English /Unmount-Image /MountDir:$mount /Commit | Out-Null
if ($LASTEXITCODE) { throw "boot.wim unmount failed $LASTEXITCODE" }
Remove-Item $mount -Recurse -Force

# --- 4. bootable ISO (BIOS + UEFI)
& $oscdimg -m -o -u2 "-bootdata:2#p0,e,b$work\boot\etfsboot.com#pEF,e,b$work\efi\microsoft\boot\efisys.bin" $work $outIso
if ($LASTEXITCODE -ne 0) { throw "oscdimg failed: $LASTEXITCODE (exit 1 often means a VM still has the old ISO attached)" }
Get-Item $outIso | Select-Object FullName, Length, LastWriteTime
