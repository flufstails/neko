# Arch Linux ARM (aarch64/armhf) and Arch Linux bootstrap (x86_64)
RECIPE_DESC="Arch Linux rolling rootfs (pacman)"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/bash"

# Arch x86_64 bootstrap tarballs nest everything under root.x86_64/,
# whereas ArchLinuxARM tarballs extract straight into /.
recipe_tar_strip() {
  local arch="$1"
  if [[ "$arch" == "x86_64" ]]; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

recipe_resolve_url() {
  local arch="$1"
  case "$arch" in
    aarch64)
      printf 'http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz\n'
      ;;
    armhf)
      printf 'http://os.archlinuxarm.org/os/ArchLinuxARM-armv7-latest.tar.gz\n'
      ;;
    x86_64)
      local mirror="https://geo.mirror.pkgbuild.com/iso/latest"
      local sums="" sha="" ext="tar.zst"
      if ! command -v zstd >/dev/null 2>&1; then
        ext="tar.gz"
      fi
      sums="$(curl -fsSL --connect-timeout 15 "${mirror}/sha256sums.txt" 2>/dev/null || true)"
      if [[ -n "$sums" ]]; then
        sha="$(printf '%s\n' "$sums" | awk -v f="archlinux-bootstrap-x86_64.${ext}" '$2 == f { print $1; exit }')"
      fi
      printf '%s/archlinux-bootstrap-x86_64.%s %s\n' "$mirror" "$ext" "$sha"
      ;;
  esac
}

# pacman 6.1+ enables Landlock/seccomp sandboxing that fails under unprivileged proot.
recipe_post_extract() {
  local rootfs_dir="$1"
  local pacman_conf="$rootfs_dir/etc/pacman.conf"
  if [[ -f "$pacman_conf" ]] && ! grep -q '^DisableSandbox' "$pacman_conf"; then
    local tmp="${pacman_conf}.tmp.$$"
    awk '
      /^\[options\]/ { print; print "DisableSandbox"; next }
      { print }
    ' "$pacman_conf" > "$tmp"
    mv "$tmp" "$pacman_conf"
  fi

  # Enable standard x86_64 mirror in bootstrap image where all mirrors start commented out.
  local mirrorlist="$rootfs_dir/etc/pacman.d/mirrorlist"
  if [[ -f "$mirrorlist" ]] && ! grep -q '^Server = ' "$mirrorlist"; then
    printf '\nServer = https://geo.mirror.pkgbuild.com/$repo/os/$arch\n' >> "$mirrorlist"
  fi
}
