# Termux:X11 display socket mount and PulseAudio TCP forwarding
LAYER_DESC="Wire DISPLAY=:0, PULSE_SERVER, and shared Termux /tmp for X11 apps"

layer_host_configure() {
  inst_dir="$1"
  neko_conf_set "$inst_dir" "NEKO_BIND_TERMUX_TMP" "1"
  neko_conf_add_env "$inst_dir" "DISPLAY=:0"
  neko_conf_add_env "$inst_dir" "PULSE_SERVER=127.0.0.1"
  neko_info "Termux:X11 wired! start host server in Termux before launching GUI apps:"
  neko_info "  termux-x11 :0 &"
  neko_info "  pulseaudio --start --load='module-native-protocol-tcp auth-ip-acl=127.0.0.1 auth-anonymous=1'"
}
