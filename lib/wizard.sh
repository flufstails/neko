#!/usr/bin/env bash

neko_prompt_line() {
  local prompt_text="$1"
  local default_val="${2:-}"
  local reply=""
  if [[ -n "$default_val" ]]; then
    printf '%s [%s]: ' "$prompt_text" "$default_val" >&2
  else
    printf '%s: ' "$prompt_text" >&2
  fi
  IFS= read -r reply || true
  if [[ -z "$reply" ]]; then
    printf '%s\n' "$default_val"
  else
    printf '%s\n' "$reply"
  fi
}

neko_prompt_yes_no() {
  local prompt_text="$1"
  local ans=""
  printf '%s [y/N]: ' "$prompt_text" >&2
  IFS= read -r ans || true
  case "$ans" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

neko_cmd_new() {
  printf '\n=== neko container wizard ===\n' >&2
  printf 'Available recipes:\n' >&2

  local recipes=()
  local idx=1 r path desc
  while IFS= read -r r; do
    [[ -n "$r" ]] || continue
    recipes+=("$r")
    path="$(neko_find_recipe "$r")"
    desc="$(
      RECIPE_DESC=""
      # shellcheck source=/dev/null
      source "$path"
      printf '%s' "${RECIPE_DESC:-}"
    )"
    printf '  %d) %-12s %s\n' "$idx" "$r" "$desc" >&2
    idx=$((idx + 1))
  done < <(neko_list_recipe_ids)
  printf '  (or type a custom URL or local .tar.* path)\n\n' >&2

  local choice target=""
  choice="$(neko_prompt_line "Select distro number, recipe name, or archive path" "1")"
  if [[ "$choice" =~ ^[0-9]+$ ]] && [[ "$choice" -ge 1 && "$choice" -le "${#recipes[@]}" ]]; then
    target="${recipes[$((choice - 1))]}"
  else
    target="$choice"
  fi

  local default_name
  if [[ -f "$target" || "$target" =~ ^https?:// || "$target" =~ ^file:// ]]; then
    default_name="$(neko_derive_name_from_target "$target")"
  else
    default_name="$target"
  fi

  local inst_name user_name extra_layers
  inst_name="$(neko_prompt_line "Instance name" "$default_name")"
  user_name="$(neko_prompt_line "Default non-root username (leave empty for root)" "")"

  local use_sdcard=0 use_x11=0
  if neko_prompt_yes_no "Mount /sdcard inside container (/mnt/sdcard)?"; then
    use_sdcard=1
  fi
  if neko_prompt_yes_no "Enable Termux:X11 + PulseAudio wiring?"; then
    use_x11=1
  fi

  extra_layers="$(neko_prompt_line "Optional layers (comma-separated: core-cli,dev-base,shell-comfy)" "")"

  local args=("$target" --name "$inst_name")
  [[ -n "$user_name" ]] && args+=(--user "$user_name")
  [[ "$use_sdcard" -eq 1 ]] && args+=(--sdcard)
  [[ "$use_x11" -eq 1 ]] && args+=(--x11)
  [[ -n "$extra_layers" ]] && args+=(--layer "$extra_layers")

  neko_cmd_install "${args[@]}"
}
