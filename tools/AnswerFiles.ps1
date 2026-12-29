<#
  AnswerFiles.ps1 - dot-sourced by Build-PxeFiles.ps1 and Build-Win11Iso.ps1.

  New-RunAnswerFile makes, from the build's autounattend.xml, the answer file for Setup
  started with "setup.exe /unattend:" (network install, and the USB/ISO auto-disk start):
    - UseConfigurationSet removed: Setup started that way validates strictly and fails
      the whole file on it ($OEM$ is found under sources\ anyway)
    - the edition named (InstallFrom /IMAGE/NAME), or Setup shows its edition page
    - with -WipeDisk N: DiskConfiguration + InstallTo for that disk, which is wiped
#>
function New-RunAnswerFile {
  param(
    [Parameter(Mandatory)][string]$Build,      # build folder (autounattend.xml, sources\install.*)
    [Parameter(Mandatory)][string]$Path,       # file to write
    [string]$Edition = 'Windows 11 Pro',
    [int]$WipeDisk = -1
  )
  $xml = Get-Content -LiteralPath "$Build\autounattend.xml" -Raw
  $xml = [regex]::Replace($xml, '\s*<UseConfigurationSet>[^<]*</UseConfigurationSet>', '')

  $imageFile = @("$Build\sources\install.wim", "$Build\sources\install.esd") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $imageFile) { throw "No install.wim or install.esd in $Build\sources" }
  if (-not $script:ImageNames) { $script:ImageNames = @(Get-WindowsImage -ImagePath $imageFile | ForEach-Object ImageName) }
  if ($script:ImageNames -notcontains $Edition) { throw "Edition '$Edition' is not in $imageFile (has: $($script:ImageNames -join ', '))" }
  $ed = [Security.SecurityElement]::Escape($Edition)

  $installTo = ''
  $disk = ''
  if ($WipeDisk -ge 0) {
    $installTo = "`r`n        <InstallTo><DiskID>$WipeDisk</DiskID><PartitionID>3</PartitionID></InstallTo>"
    $disk = @"
    <DiskConfiguration>
      <Disk wcm:action="add">
        <DiskID>$WipeDisk</DiskID>
        <WillWipeDisk>true</WillWipeDisk>
        <CreatePartitions>
          <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>300</Size></CreatePartition>
          <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
          <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
        </CreatePartitions>
        <ModifyPartitions>
          <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
          <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID></ModifyPartition>
          <ModifyPartition wcm:action="add"><Order>3</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition>
        </ModifyPartitions>
      </Disk>
    </DiskConfiguration>

"@
  }
  $image = @"
    <ImageInstall>
      <OSImage>
        <InstallFrom>
          <MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>$ed</Value></MetaData>
        </InstallFrom>$installTo
      </OSImage>
    </ImageInstall>

"@
  $marker = '<!-- No DiskConfiguration on purpose'
  if ($xml.IndexOf($marker) -lt 0) { throw 'marker comment not found in autounattend.xml' }
  $note = if ($WipeDisk -ge 0) { "    <!-- Used ONLY when disk $WipeDisk is the PC's one internal disk and has no partitions. Original note:" + $marker.Substring(4) } else { $marker }
  $xml = $xml.Replace($marker, $disk + $image + $note)
  $null = [xml]$xml   # must still parse
  Set-Content -LiteralPath $Path -Value $xml -Encoding UTF8
}
