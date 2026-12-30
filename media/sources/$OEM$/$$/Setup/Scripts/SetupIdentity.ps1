# =====================================================================
# SetupIdentity.ps1
# Runs first in specialize: asks for the PC name and the username, and has
# Windows create that account in OOBE (a local administrator, no password,
# signed in to once by itself) through C:\Windows\Panther\Unattend\unattend.xml.
# After these questions and the app checklist nobody is needed until
# "Build complete". A password (for Remote Desktop) is set at first logon by
# the "Remote Desktop + shadow" item.
#
# Tested in a VM 2026-12-28:
#  - Editing C:\Windows\Panther\unattend.xml here does nothing: Setup rewrites it from
#    memory at the end of specialize.
#  - Creating the account here with New-LocalUser isn't enough: OOBE still decides it needs
#    an account, signs in as defaultuser0 to ask for one, and with the account page hidden
#    it sits on "Just a moment..." for ever (the UnattendCreatedUser flag doesn't change that).
#  - Panther\Unattend\unattend.xml comes before Panther\unattend.xml in Setup's search
#    order, Setup leaves it alone, and OOBE uses it.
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

# Bring this console to the front and keep it there: during specialize the "Getting ready"
# screen can cover it, and the build then waits unseen at the name prompt (seen 2026-12-29).
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class IdentityFocus {
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public static void Force() {
        IntPtr h = GetConsoleWindow(); if (h == IntPtr.Zero) return;
        uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero), me = GetCurrentThreadId();
        bool att = fg != me && AttachThreadInput(me, fg, true);
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);   // an Alt tap lifts the foreground lock
        ShowWindow(h, 5);
        SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0003);                          // HWND_TOPMOST, no move/size
        SetForegroundWindow(h);
        if (att) AttachThreadInput(me, fg, false);
    }
}
'@
    [IdentityFocus]::Force()
} catch { Log-Event "Couldn't bring the window to the front: $($_.Exception.Message)" }

# --- PC name (applied from ComputerName.txt by DefaultSettings.ps1)
do {
    $ComputerName = (Read-Host "Enter computer name").Trim()
} until ($ComputerName -and $ComputerName.Length -ge 1)
Log-Event "Computer name entered: $ComputerName"
Set-Content -Path "C:\Windows\Setup\Scripts\ComputerName.txt" -Value $ComputerName

# --- Username: required (Windows' account page is hidden, so the account comes from here)
function Test-UserName([string]$u) {
    if (-not $u)                          { return "A username is needed." }
    if ($u.Length -gt 20)                 { return "Up to 20 characters, please." }
    if ($u -notmatch '^[A-Za-z0-9 ._-]+$') { return "Letters, digits, spaces, dots, dashes and underscores only." }
    if ($u.EndsWith('.'))                 { return "It can't end with a dot." }
    if ($u -ieq $ComputerName)            { return "It can't be the same as the PC name." }
    if ($u -in 'Administrator', 'Guest', 'DefaultAccount', 'WDAGUtilityAccount', 'defaultuser0') { return "That name is taken by Windows." }
    return $null
}

do {
    $Username = (Read-Host "Enter the username for this PC").Trim()
    $why = Test-UserName $Username
    if ($why) { Write-Host "  $why" -ForegroundColor Yellow }
} while ($why)
Log-Event "Username entered: $Username"
Set-Content -Path "C:\Windows\Setup\Scripts\Username.txt" -Value $Username

# --- Answer file for OOBE: the account, one automatic sign-in, and no account page.
# If this fails, OOBE uses the media's answer file, which shows the account page (no hang).
try {
    $src = 'C:\Windows\Panther\unattend.xml'
    [xml]$doc = Get-Content $src -Raw -ErrorAction Stop
    $ns  = 'urn:schemas-microsoft-com:unattend'
    $wcm = 'http://schemas.microsoft.com/WMIConfig/2002/State'
    $nm  = New-Object System.Xml.XmlNamespaceManager($doc.NameTable); $nm.AddNamespace('u', $ns)
    # keep only the oobeSystem pass
    foreach ($pass in @($doc.SelectNodes("/u:unattend/u:settings[@pass!='oobeSystem']", $nm))) { [void]$pass.ParentNode.RemoveChild($pass) }
    $oobePass = $doc.SelectSingleNode("/u:unattend/u:settings[@pass='oobeSystem']", $nm)
    if (-not $oobePass) { throw "no oobeSystem pass in $src" }
    $oobePass.RemoveAttribute('wasPassProcessed')
    $shell = $oobePass.SelectSingleNode("u:component[@name='Microsoft-Windows-Shell-Setup']", $nm)
    if (-not $shell) { throw "no Shell-Setup component in the oobeSystem pass" }
    foreach ($old in @($shell.SelectNodes('u:UserAccounts|u:AutoLogon', $nm))) { [void]$shell.RemoveChild($old) }

    function New-El([string]$name, [string]$text) {
        $e = $doc.CreateElement($name, $ns); if ($text) { $e.InnerText = $text }; $e   # empty stays <Value /> (no whitespace)
    }
    function New-BlankPassword { $pw = New-El 'Password'; [void]$pw.AppendChild((New-El 'Value' '')); [void]$pw.AppendChild((New-El 'PlainText' 'true')); $pw }

    $ua = New-El 'UserAccounts'; $las = New-El 'LocalAccounts'; $la = New-El 'LocalAccount'
    [void]$la.SetAttribute('action', $wcm, 'add')
    foreach ($e in (New-BlankPassword), (New-El 'Name' $Username), (New-El 'DisplayName' $Username), (New-El 'Group' 'Administrators')) { [void]$la.AppendChild($e) }
    [void]$las.AppendChild($la); [void]$ua.AppendChild($las)

    $al = New-El 'AutoLogon'
    foreach ($e in (New-BlankPassword), (New-El 'Enabled' 'true'), (New-El 'LogonCount' '1'), (New-El 'Username' $Username)) { [void]$al.AppendChild($e) }

    $oobe = $shell.SelectSingleNode('u:OOBE', $nm)
    if (-not $oobe) { $oobe = $shell.AppendChild((New-El 'OOBE')) }
    $hide = $oobe.SelectSingleNode('u:HideLocalAccountScreen', $nm)
    if (-not $hide) { $hide = $oobe.AppendChild((New-El 'HideLocalAccountScreen')) }
    $hide.InnerText = 'true'
    [void]$shell.InsertBefore($al, $oobe)
    [void]$shell.InsertBefore($ua, $al)

    $dir = 'C:\Windows\Panther\Unattend'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $doc.Save((Join-Path $dir 'unattend.xml'))
    Log-Event "OOBE will create '$Username' (local administrator, no password yet), sign in once by itself, and skip the account page."
} catch {
    Log-Event "WARNING: could not write the OOBE answer file ($($_.Exception.Message)); Windows will ask for the account instead."
}

Log-Event "SetupIdentity.ps1 completed."
