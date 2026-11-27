# Debian slim rootfs via Linux Containers image server
RECIPE_DESC="Debian slim container rootfs (apt)"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/bash"

recipe_tar_strip() {
  printf '0\n'
}

recipe_resolve_url() {
  local arch="$1"
  local lxc_arch="$arch"
  case "$arch" in
    aarch64) lxc_arch="arm64" ;;
    x86_64)  lxc_arch="amd64" ;;
    armhf)   lxc_arch="armhf" ;;
  esac

  local host="https://images.linuxcontainers.org"
  local idx=""
  idx="$(curl -fsSL --connect-timeout 15 "${host}/meta/1.0/index-system" 2>/dev/null || true)"
  [[ -z "$idx" ]] && neko_die "failed to query ${host}/meta/1.0/index-system"

  local rel_path=""
  local suite
  for suite in trixie bookworm; do
    rel_path="$(printf '%s\n' "$idx" | awk -F';' -v s="$suite" -v a="$lxc_arch" '
      $1 == "debian" && $2 == s && $3 == a && $4 == "default" { path=$6 }
      END { if (path != "") print path }
    ')"
    [[ -n "$rel_path" ]] && break
  done

  [[ -z "$rel_path" ]] && neko_die "no Debian container rootfs found for arch '$arch'"

  local sums="" sha=""
  sums="$(curl -fsSL --connect-timeout 15 "${host}${rel_path}SHA256SUMS" 2>/dev/null || true)"
  if [[ -n "$sums" ]]; then
    sha="$(printf '%s\n' "$sums" | awk '$2 == "rootfs.tar.xz" || $2 == "*rootfs.tar.xz" { print $1; exit }')"
  fi

  printf '%s%srootfs.tar.xz %s\n' "$host" "$rel_path" "$sha"
}
