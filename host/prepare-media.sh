#!/usr/bin/env bash
# WinLab: download and check the installation media (run once).
#   - Windows Server 2022 evaluation ISO from the Microsoft Evaluation Center
#   - virtio-win driver ISO from the Fedora virtio-win project
# Then extracts the VirtIO driver subset the unattended install needs.
source "$(dirname "$0")/lib.sh"
load_config
need_cmd curl xorriso sha256sum

banner 'WinLab installation media'
mkdir -p "$ISO_DIR" "$BUILD_DIR"

download() { # url dest description
  local url="$1" dest="$2" what="$3"
  if [[ -s "$dest" ]]; then
    ok "$what present: $dest ($(human_size "$(stat -c %s "$dest")"))"
    return
  fi
  info "downloading $what"
  info "from $url"
  curl -fL --retry 5 --retry-delay 5 -C - --progress-bar -o "$dest.part" "$url"
  mv -f -- "$dest.part" "$dest"
  ok "$what saved: $dest ($(human_size "$(stat -c %s "$dest")"))"
}

step 'Windows Server 2022 evaluation ISO'
cat <<'EOF'
    The evaluation ISO is provided by Microsoft for 180 days of evaluation under
    the Microsoft Evaluation Agreement. By downloading it you accept those terms:
    https://www.microsoft.com/en-us/evalcenter/download-windows-server-2022
EOF
download "$WIN_ISO_URL" "$WIN_ISO_PATH" 'Windows Server 2022 evaluation ISO'

size=$(stat -c %s "$WIN_ISO_PATH")
(( size > 4000000000 )) || die "ISO is only $(human_size "$size"); download incomplete? delete it and re-run"
label="$(xorriso -indev "$WIN_ISO_PATH" -pvd_info 2>/dev/null | sed -n 's/^Volume Id *: *//p')"
iso_find() { xorriso -indev "$1" -find "$2" 2>/dev/null || true; }
ok "volume '$label'"

# Windows ISOs keep their files in UDF; xorriso only sees the ISO9660 stub,
# so the image list is read with 7-Zip straight from sources/install.wim.
step "Windows images in install.wim (installing index $WIN_IMAGE_INDEX)"
if command -v 7z >/dev/null; then
  listing="$(7z l -ba "$WIN_ISO_PATH" sources/install.wim 2>/dev/null || true)"
  [[ "$listing" == *install.wim* ]] || die 'sources/install.wim not found: not a Windows Server installation ISO'
  info 'reading image metadata (streams install.wim once, ~30 s)'
  images="$(set +o pipefail; 7z x -so "$WIN_ISO_PATH" sources/install.wim 2>/dev/null \
            | python3 -I "$PROJECT_ROOT/host/wim-images.py" || true)"
  [[ -n "$images" ]] || die 'could not read the image list from install.wim'
  while IFS=$'\t' read -r idx edition itype name; do
    marker='   '; [[ "$idx" == "$WIN_IMAGE_INDEX" ]] && marker='-> '
    info "$marker$idx  $name  ($edition, $itype)"
  done <<<"$images"
  sel="$(awk -F'\t' -v i="$WIN_IMAGE_INDEX" '$1==i' <<<"$images")"
  [[ -n "$sel" ]] || die "image index $WIN_IMAGE_INDEX does not exist in install.wim"
  if [[ "$(cut -f2 <<<"$sel")" == ServerStandard* && "$(cut -f3 <<<"$sel")" == Server ]]; then
    ok "index $WIN_IMAGE_INDEX is Windows Server Standard with Desktop Experience"
  else
    warn "index $WIN_IMAGE_INDEX is $(cut -f2,3 <<<"$sel" | tr '\t' ' '); the lab is designed for Standard (Desktop Experience)"
  fi
else
  warn '7z not installed: cannot list the editions in install.wim (install p7zip/7zip to enable this check)'
  info "assuming index $WIN_IMAGE_INDEX = Standard (Desktop Experience), as on the Microsoft eval ISO"
fi

step 'virtio-win driver ISO'
download "$VIRTIO_ISO_URL" "$VIRTIO_ISO_PATH" 'virtio-win ISO'
vlabel="$(xorriso -indev "$VIRTIO_ISO_PATH" -pvd_info 2>/dev/null | sed -n 's/^Volume Id *: *//p')"
ok "volume '$vlabel'"

step 'Checksums'
(
  cd "$ISO_DIR"
  if [[ -f SHA256SUMS ]] && sha256sum --quiet -c SHA256SUMS 2>/dev/null; then
    ok 'SHA256SUMS verified'
  else
    info 'computing SHA-256 (about a minute for the Windows ISO)'
    sha256sum "$WIN_ISO_FILE" "$VIRTIO_ISO_FILE" > SHA256SUMS
    sed 's/^/    /' SHA256SUMS
    ok "written to $ISO_DIR/SHA256SUMS"
  fi
)

step 'Extract VirtIO drivers for Windows Server 2022'
dest="$BUILD_DIR/virtio-win"
safe_rm_dir "$dest"
mkdir -p "$dest"
for d in viostor vioscsi NetKVM Balloon vioserial viorng pvpanic fwcfg qemupciserial vioinput viogpudo; do
  if [[ "$(iso_find "$VIRTIO_ISO_PATH" "/$d/2k22/amd64")" == *2k22/amd64* ]]; then
    mkdir -p "$dest/$d/2k22"
    xorriso -osirrox on -indev "$VIRTIO_ISO_PATH" -extract "/$d/2k22/amd64" "$dest/$d/2k22/amd64" >/dev/null 2>&1
    ok "$d/2k22/amd64"
  else
    skip "$d has no 2k22 build"
  fi
done
for f in virtio-win-guest-tools.exe virtio-win-gt-x64.msi; do
  xorriso -osirrox on -indev "$VIRTIO_ISO_PATH" -extract "/$f" "$dest/$f" >/dev/null 2>&1 && ok "$f" || warn "$f missing on ISO"
done
mkdir -p "$dest/guest-agent"
xorriso -osirrox on -indev "$VIRTIO_ISO_PATH" -extract /guest-agent/qemu-ga-x86_64.msi "$dest/guest-agent/qemu-ga-x86_64.msi" >/dev/null 2>&1 \
  && ok 'guest-agent/qemu-ga-x86_64.msi' || warn 'qemu guest agent MSI missing on ISO'
chmod -R u+w "$dest"
[[ -d "$dest/viostor/2k22/amd64" && -d "$dest/NetKVM/2k22/amd64" ]] || die 'viostor/NetKVM drivers for 2k22 missing'
ok "driver set ready in $dest ($(du -sh "$dest" | cut -f1))"

printf '\n%sNext:%s ./lab box\n' "$C_BOLD" "$C_RESET"
