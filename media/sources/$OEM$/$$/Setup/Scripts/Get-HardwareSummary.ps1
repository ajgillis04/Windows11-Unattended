# =====================================================================
# Get-HardwareSummary.ps1
# Writes Hardware.md: what's inside this PC (no keys, accounts or files).
# Used by CheckForErrors.ps1 for the build log; also fine to run by hand:
#   powershell -ExecutionPolicy Bypass -File Get-HardwareSummary.ps1 -Path C:\Temp\Hardware.md
# =====================================================================
param([string]$Path = "$env:TEMP\Hardware.md")

function Get-GB([double]$bytes) { "{0:N0} GB" -f ($bytes / 1GB) }
$md = New-Object System.Collections.Generic.List[string]
$cs   = Get-CimInstance Win32_ComputerSystem
$prod = Get-CimInstance Win32_ComputerSystemProduct
$bios = Get-CimInstance Win32_BIOS
$base = Get-CimInstance Win32_BaseBoard
$os   = Get-CimInstance Win32_OperatingSystem
$cv   = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

$md.Add("# $env:COMPUTERNAME hardware")
$md.Add("")
$md.Add("Taken $(Get-Date -Format 'yyyy-MM-dd HH:mm') at the end of the Windows build.")
$md.Add("")
$md.Add("| | |")
$md.Add("|---|---|")
$md.Add("| Computer | $("$($cs.Manufacturer)".Trim()) $("$($cs.Model)".Trim()) $(if ($prod.Version -and $cs.Manufacturer -match 'Lenovo') { "($($prod.Version))" }) |")
$md.Add("| Serial number | $("$($bios.SerialNumber)".Trim()) |")
$md.Add("| Motherboard | $("$($base.Manufacturer)".Trim()) $("$($base.Product)".Trim()) |")
$md.Add("| BIOS | $("$($bios.Manufacturer)".Trim()) $($bios.SMBIOSBIOSVersion), $(if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') }) |")
$md.Add("| Windows | $($os.Caption) $($cv.DisplayVersion), build $($cv.CurrentBuild).$($cv.UBR) |")
$md.Add("| Firmware | $(try { if (Confirm-SecureBootUEFI -ErrorAction Stop) { 'UEFI, Secure Boot on' } else { 'UEFI, Secure Boot off' } } catch { 'Legacy BIOS or unknown' }) |")
$tpm = try { Get-CimInstance -Namespace root\cimv2\security\microsofttpm -ClassName Win32_Tpm -ErrorAction Stop } catch { $null }
$md.Add("| TPM | $(if ($tpm) { "$($tpm.SpecVersion -split ',' | Select-Object -First 1), maker $($tpm.ManufacturerIdTxt)" } else { 'none found' }) |")
$md.Add("")

$md.Add("## Processor and memory")
foreach ($c in Get-CimInstance Win32_Processor) { $md.Add("- $("$($c.Name)".Trim()): $($c.NumberOfCores) cores, $($c.NumberOfLogicalProcessors) threads") }
$md.Add("- Memory: $(Get-GB $cs.TotalPhysicalMemory) usable")
foreach ($m in Get-CimInstance Win32_PhysicalMemory) {
    $md.Add("  - $($m.DeviceLocator): $(Get-GB $m.Capacity) $("$($m.Manufacturer)".Trim()) $("$($m.PartNumber)".Trim()) at $($m.ConfiguredClockSpeed) MT/s")
}
$slots = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum
if ($slots) { $md.Add("  - Slots: $slots") }
$md.Add("")

$md.Add("## Drives")
foreach ($d in Get-PhysicalDisk | Sort-Object DeviceId) {
    $md.Add("- $($d.FriendlyName): $(Get-GB $d.Size) $($d.MediaType) $($d.BusType), serial $("$($d.SerialNumber)".Trim()), health $($d.HealthStatus)")
}
foreach ($v in Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } | Sort-Object DriveLetter) {
    $md.Add("  - $($v.DriveLetter): $(Get-GB $v.Size), $(Get-GB $v.SizeRemaining) free")
}
$md.Add("")

$md.Add("## Graphics, sound, network")
foreach ($g in Get-CimInstance Win32_VideoController) { $md.Add("- Graphics: $($g.Name), driver $($g.DriverVersion)") }
foreach ($a in Get-CimInstance Win32_SoundDevice) { $md.Add("- Sound: $($a.Name)") }
foreach ($n in Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Sort-Object Name) {
    $md.Add("- Network: $($n.InterfaceDescription), MAC $($n.MacAddress), $($n.Status)$(if ($n.Status -eq 'Up') { " at $($n.LinkSpeed)" })")
}
$md.Add("")

$md.Add("## Battery and screens")
$bat = @(Get-CimInstance Win32_Battery)
$md.Add($(if ($bat.Count) { "- Battery: $(($bat | ForEach-Object { $_.Name }) -join ', ')" } else { "- No battery (desktop)" }))
foreach ($s in Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction SilentlyContinue) {
    $name = (($s.UserFriendlyName | Where-Object { $_ }) | ForEach-Object { [char]$_ }) -join ''
    $make = (($s.ManufacturerName | Where-Object { $_ }) | ForEach-Object { [char]$_ }) -join ''
    $md.Add("- Screen: $make $name")
}

Set-Content -Path $Path -Value $md -Encoding UTF8
$Path
