#!/usr/bin/env bash
# deploy-nemesiis-lab.sh - deploy the WinLab NemesIIS practice target (CVE-2026-142748).
#
# The target is the Windows Server 2022 evaluation VM "vm01": IIS + ASP.NET 4.x,
# deliberately left on the pre-patch in-box .NET Framework 4.8 build
# (System.Web.dll 4.8.4465.0; fixed build is 4.8.4813.0) with the sample app in
# the legacy path-handling configuration.
#
# Run from the project root on a Linux/KVM host:
#   ./deploy-nemesiis-lab.sh --yes
#
# The VM is intentionally vulnerable. Keep it on the isolated libvirt networks;
# never bridge it or expose it to an untrusted network.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd)
# shellcheck source=host/lib.sh
source "$ROOT/host/lib.sh"
load_config
cd "$PROJECT_ROOT"

TARGET_VM=vm01
WITH_VM02=0
DEFENDER_EXCLUSION=1
SAVE_SNAPSHOT=1
DO_VERIFY=0
POC_DIR=${NEMESIIS_POC_DIR:-}
RUN_DEPS=0
ASSUME_YES=0

usage() {
    cat <<'EOF'
deploy-nemesiis-lab.sh - deploy the WinLab NemesIIS (CVE-2026-142748) target

Usage: ./deploy-nemesiis-lab.sh [options]

  --vm <name>              target VM (default: vm01)
  --with-vm02              also build the patched comparison VM (vm02)
  --no-defender-exclusion  skip the ASP.NET temp-directory Defender exclusions
  --no-snapshot            skip the post-setup KVM snapshot 'nemesiis-lab'
  --verify                 run host/nemesiis-check.sh after deployment
  --poc-dir <dir>          directory containing the public PoC's poc.py
  --deps                   run ./lab deps (installs host packages; sudo)
  --yes                    do not prompt for confirmation
  -h, --help               show this help

First run downloads ~6 GB of media and builds the Vagrant box (~30-45 min);
provisioning the baseline VM takes ~10 min. Later runs reuse everything and are
safe to re-run.

Notes:
  * The baseline VM deliberately has no Windows updates: .NET Framework 4.8 is
    in-box (System.Web.dll 4.8.4465.0), and the December 2026 .NET cumulative
    update (KB5139776) is not installed. The app config has no targetFramework,
    so legacy path handling is on.
  * The Defender exclusions are for the two ASP.NET temporary compilation
    directories only. Without them Defender's Exploit:Script/IISNemes.A!gen
    signature quarantines the generated App_Web_*.vb and the page returns 500.
    Real-time protection stays enabled for the rest of the VM. See
    NEMESIIS-LAB.md for the full notes and the removal command.
  * Keep the VM on winlab-nat (10.77.0.0/24) and winlab-lab (10.78.0.0/24).
    It is a lab target; never expose it.
EOF
}

while (($#)); do
    case "$1" in
        --vm) TARGET_VM=${2:?--vm needs a value}; shift 2 ;;
        --with-vm02) WITH_VM02=1; shift ;;
        --no-defender-exclusion) DEFENDER_EXCLUSION=0; shift ;;
        --no-snapshot) SAVE_SNAPSHOT=0; shift ;;
        --verify) DO_VERIFY=1; shift ;;
        --poc-dir) POC_DIR=${2:?--poc-dir needs a value}; shift 2 ;;
        --deps) RUN_DEPS=1; shift ;;
        --yes) ASSUME_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

vm_field() { # vm field
    python3 - "$PROJECT_ROOT/config/lab.yml" "$1" "$2" <<'PY'
import sys, yaml
cfg = yaml.safe_load(open(sys.argv[1]))
for vm in cfg["vms"]:
    if vm["name"] == sys.argv[2]:
        v = vm.get(sys.argv[3], cfg.get("defaults", {}).get(sys.argv[3], ""))
        print(str(v).lower() if isinstance(v, bool) else v)
PY
}

[[ -n "$(vm_field "$TARGET_VM" hostname)" ]] || die "unknown VM '$TARGET_VM' in config/lab.yml"
[[ -x "$PROJECT_ROOT/lab" ]] || die "missing ./lab in $PROJECT_ROOT"

missing=()
for c in curl python3 qemu-img packer vagrant virsh; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
python3 -c 'import yaml' 2>/dev/null || missing+=("python3-PyYAML")
if ((${#missing[@]})); then
    if ((RUN_DEPS)); then
        step "Installing host dependencies (./lab deps)"
        ./lab deps
    else
        die "missing: ${missing[*]}. Run ./lab deps once (or re-run with --deps)."
    fi
fi
[[ -r /dev/kvm && -w /dev/kvm ]] || die "/dev/kvm not accessible; run ./lab deps, re-login, then ./lab doctor"
vagrant plugin list 2>/dev/null | grep -q '^vagrant-libvirt ' || die "vagrant-libvirt plugin missing; run ./lab deps"

banner "NemesIIS lab deployment"
info "target VM  : $TARGET_VM ($(vm_field "$TARGET_VM" hostname))"
info "application: http://$(vm_field "$TARGET_VM" lab_ip):$(vm_field "$TARGET_VM" http_port)/"
info "baseline (no Windows updates), legacy ASP.NET path handling"
warn "intentionally vulnerable VM; keep it on the isolated libvirt networks"
if ((!ASSUME_YES)); then
    [[ -t 0 ]] || die "stdin is not a terminal; re-run with --yes for unattended deployment"
    read -r -p "Proceed? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || die "aborted"
fi

step "One-time host setup (idempotent)"
./lab host-setup
if [[ ! -s "$WIN_ISO_PATH" || ! -s "$VIRTIO_ISO_PATH" ]]; then
    step "Downloading Windows Server 2022 + virtio-win media (~6 GB)"
    ./lab media
fi
if ! vagrant box list 2>/dev/null | grep -q "^${BOX_NAME} .*libvirt"; then
    step "Building the Windows Server 2022 Vagrant box (~30-45 min)"
    ./lab box
fi

step "Provisioning $TARGET_VM (baseline: no Windows updates)"
./lab up "$TARGET_VM"
if ((WITH_VM02)); then
    step "Provisioning vm02 (updated comparison; this can take 1-2 h)"
    ./lab up vm02
fi

if ((DEFENDER_EXCLUSION)); then
    step "Adding Defender exclusions for the ASP.NET temporary compilation directories"
    warn "lab only: those two directories lose real-time AV coverage; the rest of the VM keeps it"
    if ! ./lab ps "$TARGET_VM" "hostname" >/dev/null 2>&1; then
        die "./lab ps failed; ensure 'vagrant winrm' works and $TARGET_VM is running"
    fi
    ./lab ps "$TARGET_VM" "Add-MpPreference -ExclusionPath 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\Temporary ASP.NET Files','C:\Windows\Microsoft.NET\Framework\v4.0.30319\Temporary ASP.NET Files'"
    exclusions=$(./lab ps "$TARGET_VM" "((Get-MpPreference).ExclusionPath -join ';')" 2>/dev/null | tr -d '\r')
    if ! grep -q 'Framework64.*Temporary ASP.NET Files' <<<"$exclusions" \
        || ! grep -q 'Framework\\v4.0.30319.*Temporary ASP.NET Files' <<<"$exclusions"; then
        die "exclusions not visible after Add-MpPreference: $exclusions"
    fi
    ok "exclusions active: $exclusions"
fi

if ((SAVE_SNAPSHOT)); then
    step "Saving snapshot 'nemesiis-lab' (survives ./lab reset)"
    ./lab snapshot save "$TARGET_VM" nemesiis-lab "NemesIIS lab: legacy ASP.NET config$([[ $DEFENDER_EXCLUSION == 1 ]] && echo ' + Defender temp-dir exclusions')"
fi

if ((DO_VERIFY)); then
    if [[ -z "$POC_DIR" ]]; then
        warn "verification skipped: no PoC directory (set NEMESIIS_POC_DIR or --poc-dir)"
        warn "public PoC: https://github.com/dinosn/CVE-2026-142748"
    elif [[ ! -f "$POC_DIR/poc.py" ]]; then
        warn "verification skipped: $POC_DIR/poc.py not found"
    else
        step "Verifying with the public PoC against http://$(vm_field "$TARGET_VM" lab_ip):$(vm_field "$TARGET_VM" http_port)/"
        ./host/nemesiis-check.sh "http://$(vm_field "$TARGET_VM" lab_ip):$(vm_field "$TARGET_VM" http_port)/" "$POC_DIR" || true
    fi
fi

banner "NemesIIS lab ready"
cat <<EOF
  VM          : $TARGET_VM ($(vm_field "$TARGET_VM" hostname))
  App         : http://$(vm_field "$TARGET_VM" lab_ip):$(vm_field "$TARGET_VM" http_port)/
  Credentials : ${WIN_USERNAME:-vagrant} / ${WIN_PASSWORD:-vagrant} (lab only)
  Snapshot    : $([[ $SAVE_SNAPSHOT == 1 ]] && echo nemesiis-lab || echo '(not saved)')
  Reset       : ./lab reset $TARGET_VM nemesiis-lab
  Check       : ./host/nemesiis-check.sh http://$(vm_field "$TARGET_VM" lab_ip):$(vm_field "$TARGET_VM" http_port)/ <poc-dir>
  Telemetry   : ./host/nemesiis-defender-report.ps1 (run inside the guest)

  Defender exclusions (lab only)
    C:\Windows\Microsoft.NET\Framework64\v4.0.30319\Temporary ASP.NET Files
    C:\Windows\Microsoft.NET\Framework\v4.0.30319\Temporary ASP.NET Files
    Why: Defender's Exploit:Script/IISNemes.A!gen signature quarantines the
    generated App_Web_*.vb. Without the exclusions the page compiles but
    returns 500 and the PoC cannot run.
    Scope: those directories only; real-time protection stays on elsewhere.
    Remove: ./lab ps $TARGET_VM "Remove-MpPreference -ExclusionPath '...','...'"
    Check : ./lab ps $TARGET_VM "(Get-MpPreference).ExclusionPath"

  Safety
    - Keep the VM on winlab-nat (10.77.0.0/24) and winlab-lab (10.78.0.0/24).
    - Intentionally vulnerable; never bridge or expose it.
    - Windows Server 2022 evaluation media; lab use only, expires.
    - Full notes: NEMESIIS-LAB.md
EOF
