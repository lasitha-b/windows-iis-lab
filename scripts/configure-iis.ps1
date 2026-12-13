<#
.SYNOPSIS
    WinLab step 4: deploy and configure the sample ASP.NET 4.x application.

.DESCRIPTION
    - copies C:\lab\application to C:\inetpub\labapp (robocopy mirror)
    - application pool "LabAppPool": .NET CLR v4.0, integrated pipeline
    - site "LabApp" on http://*:<Port>/
        /         anonymous authentication
        /secure/  Windows Authentication only (Negotiate, NTLM)
    - firewall rule for the site port (local subnet only)
    - verification: health endpoint, start page, 401 challenge on /secure/,
      authenticated request with the provisioning account

    -VerifyOnly skips configuration and only runs the checks (used after the
    Windows updates on the updated VM). Idempotent.
#>
[CmdletBinding()]
param(
    [string]$SiteName     = 'LabApp',
    [string]$AppPoolName  = 'LabAppPool',
    [int]$Port            = 8080,
    [string]$SourcePath   = 'C:\lab\application',
    [string]$PhysicalPath = 'C:\inetpub\labapp',
    [string]$Role         = 'baseline',
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$rc = Invoke-LabMain -Name 'configure-iis' -Description "Sample ASP.NET application '$SiteName' on port $Port" -Body {
    Import-Module WebAdministration
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    $authRoot = 'system.webServer/security/authentication'

    if (-not $VerifyOnly) {
        Write-LabStep 'Deploy application files'
        if (-not (Test-Path (Join-Path $SourcePath 'Default.aspx'))) { throw "application source not found in $SourcePath" }
        New-Item -ItemType Directory -Force -Path $PhysicalPath | Out-Null
        $null = & robocopy.exe $SourcePath $PhysicalPath /MIR /XD App_Data /R:2 /W:2 /NP /NJH /NJS /NFL /NDL
        $code = $LASTEXITCODE
        if ($code -ge 8) { throw "robocopy failed with exit code $code" }
        Write-LabOk ("files synchronised to {0} (robocopy code {1})" -f $PhysicalPath, $code)
        $appData = Join-Path $PhysicalPath 'App_Data'
        New-Item -ItemType Directory -Force -Path $appData | Out-Null
        Write-LabText -Path (Join-Path $appData 'lab-role.txt') -Text $Role
        Write-LabOk "App_Data\lab-role.txt = $Role"

        Write-LabStep "Application pool '$AppPoolName'"
        $poolPath = "IIS:\AppPools\$AppPoolName"
        if (-not (Test-Path $poolPath)) {
            New-WebAppPool -Name $AppPoolName | Out-Null
            Write-LabOk 'created'
        } else {
            Write-LabOk 'already exists'
        }
        Set-ItemProperty -Path $poolPath -Name managedRuntimeVersion -Value 'v4.0'
        Set-ItemProperty -Path $poolPath -Name managedPipelineMode -Value 'Integrated'
        Set-ItemProperty -Path $poolPath -Name processModel.identityType -Value 'ApplicationPoolIdentity'
        Set-ItemProperty -Path $poolPath -Name startMode -Value 'AlwaysRunning'
        Write-LabOk 'CLR v4.0, Integrated pipeline, ApplicationPoolIdentity, AlwaysRunning'

        Write-LabStep "Website '$SiteName'"
        $site = Get-Website -Name $SiteName
        if (-not $site) {
            New-Website -Name $SiteName -Port $Port -IPAddress '*' -PhysicalPath $PhysicalPath -ApplicationPool $AppPoolName | Out-Null
            Write-LabOk "created on port $Port"
        } else {
            Set-ItemProperty -Path "IIS:\Sites\$SiteName" -Name physicalPath -Value $PhysicalPath
            Set-ItemProperty -Path "IIS:\Sites\$SiteName" -Name applicationPool -Value $AppPoolName
            $wanted = "*:${Port}:"
            $bindings = @(Get-WebBinding -Name $SiteName -Protocol http)
            if (-not ($bindings | Where-Object bindingInformation -eq $wanted)) {
                foreach ($b in $bindings) { Remove-WebBinding -Name $SiteName -Protocol http -BindingInformation $b.bindingInformation }
                New-WebBinding -Name $SiteName -Protocol http -IPAddress '*' -Port $Port
                Write-LabOk "binding changed to http $wanted"
            } else {
                Write-LabOk "already exists, binding http $wanted"
            }
        }

        Write-LabStep 'File system permissions'
        $null = & icacls.exe $PhysicalPath /grant "IIS AppPool\${AppPoolName}:(OI)(CI)(RX)" /Q
        if ($LASTEXITCODE -ne 0) { throw "icacls failed with exit code $LASTEXITCODE" }
        Write-LabOk "IIS AppPool\$AppPoolName has read/execute on $PhysicalPath"

        Write-LabStep 'Authentication'
        $settings = @(
            @{ Location = $SiteName;          Anonymous = $true;  Windows = $false },
            @{ Location = "$SiteName/secure"; Anonymous = $false; Windows = $true }
        )
        foreach ($s in $settings) {
            Set-WebConfigurationProperty -PSPath $apphost -Location $s.Location -Filter "$authRoot/anonymousAuthentication" -Name enabled -Value $s.Anonymous
            Set-WebConfigurationProperty -PSPath $apphost -Location $s.Location -Filter "$authRoot/windowsAuthentication"   -Name enabled -Value $s.Windows
            Write-LabOk ("{0,-16} anonymous={1,-5} windows={2}" -f "/$($s.Location -replace "^$SiteName/?", '')", $s.Anonymous, $s.Windows)
        }

        Write-LabStep 'Firewall'
        Set-LabFirewallRule -Name 'WinLab-HTTP-LabApp' -DisplayName "WinLab $SiteName (HTTP $Port)" -LocalPort "$Port"

        Write-LabStep 'Start'
        if ((Get-WebAppPoolState -Name $AppPoolName).Value -ne 'Started') { Start-WebAppPool -Name $AppPoolName }
        if ((Get-WebsiteState -Name $SiteName).Value -ne 'Started') { Start-Website -Name $SiteName }
        Write-LabOk 'application pool and site started'
    }

    Write-LabStep 'Verify application'
    $failures = New-Object System.Collections.Generic.List[string]
    $checks   = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$Name, [bool]$Passed, [string]$Detail, [switch]$WarnOnly) {
        $status = if ($Passed) { 'PASS' } elseif ($WarnOnly) { 'WARN' } else { 'FAIL' }
        $checks.Add([ordered]@{ name = $Name; status = $status; detail = $Detail })
        switch ($status) {
            'PASS' { Write-LabOk   "$Name - $Detail" }
            'WARN' { Write-LabWarn "$Name - $Detail" }
            'FAIL' { Write-LabFail "$Name - $Detail"; $failures.Add($Name) }
        }
    }

    $siteState = (Get-WebsiteState -Name $SiteName).Value
    $poolState = (Get-WebAppPoolState -Name $AppPoolName).Value
    Add-Check 'site started' ($siteState -eq 'Started') "site $SiteName is $siteState"
    Add-Check 'app pool started' ($poolState -eq 'Started') "pool $AppPoolName is $poolState"
    $runtime = (Get-ItemProperty "IIS:\AppPools\$AppPoolName").managedRuntimeVersion
    Add-Check 'CLR v4.0 pool' ($runtime -eq 'v4.0') "managedRuntimeVersion=$runtime"

    $base = "http://localhost:$Port"
    # First request compiles the pages; allow a few attempts.
    $health = $null
    for ($i = 1; $i -le 10; $i++) {
        $health = Invoke-LabHttpProbe -Uri "$base/health.aspx"
        if ($health.StatusCode -eq 200) { break }
        Start-Sleep -Seconds 3
    }
    Add-Check 'health endpoint' ($health.StatusCode -eq 200 -and $health.Content -match 'status=OK') `
        ("HTTP {0} {1}" -f $health.StatusCode, (($health.Content -split "`n")[0]).Trim())

    $startPage = Invoke-LabHttpProbe -Uri "$base/"
    Add-Check 'start page' ($startPage.StatusCode -eq 200 -and $startPage.Content -match 'WinLab') ("HTTP {0}" -f $startPage.StatusCode)

    $anon = Invoke-LabHttpProbe -Uri "$base/secure/"
    Add-Check 'Windows auth challenge' ($anon.StatusCode -eq 401 -and $anon.WwwAuthenticate -match 'Negotiate|NTLM') `
        ("anonymous request -> HTTP {0} [{1}]" -f $anon.StatusCode, $anon.WwwAuthenticate)

    $auth = Invoke-LabHttpProbe -Uri "$base/secure/" -UseDefaultCredentials
    Add-Check 'Windows auth login' ($auth.StatusCode -eq 200 -and $auth.Content -match 'IsAuthenticated: True') `
        ("request as $env:USERDOMAIN\$env:USERNAME -> HTTP {0}" -f $auth.StatusCode) -WarnOnly

    Save-LabState -Key 'app-verification' -Data ([ordered]@{
        checkedAt = (Get-Date).ToUniversalTime().ToString('o')
        site      = $SiteName
        port      = $Port
        checks    = $checks.ToArray()
    })
    if ($failures.Count -gt 0) { throw ("{0} application check(s) failed: {1}" -f $failures.Count, ($failures -join ', ')) }
}
exit $rc
