<#
.SYNOPSIS
    WinLab step 5: search for and install Microsoft updates via the Windows
    Update Agent API (no third-party modules).

.DESCRIPTION
    One call = one pass: search, accept EULAs, download, install. Vagrant
    reboots the VM after each pass (reboot: true) and runs the next pass, until
    nothing applicable is left.

    -ReportOnly only searches and records what is applicable but missing; the
    baseline VM uses it so the reports can show which patches it lacks.

    -Categories is a comma-separated list of Windows Update classifications,
    e.g. "Security Updates,Critical Updates", or "All". Optional (BrowseOnly)
    and driver updates are never installed.

    Progress and results go to C:\lab\state\updates.json / updates-scan.json.
    Network or Windows Update errors are recorded and reported as [FAIL]; the
    script still exits 0, so provisioning goes on and the verification report
    (collect-inventory.ps1) shows the problem.
#>
[CmdletBinding()]
param(
    [int]$Pass = 1,
    [string]$Categories = 'Security Updates,Critical Updates',
    [switch]$ReportOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'lib\LabCommon.psm1') -Force -DisableNameChecking

$title = if ($ReportOnly) { 'Windows Update scan (report only)' } else { "Windows Update pass $Pass" }

$rc = Invoke-LabMain -Name 'install-updates' -Description $title -Body {

    $wanted = @($Categories -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $all    = $wanted -contains 'All'
    $resultCodes = @{ 0 = 'NotStarted'; 1 = 'InProgress'; 2 = 'Succeeded'; 3 = 'SucceededWithErrors'; 4 = 'Failed'; 5 = 'Aborted' }

    function Convert-Update($u) {
        $cats = @(); foreach ($c in $u.Categories) { $cats += [string]$c.Name }
        $kbs  = @(); foreach ($k in $u.KBArticleIDs) { $kbs += "KB$k" }
        [ordered]@{
            title      = [string]$u.Title
            kb         = ($kbs -join ',')
            categories = $cats
            severity   = [string]$u.MsrcSeverity
            sizeMB     = [math]::Round(([double]$u.MaxDownloadSize) / 1MB, 1)
            updateId   = [string]$u.Identity.UpdateID
        }
    }

    Write-LabStep 'Windows Update service'
    $wu = Get-Service -Name wuauserv
    if ($wu.StartType -eq 'Disabled') {
        Set-Service -Name wuauserv -StartupType Manual
        Write-LabOk 'wuauserv was disabled; set to Manual'
    } else {
        Write-LabOk "wuauserv start type: $($wu.StartType)"
    }
    if (Test-LabPendingReboot) { Write-LabWarn 'a reboot is already pending; results may be incomplete until it happens' }

    Write-LabStep ('Search ({0})' -f ($(if ($all) { 'all classifications' } else { $wanted -join ', ' })))
    $state = Get-LabState -Key 'updates'
    $history = @()
    if ($state -and $state.passes) { $history = @($state.passes) }

    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $session.ClientApplicationID = 'WinLab'
        $searcher = $session.CreateUpdateSearcher()
        $started  = Get-Date
        $search   = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
        Write-LabOk ("search finished in {0:N0} s, {1} update(s) not installed" -f ((Get-Date) - $started).TotalSeconds, $search.Updates.Count)
    } catch {
        $msg = $_.Exception.Message
        Write-LabFail "Windows Update search failed: $msg"
        Write-LabInfo 'check internet access from the VM (winlab-nat network) and the system clock'
        $record = [ordered]@{ pass = $Pass; at = (Get-Date).ToUniversalTime().ToString('o'); error = $msg; installed = @(); failed = @(); remaining = -1 }
        if ($ReportOnly) {
            Save-LabState -Key 'updates-scan' -Data ([ordered]@{ scannedAt = $record.at; error = $msg; categories = $wanted; applicable = @() })
        } else {
            Save-LabState -Key 'updates' -Data ([ordered]@{ categories = $wanted; lastError = $msg; complete = $false; passes = @($history + $record) })
        }
        return
    }

    $selected = New-Object -ComObject Microsoft.Update.UpdateColl
    $list = @()
    for ($i = 0; $i -lt $search.Updates.Count; $i++) {
        $u = $search.Updates.Item($i)
        if ($u.BrowseOnly) { continue }
        $cats = @(); foreach ($c in $u.Categories) { $cats += [string]$c.Name }
        if (-not $all -and -not ($cats | Where-Object { $wanted -contains $_ })) { continue }
        [void]$selected.Add($u)
        $list += Convert-Update $u
    }

    if ($list.Count -eq 0) {
        Write-LabOk 'no applicable updates: system is current for the selected classifications'
    } else {
        foreach ($item in $list) {
            Write-LabInfo ("{0,-10} {1,-9} {2,7} MB  {3}" -f $item.kb, $item.severity, $item.sizeMB, $item.title)
        }
    }

    if ($ReportOnly) {
        Save-LabState -Key 'updates-scan' -Data ([ordered]@{
            scannedAt     = (Get-Date).ToUniversalTime().ToString('o')
            categories    = $wanted
            applicable    = @($list)
            rebootPending = (Test-LabPendingReboot)
        })
        Write-LabOk ("{0} applicable update(s) recorded in C:\lab\state\updates-scan.json" -f $list.Count)
        return
    }

    $record = [ordered]@{
        pass = $Pass; at = (Get-Date).ToUniversalTime().ToString('o'); error = ''
        found = $list.Count; installed = @(); failed = @(); rebootRequired = $false; remaining = 0
    }

    if ($list.Count -gt 0) {
        Write-LabStep ('Download {0} update(s), {1:N0} MB' -f $list.Count, (($list | Measure-Object -Property sizeMB -Sum).Sum))
        for ($i = 0; $i -lt $selected.Count; $i++) {
            $u = $selected.Item($i)
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
        }
        $downloader = $session.CreateUpdateDownloader()
        $downloader.Updates = $selected
        $started = Get-Date
        $dl = $downloader.Download()
        $dlText = $resultCodes[[int]$dl.ResultCode]
        $dlMsg = 'download result: {0} after {1:N0} s' -f $dlText, ((Get-Date) - $started).TotalSeconds
        if ([int]$dl.ResultCode -eq 2) { Write-LabOk $dlMsg } else { Write-LabWarn $dlMsg }

        $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
        for ($i = 0; $i -lt $selected.Count; $i++) {
            $u = $selected.Item($i)
            if ($u.IsDownloaded) { [void]$toInstall.Add($u) }
            else { Write-LabWarn "not downloaded: $($u.Title)"; $record.failed += (Convert-Update $u) }
        }

        if ($toInstall.Count -gt 0) {
            Write-LabStep ('Install {0} update(s)' -f $toInstall.Count)
            $installer = $session.CreateUpdateInstaller()
            try { $installer.ForceQuiet = $true } catch { }
            $installer.Updates = $toInstall
            $started = Get-Date
            $ir = $installer.Install()
            Write-LabInfo ('install result: {0} after {1:N0} min' -f $resultCodes[[int]$ir.ResultCode], ((Get-Date) - $started).TotalMinutes)
            for ($i = 0; $i -lt $toInstall.Count; $i++) {
                $u = $toInstall.Item($i)
                $r = $ir.GetUpdateResult($i)
                $entry = Convert-Update $u
                $entry.result  = $resultCodes[[int]$r.ResultCode]
                $entry.hresult = ('0x{0:X8}' -f $r.HResult)
                if ([int]$r.ResultCode -in 2, 3) {
                    Write-LabOk ("{0,-10} {1}" -f $entry.kb, $entry.title)
                    $record.installed += $entry
                } else {
                    Write-LabFail ("{0,-10} {1} ({2}, {3})" -f $entry.kb, $entry.title, $entry.result, $entry.hresult)
                    $record.failed += $entry
                }
            }
            $record.rebootRequired = [bool]$ir.RebootRequired
        }
    }

    $record.remaining = $list.Count - $record.installed.Count
    $pending = Test-LabPendingReboot
    if ($record.rebootRequired -or $pending) { Write-LabInfo 'reboot required: Vagrant restarts the VM before the next pass' }

    $complete = ($list.Count -eq 0)
    Save-LabState -Key 'updates' -Data ([ordered]@{
        categories    = $wanted
        lastError     = ''
        complete      = $complete
        rebootPending = $pending
        passes        = @($history + $record)
    })

    Write-LabStep 'Summary'
    Write-LabInfo ('found {0}, installed {1}, failed {2}' -f $list.Count, $record.installed.Count, $record.failed.Count)
    if ($complete) { Write-LabOk 'up to date' }
    elseif ($record.failed.Count -gt 0) { Write-LabWarn 'some updates failed; the next pass retries them' }
    else { Write-LabInfo 'the next pass picks up updates that depend on these' }
}
exit $rc
