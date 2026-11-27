# Ubuntu Base 24.04 LTS minimal official rootfs
RECIPE_DESC="Ubuntu Base 24.04 LTS minimal rootfs (apt)"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/bash"

recipe_tar_strip() {
  printf '0\n'
}

recipe_resolve_url() {
  local arch="$1"
  local ubu_arch="$arch"
  case "$arch" in
    aarch64) ubu_arch="arm64" ;;
    x86_64)  ubu_arch="amd64" ;;
    armhf)   ubu_arch="armhf" ;;
  esac

  local base_url="https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release"
  local sums=""
  sums="$(curl -fsSL --connect-timeout 15 "${base_url}/SHA256SUMS" 2>/dev/null || true)"

  if [[ -n "$sums" ]]; then
    local hit
    hit="$(printf '%s\n' "$sums" | awk -v ua="-base-${ubu_arch}.tar.gz" '
      index($2, ua) > 0 { sub(/^\*/, "", $2); line=$2 " " $1 }
      END { if (line != "") print line }
    ')"
    if [[ -n "$hit" ]]; then
      local file="${hit%% *}"
      local sha="${hit#* }"
      printf '%s/%s %s\n' "$base_url" "$file" "$sha"
      return 0
    fi
  fi

  printf '%s/ubuntu-base-24.04.2-base-%s.tar.gz\n' "$base_url" "$ubu_arch"
}
