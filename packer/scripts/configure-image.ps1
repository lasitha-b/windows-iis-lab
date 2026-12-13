<#
.SYNOPSIS
    Image build step 1: settings every WinLab VM should start with.
    Runs elevated through Packer's WinRM connection.
#>
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" }
function Ok([string]$m)   { Write-Host "    [ OK ] $m" }
function Warn([string]$m) { Write-Host "    [WARN] $m" }

function Set-Reg([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

Step 'Windows Update: no automatic installation'
# The box stays at the ISO's patch level. The "updated" VM installs updates on
# purpose through scripts/install-updates.ps1.
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoUpdate' 1
Ok 'NoAutoUpdate=1'

Step 'Power and clock'
& powercfg.exe /hibernate off
& powercfg.exe /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c   # High performance
# libvirt presents the RTC as UTC.
Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation' 'RealTimeIsUniversal' 1
Ok 'hibernation off, high-performance plan, RTC = UTC'

Step 'Server Manager and logon'
Set-Reg 'HKLM:\SOFTWARE\Microsoft\ServerManager' 'DoNotOpenServerManagerAtLogon' 1
Get-ScheduledTask -TaskName 'ServerManager' -ErrorAction SilentlyContinue | Disable-ScheduledTask | Out-Null
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-Reg $winlogon 'AutoAdminLogon' '0' 'String'
Remove-ItemProperty -Path $winlogon -Name 'DefaultPassword' -ErrorAction SilentlyContinue
Remove-ItemProperty -Path $winlogon -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
Ok 'Server Manager pop-up disabled, auto-logon removed'

Step 'VirtIO drivers and guest agent'
$drivers = @(Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.Manufacturer -match 'Red Hat' })
foreach ($d in $drivers | Sort-Object DeviceName -Unique) {
    Ok ("{0} {1}" -f $d.DeviceName, $d.DriverVersion)
}
if (-not ($drivers | Where-Object { $_.DeviceName -match 'Ethernet|Network' })) { Warn 'VirtIO network driver not found' }
$ga = Get-Service -Name 'QEMU-GA' -ErrorAction SilentlyContinue
if ($ga) { Set-Service -Name 'QEMU-GA' -StartupType Automatic; Ok "QEMU guest agent: $($ga.Status)" } else { Warn 'QEMU guest agent not installed' }

Step 'Box metadata'
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$info = [ordered]@{
    builtAt          = (Get-Date).ToUniversalTime().ToString('o')
    productName      = $cv.ProductName
    editionId        = $cv.EditionID
    installationType = $cv.InstallationType
    build            = '{0}.{1}' -f $cv.CurrentBuildNumber, $cv.UBR
    imageIndex       = $env:WINLAB_IMAGE_INDEX
}
New-Item -ItemType Directory -Force -Path 'C:\ProgramData\WinLab' | Out-Null
$json = $info | ConvertTo-Json
[IO.File]::WriteAllText('C:\ProgramData\WinLab\box-info.json', $json, (New-Object Text.UTF8Encoding($false)))
Ok ("{0} {1} build {2}" -f $info.productName, $info.installationType, $info.build)
