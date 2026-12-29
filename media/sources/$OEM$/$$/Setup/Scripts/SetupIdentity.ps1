# =====================================================================
# SetupIdentity.ps1
# Runs first in specialize: asks for the PC name and the username.
#
# The account goes into the oobeSystem pass of Setup's cached answer file
# (C:\Windows\Panther\unattend.xml): Windows creates it as a local
# administrator with no password, signs in to it once by itself and skips
# its own account pages. So after these questions and the app checklist
# nobody is needed until "Build complete". A password (for Remote Desktop)
# is set at first logon by the "Remote Desktop + shadow" item; it is never
# written to the answer file.
#
# Leave the username empty to get Windows' own account pages instead.
# =====================================================================

$LogFileName = "$env:TEMP\SetupIdentity.log"
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
function Log-Event {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $msg = "[$ts] $Message"
    Write-Host $msg
    Add-Content -Path $LogFileName -Value $msg
}

Log-Event "Starting SetupIdentity.ps1..."

# --- PC name (applied from ComputerName.txt by DefaultSettings.ps1)
do {
    $ComputerName = (Read-Host "Enter computer name").Trim()
} until ($ComputerName -and $ComputerName.Length -ge 1)
Log-Event "Computer name entered: $ComputerName"
Set-Content -Path "C:\Windows\Setup\Scripts\ComputerName.txt" -Value $ComputerName

# --- Username: letters, digits, space, dot, dash, underscore; up to 20; not the PC name
$Username = $null
while ($true) {
    $u = (Read-Host "Enter the username for this PC (Enter alone = ask on Windows' account page)").Trim()
    if (-not $u) { break }
    if ($u.Length -gt 20)                  { Write-Host "  Up to 20 characters, please." -ForegroundColor Yellow; continue }
    if ($u -notmatch '^[A-Za-z0-9 ._-]+$') { Write-Host "  Letters, digits, spaces, dots, dashes and underscores only." -ForegroundColor Yellow; continue }
    if ($u.EndsWith('.'))                  { Write-Host "  It can't end with a dot." -ForegroundColor Yellow; continue }
    if ($u -ieq $ComputerName)             { Write-Host "  It can't be the same as the PC name." -ForegroundColor Yellow; continue }
    if ($u -in 'Administrator', 'Guest', 'DefaultAccount', 'WDAGUtilityAccount', 'defaultuser0') { Write-Host "  That name is taken by Windows." -ForegroundColor Yellow; continue }
    $Username = $u; break
}

if (-not $Username) {
    Log-Event "No username given: Windows' account pages will ask."
    Log-Event "SetupIdentity.ps1 completed."
    exit 0
}
Log-Event "Username entered: $Username"
Set-Content -Path "C:\Windows\Setup\Scripts\Username.txt" -Value $Username

# --- Add the account to the oobeSystem pass of the cached answer file
$panther = "C:\Windows\Panther\unattend.xml"
try {
    if (-not (Test-Path $panther)) { throw "$panther not found" }
    Copy-Item $panther "$panther.before-account" -Force
    $x = New-Object Xml.XmlDocument
    $x.PreserveWhitespace = $true
    $x.Load($panther)
    $ns  = 'urn:schemas-microsoft-com:unattend'
    $wcm = 'http://schemas.microsoft.com/WMIConfig/2002/State'
    $nsm = New-Object Xml.XmlNamespaceManager $x.NameTable
    $nsm.AddNamespace('u', $ns)
    $shell = $x.SelectSingleNode("//u:settings[@pass='oobeSystem']/u:component[@name='Microsoft-Windows-Shell-Setup']", $nsm)
    if (-not $shell) { throw "no oobeSystem Shell-Setup component in $panther" }

    function Add-El($parent, [string]$name, $text) {
        $e = $x.CreateElement($name, $ns)
        if ($null -ne $text) { $e.InnerText = [string]$text }
        [void]$parent.AppendChild($e)
        return $e
    }
    foreach ($old in @($shell.SelectNodes('u:UserAccounts|u:AutoLogon', $nsm))) { [void]$shell.RemoveChild($old) }

    # UserAccounts / LocalAccounts / LocalAccount, no password
    $ua  = Add-El $shell 'UserAccounts' $null
    $las = Add-El $ua 'LocalAccounts' $null
    $la  = Add-El $las 'LocalAccount' $null
    $a = $x.CreateAttribute('wcm', 'action', $wcm); $a.Value = 'add'; [void]$la.Attributes.Append($a)
    $pw = Add-El $la 'Password' $null
    [void](Add-El $pw 'Value' '')
    [void](Add-El $pw 'PlainText' 'true')
    [void](Add-El $la 'DisplayName' $Username)
    [void](Add-El $la 'Group' 'Administrators')
    [void](Add-El $la 'Name' $Username)

    # Sign in once by itself, so the build (FirstLogonCommands) starts without anyone
    $al  = Add-El $shell 'AutoLogon' $null
    $apw = Add-El $al 'Password' $null
    [void](Add-El $apw 'Value' '')
    [void](Add-El $apw 'PlainText' 'true')
    [void](Add-El $al 'Enabled' 'true')
    [void](Add-El $al 'LogonCount' '1')
    [void](Add-El $al 'Username' $Username)

    # Skip Windows' account pages
    $oobe = $shell.SelectSingleNode('u:OOBE', $nsm)
    if (-not $oobe) { $oobe = Add-El $shell 'OOBE' $null }
    $h = $oobe.SelectSingleNode('u:HideLocalAccountScreen', $nsm)
    if (-not $h) { $h = Add-El $oobe 'HideLocalAccountScreen' $null }
    $h.InnerText = 'true'

    $x.Save($panther)
    $check = New-Object Xml.XmlDocument; $check.Load($panther)      # must still parse
    Log-Event "Account '$Username' added to $panther; Windows' account pages will be skipped."
} catch {
    Log-Event "WARNING: could not add the account to the answer file ($($_.Exception.Message)); Windows' account pages will ask."
    if (Test-Path "$panther.before-account") { Copy-Item "$panther.before-account" $panther -Force }
}

Log-Event "SetupIdentity.ps1 completed."
