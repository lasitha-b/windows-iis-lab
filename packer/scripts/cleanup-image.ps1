<#
.SYNOPSIS
    Image build step 2: shrink the image before Packer compacts the qcow2.
#>
$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" }
function Ok([string]$m)   { Write-Host "    [ OK ] $m" }

Step 'Component store cleanup'
& dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet /NoRestart
Ok "DISM exit code $LASTEXITCODE"

Step 'Temporary files and setup leftovers'
$paths = @(
    'C:\Windows\Temp\*',
    "$env:TEMP\*",
    'C:\Windows\Panther\unattend*.xml',
    'C:\Windows\Panther\Unattend\*.xml',
    'C:\Windows\SoftwareDistribution\Download\*'
)
foreach ($p in $paths) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
Ok 'removed'

Step 'Event logs'
& wevtutil.exe el | ForEach-Object { & wevtutil.exe cl "$_" 2>$null }
Ok 'cleared'

Step 'TRIM free space (lets qemu-img drop unused blocks)'
Optimize-Volume -DriveLetter C -ReTrim -ErrorAction SilentlyContinue
Ok 'C: re-trimmed'
