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
    OfficeSetupExe = ''                                      # optional offline Office Deployment Tool setup.exe
    TimeZone       = 'Eastern Standard Time'                 # see: tzutil /l
    WifiSsid       = ''                                      # empty = no Wi-Fi profile is added
    WifiPassword   = ''

    # Build-PxeFiles.ps1 (network install, optional)
    PxeServer      = '192.168.1.10'                          # the machine running the PXE container + SMB share
    PxeShare       = 'win11'
    PxeUser        = 'pxe'
    PxePassword    = ''                                      # letters and digits only, 16 or more
}
