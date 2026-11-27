# Non-root user setup with passwordless sudo and automatic neko.conf update
LAYER_DESC="Create non-root user with passwordless sudo and set as default login"

layer_guest_apply() {
  u="${NEKO_TARGET_USER:-neko}"
  case "$u" in
    ""|root|*[!a-zA-Z0-9_-]*)
      echo "neko user layer: invalid non-root username '$u'" >&2
      return 1
      ;;
  esac

  if ! neko_has_cmd sudo; then
    neko_pkg_update
    neko_pkg_install sudo
  fi

  user_shell="/bin/sh"
  if [ -x /bin/bash ]; then
    user_shell="/bin/bash"
  elif [ -x /bin/ash ]; then
    user_shell="/bin/ash"
  fi

  if ! grep -q "^${u}:" /etc/passwd 2>/dev/null; then
    if neko_has_cmd useradd; then
      useradd -m -s "$user_shell" "$u"
    elif neko_has_cmd adduser; then
      adduser -D -s "$user_shell" "$u"
    else
      echo "neko user layer: neither useradd nor adduser is available" >&2
      return 1
    fi
  fi

  mkdir -p /etc/sudoers.d
  printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$u" > "/etc/sudoers.d/90-neko-${u}"
  chmod 0440 "/etc/sudoers.d/90-neko-${u}"
}

layer_host_configure() {
  inst_dir="$1"
  u="${NEKO_TARGET_USER:-neko}"
  neko_conf_set "$inst_dir" "NEKO_USER" "$u"
  neko_conf_set "$inst_dir" "NEKO_WORKDIR" "/home/${u}"
}
