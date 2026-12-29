<#
.SYNOPSIS
  Downloads this month's Windows cumulative update and .NET cumulative update from the
  Microsoft Update Catalog, for Build-Win11Iso.ps1 to build into the image.

.DESCRIPTION
  Searches the catalog for the newest non-preview
    "<yyyy-MM> Cumulative Update for Windows 11, version <Version> for x64-based Systems"
    "<yyyy-MM> Cumulative Update for .NET Framework ... for Windows 11, version <Version> for x64"
  and downloads every file each one lists into UpdatesFolder (default: updates\ in the repo,
  git-ignored). Newer Windows updates come as two or more files (a "checkpoint" update plus
  the month's own); DISM puts them in order when they're in one folder, so all are kept.
  Each file's name ends in its SHA-1, which is checked after the download.
  Files that are no longer current are deleted, so the folder always holds just one set.

  Prints a one-line summary per update and writes updates\current.txt (the update titles),
  which Build-Win11Iso.ps1 uses to tell whether its cached updated image is still current.

.EXAMPLE
  .\Get-WindowsUpdates.ps1                  # version from settings (UpdateVersion), else 26H2
  .\Get-WindowsUpdates.ps1 -Version 25H2
#>
param(
    [string]$Version,
    [string]$Folder
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'     # Invoke-WebRequest is many times slower with the progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$repo = Split-Path $PSScriptRoot -Parent
$settingsFile = Join-Path $repo 'settings.local.psd1'
$cfg = if (Test-Path $settingsFile) { Import-PowerShellDataFile $settingsFile } else { @{} }
if (-not $Version) { $Version = if ($cfg.UpdateVersion) { $cfg.UpdateVersion } else { '26H2' } }
if (-not $Folder)  { $Folder  = if ($cfg.UpdatesFolder) { $cfg.UpdatesFolder } else { 'updates' } }
if (-not [IO.Path]::IsPathRooted($Folder)) { $Folder = Join-Path $repo $Folder }
New-Item -ItemType Directory -Force $Folder | Out-Null

$catalog = 'https://www.catalog.update.microsoft.com'

function Find-Update([string]$query, [string]$titlePattern) {
    $r = Invoke-WebRequest -UseBasicParsing -Uri "$catalog/Search.aspx?q=$([uri]::EscapeDataString($query))"
    $found = foreach ($m in [regex]::Matches($r.Content, '<tr id="([0-9a-f-]{36})_R\d+".*?</tr>', 'Singleline')) {
        $title = ([regex]::Match($m.Value, "_link['""][^>]*>\s*(.*?)\s*</a>", 'Singleline').Groups[1].Value -replace '\s+', ' ').Trim()
        $cells = @([regex]::Matches($m.Value, '<td[^>]*>\s*(.*?)\s*</td>', 'Singleline') | ForEach-Object { ($_.Groups[1].Value -replace '<[^>]+>', '' -replace '\s+', ' ').Trim() })
        $date = [datetime]::MinValue
        [void][datetime]::TryParse($cells[4], [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$date)
        if ($title -match $titlePattern -and $title -notmatch 'Preview|Dynamic|arm64|Server') {
            [pscustomobject]@{ Id = $m.Groups[1].Value; Title = $title; Date = $date }
        }
    }
    $found | Sort-Object Date -Descending | Select-Object -First 1
}

function Get-DownloadUrls([string]$id) {
    $json = "[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$id`",`"updateID`":`"$id`"}]"
    $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$catalog/DownloadDialog.aspx" -ContentType 'application/x-www-form-urlencoded' -Body "updateIDs=$([uri]::EscapeDataString($json))"
    @([regex]::Matches($r.Content, "downloadInformation\[\d+\]\.files\[\d+\]\.url\s*=\s*'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
}

$v = [regex]::Escape($Version)
$wanted = @(
    @{ Query = "Cumulative Update for Windows 11 Version $Version x64"; Pattern = "^\d{4}-\d{2} Cumulative Update for Windows 11, version $v for x64-based Systems" }
    @{ Query = "Cumulative Update for .NET Framework Windows 11 Version $Version x64"; Pattern = "^\d{4}-\d{2} Cumulative Update for \.NET Framework .* for Windows 11, version $v for x64" }
)
$titles = @(); $keep = @()
foreach ($w in $wanted) {
    $u = Find-Update $w.Query $w.Pattern
    if (-not $u) { throw "No update found in the catalog for: $($w.Query)" }
    $urls = Get-DownloadUrls $u.Id
    if (-not $urls) { throw "The catalog gave no download for: $($u.Title)" }
    foreach ($url in $urls) {
        $name = Split-Path ([uri]$url).AbsolutePath -Leaf
        $dest = Join-Path $Folder $name
        $sha1 = if ($name -match '_([0-9a-f]{40})\.msu$') { $Matches[1] } else { $null }
        $good = (Test-Path $dest) -and (-not $sha1 -or (Get-FileHash $dest -Algorithm SHA1).Hash -eq $sha1)
        if (-not $good) {
            Write-Host "  downloading $name ..."
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile "$dest.part"
            if ($sha1 -and (Get-FileHash "$dest.part" -Algorithm SHA1).Hash -ne $sha1) { Remove-Item "$dest.part" -Force; throw "Checksum doesn't match for $name" }
            Move-Item "$dest.part" $dest -Force
        }
        $keep += $name
    }
    $titles += $u.Title
    Write-Host "$($u.Title): $($urls.Count) file(s)"
}

# only the current set stays
Get-ChildItem $Folder -File | Where-Object { $_.Name -notin $keep -and $_.Name -ne 'current.txt' } | Remove-Item -Force
[IO.File]::WriteAllLines((Join-Path $Folder 'current.txt'), [string[]]$titles)
