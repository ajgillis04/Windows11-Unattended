<#
.SYNOPSIS
  Copies a new build to everywhere it's kept: the USB stick, a NAS folder and
  the network-install (PXE) server. Only files that changed are copied.

.DESCRIPTION
  Run elevated on the build machine after Build-Win11Iso.ps1. Targets come
  from settings.local.psd1 (see settings.example.psd1); any that aren't set
  are skipped.

    Usb  the FAT32 partition with this volume label. The build is mirrored to it
         and install.wim is split into install*.swm (FAT32 can't hold a file over
         4 GB); the split is skipped when install.wim hasn't changed.
    Nas  over SSH: the ISO into IsoFolder (copied as .new, checked, then swapped in)
         and the unpacked build into Extracted.
    Pxe  over SSH: runs Build-PxeFiles.ps1, then syncs the boot files into Tftp and
         the build plus its answer files into Share, and fixes permissions.

  Files are compared by MD5 on both ends; new and changed files are sent with sftp,
  and files that are gone from the build are deleted on the target.

.EXAMPLE
  .\Publish-Build.ps1                 # every configured target
  .\Publish-Build.ps1 -Target Nas     # just one
  .\Publish-Build.ps1 -WhatIf         # show what would change, change nothing
#>
param(
    [string[]]$Target = @('Usb', 'Nas', 'Pxe'),
    [switch]$SkipPxeBuild,
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
# "Usb,Nas" arrives as one string under powershell -File, so split it here
$Target = @($Target | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })
foreach ($x in $Target) { if ($x -notin 'Usb', 'Nas', 'Pxe') { throw "Unknown target '$x' (use Usb, Nas, Pxe)." } }
$repo = Split-Path $PSScriptRoot
$settingsFile = Join-Path $repo 'settings.local.psd1'
if (-not (Test-Path $settingsFile)) { throw "No settings.local.psd1 (copy settings.example.psd1 and fill it in)." }
$cfg = Import-PowerShellDataFile $settingsFile
function Get-RepoPath([string]$p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $repo $p } }
function Expand-Home([string]$p) { if ($p -like '~*') { Join-Path $env:USERPROFILE $p.Substring(1).TrimStart('\', '/') } else { $p } }

$work   = Get-RepoPath $cfg.WorkFolder
$outIso = Get-RepoPath $cfg.OutputIso
if (-not (Test-Path "$work\sources\install.wim")) { throw "No build at $work (run Build-Win11Iso.ps1 first)." }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }

# ---------------------------------------------------------------------
# Hash lists: relative path (forward slashes) -> md5
# ---------------------------------------------------------------------
function Get-LocalFiles([string]$root, [string[]]$exclude = @()) {
    $map = @{}
    Get-ChildItem -LiteralPath $root -Recurse -File -Force | Where-Object { $exclude -notcontains $_.Name } | ForEach-Object {
        $map[$_.FullName.Substring($root.Length).TrimStart('\').Replace('\', '/')] = $_.FullName
    }
    $map
}
function Get-LocalHashes([hashtable]$files) {
    $h = @{}
    foreach ($k in $files.Keys) { $h[$k] = (Get-FileHash -LiteralPath $files[$k] -Algorithm MD5).Hash.ToLower() }
    $h
}

function Test-SafePath([string]$p) { if ($p -match "['`r`n]") { throw "Path can't contain quotes or line breaks: $p" } }

# ssh.exe and sftp.exe run with stdout and stderr going to files and a plain WaitForExit:
# capturing their output directly, or Start-Process -Wait, hung when this script itself
# ran over SSH (tested 2026-12-12). Returns @{ Code; Out; Err }.
function Start-Native([string]$exe, [string[]]$arguments, [int]$timeoutMinutes = 240) {
    $o = [IO.Path]::GetTempFileName(); $e = [IO.Path]::GetTempFileName()
    try {
        $p = Start-Process $exe -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e -ArgumentList $arguments
        $null = $p.Handle   # keeps the exit code readable after the process ends
        if (-not $p.WaitForExit($timeoutMinutes * 60000)) { $p.Kill(); throw "$exe timed out after $timeoutMinutes minutes" }
        @{ Code = $p.ExitCode; Out = @(Get-Content -LiteralPath $o); Err = @(Get-Content -LiteralPath $e) }
    } finally { Remove-Item -LiteralPath $o, $e -Force -ErrorAction SilentlyContinue }
}
function Invoke-Remote($t, [string]$command) {
    # -n: don't read stdin. $command must not contain double quotes.
    $r = Start-Native 'ssh.exe' @('-n', '-i', "`"$(Expand-Home $t.Key)`"", '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', $t.Ssh, "`"$command`"") 30
    if ($r.Code -ne 0) { throw "ssh $($t.Ssh) failed ($($r.Code)): $command $($r.Err -join ' ')" }
    $r.Out
}
function Invoke-Sftp($t, [string]$batchFile) {
    # "remote mkdir ...: Failure" for folders that already exist is expected (the batch uses -mkdir)
    $r = Start-Native 'sftp.exe' @('-q', '-i', "`"$(Expand-Home $t.Key)`"", '-o', 'BatchMode=yes', '-b', "`"$batchFile`"", $t.Ssh)
    $r.Err | Where-Object { $_ -and $_ -notmatch 'remote mkdir .*: Failure' } | ForEach-Object { Say "    sftp: $_" Yellow }
    return $r.Code
}
function Get-RemoteHashes($t, [string]$dir, [string[]]$exclude = @()) {
    Test-SafePath $dir
    # no double quotes in the command: Windows PowerShell 5.1 mangles them for native programs
    $lines = Invoke-Remote $t "mkdir -p '$dir' && cd '$dir' && find . -type f -exec md5sum {} \;"
    $h = @{}
    foreach ($l in $lines) {
        if ($l -match '^([0-9a-f]{32})\s+\*?\./(.+)$') {
            # skip the NAS's own folders (.@__thumb, @Recycle, @Recently-Snapshot)
            if ($Matches[2] -match '(^|/)\.?@') { continue }
            if ($exclude -notcontains (Split-Path $Matches[2] -Leaf)) { $h[$Matches[2]] = $Matches[1] }
        }
    }
    $h
}

# Send new/changed files and delete extras in one sftp session
function Sync-Remote($t, [string]$name, [hashtable]$files, [string]$dir, [string[]]$keep = @()) {
    Say "  ${name}: comparing $($files.Count) files with $($t.Ssh):$dir ..."
    $local  = Get-LocalHashes $files
    $remote = Get-RemoteHashes $t $dir $keep
    $send   = @($local.Keys | Where-Object { $remote[$_] -ne $local[$_] } | Sort-Object)
    $delete = @($remote.Keys | Where-Object { -not $local.ContainsKey($_) } | Sort-Object)
    Say "  ${name}: $($send.Count) to send, $($delete.Count) to delete, $($local.Count - $send.Count) already the same."
    $send   | Select-Object -First 15 | ForEach-Object { Say "    + $_" }
    $delete | Select-Object -First 15 | ForEach-Object { Say "    - $_" }
    if ($WhatIf -or ($send.Count + $delete.Count) -eq 0) { return ($send.Count + $delete.Count) }

    $batch = New-Object System.Collections.Generic.List[string]
    $dirs = $send | ForEach-Object { $d = Split-Path $_ -Parent; while ($d) { $d.Replace('\', '/'); $d = Split-Path $d -Parent } } | Sort-Object -Unique | Sort-Object { $_.Split('/').Count }
    foreach ($d in $dirs)   { $batch.Add("-mkdir `"$dir/$d`"") }
    foreach ($f in $send)   { $batch.Add("put `"$($files[$f].Replace('\', '/'))`" `"$dir/$f`"") }
    foreach ($f in $delete) { $batch.Add("rm `"$dir/$f`"") }
    $bf = Join-Path $env:TEMP "publish-$name.sftp"
    [IO.File]::WriteAllLines($bf, $batch)
    $code = Invoke-Sftp $t $bf
    Remove-Item $bf -Force
    if ($code -ne 0) { throw "sftp to $($t.Ssh) failed ($code)" }

    $check = Get-RemoteHashes $t $dir $keep
    $bad = @($local.Keys | Where-Object { $check[$_] -ne $local[$_] }) + @($check.Keys | Where-Object { -not $local.ContainsKey($_) })
    if ($bad.Count) { throw "${name}: $($bad.Count) file(s) still differ after the copy, e.g. $($bad[0])" }
    Say "  ${name}: done, every file checked." Green
    return ($send.Count + $delete.Count)
}

# =====================================================================
# USB
# =====================================================================
if ($Target -contains 'Usb' -and $cfg.PublishUsbLabel) {
    Say "USB (label $($cfg.PublishUsbLabel))" Cyan
    $vol = Get-Volume | Where-Object { $_.FileSystemLabel -eq $cfg.PublishUsbLabel -and $_.DriveLetter } | Select-Object -First 1
    if (-not $vol) {
        Say "  No drive labelled $($cfg.PublishUsbLabel) is plugged in; skipped." Yellow
    } elseif (-not $isAdmin) {
        Say "  Needs an elevated PowerShell (DISM splits the image); skipped." Yellow
    } else {
        $usb = "$($vol.DriveLetter):\"
        $wimHash = (Get-FileHash "$work\sources\install.wim" -Algorithm MD5).Hash.ToLower()
        $stamp = "$usb\sources\install.wim.md5"
        $split = -not ((Test-Path $stamp) -and (Get-Content $stamp -Raw).Trim() -eq $wimHash -and (Test-Path "$usb\sources\install.swm"))
        if ($WhatIf) {
            robocopy $work $usb /MIR /L /XF install.wim install*.swm install.wim.md5 /XD "System Volume Information" BuildLogs /NDL /NJH /NJS /NP | Where-Object { $_.Trim() } | Select-Object -First 15 | ForEach-Object { Say "    $($_.Trim())" }
            Say "  install.wim split: $(if ($split) { 'needed' } else { 'not needed, unchanged' })"
        } else {
            attrib -r "$usb*" /s /d 2>$null | Out-Null
            robocopy $work $usb /MIR /XF install.wim install*.swm install.wim.md5 /XD "System Volume Information" BuildLogs /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "robocopy to $usb failed: $LASTEXITCODE" }
            if ($split) {
                Say "  Splitting install.wim for FAT32 (about 10 minutes)..."
                Remove-Item "$usb\sources\install*.swm", $stamp -Force -ErrorAction SilentlyContinue
                dism /English /Split-Image /ImageFile:"$work\sources\install.wim" /SWMFile:"$usb\sources\install.swm" /FileSize:3800 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "DISM split failed: $LASTEXITCODE" }
                Set-Content -Path $stamp -Value $wimHash -Encoding ASCII
            } else { Say "  install.wim unchanged, split skipped." }
            Say "  USB done ($usb)." Green
        }
    }
}

# =====================================================================
# NAS
# =====================================================================
if ($Target -contains 'Nas' -and $cfg.PublishNas) {
    $t = $cfg.PublishNas
    Say "NAS ($($t.Ssh))" Cyan
    if ($t.Extracted) { [void](Sync-Remote $t 'Extracted' (Get-LocalFiles $work) $t.Extracted) }
    if ($t.IsoFolder -and (Test-Path $outIso)) {
        Test-SafePath $t.IsoFolder
        $isoName = Split-Path $outIso -Leaf
        $dest = "$($t.IsoFolder)/$isoName"
        $want = (Get-FileHash $outIso -Algorithm MD5).Hash.ToLower()
        $have = "$(Invoke-Remote $t "md5sum '$dest' 2>/dev/null || true")".Split(' ')[0]
        if ($have -eq $want) {
            Say "  ISO: $isoName already the same."
        } elseif ($WhatIf) {
            Say "  ISO: $isoName would be replaced."
        } else {
            Say "  ISO: sending $isoName ($([math]::Round((Get-Item $outIso).Length / 1GB, 1)) GB)..."
            $bf = Join-Path $env:TEMP "publish-iso.sftp"
            [IO.File]::WriteAllLines($bf, @("put `"$($outIso.Replace('\', '/'))`" `"$dest.new`""))
            $code = Invoke-Sftp $t $bf; Remove-Item $bf -Force
            if ($code -ne 0) { throw "sftp of the ISO failed ($code)" }
            $got = "$(Invoke-Remote $t "md5sum '$dest.new'")".Split(' ')[0]
            if ($got -ne $want) { [void](Invoke-Remote $t "rm -f '$dest.new'"); throw "ISO checksum on the NAS doesn't match; the old ISO was left in place." }
            [void](Invoke-Remote $t "chmod 664 '$dest.new' && mv -f '$dest.new' '$dest'")
            Say "  ISO: replaced and checked." Green
        }
    }
}

# =====================================================================
# PXE (network install)
# =====================================================================
if ($Target -contains 'Pxe' -and $cfg.PublishPxe) {
    $t = $cfg.PublishPxe
    Say "PXE ($($t.Ssh))" Cyan
    $pxeOut = Get-RepoPath 'build\pxe'
    if (-not $SkipPxeBuild -and -not $WhatIf) {
        if (-not $isAdmin) { throw "PXE needs an elevated PowerShell (Build-PxeFiles.ps1 uses DISM)." }
        Say "  Building the network boot files (Build-PxeFiles.ps1)..."
        & (Join-Path $PSScriptRoot 'Build-PxeFiles.ps1') | Out-Null
    }
    if (-not (Test-Path "$pxeOut\tftp\sources\boot.wim")) { throw "No network boot files in $pxeOut (run without -SkipPxeBuild)." }

    $share = Get-LocalFiles $work
    foreach ($ua in 'autounattend-pxe.xml', 'autounattend-wipe.xml') { $share[$ua] = Join-Path $pxeOut $ua }
    $n  = Sync-Remote $t 'Tftp'  (Get-LocalFiles "$pxeOut\tftp") $t.Tftp
    $n += Sync-Remote $t 'Share' $share $t.Share
    if (-not $WhatIf) {   # every run, so an interrupted copy still ends with the right permissions
        Test-SafePath $t.Tftp; Test-SafePath $t.Share
        # tftp is read by the dnsmasq container; the share only by its Samba user's group.
        # Files sftp creates get the SSH user's own group, so give everything the share
        # folder's group first (the SSH user must be in it), and keep setgid on folders so
        # new files inherit it. Without this, new files were unreadable over SMB and Setup
        # stopped with 0x80070005 "cannot copy files" (2026-12-29).
        [void](Invoke-Remote $t "chmod -R a+rX '$($t.Tftp)' && chgrp -R --reference='$($t.Share)' '$($t.Share)' && chmod -R u=rwX,g=rX,o= '$($t.Share)' && find '$($t.Share)' -type d -exec chmod g+s {} +")
        Say "  Permissions set." Green
    }
}

Say "Publish finished$(if ($WhatIf) { ' (WhatIf: nothing was changed)' })." Cyan
