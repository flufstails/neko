#!/usr/bin/env bash

neko_find_layer() {
  local id="$1"
  if [[ -f "$NEKO_USER_LAYERS_DIR/${id}.sh" ]]; then
    printf '%s\n' "$NEKO_USER_LAYERS_DIR/${id}.sh"
    return 0
  fi
  if [[ -f "$NEKO_ROOT/layers/${id}.sh" ]]; then
    printf '%s\n' "$NEKO_ROOT/layers/${id}.sh"
    return 0
  fi
  return 1
}

neko_list_layer_ids() {
  local seen=()
  local f id
  for f in "$NEKO_USER_LAYERS_DIR"/*.sh "$NEKO_ROOT/layers"/*.sh; do
    [[ -f "$f" ]] || continue
    id="$(basename "$f" .sh)"
    if ! neko_is_in_list "$id" "${seen[@]}"; then
      seen+=("$id")
      printf '%s\n' "$id"
    fi
  done
}

neko_write_guest_layer_runner() {
  local out_script="$1"
  local layer_path="$2"
  local target_user="$3"

  cat > "$out_script" <<EOF
#!/bin/sh
set -eu

NEKO_TARGET_USER=$(neko_escape_sq "$target_user")
export NEKO_TARGET_USER

neko_has_cmd() {
  command -v "\$1" >/dev/null 2>&1
}

if neko_has_cmd apk; then
  NEKO_PKG_MGR="apk"
elif neko_has_cmd apt-get; then
  NEKO_PKG_MGR="apt"
elif neko_has_cmd xbps-install; then
  NEKO_PKG_MGR="xbps"
elif neko_has_cmd pacman; then
  NEKO_PKG_MGR="pacman"
else
  NEKO_PKG_MGR="unknown"
fi
export NEKO_PKG_MGR

neko_pkg_update() {
  case "\$NEKO_PKG_MGR" in
    apk)
      apk update
      ;;
    apt)
      DEBIAN_FRONTEND=noninteractive apt-get update -y
      ;;
    xbps)
      xbps-install -Suy xbps || true
      xbps-install -Sy
      ;;
    pacman)
      if [ ! -d /etc/pacman.d/gnupg/private-keys-v1.d ]; then
        pacman-key --init
        if [ -f /usr/share/pacman/keyrings/archlinuxarm.gpg ]; then
          pacman-key --populate archlinuxarm
        else
          pacman-key --populate archlinux
        fi
      fi
      pacman -Sy --noconfirm
      ;;
    *)
      echo "neko layer error: unsupported guest package manager" >&2
      return 1
      ;;
  esac
}

neko_pkg_install() {
  case "\$NEKO_PKG_MGR" in
    apk)
      apk add --no-cache "\$@"
      ;;
    apt)
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "\$@"
      ;;
    xbps)
      xbps-install -y "\$@"
      ;;
    pacman)
      pacman -S --noconfirm --needed "\$@"
      ;;
    *)
      echo "neko layer error: unsupported guest package manager" >&2
      return 1
      ;;
  esac
}

EOF
  cat "$layer_path" >> "$out_script"
  printf '\nlayer_guest_apply\n' >> "$out_script"
  chmod +x "$out_script"
}

neko_layer_apply_one() {
  local name="$1"
  local layer_id="$2"
  local target_user="${3:-neko}"

  local inst_dir layer_path
  inst_dir="$(neko_require_instance "$name")"
  layer_path="$(neko_find_layer "$layer_id")" || neko_die "unknown layer '$layer_id' (run 'neko layer list')"

  local has_guest=0 has_host=0
  if (
    # shellcheck source=/dev/null
    source "$layer_path"
    declare -F layer_guest_apply >/dev/null 2>&1
  ); then
    has_guest=1
  fi
  if (
    # shellcheck source=/dev/null
    source "$layer_path"
    declare -F layer_host_configure >/dev/null 2>&1
  ); then
    has_host=1
  fi

  neko_info "applying layer '$layer_id' to '$name'..."
  neko_lock_acquire "$inst_dir"

  if [[ "$has_guest" -eq 1 ]]; then
    mkdir -p "$inst_dir/stubs"
    local runner_host="$inst_dir/stubs/neko-layer-lib.sh"
    neko_write_guest_layer_runner "$runner_host" "$layer_path" "$target_user"

    # Bind at /.neko-layer-lib.sh so NEKO_BIND_TERMUX_TMP=1 cannot shadow /tmp.
    neko_proot_build_invocation "$inst_dir" "run" "root" "${runner_host}:/.neko-layer-lib.sh" /bin/sh /.neko-layer-lib.sh
    unset LD_PRELOAD
    local rc=0
    env -i "${NEKO_BUILT_ENV[@]}" "${NEKO_BUILT_ARGV[@]}" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      neko_lock_release "$inst_dir"
      neko_die "guest setup failed in layer '$layer_id' (exit $rc)"
    fi
  fi

  if [[ "$has_host" -eq 1 ]]; then
    (
      export NEKO_TARGET_USER="$target_user"
      # shellcheck source=/dev/null
      source "$layer_path"
      layer_host_configure "$inst_dir"
    )
  fi

  neko_lock_release "$inst_dir"
}

neko_cmd_layer() {
  local sub="${1:-list}"
  [[ $# -gt 0 ]] && shift

  case "$sub" in
    list|ls)
      printf '%-16s %s\n' "LAYER" "DESCRIPTION"
      local id path desc origin
      while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        path="$(neko_find_layer "$id")"
        origin=""
        [[ "$path" == "$NEKO_USER_LAYERS_DIR/"* ]] && origin=" [user]"
        desc="$(
          LAYER_DESC=""
          # shellcheck source=/dev/null
          source "$path"
          printf '%s' "${LAYER_DESC:-}"
        )"
        printf '%-16s %s%s\n' "$id" "$desc" "$origin"
      done < <(neko_list_layer_ids)
      ;;
    apply)
      local name="${1:-}"
      [[ -z "$name" ]] && neko_die "usage: neko layer apply <name> [--user <username>] <layer...>"
      shift
      local target_user="neko"
      local layers=()
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --user|-u)
            target_user="${2:-}"
            [[ -z "$target_user" ]] && neko_die "--user requires a username"
            shift 2
            ;;
          -*)
            neko_die "unknown layer apply option '$1'"
            ;;
          *)
            local item
            IFS=',' read -ra parts <<< "$1"
            for item in "${parts[@]}"; do
              [[ -n "$item" ]] && layers+=("$item")
            done
            shift
            ;;
        esac
      done
      [[ "${#layers[@]}" -eq 0 ]] && neko_die "specify at least one layer to apply"
      local l
      for l in "${layers[@]}"; do
        neko_layer_apply_one "$name" "$l" "$target_user"
      done
      ;;
    *)
      neko_die "unknown layer subcommand '$sub' (expected 'list' or 'apply')"
      ;;
  esac
}
