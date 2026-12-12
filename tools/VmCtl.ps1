# Test-VM helper: screenshot the VM console, send keys or click, through Hyper-V WMI.
param(
    [string]$VMName = 'Win11-Unattend-Test',
    [string]$Text,                 # ASCII text to type
    [string]$TextFile,             # or read the text to type from a file (no quoting problems)
    [int[]]$Key,                   # virtual key codes to press, e.g. 13 = Enter, 9 = Tab, 32 = Space
    [int[]]$Click,                 # left-click at X,Y (screen pixels), e.g. -Click 819,631
    [switch]$Shot,
    [string]$Out = 'C:\temp\vmtest\screen.png',
    [int]$W = 1024, [int]$H = 768
)
$ns = 'root\virtualization\v2'
$vm = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "ElementName='$VMName'"
if (-not $vm) { throw "VM $VMName not found" }

if ($TextFile) { $Text = (Get-Content $TextFile -Raw).TrimEnd() }
if ($Text -or $Key) {
    $kb = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_Keyboard
    if ($Text) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeText -Arguments @{ asciiText = $Text }) }
    foreach ($k in $Key) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{ keyCode = [uint32]$k }); Start-Sleep -Milliseconds 300 }
}

if ($Click) {
    # For windows the keyboard doesn't reach (a WinForms dialog behind a console, for example)
    $mouse = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_SyntheticMouse
    [void](Invoke-CimMethod -InputObject $mouse -MethodName SetAbsolutePosition -Arguments @{ horizontalPosition = [int]$Click[0]; verticalPosition = [int]$Click[1] })
    Start-Sleep -Milliseconds 300
    [void](Invoke-CimMethod -InputObject $mouse -MethodName ClickButton -Arguments @{ buttonIndex = [int]1 })
}

if ($Shot) {
    $vsms = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService
    $vssd = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData |
        Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized'
    $r = Invoke-CimMethod -InputObject $vsms -MethodName GetVirtualSystemThumbnailImage -Arguments @{ TargetSystem = $vssd; WidthPixels = [uint16]$W; HeightPixels = [uint16]$H }
    $bytes = [byte[]]$r.ImageData
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap($W, $H, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
    $bd = $bmp.LockBits((New-Object System.Drawing.Rectangle(0, 0, $W, $H)), 'WriteOnly', $bmp.PixelFormat)
    [System.Runtime.InteropServices.Marshal]::Copy($bytes, 0, $bd.Scan0, [Math]::Min($bytes.Length, $bd.Stride * $H))
    $bmp.UnlockBits($bd)
    New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
    $bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    "saved $Out"
}
