#!/usr/bin/env bash
# WinLab: create the libvirt storage pool and the two lab networks.
# Idempotent: existing objects are kept (and checked), missing ones created.
source "$(dirname "$0")/lib.sh"
load_config
need_cmd virsh

banner 'WinLab libvirt setup'
info "libvirt URI:  $LIBVIRT_URI"
info "data dir:     $LAB_DATA_DIR"

step 'Connection'
virsh_lab uri >/dev/null || die "cannot connect to $LIBVIRT_URI (libvirt running? user in group libvirt?)"
ok "connected ($(virsh_lab version --daemon 2>/dev/null | awk '/daemon/{print $NF}' | head -1))"

step "Storage pool '$LIBVIRT_POOL'"
mkdir -p "$POOL_DIR"
if virsh_lab pool-info "$LIBVIRT_POOL" >/dev/null 2>&1; then
  path="$(virsh_lab pool-dumpxml "$LIBVIRT_POOL" | sed -n 's:.*<path>\(.*\)</path>.*:\1:p' | head -1)"
  ok "exists at $path"
  [[ "$path" == "$POOL_DIR" ]] || warn "pool path differs from $POOL_DIR (keeping the existing pool)"
else
  virsh_lab pool-define-as "$LIBVIRT_POOL" dir --target "$POOL_DIR" >/dev/null
  ok "defined at $POOL_DIR"
fi
virsh_lab pool-autostart "$LIBVIRT_POOL" >/dev/null
if [[ "$(virsh_lab pool-info "$LIBVIRT_POOL" | awk '/^State:/{print $2}')" != running ]]; then
  virsh_lab pool-start "$LIBVIRT_POOL" >/dev/null
fi
ok 'active, autostart on'

if command -v getenforce >/dev/null && [[ "$(getenforce)" == Enforcing ]]; then
  step 'SELinux labels'
  if command -v semanage >/dev/null; then
    if ! sudo semanage fcontext -l | grep -qF "$POOL_DIR(/.*)?"; then
      sudo semanage fcontext -a -t virt_image_t "$POOL_DIR(/.*)?"
    fi
    sudo restorecon -R "$POOL_DIR"
    ok "$POOL_DIR labelled virt_image_t"
  else
    warn 'semanage not found (policycoreutils-python-utils); libvirt will relabel images at VM start'
  fi
fi

for net in winlab-nat winlab-lab; do
  step "Network '$net'"
  xml="$PROJECT_ROOT/config/libvirt/$net.xml"
  [[ -f "$xml" ]] || die "missing $xml"
  if virsh_lab net-info "$net" >/dev/null 2>&1; then
    want="$(sed -n "s/.*<ip address='\([0-9.]*\)'.*/\1/p" "$xml")"
    have="$(virsh_lab net-dumpxml "$net" | sed -n "s/.*<ip address='\([0-9.]*\)'.*/\1/p")"
    if [[ "$want" == "$have" ]]; then ok "exists ($have/24)"
    else warn "exists with address $have, config wants $want: run 'virsh net-destroy $net; virsh net-undefine $net' and re-run"; fi
  else
    # Refuse to clash with an existing network on the same subnet.
    subnet="$(sed -n "s/.*<ip address='\([0-9]*\.[0-9]*\.[0-9]*\)\..*/\1/p" "$xml")"
    if ip -4 -o addr show | awk '{print $4}' | grep -q "^${subnet}\."; then
      die "subnet ${subnet}.0/24 already in use on this host; change config/libvirt/$net.xml and config/lab.yml"
    fi
    virsh_lab net-define "$xml" >/dev/null
    ok 'defined'
  fi
  virsh_lab net-autostart "$net" >/dev/null
  if [[ "$(virsh_lab net-info "$net" | awk '/^Active:/{print $2}')" != yes ]]; then
    virsh_lab net-start "$net" >/dev/null
  fi
  ok "active, autostart on, bridge $(virsh_lab net-info "$net" | awk '/^Bridge:/{print $2}')"
done

step 'Isolation check'
if virsh_lab net-dumpxml winlab-lab | grep -q '<forward'; then
  warn 'winlab-lab has a <forward> element: it is not isolated'
else
  ok 'winlab-lab has no forwarding (isolated)'
fi
mode="$(virsh_lab net-dumpxml winlab-nat | sed -n "s/.*<forward mode='\([a-z]*\)'.*/\1/p")"
[[ "$mode" == nat ]] && ok 'winlab-nat is NAT (outbound only, nothing published inbound)' || warn "winlab-nat forward mode is '$mode'"

printf '\n%sNext:%s ./lab media\n' "$C_BOLD" "$C_RESET"
