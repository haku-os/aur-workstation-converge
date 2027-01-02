#!/usr/bin/env bash
# ==============================================================================
# system/network.sh — Preferencia IPv4 (/etc/gai.conf) y repo [linuxmobile]
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_NETWORK_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_NETWORK_LOADED=1

WC_PACMAN_CONFIG_CHANGED="${WC_PACMAN_CONFIG_CHANGED:-false}"

_sys_write_atomic() {
  local dst="$1"
  local mode="$2"
  local content="$3"
  local tmp=""

  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-atomic.XXXXXX")"
  printf '%s\n' "$content" > "$tmp"

  if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then
    rm -f "$tmp"
    return 1
  fi

  log_change "Actualizar ${dst}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    rm -f "$tmp"
    return 0
  fi

  install -Dm"$mode" "$tmp" "$dst"
  rm -f "$tmp"
  return 0
}

system_network_ipv4_prefer() {
  local conf="" line="" pattern="" tmp=""
  conf="$(path_join "etc/gai.conf")"
  line='precedence ::ffff:0:0/96  100'
  pattern='^[[:space:]]*precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100([[:space:]]|$)'

  if [[ -f "$conf" ]] && grep -Eq "$pattern" "$conf"; then
    log_ok "${conf} ya prefiere IPv4."
    return 0
  fi

  log_change "Activar preferencia IPv4 en ${conf}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-gai.XXXXXX")"
  if [[ -f "$conf" ]]; then
    cat "$conf" > "$tmp"
  fi
  printf '%s\n' "$line" >> "$tmp"
  install -Dm644 "$tmp" "$conf"
  rm -f "$tmp"
}

system_network_linuxmobile_repo() {
  local conf="" mirror="" server="" tmp=""
  conf="$(path_join "etc/pacman.conf")"
  mirror="$(path_join "etc/pacman.d/linuxmobile-mirrorlist")"
  server='Server = https://github.com/linuxmobile/linuxmobile-PKGBUILD/releases/download/repo'

  if _sys_write_atomic "$mirror" 644 "$server"; then
    WC_PACMAN_CONFIG_CHANGED=true
  else
    log_ok "${mirror} ya está actualizado."
  fi

  if [[ ! -f "$conf" ]]; then
    log_ok "${conf} ausente; omitiendo sección [linuxmobile]."
    return 0
  fi

  if grep -Eq '^[[:space:]]*\[linuxmobile\][[:space:]]*$' "$conf"; then
    log_ok "[linuxmobile] ya está declarado en ${conf}."
    return 0
  fi

  log_change "Agregar sección [linuxmobile] en ${conf}"
  record_change
  WC_PACMAN_CONFIG_CHANGED=true
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-pacman-lm.XXXXXX")"
  cat "$conf" > "$tmp"
  printf '\n[linuxmobile]\nSigLevel = Optional DatabaseOptional\nInclude = /etc/pacman.d/linuxmobile-mirrorlist\n' >> "$tmp"
  install -Dm644 "$tmp" "$conf"
  rm -f "$tmp"
}

system_network_converge() {
  echo ""
  log_info "=== [Sistema] Red (IPv4) y repositorio [linuxmobile] ==="
  system_network_ipv4_prefer
  system_network_linuxmobile_repo
}
