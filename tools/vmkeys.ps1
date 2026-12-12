param([string]$VMName="PXE-Test",[string]$TextFile,[switch]$ShiftF10,[string]$Text,[switch]$Enter)
$ns='root\virtualization\v2'
$vm=Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "ElementName='$VMName'"
$kb=Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_Keyboard
if ($ShiftF10) {
  [void](Invoke-CimMethod -InputObject $kb -MethodName PressKey -Arguments @{keyCode=[uint32]16})
  [void](Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{keyCode=[uint32]121})
  [void](Invoke-CimMethod -InputObject $kb -MethodName ReleaseKey -Arguments @{keyCode=[uint32]16})
  Start-Sleep 3
}
if ($TextFile) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{keyCode=[uint32]27}); $Text = (Get-Content $TextFile -Raw).TrimEnd() }
if ($Text) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeText -Arguments @{asciiText=$Text}) }
if ($Enter) { [void](Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{keyCode=[uint32]13}) }
