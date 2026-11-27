#!/usr/bin/env bash

neko_find_recipe() {
  local id="$1"
  if [[ -f "$NEKO_USER_RECIPES_DIR/${id}.sh" ]]; then
    printf '%s\n' "$NEKO_USER_RECIPES_DIR/${id}.sh"
    return 0
  fi
  if [[ -f "$NEKO_ROOT/recipes/${id}.sh" ]]; then
    printf '%s\n' "$NEKO_ROOT/recipes/${id}.sh"
    return 0
  fi
  return 1
}

neko_list_recipe_ids() {
  local seen=()
  local f id
  for f in "$NEKO_USER_RECIPES_DIR"/*.sh "$NEKO_ROOT/recipes"/*.sh; do
    [[ -f "$f" ]] || continue
    id="$(basename "$f" .sh)"
    if ! neko_is_in_list "$id" "${seen[@]}"; then
      seen+=("$id")
      printf '%s\n' "$id"
    fi
  done
}

neko_cmd_recipe() {
  local sub="${1:-list}"
  case "$sub" in
    list|ls)
      printf '%-14s %-24s %s\n' "RECIPE" "ARCHS" "DESCRIPTION"
      local id path desc archs origin
      while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        path="$(neko_find_recipe "$id")"
        origin=""
        [[ "$path" == "$NEKO_USER_RECIPES_DIR/"* ]] && origin=" [user]"
        desc="$(
          RECIPE_DESC=""
          # shellcheck source=/dev/null
          source "$path"
          printf '%s' "${RECIPE_DESC:-}"
        )"
        archs="$(
          RECIPE_ARCHS=""
          # shellcheck source=/dev/null
          source "$path"
          printf '%s' "${RECIPE_ARCHS:-}"
        )"
        printf '%-14s %-24s %s%s\n' "$id" "$archs" "$desc" "$origin"
      done < <(neko_list_recipe_ids)
      ;;
    *)
      neko_die "unknown recipe subcommand '$sub' (expected 'neko recipe list')"
      ;;
  esac
}

neko_canonicalize_host_path() {
  local raw="$1"
  if [[ "$raw" == /* ]]; then
    printf '%s\n' "$raw"
    return 0
  fi
  if [[ -d "$raw" ]]; then
    (cd "$raw" && pwd)
    return 0
  fi
  local parent base
  parent="$(dirname "$raw")"
  base="$(basename "$raw")"
  if [[ -d "$parent" ]]; then
    printf '%s/%s\n' "$(cd "$parent" && pwd)" "$base"
    return 0
  fi
  printf '%s/%s\n' "$(pwd)" "$raw"
}

neko_derive_name_from_target() {
  local target="$1"
  local clean="${target%%\?*}"
  clean="${clean%%#*}"
  clean="$(basename "$clean")"
  clean="${clean%.tar.gz}"
  clean="${clean%.tar.xz}"
  clean="${clean%.tar.zst}"
  clean="${clean%.tgz}"
  clean="${clean%.txz}"
  clean="${clean%-minirootfs*}"
  clean="${clean%-rootfs*}"
  clean="${clean%-ROOTFS*}"
  clean="${clean%-base*}"
  clean="$(printf '%s' "$clean" | tr -cs 'a-zA-Z0-9._-' '-')"
  clean="${clean#-}"
  clean="${clean%-}"
  printf '%s\n' "${clean:-linux}"
}

neko_detect_guest_shell() {
  local rootfs="$1"
  local candidate
  for candidate in /bin/bash /usr/bin/bash /bin/ash /bin/sh; do
    if [[ -x "$rootfs$candidate" || -L "$rootfs$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  printf '/bin/sh\n'
}

neko_verify_sha256() {
  local file="$1"
  local expected
  expected="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  local actual
  actual="$(sha256sum "$file" | awk '{print tolower($1)}')"
  if [[ "$actual" != "$expected" ]]; then
    neko_err "SHA-256 mismatch for $(basename "$file"): expected $expected, got $actual"
    return 1
  fi
  return 0
}

neko_fetch_cached() {
  local key_prefix="$1"
  local url="$2"
  local expected_sha="${3:-}"
  local no_cache="${4:-0}"

  mkdir -p "$NEKO_CACHE_DIR"
  local clean_url="${url%%\?*}"
  local base
  base="$(basename "$clean_url")"
  [[ -z "$base" ]] && base="rootfs.tar.gz"
  local dest="$NEKO_CACHE_DIR/${key_prefix}-${base}"

  if [[ "$no_cache" -eq 0 && -f "$dest" ]]; then
    if [[ -n "$expected_sha" ]]; then
      if neko_verify_sha256 "$dest" "$expected_sha"; then
        neko_info "using cached archive $(basename "$dest")" >&2
        printf '%s\n' "$dest"
        return 0
      fi
      neko_warn "cached archive failed checksum, re-downloading" >&2
      rm -f "$dest"
    else
      neko_info "using cached archive $(basename "$dest")" >&2
      printf '%s\n' "$dest"
      return 0
    fi
  fi

  local part="${dest}.part.$$"
  rm -f "$part"
  neko_info "downloading $url" >&2
  if [[ "$url" == file://* ]]; then
    local local_src="${url#file://}"
    if ! cp "$local_src" "$part" 2>/dev/null; then
      rm -f "$part"
      neko_die "failed to copy '$url'"
    fi
  elif ! curl -fL --retry 3 --connect-timeout 15 -o "$part" "$url"; then
    rm -f "$part"
    neko_die "failed to download '$url'"
  fi

  if [[ -n "$expected_sha" ]]; then
    if ! neko_verify_sha256 "$part" "$expected_sha"; then
      rm -f "$part"
      exit 1
    fi
  fi

  mv "$part" "$dest"
  printf '%s\n' "$dest"
}

neko_proot_supports_flag() {
  local flag="$1"
  local help_text
  help_text="$("$NEKO_PROOT_BIN" --help 2>&1 || true)"
  [[ "$help_text" == *"$flag"* ]]
}

neko_run_tar_extract() {
  local archive="$1"
  local dest_dir="$2"
  local strip_count="${3:-0}"
  local use_l2s="${4:-1}"

  mkdir -p "$dest_dir"
  local comp_args=()
  case "$archive" in
    *.tar.gz|*.tgz)
      comp_args=(-z)
      ;;
    *.tar.xz|*.txz)
      comp_args=(-J)
      ;;
    *.tar.zst|*.tzst)
      command -v zstd >/dev/null 2>&1 || neko_die "zstd is required to extract '$archive'"
      comp_args=(--zstd)
      ;;
    *)
      comp_args=(-a)
      ;;
  esac

  local tar_cmd=(
    tar -xp
    "${comp_args[@]}"
    --no-same-owner
    --delay-directory-restore
    --exclude='dev/*'
    --exclude='./dev/*'
    --exclude='rootfs/dev/*'
    --exclude='./rootfs/dev/*'
  )
  if [[ "$strip_count" -gt 0 ]]; then
    tar_cmd+=(--strip-components="$strip_count")
  fi
  tar_cmd+=(-f "$archive" -C "$dest_dir")

  # Wrapping tar inside proot --link2symlink -0 preserves hardlinks and setuid bits
  # (like /usr/bin/sudo) on Android filesystems without needing real root.
  if [[ "$use_l2s" -eq 1 ]] && command -v "$NEKO_PROOT_BIN" >/dev/null 2>&1 && neko_proot_supports_flag "--link2symlink"; then
    local proot_tmp
    proot_tmp="$(neko_proot_tmp_dir)"
    PROOT_TMP_DIR="$proot_tmp" PROOT_NO_SECCOMP=1 "$NEKO_PROOT_BIN" --link2symlink -0 "${tar_cmd[@]}"
  else
    "${tar_cmd[@]}"
  fi
}

neko_extract_rootfs() {
  local archive="$1"
  local rootfs_dir="$2"
  local strip_count="${3:-0}"
  local use_l2s="${4:-1}"

  neko_run_tar_extract "$archive" "$rootfs_dir" "$strip_count" "$use_l2s"
  mkdir -p "$rootfs_dir/tmp" "$rootfs_dir/etc" "$rootfs_dir/root" "$rootfs_dir/dev" "$rootfs_dir/proc" "$rootfs_dir/sys"
  chmod 1777 "$rootfs_dir/tmp" 2>/dev/null || true
}

# Ubuntu and systemd tarballs ship /etc/resolv.conf as a symlink into /run/systemd,
# so unlink symlinks first before writing DNS or host entries.
neko_write_guest_network_files() {
  local rootfs_dir="$1"
  local hostname="$2"
  local dns_list="$3"

  mkdir -p "$rootfs_dir/etc"

  [[ -L "$rootfs_dir/etc/resolv.conf" ]] && rm -f "$rootfs_dir/etc/resolv.conf"
  : > "$rootfs_dir/etc/resolv.conf"
  local ns
  for ns in $dns_list; do
    printf 'nameserver %s\n' "$ns" >> "$rootfs_dir/etc/resolv.conf"
  done

  [[ -L "$rootfs_dir/etc/hostname" ]] && rm -f "$rootfs_dir/etc/hostname"
  printf '%s\n' "$hostname" > "$rootfs_dir/etc/hostname"

  [[ -L "$rootfs_dir/etc/hosts" ]] && rm -f "$rootfs_dir/etc/hosts"
  cat > "$rootfs_dir/etc/hosts" <<EOF
127.0.0.1 localhost $hostname
::1 localhost ip6-localhost ip6-loopback $hostname
EOF
}

neko_cmd_install() {
  local target="${1:-}"
  [[ -z "$target" ]] && neko_die "usage: neko install <distro|url|tarball> [options]"
  shift

  local opt_name=""
  local opt_user=""
  local opt_sdcard=0
  local opt_termux_home=0
  local opt_x11=0
  local opt_sha256=""
  local opt_no_cache=0
  local opt_mounts=()
  local opt_layers=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name|-n)
        opt_name="${2:-}"
        shift 2
        ;;
      --user|-u)
        opt_user="${2:-}"
        shift 2
        ;;
      --mount|-m)
        opt_mounts+=("${2:-}")
        shift 2
        ;;
      --sdcard)
        opt_sdcard=1
        shift
        ;;
      --termux-home)
        opt_termux_home=1
        shift
        ;;
      --x11)
        opt_x11=1
        shift
        ;;
      --layer|-l)
        local raw_layers="${2:-}"
        local item
        IFS=',' read -ra split_layers <<< "$raw_layers"
        for item in "${split_layers[@]}"; do
          [[ -n "$item" ]] && opt_layers+=("$item")
        done
        shift 2
        ;;
      --sha256)
        opt_sha256="${2:-}"
        shift 2
        ;;
      --no-cache)
        opt_no_cache=1
        shift
        ;;
      *)
        neko_die "unknown install option '$1'"
        ;;
    esac
  done

  local arch
  arch="$(neko_detect_arch)"
  local recipe_path=""
  local distro_id="custom"
  local archive_path=""
  local strip_count=0
  local default_shell=""

  if [[ -f "$target" ]]; then
    archive_path="$target"
    [[ -n "$opt_sha256" ]] && neko_verify_sha256 "$archive_path" "$opt_sha256"
    [[ -z "$opt_name" ]] && opt_name="$(neko_derive_name_from_target "$target")"
  elif [[ "$target" =~ ^https?:// || "$target" =~ ^file:// ]]; then
    [[ -z "$opt_name" ]] && opt_name="$(neko_derive_name_from_target "$target")"
    local url_hash
    url_hash="$(printf '%s' "$target" | sha256sum | cut -c1-8)"
    archive_path="$(neko_fetch_cached "url-${url_hash}" "$target" "$opt_sha256" "$opt_no_cache")"
  elif recipe_path="$(neko_find_recipe "$target")"; then
    distro_id="$target"
    [[ -z "$opt_name" ]] && opt_name="$target"
    local resolved_line resolved_url resolved_sha
    resolved_line="$(
      # shellcheck source=/dev/null
      source "$recipe_path"
      if ! neko_is_in_list "$arch" $RECIPE_ARCHS; then
        neko_die "recipe '$target' does not support host arch '$arch' (supported: $RECIPE_ARCHS)"
      fi
      recipe_resolve_url "$arch"
    )"
    resolved_url="${resolved_line%% *}"
    resolved_sha=""
    if [[ "$resolved_line" == *" "* ]]; then
      resolved_sha="${resolved_line#* }"
      resolved_sha="${resolved_sha%% *}"
    fi
    [[ -n "$opt_sha256" ]] && resolved_sha="$opt_sha256"
    strip_count="$(
      # shellcheck source=/dev/null
      source "$recipe_path"
      if declare -F recipe_tar_strip >/dev/null 2>&1; then
        recipe_tar_strip "$arch"
      else
        printf '%s\n' "${RECIPE_TAR_STRIP:-0}"
      fi
    )"
    default_shell="$(
      # shellcheck source=/dev/null
      source "$recipe_path"
      printf '%s\n' "${RECIPE_SHELL:-}"
    )"
    archive_path="$(neko_fetch_cached "${distro_id}-${arch}" "$resolved_url" "$resolved_sha" "$opt_no_cache")"
  else
    neko_die "unknown recipe or missing archive '$target' (run 'neko recipe list')"
  fi

  local inst_dir
  inst_dir="$(neko_instance_dir "$opt_name")"
  if [[ -e "$inst_dir" ]]; then
    neko_die "instance '$opt_name' already exists (pick '--name <other>' or 'neko rm $opt_name')"
  fi

  mkdir -p "$NEKO_INSTANCES_DIR"
  neko_lock_acquire "$inst_dir"
  mkdir -p "$inst_dir/rootfs" "$inst_dir/stubs" "$inst_dir/hooks/pre-enter.d" "$inst_dir/hooks/post-exit.d"

  neko_info "extracting rootfs into '$opt_name'..."
  if ! neko_extract_rootfs "$archive_path" "$inst_dir/rootfs" "$strip_count" 1; then
    chmod -R u+rwx "$inst_dir" 2>/dev/null || true
    rm -rf "$inst_dir"
    neko_die "failed to extract rootfs for '$opt_name'"
  fi

  if [[ -n "$recipe_path" ]]; then
    (
      # shellcheck source=/dev/null
      source "$recipe_path"
      if declare -F recipe_post_extract >/dev/null 2>&1; then
        recipe_post_extract "$inst_dir/rootfs" "$arch"
      fi
    )
  fi

  if [[ -z "$default_shell" ]]; then
    default_shell="$(neko_detect_guest_shell "$inst_dir/rootfs")"
  fi

  local hostname="neko-${opt_name}"
  neko_config_write_default "$inst_dir/neko.conf" "$distro_id" "$arch" "$default_shell" "$hostname"
  [[ "$opt_sdcard" -eq 1 ]] && neko_conf_set "$inst_dir" "NEKO_BIND_SDCARD" "1"
  [[ "$opt_termux_home" -eq 1 ]] && neko_conf_set "$inst_dir" "NEKO_BIND_TERMUX_HOME" "1"

  local m host_part guest_part canon_host
  for m in "${opt_mounts[@]}"; do
    [[ "$m" != *:* ]] && neko_die "invalid --mount '$m' (expected host_path:guest_path)"
    host_part="${m%%:*}"
    guest_part="${m#*:}"
    canon_host="$(neko_canonicalize_host_path "$host_part")"
    neko_conf_add_bind "$inst_dir" "${canon_host}:${guest_part}"
  done

  local dns_val
  dns_val="$(neko_config_get "$inst_dir/neko.conf" "NEKO_DNS")"
  neko_write_guest_network_files "$inst_dir/rootfs" "$hostname" "$dns_val"

  neko_lock_release "$inst_dir"

  if [[ "${#opt_layers[@]}" -gt 0 ]]; then
    neko_cmd_layer apply "$opt_name" "${opt_layers[@]}"
  fi
  if [[ -n "$opt_user" ]]; then
    neko_cmd_layer apply "$opt_name" --user "$opt_user" user
  fi
  if [[ "$opt_x11" -eq 1 ]]; then
    neko_cmd_layer apply "$opt_name" termux-x11
  fi

  if [[ ! -f "$NEKO_DEFAULT_FILE" ]]; then
    printf '%s\n' "$opt_name" > "$NEKO_DEFAULT_FILE"
  fi

  neko_info "ready! enter '$opt_name' anytime with: neko enter $opt_name"
}

neko_cmd_ls() {
  if [[ ! -d "$NEKO_INSTANCES_DIR" ]]; then
    neko_info "no instances installed yet (try 'neko new' or 'neko install alpine')"
    return 0
  fi

  local default_inst=""
  if [[ -f "$NEKO_DEFAULT_FILE" ]]; then
    default_inst="$(tr -d '[:space:]' < "$NEKO_DEFAULT_FILE" 2>/dev/null || true)"
  fi

  printf '%-2s %-16s %-12s %-10s %-12s %s\n' "" "NAME" "DISTRO" "ARCH" "USER" "SIZE"
  local count=0 dir name mark meta distro arch user size
  for dir in "$NEKO_INSTANCES_DIR"/*; do
    [[ -d "$dir" ]] || continue
    name="$(basename "$dir")"
    [[ "$name" == .* ]] && continue
    count=$((count + 1))
    mark=""
    [[ "$name" == "$default_inst" ]] && mark="*"

    meta="$(
      (
        set -e
        neko_config_defaults
        # shellcheck source=/dev/null
        source "$dir/neko.conf"
        printf '%s|%s|%s\n' "$NEKO_DISTRO" "$NEKO_ARCH" "$NEKO_USER"
      ) 2>/dev/null || true
    )"
    if [[ -z "$meta" ]]; then
      distro="broken-conf"
      arch="?"
      user="?"
    else
      IFS='|' read -r distro arch user <<< "$meta"
    fi

    size="$(du -sh "$dir/rootfs" 2>/dev/null | awk '{print $1}' || echo "?")"
    printf '%-2s %-16s %-12s %-10s %-12s %s\n' "$mark" "$name" "$distro" "$arch" "$user" "$size"
  done

  if [[ "$count" -eq 0 ]]; then
    neko_info "no instances installed yet (try 'neko new' or 'neko install alpine')"
  fi
}

neko_cmd_rm() {
  local name=""
  local yes=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y)
        yes=1
        shift
        ;;
      -*)
        neko_die "unknown rm option '$1'"
        ;;
      *)
        [[ -z "$name" ]] && name="$1" || neko_die "unexpected argument '$1'"
        shift
        ;;
    esac
  done

  [[ -z "$name" ]] && neko_die "usage: neko rm <name> [--yes]"
  local inst_dir
  inst_dir="$(neko_require_instance "$name")"

  if [[ "$yes" -ne 1 ]]; then
    if [[ ! -t 0 ]]; then
      neko_die "refusing interactive delete without TTY (pass '--yes' to confirm)"
    fi
    local ans=""
    printf "delete instance '%s' and all files inside it? [y/N]: " "$name"
    IFS= read -r ans
    case "$ans" in
      y|Y|yes|YES) ;;
      *) neko_die "aborted" ;;
    esac
  fi

  neko_lock_acquire "$inst_dir"
  chmod -R u+rwx "$inst_dir" 2>/dev/null || true
  rm -rf "$inst_dir"

  if [[ -f "$NEKO_DEFAULT_FILE" ]]; then
    local cur_def
    cur_def="$(tr -d '[:space:]' < "$NEKO_DEFAULT_FILE" 2>/dev/null || true)"
    if [[ "$cur_def" == "$name" ]]; then
      rm -f "$NEKO_DEFAULT_FILE"
    fi
  fi

  neko_info "removed instance '$name'"
}

neko_cmd_cache() {
  local sub="${1:-list}"
  case "$sub" in
    list|ls)
      if [[ ! -d "$NEKO_CACHE_DIR" ]]; then
        neko_info "cache is empty"
        return 0
      fi
      local f count=0 sz
      for f in "$NEKO_CACHE_DIR"/*; do
        [[ -f "$f" ]] || continue
        count=$((count + 1))
        sz="$(du -sh "$f" 2>/dev/null | awk '{print $1}' || echo "?")"
        printf '%-10s %s\n' "$sz" "$(basename "$f")"
      done
      [[ "$count" -eq 0 ]] && neko_info "cache is empty"
      return 0
      ;;
    clean|clear|purge)
      if [[ -d "$NEKO_CACHE_DIR" ]]; then
        rm -f "$NEKO_CACHE_DIR"/*
      fi
      neko_info "cleared tarball cache"
      ;;
    *)
      neko_die "unknown cache subcommand '$sub' (expected 'list' or 'clean')"
      ;;
  esac
}

neko_cmd_clone() {
  local src="${1:-}"
  local dest="${2:-}"
  [[ -z "$src" || -z "$dest" ]] && neko_die "usage: neko clone <src> <dest>"

  local src_dir dest_dir
  src_dir="$(neko_require_instance "$src")"
  dest_dir="$(neko_instance_dir "$dest")"
  [[ -e "$dest_dir" ]] && neko_die "instance '$dest' already exists"

  neko_lock_acquire "$src_dir"
  neko_lock_acquire "$dest_dir"
  mkdir -p "$dest_dir/stubs" "$dest_dir/hooks/pre-enter.d" "$dest_dir/hooks/post-exit.d"

  cp -a "$src_dir/neko.conf" "$dest_dir/neko.conf"
  cp -a "$src_dir/rootfs" "$dest_dir/rootfs"
  if [[ -d "$src_dir/hooks" ]]; then
    cp -a "$src_dir/hooks/." "$dest_dir/hooks/"
  fi

  local hostname="neko-${dest}"
  neko_conf_set "$dest_dir" "NEKO_HOSTNAME" "$hostname"
  local dns_val
  dns_val="$(neko_config_get "$dest_dir/neko.conf" "NEKO_DNS")"
  neko_write_guest_network_files "$dest_dir/rootfs" "$hostname" "$dns_val"

  neko_lock_release "$dest_dir"
  neko_lock_release "$src_dir"
  neko_info "cloned '$src' -> '$dest'"
}

neko_cmd_export() {
  local name="${1:-}"
  [[ -z "$name" ]] && neko_die "usage: neko export <name> [output.tar.gz]"
  local inst_dir
  inst_dir="$(neko_require_instance "$name")"

  local out_path="${2:-./neko-${name}-$(date +%Y%m%d).tar.gz}"
  local out_dir out_base abs_out
  out_dir="$(dirname "$out_path")"
  out_base="$(basename "$out_path")"
  mkdir -p "$out_dir"
  abs_out="$(cd "$out_dir" && pwd)/$out_base"

  local comp_args=(-z)
  case "$abs_out" in
    *.tar.gz|*.tgz) comp_args=(-z) ;;
    *.tar.xz|*.txz) comp_args=(-J) ;;
    *.tar.zst|*.tzst)
      command -v zstd >/dev/null 2>&1 || neko_die "zstd is required for .tar.zst export"
      comp_args=(--zstd)
      ;;
  esac

  local tar_cmd=(tar -cp "${comp_args[@]}" -f "$abs_out" -C "$inst_dir" neko.conf hooks rootfs)
  neko_info "exporting '$name' to $abs_out..."
  if command -v "$NEKO_PROOT_BIN" >/dev/null 2>&1 && neko_proot_supports_flag "--link2symlink"; then
    local proot_tmp
    proot_tmp="$(neko_proot_tmp_dir)"
    PROOT_TMP_DIR="$proot_tmp" PROOT_NO_SECCOMP=1 "$NEKO_PROOT_BIN" --link2symlink -0 "${tar_cmd[@]}"
  else
    "${tar_cmd[@]}"
  fi
  neko_info "exported '$name' -> $abs_out"
}

neko_cmd_import() {
  local archive=""
  local opt_name=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name|-n)
        opt_name="${2:-}"
        shift 2
        ;;
      -*)
        neko_die "unknown import option '$1'"
        ;;
      *)
        [[ -z "$archive" ]] && archive="$1" || neko_die "unexpected argument '$1'"
        shift
        ;;
    esac
  done

  [[ -z "$archive" || ! -f "$archive" ]] && neko_die "usage: neko import <archive> --name <id>"
  [[ -z "$opt_name" ]] && opt_name="$(neko_derive_name_from_target "$archive")"

  if tar -tf "$archive" 2>/dev/null | awk '/^(\.\/)?neko\.conf$/ { found=1 } END { exit(found ? 0 : 1) }'; then
    local dest_dir
    dest_dir="$(neko_instance_dir "$opt_name")"
    [[ -e "$dest_dir" ]] && neko_die "instance '$opt_name' already exists"

    neko_lock_acquire "$dest_dir"
    mkdir -p "$dest_dir/stubs" "$dest_dir/hooks/pre-enter.d" "$dest_dir/hooks/post-exit.d"
    neko_run_tar_extract "$archive" "$dest_dir" 0 1

    local hostname="neko-${opt_name}"
    neko_conf_set "$dest_dir" "NEKO_HOSTNAME" "$hostname"
    local dns_val
    dns_val="$(neko_config_get "$dest_dir/neko.conf" "NEKO_DNS")"
    neko_write_guest_network_files "$dest_dir/rootfs" "$hostname" "$dns_val"
    neko_lock_release "$dest_dir"

    if [[ ! -f "$NEKO_DEFAULT_FILE" ]]; then
      printf '%s\n' "$opt_name" > "$NEKO_DEFAULT_FILE"
    fi
    neko_info "imported bundle '$opt_name'"
  else
    neko_cmd_install "$archive" --name "$opt_name"
  fi
}
