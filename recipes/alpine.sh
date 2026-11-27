# Alpine Linux official minirootfs (~3 MB compressed)
RECIPE_DESC="Alpine Linux minirootfs (~3 MB, musl + apk)"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/ash"

recipe_tar_strip() {
  printf '0\n'
}

recipe_resolve_url() {
  local arch="$1"
  local base_url="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/${arch}"
  local yaml=""
  yaml="$(curl -fsSL --connect-timeout 15 "${base_url}/latest-releases.yaml" 2>/dev/null || true)"

  if [[ -n "$yaml" ]]; then
    local parsed
    parsed="$(printf '%s\n' "$yaml" | awk '
      $1 == "flavor:" && $2 == "alpine-minirootfs" { in_mini=1; next }
      in_mini && $1 == "file:" { file=$2 }
      in_mini && $1 == "sha256:" { sha=$2; print file, sha; exit }
    ')"
    if [[ -n "$parsed" ]]; then
      local file="${parsed%% *}"
      local sha="${parsed#* }"
      printf '%s/%s %s\n' "$base_url" "$file" "$sha"
      return 0
    fi
  fi

  # Fallback version pin when metadata fetch is blocked
  printf 'https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/%s/alpine-minirootfs-3.21.3-%s.tar.gz\n' "$arch" "$arch"
}
