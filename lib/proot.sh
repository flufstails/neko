#!/usr/bin/env bash

NEKO_BUILT_ENV=()
NEKO_BUILT_ARGV=()
NEKO_PROOT_HELP_CACHE=""

neko_proot_help() {
  if [[ -z "$NEKO_PROOT_HELP_CACHE" ]]; then
    NEKO_PROOT_HELP_CACHE="$("$NEKO_PROOT_BIN" --help 2>&1 || echo "none")"
  fi
  printf '%s\n' "$NEKO_PROOT_HELP_CACHE"
}

neko_proot_has_flag() {
  local flag="$1"
  local h
  h="$(neko_proot_help)"
  [[ "$h" == *"$flag"* ]]
}

# Generate realistic /proc stubs so top, htop, ps, free, and compilers don't crash
# when Android SELinux blocks host /proc reads.
neko_proot_ensure_stubs() {
  local inst_dir="$1"
  local fake_kernel="${2:-6.6.30-neko}"
  local stubs="$inst_dir/stubs"
  mkdir -p "$stubs"

  if [[ ! -f "$stubs/stat" ]]; then
    cat > "$stubs/stat" <<'EOF'
cpu  1420 12 860 98420 45 0 28 0 0 0
cpu0 710 6 430 49210 22 0 14 0 0 0
cpu1 710 6 430 49210 23 0 14 0 0 0
intr 48291 0 0 0 0 0 0 0 0
ctxt 194820
btime 1730000000
processes 4096
procs_running 1
procs_blocked 0
softirq 29104 0 8120 12 1420 0 0 410 8912 0 10230
EOF
  fi

  printf 'Linux version %s (neko@termux) (gcc 13.2.0, GNU ld 2.42) #1 SMP PREEMPT_DYNAMIC\n' "$fake_kernel" > "$stubs/version"

  [[ -f "$stubs/uptime" ]] || printf '4200.00 8400.00\n' > "$stubs/uptime"
  [[ -f "$stubs/loadavg" ]] || printf '0.12 0.08 0.05 1/128 1042\n' > "$stubs/loadavg"
  [[ -f "$stubs/cap_last_cap" ]] || printf '40\n' > "$stubs/cap_last_cap"

  if [[ ! -f "$stubs/vmstat" ]]; then
    cat > "$stubs/vmstat" <<'EOF'
nr_free_pages 262144
nr_active_anon 32768
nr_inactive_anon 16384
nr_active_file 65536
nr_inactive_file 65536
pgpgin 120400
pgpgout 48200
pswpin 0
pswpout 0
pgfault 942100
pgmajfault 320
EOF
  fi
}

neko_resolve_passwd_entry() {
  local rootfs="$1"
  local user="$2"
  local passwd_file="$rootfs/etc/passwd"
  local hit=""

  if [[ -f "$passwd_file" ]]; then
    hit="$(awk -F: -v u="$user" '$1 == u { print $3 "|" $4 "|" $6 "|" $7; exit }' "$passwd_file")"
  fi

  if [[ -n "$hit" ]]; then
    printf '%s\n' "$hit"
    return 0
  fi

  if [[ "$user" == "root" ]]; then
    printf '0|0|/root|/bin/sh\n'
    return 0
  fi

  neko_die "user '$user' does not exist in guest /etc/passwd"
}

neko_resolve_default_instance_name() {
  if [[ -f "$NEKO_DEFAULT_FILE" ]]; then
    local cur
    cur="$(tr -d '[:space:]' < "$NEKO_DEFAULT_FILE" 2>/dev/null || true)"
    if [[ -n "$cur" && -d "$NEKO_INSTANCES_DIR/$cur" ]]; then
      printf '%s\n' "$cur"
      return 0
    fi
  fi

  local found=()
  local d base
  if [[ -d "$NEKO_INSTANCES_DIR" ]]; then
    for d in "$NEKO_INSTANCES_DIR"/*; do
      [[ -d "$d" ]] || continue
      base="$(basename "$d")"
      [[ "$base" == .* ]] && continue
      found+=("$base")
    done
  fi

  if [[ "${#found[@]}" -eq 1 ]]; then
    printf '%s\n' "${found[0]}"
    return 0
  fi

  if [[ "${#found[@]}" -eq 0 ]]; then
    neko_die "no instances installed yet (run 'neko new' or 'neko install alpine')"
  fi

  neko_die "multiple instances installed (${found[*]}). pass a name or set 'neko default <name>'"
}

neko_proot_build_invocation() {
  local inst_dir="$1"
  local mode="$2"
  local user_override="$3"
  local extra_bind="$4"
  shift 4
  local req_cmd=("$@")

  local rootfs="$inst_dir/rootfs"
  local stubs="$inst_dir/stubs"

  neko_config_defaults
  # shellcheck source=/dev/null
  source "$inst_dir/neko.conf"

  local target_user="${user_override:-$NEKO_USER}"
  local pw_entry uid gid uhome ushell
  pw_entry="$(neko_resolve_passwd_entry "$rootfs" "$target_user")"
  IFS='|' read -r uid gid uhome ushell <<< "$pw_entry"
  [[ -z "$uhome" ]] && uhome="/root"

  local guest_shell="$NEKO_SHELL"
  if [[ "$target_user" != "$NEKO_USER" && -n "$ushell" ]]; then
    guest_shell="$ushell"
  fi

  local workdir="$NEKO_WORKDIR"
  if [[ "$target_user" != "root" && "$workdir" == "/root" ]]; then
    workdir="$uhome"
  fi

  local proot_tmp
  proot_tmp="$(neko_proot_tmp_dir)"

  NEKO_BUILT_ENV=(
    "PROOT_TMP_DIR=${proot_tmp}"
  )
  if [[ "$NEKO_NO_SECCOMP" == "1" ]]; then
    NEKO_BUILT_ENV+=("PROOT_NO_SECCOMP=1")
  fi
  NEKO_BUILT_ENV+=(
    "HOME=${uhome}"
    "USER=${target_user}"
    "LOGNAME=${target_user}"
    "SHELL=${guest_shell}"
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  )

  local kv
  for kv in "${NEKO_ENV[@]}"; do
    [[ -n "$kv" ]] && NEKO_BUILT_ENV+=("$kv")
  done

  # Resolve proot path on host BEFORE env -i wipes Termux's $PREFIX/bin from PATH.
  local proot_exec
  proot_exec="$(command -v "$NEKO_PROOT_BIN" 2>/dev/null || printf '%s' "$NEKO_PROOT_BIN")"

  local args=("$proot_exec")
  [[ "$NEKO_LINK2SYMLINK" == "1" ]] && neko_proot_has_flag "--link2symlink" && args+=(--link2symlink)
  [[ "$NEKO_SYSVIPC" == "1" ]] && neko_proot_has_flag "--sysvipc" && args+=(--sysvipc)
  [[ "$NEKO_KILL_ON_EXIT" == "1" ]] && neko_proot_has_flag "--kill-on-exit" && args+=(--kill-on-exit)
  [[ "$NEKO_ASHMEM_MEMFD" == "1" ]] && neko_proot_has_flag "--ashmem-memfd" && args+=(--ashmem-memfd)

  args+=(-r "$rootfs")
  args+=(-b /dev)
  [[ -e /dev/urandom ]] && args+=(-b /dev/urandom:/dev/random)
  [[ -d /dev/pts ]] && args+=(-b /dev/pts)
  [[ -e /proc/self/fd ]] && args+=(-b /proc/self/fd:/dev/fd)
  [[ -e /proc/self/fd/0 ]] && args+=(-b /proc/self/fd/0:/dev/stdin)
  [[ -e /proc/self/fd/1 ]] && args+=(-b /proc/self/fd/1:/dev/stdout)
  [[ -e /proc/self/fd/2 ]] && args+=(-b /proc/self/fd/2:/dev/stderr)
  args+=(-b /sys)
  args+=(-b /proc)

  if [[ "$NEKO_FAKE_PROC" == "1" ]]; then
    neko_proot_ensure_stubs "$inst_dir" "${NEKO_FAKE_KERNEL:-6.6.30-neko}"
    args+=(
      -b "$stubs/stat:/proc/stat"
      -b "$stubs/version:/proc/version"
      -b "$stubs/uptime:/proc/uptime"
      -b "$stubs/loadavg:/proc/loadavg"
      -b "$stubs/vmstat:/proc/vmstat"
      -b "$stubs/cap_last_cap:/proc/sys/kernel/cap_last_cap"
    )
  fi

  if [[ "$NEKO_BIND_DEV_SHM" == "1" ]]; then
    mkdir -p "$rootfs/tmp"
    args+=(-b "$rootfs/tmp:/dev/shm")
  fi

  if [[ "$NEKO_BIND_TERMUX_TMP" == "1" ]]; then
    args+=(-b "${proot_tmp}:/tmp")
  fi

  if [[ "$NEKO_BIND_SDCARD" == "1" ]]; then
    mkdir -p "$rootfs/mnt/sdcard"
    if [[ "$mode" == "cmd" || -d /sdcard ]]; then
      args+=(-b /sdcard:/mnt/sdcard)
    fi
  fi

  if [[ "$NEKO_BIND_TERMUX_HOME" == "1" ]]; then
    mkdir -p "$rootfs/mnt/termux"
    args+=(-b "${HOME}:/mnt/termux")
  fi

  local b
  for b in "${NEKO_BINDS[@]}"; do
    [[ -n "$b" ]] && args+=(-b "$b")
  done
  [[ -n "$extra_bind" ]] && args+=(-b "$extra_bind")

  if [[ -n "${NEKO_FAKE_KERNEL:-}" ]]; then
    args+=(-k "$NEKO_FAKE_KERNEL")
  fi

  local extra
  for extra in "${NEKO_EXTRA_PROOT_ARGS[@]}"; do
    [[ -n "$extra" ]] && args+=("$extra")
  done

  local guest_cmd=()
  if [[ "$mode" == "enter" || "$mode" == "cmd" ]]; then
    guest_cmd=("$guest_shell" "-l")
  else
    guest_cmd=("${req_cmd[@]}")
  fi

  if [[ "$target_user" == "root" ]]; then
    args+=(-0 -w "$workdir" "${guest_cmd[@]}")
  else
    local su_guest=""
    if [[ -x "$rootfs/bin/su" || -L "$rootfs/bin/su" ]]; then
      su_guest="/bin/su"
    elif [[ -x "$rootfs/usr/bin/su" || -L "$rootfs/usr/bin/su" ]]; then
      su_guest="/usr/bin/su"
    fi

    # Start proot under -0 and drop privileges via su -p so sudo/doas inside
    # the guest can still regain fake uid 0 without losing NEKO_ENV or quotes.
    if [[ -n "$su_guest" ]]; then
      local cmd_str="cd $(neko_escape_sq "$workdir") && exec"
      local tok
      for tok in "${guest_cmd[@]}"; do
        cmd_str+=" $(neko_escape_sq "$tok")"
      done
      args+=(-0 -w "$workdir" "$su_guest" -p -s /bin/sh -c "$cmd_str" "$target_user")
    else
      args+=(-i "${uid}:${gid}" -w "$workdir" "${guest_cmd[@]}")
    fi
  fi

  NEKO_BUILT_ARGV=("${args[@]}")
}

neko_proot_print_cmd() {
  local name="$1"
  local inst_dir
  inst_dir="$(neko_require_instance "$name")"
  neko_proot_build_invocation "$inst_dir" "cmd" "" ""

  local out="env -i"
  local e a
  for e in "${NEKO_BUILT_ENV[@]}"; do
    out+=" $(printf '%q' "$e")"
  done
  for a in "${NEKO_BUILT_ARGV[@]}"; do
    out+=" $(printf '%q' "$a")"
  done
  printf '%s\n' "$out"
}

neko_run_host_hooks() {
  local hook_dir="$1"
  local inst_name="$2"
  local inst_dir="$3"
  local exit_code="${4:-0}"

  [[ -d "$hook_dir" ]] || return 0
  local hook
  for hook in "$hook_dir"/*; do
    [[ -f "$hook" && -x "$hook" ]] || continue
    NEKO_INSTANCE_NAME="$inst_name" \
    NEKO_INSTANCE_DIR="$inst_dir" \
    NEKO_ROOTFS_DIR="$inst_dir/rootfs" \
    NEKO_EXIT_CODE="$exit_code" \
      "$hook"
  done
}

neko_cmd_enter() {
  local name=""
  local user_override=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user|-u)
        user_override="${2:-}"
        [[ -z "$user_override" ]] && neko_die "--user requires a username"
        shift 2
        ;;
      -*)
        neko_die "unknown enter option '$1'"
        ;;
      *)
        if [[ -z "$name" ]]; then
          name="$1"
          shift
        else
          neko_die "unexpected argument '$1' (to run a command, use 'neko run <name> <cmd...>')"
        fi
        ;;
    esac
  done

  if [[ -z "$name" ]]; then
    name="$(neko_resolve_default_instance_name)"
  fi

  local inst_dir
  inst_dir="$(neko_require_instance "$name")"
  [[ -f "$inst_dir/rootfs/etc/resolv.conf" ]] || neko_write_guest_network_files "$inst_dir/rootfs" "neko-${name}" "1.1.1.1 9.9.9.9"

  neko_run_host_hooks "$inst_dir/hooks/pre-enter.d" "$name" "$inst_dir" 0
  neko_proot_build_invocation "$inst_dir" "enter" "$user_override" ""

  unset LD_PRELOAD
  local rc=0
  env -i "${NEKO_BUILT_ENV[@]}" "${NEKO_BUILT_ARGV[@]}" || rc=$?

  neko_run_host_hooks "$inst_dir/hooks/post-exit.d" "$name" "$inst_dir" "$rc"
  return "$rc"
}

neko_cmd_run() {
  local name="${1:-}"
  [[ -z "$name" ]] && neko_die "usage: neko run <name> [--user <user>] [--] <cmd> [args...]"
  shift

  local user_override=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user|-u)
        user_override="${2:-}"
        [[ -z "$user_override" ]] && neko_die "--user requires a username"
        shift 2
        ;;
      --)
        shift
        break
        ;;
      -*)
        neko_die "unknown run option '$1' (pass '--' before command if command starts with '-')"
        ;;
      *)
        break
        ;;
    esac
  done

  [[ $# -eq 0 ]] && neko_die "missing command to run (usage: neko run <name> <cmd> [args...])"

  local inst_dir
  inst_dir="$(neko_require_instance "$name")"
  neko_proot_build_invocation "$inst_dir" "run" "$user_override" "" "$@"

  unset LD_PRELOAD
  local rc=0
  env -i "${NEKO_BUILT_ENV[@]}" "${NEKO_BUILT_ARGV[@]}" || rc=$?
  return "$rc"
}
