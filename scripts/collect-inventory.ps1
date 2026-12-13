<#
.SYNOPSIS
    WinLab step 6: inventory, configuration report and installation verification.

.DESCRIPTION
    Writes to C:\lab\reports\<VmName>\ (downloaded to ./reports/<vm>/ by the
    Vagrantfile trigger):
        inventory.json     everything below, machine-readable
        inventory.html     the same as a readable report
        verification.json  PASS / WARN / FAIL checks
        hotfixes.csv       Get-HotFix
        features.csv       installed roles and features
        update-history.csv Windows Update history
        logs.zip           provisioning transcripts (C:\lab\logs)

    Exits 0 unless -FailOnCheck is given and a check failed; `./lab verify`
    evaluates the downloaded verification.json on the host.
#>
[CmdletBinding()]
param(
    [string]$Role       = 'baseline',
    [string]$VmName     = $env:COMPUTERNAME,
    [int]$Port          = 8080,
    [string]$SiteName   = 'LabApp',
    [string]$AppPoolName = 'LabAppPool',
    [string]$OutputRoot = 'C:\lab\reports',
    [switch]$FailOnCheck
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$script:checkFailures = 0
$rc = Invoke-LabMain -Name 'collect-inventory' -Description "Inventory and verification for $VmName ($Role)" -Body {
    $out = Join-Path $OutputRoot $VmName
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $utc = { param($d) if ($d) { ([datetime]$d).ToUniversalTime().ToString('o') } else { '' } }

    # ------------------------------------------------------------- collection
    Write-LabStep 'Operating system'
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $os = Get-CimInstance Win32_OperatingSystem
    $osInfo = [ordered]@{
        caption          = $os.Caption
        productName      = $cv.ProductName
        editionId        = $cv.EditionID
        installationType = $cv.InstallationType
        displayVersion   = $cv.DisplayVersion
        version          = $os.Version
        build            = [int]$cv.CurrentBuildNumber
        ubr              = [int]$cv.UBR
        fullBuild        = '{0}.{1}' -f $cv.CurrentBuildNumber, $cv.UBR
        architecture     = $os.OSArchitecture
        installDate      = & $utc $os.InstallDate
        lastBoot         = & $utc $os.LastBootUpTime
        timeZone         = (Get-TimeZone).Id
    }
    Write-LabOk ("{0} {1}, build {2}" -f $osInfo.productName, $osInfo.installationType, $osInfo.fullBuild)

    $lic = Get-LabLicenseInfo
    if ($lic) { Write-LabOk ("licence: {0}, {1} day(s) left" -f $lic.LicenseStatusText, $lic.DaysLeft) }

    Write-LabStep 'Hardware and network'
    $cs = Get-CimInstance Win32_ComputerSystem
    $vol = Get-Volume -DriveLetter C
    $hw = [ordered]@{
        manufacturer = $cs.Manufacturer
        model        = $cs.Model
        logicalCpus  = [int]$cs.NumberOfLogicalProcessors
        memoryGB     = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        diskCSizeGB  = [math]::Round($vol.Size / 1GB, 1)
        diskCFreeGB  = [math]::Round($vol.SizeRemaining / 1GB, 1)
    }
    $nics = @(Get-NetAdapter | Where-Object Status -eq 'Up' | ForEach-Object {
        $ip = @(Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object IPAddress)
        $netProfile = (Get-NetConnectionProfile -InterfaceIndex $_.ifIndex -ErrorAction SilentlyContinue).NetworkCategory
        [ordered]@{ alias = $_.Name; description = $_.InterfaceDescription; mac = $_.MacAddress; ipv4 = $ip; profile = [string]$netProfile; linkSpeed = $_.LinkSpeed }
    })
    Write-LabOk ("{0} vCPU, {1} GB RAM, C: {2}/{3} GB free, {4} NIC(s)" -f $hw.logicalCpus, $hw.memoryGB, $hw.diskCFreeGB, $hw.diskCSizeGB, $nics.Count)

    Write-LabStep 'Roles and features'
    $features = @(Get-WindowsFeature | Where-Object Installed | ForEach-Object {
        [ordered]@{ name = $_.Name; displayName = $_.DisplayName; featureType = [string]$_.FeatureType }
    })
    Write-LabOk ("{0} installed" -f $features.Count)

    Write-LabStep 'Hotfixes and update history'
    $hotfixes = @(Get-HotFix | Sort-Object HotFixID | ForEach-Object {
        [ordered]@{ id = $_.HotFixID; description = $_.Description; installedOn = & $utc $_.InstalledOn; installedBy = $_.InstalledBy }
    })
    Write-LabOk ("{0} hotfix(es): {1}" -f $hotfixes.Count, (($hotfixes | ForEach-Object { $_.id }) -join ', '))
    $history = @()
    try {
        $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $count = $searcher.GetTotalHistoryCount()
        if ($count -gt 0) {
            $ops = @{ 1 = 'Installation'; 2 = 'Uninstallation'; 3 = 'Other' }
            $res = @{ 0 = 'NotStarted'; 1 = 'InProgress'; 2 = 'Succeeded'; 3 = 'SucceededWithErrors'; 4 = 'Failed'; 5 = 'Aborted' }
            foreach ($h in $searcher.QueryHistory(0, $count)) {
                if (-not $h.Title) { continue }
                $kb = if ($h.Title -match '(KB\d+)') { $Matches[1] } else { '' }
                $history += [ordered]@{
                    date = & $utc $h.Date; title = [string]$h.Title; kb = $kb
                    operation = $ops[[int]$h.Operation]; result = $res[[int]$h.ResultCode]
                    hresult = ('0x{0:X8}' -f $h.HResult)
                }
            }
        }
        Write-LabOk ("{0} Windows Update history entr(y/ies)" -f $history.Count)
    } catch {
        Write-LabWarn "update history unavailable: $($_.Exception.Message)"
    }
    $updState = Get-LabState -Key 'updates'
    $scan     = Get-LabState -Key 'updates-scan'
    $pendingReboot = Test-LabPendingReboot
    $applicable = @()
    if ($scan -and $scan.applicable) { $applicable = @($scan.applicable) }

    Write-LabStep '.NET Framework'
    $dotnet = Get-LabDotNetInfo
    Write-LabOk ("{0} (release {1})" -f $dotnet.Version, $dotnet.Release)

    Write-LabStep 'IIS'
    Import-Module WebAdministration
    $inetStp = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\InetStp' -ErrorAction SilentlyContinue
    $sites = @(Get-Website | ForEach-Object {
        [ordered]@{
            name = $_.Name; id = [int]$_.Id; state = [string]$_.State; physicalPath = $_.PhysicalPath
            appPool = $_.ApplicationPool
            bindings = @($_.Bindings.Collection | ForEach-Object { '{0} {1}' -f $_.protocol, $_.bindingInformation })
        }
    })
    $pools = @(Get-ChildItem IIS:\AppPools | ForEach-Object {
        [ordered]@{
            name = $_.Name; state = [string]$_.State; runtime = $_.managedRuntimeVersion
            pipeline = [string]$_.managedPipelineMode; identity = [string]$_.processModel.identityType
        }
    })
    $auth = @()
    foreach ($loc in $SiteName, "$SiteName/secure") {
        $a = [ordered]@{ location = $loc }
        foreach ($m in 'anonymousAuthentication', 'windowsAuthentication', 'basicAuthentication') {
            $a[$m] = [bool](Get-WebConfigurationProperty -PSPath 'MACHINE/WEBROOT/APPHOST' -Location $loc `
                -Filter "system.webServer/security/authentication/$m" -Name enabled).Value
        }
        $auth += $a
    }
    $iis = [ordered]@{
        version        = if ($inetStp) { $inetStp.VersionString } else { '' }
        majorVersion   = if ($inetStp) { [int]$inetStp.MajorVersion } else { 0 }
        minorVersion   = if ($inetStp) { [int]$inetStp.MinorVersion } else { 0 }
        sites          = $sites
        appPools       = $pools
        authentication = $auth
        globalModules  = @(Get-WebGlobalModule | ForEach-Object Name | Sort-Object)
    }
    Write-LabOk ("{0}: {1} site(s), {2} pool(s)" -f $iis.version, $sites.Count, $pools.Count)

    Write-LabStep 'Key binary versions'
    $sys = Join-Path $env:windir 'System32'
    $fw  = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319'
    $binaries = @(
        "$sys\ntoskrnl.exe", "$sys\drivers\http.sys", "$sys\kernel32.dll", "$sys\lsasrv.dll", "$sys\schannel.dll",
        "$sys\inetsrv\w3wp.exe", "$sys\inetsrv\iiscore.dll", "$sys\inetsrv\authsspi.dll", "$sys\inetsrv\w3isapi.dll",
        "$fw\clr.dll", "$fw\System.Web.dll", "$fw\webengine4.dll", "$fw\mscorlib.dll"
    )
    $fileVersions = @(foreach ($b in $binaries) {
        [ordered]@{ path = $b.Replace($env:windir, '%windir%'); version = (Get-LabFileVersion -Path $b) }
    })
    foreach ($f in $fileVersions) { Write-LabInfo ("{0,-58} {1}" -f $f.path, $f.version) }

    Write-LabStep 'Services'
    $services = @(foreach ($n in 'W3SVC', 'WAS', 'WinRM', 'TermService', 'wuauserv', 'QEMU-GA', 'WinDefend') {
        $s = Get-Service -Name $n -ErrorAction SilentlyContinue
        if ($s) { [ordered]@{ name = $n; status = [string]$s.Status; startType = [string]$s.StartType } }
        else    { [ordered]@{ name = $n; status = 'NotInstalled'; startType = '' } }
    })
    foreach ($s in $services) { Write-LabInfo ("{0,-12} {1,-12} {2}" -f $s.name, $s.status, $s.startType) }

    # ------------------------------------------------------------- verification
    Write-LabStep 'Verification'
    $checks = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$Name, [string]$Status, [string]$Detail) {
        $checks.Add([ordered]@{ name = $Name; status = $Status; detail = $Detail })
        $line = "{0} - {1}" -f $Name, $Detail
        switch ($Status) {
            'PASS' { Write-LabOk $line }
            'WARN' { Write-LabWarn $line }
            default { Write-LabFail $line; $script:checkFailures++ }
        }
    }
    function PassFail([bool]$ok) { if ($ok) { 'PASS' } else { 'FAIL' } }
    function PassWarn([bool]$ok) { if ($ok) { 'PASS' } else { 'WARN' } }

    Add-Check 'Windows Server 2022' (PassFail ($osInfo.build -eq 20348)) "build $($osInfo.fullBuild)"
    Add-Check 'Standard edition' (PassFail ($osInfo.editionId -match 'ServerStandard')) $osInfo.editionId
    Add-Check 'Desktop Experience' (PassFail ($osInfo.installationType -eq 'Server')) "InstallationType=$($osInfo.installationType)"
    $installedNames = @($features | ForEach-Object { $_.name })
    $missing = @(Get-LabRequiredFeatures | Where-Object { $installedNames -notcontains $_ })
    Add-Check 'required features' (PassFail ($missing.Count -eq 0)) $(if ($missing.Count) { "missing: $($missing -join ', ')" } else { "$((Get-LabRequiredFeatures).Count) of $((Get-LabRequiredFeatures).Count) installed" })
    Add-Check '.NET Framework 4.8+' (PassFail ($dotnet.Release -ge 528040)) "$($dotnet.Version) (release $($dotnet.Release))"
    $w3 = $services | Where-Object { $_.name -eq 'W3SVC' }
    Add-Check 'W3SVC running' (PassFail ($w3.status -eq 'Running')) $w3.status
    $site = $sites | Where-Object { $_.name -eq $SiteName }
    Add-Check "site $SiteName" (PassFail ($site -and $site.state -eq 'Started')) $(if ($site) { "$($site.state), $($site.bindings -join '; ')" } else { 'not found' })
    $pool = $pools | Where-Object { $_.name -eq $AppPoolName }
    Add-Check "pool $AppPoolName" (PassFail ($pool -and $pool.state -eq 'Started' -and $pool.runtime -eq 'v4.0')) $(if ($pool) { "$($pool.state), CLR $($pool.runtime), $($pool.pipeline)" } else { 'not found' })
    $secureAuth = $auth | Where-Object { $_.location -eq "$SiteName/secure" }
    Add-Check 'Windows auth on /secure' (PassFail ($secureAuth.windowsAuthentication -and -not $secureAuth.anonymousAuthentication)) "windows=$($secureAuth.windowsAuthentication) anonymous=$($secureAuth.anonymousAuthentication)"

    $base = "http://localhost:$Port"
    $h = Invoke-LabHttpProbe -Uri "$base/health.aspx"
    Add-Check 'HTTP health.aspx' (PassFail ($h.StatusCode -eq 200 -and $h.Content -match 'status=OK')) "HTTP $($h.StatusCode)"
    $p = Invoke-LabHttpProbe -Uri "$base/"
    Add-Check 'HTTP start page' (PassFail ($p.StatusCode -eq 200)) "HTTP $($p.StatusCode)"
    $a = Invoke-LabHttpProbe -Uri "$base/secure/"
    Add-Check 'HTTP /secure anonymous -> 401' (PassFail ($a.StatusCode -eq 401)) "HTTP $($a.StatusCode) [$($a.WwwAuthenticate)]"
    $l = Invoke-LabHttpProbe -Uri "$base/secure/" -UseDefaultCredentials
    Add-Check 'HTTP /secure as provisioning user' (PassWarn ($l.StatusCode -eq 200)) "HTTP $($l.StatusCode)"

    $winrm = $services | Where-Object { $_.name -eq 'WinRM' }
    Add-Check 'WinRM running' (PassFail ($winrm.status -eq 'Running')) $winrm.status
    $rdp = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0
    Add-Check 'Remote Desktop enabled' (PassWarn $rdp) "fDenyTSConnections=$(if ($rdp) { 0 } else { 1 })"
    if ($lic) {
        Add-Check 'evaluation licence' (PassWarn ($lic.GraceMinutesLeft -gt 15 * 1440 -or -not $lic.IsEvaluation)) "$($lic.LicenseStatusText), $($lic.DaysLeft) day(s) left"
    }
    $noAuto = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue).NoAutoUpdate
    Add-Check 'automatic updates disabled' (PassWarn ($noAuto -eq 1)) "NoAutoUpdate=$noAuto"

    if ($Role -eq 'updated') {
        $installedCount = 0
        if ($updState -and $updState.passes) { foreach ($ps in @($updState.passes)) { if ($ps.installed) { $installedCount += @($ps.installed).Count } } }
        if (-not $updState) {
            Add-Check 'updates installed' 'FAIL' 'install-updates.ps1 never ran'
        } elseif ($updState.lastError) {
            Add-Check 'updates installed' 'FAIL' "last error: $($updState.lastError)"
        } else {
            Add-Check 'updates installed' 'PASS' "$installedCount update(s) installed over $(@($updState.passes).Count) pass(es)"
        }
        if ($scan -and -not $scan.error) {
            Add-Check 'no applicable updates left' (PassWarn ($applicable.Count -eq 0)) "$($applicable.Count) applicable update(s) still missing"
        } elseif ($scan) {
            Add-Check 'no applicable updates left' 'WARN' "final scan failed: $($scan.error)"
        }
        Add-Check 'no reboot pending' (PassWarn (-not $pendingReboot)) "pending=$pendingReboot"
    } else {
        Add-Check 'baseline unpatched by policy' (PassWarn ($noAuto -eq 1)) "$($hotfixes.Count) hotfix(es) from the installation media"
        if ($scan -and -not $scan.error) {
            Add-Check 'missing-patch scan' 'PASS' "$($applicable.Count) applicable security/critical update(s) not installed"
        } elseif ($scan) {
            Add-Check 'missing-patch scan' 'WARN' "scan failed: $($scan.error)"
        }
    }

    $summary = [ordered]@{
        pass = @($checks | Where-Object { $_.status -eq 'PASS' }).Count
        warn = @($checks | Where-Object { $_.status -eq 'WARN' }).Count
        fail = @($checks | Where-Object { $_.status -eq 'FAIL' }).Count
    }

    # ------------------------------------------------------------- output files
    Write-LabStep "Write reports to $out"
    $collectedAt = (Get-Date).ToUniversalTime().ToString('o')
    $inventory = [ordered]@{
        schema        = 1
        collectedAt   = $collectedAt
        vmName        = $VmName
        computerName  = $env:COMPUTERNAME
        role          = $Role
        os            = $osInfo
        license       = $lic
        hardware      = $hw
        network       = $nics
        dotnet        = $dotnet
        iis           = $iis
        features      = $features
        hotfixes      = $hotfixes
        updateHistory = $history
        updates       = [ordered]@{
            state          = $updState
            scan           = $scan
            applicable     = $applicable
            rebootPending  = $pendingReboot
        }
        fileVersions  = $fileVersions
        services      = $services
        verification  = [ordered]@{ summary = $summary; checks = $checks.ToArray() }
    }
    Write-LabJson -Path (Join-Path $out 'inventory.json') -Data $inventory -Depth 12
    Write-LabJson -Path (Join-Path $out 'verification.json') -Data ([ordered]@{
        vmName = $VmName; role = $Role; collectedAt = $collectedAt; summary = $summary; checks = $checks.ToArray()
    })
    $hotfixes | ForEach-Object { [pscustomobject]$_ } | Export-Csv -NoTypeInformation -Encoding UTF8 -Path (Join-Path $out 'hotfixes.csv')
    $features | ForEach-Object { [pscustomobject]$_ } | Export-Csv -NoTypeInformation -Encoding UTF8 -Path (Join-Path $out 'features.csv')
    $history  | ForEach-Object { [pscustomobject]$_ } | Export-Csv -NoTypeInformation -Encoding UTF8 -Path (Join-Path $out 'update-history.csv')

    # HTML report
    $enc = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
    $sb = New-Object System.Text.StringBuilder
    function Add-Table($title, $rows, [string[]]$cols) {
        [void]$sb.AppendLine("<h2>$(& $enc $title)</h2>")
        if (-not $rows -or @($rows).Count -eq 0) { [void]$sb.AppendLine('<p class="muted">none</p>'); return }
        [void]$sb.AppendLine('<table><tr>' + (($cols | ForEach-Object { "<th>$(& $enc $_)</th>" }) -join '') + '</tr>')
        foreach ($r in $rows) {
            $cells = foreach ($c in $cols) {
                $v = $r.$c; if ($v -is [array]) { $v = $v -join ', ' }
                $cls = if ($c -eq 'status') { " class=""s-$v""" } else { '' }
                "<td$cls>$(& $enc $v)</td>"
            }
            [void]$sb.AppendLine('<tr>' + ($cells -join '') + '</tr>')
        }
        [void]$sb.AppendLine('</table>')
    }
    [void]$sb.AppendLine(@"
<!DOCTYPE html><html><head><meta charset="utf-8"><title>WinLab inventory - $(& $enc $VmName)</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:2em;color:#1f2328;max-width:1200px}
h1{margin-bottom:0}h2{margin-top:1.6em;border-bottom:1px solid #d0d7de;padding-bottom:.2em}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{border:1px solid #d0d7de;padding:4px 8px;text-align:left;vertical-align:top}
th{background:#f6f8fa}.muted{color:#656d76}.s-PASS{background:#dafbe1}.s-WARN{background:#fff8c5}.s-FAIL{background:#ffebe9}
.kv td:first-child{width:220px;font-weight:600}
</style></head><body>
<h1>WinLab inventory: $(& $enc $VmName) ($(& $enc $env:COMPUTERNAME))</h1>
<p class="muted">Role: $(& $enc $Role) &middot; collected $(& $enc $collectedAt) &middot; checks: $($summary.pass) pass, $($summary.warn) warn, $($summary.fail) fail</p>
"@)
    Add-Table 'Verification' ($checks.ToArray()) @('status', 'name', 'detail')
    $kv = @(
        @{ k = 'Operating system'; v = "$($osInfo.productName) ($($osInfo.installationType))" },
        @{ k = 'Build'; v = $osInfo.fullBuild }, @{ k = 'Installed'; v = $osInfo.installDate }, @{ k = 'Last boot'; v = $osInfo.lastBoot },
        @{ k = 'Licence'; v = $(if ($lic) { "$($lic.LicenseStatusText), $($lic.DaysLeft) days left" } else { '' }) },
        @{ k = '.NET Framework'; v = "$($dotnet.Version) (release $($dotnet.Release), clr.dll $($dotnet.ClrDllVersion))" },
        @{ k = 'IIS'; v = $iis.version },
        @{ k = 'Hardware'; v = "$($hw.logicalCpus) vCPU, $($hw.memoryGB) GB RAM, C: $($hw.diskCSizeGB) GB ($($hw.diskCFreeGB) GB free)" },
        @{ k = 'Hotfixes'; v = "$($hotfixes.Count)" }, @{ k = 'Applicable updates missing'; v = "$($applicable.Count)" },
        @{ k = 'Reboot pending'; v = "$pendingReboot" }
    )
    [void]$sb.AppendLine('<h2>Summary</h2><table class="kv">')
    foreach ($row in $kv) { [void]$sb.AppendLine("<tr><td>$(& $enc $row.k)</td><td>$(& $enc $row.v)</td></tr>") }
    [void]$sb.AppendLine('</table>')
    Add-Table 'Network' $nics @('alias', 'description', 'mac', 'ipv4', 'profile')
    Add-Table 'Hotfixes' $hotfixes @('id', 'description', 'installedOn')
    Add-Table 'Applicable updates not installed' $applicable @('kb', 'severity', 'sizeMB', 'title')
    Add-Table 'Windows Update history' $history @('date', 'kb', 'operation', 'result', 'title')
    Add-Table 'Key binary versions' $fileVersions @('path', 'version')
    Add-Table 'IIS sites' $sites @('name', 'state', 'bindings', 'physicalPath', 'appPool')
    Add-Table 'IIS application pools' $pools @('name', 'state', 'runtime', 'pipeline', 'identity')
    Add-Table 'IIS authentication' $auth @('location', 'anonymousAuthentication', 'windowsAuthentication', 'basicAuthentication')
    Add-Table 'Services' $services @('name', 'status', 'startType')
    Add-Table 'Installed roles and features' $features @('name', 'displayName', 'featureType')
    [void]$sb.AppendLine('</body></html>')
    Write-LabText -Path (Join-Path $out 'inventory.html') -Text $sb.ToString()

    # Logs (skip this script's own transcript, which is still open)
    $logTmp = Join-Path $env:TEMP 'winlab-logs'
    Remove-Item -Recurse -Force $logTmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $logTmp | Out-Null
    Get-ChildItem -Path 'C:\lab\logs' -Filter '*.log' | Where-Object Name -ne 'collect-inventory.log' |
        ForEach-Object { Copy-Item -Path $_.FullName -Destination $logTmp }
    if (Test-Path 'C:\Windows\Temp\winlab-setup-winrm.log') { Copy-Item 'C:\Windows\Temp\winlab-setup-winrm.log' $logTmp -ErrorAction SilentlyContinue }
    $zip = Join-Path $out 'logs.zip'
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    if (Get-ChildItem $logTmp) { Compress-Archive -Path (Join-Path $logTmp '*') -DestinationPath $zip -Force }

    foreach ($f in Get-ChildItem -Path $out -File) { Write-LabOk ("{0,-20} {1,8:N0} KB" -f $f.Name, ($f.Length / 1KB)) }

    Write-Host ''
    Write-Host ("    Verification: {0} PASS, {1} WARN, {2} FAIL" -f $summary.pass, $summary.warn, $summary.fail)
}
if ($rc -eq 0 -and $FailOnCheck -and $script:checkFailures -gt 0) { $rc = 2 }
exit $rc
