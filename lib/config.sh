#!/usr/bin/env bash

NEKO_SCALAR_KEYS=(
  NEKO_DISTRO
  NEKO_ARCH
  NEKO_HOSTNAME
  NEKO_USER
  NEKO_SHELL
  NEKO_WORKDIR
  NEKO_LINK2SYMLINK
  NEKO_SYSVIPC
  NEKO_KILL_ON_EXIT
  NEKO_NO_SECCOMP
  NEKO_ASHMEM_MEMFD
  NEKO_FAKE_KERNEL
  NEKO_FAKE_PROC
  NEKO_BIND_DEV_SHM
  NEKO_BIND_SDCARD
  NEKO_BIND_TERMUX_HOME
  NEKO_BIND_TERMUX_TMP
  NEKO_DNS
)

NEKO_BOOL_KEYS=(
  NEKO_LINK2SYMLINK
  NEKO_SYSVIPC
  NEKO_KILL_ON_EXIT
  NEKO_NO_SECCOMP
  NEKO_ASHMEM_MEMFD
  NEKO_FAKE_PROC
  NEKO_BIND_DEV_SHM
  NEKO_BIND_SDCARD
  NEKO_BIND_TERMUX_HOME
  NEKO_BIND_TERMUX_TMP
)

NEKO_ARRAY_KEYS=(
  NEKO_BINDS
  NEKO_ENV
  NEKO_EXTRA_PROOT_ARGS
)

neko_is_in_list() {
  local needle="$1"
  shift
  local item
  for item in "$@"; do
    [[ "$item" == "$needle" ]] && return 0
  done
  return 1
}

neko_config_defaults() {
  NEKO_DISTRO="custom"
  NEKO_ARCH="$(neko_detect_arch)"
  NEKO_HOSTNAME="neko"
  NEKO_USER="root"
  NEKO_SHELL="/bin/sh"
  NEKO_WORKDIR="/root"
  NEKO_LINK2SYMLINK=1
  NEKO_SYSVIPC=1
  NEKO_KILL_ON_EXIT=1
  NEKO_NO_SECCOMP=1
  NEKO_ASHMEM_MEMFD=1
  NEKO_FAKE_KERNEL="6.6.30-neko"
  NEKO_FAKE_PROC=1
  NEKO_BIND_DEV_SHM=1
  NEKO_BIND_SDCARD=0
  NEKO_BIND_TERMUX_HOME=0
  NEKO_BIND_TERMUX_TMP=0
  NEKO_DNS="1.1.1.1 9.9.9.9"
  NEKO_BINDS=()
  NEKO_ENV=(
    "TERM=\${TERM:-xterm-256color}"
    "LANG=C.UTF-8"
  )
  NEKO_EXTRA_PROOT_ARGS=()
}

neko_config_write_default() {
  local conf_path="$1"
  local distro="${2:-alpine}"
  local arch="${3:-$(neko_detect_arch)}"
  local shell_bin="${4:-/bin/sh}"
  local hostname="${5:-neko-${distro}}"

  mkdir -p "$(dirname "$conf_path")"
  cat > "$conf_path" <<EOF
# neko per-container configuration
NEKO_DISTRO=$(neko_escape_sq "$distro")
NEKO_ARCH=$(neko_escape_sq "$arch")
NEKO_HOSTNAME=$(neko_escape_sq "$hostname")
NEKO_USER='root'
NEKO_SHELL=$(neko_escape_sq "$shell_bin")
NEKO_WORKDIR='/root'

# PRoot behavior toggles (1 = on, 0 = off)
NEKO_LINK2SYMLINK=1
NEKO_SYSVIPC=1
NEKO_KILL_ON_EXIT=1
NEKO_NO_SECCOMP=1
NEKO_ASHMEM_MEMFD=1
NEKO_FAKE_KERNEL='6.6.30-neko'
NEKO_FAKE_PROC=1

# Host convenience bind mounts (1 = on, 0 = off)
NEKO_BIND_DEV_SHM=1
NEKO_BIND_SDCARD=0
NEKO_BIND_TERMUX_HOME=0
NEKO_BIND_TERMUX_TMP=0

# Space-separated DNS servers written to guest /etc/resolv.conf
NEKO_DNS='1.1.1.1 9.9.9.9'

# Extra host:guest bind mounts
NEKO_BINDS=(
)

# Extra KEY=VALUE environment variables inside guest
NEKO_ENV=(
  "TERM=\${TERM:-xterm-256color}"
  'LANG=C.UTF-8'
)

# Raw extra arguments appended directly to proot
NEKO_EXTRA_PROOT_ARGS=(
)
EOF
}

# Load inside a subshell when inspecting so broken user edits cannot poison caller globals.
neko_config_get() {
  local conf_path="$1"
  local key="$2"
  (
    neko_config_defaults
    # shellcheck source=/dev/null
    source "$conf_path"
    printf '%s\n' "${!key:-}"
  )
}

neko_config_set() {
  local conf_path="$1"
  local key="$2"
  local val="$3"

  if neko_is_in_list "$key" "${NEKO_ARRAY_KEYS[@]}"; then
    neko_die "'$key' is an array setting. edit it directly with 'neko config <name> --edit'"
  fi

  if ! neko_is_in_list "$key" "${NEKO_SCALAR_KEYS[@]}"; then
    neko_die "unknown scalar config key '$key'"
  fi

  if neko_is_in_list "$key" "${NEKO_BOOL_KEYS[@]}" && [[ "$val" != "0" && "$val" != "1" ]]; then
    neko_die "'$key' expects 0 or 1 (got '$val')"
  fi

  local formatted
  if neko_is_in_list "$key" "${NEKO_BOOL_KEYS[@]}"; then
    formatted="${key}=${val}"
  else
    formatted="${key}=$(neko_escape_sq "$val")"
  fi

  local tmp_file="${conf_path}.tmp.$$"
  local found=0
  local line
  : > "$tmp_file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "${key}="* ]]; then
      printf '%s\n' "$formatted" >> "$tmp_file"
      found=1
    else
      printf '%s\n' "$line" >> "$tmp_file"
    fi
  done < "$conf_path"

  if [[ "$found" -eq 0 ]]; then
    printf '%s\n' "$formatted" >> "$tmp_file"
  fi
  mv "$tmp_file" "$conf_path"
}

neko_conf_set() {
  local inst_dir="$1"
  local key="$2"
  local val="$3"
  neko_config_set "$inst_dir/neko.conf" "$key" "$val"
}

neko_conf_append_array_item() {
  local conf_path="$1"
  local arr_name="$2"
  local item="$3"

  local existing=()
  mapfile -t existing < <(
    neko_config_defaults
    # shellcheck source=/dev/null
    source "$conf_path"
    eval "for x in \"\${${arr_name}[@]}\"; do printf '%s\n' \"\$x\"; done"
  )

  local e
  for e in "${existing[@]}"; do
    [[ "$e" == "$item" ]] && return 0
  done

  local quoted_item
  quoted_item="$(neko_escape_sq "$item")"
  local tmp_file="${conf_path}.tmp.$$"
  local in_arr=0 inserted=0 line
  : > "$tmp_file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^${arr_name}=\(\)[[:space:]]*$ ]]; then
      printf '%s=(\n  %s\n)\n' "$arr_name" "$quoted_item" >> "$tmp_file"
      inserted=1
      continue
    fi
    if [[ "$line" =~ ^${arr_name}=\([[:space:]]*$ ]]; then
      in_arr=1
      printf '%s\n' "$line" >> "$tmp_file"
      continue
    fi
    if [[ "$in_arr" -eq 1 && "$line" =~ ^[[:space:]]*\)[[:space:]]*$ ]]; then
      printf '  %s\n)\n' "$quoted_item" >> "$tmp_file"
      in_arr=0
      inserted=1
      continue
    fi
    printf '%s\n' "$line" >> "$tmp_file"
  done < "$conf_path"

  if [[ "$inserted" -eq 0 ]]; then
    printf '\n%s=(\n  %s\n)\n' "$arr_name" "$quoted_item" >> "$tmp_file"
  fi
  mv "$tmp_file" "$conf_path"
}

neko_conf_add_bind() {
  local inst_dir="$1"
  local spec="$2"
  neko_conf_append_array_item "$inst_dir/neko.conf" "NEKO_BINDS" "$spec"
}

neko_conf_add_env() {
  local inst_dir="$1"
  local kv="$2"
  neko_conf_append_array_item "$inst_dir/neko.conf" "NEKO_ENV" "$kv"
}

neko_cmd_config() {
  local name="${1:-}"
  [[ -z "$name" ]] && neko_die "usage: neko config <name> [--show | --edit | --cmd | --set KEY=VALUE]"
  shift

  local inst_dir
  inst_dir="$(neko_require_instance "$name")"
  local conf_path="$inst_dir/neko.conf"

  local action="${1:---show}"
  case "$action" in
    --show)
      cat "$conf_path"
      ;;
    --edit)
      local editor="${EDITOR:-${VISUAL:-nano}}"
      if ! command -v "$editor" >/dev/null 2>&1; then
        editor="vi"
      fi
      exec "$editor" "$conf_path"
      ;;
    --set)
      shift
      local pair="${1:-}"
      [[ "$pair" != *=* ]] && neko_die "usage: neko config <name> --set KEY=VALUE"
      local key="${pair%%=*}"
      local val="${pair#*=}"
      neko_config_set "$conf_path" "$key" "$val"
      neko_info "updated $key in '$name'"
      ;;
    --cmd)
      if declare -F neko_proot_print_cmd >/dev/null 2>&1; then
        neko_proot_print_cmd "$name"
      else
        neko_die "proot command builder is not loaded"
      fi
      ;;
    *)
      neko_die "unknown config option '$action' (expected --show, --edit, --cmd, or --set KEY=VALUE)"
      ;;
  esac
}
