<#
.SYNOPSIS
    First-logon preparation of a fresh Windows Server 2022 install (image build).

.DESCRIPTION
    Runs once from autounattend.xml FirstLogonCommands, from the drivers CD that
    Packer attaches. It:
      1. trusts the virtio-win driver publisher and installs the VirtIO guest
         tools (all drivers + QEMU guest agent),
      2. sets every network to the Private profile,
      3. enables WinRM over HTTP so Packer (and later Vagrant) can connect.

    Basic auth and unencrypted WinRM are enabled here because Packer needs them.
    Each lab VM switches them off again during bootstrap (harden_winrm in
    config/lab.yml), and Vagrant then uses encrypted Negotiate/NTLM.

    Log: C:\Windows\Temp\winlab-setup-winrm.log
#>
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

$log = 'C:\Windows\Temp\winlab-setup-winrm.log'
Start-Transcript -Path $log -Append | Out-Null

function Say([string]$Message) {
    Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}

try {
    $mediaRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
    $virtio    = Join-Path $mediaRoot 'virtio-win'
    Say "Media root: $mediaRoot"

    # --- 1. VirtIO guest tools ------------------------------------------------
    if (Test-Path $virtio) {
        Say 'Trusting VirtIO driver publisher certificates'
        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('TrustedPublisher', 'LocalMachine')
        $store.Open('ReadWrite')
        $seen = @{}
        Get-ChildItem -Path $virtio -Recurse -Filter '*.cat' | ForEach-Object {
            $sig = Get-AuthenticodeSignature -FilePath $_.FullName
            if ($sig.SignerCertificate -and -not $seen.ContainsKey($sig.SignerCertificate.Thumbprint)) {
                $seen[$sig.SignerCertificate.Thumbprint] = $true
                $store.Add($sig.SignerCertificate)
                Say ("  trusted: {0}" -f $sig.SignerCertificate.Subject)
            }
        }
        $store.Close()

        $tools = Join-Path $virtio 'virtio-win-guest-tools.exe'
        if (Test-Path $tools) {
            Say 'Installing virtio-win guest tools (drivers + QEMU guest agent)'
            $p = Start-Process -FilePath $tools -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
            Say ("  installer exit code: {0}" -f $p.ExitCode)
            if ($p.ExitCode -notin 0, 3010, 1641) {
                Say '  WARNING: guest tools installer returned an error; drivers staged by Setup are still present'
            }
        } else {
            Say 'WARNING: virtio-win-guest-tools.exe not found on media'
        }
        # NetKVM re-binds the adapter; give the network stack a moment.
        Start-Sleep -Seconds 15
    } else {
        Say "WARNING: $virtio not found; skipping VirtIO guest tools"
    }

    # --- 2. Accounts ----------------------------------------------------------
    Say 'Disabling password expiry for enabled local accounts'
    Get-LocalUser | Where-Object Enabled | Set-LocalUser -PasswordNeverExpires $true

    # --- 3. Network profile ---------------------------------------------------
    Say 'Setting network profiles to Private'
    # "Unidentified networks" policy -> Private, so new NICs never land in Public.
    $nlKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\CurrentVersion\NetworkList\Signatures\010103000F0000F0010000000F0000F0C967A3643C3AD745950DA7859209176EF5B87C875FA20DF21951640E807D7C24'
    New-Item -Path $nlKey -Force | Out-Null
    New-ItemProperty -Path $nlKey -Name Category -PropertyType DWord -Value 1 -Force | Out-Null
    for ($i = 0; $i -lt 10; $i++) {
        $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
        if ($profiles.Count -gt 0) { break }
        Start-Sleep -Seconds 3
    }
    Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object NetworkCategory -ne 'DomainAuthenticated' |
        Set-NetConnectionProfile -NetworkCategory Private

    # --- 4. WinRM ---------------------------------------------------------------
    Say 'Configuring WinRM (HTTP 5985)'
    Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
    Set-Item -Path WSMan:\localhost\Service\AllowUnencrypted -Value $true -Force
    Set-Item -Path WSMan:\localhost\Service\Auth\Basic -Value $true -Force
    Set-Item -Path WSMan:\localhost\MaxTimeoutms -Value 7200000 -Force
    Set-Item -Path WSMan:\localhost\Shell\MaxMemoryPerShellMB -Value 2048 -Force
    Set-Item -Path WSMan:\localhost\Plugin\Microsoft.PowerShell\Quotas\MaxMemoryPerShellMB -Value 2048 -Force
    # Full admin token for local administrators over the network (UAC remote restrictions).
    New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
        -Name LocalAccountTokenFilterPolicy -PropertyType DWord -Value 1 -Force | Out-Null

    if (-not (Get-NetFirewallRule -Name 'WinLab-WinRM-HTTP' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'WinLab-WinRM-HTTP' -DisplayName 'WinLab WinRM (HTTP-In)' `
            -Direction Inbound -Protocol TCP -LocalPort 5985 -Action Allow -Profile Any | Out-Null
    }
    Set-Service -Name WinRM -StartupType Automatic
    Restart-Service -Name WinRM -Force
    Say 'WinRM ready'
}
catch {
    Say ("ERROR: {0}" -f $_.Exception.Message)
    Say ($_.ScriptStackTrace)
}
finally {
    Stop-Transcript | Out-Null
}
