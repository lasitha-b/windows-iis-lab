# NemesIIS practice lab (CVE-2026-142748)

This WinLab variant deploys a Windows Server 2022 evaluation VM (`vm01`) with
IIS + ASP.NET 4.x deliberately left in the pre-patch configuration, as a target
for practising CVE-2026-142748 (NemesIIS), the unauthenticated RCE in classic
ASP.NET on .NET Framework.

## Vulnerable state

- Windows Server 2022 evaluation, IIS + ASP.NET 4.x, app pool `LabAppPool`
  (CLR v4.0, Integrated pipeline), site `LabApp` on `http://<lab-ip>:8080/`.
- .NET Framework 4.8 in-box; `System.Web.dll` **4.8.4465.0**. The December 2026
  .NET Framework cumulative update (KB5139776 on Server 2022) is **not
  installed** (fixed build: 4.8.4813.0).
- `application/web.config` intentionally has **no `targetFramework`** on
  `<compilation>`/`<httpRuntime>`, so legacy path handling stays enabled.
- The baseline VM has `install_updates: false`; Windows Update is not applied.
- The app is deployed at `C:\inetpub\labapp`; staging copies live in
  `C:\lab\application`.

Do not "fix" these settings if you want the target to stay vulnerable.

## Host requirements

Linux with KVM, libvirt, Vagrant (+ vagrant-libvirt), Packer, and about 6 GB
for media plus 60 GB free disk per VM. `./lab doctor` checks the host setup.

## Deploy

```bash
cd windows-iis-lab
./deploy-nemesiis-lab.sh --yes
```

What it does:

1. `./lab host-setup` - libvirt storage pool and the `winlab-nat` /
   `winlab-lab` networks (idempotent).
2. `./lab media` if the ISO files are missing (~6 GB download).
3. `./lab box` if the Vagrant box is missing (~30-45 min build).
4. `./lab up vm01` - provision Windows, .NET, IIS and the sample app
   (~10 min for the baseline; snapshots `app-configured` and `provisioned`).
5. Add the two Defender exclusions (see below).
6. Save the `nemesiis-lab` KVM snapshot.
7. Print the summary.

Options:

| Option | Effect |
|--------|--------|
| `--vm <name>` | target VM (default `vm01`) |
| `--with-vm02` | also build the patched comparison VM (vm02) |
| `--no-defender-exclusion` | skip step 5 (the PoC will be blocked) |
| `--no-snapshot` | skip step 6 |
| `--verify --poc-dir <dir>` | run `host/nemesiis-check.sh` afterwards |
| `--deps` | run `./lab deps` (installs host packages; sudo) |
| `--yes` | unattended; no confirmation prompt |

Re-running is safe: host setup is idempotent and existing media, box, VM and
snapshots are reused.

## Defender exclusions (read this)

The deployment adds two Microsoft Defender path exclusions **inside the lab
VM**:

```
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\Temporary ASP.NET Files
C:\Windows\Microsoft.NET\Framework\v4.0.30319\Temporary ASP.NET Files
```

Why: the exploit makes ASP.NET generate `App_Web_*.vb` in those directories.
Defender's `Exploit:Script/IISNemes.A!gen` signature quarantines the generated
file before `vbc.exe` can read it, so the page compiles but returns HTTP 500 and
the PoC cannot run. With the exclusions, the page compiles and the PoC can
execute.

Scope and risk:

- Only those two directories lose real-time scanning. Real-time protection
  remains enabled for the rest of the VM.
- This is a lab-only trade-off. Do not add these exclusions on a machine you
  care about, and never expose this VM.
- Without the exclusions, `host/nemesiis-check.sh` reports `BLOCKED` (exit 3)
  instead of `VULNERABLE` (exit 0).

Verify and remove (inside the guest; `./lab ps` runs PowerShell over WinRM):

```bash
./lab ps vm01 "(Get-MpPreference).ExclusionPath"
./lab ps vm01 "Remove-MpPreference -ExclusionPath 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\Temporary ASP.NET Files','C:\Windows\Microsoft.NET\Framework\v4.0.30319\Temporary ASP.NET Files'"
```

## Verify with the public PoC

```bash
git clone --depth 1 https://github.com/dinosn/CVE-2026-142748 /tmp/CVE-2026-142748
./host/nemesiis-check.sh http://10.78.0.11:8080 /tmp/CVE-2026-142748
```

Expected on a working target:

```
status=HTTP/1.1 200 OK
result=VULNERABLE marker=NEMESIIS-RCE:WINLAB-BASE
```

`host/nemesiis-check.sh` exit codes: `0` vulnerable, `1` not confirmed,
`2` setup error, `3` compiled-but-blocked (Defender, C#/debug), `4` patched /
request rejected.

Defender and ASP.NET telemetry: run `host/nemesiis-defender-report.ps1` inside
the guest. It lists detections for `Exploit:Script/IISNemes.A!gen`, ASP.NET
1309/1310 events and recent IIS 500s.

## Snapshots and reset

WinLab uses KVM snapshots as the reset path (UEFI requires the VM to be shut
down; the lab script handles that):

```bash
./lab snapshot list vm01
./lab reset vm01 nemesiis-lab
```

Restoring `app-configured` or `provisioned` reverts the Defender exclusions and
returns to the pre-NemesIIS configuration. The `nemesiis-lab` snapshot is taken
after the exclusions, so use it for a working target.

## Isolation and safety

- `winlab-nat` 10.77.0.0/24: NAT, outbound only (Vagrant/WinRM, updates).
- `winlab-lab` 10.78.0.0/24: isolated, host <-> VM and VM <-> VM only.
- The app is intentionally vulnerable. Do not bridge the VM, add port
  forwards, or expose port 8080 beyond the isolated network.
- The Windows Server 2022 evaluation is for lab use and expires.
- Credentials (`vagrant`/`vagrant`) are lab-only.

## Troubleshooting

- `./lab ps` uses `vagrant winrm`; it needs a Vagrant version with the WinRM
  command (2.4.x here). If it fails, run `./lab doctor`.
- If `vagrant` fails with a TMPDIR error, `export TMPDIR=/tmp` first (a stale
  TMPDIR in the host shell profile is a known gotcha on the reference host).
- `application/` is the source of truth. Files added directly inside the guest
  (for example a manual `test.aspx`) are not part of a clean deployment.
