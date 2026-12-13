<#
.SYNOPSIS
    Shared helpers for the WinLab provisioning scripts (Windows PowerShell 5.1).

.DESCRIPTION
    - consistent status output:  ==> step,  [ OK ]  [INFO]  [WARN]  [FAIL]  [SKIP]
    - per-script transcript in C:\lab\logs\<name>.log
    - Invoke-LabMain: one try/catch wrapper that prints the error, the failing
      line and the stack, and returns the exit code for the calling script
    - idempotent helpers for features, registry values and firewall rules
    - small JSON state store in C:\lab\state, read by collect-inventory.ps1

    Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

$script:LabRoot    = 'C:\lab'
$script:LabContext = @{ Name = ''; Started = Get-Date; Warnings = 0; Transcript = $false }

# ----------------------------------------------------------------- output

function Write-LabStep { param([string]$Message) Write-Host ''; Write-Host "==> $Message" }
function Write-LabInfo { param([string]$Message) Write-Host "    [INFO] $Message" }
function Write-LabOk   { param([string]$Message) Write-Host "    [ OK ] $Message" }
function Write-LabSkip { param([string]$Message) Write-Host "    [SKIP] $Message" }
function Write-LabFail { param([string]$Message) Write-Host "    [FAIL] $Message" }
function Write-LabWarn {
    param([string]$Message)
    $script:LabContext.Warnings++
    Write-Host "    [WARN] $Message"
}

function Get-LabRoot { $script:LabRoot }

# ----------------------------------------------------------------- lifecycle

function Initialize-LabScript {
    param([Parameter(Mandatory = $true)][string]$Name, [string]$Description = '')

    foreach ($d in 'logs', 'state', 'reports') {
        New-Item -ItemType Directory -Force -Path (Join-Path $script:LabRoot $d) | Out-Null
    }
    $script:LabContext.Name     = $Name
    $script:LabContext.Started  = Get-Date
    $script:LabContext.Warnings = 0
    try {
        Start-Transcript -Path (Join-Path $script:LabRoot "logs\$Name.log") -Append -Force | Out-Null
        $script:LabContext.Transcript = $true
    } catch {
        $script:LabContext.Transcript = $false
    }

    $line = '=' * 72
    Write-Host ''
    Write-Host $line
    Write-Host (' WinLab | {0} | {1} | {2}' -f $Name, $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    if ($Description) { Write-Host " $Description" }
    Write-Host $line
}

function Complete-LabScript {
    param([int]$ExitCode = 0)
    $elapsed = (Get-Date) - $script:LabContext.Started
    $status  = if ($ExitCode -eq 0) { 'SUCCESS' } else { 'FAILED' }
    Write-Host ''
    Write-Host ('--- {0}: {1} in {2:hh\:mm\:ss}, {3} warning(s) ---' -f `
        $script:LabContext.Name, $status, $elapsed, $script:LabContext.Warnings)
    if ($script:LabContext.Transcript) {
        try { Stop-Transcript | Out-Null } catch { }
        $script:LabContext.Transcript = $false
    }
}

function Invoke-LabMain {
    <#
      Runs a script body with uniform logging and error handling.
      Usage in a script:   $rc = Invoke-LabMain -Name 'x' -Body { ... };  exit $rc
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Description = '',
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    Initialize-LabScript -Name $Name -Description $Description
    $code = 0
    try {
        & $Body | Out-Host
    } catch {
        $code = 1
        Write-Host ''
        Write-LabFail $_.Exception.Message
        if ($_.InvocationInfo -and $_.InvocationInfo.PositionMessage) {
            Write-Host ($_.InvocationInfo.PositionMessage -replace '(?m)^', '           ')
        }
        if ($_.ScriptStackTrace) {
            Write-Host '           stack:'
            Write-Host ($_.ScriptStackTrace -replace '(?m)^', '             ')
        }
    }
    Complete-LabScript -ExitCode $code
    return $code
}

# ----------------------------------------------------------------- state

function Save-LabState {
    param([Parameter(Mandatory = $true)][string]$Key, [Parameter(Mandatory = $true)]$Data)
    $path = Join-Path $script:LabRoot "state\$Key.json"
    Write-LabJson -Path $path -Data $Data
}

function Get-LabState {
    param([Parameter(Mandatory = $true)][string]$Key)
    $path = Join-Path $script:LabRoot "state\$Key.json"
    if (Test-Path $path) { Get-Content -Raw -Path $path | ConvertFrom-Json } else { $null }
}

function Write-LabJson {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Data, [int]$Depth = 10)
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = ConvertTo-Json -InputObject $Data -Depth $Depth
    [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding($false)))
}

function Write-LabText {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Text)
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

# ----------------------------------------------------------------- system helpers

function Set-LabRegistryValue {
    <# Idempotent registry write; prints whether anything changed. #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Value,
        [ValidateSet('DWord', 'String', 'QWord', 'ExpandString', 'MultiString')][string]$Type = 'DWord',
        [string]$Label = ''
    )
    if (-not $Label) { $Label = "$Name" }
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    $current = (Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue).$Name
    if ($null -ne $current -and "$current" -eq "$Value") {
        Write-LabOk "$Label already set ($Value)"
        return
    }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
    Write-LabOk "$Label set to $Value"
}

function Set-LabFirewallRule {
    <# Creates or updates an inbound allow rule. #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [string]$Protocol = 'TCP',
        [string]$LocalPort = '',
        [string]$IcmpType = '',
        [string[]]$RemoteAddress = @('LocalSubnet')
    )
    $params = @{ Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'; Protocol = $Protocol; RemoteAddress = $RemoteAddress }
    if ($LocalPort) { $params.LocalPort = $LocalPort }
    if ($IcmpType)  { $params.IcmpType  = $IcmpType }
    $existing = Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue
    if ($existing) {
        Set-NetFirewallRule -Name $Name -NewDisplayName $DisplayName -Enabled True @params
        Write-LabOk "firewall rule '$DisplayName' up to date"
    } else {
        New-NetFirewallRule -Name $Name -DisplayName $DisplayName -Enabled True @params | Out-Null
        Write-LabOk "firewall rule '$DisplayName' created"
    }
}

function Install-LabWindowsFeature {
    <#
      Installs only the missing features, then verifies all of them.
      Returns @{ Installed = names newly installed; RestartNeeded = bool }.
    #>
    param([Parameter(Mandatory = $true)][string[]]$Name)

    $features = @(Get-WindowsFeature -Name $Name)
    $unknown  = @($Name | Where-Object { $features.Name -notcontains $_ })
    if ($unknown.Count -gt 0) { throw "Unknown Windows feature(s): $($unknown -join ', ')" }

    $missing = @($features | Where-Object { -not $_.Installed })
    foreach ($f in $features | Where-Object Installed) { Write-LabOk ("{0,-28} already installed" -f $f.Name) }

    $restart = $false
    if ($missing.Count -gt 0) {
        Write-LabInfo ("installing {0} feature(s): {1}" -f $missing.Count, ($missing.Name -join ', '))
        $result = Install-WindowsFeature -Name $missing.Name
        if (-not $result.Success) { throw "Install-WindowsFeature failed (exit code $($result.ExitCode))" }
        foreach ($r in $result.FeatureResult) { Write-LabOk ("{0,-28} installed" -f $r.Name) }
        if ("$($result.RestartNeeded)" -eq 'Yes') { $restart = $true; Write-LabWarn 'a restart is required to finish feature installation' }
    }

    $still = @(Get-WindowsFeature -Name $Name | Where-Object { -not $_.Installed })
    if ($still.Count -gt 0) { throw "Feature(s) still not installed: $($still.Name -join ', ')" }

    return @{ Installed = @($missing | ForEach-Object Name); RestartNeeded = $restart }
}

function Get-LabDotNetInfo {
    <# .NET Framework 4.x release from the registry, mapped to a product version. #>
    $key = 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full'
    $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
    $release = if ($props) { [int]$props.Release } else { 0 }
    $version = switch ($release) {
        { $_ -ge 533320 } { '4.8.1'; break }
        { $_ -ge 528040 } { '4.8';   break }
        { $_ -ge 461808 } { '4.7.2'; break }
        { $_ -ge 461308 } { '4.7.1'; break }
        { $_ -ge 460798 } { '4.7';   break }
        { $_ -ge 394802 } { '4.6.2'; break }
        { $_ -gt 0 }      { '< 4.6.2'; break }
        default           { 'not installed' }
    }
    $clr = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\clr.dll'
    [pscustomobject]@{
        Release        = $release
        Version        = $version
        RegistryVersion = if ($props) { [string]$props.Version } else { '' }
        ClrDllVersion  = Get-LabFileVersion -Path $clr
    }
}

function Get-LabFileVersion {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path $Path)) { return '' }
    $v = (Get-Item -Path $Path).VersionInfo
    '{0}.{1}.{2}.{3}' -f $v.FileMajorPart, $v.FileMinorPart, $v.FileBuildPart, $v.FilePrivatePart
}

function Test-LabPendingReboot {
    $checks = @(
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'),
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    )
    $pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
    ($checks -contains $true) -or ($null -ne $pfro -and @($pfro).Count -gt 0)
}

function Invoke-LabHttpProbe {
    <# HTTP GET that returns the status code instead of throwing on 4xx/5xx. #>
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [switch]$UseDefaultCredentials,
        [int]$TimeoutSec = 60
    )
    $result = [ordered]@{ Uri = $Uri; StatusCode = 0; Content = ''; WwwAuthenticate = ''; Error = '' }
    try {
        $resp = Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec $TimeoutSec `
            -UseDefaultCredentials:$UseDefaultCredentials -MaximumRedirection 0 -ErrorAction Stop
        $result.StatusCode = [int]$resp.StatusCode
        $result.Content    = [string]$resp.Content
    } catch [System.Net.WebException] {
        $r = $_.Exception.Response
        if ($r) {
            $result.StatusCode = [int]$r.StatusCode
            $auth = $r.Headers['WWW-Authenticate']
            if ($auth) { $result.WwwAuthenticate = [string]$auth }
        } else {
            $result.Error = $_.Exception.Message
        }
    } catch {
        $result.Error = $_.Exception.Message
    }
    [pscustomobject]$result
}

function Get-LabLicenseInfo {
    <# Windows activation / evaluation status. #>
    $p = Get-CimInstance -ClassName SoftwareLicensingProduct `
        -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" |
        Select-Object -First 1
    if (-not $p) { return $null }
    $statusText = switch ([int]$p.LicenseStatus) {
        0 { 'Unlicensed' } 1 { 'Licensed' } 2 { 'Initial grace period' } 3 { 'Additional grace period' }
        4 { 'Non-genuine grace period' } 5 { 'Notification' } 6 { 'Extended grace period' } default { 'Unknown' }
    }
    [pscustomobject]@{
        Name               = $p.Name
        Description        = $p.Description
        IsEvaluation       = ($p.Description -match 'TIMEBASED_EVAL' -or $p.Name -match 'Eval')
        LicenseStatus      = [int]$p.LicenseStatus
        LicenseStatusText  = $statusText
        GraceMinutesLeft   = [int]$p.GracePeriodRemaining
        DaysLeft           = [math]::Round(([int]$p.GracePeriodRemaining) / 1440, 1)
    }
}

# Features every WinLab web server must have (shared by install and verification).
$script:LabRequiredFeatures = @(
    'NET-Framework-45-Features', 'NET-Framework-45-Core', 'NET-Framework-45-ASPNET',
    'Web-Server', 'Web-WebServer', 'Web-Common-Http', 'Web-Default-Doc', 'Web-Static-Content',
    'Web-Http-Errors', 'Web-Health', 'Web-Http-Logging', 'Web-Request-Monitor',
    'Web-Performance', 'Web-Stat-Compression', 'Web-Security', 'Web-Filtering',
    'Web-Windows-Auth', 'Web-App-Dev', 'Web-Net-Ext45', 'Web-Asp-Net45',
    'Web-ISAPI-Ext', 'Web-ISAPI-Filter', 'Web-Mgmt-Tools', 'Web-Mgmt-Console', 'Web-Scripting-Tools'
)
function Get-LabRequiredFeatures { $script:LabRequiredFeatures }

Export-ModuleMember -Function *-Lab*
