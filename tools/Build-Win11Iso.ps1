<#
  Build-Win11Iso.ps1 - makes the custom Windows 11 ISO.

  1. Copies a stock Microsoft ISO into WorkFolder (fresh every time).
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
#          https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/ (same AMD-signed file, often newer)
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

# --- 4. bootable ISO (BIOS + UEFI)
& $oscdimg -m -o -u2 "-bootdata:2#p0,e,b$work\boot\etfsboot.com#pEF,e,b$work\efi\microsoft\boot\efisys.bin" $work $outIso
if ($LASTEXITCODE -ne 0) { throw "oscdimg failed: $LASTEXITCODE (exit 1 often means a VM still has the old ISO attached)" }
Get-Item $outIso | Select-Object FullName, Length, LastWriteTime
