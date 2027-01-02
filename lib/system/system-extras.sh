#!/usr/bin/env bash
# ==============================================================================
# system/system-extras.sh — Extras de sistema (environment.d, hosts, gitconfig,
#                           política SDDM/greetd, purga grok-cli, timers,
#                           servicios docker/tailscaled, grupos y /.Trash-<uid>)
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_EXTRAS_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_EXTRAS_LOADED=1

_sysex_pacman() {
  if [[ -n "${WC_PACMAN_BIN:-}" ]]; then
    "$WC_PACMAN_BIN" "$@"
  else
    pacman "$@"
  fi
}

_sysex_systemctl() {
  if [[ -n "${WC_SYSTEMCTL_BIN:-}" ]]; then
    "$WC_SYSTEMCTL_BIN" "$@"
  else
    systemctl "$@"
  fi
}

_sysex_write_file() {
  local dst="$1" mode="$2" content="$3"
  local tmp=""
  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-sysex.XXXXXX")"
  printf '%s\n' "$content" > "$tmp"

  if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then
    rm -f "$tmp"
    return 0
  fi

  log_change "Actualizar ${dst}"
  record_change
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    install -Dm"$mode" "$tmp" "$dst"
  fi
  rm -f "$tmp"
}

system_extras_environment_d() {
  local browser_bin="google-chrome-stable"
  _sysex_write_file "$(path_join "etc/environment.d/10-default-browser.conf")" 644 \
    "BROWSER=${browser_bin}"
  _sysex_write_file "$(path_join "etc/environment.d/99-t3code.conf")" 644 \
    $'T3CODE_TELEMETRY_ENABLED=false\nT3CODE_OTEL_SDK_DISABLED=true'
}

system_extras_t3code_hosts() {
  local hosts="" line="0.0.0.0 ingest.t3.codes" tmp=""
  hosts="$(path_join "etc/hosts")"

  if [[ -f "$hosts" ]] && grep -Fxq "$line" "$hosts"; then
    log_ok "${hosts} ya bloquea ingest.t3.codes."
    return 0
  fi

  log_change "Bloquear ingest.t3.codes en ${hosts}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-hosts.XXXXXX")"
  if [[ -f "$hosts" ]]; then
    cat "$hosts" > "$tmp"
  fi
  printf '%s\n' "$line" >> "$tmp"
  if ! install -Dm644 "$tmp" "$hosts" 2>/dev/null; then
    cat "$tmp" > "$hosts"
  fi
  rm -f "$tmp"
}

system_extras_gitconfig_safe_dirs() {
  local cfg="" dir="" existing=""
  local -a needed=(
    "/z" "/z/*"
    "/zt" "/zt/*"
    "/z-drive" "/z-drive/*"
    "/z-home-repos" "/z-home-repos/*"
  )
  local -a missing=()

  cfg="$(path_join "etc/gitconfig")"
  command -v git >/dev/null 2>&1 || return 0

  existing="$(git config --file "$cfg" --get-all safe.directory 2>/dev/null || true)"
  for dir in "${needed[@]}"; do
    if ! grep -Fxq "$dir" <<< "$existing"; then
      missing+=("$dir")
    fi
  done

  if (( ${#missing[@]} == 0 )); then
    log_ok "${cfg} ya declara safe.directory compartidos."
    return 0
  fi

  log_change "Agregar ${#missing[@]} safe.directory en ${cfg}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  install -d -m 755 "${cfg%/*}"
  for dir in "${missing[@]}"; do
    git config --file "$cfg" --add safe.directory "$dir"
  done
}

system_extras_display_manager_sddm() {
  local greetd_state="" sddm_state="" dm="" state="" changed=0

  if ! is_real_system && [[ -z "${WC_SYSTEMCTL_BIN:-}" ]]; then
    return 0
  fi
  if [[ -z "${WC_SYSTEMCTL_BIN:-}" ]] && ! command -v systemctl >/dev/null 2>&1; then
    return 0
  fi
  if [[ -z "${WC_PACMAN_BIN:-}" ]] && ! command -v pacman >/dev/null 2>&1; then
    return 0
  fi
  if ! _sysex_pacman -Qq sddm >/dev/null 2>&1; then
    return 0
  fi

  greetd_state="$(_sysex_systemctl is-enabled greetd 2>/dev/null || true)"
  sddm_state="$(_sysex_systemctl is-enabled sddm 2>/dev/null || true)"

  if [[ "$greetd_state" != "masked" ]]; then
    log_change "Enmascarar greetd (${greetd_state:-unmasked} -> masked)"
    record_change
    changed=1
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _sysex_systemctl mask greetd
    fi
  fi

  for dm in gdm lightdm ly greetd; do
    state="$(_sysex_systemctl is-enabled "$dm" 2>/dev/null || true)"
    if [[ "$state" == "enabled" || "$state" == "enabled-runtime" ]]; then
      log_change "Deshabilitar display manager competidor ${dm}"
      record_change
      changed=1
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        _sysex_systemctl disable "$dm" || true
      fi
    fi
  done

  if [[ "$sddm_state" != "enabled" ]]; then
    log_change "Habilitar SDDM como display manager"
    record_change
    changed=1
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _sysex_systemctl enable --force sddm
    fi
  fi

  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  if (( changed == 1 )); then
    _sysex_systemctl daemon-reload 2>/dev/null || true
  fi

  greetd_state="$(_sysex_systemctl is-enabled greetd 2>/dev/null || true)"
  sddm_state="$(_sysex_systemctl is-enabled sddm 2>/dev/null || true)"
  if [[ "$greetd_state" != "masked" || "$sddm_state" != "enabled" ]]; then
    log_err "Política SDDM/greetd no convergió (sddm=${sddm_state} greetd=${greetd_state})."
    return 1
  fi
  log_ok "Display manager: sddm habilitado, greetd enmascarado."
}

system_extras_purge_grok_cli() {
  if [[ -z "${WC_PACMAN_BIN:-}" ]] && ! command -v pacman >/dev/null 2>&1; then
    return 0
  fi
  if ! _sysex_pacman -Qi grok-cli >/dev/null 2>&1; then
    log_ok "grok-cli de omarchy no está instalado."
    return 0
  fi
  log_change "Desinstalar grok-cli de omarchy"
  record_change
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    _sysex_pacman -Rns --noconfirm grok-cli
  fi
}

system_extras_timers_and_services() {
  local unit="" list_out="" enabled="" active=""
  local -a timers=(
    omarchy-personal-update.timer
    rf-gsr-block.timer
    rf-night-shutdown.timer
    rf-night-guard.timer
    rf-night-warn15.timer
    rf-night-warn5.timer
  )
  local -a services=(docker.service tailscaled.service)

  if ! is_real_system && [[ -z "${WC_SYSTEMCTL_BIN:-}" ]]; then
    return 0
  fi
  if [[ -z "${WC_SYSTEMCTL_BIN:-}" ]] && ! command -v systemctl >/dev/null 2>&1; then
    return 0
  fi

  list_out="$(_sysex_systemctl list-unit-files rf-night-shutdown.service --no-legend 2>/dev/null || true)"
  if [[ "$list_out" == rf-night-shutdown.service* ]]; then
    if ! _sysex_systemctl is-enabled --quiet rf-night-shutdown.service 2>/dev/null; then
      log_change "Habilitar rf-night-shutdown.service (boot)"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        _sysex_systemctl enable rf-night-shutdown.service
      fi
    fi
  fi

  for unit in "${timers[@]}"; do
    list_out="$(_sysex_systemctl list-unit-files "$unit" --no-legend 2>/dev/null || true)"
    [[ "$list_out" == "${unit}"* ]] || continue
    if _sysex_systemctl is-enabled --quiet "$unit" 2>/dev/null &&
      _sysex_systemctl is-active --quiet "$unit" 2>/dev/null; then
      continue
    fi
    log_change "Habilitar e iniciar ${unit}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _sysex_systemctl enable --now "$unit"
    fi
  done

  for unit in "${services[@]}"; do
    list_out="$(_sysex_systemctl list-unit-files "$unit" --no-legend 2>/dev/null || true)"
    [[ "$list_out" == "${unit}"* ]] || continue
    enabled="$(_sysex_systemctl is-enabled "$unit" 2>/dev/null || true)"
    active="$(_sysex_systemctl is-active "$unit" 2>/dev/null || true)"
    if [[ "$enabled" == "enabled" && "$active" == "active" ]]; then
      log_ok "${unit} ya está habilitado y activo."
      continue
    fi
    log_change "Habilitar e iniciar ${unit}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _sysex_systemctl enable --now "$unit"
    fi
  done
}

system_extras_user_groups() {
  local user="" grp=""
  local -a users=()
  local -a groups=(docker adbusers)

  if ! is_real_system && [[ -z "${WC_USERMOD_BIN:-}" ]]; then
    return 0
  fi

  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t users < <(profiles_list_users base)
  else
    split_words "${WC_USERS_RAW:-}" users
  fi

  for grp in "${groups[@]}"; do
    if [[ -z "${WC_USERMOD_BIN:-}" ]] && ! getent group "$grp" >/dev/null 2>&1; then
      continue
    fi
    for user in "${users[@]}"; do
      [[ -n "$user" ]] || continue
      if [[ -z "${WC_USERMOD_BIN:-}" ]]; then
        id "$user" >/dev/null 2>&1 || continue
        if [[ " $(id -nG "$user") " == *" ${grp} "* ]]; then
          continue
        fi
      fi
      log_change "Agregar ${user} al grupo ${grp}"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        if [[ -n "${WC_USERMOD_BIN:-}" ]]; then
          "$WC_USERMOD_BIN" -aG "$grp" "$user"
        else
          usermod -aG "$grp" "$user"
        fi
      fi
    done
  done
}

system_extras_xdg_trash() {
  local user="" uid="" gid="" trash="" d="" ok=1
  local -a users=()

  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t users < <(profiles_list_users enabled)
  else
    split_words "${WC_USERS_RAW:-}" users
  fi

  for user in "${users[@]}"; do
    [[ -n "$user" ]] || continue
    id -u "$user" >/dev/null 2>&1 || continue
    uid="$(id -u "$user")"
    gid="$(id -gn "$user")"
    trash="$(path_join ".Trash-${uid}")"
    ok=1
    for d in "$trash" "$trash/files" "$trash/info"; do
      if [[ ! -d "$d" || "$(stat -c %a "$d" 2>/dev/null || true)" != "700" ]]; then
        ok=0
      fi
    done
    if (( ok == 1 )); then
      if ! is_real_system && [[ $EUID -ne 0 ]]; then
        continue
      fi
      if [[ "$(stat -c %u "$trash" 2>/dev/null || true)" == "$uid" ]]; then
        continue
      fi
    fi
    log_change "Asegurar papelera XDG ${trash} para ${user}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      if ! is_real_system && [[ $EUID -ne 0 ]]; then
        install -d -m 700 "$trash" "$trash/files" "$trash/info"
      else
        install -d -m 700 -o "$uid" -g "$gid" "$trash" "$trash/files" "$trash/info"
      fi
    fi
  done
}

system_extras_converge() {
  echo ""
  log_info "=== [Sistema] Extras de sistema (environment.d, hosts, gitconfig, SDDM, servicios, Trash) ==="
  system_extras_environment_d
  system_extras_t3code_hosts
  system_extras_gitconfig_safe_dirs
  system_extras_display_manager_sddm
  system_extras_purge_grok_cli
  system_extras_timers_and_services
  system_extras_user_groups
  system_extras_xdg_trash
}
