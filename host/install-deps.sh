#!/usr/bin/env bash
# WinLab: install host dependencies (KVM/QEMU, libvirt, OVMF, Packer, Vagrant,
# vagrant-libvirt). Supports Rocky/Alma/RHEL 9-10 and Fedora (dnf) and Arch
# Linux (pacman + AUR). Safe to re-run.
source "$(dirname "$0")/lib.sh"

banner 'WinLab host dependencies'

[[ $EUID -ne 0 ]] || die 'run as your normal user; sudo is used where needed'
sudo -n true 2>/dev/null || sudo -v || die 'sudo is required'

step 'CPU virtualisation'
if grep -qE 'vmx|svm' /proc/cpuinfo; then ok 'VT-x/AMD-V available'; else die 'CPU virtualisation is disabled (enable VT-x/AMD-V in firmware)'; fi

# shellcheck disable=SC1091
. /etc/os-release
step "Packages for ${PRETTY_NAME:-unknown OS}"

case " ${ID:-} ${ID_LIKE:-} " in
  *" arch "*)
    sudo pacman -S --needed --noconfirm \
      qemu-base qemu-img libvirt edk2-ovmf dnsmasq nftables openbsd-netcat \
      libisoburn 7zip packer freerdp python python-yaml base-devel pkgconf ruby
    if ! command -v vagrant >/dev/null; then
      if command -v yay >/dev/null; then yay -S --needed --noconfirm vagrant
      elif command -v paru >/dev/null; then paru -S --needed --noconfirm vagrant
      else die 'vagrant comes from the AUR on Arch: install yay or paru, or build https://aur.archlinux.org/packages/vagrant'
      fi
    fi
    ;;
  *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*)
    if [[ "${ID}" != fedora ]]; then
      rpm -q epel-release >/dev/null 2>&1 || sudo dnf -y install epel-release
      sudo dnf config-manager --set-enabled crb >/dev/null 2>&1 || true
    fi
    if ! dnf repolist --enabled 2>/dev/null | grep -q '^hashicorp'; then
      info 'adding the HashiCorp repository (vagrant, packer)'
      sudo dnf -y install dnf-plugins-core
      repo='https://rpm.releases.hashicorp.com/RHEL/hashicorp.repo'
      [[ "${ID}" == fedora ]] && repo='https://rpm.releases.hashicorp.com/fedora/hashicorp.repo'
      sudo dnf config-manager addrepo --from-repofile="$repo" 2>/dev/null \
        || sudo dnf config-manager --add-repo "$repo"
    fi
    sudo dnf -y install \
      qemu-kvm qemu-img libvirt libvirt-daemon-kvm libvirt-devel edk2-ovmf dnsmasq \
      xorriso packer vagrant gcc gcc-c++ make pkgconf-pkg-config python3 python3-pyyaml \
      freerdp
    rpm -q 7zip >/dev/null 2>&1 || rpm -q p7zip >/dev/null 2>&1 || sudo dnf -y install 7zip 2>/dev/null || sudo dnf -y install p7zip p7zip-plugins || warn '7-Zip not installed (optional: edition check in ./lab media)'
    ;;
  *)
    die "unsupported distribution '${ID:-?}': install qemu/kvm, libvirt, OVMF, xorriso, packer, vagrant by hand"
    ;;
esac
ok 'packages installed'

step 'libvirt daemon'
if systemctl list-unit-files virtqemud.socket >/dev/null 2>&1 && systemctl list-unit-files virtqemud.socket | grep -q virtqemud; then
  # modular daemons (RHEL 9+/Fedora/recent Arch)
  for u in virtqemud virtnetworkd virtstoraged virtnodedevd virtsecretd virtinterfaced; do
    sudo systemctl enable --now "${u}.socket" >/dev/null 2>&1 || true
  done
  ok 'modular libvirt daemons enabled (virtqemud, virtnetworkd, virtstoraged, ...)'
else
  sudo systemctl enable --now libvirtd.service
  ok 'libvirtd enabled'
fi

step 'User permissions'
for g in libvirt kvm; do
  if getent group "$g" >/dev/null; then
    if id -nG "$USER" | tr ' ' '\n' | grep -qx "$g"; then ok "$USER is in group $g"
    else sudo usermod -aG "$g" "$USER"; warn "added $USER to group $g: log out and back in before continuing"; fi
  fi
done
[[ -r /dev/kvm && -w /dev/kvm ]] && ok '/dev/kvm accessible' || warn '/dev/kvm not accessible yet (re-login after group change)'

step 'vagrant-libvirt plugin'
need_cmd vagrant
if vagrant plugin list 2>/dev/null | grep -q '^vagrant-libvirt '; then
  ok "already installed: $(vagrant plugin list | grep '^vagrant-libvirt ')"
else
  info 'building vagrant-libvirt (compiles ruby-libvirt; takes a minute)'
  if ! vagrant plugin install vagrant-libvirt; then
    warn 'plain install failed; retrying with explicit libvirt paths for the embedded Ruby'
    libdir=/usr/lib64; [[ -d $libdir ]] || libdir=/usr/lib
    CONFIGURE_ARGS="with-libvirt-include=/usr/include/libvirt with-libvirt-lib=$libdir" \
      vagrant plugin install vagrant-libvirt
  fi
  ok "installed: $(vagrant plugin list | grep '^vagrant-libvirt ')"
fi

step 'Versions'
info "$(qemu-img --version | head -1)"
info "$(virsh --version 2>/dev/null | sed 's/^/libvirt /')"
info "$(packer version | head -1)"
info "$(vagrant --version)"

step 'KVM and VMware'
if lsmod | grep -q '^vmmon'; then
  warn 'VMware (vmmon) is loaded next to KVM. Only one hypervisor can run VMs at a time;'
  warn 'stop VMware VMs before starting the lab (and vice versa).'
else
  ok 'no other hypervisor module loaded'
fi

printf '\n%sNext:%s ./lab host-setup\n' "$C_BOLD" "$C_RESET"
