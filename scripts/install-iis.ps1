<#
.SYNOPSIS
    WinLab step 3: IIS web server with ASP.NET 4.x, Windows Authentication and
    the IIS Management Console.

.DESCRIPTION
    Installs the role services listed in LabCommon (Get-LabRequiredFeatures),
    makes sure W3SVC/WAS run, and checks the default site answers. Idempotent.
#>
[CmdletBinding()]
param(
    [string[]]$AdditionalFeatures = @()
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$rc = Invoke-LabMain -Name 'install-iis' -Description 'IIS + ASP.NET 4.x + Windows Authentication + Management Console' -Body {

    Write-LabStep 'IIS role services'
    $features = @(Get-LabRequiredFeatures | Where-Object { $_ -like 'Web-*' }) + $AdditionalFeatures
    $result = Install-LabWindowsFeature -Name $features
    if ($result.RestartNeeded) { Write-LabWarn 'reboot pending after IIS installation (Vagrant reboots on the next run)' }

    Write-LabStep 'IIS services'
    foreach ($svc in 'WAS', 'W3SVC') {
        $s = Get-Service -Name $svc
        if ($s.StartType -ne 'Automatic') { Set-Service -Name $svc -StartupType Automatic }
        if ($s.Status -ne 'Running') { Start-Service -Name $svc; $s.Refresh() }
        if ((Get-Service -Name $svc).Status -ne 'Running') { throw "$svc is not running" }
        Write-LabOk "$svc running (automatic start)"
    }

    Write-LabStep 'Verify installation'
    $inetStp = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\InetStp'
    Write-LabOk ("IIS {0}.{1} ({2})" -f $inetStp.MajorVersion, $inetStp.MinorVersion, $inetStp.VersionString)
    $inetmgr = Join-Path $env:windir 'System32\inetsrv\InetMgr.exe'
    if (Test-Path $inetmgr) { Write-LabOk 'IIS Management Console (InetMgr.exe) present' } else { throw 'InetMgr.exe missing' }
    $authsspi = Join-Path $env:windir 'System32\inetsrv\authsspi.dll'
    if (Test-Path $authsspi) { Write-LabOk 'Windows Authentication module (authsspi.dll) present' } else { throw 'authsspi.dll missing' }
    Import-Module WebAdministration
    $modules = @(Get-WebGlobalModule | ForEach-Object Name)
    foreach ($m in 'WindowsAuthenticationModule', 'IsapiModule', 'ManagedEngineV4.0_64bit') {
        if ($modules -contains $m) { Write-LabOk "global module $m registered" } else { throw "global module $m not registered" }
    }

    $probe = Invoke-LabHttpProbe -Uri 'http://localhost/'
    if ($probe.StatusCode -eq 200) { Write-LabOk 'Default Web Site answers on http://localhost/' }
    else { Write-LabWarn ("Default Web Site probe: HTTP {0} {1}" -f $probe.StatusCode, $probe.Error) }

    Save-LabState -Key 'iis' -Data ([ordered]@{
        version  = $inetStp.VersionString
        features = @($features)
        checkedAt = (Get-Date).ToUniversalTime().ToString('o')
    })
}
exit $rc
