#!/usr/bin/env bash
# WinLab: build the Windows Server 2022 Vagrant box for libvirt (run once, ~30-45 min).
#
#   1. render unattended/autounattend.xml with the values from config/lab.env
#   2. packer: unattended UEFI install from the eval ISO + VirtIO drivers
#   3. package box.img + metadata.json + Vagrantfile into a .box
#   4. vagrant box add (replaces an older box of the same name)
#
# Usage: build-box.sh [--force]   (--force rebuilds even if the box exists)
source "$(dirname "$0")/lib.sh"
load_config
need_cmd packer vagrant tar qemu-img xorriso
detect_ovmf

force=false
[[ "${1:-}" == --force ]] && force=true

banner 'WinLab box build'
info "box name:  $BOX_NAME"
info "firmware:  $OVMF_CODE"
info "build dir: $BUILD_DIR"

if vagrant box list 2>/dev/null | grep -q "^${BOX_NAME} .*libvirt"; then
  if ! $force; then
    ok "box $BOX_NAME already installed (use './lab box --force' to rebuild)"
    exit 0
  fi
  warn "rebuilding $BOX_NAME"
fi

step 'Preconditions'
check_data_dir_healthy
[[ -s "$WIN_ISO_PATH" ]] || die "missing $WIN_ISO_PATH (run ./lab media)"
[[ -d "$BUILD_DIR/virtio-win/viostor" ]] || die "missing VirtIO driver set (run ./lab media)"
[[ -r /dev/kvm && -w /dev/kvm ]] || die '/dev/kvm not accessible (group kvm?)'
avail=$(df --output=avail -B1 "$LAB_DATA_DIR" | tail -1)
(( avail > 25000000000 )) || die "need ~25 GB free in $LAB_DATA_DIR, have $(human_size "$avail")"
ok "$(human_size "$avail") free in $LAB_DATA_DIR"
iso_sum=none
if [[ -f "$ISO_DIR/SHA256SUMS" ]]; then
  h="$(awk -v f="$WIN_ISO_FILE" '$2==f{print $1}' "$ISO_DIR/SHA256SUMS")"
  [[ -n "$h" ]] && iso_sum="sha256:$h"
fi
ok "ISO checksum: $iso_sum"

qemu_bin="$(command -v qemu-system-x86_64 || true)"
[[ -n "$qemu_bin" ]] || { [[ -x /usr/libexec/qemu-kvm ]] && qemu_bin=/usr/libexec/qemu-kvm; }
[[ -n "$qemu_bin" ]] || die 'no QEMU binary found (qemu-system-x86_64 or /usr/libexec/qemu-kvm)'
ok "QEMU: $qemu_bin"

step 'Render answer file'
cd_dir="$BUILD_DIR/cd"
safe_rm_dir "$cd_dir"
mkdir -p "$cd_dir"
xml_escape() { local s="$1"; s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"; printf '%s' "$s"; }
sed_escape() { printf '%s' "$1" | sed -e 's/[\/&|]/\\&/g'; }
pw="$(sed_escape "$(xml_escape "$WIN_PASSWORD")")"
user="$(sed_escape "$(xml_escape "$WIN_USERNAME")")"
sed -e "s|@@IMAGE_INDEX@@|${WIN_IMAGE_INDEX}|g" \
    -e "s|@@PASSWORD@@|${pw}|g" \
    -e "s|@@USERNAME@@|${user}|g" \
    -e "s|@@TIMEZONE@@|${WIN_TIMEZONE}|g" \
    -e "s|@@COMPUTERNAME@@|WINLAB-BOX|g" \
    "$PROJECT_ROOT/unattended/autounattend.xml" > "$cd_dir/autounattend.xml"
cp "$PROJECT_ROOT/unattended/setup-winrm.ps1" "$cd_dir/"
grep -qE '@@(IMAGE_INDEX|PASSWORD|USERNAME|TIMEZONE|COMPUTERNAME)@@' "$cd_dir/autounattend.xml" && die 'unrendered placeholder left in autounattend.xml'
if command -v xmllint >/dev/null; then xmllint --noout "$cd_dir/autounattend.xml" && ok 'autounattend.xml is well-formed'; fi
ok "rendered to $cd_dir"

step 'Packer build (unattended Windows installation)'
out_dir="$BUILD_DIR/packer-output"
safe_rm_dir "$out_dir"
vars_copy="$BUILD_DIR/OVMF_VARS.fd"
cp -f "$OVMF_VARS" "$vars_copy"      # writable copy for the build VM
export TMPDIR="$BUILD_DIR/tmp" PACKER_LOG_PATH="$BUILD_DIR/packer.log" PACKER_LOG=1
mkdir -p "$TMPDIR"
info "log: $PACKER_LOG_PATH"
info 'the installation runs headless; to watch it, connect a VNC viewer to the 127.0.0.1 port packer prints'
packer init "$PROJECT_ROOT/packer" >/dev/null
ok 'packer plugins ready'
start=$(date +%s)
packer build -force -color=false \
  -var "iso_path=$WIN_ISO_PATH" \
  -var "iso_checksum=$iso_sum" \
  -var "cd_dir=$cd_dir" \
  -var "virtio_dir=$BUILD_DIR/virtio-win" \
  -var "output_dir=$out_dir" \
  -var "disk_size_gb=$BOX_DISK_GB" \
  -var "cpus=$BUILD_CPUS" \
  -var "memory_mb=$BUILD_MEMORY_MB" \
  -var "winrm_username=$WIN_USERNAME" \
  -var "winrm_password=$WIN_PASSWORD" \
  -var "image_index=$WIN_IMAGE_INDEX" \
  -var "ovmf_code=$OVMF_CODE" \
  -var "ovmf_vars=$vars_copy" \
  -var "headless=$BUILD_HEADLESS" \
  -var "qemu_binary=$qemu_bin" \
  "$PROJECT_ROOT/packer"
[[ -s "$out_dir/box.img" ]] || die "packer finished but $out_dir/box.img is missing"
ok "image built in $(( ($(date +%s) - start) / 60 )) min: $(human_size "$(stat -c %s "$out_dir/box.img")")"

step 'Package Vagrant box'
pkg="$BUILD_DIR/box"
safe_rm_dir "$pkg"
mkdir -p "$pkg"
mv "$out_dir/box.img" "$pkg/box.img"
virtual_gb=$(( $(qemu-img info --output=json "$pkg/box.img" | python3 -c 'import json,sys;print(json.load(sys.stdin)["virtual-size"])') / 1024**3 ))
cat > "$pkg/metadata.json" <<EOF
{ "provider": "libvirt", "format": "qcow2", "virtual_size": $virtual_gb }
EOF
cat > "$pkg/Vagrantfile" <<'EOF'
# Embedded in the WinLab box: defaults for any project that uses it.
Vagrant.configure('2') do |config|
  config.vm.guest = :windows
  config.vm.communicator = 'winrm'
  config.vm.synced_folder '.', '/vagrant', disabled: true
  config.vm.provider :libvirt do |lv|
    lv.machine_type = 'q35'
    lv.disk_bus = 'virtio'
    lv.nic_model_type = 'virtio'
  end
end
EOF
cp "$PROJECT_ROOT/config/lab.env" "$pkg/winlab-build.env.txt"
sed -i 's/^WIN_PASSWORD=.*/WIN_PASSWORD=<redacted>/' "$pkg/winlab-build.env.txt"
box_file="$BUILD_DIR/winlab-win2022.box"
rm -f -- "$box_file"
tar -C "$pkg" -cf "$box_file" metadata.json Vagrantfile box.img winlab-build.env.txt
ok "$(human_size "$(stat -c %s "$box_file")") -> $box_file"
safe_rm_dir "$pkg"
safe_rm_dir "$out_dir"

step 'Register box with Vagrant'
# vagrant-libvirt caches the box image in the storage pool; remove a stale copy.
stale="$(virsh_lab vol-list "$LIBVIRT_POOL" 2>/dev/null | awk -v b="${BOX_NAME//\//-VAGRANTSLASH-}" 'index($1,b)==1{print $1}')"
for v in $stale; do
  if virsh_lab vol-delete --pool "$LIBVIRT_POOL" "$v" >/dev/null 2>&1; then ok "removed cached pool volume $v"
  else warn "could not remove pool volume $v (still used by a VM? run ./lab destroy first)"; fi
done
vagrant box add --force --name "$BOX_NAME" --provider libvirt "$box_file"
ok "box $BOX_NAME registered"
if [[ "${KEEP_BOX_FILE:-false}" != true ]]; then
  rm -f -- "$box_file"
  ok 'intermediate .box file removed (KEEP_BOX_FILE=false)'
fi
safe_rm_dir "$TMPDIR"

printf '\n%sNext:%s ./lab up\n' "$C_BOLD" "$C_RESET"
