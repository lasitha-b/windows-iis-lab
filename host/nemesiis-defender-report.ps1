<#
.SYNOPSIS
    WinLab guest-side Defender/ASP.NET telemetry for CVE-2026-142748 (NemesIIS).
.DESCRIPTION
    Read-only. Reports Defender status and exclusions, detections for the
    NemesIIS signature (default ThreatID 2147984015), recent ASP.NET
    compilation/unhandled-exception events, and recent IIS 500s.
    Run inside winlab-vm01 (WinRM or RDP). Changes nothing.
.PARAMETER Hours
    Lookback window in hours. Default 24.
.PARAMETER ThreatId
    Defender threat id. Default 2147984015 (Exploit:Script/IISNemes.A!gen).
#>
[CmdletBinding()]
param(
    [int]$Hours = 24,
    [int]$ThreatId = 2147984015
)

$ErrorActionPreference = 'Continue'
$since = (Get-Date).AddHours(-$Hours)

"== Defender status =="
$s = Get-MpComputerStatus
"RealTimeProtectionEnabled=$($s.RealTimeProtectionEnabled) AMServiceEnabled=$($s.AMServiceEnabled) AntivirusEnabled=$($s.AntivirusEnabled) SignatureVersion=$($s.AntivirusSignatureVersion) SignatureAge=$($s.AntivirusSignatureAge)"
$ex = @((Get-MpPreference).ExclusionPath)
"ExclusionPath=" + ($ex -join ';')

"== Threat $ThreatId detections (last $Hours h) =="
$det = @(Get-MpThreatDetection -ErrorAction SilentlyContinue |
    Where-Object { $_.ThreatID -eq $ThreatId -and $_.InitialDetectionTime -ge $since } |
    Sort-Object InitialDetectionTime -Descending)
if ($det.Count -eq 0) {
    'none'
} else {
    foreach ($d in $det) {
        $files = @($d.Resources | Where-Object { $_ -like 'file:*' -and $_ -notlike 'containerfile:*' })
        "time=$($d.InitialDetectionTime.ToString('o')) action_ok=$($d.ActionSuccess) files=$($files.Count) process=$($d.ProcessName)"
        $files | Select-Object -First 3 | ForEach-Object { "  $_" }
    }
}

"== Threat names =="
$threats = @(Get-MpThreat -ErrorAction SilentlyContinue | Where-Object { $_.ThreatID -eq $ThreatId })
if ($threats.Count -eq 0) { 'none' } else {
    $threats | ForEach-Object { "name=$($_.ThreatName) severity=$($_.SeverityID)" }
}

"== ASP.NET events (last $Hours h) =="
$events = @(Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=$since} -ErrorAction SilentlyContinue |
    Where-Object { $_.ProviderName -like 'ASP.NET*' -and $_.Id -in 1305, 1309, 1310 } |
    Sort-Object TimeCreated -Descending | Select-Object -First 10)
if ($events.Count -eq 0) { 'none' } else {
    foreach ($e in $events) {
        $m = [string]$e.Message
        $type = if ($m -match 'Exception type:\s*([^\r\n]+)') { $Matches[1].Trim() } else { '' }
        $msg  = if ($m -match 'Exception message:\s*([^\r\n]+)') { $Matches[1].Trim() } else { '' }
        $url  = if ($m -match 'Request URL:\s*([^\r\n]+)') { $Matches[1].Trim() } else { '' }
        "time=$($e.TimeCreated.ToString('o')) id=$($e.Id) type=$type"
        if ($url) { "  url=$url" }
        if ($msg) { "  msg=$msg" }
    }
}

"== Recent IIS 500 lines (newest log) =="
$log = Get-ChildItem 'C:\inetpub\logs\LogFiles' -Recurse -Filter *.log -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $log) {
    'none'
} else {
    $hits = @(Get-Content $log.FullName -Tail 500 -ErrorAction SilentlyContinue | Where-Object { $_ -match ' 500 ' } | Select-Object -Last 5)
    if ($hits.Count -eq 0) { 'none' } else {
        "log=$($log.FullName)"
        $hits | ForEach-Object { $_.Substring(0, [Math]::Min(300, $_.Length)) }
    }
}
