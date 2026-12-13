<#
.SYNOPSIS
    WinLab step 1: base OS configuration shared by every lab server.

.DESCRIPTION
    Idempotent; safe to re-run with `vagrant provision --provision-with bootstrap`.
      - records the lab role (baseline / updated)
      - time zone, grows C: to the full virtual disk
      - Windows Update: automatic installation disabled on every VM
      - network profile Private, firewall rules for RDP / ICMP / WinRM (local subnet)
      - optional WinRM hardening (no Basic auth, no unencrypted traffic)
      - usability: Server Manager pop-up, IE ESC, power plan
      - reports evaluation licence status and VirtIO guest integration
#>
[CmdletBinding()]
param(
    [ValidateSet('baseline', 'updated')][string]$Role = 'baseline',
    [string]$VmName = $env:COMPUTERNAME,
    [string]$TimeZone = 'UTC',
    [switch]$HardenWinRM,
    [switch]$DisableIEEsc
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$rc = Invoke-LabMain -Name 'bootstrap' -Description "Base configuration for $VmName (role: $Role)" -Body {

    Write-LabStep 'Lab identity'
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Write-LabInfo ("{0} ({1}), build {2}.{3}" -f $cv.ProductName, $cv.InstallationType, $cv.CurrentBuildNumber, $cv.UBR)
    Save-LabState -Key 'role' -Data ([ordered]@{
        role          = $Role
        vmName        = $VmName
        computerName  = $env:COMPUTERNAME
        provisionedAt = (Get-Date).ToUniversalTime().ToString('o')
    })
    Write-LabOk "role '$Role' recorded in C:\lab\state\role.json"

    Write-LabStep 'Time zone'
    if ((Get-TimeZone).Id -ne $TimeZone) {
        Set-TimeZone -Id $TimeZone
        Write-LabOk "time zone set to $TimeZone"
    } else {
        Write-LabOk "time zone already $TimeZone"
    }

    Write-LabStep 'System disk'
    $part = Get-Partition -DriveLetter C
    $max  = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
    if (($max - $part.Size) -gt 256MB) {
        Resize-Partition -DriveLetter C -Size $max
        Write-LabOk ("C: extended from {0:N1} GB to {1:N1} GB" -f ($part.Size / 1GB), ($max / 1GB))
    } else {
        Write-LabOk ("C: already uses the whole disk ({0:N1} GB)" -f ($part.Size / 1GB))
    }

    Write-LabStep 'Windows Update policy'
    Set-LabRegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' `
        -Name 'NoAutoUpdate' -Value 1 -Label 'automatic updates disabled (NoAutoUpdate)'
    if ($Role -eq 'updated') {
        Write-LabInfo 'updates are installed explicitly by install-updates.ps1'
    } else {
        Write-LabInfo 'baseline keeps the patch level of the installation media'
    }

    Write-LabStep 'Network'
    $nlKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\CurrentVersion\NetworkList\Signatures\010103000F0000F0010000000F0000F0C967A3643C3AD745950DA7859209176EF5B87C875FA20DF21951640E807D7C24'
    Set-LabRegistryValue -Path $nlKey -Name 'Category' -Value 1 -Label 'unidentified networks -> Private'
    $public = @(Get-NetConnectionProfile | Where-Object NetworkCategory -eq 'Public')
    foreach ($p in $public) {
        Set-NetConnectionProfile -InterfaceIndex $p.InterfaceIndex -NetworkCategory Private
        Write-LabOk "$($p.InterfaceAlias): Public -> Private"
    }
    foreach ($ip in Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -ne '127.0.0.1' }) {
        $mac = (Get-NetAdapter -InterfaceIndex $ip.InterfaceIndex -ErrorAction SilentlyContinue).MacAddress
        Write-LabInfo ("{0,-22} {1,-16} {2}" -f $ip.InterfaceAlias, $ip.IPAddress, $mac)
    }

    Write-LabStep 'Remote access'
    Set-LabRegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' `
        -Name 'fDenyTSConnections' -Value 0 -Label 'Remote Desktop enabled'
    Set-LabRegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' `
        -Name 'UserAuthentication' -Value 1 -Label 'RDP Network Level Authentication'
    Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
    Write-LabOk 'Remote Desktop firewall group enabled'
    Set-LabFirewallRule -Name 'WinLab-ICMPv4-In' -DisplayName 'WinLab ICMPv4 echo (ping)' -Protocol ICMPv4 -IcmpType '8'
    Set-LabFirewallRule -Name 'WinLab-WinRM-HTTP' -DisplayName 'WinLab WinRM (HTTP-In)' -LocalPort '5985'

    if ($HardenWinRM) {
        $unenc = (Get-Item WSMan:\localhost\Service\AllowUnencrypted).Value
        $basic = (Get-Item WSMan:\localhost\Service\Auth\Basic).Value
        if ($unenc -eq 'true')  { Set-Item WSMan:\localhost\Service\AllowUnencrypted -Value $false -Force }
        if ($basic -eq 'true')  { Set-Item WSMan:\localhost\Service\Auth\Basic -Value $false -Force }
        Write-LabOk 'WinRM: Basic auth off, unencrypted traffic refused (Negotiate/Kerberos only)'
    } else {
        Write-LabSkip 'WinRM hardening disabled in config/lab.yml'
    }

    Write-LabStep 'Usability'
    Set-LabRegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\ServerManager' -Name 'DoNotOpenServerManagerAtLogon' -Value 1 `
        -Label 'Server Manager pop-up at logon disabled'
    if ($DisableIEEsc) {
        Set-LabRegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A7-37EF-4b3f-8CFC-4F3A74704073}' `
            -Name 'IsInstalled' -Value 0 -Label 'IE Enhanced Security (administrators) off'
        Set-LabRegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A8-37EF-4b3f-8CFC-4F3A74704073}' `
            -Name 'IsInstalled' -Value 0 -Label 'IE Enhanced Security (users) off'
    }
    & powercfg.exe /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c
    Write-LabOk 'power plan: High performance'

    Write-LabStep 'Evaluation licence'
    $lic = Get-LabLicenseInfo
    if ($lic) {
        Write-LabInfo ("{0}" -f $lic.Name)
        Write-LabInfo ("status: {0}, {1} day(s) remaining" -f $lic.LicenseStatusText, $lic.DaysLeft)
        if ($lic.IsEvaluation -and $lic.DaysLeft -lt 15) {
            Write-LabWarn 'evaluation period nearly over: rebuild the box, or run "slmgr /rearm" (up to 5 times) and reboot'
        } else {
            Write-LabOk 'licence state readable'
        }
    } else {
        Write-LabWarn 'could not read licensing information'
    }

    Write-LabStep 'Guest integration'
    $ga = Get-Service -Name 'QEMU-GA' -ErrorAction SilentlyContinue
    if ($ga) { Write-LabOk "QEMU guest agent: $($ga.Status)" } else { Write-LabWarn 'QEMU guest agent not installed' }
    $nic = @(Get-NetAdapter | Where-Object { $_.InterfaceDescription -match 'VirtIO|Red Hat' })
    if ($nic.Count -gt 0) {
        Write-LabOk ("VirtIO network adapters: {0}" -f $nic.Count)
    } else {
        Write-LabWarn 'no VirtIO network adapter detected'
    }
    $disk = Get-Disk | Where-Object { $_.FriendlyName -match 'VirtIO|Red Hat' -or $_.BusType -eq 'SCSI' } | Select-Object -First 1
    if ($disk) { Write-LabOk ("system disk on {0} ({1})" -f $disk.FriendlyName, $disk.BusType) }
}
exit $rc
