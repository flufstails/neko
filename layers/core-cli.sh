# Essential everyday CLI tools across apk, apt, xbps, and pacman
LAYER_DESC="Install curl, git, ca-certificates, nano, less, tar, and unzip"

layer_guest_apply() {
  neko_pkg_update
  neko_pkg_install curl git ca-certificates nano less tar unzip
}
