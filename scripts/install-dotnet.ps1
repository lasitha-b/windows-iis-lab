<#
.SYNOPSIS
    WinLab step 2: .NET Framework 4.8 and ASP.NET 4.x prerequisites.

.DESCRIPTION
    Windows Server 2022 ships .NET Framework 4.8 in-box, so normally this only
    enables the 4.x features and verifies the runtime. If an older release is
    ever found (custom media), the official offline installer is downloaded and
    run. Idempotent.
#>
[CmdletBinding()]
param(
    [int]$MinimumRelease = 528040,     # 4.8
    [string]$OfflineInstallerUrl = 'https://go.microsoft.com/fwlink/?linkid=2088631',
    [string]$InstallerDirectory = 'C:\lab\installers'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$rc = Invoke-LabMain -Name 'install-dotnet' -Description '.NET Framework 4.8 and ASP.NET 4.x' -Body {

    Write-LabStep 'Detect .NET Framework 4.x'
    $before = Get-LabDotNetInfo
    Write-LabInfo ("release {0} = .NET Framework {1} (clr.dll {2})" -f $before.Release, $before.Version, $before.ClrDllVersion)

    Write-LabStep 'Windows features'
    $null = Install-LabWindowsFeature -Name 'NET-Framework-45-Features', 'NET-Framework-45-Core', 'NET-Framework-45-ASPNET'

    Write-LabStep ".NET Framework release >= $MinimumRelease"
    if ($before.Release -ge $MinimumRelease) {
        Write-LabOk ".NET Framework $($before.Version) present (in-box), nothing to install"
    } else {
        New-Item -ItemType Directory -Force -Path $InstallerDirectory | Out-Null
        $exe = Join-Path $InstallerDirectory 'ndp48-x86-x64-allos-enu.exe'
        if (-not (Test-Path $exe)) {
            Write-LabInfo "downloading offline installer from $OfflineInstallerUrl"
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $OfflineInstallerUrl -OutFile $exe -UseBasicParsing
        }
        $sig = Get-AuthenticodeSignature -FilePath $exe
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
            throw "installer signature check failed: $($sig.Status) $($sig.SignerCertificate.Subject)"
        }
        Write-LabOk 'installer signed by Microsoft'
        $p = Start-Process -FilePath $exe -ArgumentList '/q', '/norestart' -Wait -PassThru
        switch ($p.ExitCode) {
            0       { Write-LabOk '.NET Framework 4.8 installed' }
            { $_ -in 1641, 3010 } { Write-LabWarn '.NET Framework 4.8 installed; restart required' }
            default { throw ".NET Framework installer failed with exit code $($p.ExitCode)" }
        }
    }

    Write-LabStep 'Verify runtime'
    $after = Get-LabDotNetInfo
    if ($after.Release -lt $MinimumRelease) { throw ".NET Framework release $($after.Release) is below $MinimumRelease" }
    Write-LabOk ("release {0} = .NET Framework {1}" -f $after.Release, $after.Version)
    $fw = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319'
    foreach ($f in 'clr.dll', 'System.Web.dll', 'webengine4.dll', 'aspnet_regiis.exe') {
        $path = Join-Path $fw $f
        if (Test-Path $path) { Write-LabOk ("{0,-18} {1}" -f $f, (Get-LabFileVersion -Path $path)) }
        else { throw "missing $path" }
    }
    Save-LabState -Key 'dotnet' -Data $after
}
exit $rc
