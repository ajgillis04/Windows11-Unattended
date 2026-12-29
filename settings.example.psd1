# Copy this file to settings.local.psd1 (git ignores it) and fill in your own values.
# Paths are relative to the repo folder unless you give a full path.
@{
    # Build-Win11Iso.ps1
    StockIso       = 'iso\Win11_26H2_English_x64.iso'        # from microsoft.com/software-download/windows11
    OutputIso      = 'build\Win11_26H2_English_x64-custom.iso'
    WorkFolder     = 'build\Windows 11'                      # the unpacked media; also used for USB, NAS and PXE copies
    Oscdimg        = 'tools\oscdimg.exe'                     # from the Windows ADK (Deployment Tools)

    # Microsoft's generic Windows 11 Pro install key: picks the Pro edition, does not activate.
    # Put your own key here if you have one.
    ProductKey     = 'VK7JG-NPHTM-C97JM-9MPGT-3V66T'
    OfficeKey      = ''                                      # Office 2024 volume key; empty = office.xml gets no key
    OfficeSetupExe = ''                                      # optional: Office Deployment Tool setup.exe used only if the build can't download the current one
    TimeZone       = 'Eastern Standard Time'                 # see: tzutil /l
    WifiSsid       = ''                                      # empty = no Wi-Fi profile is added
    WifiPassword   = ''

    # "Remote help (SSH)" on the app checklist: turns on the OpenSSH server with only these
    # public keys, accepted only from these networks (plus the PC's own subnet). Empty = item hidden.
    SupportSshKeys     = @()                                 # e.g. @('ssh-ed25519 AAAA... helper-laptop')
    SupportSshNetworks = ''                                  # e.g. '192.168.1.0/24,10.0.0.0/24'
                                                             # (also used for the "Remote Desktop + shadow" item)

    # Build log: at "Build complete" (and after the post-restart update pass) the build saves
    # BuildResults, every log and a hardware/software inventory (it includes product keys)
    # to <BuildLogShare>\<PCNAME>-<date>. Use an account that can only write there.
    # Empty share = kept on the PC (C:\Windows\Setup\BuildLog) and the USB stick's BuildLogs folder.
    BuildLogShare    = ''                                    # e.g. '\\192.168.1.10\Software\BuildLogs'
    BuildLogUser     = ''                                    # e.g. 'buildlogs' (the server name is added)
    BuildLogPassword = ''

    # "Intel chipset drivers" / "AMD chipset drivers" checklist items, ticked by themselves on a
    # matching CPU. Neither is in winget: download the installers once and point to them here.
    # Wildcards are fine: the newest matching file is used, so updating = saving the new download there.
    #   Intel: https://www.intel.com/content/www/us/en/download/19347/chipset-inf-utility.html
    #   AMD:   https://www.amd.com/en/support/downloads/drivers.html/chipsets/am5/x870e.html (any Ryzen board), or the same
    #          AMD-signed file at https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/
    IntelChipsetExe = ''                                     # e.g. 'drivers\SetupChipset*.exe' (intel.com, Chipset INF Utility)
    AmdChipsetExe   = ''                                     # e.g. 'drivers\amd_chipset_software*.exe' (amd.com, Chipset Drivers)

    # Build-PxeFiles.ps1 (network install, optional)
    PxeServer      = '192.168.1.10'                          # the machine running the PXE container + SMB share
    PxeShare       = 'win11'
    PxeUser        = 'pxe'
    PxePassword    = ''                                      # letters and digits only, 16 or more
    PxeEdition     = 'Windows 11 Pro'                        # image name to install (skips Setup's edition page)

    # Publish-Build.ps1: where each new build is copied (leave out the ones you don't use).
    # The SSH targets use a key with no passphrase; the account needs write access to the folders.
    PublishUsbLabel = 'WIN11'                                # volume label of the stick's FAT32 partition
    PublishNas = @{
        Ssh       = 'admin@nas.example'
        Key       = '~\.ssh\id_ed25519'
        IsoFolder = '/share/Software/Windows 11'             # the ISO goes here
        Extracted = '/share/Software/Windows 11/Extracted'   # the unpacked build goes here
    }
    PublishPxe = @{
        Ssh   = 'pi@192.168.1.10'
        Key   = '~\.ssh\id_ed25519'
        Tftp  = '/srv/pxe/tftp'                              # the PXE container's tftp folder
        Share = '/srv/pxe/win11'                             # the folder behind the PxeShare SMB share
    }

    # Monthly updates built into the image (tools\Get-WindowsUpdates.ps1, Build-Win11Iso.ps1)
    UpdateVersion  = '26H2'                                  # Windows 11 version of the stock ISO
    UpdatesFolder  = 'updates'                               # where the downloaded updates go (git-ignored)
    UpdateEditions = @('Windows 11 Pro')                     # editions kept in the image (default: PxeEdition)

    # Monthly task (tools\Invoke-MonthlyBuild.ps1): who gets the result, and how it's sent.
    # NotifyCommand gets the message (with To/Subject headers) on standard input, like sendmail -t.
    NotifyTo       = ''                                      # e.g. 'you@example.com'
    NotifyCommand  = ''                                      # e.g. 'ssh -i %USERPROFILE%\.ssh\id_ed25519 -o BatchMode=yes admin@nas.example /usr/sbin/sendmail -t'
}
