#!/usr/bin/env bash

NEKO_VERSION="0.1.0"

NEKO_HOME="${NEKO_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/neko}"
NEKO_INSTANCES_DIR="$NEKO_HOME/instances"
NEKO_CACHE_DIR="$NEKO_HOME/cache"
NEKO_USER_RECIPES_DIR="$NEKO_HOME/recipes"
NEKO_USER_LAYERS_DIR="$NEKO_HOME/layers"
NEKO_DEFAULT_FILE="$NEKO_HOME/default"

neko_use_color() {
  [[ -z "${NO_COLOR:-}" && -t 1 ]]
}

neko_info() {
  if neko_use_color; then
    printf '\033[1;35mneko:\033[0m %s\n' "$*"
  else
    printf 'neko: %s\n' "$*"
  fi
}

neko_warn() {
  if neko_use_color; then
    printf '\033[1;33mneko warn:\033[0m %s\n' "$*" >&2
  else
    printf 'neko warn: %s\n' "$*" >&2
  fi
}

neko_err() {
  if neko_use_color; then
    printf '\033[1;31mneko error:\033[0m %s\n' "$*" >&2
  else
    printf 'neko error: %s\n' "$*" >&2
  fi
}

neko_die() {
  neko_err "$*"
  exit 1
}

neko_is_termux() {
  [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == *com.termux* ]]
}

neko_proot_tmp_dir() {
  local dir="${PROOT_TMP_DIR:-}"
  if [[ -z "$dir" ]]; then
    if [[ -n "${PREFIX:-}" && -d "${PREFIX}/tmp" ]]; then
      dir="${PREFIX}/tmp"
    else
      dir="${TMPDIR:-/tmp}"
    fi
  fi
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

# 32-bit Termux running on an ARM64 phone still reports aarch64 from uname -m,
# so check TERMUX_ARCH (or Termux dpkg) before trusting the kernel string.
neko_detect_arch() {
  local uname_override="${1:-}"
  local raw=""

  if [[ -n "${TERMUX_ARCH:-}" ]]; then
    raw="$TERMUX_ARCH"
  elif [[ -z "$uname_override" ]] && neko_is_termux && command -v dpkg >/dev/null 2>&1; then
    raw="$(dpkg --print-architecture 2>/dev/null || true)"
  fi

  if [[ -z "$raw" ]]; then
    raw="${uname_override:-$(uname -m)}"
  fi

  case "$raw" in
    aarch64|arm64)
      printf 'aarch64\n'
      ;;
    arm|armhf|armv7l|armv8l|armeabi*)
      printf 'armhf\n'
      ;;
    x86_64|amd64)
      printf 'x86_64\n'
      ;;
    *)
      neko_die "unsupported architecture '$raw' (expected aarch64, armhf, or x86_64)"
      ;;
  esac
}

neko_validate_name() {
  local name="${1:-}"
  local dumbass=0
  if [[ -z "$name" || ! "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
    dumbass=1
  fi
  if [[ "$dumbass" -eq 1 ]]; then
    neko_err "invalid instance name '$name' (start with letter/digit, only use a-z, A-Z, 0-9, ., _, -)"
    return 1
  fi
  return 0
}

neko_instance_dir() {
  local name="$1"
  neko_validate_name "$name"
  printf '%s/%s\n' "$NEKO_INSTANCES_DIR" "$name"
}

neko_require_instance() {
  local name="$1"
  local dir
  dir="$(neko_instance_dir "$name")"
  if [[ ! -d "$dir" || ! -f "$dir/neko.conf" ]]; then
    neko_die "instance '$name' does not exist (try 'neko ls' or 'neko install')"
  fi
  printf '%s\n' "$dir"
}

neko_lock_acquire() {
  local target_dir="$1"
  local lock_dir="$target_dir/.neko.lock"
  mkdir -p "$target_dir"
  if ! mkdir "$lock_dir" 2>/dev/null; then
    local holder=""
    if [[ -f "$lock_dir/pid" ]]; then
      holder="$(cat "$lock_dir/pid" 2>/dev/null || true)"
    fi
    if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
      rm -rf "$lock_dir"
      mkdir "$lock_dir" 2>/dev/null || neko_die "another neko command is already modifying '$target_dir'"
    else
      neko_die "another neko command is already modifying '$target_dir' (pid ${holder:-unknown})"
    fi
  fi
  printf '%s\n' "$$" > "$lock_dir/pid"
}

neko_lock_release() {
  local target_dir="$1"
  rm -rf "$target_dir/.neko.lock" 2>/dev/null || true
}

neko_escape_sq() {
  local val="$1"
  local sq="'\\''"
  printf "'%s'" "${val//\'/$sq}"
}

neko_cmd_default() {
  if [[ $# -eq 0 ]]; then
    if [[ -f "$NEKO_DEFAULT_FILE" ]]; then
      local cur
      cur="$(tr -d '[:space:]' < "$NEKO_DEFAULT_FILE")"
      if [[ -n "$cur" ]]; then
        printf '%s\n' "$cur"
        return 0
      fi
    fi
    neko_die "no default instance set (run 'neko default <name>')"
  fi

  local name="$1"
  neko_require_instance "$name" >/dev/null
  mkdir -p "$NEKO_HOME"
  printf '%s\n' "$name" > "$NEKO_DEFAULT_FILE"
  neko_info "default instance set to '$name'"
}

NEKO_PROOT_BIN="${NEKO_PROOT_BIN:-proot}"

neko_cmd_doctor() {
  local arch tmp_dir missing=0
  arch="$(neko_detect_arch)"
  tmp_dir="$(neko_proot_tmp_dir)"

  printf 'neko version : %s\n' "$NEKO_VERSION"
  printf 'host arch    : %s\n' "$arch"
  printf 'neko home    : %s\n' "$NEKO_HOME"
  printf 'proot tmpdir : %s\n' "$tmp_dir"

  local tool path_hit
  if path_hit="$(command -v "$NEKO_PROOT_BIN" 2>/dev/null)"; then
    printf '  [OK] %-10s %s\n' "proot" "$path_hit"
  else
    printf '  [MISSING] %-10s required tool (%s) not found on PATH\n' "proot" "$NEKO_PROOT_BIN" >&2
    missing=$((missing + 1))
  fi

  for tool in curl tar gzip xz sha256sum; do
    if path_hit="$(command -v "$tool" 2>/dev/null)"; then
      printf '  [OK] %-10s %s\n' "$tool" "$path_hit"
    else
      printf '  [MISSING] %-10s required tool not found on PATH\n' "$tool" >&2
      missing=$((missing + 1))
    fi
  done

  if path_hit="$(command -v zstd 2>/dev/null)"; then
    printf '  [OK] %-10s %s (optional)\n' "zstd" "$path_hit"
  else
    printf '  [--] %-10s not installed (only needed for .tar.zst archives)\n' "zstd"
  fi

  if neko_is_termux && command -v getprop >/dev/null 2>&1; then
    local sdk
    sdk="$(getprop ro.build.version.sdk 2>/dev/null || echo 0)"
    if [[ "$sdk" =~ ^[0-9]+$ && "$sdk" -ge 31 ]]; then
      printf '  [NOTE] Android SDK %s detected: disable phantom process restrictions if background jobs get killed\n' "$sdk"
    fi
  fi

  if [[ "$missing" -gt 0 ]]; then
    neko_err "doctor found $missing missing required tool(s). on Termux: pkg install proot curl tar xz-utils coreutils"
    return 1
  fi

  printf 'doctor status: OK\n'
  return 0
}
