#!/usr/bin/env bash
set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

is_termux() {
  [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == *com.termux* ]]
}

TARGET_PREFIX=""
if is_termux && [[ -n "${PREFIX:-}" ]]; then
  TARGET_PREFIX="$PREFIX"
else
  TARGET_PREFIX="${HOME}/.local"
fi

UNINSTALL=0
NO_DEPS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix)
      TARGET_PREFIX="${2:-}"
      [[ -z "$TARGET_PREFIX" ]] && { echo "install.sh: --prefix requires a path" >&2; exit 1; }
      shift 2
      ;;
    --uninstall)
      UNINSTALL=1
      shift
      ;;
    --no-deps)
      NO_DEPS=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./install.sh [--prefix <dir>] [--no-deps] [--uninstall]
EOF
      exit 0
      ;;
    *)
      echo "install.sh: unknown option '$1'" >&2
      exit 1
      ;;
  esac
done

BIN_DIR="$TARGET_PREFIX/bin"
LIB_DIR="$TARGET_PREFIX/lib/neko"
USER_HOME="${NEKO_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/neko}"

if [[ "$UNINSTALL" -eq 1 ]]; then
  if [[ "$LIB_DIR" == "$USER_HOME"* || "$USER_HOME" == "$LIB_DIR"* ]]; then
    echo "install.sh: refusing uninstall because '$LIB_DIR' overlaps NEKO_HOME ('$USER_HOME')" >&2
    exit 1
  fi
  rm -f "$BIN_DIR/neko"
  rm -rf "$LIB_DIR"
  printf 'uninstalled neko runtime from %s (your containers in %s were kept safe)\n' "$TARGET_PREFIX" "$USER_HOME"
  exit 0
fi

if is_termux && [[ "$NO_DEPS" -eq 0 ]] && command -v pkg >/dev/null 2>&1; then
  missing_pkgs=()
  command -v proot >/dev/null 2>&1 || missing_pkgs+=(proot)
  command -v curl >/dev/null 2>&1 || missing_pkgs+=(curl)
  command -v tar >/dev/null 2>&1 || missing_pkgs+=(tar)
  command -v xz >/dev/null 2>&1 || missing_pkgs+=(xz-utils)
  command -v sha256sum >/dev/null 2>&1 || missing_pkgs+=(coreutils)
  if [[ "${#missing_pkgs[@]}" -gt 0 ]]; then
    printf 'installing missing Termux packages: %s\n' "${missing_pkgs[*]}"
    pkg install -y "${missing_pkgs[@]}"
  fi
fi

mkdir -p "$BIN_DIR" "$LIB_DIR/lib" "$LIB_DIR/recipes" "$LIB_DIR/layers" "$USER_HOME/recipes" "$USER_HOME/layers"

cp "$SRC_DIR"/lib/*.sh "$LIB_DIR/lib/"
cp "$SRC_DIR"/recipes/*.sh "$LIB_DIR/recipes/"
cp "$SRC_DIR"/layers/*.sh "$LIB_DIR/layers/"
cp "$SRC_DIR/bin/neko" "$BIN_DIR/neko"
chmod +x "$BIN_DIR/neko"

printf 'installed neko -> %s/neko\n' "$BIN_DIR"
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  printf 'note: add %s to your PATH if needed: export PATH="%s:$PATH"\n' "$BIN_DIR" "$BIN_DIR"
fi
