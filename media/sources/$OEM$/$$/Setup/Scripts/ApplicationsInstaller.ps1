# =====================================================================
# ApplicationsInstaller.ps1
# Shows a checklist of applications and installs the ones picked.
# Called by CustomScripts.ps1 at first logon (elevated, as the new user).
#
# Re-run later on any PC, without the checklist:
#   .\ApplicationsInstaller.ps1 -AppIds 7zip.7zip,VideoLAN.VLC
#   (names from the list below work too, e.g. -AppIds "Plex Client")
#
# Rewritten 2026-12: winget is called directly from its own package.
# The old Winget-Install.ps1 wrapper copied winget.exe into System32,
# which current winget versions refuse to run from, so every app was
# silently skipped.
# =====================================================================

#   -SelectOnly: used during Setup (specialize, right after the PC name). Shows the
#   checklist, saves the picks to SelectedApps.txt next to this script (and asks for
#   the Remote Desktop password if that item is picked), then exits. At first logon
#   the installer uses that file instead of showing the checklist again.
# =====================================================================

[CmdletBinding()]
param(
    [string[]]$AppIds,
    [switch]$SelectOnly
)

$SelectionFile = Join-Path $PSScriptRoot "SelectedApps.txt"
$RdpSecretName = 'L$Win11BuildRdp'     # LSA secret that holds the up-front RDP password until first logon

$LogFileName = if ($SelectOnly) { "$env:TEMP\ApplicationsSelect.log" } else { "$env:TEMP\ApplicationsInstaller.log" }
Remove-Item -Path $LogFileName -Force -ErrorAction SilentlyContinue
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Log-Event {
    param([string]$Message, [string]$Color = 'Gray')
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] $Message" -ForegroundColor $Color
    Add-Content -Path $LogFileName -Value "[$timestamp] $Message" -Force
}

# Remote help: public SSH keys (';'-separated) and allowed networks (CIDR, ','-separated),
# filled in by tools\Build-Win11Iso.ps1 from settings.local.psd1 (SupportSshKeys, SupportSshNetworks).
# No keys = the "Remote help (SSH)" item is left off the checklist.
$SupportSshKeys     = '{{SUPPORT_SSH_KEYS}}'
$SupportSshNetworks = '{{SUPPORT_SSH_NETWORKS}}'

function Enable-RemoteHelp {
    $script = Join-Path $PSScriptRoot 'Enable-SupportSsh.ps1'
    if (-not (Test-Path $script)) { throw "Enable-SupportSsh.ps1 is missing next to this script" }
    $out = "$env:TEMP\Enable-SupportSsh.log"
    $p = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError "$out.err" -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"",
        '-PublicKey', "`"$SupportSshKeys`"", '-AllowFrom', "`"$SupportSshNetworks`"", '-UseMsi')   # quick GitHub MSI first; Windows feature as fallback
    Get-Content $out, "$out.err" -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | ForEach-Object { Log-Event "  $_" }
    if ($p.ExitCode -ne 0) { throw "Enable-SupportSsh.ps1 exit code $($p.ExitCode) (see $out)" }
}

# ---------------------------------------------------------------------
# REMOTE DESKTOP: password asked up front (or at first logon), kept in an
# LSA secret until Enable-SupportRdp.ps1 sets it on the account and turns on
# automatic sign-in. Never written to a file or the log.
# ---------------------------------------------------------------------
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BuildLsa {
    [StructLayout(LayoutKind.Sequential)]
    struct LSA_UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)]
    struct LSA_OBJECT_ATTRIBUTES { public int Length; public IntPtr RootDirectory; public IntPtr ObjectName; public uint Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService; }
    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, uint DesiredAccess, out IntPtr PolicyHandle);
    [DllImport("advapi32.dll")] static extern uint LsaStorePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, ref LSA_UNICODE_STRING PrivateData);
    [DllImport("advapi32.dll")] static extern uint LsaRetrievePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, out IntPtr PrivateData);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr PolicyHandle);
    [DllImport("advapi32.dll")] static extern uint LsaFreeMemory(IntPtr Buffer);
    [DllImport("advapi32.dll")] static extern int LsaNtStatusToWinError(uint Status);
    static LSA_UNICODE_STRING Str(string s) {
        var u = new LSA_UNICODE_STRING(); u.Buffer = Marshal.StringToHGlobalUni(s);
        u.Length = (ushort)(s.Length * 2); u.MaximumLength = (ushort)(s.Length * 2 + 2); return u;
    }
    static IntPtr Open(uint access) {
        var attr = new LSA_OBJECT_ATTRIBUTES(); attr.Length = Marshal.SizeOf(attr);
        IntPtr h; uint st = LsaOpenPolicy(IntPtr.Zero, ref attr, access, out h);
        if (st != 0) throw new System.ComponentModel.Win32Exception(LsaNtStatusToWinError(st));
        return h;
    }
    public static void Store(string name, string value) {
        IntPtr h = Open(0x20); var key = Str(name); var data = Str(value);
        try { uint st = LsaStorePrivateData(h, ref key, ref data); if (st != 0) throw new System.ComponentModel.Win32Exception(LsaNtStatusToWinError(st)); }
        finally { Marshal.FreeHGlobal(key.Buffer); Marshal.ZeroFreeGlobalAllocUnicode(data.Buffer); LsaClose(h); }
    }
    public static bool Exists(string name) {
        IntPtr h = Open(0x4); var key = Str(name);
        try { IntPtr p; uint st = LsaRetrievePrivateData(h, ref key, out p); if (st == 0) { LsaFreeMemory(p); return true; } return false; }
        finally { Marshal.FreeHGlobal(key.Buffer); LsaClose(h); }
    }
}
'@

# Dialogs shown during Setup start without keyboard focus (the console behind them has
# it), so keys never reach them. Force them to the front the way Windows allows.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BuildFocus {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    public static void HideConsole() { IntPtr c = GetConsoleWindow(); if (c != IntPtr.Zero) ShowWindow(c, 0); }
    public static void Force(IntPtr h) {
        uint fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero), me = GetCurrentThreadId();
        bool att = fg != me && AttachThreadInput(me, fg, true);
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);   // an Alt tap lifts the foreground lock
        ShowWindow(h, 5); BringWindowToTop(h); SetForegroundWindow(h);
        if (att) AttachThreadInput(me, fg, false);
    }
}
'@

function Test-RdpEdition { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID -notmatch 'Core' }

# Two hidden boxes; returns $true once a matching, non-empty password is stored.
# "Show password" shows what was typed: during Setup the first key or two typed into a
# new window can be lost, which looked like a mismatch of passwords typed correctly
# (2026-12-29). Each retry starts with both boxes empty.
function Read-RdpPassword {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $showIt = $false
    while ($true) {
        $form = New-Object System.Windows.Forms.Form
        $form.Text = "Remote Desktop password"
        $form.Size = New-Object System.Drawing.Size(460, 270)
        $form.StartPosition = "CenterScreen"; $form.TopMost = $true
        $form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false; $form.MinimizeBox = $false
        $form.Add_Shown({ [BuildFocus]::Force($form.Handle); $form.Activate(); $boxes[0].Focus() })
        $info = New-Object System.Windows.Forms.Label
        $info.Text = "Remote Desktop needs a password on the account. It becomes the account's password, " +
                     "and the PC signs in by itself, so nobody has to " +
                     "type it. Windows won't ask for it again."
        $info.Location = New-Object System.Drawing.Point(12, 10); $info.Size = New-Object System.Drawing.Size(420, 60)
        $form.Controls.Add($info)
        $boxes = foreach ($i in 0, 1) {
            $l = New-Object System.Windows.Forms.Label
            $l.Text = @("Password:", "Same again:")[$i]; $l.Location = New-Object System.Drawing.Point(12, (82 + $i * 34)); $l.AutoSize = $true
            $form.Controls.Add($l)
            $t = New-Object System.Windows.Forms.TextBox
            $t.UseSystemPasswordChar = -not $showIt; $t.Location = New-Object System.Drawing.Point(110, (79 + $i * 34)); $t.Width = 320
            $form.Controls.Add($t); $t
        }
        $show = New-Object System.Windows.Forms.CheckBox
        $show.Text = "Show password"; $show.Checked = $showIt; $show.AutoSize = $true
        $show.Location = New-Object System.Drawing.Point(110, 146)
        $show.Add_CheckedChanged({ foreach ($b in $boxes) { $b.UseSystemPasswordChar = -not $show.Checked } })
        $form.Controls.Add($show)
        $ok = New-Object System.Windows.Forms.Button
        $ok.Text = "OK"; $ok.DialogResult = 'OK'; $ok.Location = New-Object System.Drawing.Point(264, 180)
        $form.Controls.Add($ok); $form.AcceptButton = $ok
        $skip = New-Object System.Windows.Forms.Button
        $skip.Text = "No RDP"; $skip.DialogResult = 'Cancel'; $skip.Location = New-Object System.Drawing.Point(352, 180)
        $form.Controls.Add($skip); $form.CancelButton = $skip
        $answer = $form.ShowDialog()
        $p1 = $boxes[0].Text; $p2 = $boxes[1].Text; $showIt = $show.Checked
        $form.Dispose()
        if ($answer -ne 'OK') { return $false }
        if (-not $p1) { [void][System.Windows.Forms.MessageBox]::Show("The password can't be empty.", "Remote Desktop password"); continue }
        if ($p1 -cne $p2) { [void][System.Windows.Forms.MessageBox]::Show("The two passwords don't match. Type them again; tick Show password to see what you typed (the first key pressed sometimes doesn't reach the box).", "Remote Desktop password"); continue }
        [BuildLsa]::Store($RdpSecretName, $p1)
        $p1 = $p2 = $null
        return $true
    }
}

function Enable-RemoteDesktop {
    $script = Join-Path $PSScriptRoot 'Enable-SupportRdp.ps1'
    if (-not (Test-Path $script)) { throw "Enable-SupportRdp.ps1 is missing next to this script" }
    if (-not [BuildLsa]::Exists($RdpSecretName)) {
        Log-Event "  No Remote Desktop password from Setup; asking now."
        if (-not (Read-RdpPassword)) { throw "no password given, so Remote Desktop was not turned on" }
    }
    $out = "$env:TEMP\Enable-SupportRdp.log"
    $rdpArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"",
        '-UserName', $env:USERNAME, '-PasswordSecret', $RdpSecretName, '-Shadow', 'Yes')
    if ($SupportSshNetworks -and $SupportSshNetworks -notlike '{{*') { $rdpArgs += '-AllowFrom', "`"$SupportSshNetworks`"" }
    $p = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError "$out.err" -ArgumentList $rdpArgs
    Get-Content $out, "$out.err" -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | ForEach-Object { Log-Event "  $_" }
    if ($p.ExitCode -ne 0) { throw "Enable-SupportRdp.ps1 exit code $($p.ExitCode) (see $out)" }
}

# ---------------------------------------------------------------------
# APPLICATION LIST
#   ID      winget package ID (winget source only, never the Microsoft Store)
#   Url     manual download page, opened in the browser at the end
#   Command scriptblock for anything else; must throw on failure
# ---------------------------------------------------------------------
$ApplicationList = @(
    @{ Name = "Adobe Acrobat Reader";          ID = "Adobe.Acrobat.Reader.64-bit";          Description = "PDF viewer for reading and printing documents" }
    @{ Name = "AMD Adrenalin";                 Url = "https://www.amd.com/en/support/download/drivers.html"; Description = "Driver and tuning suite for AMD Radeon GPUs (manual download, not in winget)" }
    @{ Name = "Armoury Crate";                 Url = "https://www.asus.com/supportonly/armoury%20crate/helpdesk_download/"; Description = "ASUS utility for motherboard drivers, RGB, and BIOS updates (manual download)" }
    @{ Name = "Bambu Studio";                   ID = "Bambulab.Bambustudio";                  Description = "Slicer for the Bambu Lab 3D printers" }
    @{ Name = "Battle.net";                    ID = "Blizzard.BattleNet";                   Description = "Launcher for Blizzard games like Diablo, Overwatch, and WoW" }
    @{ Name = "Bitwarden";                      ID = "Bitwarden.Bitwarden";                   Description = "Password manager desktop app (works with Bitwarden or a self-hosted Vaultwarden server)" }
    @{ Name = "Claude";                         ID = "Anthropic.Claude";                      Description = "Claude desktop app from Anthropic" }
    @{ Name = "Dell Command | Update";         ID = "Dell.CommandUpdate";                   Description = "Driver and BIOS updater for Dell laptops" }
    @{ Name = "Discord";                       ID = "Discord.Discord";                      Description = "Voice, video, and chat platform for gaming and communities" }
    @{ Name = "WSL";                           ID = "Microsoft.WSL";                        Description = "Linux on Windows, needed for Docker and dev work" }
    @{ Name = "Docker Desktop";                ID = "Docker.DockerDesktop";                 Description = "Container runtime and dev environment (pick WSL too)" }
    @{ Name = "Dropbox";                       ID = "Dropbox.Dropbox";                      Description = "Cloud storage and file sync across devices" }
    @{ Name = "EA app";                        ID = "ElectronicArts.EADesktop";             Description = "Launcher for EA games including Battlefield and FC" }
    @{ Name = "EarTrumpet";                    ID = "File-New-Project.EarTrumpet";          Description = "Advanced volume mixer for Windows audio devices" }
    @{ Name = "Elgato Camera Hub";             Url = "https://www.elgato.com/en/downloads"; Description = "Camera control software for Elgato webcams (manual download)" }
    @{ Name = "Epic Games";                    ID = "EpicGames.EpicGamesLauncher";          Description = "Launcher for Fortnite, Unreal Engine, and Epic Store titles" }
    @{ Name = "FanControl";                    ID = "Rem0o.FanControl";                     Description = "Custom fan curve manager for precise airflow control" }
    @{ Name = "Firefox";                       ID = "Mozilla.Firefox";                      Description = "Privacy-focused web browser with strong customization" }
    @{ Name = "Git";                           ID = "Git.Git";                              Description = "Version control system for code and infrastructure" }
    @{ Name = "GitHub CLI";                     ID = "GitHub.cli";                            Description = "gh command for GitHub repos, pull requests and issues" }
    @{ Name = "Google Chrome";                 ID = "Google.Chrome";                        Description = "Popular web browser with Google ecosystem integration"; Fallback = { Install-ChromeMsi } }
    @{ Name = "Google Drive";                  ID = "Google.GoogleDrive";                   Description = "Cloud storage and file sync with Google account" }
    @{ Name = "HASS Agent";                    Url = "https://github.com/hass-agent/HASS.Agent/releases"; Description = "Home Assistant agent (manual install; add the PC in HA first)" }
    @{ Name = "HWiNFO";                         ID = "REALiX.HWiNFO";                         Description = "Hardware temperatures, clocks and sensors (handy for gamers)" }
    @{ Name = "Intel chipset drivers";         Command = { Install-Chipset 'Intel' };       Auto = 'GenuineIntel'; Description = "Intel Chipset Device Software from the install media (ticked by itself on Intel PCs)" }
    @{ Name = "AMD chipset drivers";           Command = { Install-Chipset 'AMD' };         Auto = 'AuthenticAMD'; Description = "AMD Chipset Software from the install media (ticked by itself on AMD PCs)" }
    @{ Name = "Intel Driver & Support Assistant"; ID = "Intel.IntelDriverAndSupportAssistant"; Auto = 'GenuineIntel'; Description = "Keeps Intel drivers current after the build (ticked by itself on Intel PCs; tray app)" }
    @{ Name = "Intel Graphics Software";       Url = "https://www.intel.com/content/www/us/en/download-center/home.html"; Description = "Intel graphics driver and settings (manual download; Intel DSA above also finds it)" }
    @{ Name = "iTunes";                        ID = "Apple.iTunes";                         Description = "Media player and sync tool for Apple devices" }
    @{ Name = "Java 8";                        ID = "Oracle.JavaRuntimeEnvironment";        Description = "Runtime environment for Java-based applications" }
    @{ Name = "K-Lite Codec";                  ID = "CodecGuide.K-LiteCodecPack.Full";      Description = "Codec pack for playing a wide range of media formats" }
    @{ Name = "Killer Performance Suite";      Url = "https://support.killernetworking.com/download/killer-performance-suite/"; Description = "QoS and bandwidth manager for Intel Killer NICs (manual install)" }
    @{ Name = "Lenovo Vantage";                Url = "https://support.lenovo.com/solutions/hf003321"; Description = "System manager for Lenovo laptops (manual download, not in winget)" }
    @{ Name = "Logitech Options+";             ID = "Logitech.OptionsPlus";                 Description = "Settings for Logitech mice and keyboards"; Fallback = { Install-LogiOptionsPlus } }
    @{ Name = "Logi Tune";                     ID = "Logitech.LogiTune";                    Description = "Webcam and headset settings for Logitech devices" }
    @{ Name = "Microsoft Office 2024";         Command = { Install-Office };                Description = "Word, Excel, PowerPoint, Outlook (from the Office folder on the install media)" }
    @{ Name = "Visual Studio Code";            ID = "Microsoft.VisualStudioCode";           Description = "Code editor with extensions for many languages" }
    @{ Name = "Minecraft Launcher";            ID = "Mojang.MinecraftLauncher";             Description = "Launcher for Minecraft Java and Bedrock editions" }
    @{ Name = "MSI Center";                    Url = "https://www.msi.com/Landing/msi-center-download"; Description = "MSI utility for drivers, BIOS updates, and tuning (manual install)" }
    @{ Name = "Nextcloud";                     ID = "Nextcloud.NextcloudDesktop";           Description = "Sync client for Nextcloud servers" }
    @{ Name = "Node.js LTS";                    ID = "OpenJS.NodeJS.LTS";                     Description = "JavaScript runtime (long-term support), needed by many dev tools" }
    @{ Name = "Notepad++";                     ID = "Notepad++.Notepad++";                  Description = "Advanced text editor for coding and scripting" }
    @{ Name = "OBS Studio";                     ID = "OBSProject.OBSStudio";                  Description = "Screen recording and streaming" }
    @{ Name = "NVIDIA App";                    Url = "https://www.nvidia.com/en-us/software/nvidia-app/"; Description = "NVIDIA driver and settings app, replaced GeForce Experience (manual download, not in winget)" }
    @{ Name = "OneDrive";                      ID = "Microsoft.OneDrive";                   Description = "Microsoft cloud storage and sync across devices" }
    @{ Name = "Opera GX";                      ID = "Opera.OperaGX";                        Description = "Gaming-focused web browser" }
    @{ Name = "PIA VPN";                       ID = "PrivateInternetAccess.PrivateInternetAccess"; Description = "Private Internet Access VPN client" }
    @{ Name = "PowerShell 7";                   ID = "Microsoft.PowerShell";                  Description = "Current PowerShell, alongside the built-in 5.1" }
    @{ Name = "Plex Client";                   ID = "Plex.Plex";                            Description = "Media streaming client for Plex servers" }
    @{ Name = "Plexamp";                       ID = "Plex.Plexamp";                         Description = "Music player for Plex libraries" }
    @{ Name = "PowerToys";                     ID = "Microsoft.PowerToys";                  Description = "Windows utilities for power users (FancyZones, Run)" }
    @{ Name = "PuTTY";                         ID = "PuTTY.PuTTY";                          Description = "SSH and telnet client for remote server access" }
    @{ Name = "Python 3.14";                   ID = "Python.Python.3.14";                   Description = "Python runtime for scripting and development" }
    @{ Name = "QNAP Qfinder";                  ID = "QNAP.QfinderPro";                      Description = "Utility to find and manage QNAP NAS devices" }
    @{ Name = "Remote help (SSH)";             Command = { Enable-RemoteHelp };            Description = "Lets whoever built this PC connect over SSH to help (their keys only, from their networks). Undo: Enable-SupportSsh.ps1 -Remove" }
    @{ Name = "Remote Desktop + shadow";       Command = { Enable-RemoteDesktop };         Description = "Remote Desktop with automatic sign-in (asks for a password) and shadowing (helper joins the session, Windows asks first). Undo: Enable-SupportRdp.ps1 -Disable" }
    @{ Name = "RustDesk";                     Command = { Install-GitHubMsi -Repo "rustdesk/rustdesk" -AssetPattern 'x86_64\.msi$' }; Description = "Remote access tool (latest MSI from GitHub; no longer in winget)" }
    @{ Name = "Spotify";                       ID = "Spotify.Spotify";                      Description = "Streaming music service with playlists and podcasts" }
    @{ Name = "Steam";                         ID = "Valve.Steam";                          Description = "Game launcher and store for PC gaming" }
    @{ Name = "TeamViewer";                    ID = "TeamViewer.TeamViewer";                Description = "Remote desktop access and support tool" }
    @{ Name = "Transmission";                  ID = "Transmission.Transmission";            Description = "Lightweight BitTorrent client" }
    @{ Name = "Ubisoft Connect";               ID = "Ubisoft.Connect";                      Description = "Launcher for Ubisoft games" }
    @{ Name = "Ubuntu 24.04 (WSL)";             ID = "Canonical.Ubuntu.2404";                 Description = "Ubuntu LTS for WSL (pick WSL too)" }
    @{ Name = "VLC";                           ID = "VideoLAN.VLC";                         Description = "Media player that plays nearly every format" }
    @{ Name = "WinFsp";                        ID = "WinFsp.WinFsp";                        Description = "Filesystem proxy for mounting virtual filesystems (used by Rclone)" }
    @{ Name = "WinSCP";                        ID = "WinSCP.WinSCP";                        Description = "SFTP and SCP client for secure file transfers" }
    @{ Name = "WinRAR";                        ID = "RARLab.WinRAR";                        Description = "Archive manager for RAR and ZIP" }
    @{ Name = "WireGuard";                     ID = "WireGuard.WireGuard";                  Description = "Fast, modern VPN client" }
    @{ Name = "7-Zip";                         ID = "7zip.7zip";                            Description = "File archiver with a high compression ratio" }
    @{ Name = "Zoom";                          ID = "Zoom.Zoom";                            Description = "Video conferencing and meetings" }
)
if (-not $SupportSshKeys -or $SupportSshKeys -like '{{*') { $ApplicationList = @($ApplicationList | Where-Object { $_.Name -ne "Remote help (SSH)" }) }
# Chipset items only when the installer is on the media (settings IntelChipsetExe / AmdChipsetExe)
$ChipsetExe = @{ Intel = Join-Path $PSScriptRoot 'Drivers\Intel\SetupChipset.exe'; AMD = Join-Path $PSScriptRoot 'Drivers\AMD\AMD_Chipset_Software.exe' }
if (-not (Test-Path $ChipsetExe.Intel)) { $ApplicationList = @($ApplicationList | Where-Object { $_.Name -ne "Intel chipset drivers" }) }
if (-not (Test-Path $ChipsetExe.AMD))   { $ApplicationList = @($ApplicationList | Where-Object { $_.Name -ne "AMD chipset drivers" }) }
$CpuVendor = "$((Get-CimInstance Win32_Processor | Select-Object -First 1).Manufacturer)".Trim()
if (-not (Test-RdpEdition)) { $ApplicationList = @($ApplicationList | Where-Object { $_.Name -ne "Remote Desktop + shadow" }) }   # Home has no RDP server

# winget exit codes that mean "nothing more to do"
$WingetOkCodes = @{
    0           = "installed"
    -1978335189 = "already installed, no newer version"   # 0x8A15002B UPDATE_NOT_APPLICABLE
    -1978335135 = "already installed"                     # 0x8A150061 PACKAGE_ALREADY_INSTALLED
    -1978334967 = "installed, reboot needed to finish"    # 0x8A150109 INSTALL_REBOOT_REQUIRED_TO_FINISH
}
$MinWingetVersion = [version]"1.9"

# ---------------------------------------------------------------------
# NETWORK: wait up to 3 minutes (Wi-Fi may still be connecting)
# ---------------------------------------------------------------------
function Wait-ForInternet {
    param([int]$TimeoutSeconds = 180)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $warned = $false
    do {
        foreach ($target in "cdn.winget.microsoft.com", "www.microsoft.com") {
            $tcp = New-Object System.Net.Sockets.TcpClient
            try {
                if ($tcp.ConnectAsync($target, 443).Wait(3000) -and $tcp.Connected) {
                    Log-Event "Internet connection found ($target)."
                    return $true
                }
            } catch { } finally { $tcp.Dispose() }
        }
        if (-not $warned) { Log-Event "No internet yet, waiting up to $TimeoutSeconds seconds..." Yellow; $warned = $true }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $deadline)
    Log-Event "ERROR: No internet connection, so no applications were installed." Red
    return $false
}

# ---------------------------------------------------------------------
# WINGET: find it, register it for this user, update it if it's old
# ---------------------------------------------------------------------
function Get-WingetVersion {
    $alias = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    $exe = if (Test-Path $alias) { $alias } else { (Get-Command winget.exe -ErrorAction SilentlyContinue).Source }
    if (-not $exe) { return $null }
    try {
        $out = & $exe --version 2>$null
        if ($LASTEXITCODE -eq 0 -and "$out" -match 'v?(\d+\.\d+(\.\d+)?)') {
            $script:Winget = $exe
            return [version]$Matches[1]
        }
    } catch { }
    return $null
}

function Wait-ForWinget {
    param([int]$Seconds = 30)
    for ($i = 0; $i -lt $Seconds; $i += 3) {
        $v = Get-WingetVersion
        if ($v) { return $v }
        Start-Sleep -Seconds 3
    }
    return $null
}

function Initialize-Winget {
    $v = Get-WingetVersion
    Log-Event "winget at first check: $(if ($v) { "v$v" } else { 'not available' })"

    if (-not $v) {
        # At first logon App Installer is provisioned but often not yet registered for the new user.
        Log-Event "Registering App Installer for this user..."
        try {
            Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop
        } catch { Log-Event "WARNING: Registering App Installer did not work: $($_.Exception.Message)" Yellow }
        $v = Wait-ForWinget
    }

    # No self-update here: the Store keeps App Installer current, and the winget in the
    # 26H2 image (v1.11) installs everything fine. Updating it at first logon clashed
    # with the Store and failed with 0x80073CFF in testing (2026-12-11).

    if (-not $v -or $v -lt $MinWingetVersion) {
        Log-Event "ERROR: winget is not available, so winget apps can't be installed." Red
        return $false
    }
    Log-Event "Using winget v$v at $script:Winget" Cyan

    & $script:Winget source update --disable-interactivity 2>&1 | Out-Null
    return $true
}

function Invoke-WingetInstall {
    param([hashtable]$App)
    $wingetArgs = @(
        "install", "--id", $App.ID, "--exact", "--source", "winget",
        "--silent", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity"
    )
    Log-Event "winget $($wingetArgs -join ' ')"
    # Keep winget's own messages in the log, minus its progress bars and spinners.
    & $script:Winget @wingetArgs 2>&1 | ForEach-Object { "$_".Trim() } |
        Where-Object { $_ -and $_ -notmatch '^[-\\|/]$' -and $_ -notmatch '[\u2580-\u259F]' } |
        ForEach-Object { Add-Content -Path $LogFileName -Value "    $_" }
    return $LASTEXITCODE
}

# ---------------------------------------------------------------------
# NON-WINGET INSTALLERS
# ---------------------------------------------------------------------
function Install-Office {
    $script = Join-Path $PSScriptRoot "InstallOffice.ps1"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script
    if ($LASTEXITCODE -ne 0) { throw "InstallOffice.ps1 exited with $LASTEXITCODE (see InstallOffice.log)" }
}

function Install-GitHubMsi {
    param([string]$Repo, [string]$AssetPattern)
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -UseBasicParsing
    $asset = $release.assets | Where-Object { $_.name -match $AssetPattern } | Select-Object -First 1
    if (-not $asset) { throw "No asset matching '$AssetPattern' in $Repo $($release.tag_name)" }
    $msi = Join-Path $env:TEMP $asset.name
    Log-Event "Downloading $($asset.name) ($($release.tag_name))..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $msi -UseBasicParsing
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec exited with $($p.ExitCode)" }
}

function Install-Chipset {
    param([ValidateSet('Intel', 'AMD')][string]$Maker)
    $exe = $ChipsetExe[$Maker]
    if (-not (Test-Path $exe)) { throw "$exe is not on the media" }
    $sig = Get-AuthenticodeSignature $exe
    if ($sig.Status -ne 'Valid') { throw "$exe signature is $($sig.Status)" }
    # Intel SetupChipset 10.1.x is an Advanced Installer wrapper round an MSI. Its own "no UI"
    # switches still showed the setup wizard on a real desktop (VM test 2026-12-29), and -s gives
    # "invalid command". So unpack it (/extract:<dir>, no UI, a few seconds) and run the MSI
    # with msiexec /qn, which is always silent. Tested in the VM 2026-12-29: exit 0 in ~30 s.
    #   - /extract does nothing (still exit 0) unless the folder already exists
    #   - the MSI's launch condition wants SETUPEXEDIR (set by the wrapper), else 1603
    #     "This package can only be run from a bootstrapper"
    # AMD: /S silent (it never restarts by itself).
    if ($Maker -eq 'Intel') {
        $dir = Join-Path $env:TEMP 'IntelChipset'
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $dir | Out-Null
        $x = Start-Process $exe -ArgumentList "/extract:`"$dir`"" -PassThru
        if (-not $x.WaitForExit(5 * 60 * 1000)) { $x.Kill(); throw "Intel chipset unpack still running after 5 minutes; stopped it" }
        $msi = Get-ChildItem $dir -Filter $(if ([Environment]::Is64BitOperatingSystem) { 'SetupChipset.x64.msi' } else { 'SetupChipset.msi' }) -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $msi) { throw "Intel chipset unpack (exit $($x.ExitCode)) gave no MSI in $dir" }
        $log = Join-Path $env:TEMP 'IntelChipset.log'
        $file = "$env:WINDIR\System32\msiexec.exe"
        $a = '/i', "`"$($msi.FullName)`"", '/qn', '/norestart', "SETUPEXEDIR=`"$dir`"", '/l*v', "`"$log`""
    } else {
        $file = $exe; $a = '/S'; $log = $null
    }
    $p = Start-Process $file -ArgumentList $a -PassThru
    if (-not $p.WaitForExit(15 * 60 * 1000)) {   # never let it stall an unattended build
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        $p.Kill()
        throw "$Maker chipset installer still running after 15 minutes; stopped it"
    }
    if ($p.ExitCode -notin 0, 3010, 1641) { throw "$Maker chipset installer exited with $($p.ExitCode)$(if ($log) { " (log: $log)" })" }
}

# winget's Logi Options+ failed with installer exit 1008 on a real PC (2026-12-28):
# run Logitech's own installer with its documented silent switches and keep its log.
function Install-LogiOptionsPlus {
    $exe = Join-Path $env:TEMP "logioptionsplus_installer.exe"
    $log = "$env:TEMP\LogiOptionsPlus"
    Invoke-WebRequest -Uri "https://download01.logi.com/web/ftp/pub/techsupport/optionsplus/logioptionsplus_installer.exe" -OutFile $exe -UseBasicParsing
    $sig = Get-AuthenticodeSignature $exe
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Logitech') { throw "installer signature is $($sig.Status)" }
    New-Item -ItemType Directory -Force $log | Out-Null
    $p = Start-Process $exe -ArgumentList "/quiet", "/analytics", "no", "/update", "no", "/log", "`"$log`"" -Wait -PassThru
    Remove-Item $exe -Force -ErrorAction SilentlyContinue
    if ($p.ExitCode -ne 0) { throw "Logitech installer exited with $($p.ExitCode) (log in $log)" }
}

function Install-ChromeMsi {
    $msi = Join-Path $env:TEMP "googlechromestandaloneenterprise64.msi"
    Invoke-WebRequest -Uri "https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi" -OutFile $msi -UseBasicParsing
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec exited with $($p.ExitCode)" }
}

# Firewall rules up front so Plex doesn't pop a firewall prompt on first run
function Add-PlexFirewallRules {
    foreach ($proto in "TCP", "UDP") {
        $name = "plex-$($proto.ToLower())"
        if (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue) { continue }
        try {
            New-NetFirewallRule -Name $name -DisplayName "Plex ($proto)" -Description "Allows the Plex client to reach Plex Media Servers." `
                -Program "C:\Program Files\Plex\Plex\Plex.exe" -Protocol $proto -Direction Inbound -Profile Private, Public -Action Allow -ErrorAction Stop | Out-Null
            Log-Event "Firewall rule $name created."
        } catch { Log-Event "WARNING: Firewall rule $name could not be created: $($_.Exception.Message)" Yellow }
    }
}

# Qfinder Pro starts itself after install, asks for consent to usage-data collection,
# triggers a firewall prompt and starts at every sign-in. Answer all of that up front.
function Set-QfinderQuiet {
    $exe = "${env:ProgramFiles(x86)}\QNAP\Qfinder\QfinderPro.exe"
    Get-Process -Name QfinderPro -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    try {
        $key = 'HKCU:\Software\QNAP\Qfinder'
        if (-not (Test-Path $key)) { New-Item $key -Force | Out-Null }
        Set-ItemProperty $key -Name FromSilent  -Value 0 -Type DWord      # 1 = show the consent page
        Set-ItemProperty $key -Name JoinUEP     -Value 0 -Type DWord      # no usage-data collection
        Set-ItemProperty $key -Name RunAfterBoot -Value 'false' -Type String
        foreach ($run in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
            Remove-ItemProperty $run -Name 'QfinderPro', 'Qfinder Pro' -ErrorAction SilentlyContinue
        }
        Log-Event "  Qfinder: consent answered (no data collection), not started at sign-in."
    } catch { Log-Event "WARNING: Qfinder settings could not be written: $($_.Exception.Message)" Yellow }
    foreach ($proto in "TCP", "UDP") {
        $name = "qfinder-$($proto.ToLower())"
        if (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue) { continue }
        try {
            New-NetFirewallRule -Name $name -DisplayName "Qfinder Pro ($proto)" -Description "Lets Qfinder Pro find QNAP NAS boxes on the local network." `
                -Program $exe -Protocol $proto -Direction Inbound -Profile Private -RemoteAddress LocalSubnet -Action Allow -ErrorAction Stop | Out-Null
            Log-Event "Firewall rule $name created."
        } catch { Log-Event "WARNING: Firewall rule $name could not be created: $($_.Exception.Message)" Yellow }
    }
}

# ---------------------------------------------------------------------
# CHECKLIST
# ---------------------------------------------------------------------
function Show-ApplicationChecklist {
    param([array]$Applications)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Select Applications to Install"
    $form.Size = New-Object System.Drawing.Size(720, 640)
    $form.StartPosition = "CenterScreen"
    $form.TopMost = $true
    $form.Add_Shown({ [BuildFocus]::Force($form.Handle); $form.Activate(); $listView.Focus(); if ($listView.Items.Count) { $listView.Items[0].Focused = $true; $listView.Items[0].Selected = $true } })

    $label = New-Object System.Windows.Forms.Label
    $label.Text = "Select the applications you want to install (keyboard: arrows or first letter to move, Space to tick, Enter to install):"
    $label.AutoSize = $true
    $label.Location = New-Object System.Drawing.Point(10, 10)
    $form.Controls.Add($label)

    $listView = New-Object System.Windows.Forms.ListView
    $listView.Size = New-Object System.Drawing.Size(685, 500)
    $listView.Location = New-Object System.Drawing.Point(10, 35)
    $listView.View = 'Details'
    $listView.CheckBoxes = $true
    $listView.FullRowSelect = $true
    $listView.GridLines = $true
    $listView.Anchor = 'Top, Bottom, Left, Right'
    [void]$listView.Columns.Add("Application", 210)
    [void]$listView.Columns.Add("Description", 450)
    foreach ($app in $Applications) {
        $item = New-Object System.Windows.Forms.ListViewItem($app.Name)
        [void]$item.SubItems.Add($app.Description)
        if ($app.Auto -and $app.Auto -eq $CpuVendor) { $item.Checked = $true }   # matching chipset driver
        [void]$listView.Items.Add($item)
    }
    $form.Controls.Add($listView)

    $buttons = @(
        @{ Text = "Select all"; X = 10;  Action = { foreach ($i in $listView.Items) { $i.Checked = $true } } }
        @{ Text = "Clear";      X = 100; Action = { foreach ($i in $listView.Items) { $i.Checked = $false } } }
    )
    foreach ($b in $buttons) {
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = $b.Text
        $btn.Location = New-Object System.Drawing.Point($b.X, 550)
        $btn.Anchor = 'Bottom, Left'
        $btn.Add_Click($b.Action)
        $form.Controls.Add($btn)
    }

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "Install"
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $okButton.Location = New-Object System.Drawing.Point(530, 550)
    $okButton.Anchor = 'Bottom, Right'
    $form.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Skip"
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancelButton.Location = New-Object System.Drawing.Point(620, 550)
    $cancelButton.Anchor = 'Bottom, Right'
    $form.Controls.Add($cancelButton)

    $form.AcceptButton = $okButton
    $form.CancelButton = $cancelButton

    if ($form.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return @() }
    $names = @($listView.CheckedItems | ForEach-Object { $_.Text })
    return $Applications | Where-Object { $names -contains $_.Name }
}

# =====================================================================
# MAIN
# =====================================================================
Log-Event "Starting ApplicationsInstaller.ps1$(if ($SelectOnly) { ' -SelectOnly' })..."

if ($SelectOnly) {
    # During Setup: pick now, install at first logon. Any failure here just means the
    # checklist shows at first logon as before, so never stop Setup over it.
    try {
        [BuildFocus]::HideConsole()     # otherwise it keeps the keyboard
        $picked = @(Show-ApplicationChecklist -Applications $ApplicationList)
        $lines = @("# Picked during Setup $(Get-Date -Format 'yyyy-MM-dd HH:mm'); one app name per line. Delete this file to see the checklist again.")
        $lines += $picked | ForEach-Object { $_.Name }
        if ($picked.Name -contains "Remote Desktop + shadow") {
            if (Read-RdpPassword) { Log-Event "Remote Desktop password stored for first logon." }
            else { $lines = $lines | Where-Object { $_ -ne "Remote Desktop + shadow" }; Log-Event "No Remote Desktop password given, so that item was dropped." }
        }
        Set-Content -Path $SelectionFile -Value $lines -Encoding ASCII
        Log-Event "Saved $($lines.Count - 1) pick(s) to $SelectionFile`: $(($lines | Select-Object -Skip 1) -join ', ')"
    } catch {
        Log-Event "WARNING: the checklist could not be shown during Setup ($($_.Exception.Message)); it will show at first logon."
    }
    exit 0
}

if ($AppIds) {
    $wanted = $AppIds | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    $appsToInstall = @($ApplicationList | Where-Object { $wanted -contains $_.ID -or $wanted -contains $_.Name })
    $unknown = $wanted | Where-Object { $_ -notin $ApplicationList.ID -and $_ -notin $ApplicationList.Name }
    if ($unknown) { Log-Event "WARNING: Not in the application list, ignored: $($unknown -join ', ')" Yellow }
} elseif (Test-Path $SelectionFile) {
    $wanted = @(Get-Content $SelectionFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })
    $appsToInstall = @($ApplicationList | Where-Object { $wanted -contains $_.Name })
    Log-Event "Using the picks made during Setup ($SelectionFile)."
    Move-Item $SelectionFile ($SelectionFile -replace '\.txt$', '.used.txt') -Force   # a later run shows the checklist again
} else {
    $appsToInstall = @(Show-ApplicationChecklist -Applications $ApplicationList)
}

if ($appsToInstall.Count -eq 0) {
    Log-Event "No applications selected. Nothing to install."
    return
}
Log-Event "Selected ($($appsToInstall.Count)): $($appsToInstall.Name -join ', ')"

$needsNetwork = $appsToInstall | Where-Object { -not $_.Url }
if ($needsNetwork -and -not (Wait-ForInternet)) { exit 1 }

$wingetReady = $false
if ($appsToInstall | Where-Object { $_.ID }) { $wingetReady = Initialize-Winget }

$results = [ordered]@{ Installed = @(); Already = @(); Manual = @(); Problems = @() }
$i = 0
foreach ($app in $appsToInstall) {
    $i++
    Write-Progress -Activity "Installing applications" -Status "$($app.Name) ($i of $($appsToInstall.Count))" -PercentComplete ($i / $appsToInstall.Count * 100)
    Log-Event "[$i/$($appsToInstall.Count)] $($app.Name)" Cyan
    try {
        if ($app.Url) {
            $results.Manual += $app
            Log-Event "  Manual install; the download page opens at the end."
            continue
        }

        if ($app.Command) {
            & $app.Command
            $results.Installed += $app.Name
            Log-Event "  $($app.Name) installed." Green
            continue
        }

        if (-not $wingetReady) { throw "winget is not available" }
        if ($app.ID -eq "Plex.Plex") { Add-PlexFirewallRules }

        $code = Invoke-WingetInstall -App $app
        if ($WingetOkCodes.ContainsKey($code)) {
            if ($code -eq 0 -or $code -eq -1978334967) { $results.Installed += $app.Name } else { $results.Already += $app.Name }
            Log-Event "  $($app.Name): $($WingetOkCodes[$code])." Green
            if ($app.ID -eq "QNAP.QfinderPro") { Set-QfinderQuiet }
        } elseif ($app.Fallback) {
            Log-Event "  winget exit code $code (0x$('{0:X8}' -f $code)); trying the fallback installer..." Yellow
            & $app.Fallback
            $results.Installed += $app.Name
            Log-Event "  $($app.Name) installed by the fallback." Green
        } else {
            throw "winget exit code $code (0x$('{0:X8}' -f $code))"
        }
    } catch {
        $results.Problems += "$($app.Name): $($_.Exception.Message)"
        Log-Event "  ERROR installing $($app.Name): $($_.Exception.Message)" Red
    }
}
Write-Progress -Activity "Installing applications" -Completed

# These start themselves after install and steal focus from the rest of the build.
Get-Process -Name Discord, Plex, Plexamp, Spotify, Steam, EpicGamesLauncher, QfinderPro -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

foreach ($app in $results.Manual) {
    try { Start-Process $app.Url } catch { Log-Event "WARNING: Could not open $($app.Url): $($_.Exception.Message)" Yellow }
}

Log-Event "----- Summary -----" Cyan
Log-Event "Installed ($($results.Installed.Count)): $($results.Installed -join ', ')"
if ($results.Already)  { Log-Event "Already installed ($($results.Already.Count)): $($results.Already -join ', ')" }
if ($results.Manual)   { Log-Event "Manual downloads opened ($($results.Manual.Count)): $($results.Manual.Name -join ', ')" }
if ($results.Problems) {
    foreach ($p in $results.Problems) { Log-Event "ERROR: $p" Red }
    Log-Event "ApplicationsInstaller.ps1 finished with $($results.Problems.Count) problem(s)." Red
    exit 1
}
Log-Event "ApplicationsInstaller.ps1 completed." Green
