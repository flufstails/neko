# C/C++ compiler toolchain, Python, SSH client, and ripgrep
LAYER_DESC="Install compiler toolchain, make, python3, ssh client, and ripgrep"

layer_guest_apply() {
  neko_pkg_update
  case "$NEKO_PKG_MGR" in
    apk)
      neko_pkg_install build-base python3 openssh-client ripgrep
      ;;
    apt)
      neko_pkg_install build-essential python3 openssh-client ripgrep
      ;;
    xbps)
      neko_pkg_install base-devel python3 openssh ripgrep
      ;;
    pacman)
      neko_pkg_install base-devel python openssh ripgrep
      ;;
    *)
      echo "dev-base: unsupported package manager '$NEKO_PKG_MGR'" >&2
      return 1
      ;;
  esac
}
