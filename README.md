# WinLab: Windows Server 2022 IIS laboratory on KVM/libvirt + Vagrant

Two Windows Server 2022 Standard (Desktop Experience) servers, built from
Microsoft's evaluation ISO without any clicks, provisioned over WinRM with
PowerShell, and reset in about a minute from KVM snapshots.

| VM | Hostname | Role | What it gets |
|----|----------|------|--------------|
| `vm01` | `WINLAB-BASE` | baseline | IIS 10, ASP.NET 4.x, .NET Framework 4.8, IIS Management Console, Windows Authentication, sample ASP.NET app. **No updates** (patch level of the ISO). |
| `vm02` | `WINLAB-UPD` | updated | The same build and configuration, **plus all applicable Microsoft security and critical updates**. |

Both VMs get an inventory, a verification report and a patch comparison
(`reports/`), downloaded to the host automatically.

Everything runs on KVM/QEMU through libvirt and vagrant-libvirt. VirtualBox
and VMware are not used.

---

## How it works

```
 one time                                     every lab (re)build
 ─────────                                     ───────────────────
 ./lab deps        host packages + plugin      ./lab up
 ./lab host-setup  libvirt pool + networks       phase 1  vagrant up: OS, .NET, IIS, app   -> snapshot app-configured
 ./lab media       eval ISO + virtio-win          phase 2  updates (vm02), scans, reports    -> snapshot provisioned
 ./lab box         Packer: unattended install                 reports/vm01, reports/vm02, reports/comparison.*
                   -> Vagrant box (libvirt)    ./lab reset   back to 'provisioned' in ~1 min
```

### Why a Packer-built box (the Vagrant limitation)

Vagrant cannot install an operating system from an ISO: `vagrant up` clones a
*box* (a pre-installed disk image) and then talks to it over SSH or WinRM.
vagrant-libvirt can attach an ISO, but Vagrant would sit waiting for a WinRM
endpoint that only exists once Windows Setup, the drivers and the WinRM
configuration have finished. There is also no official Microsoft Vagrant box
for Windows Server 2022 with the libvirt provider. Community images exist
(for example the boxes built by [rgl/windows-vagrant](https://github.com/rgl/windows-vagrant)),
but they are third-party builds; even that project builds its own from the
eval ISO.

So the lab does the reliable thing in two steps:

1. **`./lab box`** runs [Packer](https://developer.hashicorp.com/packer) (QEMU
   builder, KVM) once: it boots the official evaluation ISO under UEFI with
   `unattended/autounattend.xml` and the VirtIO drivers on a second CD, installs
   Windows unattended, enables WinRM, and saves the disk as a libvirt Vagrant box.
2. **`./lab up` / `vagrant up`** clones that box twice and provisions it.

The ISO is only touched in step 1. Rebuilding the lab never reinstalls Windows.

### Windows installation details

| Topic | How it is handled |
|-------|-------------------|
| Media | Microsoft Evaluation Center ISO (`SERVER_EVAL_x64FRE_en-us.iso`), checksummed in `$LAB_DATA_DIR/iso/SHA256SUMS`. Image index 2 = Standard, Desktop Experience. |
| Drivers | virtio-win (Fedora project, Red Hat-signed). Setup loads viostor/vioscsi/NetKVM in WinPE; NetKVM, Balloon, vioserial, viorng, pvpanic and fwcfg are staged offline; the guest tools (incl. QEMU guest agent) are installed at first logon. |
| Firmware | UEFI via OVMF (no Secure Boot), q35 machine, GPT disk: EFI 260 MB + MSR + C:. No recovery partition, so C: can be grown. Packer answers the UEFI "Press any key to boot from CD" prompt. |
| Disk | virtio-blk, 60 GB virtual, discard/TRIM on, compacted qcow2 box (about 8 GB). |
| Accounts | Built-in `Administrator` and the automation account `vagrant` (local admin), password from `config/lab.env`. Plaintext only in the rendered answer file in `$LAB_DATA_DIR/build/cd`; Setup and the cleanup script remove it from the image. |
| WinRM | Enabled at first logon (HTTP 5985, Basic + unencrypted for Packer). Each lab VM turns Basic and unencrypted off in `bootstrap.ps1`, so Vagrant uses Negotiate (NTLM with message encryption). |
| Updates | Automatic Windows Update is disabled by policy in the image and on both VMs; only `install-updates.ps1` installs updates, on vm02. |
| Licensing | Evaluation edition, no product key. See [Evaluation limits](#evaluation-limits). |

---

## Requirements

* CPU with VT-x/AMD-V, `/dev/kvm`
* 16 GB RAM or more (two VMs at 4 GB each; the image build uses `BUILD_MEMORY_MB`)
* About 45 GB free where `LAB_DATA_DIR` lives (ISOs 6 GB, box cache 8 GB, two VM
  overlays 5-15 GB each), plus about 8 GB under `~/.vagrant.d` for the box
* Rocky Linux / Alma / RHEL 9-10, Fedora, or Arch Linux. `./lab deps` handles
  dnf (EPEL, CRB, HashiCorp repo) and pacman (+ AUR for Vagrant).

Tested on Rocky Linux 10.3 (libvirt 12.5, QEMU 10.1, Vagrant 2.4.9, vagrant-libvirt 0.12.2, Packer 1.16.3).

---

## Quick start

```bash
cd windows-iis-lab

# Optional: keep big files on another disk
echo 'LAB_DATA_DIR=/mnt/ssd-250/winlab' > config/local.env

./lab deps          # 1. packages, libvirt daemons, groups, vagrant-libvirt plugin
                    #    (log out/in if it added you to the libvirt or kvm group)
./lab host-setup    # 2. storage pool 'winlab', networks winlab-nat + winlab-lab
./lab media         # 3. ~5 GB eval ISO + ~0.8 GB virtio-win ISO, checksums, driver extract
./lab box           # 4. unattended install -> Vagrant box   (~30-45 min, once)
./lab up            # 5. both servers, provisioned + snapshotted (~1-2 h, mostly updates)

./lab status        # state, IPs, snapshots, HTTP health
./lab rdp vm01      # desktop
firefox http://10.78.0.11:8080/   # sample app (baseline); vm02 is 10.78.0.12
```

`./lab setup` runs steps 2-4 in one go. Plain `vagrant up` also works: it
provisions everything in one run, without the intermediate snapshot.

---

## Configuration

| File | Purpose |
|------|---------|
| `config/lab.env` | Media URLs, image index, credentials, box name, build CPU/RAM, OVMF paths (auto-detected), libvirt URI/pool. Read by bash, Packer and the Vagrantfile. |
| `config/local.env` | Your machine's overrides (git-ignored), e.g. `LAB_DATA_DIR`, `BUILD_CPUS`. |
| `config/lab.yml` | The VMs: name, hostname, role, CPUs, memory, disk, MACs/IPs, HTTP port, WinRM hardening; update classifications and number of update passes. |
| `config/libvirt/*.xml` | The two libvirt networks. The DHCP reservations must match the MACs/IPs in `lab.yml`. |

Change VM resources in `lab.yml` (`defaults:` or per VM), then `./lab rebuild <vm>`
(or `vagrant reload <vm>` for CPU/RAM only). Add a third VM by copying a `vms:`
entry with new MACs/IPs and adding matching `<host>` lines to both network XMLs
(`virsh net-update` or re-define).

---

## Provisioning

All PowerShell scripts are idempotent, write a transcript to `C:\lab\logs\`,
print `==> step` / `[ OK ]` / `[WARN]` / `[FAIL]` lines, and share helpers from
`scripts/lib/LabCommon.psm1`. Errors stop the script with the failing line and
stack trace, and Vagrant stops provisioning.

| Provisioner | Script | Does |
|-------------|--------|------|
| `prepare`, `upload-scripts`, `upload-app` | – | copy `scripts/` and `application/` to `C:\lab\` |
| `bootstrap` | `bootstrap.ps1` | role marker, time zone, grow C:, Windows Update policy, Private network profile, RDP/ICMP/WinRM firewall rules (local subnet), WinRM hardening, Server Manager/IE ESC/power plan, eval licence and VirtIO check |
| `dotnet` | `install-dotnet.ps1` | .NET 4.x features; verifies .NET Framework 4.8 (in-box on 2022; the Microsoft offline installer is used only if older) |
| `iis` | `install-iis.ps1` | IIS role services incl. ASP.NET 4.x, ISAPI, Windows Authentication, Management Console and scripting tools; verifies modules and services |
| `app` | `configure-iis.ps1` | deploys `application/` to `C:\inetpub\labapp`, app pool `LabAppPool` (CLR v4.0, integrated), site `LabApp` on port 8080, `/secure` = Windows auth only, firewall rule, HTTP verification |
| `updates-1..N` | `install-updates.ps1` | vm02 only: Windows Update Agent API search, download and install of the configured classifications, reboot after each pass (baseline VMs skip these) |
| `updates-scan` | `install-updates.ps1 -ReportOnly` | both: records which applicable updates are missing |
| `verify-app` | `configure-iis.ps1 -VerifyOnly` | re-checks the app (after the updates) |
| `inventory` | `collect-inventory.ps1` | inventory + verification + HTML report, downloaded to `reports/<vm>/` |

Re-run any of them: `./lab provision vm02 -- --provision-with app` or
`vagrant provision vm02 --provision-with app`.

---

## KVM snapshots (fast reset)

Installing Windows and the updates takes the longest, so the lab is designed
to be **reset from snapshots** rather than destroyed and recreated.

`./lab up` takes these automatically:

| Snapshot | State |
|----------|-------|
| `app-configured` | OS, .NET, IIS, ASP.NET and the sample app configured; **before** Windows updates |
| `provisioned` | Fully provisioned: vm02 patched, scans done, reports collected |

```bash
./lab reset                        # all VMs back to 'provisioned' and booted (~1 min)
./lab reset vm02 app-configured    # vm02 back to before the updates (repeat the patching)
./lab snapshot save all before-test "before my experiment"
./lab snapshot list
./lab snapshot restore vm01 before-test
./lab snapshot delete all before-test
```

These are libvirt internal qcow2 snapshots (`virsh snapshot-*`) of the domains
`winlab-vm01` / `winlab-vm02`, stored inside each VM's overlay disk in the
`winlab` pool. Saving shuts the VM down cleanly first and starts it again
afterwards. libvirt only allows snapshots of a *running* UEFI VM when the NVRAM
is qcow2, which vagrant-libvirt cannot configure, so these are offline
snapshots taken with Windows cleanly shut down. Restoring powers the VM off,
reverts and boots it.

`./lab destroy` removes the snapshots together with the VMs; `./lab rebuild`
reinstalls the lab from the box (phases 1-2 again). Neither touches the box.

---

## Access

| What | How |
|------|-----|
| Remote Desktop | `./lab rdp vm01` (FreeRDP, user `vagrant`) or any RDP client to `10.78.0.11:3389` / `10.78.0.12:3389` from the host |
| Sample app | `http://10.78.0.11:8080/`, `/secure/` (Windows auth, log in as `WINLAB-BASE\vagrant`), `/health.aspx` |
| PowerShell | `./lab ps vm02 'Get-HotFix'` (elevated over WinRM) or `vagrant winrm vm02 -s powershell -c '...'` |
| Console | `./lab console vm01` (virt-viewer, or the VNC address on 127.0.0.1) |
| From another machine | SSH tunnel through the host, e.g. `ssh -L 13389:10.78.0.11:3389 host` then RDP to `localhost:13389` |

Credentials: `vagrant` / `WIN_PASSWORD` (default `vagrant`), and `Administrator` with the same password.

---

## Reports

After `./lab up` (and every `./lab reports`):

```
reports/
├── vm01/  inventory.json  inventory.html  verification.json  hotfixes.csv
│          features.csv  update-history.csv  logs.zip
├── vm02/  ...
├── comparison.md / comparison.html / comparison.json
```

The comparison shows OS build (e.g. `20348.587 -> 20348.4xxx`), hotfixes only on
vm02, what Windows Update installed, the applicable patches each server still
lacks, version changes of key binaries (`ntoskrnl.exe`, `http.sys`,
`System.Web.dll`, `clr.dll`, ...), feature differences, and whether the IIS
application configuration is identical.

`./lab verify` prints every PASS/WARN/FAIL check of both servers and exits 1
on any FAIL (usable in scripts/CI).

---

## Networking and isolation

| Network | Subnet | Type | Used for |
|---------|--------|------|----------|
| `winlab-nat` | 10.77.0.0/24 | libvirt NAT | Vagrant/WinRM management; outbound internet for Windows Update. Nothing is published to the LAN. |
| `winlab-lab` | 10.78.0.0/24 | isolated (no forwarding) | host ↔ VMs and VM ↔ VM only: RDP, HTTP, ping |

Fixed addresses come from DHCP reservations: vm01 = .11, vm02 = .12 on both
networks. Windows firewall rules added by the lab accept only the local subnet.
To cut the baseline server off the internet completely, set the NAT link down:
`virsh domif-setlink winlab-vm01 52:54:00:77:00:11 down` (WinRM via Vagrant then
stops working until you set it `up` again; RDP/HTTP on the lab network keep working).

---

## Evaluation limits

* Evaluation edition, valid **180 days** from installation; `bootstrap.ps1` and the
  report show the days left. Microsoft states evaluations must activate over the
  internet within 10 days, otherwise Windows shuts down periodically. The VMs
  activate through the NAT network.
* Extend with `slmgr /rearm` (up to 5 times, 180 days each) then reboot:
  `./lab ps vm01 'cscript //nologo C:\Windows\System32\slmgr.vbs /rearm'`.
* Or rebuild the box (`./lab box --force`) for a fresh 180 days. The VMs are not
  sysprepped (both share the box's machine SID); that is fine for standalone
  workgroup servers, but sysprep them before joining both to one domain.
* For lab/evaluation use only, under the Microsoft Evaluation Agreement.

---

## Command reference

```
./lab deps | host-setup | media | box [--force] | setup
./lab up [vm...]          ./lab status            ./lab start|halt [vm...]
./lab provision [vm] [-- vagrant args]            ./lab destroy|rebuild [vm...]
./lab snapshot save|list|restore|delete ...       ./lab reset [vm|all] [name]
./lab rdp <vm>   ./lab ps <vm> <cmd>   ./lab console <vm>
./lab reports    ./lab compare         ./lab verify   ./lab doctor   ./lab clean
```

Equivalent raw commands: `vagrant status`, `vagrant up vm01`, `vagrant halt`,
`vagrant destroy -f`, `virsh -c qemu:///system list --all`,
`virsh snapshot-list winlab-vm01`.

---

## Project layout

```
windows-iis-lab/
├── lab                       control script (wraps everything below)
├── Vagrantfile               two libvirt VMs, provisioners, report download trigger
├── config/                   lab.env, local.env, lab.yml, libvirt network XML
├── unattended/               autounattend.xml (template), setup-winrm.ps1 (first logon)
├── packer/                   windows-2022.pkr.hcl + image configure/cleanup scripts
├── scripts/                  bootstrap, install-iis, install-dotnet, configure-iis,
│   └── lib/LabCommon.psm1    install-updates, collect-inventory + shared module
├── application/              sample ASP.NET 4.8 Web Forms app (Default, health, secure/)
├── host/                     install-deps, configure-libvirt, prepare-media, build-box,
│                             compare-inventory.py, lib.sh
└── reports/                  downloaded inventories and comparisons
```

---

## Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `./lab box`: Packer waits for WinRM forever | Watch the install: Packer prints `vnc://127.0.0.1:59xx`; connect a VNC viewer (through `ssh -L` if remote). A stuck "Press any key to boot from CD" means the key presses came too early or late: rerun. Setup errors about drivers usually mean the virtio set is missing: `./lab media`. Logs: `$LAB_DATA_DIR/build/packer.log`, in the guest `C:\Windows\Temp\winlab-setup-winrm.log` and `C:\Windows\Panther\setupact.log`. |
| Build sits at "Provisioning with powershell" (or Vagrant hangs) and the VM is idle | Look at the screen: `./lab screenshot` (box build). Check the host disk: `sudo dmesg \| grep -i "I/O error"`. A failing disk under `LAB_DATA_DIR` freezes the guest while WinRM still accepts TCP connections; `./lab box`/`./lab up` refuse to start when the data disk is read-only or logged I/O errors. |
| `vagrant plugin install vagrant-libvirt` fails | Needs `libvirt-devel`, `gcc`, `make`, `pkgconf` (installed by `./lab deps`, which also retries with explicit `CONFIGURE_ARGS`). After a Ruby or Vagrant upgrade: `vagrant plugin expunge --reinstall`. |
| `Call to virConnectOpen failed` / permission denied | Add yourself to the `libvirt` group and log in again; `virsh -c qemu:///system list` must work without sudo. |
| `Network winlab-nat ... address` mismatch | The network XML and `management_network_address` in the Vagrantfile disagree; re-run `./lab host-setup` after editing both. |
| Vagrant waits for WinRM after `up` | `./lab console vmXX` to see the screen; `virsh -c qemu:///system net-dhcp-leases winlab-nat` should list the VM. If you set `harden_winrm: false` → `true` while a VM was running with Basic only, re-run `bootstrap`. |
| `updates-N` reports "search failed" | No internet from vm02. Check `./lab ps vm02 'Test-NetConnection www.microsoft.com -Port 443'`. On hosts running Docker, its `FORWARD DROP` policy can block libvirt NAT: allow the bridge, e.g. `sudo iptables -I DOCKER-USER -i virbr-wlnat -j ACCEPT; sudo iptables -I DOCKER-USER -o virbr-wlnat -j ACCEPT`, or add the bridge to the firewalld `libvirt` zone. |
| Update pass takes very long | The first cumulative update is large (~1 GB download, 20-40 min install). Progress: `./lab ps vm02 'Get-Content C:\lab\logs\install-updates.log -Tail 20'`. |
| VMware VMs fail to start / KVM VMs fail to start | KVM and VMware Workstation cannot run VMs at the same time on one host. Stop one before using the other (`./lab halt`). |
| SELinux denials on the pool | `./lab host-setup` labels `$LAB_DATA_DIR/pool` as `virt_image_t`; check `ausearch -m avc -ts recent`. |
| `snapshot-create-as` refused | Snapshots are taken with the VM shut off (UEFI); `./lab snapshot save` does this for you. Don't use `virsh snapshot-create-as` on a running lab VM. |
| Out of disk space | `./lab clean` removes build leftovers; `vagrant box remove winlab/win2022-eval` frees ~8 GB once the VMs exist only if you will not recreate them; snapshots grow the overlays (`qemu-img info -U`). |
| Eval expired / hourly shutdowns | `slmgr /rearm` as above, or rebuild the box. |

### Arch Linux notes

`./lab deps` installs `qemu-base libvirt edk2-ovmf dnsmasq nftables libisoburn packer freerdp python-yaml base-devel`
and Vagrant from the AUR (`yay`/`paru`); the AUR package uses the system Ruby, so
vagrant-libvirt builds with `base-devel` and `pkgconf`. OVMF is picked up from
`/usr/share/edk2/x64/OVMF_CODE.4m.fd`. Enable the modular daemons
(`virtqemud.socket`, `virtnetworkd.socket`, `virtstoraged.socket`) or `libvirtd.service`.
