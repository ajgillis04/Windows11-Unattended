# Windows 11 Unattended Install
Full guide, screenshots and source: https://github.com/ajgillis04/Windows11-Unattended/wiki

# What happens during an install
1. Setup boots and skips language, edition and licence (the product key is in autounattend.xml).
2. Setup STOPS at "Select location to install Windows 11". This is on purpose: nothing is
   wiped until you pick the drive. Delete the old partitions on the right disk, select it,
   click Next. (Network install only: a PC with one blank disk skips this page.)
3. A console asks for the computer name (SetupIdentity.ps1).
4. OOBE asks for a local account name and password. No Microsoft account.
   OOBE may install updates; "Update later" skips them.
5. First logon runs CustomScripts.ps1: Wi-Fi, time zone, app removal, Start pins,
   the application checklist, default settings, drivers from the PC maker
   (Dell/Lenovo/HP only; the tool is removed afterwards), Windows Update.
6. BuildResults.txt opens in Notepad with every step's errors, the apps installed,
   and any device still missing a driver (with its hardware ID).
   After the restart one more Windows Update pass runs by itself and adds an
   "After the restart" section to BuildResults.txt (log: C:\Windows\Temp\PostRestartUpdate.log).
   Automatic BitLocker drive encryption is turned off.
   Closing Notepad reboots.

Logs: user steps in %TEMP%, SetupIdentity/Specialize in C:\Windows\Temp.

# Re-run the app installer on any PC
   powershell -ExecutionPolicy Bypass -File ApplicationsInstaller.ps1 -AppIds 7zip.7zip,"Plex Client"
It installs from the winget source only (never the Microsoft Store) with the winget that
ships in Windows. Apps winget doesn't have open their download page at the end.
Never copy winget.exe into System32: that broke winget on every PC built that way.

# Office
InstallOffice.ps1 downloads the current Office Deployment Tool (falls back to Office\setup.exe
if one was included) and installs from Office\office.xml, always elevated: Office setup fails
with "couldn't find the specified configuration file" (0-2048) if it elevates itself.
