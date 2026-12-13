# shellcheck shell=bash
# Shared helpers for the WinLab host scripts. Source, do not execute.

set -Eeuo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PROJECT_ROOT

# ---------------------------------------------------------------- output
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'
  C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_BLUE=$'\e[34m'; C_CYAN=$'\e[36m'
else
  C_RESET=''; C_BOLD=''; C_DIM=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_CYAN=''
fi

banner() { printf '\n%s%s== %s ==%s\n' "$C_BOLD" "$C_BLUE" "$*" "$C_RESET"; }
step()   { printf '\n%s==>%s %s%s%s\n' "$C_BLUE$C_BOLD" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
info()   { printf '    %s[INFO]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok()     { printf '    %s[ OK ]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()   { printf '    %s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
fail()   { printf '    %s[FAIL]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
skip()   { printf '    %s[SKIP]%s %s\n' "$C_DIM" "$C_RESET" "$*"; }
die()    { fail "$*"; exit 1; }

on_error() {
  local rc=$? line=${1:-?}
  fail "$(basename "$0") stopped at line $line (exit code $rc): ${BASH_COMMAND}"
  exit "$rc"
}
trap 'on_error $LINENO' ERR

need_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "required command '$c' not found (run ./lab deps)"
  done
}

human_size() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1 bytes"; }

# ---------------------------------------------------------------- config
load_config() {
  local f
  for f in "$PROJECT_ROOT/config/lab.env" "$PROJECT_ROOT/config/local.env"; do
    if [[ -f "$f" ]]; then
      set -a
      # shellcheck disable=SC1090
      source "$f"
      set +a
    fi
  done
  LAB_DATA_DIR="${LAB_DATA_DIR:-$PROJECT_ROOT/.data}"
  LAB_DATA_DIR="${LAB_DATA_DIR%/}"
  ISO_DIR="$LAB_DATA_DIR/iso"
  BUILD_DIR="$LAB_DATA_DIR/build"
  POOL_DIR="$LAB_DATA_DIR/pool"
  WIN_ISO_PATH="$ISO_DIR/$WIN_ISO_FILE"
  VIRTIO_ISO_PATH="$ISO_DIR/$VIRTIO_ISO_FILE"
  LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
  LIBVIRT_POOL="${LIBVIRT_POOL:-winlab}"
  export LAB_DATA_DIR ISO_DIR BUILD_DIR POOL_DIR WIN_ISO_PATH VIRTIO_ISO_PATH LIBVIRT_URI LIBVIRT_POOL

  # Vagrant (Ruby Dir.mktmpdir) aborts if TMPDIR is not writable, e.g. on a read-only mount.
  if [[ -n "${TMPDIR:-}" ]] && ! { [[ -d "$TMPDIR" && -w "$TMPDIR" ]] && : 2>/dev/null >"$TMPDIR/.winlab-probe.$$" && rm -f "$TMPDIR/.winlab-probe.$$"; }; then
    warn "TMPDIR=$TMPDIR is not writable; using $BUILD_DIR/tmp"
    mkdir -p "$BUILD_DIR/tmp"
    export TMPDIR="$BUILD_DIR/tmp"
  fi
}

virsh_lab() { virsh -c "$LIBVIRT_URI" "$@"; }

# OVMF firmware pair (code + vars template), distro-independent.
detect_ovmf() {
  if [[ -n "${OVMF_CODE:-}" && -n "${OVMF_VARS:-}" ]]; then
    [[ -f "$OVMF_CODE" && -f "$OVMF_VARS" ]] || die "OVMF_CODE/OVMF_VARS set but not found"
    return
  fi
  local pair code vars
  for pair in \
    "/usr/share/edk2/ovmf/OVMF_CODE.fd:/usr/share/edk2/ovmf/OVMF_VARS.fd" \
    "/usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd" \
    "/usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd" \
    "/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd" \
    "/usr/share/edk2-ovmf/x64/OVMF_CODE.fd:/usr/share/edk2-ovmf/x64/OVMF_VARS.fd"; do
    code="${pair%%:*}"; vars="${pair##*:}"
    if [[ -f "$code" && -f "$vars" ]]; then
      OVMF_CODE="$code"; OVMF_VARS="$vars"; export OVMF_CODE OVMF_VARS
      return
    fi
  done
  die "no OVMF firmware found (install edk2-ovmf) or set OVMF_CODE/OVMF_VARS in config/local.env"
}

# Refuse to work on a data dir that is read-only or whose disk logged I/O
# errors this boot (a failing disk otherwise shows up as a silent VM hang).
check_data_dir_healthy() {
  mkdir -p "$LAB_DATA_DIR" 2>/dev/null || die "cannot create $LAB_DATA_DIR"
  local opts src dev probe="$LAB_DATA_DIR/.winlab-write-test"
  opts="$(findmnt -no OPTIONS -T "$LAB_DATA_DIR" 2>/dev/null || true)"
  [[ ",$opts," == *",ro,"* || "$opts" == *emergency_ro* ]] && die "$LAB_DATA_DIR is mounted read-only ($opts): check the disk (dmesg)"
  { echo ok > "$probe" && sync "$probe" && rm -f -- "$probe"; } 2>/dev/null || die "cannot write to $LAB_DATA_DIR"
  src="$(findmnt -no SOURCE -T "$LAB_DATA_DIR" 2>/dev/null || true)"
  dev="$(basename "$src")"; dev="${dev%%[0-9]*}"
  if [[ "$src" == /dev/sd* || "$src" == /dev/nvme* ]] && sudo -n true 2>/dev/null; then
    local errs
    errs="$(sudo -n journalctl -k -b --no-pager 2>/dev/null | grep -cE "I/O error, dev ${dev}|EXT4-fs \\(${dev}[0-9]*\\).*(error|read-only)" || true)"
    [[ "${errs:-0}" -eq 0 ]] || die "$src logged $errs I/O error(s) this boot; fix the disk before building VMs on it"
  fi
  ok "$LAB_DATA_DIR writable ($src)"
}

# Delete a directory only if it lies inside LAB_DATA_DIR (guards against empty
# or mistyped variables).
safe_rm_dir() {
  local target="$1" real data
  [[ -n "$target" ]] || die "safe_rm_dir: empty path"
  [[ -e "$target" ]] || return 0
  real="$(realpath -- "$target")"
  data="$(realpath -- "$LAB_DATA_DIR")"
  [[ "$real" == "$data"/* && "$real" != "$data" ]] || die "refusing to delete '$target' (outside $LAB_DATA_DIR)"
  chmod -R u+w -- "$real" 2>/dev/null || true
  rm -rf -- "$real"
}

# Names of the VMs from config/lab.yml (python3 + PyYAML, or a grep fallback).
lab_vm_names() {
  python3 - "$PROJECT_ROOT/config/lab.yml" <<'PY' 2>/dev/null || grep -E '^\s*-\s*name:' "$PROJECT_ROOT/config/lab.yml" | awk '{print $3}'
import sys, yaml
for vm in yaml.safe_load(open(sys.argv[1]))["vms"]:
    print(vm["name"])
PY
}

# libvirt domain name used by vagrant-libvirt (default_prefix 'winlab-').
domain_of() { printf 'winlab-%s' "$1"; }
