# =====================================================================
# InstallOffice.ps1
# Installs Office 2024 with the Office Deployment Tool and Office\office.xml.
#
# 2026-12 fix: setup.exe fails with "We couldn't find the specified
# configuration file" (0-2048) whenever it has to elevate itself, even
# though the file is there. It is now always started elevated, gets a
# plain copy of the config in its own folder, its exit code is checked,
# and the newest Office Deployment Tool is used when it can be downloaded.
# =====================================================================

$LogFileName = "$env:TEMP\InstallOffice.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$ts] $Message"
    Add-Content -Path $LogFileName -Value "[$ts] $Message" -Force
}

# The product this build installs, as listed in office.xml
$ProductId = "ProPlus2024Volume"

function Get-InstalledOfficeProducts {
    $c2r = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration" -ErrorAction SilentlyContinue
    if ($c2r -and $c2r.ProductReleaseIds) { return $c2r.ProductReleaseIds -split ',' }
    return @()
}

$sourceDir = Join-Path $PSScriptRoot "Office"
$xmlSource = Join-Path $sourceDir "office.xml"
if (-not (Test-Path $xmlSource)) { Log-Event "ERROR: office.xml not found at $xmlSource"; exit 1 }

if ((Get-InstalledOfficeProducts) -contains $ProductId) {
    Log-Event "$ProductId is already installed. Skipping."
    exit 0
}

# Work in a plain folder so setup.exe and its config sit side by side
$work = Join-Path $env:ProgramData "OfficeSetup"
New-Item -ItemType Directory -Force -Path $work | Out-Null
Copy-Item $xmlSource (Join-Path $work "office.xml") -Force
$setupExe = Join-Path $work "setup.exe"

try {
    Log-Event "Downloading the current Office Deployment Tool..."
    Invoke-WebRequest -Uri "https://officecdn.microsoft.com/pr/wsus/setup.exe" -OutFile $setupExe -UseBasicParsing
    $sig = Get-AuthenticodeSignature $setupExe
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "setup.exe signature is not a valid Microsoft signature ($($sig.Status))" }
} catch {
    Log-Event "Could not get the current tool ($($_.Exception.Message)); using the copy on the install media."
    Copy-Item (Join-Path $sourceDir "setup.exe") $setupExe -Force
}
Log-Event "Office Deployment Tool version $((Get-Item $setupExe).VersionInfo.FileVersion)"

Log-Event "Installing Office (this takes 10-20 minutes)..."
try {
    $p = Start-Process -FilePath $setupExe -ArgumentList "/configure `"$work\office.xml`"" -WorkingDirectory $work -Verb RunAs -Wait -PassThru
    Log-Event "Office setup exited with code $($p.ExitCode)."
} catch {
    Log-Event "ERROR starting Office setup: $($_.Exception.Message)"
    exit 1
}

# setup.exe can return before Click-to-Run has finished registering the product
for ($i = 0; $i -lt 12 -and -not ((Get-InstalledOfficeProducts) -contains $ProductId); $i++) { Start-Sleep -Seconds 10 }

if ((Get-InstalledOfficeProducts) -contains $ProductId) {
    Log-Event "Office installation verified ($ProductId)."

    # Outlook: Google sign-in page has Allow/Deny greyed out unless Outlook's embedded
    # browser runs in IE11 mode.
    try {
        $fc = "HKLM:\SOFTWARE\Microsoft\Internet Explorer\Main\FeatureControl\FEATURE_BROWSER_EMULATION"
        New-Item -Path $fc -Force | Out-Null
        New-ItemProperty -Path $fc -Name "OUTLOOK.EXE" -Value 0x2af8 -PropertyType DWord -Force | Out-Null
        Log-Event "Outlook Google sign-in fix applied."
    } catch { Log-Event "WARNING: Outlook Google sign-in fix not applied: $($_.Exception.Message)" }

    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    exit 0
}

Log-Event "ERROR: Office did not install (setup exit code $($p.ExitCode)). Office's own log is in $env:TEMP (the newest $env:COMPUTERNAME-*.log)."
exit 1
