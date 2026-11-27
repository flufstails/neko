#!/usr/bin/env bash
set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"
export MSYS="winsymlinks:lnk"
export LC_ALL=C

# Prefer POSIX/GNU tools over Windows System32 bsdtar when running under Git Bash
if [[ -d "/usr/bin" ]]; then
  export PATH="/usr/bin:/bin:$PATH"
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEKO_BIN="$REPO_ROOT/bin/neko"

TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/neko-tests.XXXXXX")"
cleanup() {
  chmod -R u+rwx "$TEST_TMP" 2>/dev/null || true
  rm -rf "$TEST_TMP"
}
trap cleanup EXIT

PASS_COUNT=0
FAIL_COUNT=0
TEST_FILTER="${1:-}"

fail() {
  printf '    FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="${3:-values differ}"
  if [[ "$expected" != "$actual" ]]; then
    fail "$msg (expected '$expected', got '$actual')"
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="${3:-missing substring}"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "$msg (expected to find '$needle' in '$haystack')"
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="${3:-unexpected substring}"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "$msg (did not expect '$needle' in '$haystack')"
  fi
}

assert_file_exists() {
  local path="$1"
  if [[ ! -e "$path" && ! -L "$path" ]]; then
    fail "expected file to exist: $path"
  fi
}

run_test() {
  local name="$1"
  local fn="$2"
  if [[ -n "$TEST_FILTER" && "$name" != *"$TEST_FILTER"* && "$fn" != *"$TEST_FILTER"* ]]; then
    return 0
  fi
  local sub_home="$TEST_TMP/case-$((PASS_COUNT + FAIL_COUNT + 1))"
  local rc=0
  mkdir -p "$sub_home"
  set +e
  (
    set -euo pipefail
    export TEST_CASE_DIR="$sub_home"
    export NEKO_HOME="$sub_home/neko-home"
    export NO_COLOR=1
    "$fn"
  )
  rc=$?
  set -e
  if [[ "$rc" -eq 0 ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '  [FAIL] %s\n' "$name" >&2
  fi
}

make_fake_tools() {
  local bin_dir="$1"
  mkdir -p "$bin_dir"
  cat > "$bin_dir/proot" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--help" || "${1:-}" == "--version" ]]; then
  echo "PRoot 5.4.0 termux: --link2symlink --sysvipc --kill-on-exit --ashmem-memfd"
  exit 0
fi
# During tar extraction proot wraps tar (`proot --link2symlink -0 tar ...`):
while [[ $# -gt 0 ]]; do
  case "$1" in
    --link2symlink|-0)
      shift
      ;;
    -w|-r|-b|-k|-i)
      shift 2
      ;;
    *)
      break
      ;;
  esac
done
if [[ $# -gt 0 ]]; then
  exec "$@"
fi
exit 0
EOF
  chmod +x "$bin_dir/proot"
  if ! command -v xz >/dev/null 2>&1; then
    cat > "$bin_dir/xz" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin_dir/xz"
  fi
}

build_synthetic_rootfs_tar() {
  local out_tar="$1"
  if [[ -f "$TEST_TMP/base-mini.tar.gz" ]]; then
    cp "$TEST_TMP/base-mini.tar.gz" "$out_tar"
    return 0
  fi
  local stage="$TEST_TMP/rootfs-stage-base"
  rm -rf "$stage"
  mkdir -p "$stage/bin" "$stage/usr/bin" "$stage/etc" "$stage/root" "$stage/home/alice" "$stage/tmp" "$stage/var/empty"
  cat > "$stage/bin/ash" <<'EOF'
#!/bin/sh
exit 0
EOF
  cat > "$stage/bin/su" <<'EOF'
#!/bin/sh
exit 0
EOF
  ln -sf ash "$stage/bin/sh"
  chmod +x "$stage/bin/ash" "$stage/bin/su"
  cat > "$stage/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/ash
alice:x:1000:1000:Alice:/home/alice:/bin/ash
EOF
  # Simulate systemd dangling symlink trap for /etc/resolv.conf
  ln -s /run/systemd/resolve/stub-resolv.conf "$stage/etc/resolv.conf"
  tar -czf "$TEST_TMP/base-mini.tar.gz" -C "$stage" .
  rm -rf "$stage"
  cp "$TEST_TMP/base-mini.tar.gz" "$out_tar"
}

test_cli_help_and_version() {
  local out
  out="$("$NEKO_BIN" --help)"
  assert_contains "$out" "neko" "help should mention neko"
  assert_contains "$out" "install" "help should list install command"

  out="$("$NEKO_BIN" --version)"
  assert_contains "$out" "neko 0.1.0" "version string mismatch"
}

test_unknown_command_fails() {
  local rc=0
  local out=""
  out="$("$NEKO_BIN" definitely-not-a-cmd 2>&1)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fail "unknown command should exit non-zero"
  fi
  assert_contains "$out" "unknown command"
}

test_arch_normalization_respects_termux_32bit() {
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  local got
  got="$(TERMUX_ARCH="arm" neko_detect_arch "aarch64")"
  assert_eq "armhf" "$got" "32-bit Termux on arm64 kernel must map to armhf"

  got="$(TERMUX_ARCH="" neko_detect_arch "aarch64")"
  assert_eq "aarch64" "$got"

  got="$(TERMUX_ARCH="" neko_detect_arch "armv8l")"
  assert_eq "armhf" "$got"

  got="$(TERMUX_ARCH="" neko_detect_arch "x86_64")"
  assert_eq "x86_64" "$got"
}

test_rejects_sketchy_instance_names() {
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  if neko_validate_name "../escape" 2>/dev/null; then
    fail "path traversal name must fail"
  fi
  if neko_validate_name "-badflag" 2>/dev/null; then
    fail "leading dash name must fail"
  fi
  if neko_validate_name "" 2>/dev/null; then
    fail "empty name must fail"
  fi
  neko_validate_name "alpine_dev-1.local"
}

test_config_write_read_and_set_escaping() {
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"

  local inst_dir="$NEKO_HOME/instances/box"
  mkdir -p "$inst_dir/rootfs"
  neko_config_write_default "$inst_dir/neko.conf" "alpine" "aarch64" "/bin/ash"

  assert_file_exists "$inst_dir/neko.conf"

  local shell_val
  shell_val="$(neko_config_get "$inst_dir/neko.conf" "NEKO_SHELL")"
  assert_eq "/bin/ash" "$shell_val"

  # Value with slashes, spaces, and equals must not blow up sed or expand commands
  "$NEKO_BIN" config box --set "NEKO_FAKE_KERNEL=6.12.9-custom=1&2"
  "$NEKO_BIN" config box --set "NEKO_SHELL=/usr/bin/zsh"

  assert_eq "6.12.9-custom=1&2" "$(neko_config_get "$inst_dir/neko.conf" "NEKO_FAKE_KERNEL")"
  assert_eq "/usr/bin/zsh" "$(neko_config_get "$inst_dir/neko.conf" "NEKO_SHELL")"

  local show_out
  show_out="$("$NEKO_BIN" config box --show)"
  assert_contains "$show_out" "NEKO_FAKE_KERNEL"
}

test_config_set_rejects_array_keys() {
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"

  local inst_dir="$NEKO_HOME/instances/box"
  mkdir -p "$inst_dir/rootfs"
  neko_config_write_default "$inst_dir/neko.conf" "alpine" "aarch64" "/bin/ash"

  local rc=0
  local out=""
  out="$("$NEKO_BIN" config box --set "NEKO_BINDS=/sdcard:/mnt/sd" 2>&1)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fail "setting array key via --set must fail"
  fi
  assert_contains "$out" "--edit"
}

test_default_instance_get_and_set() {
  mkdir -p "$NEKO_HOME/instances/lab/rootfs"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  neko_config_write_default "$NEKO_HOME/instances/lab/neko.conf" "alpine" "aarch64" "/bin/ash"

  local rc=0
  "$NEKO_BIN" default >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fail "default should exit non-zero when unset"
  fi

  "$NEKO_BIN" default lab >/dev/null
  assert_eq "lab" "$("$NEKO_BIN" default)"
}

test_doctor_checks_dependencies() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"

  local out
  out="$(PATH="$fake_bin:$PATH" "$NEKO_BIN" doctor)"
  assert_contains "$out" "proot"
  assert_contains "$out" "doctor status: OK"

  local rc=0
  NEKO_PROOT_BIN="definitely-missing-proot-binary" PATH="$fake_bin:$PATH" "$NEKO_BIN" doctor >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fail "doctor must fail when proot is missing"
  fi
}

test_recipe_list_and_user_override() {
  local out
  out="$("$NEKO_BIN" recipe list)"
  assert_contains "$out" "alpine"
  assert_contains "$out" "void"
  assert_contains "$out" "void-musl"
  assert_contains "$out" "debian"
  assert_contains "$out" "ubuntu"
  assert_contains "$out" "arch"

  mkdir -p "$NEKO_HOME/recipes"
  cat > "$NEKO_HOME/recipes/alpine.sh" <<'EOF'
RECIPE_DESC="Custom patched Alpine from user drop-in"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/ash"
recipe_tar_strip() { printf '0\n'; }
recipe_resolve_url() { printf 'https://example.invalid/alpine.tar.gz\n'; }
EOF

  out="$("$NEKO_BIN" recipe list)"
  assert_contains "$out" "Custom patched Alpine from user drop-in"
}

test_arch_recipe_strip_components_per_arch() {
  # shellcheck source=/dev/null
  source "$REPO_ROOT/recipes/arch.sh"
  assert_eq "0" "$(recipe_tar_strip aarch64)" "ArchLinuxARM has no wrapper dir"
  assert_eq "0" "$(recipe_tar_strip armhf)" "ArchLinuxARM armhf has no wrapper dir"
  assert_eq "1" "$(recipe_tar_strip x86_64)" "Arch x86_64 bootstrap has root.x86_64 wrapper"
}

test_install_local_tarball_replaces_dangling_resolv_symlink() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"

  local tarball="$TEST_CASE_DIR/mini-rootfs.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  local shared_dir="$TEST_CASE_DIR/shared-folder"
  mkdir -p "$shared_dir"

  (
    cd "$TEST_CASE_DIR"
    PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name mini --sdcard --mount "./shared-folder:/mnt/shared"
  )

  local inst_dir="$NEKO_HOME/instances/mini"
  assert_file_exists "$inst_dir/rootfs/bin/ash"
  if [[ -L "$inst_dir/rootfs/etc/resolv.conf" ]]; then
    fail "/etc/resolv.conf must replace dangling symlink with a real file"
  fi
  assert_contains "$(cat "$inst_dir/rootfs/etc/resolv.conf")" "nameserver 1.1.1.1"
  assert_contains "$(cat "$inst_dir/rootfs/etc/hosts")" "neko-mini"

  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  assert_eq "/bin/ash" "$(neko_config_get "$inst_dir/neko.conf" "NEKO_SHELL")"
  assert_eq "1" "$(neko_config_get "$inst_dir/neko.conf" "NEKO_BIND_SDCARD")"
  assert_contains "$(cat "$inst_dir/neko.conf")" "$shared_dir:/mnt/shared"
}

test_recipe_install_sha256_and_cache_lifecycle() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"

  local tarball="$TEST_CASE_DIR/tiny.tar.gz"
  build_synthetic_rootfs_tar "$tarball"
  local digest
  digest="$(sha256sum "$tarball" | awk '{print $1}')"

  mkdir -p "$NEKO_HOME/recipes"
  cat > "$NEKO_HOME/recipes/tiny.sh" <<EOF
RECIPE_DESC="Tiny local test distro"
RECIPE_ARCHS="aarch64 armhf x86_64"
RECIPE_SHELL="/bin/ash"
recipe_tar_strip() { printf '0\n'; }
recipe_resolve_url() { printf 'file://%s %s\n' "$tarball" "$digest"; }
EOF

  local rc=0
  PATH="$fake_bin:$PATH" "$NEKO_BIN" install tiny --name bad --sha256 "0000000000000000000000000000000000000000000000000000000000000000" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    fail "mismatched sha256 must fail install"
  fi

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install tiny --name good >/dev/null
  assert_file_exists "$NEKO_HOME/instances/good/rootfs/bin/ash"

  local cache_out
  cache_out="$("$NEKO_BIN" cache list)"
  assert_contains "$cache_out" "tiny"

  "$NEKO_BIN" cache clean >/dev/null
  cache_out="$("$NEKO_BIN" cache list)"
  assert_not_contains "$cache_out" "tiny.tar.gz"
}

test_ls_and_rm_clean_readonly_dirs_and_default() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"

  local tarball="$TEST_CASE_DIR/ro.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name robox >/dev/null
  "$NEKO_BIN" default robox >/dev/null

  mkdir -p "$NEKO_HOME/instances/robox/rootfs/var/locked"
  touch "$NEKO_HOME/instances/robox/rootfs/var/locked/keep"
  chmod 0555 "$NEKO_HOME/instances/robox/rootfs/var/locked"

  # Also drop a broken sibling config to ensure neko ls isolates subshells
  mkdir -p "$NEKO_HOME/instances/broken/rootfs"
  printf 'NEKO_DISTRO="oops\n' > "$NEKO_HOME/instances/broken/neko.conf"

  local ls_out
  ls_out="$("$NEKO_BIN" ls 2>/dev/null)"
  assert_contains "$ls_out" "robox"

  "$NEKO_BIN" rm robox --yes >/dev/null
  if [[ -d "$NEKO_HOME/instances/robox" ]]; then
    fail "robox directory should be deleted"
  fi

  local def_rc=0
  "$NEKO_BIN" default >/dev/null 2>&1 || def_rc=$?
  if [[ "$def_rc" -eq 0 ]]; then
    fail "default instance should be cleared when removed"
  fi
}

test_proot_cmd_strips_ld_preload_and_orders_fake_proc() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/p.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name pbox --sdcard >/dev/null

  local cmd_out
  cmd_out="$(LD_LIBRARY_PATH="/data/data/com.termux/files/usr/lib" ANDROID_DATA="/data" PATH="$fake_bin:$PATH" "$NEKO_BIN" config pbox --cmd)"
  assert_contains "$cmd_out" "env -i"
  assert_not_contains "$cmd_out" "/data/data/com.termux" "host Termux env vars must never leak into proot"
  assert_contains "$cmd_out" "--link2symlink"
  assert_contains "$cmd_out" "--sysvipc"
  assert_contains "$cmd_out" "--kill-on-exit"
  assert_contains "$cmd_out" "/proc/stat"
  assert_contains "$cmd_out" "/sdcard:/mnt/sdcard"
  assert_file_exists "$NEKO_HOME/instances/pbox/stubs/stat"
  assert_file_exists "$NEKO_HOME/instances/pbox/stubs/version"

  # Ensure -b /proc comes BEFORE -b .../stubs/stat:/proc/stat
  local proc_pos stub_pos
  proc_pos="${cmd_out%%-b /proc *}"
  stub_pos="${cmd_out%%/proc/stat*}"
  if [[ "${#proc_pos}" -ge "${#stub_pos}" ]]; then
    fail "-b /proc must be mounted before fake /proc/stat overlay"
  fi
}

test_proot_run_preserves_flags_quotes_and_nonroot_su() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/r.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name rbox >/dev/null

  # Replace fake proot with a recorder that dumps env and argv
  local rec_file="$TEST_CASE_DIR/proot-record.txt"
  cat > "$fake_bin/proot" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "--help" ]]; then
  echo "PRoot 5.4.0: --link2symlink --sysvipc --kill-on-exit"
  exit 0
fi
{
  printf 'LD_PRELOAD=%s\n' "\${LD_PRELOAD:-UNSET}"
  printf 'PROOT_NO_SECCOMP=%s\n' "\${PROOT_NO_SECCOMP:-UNSET}"
  printf 'USER=%s\n' "\${USER:-UNSET}"
  printf 'HOME=%s\n' "\${HOME:-UNSET}"
  for a in "\$@"; do
    printf 'ARG:%s\n' "\$a"
  done
} > "$rec_file"
exit 0
EOF
  chmod +x "$fake_bin/proot"

  # Flags after <cmd> (--user, --help) must NOT be hijacked by neko!
  LD_LIBRARY_PATH="/data/data/com.termux/files/usr/lib" ANDROID_DATA="/data" PATH="$fake_bin:$PATH" "$NEKO_BIN" run rbox --user alice python3 -c 'print("hello world")' --user --help

  local rec
  rec="$(cat "$rec_file")"
  assert_contains "$rec" "LD_PRELOAD=UNSET"
  assert_not_contains "$rec" "/data/data/com.termux"
  assert_contains "$rec" "PROOT_NO_SECCOMP=1"
  assert_contains "$rec" "USER=alice"
  assert_contains "$rec" "HOME=/home/alice"
  assert_contains "$rec" "ARG:-0" "proot must still start with -0 when su exists so sudo works"
  assert_contains "$rec" "ARG:/bin/su"
  assert_contains "$rec" "print(\"hello world\")"
  assert_contains "$rec" "--user"
  assert_contains "$rec" "--help"

  # Fallback to -i 1000:1000 when /bin/su and /usr/bin/su are absent
  rm -f "$NEKO_HOME/instances/rbox/rootfs/bin/su"
  PATH="$fake_bin:$PATH" "$NEKO_BIN" run rbox --user alice id -u
  rec="$(cat "$rec_file")"
  assert_contains "$rec" "ARG:-i"
  assert_contains "$rec" "ARG:1000:1000"
}

test_enter_default_and_hooks_run_even_on_nonzero_exit() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/h.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name hbox >/dev/null

  local hook_log="$TEST_CASE_DIR/hooks.log"
  cat > "$NEKO_HOME/instances/hbox/hooks/pre-enter.d/10-pre.sh" <<EOF
#!/usr/bin/env bash
printf 'pre:%s\n' "\$NEKO_INSTANCE_NAME" >> "$hook_log"
EOF
  cat > "$NEKO_HOME/instances/hbox/hooks/post-exit.d/10-post.sh" <<EOF
#!/usr/bin/env bash
printf 'post:%s:%s\n' "\$NEKO_INSTANCE_NAME" "\$NEKO_EXIT_CODE" >> "$hook_log"
EOF
  chmod +x "$NEKO_HOME/instances/hbox/hooks/pre-enter.d/10-pre.sh" "$NEKO_HOME/instances/hbox/hooks/post-exit.d/10-post.sh"

  cat > "$fake_bin/proot" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "--help" ]] && { echo "--link2symlink"; exit 0; }
exit 42
EOF
  chmod +x "$fake_bin/proot"

  # Omit instance name and pass --user first to test optional positional handling
  local rc=0
  PATH="$fake_bin:$PATH" "$NEKO_BIN" enter --user root || rc=$?
  assert_eq "42" "$rc" "neko enter must propagate guest exit code"

  local logged
  logged="$(cat "$hook_log")"
  assert_contains "$logged" "pre:hbox"
  assert_contains "$logged" "post:hbox:42"
}

test_slice4_layers_posix_syntax_and_apply() {
  # Every built-in layer must parse cleanly under strict POSIX sh -n
  local layer_file count=0
  for layer_file in "$REPO_ROOT"/layers/*.sh; do
    [[ -f "$layer_file" ]] || fail "no layers found in $REPO_ROOT/layers"
    count=$((count + 1))
    sh -n "$layer_file"
  done
  if [[ "$count" -lt 5 ]]; then
    fail "expected at least 5 built-in layers, found $count"
  fi

  local list_out
  list_out="$("$NEKO_BIN" layer list)"
  assert_contains "$list_out" "core-cli"
  assert_contains "$list_out" "user"
  assert_contains "$list_out" "dev-base"
  assert_contains "$list_out" "shell-comfy"
  assert_contains "$list_out" "termux-x11"

  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/l.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  # Make fake proot record bind mounts and execute host-side simulation for guest layer
  local proot_log="$TEST_CASE_DIR/layer-proot.log"
  cat > "$fake_bin/proot" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "--help" ]]; then
  echo "--link2symlink --sysvipc --kill-on-exit"
  exit 0
fi
printf 'CALL:%s\n' "\$*" >> "$proot_log"
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --link2symlink|--sysvipc|--kill-on-exit|--ashmem-memfd|-0) shift ;;
    -r|-b|-w|-k|-i) shift 2 ;;
    *) break ;;
  esac
done
if [[ "\${1:-}" == "tar" ]]; then
  exec "\$@"
fi
exit 0
EOF
  chmod +x "$fake_bin/proot"

  # Apply termux-x11 and user layer during install, ensuring /.neko-layer-lib.sh is bound outside /tmp
  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name lbox --x11 --user neko_dev --layer shell-comfy >/dev/null

  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  local conf="$NEKO_HOME/instances/lbox/neko.conf"
  assert_eq "1" "$(neko_config_get "$conf" "NEKO_BIND_TERMUX_TMP")"
  assert_eq "neko_dev" "$(neko_config_get "$conf" "NEKO_USER")"
  assert_contains "$(cat "$conf")" "DISPLAY=:0"
  assert_contains "$(cat "$conf")" "PULSE_SERVER=127.0.0.1"
  assert_contains "$(cat "$proot_log")" ":/.neko-layer-lib.sh" "layer helper must not be mounted under /tmp"
}

test_slice4_wizard_creates_instance_from_prompts() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/w.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  # Feed interactive answers via stdin:
  # 1) target = local tarball path
  # 2) instance name = wizbox
  # 3) default user = (blank -> root)
  # 4) mount /sdcard? = y
  # 5) enable termux-x11? = y
  # 6) extra layers = (blank)
  printf '%s\nwizbox\n\ny\ny\n\n' "$tarball" | PATH="$fake_bin:$PATH" "$NEKO_BIN" new >/dev/null

  local conf="$NEKO_HOME/instances/wizbox/neko.conf"
  assert_file_exists "$conf"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  assert_eq "1" "$(neko_config_get "$conf" "NEKO_BIND_SDCARD")"
  assert_eq "1" "$(neko_config_get "$conf" "NEKO_BIND_TERMUX_TMP")"
}

test_slice4_clone_export_and_import_roundtrip() {
  local fake_bin="$TEST_CASE_DIR/fake-bin"
  make_fake_tools "$fake_bin"
  local tarball="$TEST_CASE_DIR/b.tar.gz"
  build_synthetic_rootfs_tar "$tarball"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" install "$tarball" --name srcbox --sdcard >/dev/null
  printf 'custom-marker\n' > "$NEKO_HOME/instances/srcbox/rootfs/root/marker.txt"

  # Clone srcbox -> twinbox
  "$NEKO_BIN" clone srcbox twinbox >/dev/null
  assert_file_exists "$NEKO_HOME/instances/twinbox/rootfs/root/marker.txt"
  assert_contains "$(cat "$NEKO_HOME/instances/twinbox/rootfs/etc/hostname")" "neko-twinbox"

  # Export twinbox -> bundle archive, then import as restoredbox
  local bundle="$TEST_CASE_DIR/twin-backup.tar.gz"
  PATH="$fake_bin:$PATH" "$NEKO_BIN" export twinbox "$bundle" >/dev/null
  assert_file_exists "$bundle"

  PATH="$fake_bin:$PATH" "$NEKO_BIN" import "$bundle" --name restoredbox >/dev/null
  assert_file_exists "$NEKO_HOME/instances/restoredbox/rootfs/root/marker.txt"

  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  assert_eq "1" "$(neko_config_get "$NEKO_HOME/instances/restoredbox/neko.conf" "NEKO_BIND_SDCARD")"
  assert_eq "neko-restoredbox" "$(neko_config_get "$NEKO_HOME/instances/restoredbox/neko.conf" "NEKO_HOSTNAME")"
}

test_slice5_installer_separates_lib_from_neko_home() {
  local fake_home="$TEST_CASE_DIR/fake-home"
  local fake_prefix="$fake_home/.local"
  local user_data="$fake_home/.local/share/neko"
  mkdir -p "$user_data/instances/precious/rootfs"

  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/core.sh"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/config.sh"
  neko_config_write_default "$user_data/instances/precious/neko.conf" "alpine" "aarch64" "/bin/ash"

  HOME="$fake_home" NEKO_HOME="$user_data" "$REPO_ROOT/install.sh" --prefix "$fake_prefix" >/dev/null
  assert_file_exists "$fake_prefix/bin/neko"
  assert_file_exists "$fake_prefix/lib/neko/lib/core.sh"

  local ver_out ls_out
  ver_out="$(HOME="$fake_home" NEKO_HOME="$user_data" "$fake_prefix/bin/neko" --version)"
  assert_contains "$ver_out" "neko 0.1.0"

  ls_out="$(HOME="$fake_home" NEKO_HOME="$user_data" "$fake_prefix/bin/neko" ls)"
  assert_contains "$ls_out" "precious"

  # Uninstall must remove runtime code while keeping user instances safe!
  HOME="$fake_home" NEKO_HOME="$user_data" "$REPO_ROOT/install.sh" --prefix "$fake_prefix" --uninstall >/dev/null
  if [[ -e "$fake_prefix/bin/neko" || -e "$fake_prefix/lib/neko" ]]; then
    fail "uninstall should remove $fake_prefix/bin/neko and $fake_prefix/lib/neko"
  fi
  assert_file_exists "$user_data/instances/precious/neko.conf"

  # Syntax-check every Bash file in repo
  local f
  for f in "$REPO_ROOT/bin/neko" "$REPO_ROOT/install.sh" "$REPO_ROOT"/lib/*.sh "$REPO_ROOT"/recipes/*.sh; do
    bash -n "$f"
  done
}

printf 'Running neko test suite...\n'
run_test "shows CLI help and version" test_cli_help_and_version
run_test "rejects unknown subcommand with non-zero exit" test_unknown_command_fails
run_test "normalizes 32-bit Termux userland on 64-bit kernel" test_arch_normalization_respects_termux_32bit
run_test "rejects sketchy instance names like path traversal" test_rejects_sketchy_instance_names
run_test "writes, reads, and updates scalar keys in neko.conf safely" test_config_write_read_and_set_escaping
run_test "blocks neko config --set on array keys" test_config_set_rejects_array_keys
run_test "gets and sets default instance" test_default_instance_get_and_set
run_test "doctor reports health and fails when proot is missing" test_doctor_checks_dependencies
run_test "lists built-in recipes and honors user recipe overrides" test_recipe_list_and_user_override
run_test "arch recipe returns per-architecture tar strip count" test_arch_recipe_strip_components_per_arch
run_test "installs local tarball, fixes dangling resolv.conf symlink, saves mounts" test_install_local_tarball_replaces_dangling_resolv_symlink
run_test "installs recipe with sha256 verification and manages cache" test_recipe_install_sha256_and_cache_lifecycle
run_test "lists instances safely and removes read-only rootfs clearing default" test_ls_and_rm_clean_readonly_dirs_and_default
run_test "proot --cmd strips LD_PRELOAD and overlays fake /proc in order" test_proot_cmd_strips_ld_preload_and_orders_fake_proc
run_test "proot run preserves flags, quotes, and non-root su elevation" test_proot_run_preserves_flags_quotes_and_nonroot_su
run_test "neko enter resolves default and runs hooks on non-zero exit" test_enter_default_and_hooks_run_even_on_nonzero_exit
run_test "slice4 layers parse as POSIX sh and apply guest/host hooks" test_slice4_layers_posix_syntax_and_apply
run_test "slice4 interactive neko new wizard configures container" test_slice4_wizard_creates_instance_from_prompts
run_test "slice4 clone, export, and import preserve rootfs and config" test_slice4_clone_export_and_import_roundtrip
run_test "slice5 installer separates lib/neko from NEKO_HOME and syntax-checks all scripts" test_slice5_installer_separates_lib_from_neko_home

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
if [[ "$FAIL_COUNT" -ne 0 ]]; then
  exit 1
fi
