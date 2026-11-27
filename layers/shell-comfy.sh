# Clean interactive prompt, color aliases, and history defaults
LAYER_DESC="Configure clean PS1 prompt, color ls/grep aliases, and shell defaults"

layer_guest_apply() {
  mkdir -p /etc/profile.d
  cat > /etc/profile.d/neko-comfy.sh <<'EOF'
export HISTSIZE=5000
export EDITOR="${EDITOR:-nano}"
PS1='[\u@\h \W]\$ '
alias ll='ls -lah --color=auto 2>/dev/null || ls -lah'
alias la='ls -A'
alias grep='grep --color=auto 2>/dev/null || grep'
EOF
  chmod 0644 /etc/profile.d/neko-comfy.sh
}
