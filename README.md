# Windows 11 Unattended

A hands-off Windows 11 install: boot the USB stick (or the network), answer three questions,
and the PC comes up with no Microsoft account, no Store junk, your apps installed and
Windows Update done.

**Guide with screenshots: [Wiki](https://github.com/ajgillis04/Windows11-Unattended/wiki)**

## What you get
- Setup skips the language, edition and licence pages, and the TPM / Secure Boot / RAM checks.
- **Nothing is wiped by accident**: Setup stops at the disk page so you pick the drive.
  (It skips it only on a PC with a single internal disk that has no partitions.)
- **All questions up front**, during Setup: computer name, username, the app checklist, and a
  password only if you tick Remote Desktop. Then walk away: a **local account** (no Microsoft
  account, no online pages) that signs in by itself, and the PC stays awake until it's done.
- First logon: Wi-Fi profile, time zone, removes the preinstalled Store apps and some
  optional features, clean Start menu, privacy and Explorer settings.
- **App checklist**: tick what you want, it installs with winget (winget source only, never the
  Store). Office 2024 through the Office Deployment Tool. Optional remote help: key-only SSH,
  and Remote Desktop with shadowing.
- **Drivers**: on Dell, Lenovo and HP PCs the maker's own tool installs the drivers (drivers only,
  never BIOS) and is removed again; then Windows Update, which also brings drivers.
- **BuildResults.txt** with the errors of every step and any device still missing a driver,
  with the hardware ID to search for. It, a hardware summary and all the logs are copied to a
  network share (or the USB stick) per PC.
- **One more Windows Update pass** by itself after the final restart; its results are added to
  BuildResults.
- **No surprise BitLocker**: automatic drive encryption is off (with a local account the
  recovery key would be saved nowhere).

## Quick start
1. Get a Windows 11 ISO from <https://www.microsoft.com/software-download/windows11> into `iso\`,
   and `oscdimg.exe` (Windows ADK, Deployment Tools) into `tools\`.
2. `copy settings.example.psd1 settings.local.psd1` and fill in your keys, time zone and Wi-Fi.
   `settings.local.psd1` is git-ignored: your keys and passwords never go in the repo.
3. In an elevated PowerShell: `powershell -ExecutionPolicy Bypass -File tools\Build-Win11Iso.ps1`
4. Put the ISO on a USB stick (see the wiki) or test it in Hyper-V first.
5. Later builds: `tools\Publish-Build.ps1` updates the USB stick, a NAS copy and the network
   install server in one go, copying only what changed.

## Chipset drivers (optional, a download now and then)
Intel's and AMD's chipset installers aren't in winget, so the build carries them. Save each
into `drivers\` (git-ignored); the newest file there is used, and the build warns when it's
over a year old. Then rebuild.
- Intel Chipset INF Utility (`SetupChipset.exe`):
  <https://www.intel.com/content/www/us/en/download/19347/chipset-inf-utility.html>
- AMD Chipset Software (`amd_chipset_software_<version>.exe`):
  <https://www.amd.com/en/support/downloads/drivers.html/chipsets/am5/x870e.html> (one installer for every
  Ryzen board; pick Windows 11). Mirror of the same signed file: <https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/>

The checklist ticks the matching one by itself (and Intel Driver & Support Assistant on Intel
PCs, which keeps Intel drivers current afterwards).

## Layout
| Path | What |
|---|---|
| `media\autounattend.xml` | answer file (placeholders filled in at build time) |
| `media\sources\$OEM$\$$\Setup\Scripts\` | the scripts Setup copies to `C:\Windows\Setup\Scripts` |
| `media\ReadmeWin11.txt` | short readme that goes on the stick |
| `tools\Build-Win11Iso.ps1` | stock ISO + media + settings -> custom ISO |
| `tools\Build-PxeFiles.ps1` | files for the network install (PXE container in [GillisDockerDepot](https://github.com/ajgillis04/GillisDockerDepot)) |
| `tools\Publish-Build.ps1` | copies a build to the USB stick, a NAS folder and the PXE server |
| `tools\VmCtl.ps1`, `tools\vmkeys.ps1` | screenshot / type into a Hyper-V test VM |

Thanks to <https://schneegans.de/windows/unattend-generator/> for the answer-file reference.
