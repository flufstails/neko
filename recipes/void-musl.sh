# Void Linux official musl rootfs
RECIPE_DESC="Void Linux minimal musl rootfs (musl + xbps)"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/bash"

recipe_tar_strip() {
  printf '0\n'
}

recipe_resolve_url() {
  local arch="$1"
  local void_arch="$arch"
  [[ "$arch" == "armhf" ]] && void_arch="armv7l"

  local base_url="https://repo-default.voidlinux.org/live/current"
  local sums=""
  sums="$(curl -fsSL --connect-timeout 15 "${base_url}/sha256sum.txt" 2>/dev/null || true)"

  if [[ -n "$sums" ]]; then
    local hit
    hit="$(printf '%s\n' "$sums" | awk -v va="void-${void_arch}-musl-ROOTFS-" '
      index($0, va) > 0 {
        gsub(/[()]/, "", $2)
        if ($1 == "SHA256") { print $2, $4; exit }
        else { print $2, $1; exit }
      }
    ')"
    if [[ -n "$hit" ]]; then
      local file="${hit%% *}"
      local sha="${hit#* }"
      printf '%s/%s %s\n' "$base_url" "$file" "$sha"
      return 0
    fi
  fi

  neko_die "could not fetch Void musl rootfs index from ${base_url}/sha256sum.txt"
}
