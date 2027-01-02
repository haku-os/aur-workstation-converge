#!/usr/bin/env bash
# ==============================================================================
# system/keyring.sh — Keyring GPG de pacman para [haku-arch]
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_KEYRING_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_KEYRING_LOADED=1

_keyring_pacman_key() {
  if [[ -n "${WC_PACMAN_KEY_BIN:-}" ]]; then
    "$WC_PACMAN_KEY_BIN" "$@"
  else
    pacman-key "$@"
  fi
}

_keyring_gpg() {
  if [[ -n "${WC_GPG_BIN:-}" ]]; then
    "$WC_GPG_BIN" "$@"
  else
    gpg "$@"
  fi
}

_keyring_file_fingerprint() {
  local key_file="$1"
  _keyring_gpg --show-keys --with-colons --with-fingerprint "$key_file" 2>/dev/null |
    awk -F: '/^fpr:/{print $10; exit}' || true
}

_keyring_resolve_source() {
  local fingerprint="$1"
  local vendored_rel="$2"
  local key_url="$3"
  local candidate="" tmp_key=""

  if [[ -n "${WC_HAKU_ROOT_RESOLVED:-}" && -n "$vendored_rel" ]]; then
    candidate="${WC_HAKU_ROOT_RESOLVED}/${vendored_rel}"
    if [[ -f "$candidate" && "$(_keyring_file_fingerprint "$candidate")" == "$fingerprint" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  if [[ -n "${WC_DEFAULT_KEYS_DIR:-}" ]]; then
    candidate="${WC_DEFAULT_KEYS_DIR}/haku-arch.pub.asc"
    if [[ -f "$candidate" && "$(_keyring_file_fingerprint "$candidate")" == "$fingerprint" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  if ! command -v curl >/dev/null 2>&1; then
    log_err "curl es requerido para descargar la clave GPG desde ${key_url}."
    return 1
  fi

  tmp_key="$(mktemp "${TMPDIR:-/tmp}/haku-arch-key.XXXXXX.asc")"
  curl -fsSL "$key_url" -o "$tmp_key"
  local got_fpr=""
  got_fpr="$(_keyring_file_fingerprint "$tmp_key")"
  if [[ "$got_fpr" != "$fingerprint" ]]; then
    rm -f "$tmp_key"
    log_err "Huella GPG inválida en ${key_url}: ${got_fpr:-vacía} (esperada: ${fingerprint})."
    return 1
  fi
  printf '%s\n' "$tmp_key"
}

system_keyring_ensure_active() {
  local key_id="" fingerprint="" key_url="" vendored=""
  key_id="$(_pacman_repo_json_get '.signing_key.key_id' 'E954119B629B58F6')"
  fingerprint="$(_pacman_repo_json_get '.signing_key.fingerprint' '14EDEAC8B295BB30CA6249A9E954119B629B58F6')"
  key_url="$(_pacman_repo_json_get '.signing_key.key_url' 'https://haku-os.github.io/haku-arch/keys/haku-arch.pub.asc')"
  vendored="$(_pacman_repo_json_get '.signing_key.vendored' 'assets/keys/haku-arch.pub.asc')"

  if [[ -z "${WC_PACMAN_KEY_BIN:-}" ]] && ! command -v pacman-key >/dev/null 2>&1; then
    log_warn "pacman-key no disponible; se omite convergencia de keyring."
    record_warn
    return 0
  fi
  if [[ -z "${WC_GPG_BIN:-}" ]] && ! command -v gpg >/dev/null 2>&1; then
    log_warn "gpg no disponible; se omite convergencia de keyring."
    record_warn
    return 0
  fi

  local listed=""
  listed="$(_keyring_pacman_key --finger "$key_id" 2>/dev/null || true)"
  if [[ -n "$listed" ]]; then
    local normalized="${listed// /}"
    if [[ "$normalized" == *"$fingerprint"* ]]; then
      log_ok "Clave GPG activa (${key_id}) ya está confiada con huella exacta."
      return 0
    fi
    log_err "La clave GPG ${key_id} existe en el llavero con una huella inesperada (esperada: ${fingerprint})."
    return 1
  fi

  log_change "Importar y firmar localmente clave GPG ${key_id} (${fingerprint})"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  local key_src=""
  key_src="$(_keyring_resolve_source "$fingerprint" "$vendored" "$key_url")"
  if [[ -z "$key_src" || ! -f "$key_src" ]]; then
    log_err "No se pudo resolver archivo de clave GPG para ${key_id}."
    return 1
  fi

  _keyring_pacman_key --add "$key_src"
  _keyring_pacman_key --lsign-key "$fingerprint"
  if [[ "$key_src" == "${TMPDIR:-/tmp}/haku-arch-key."* ]]; then
    rm -f "$key_src"
  fi
}

system_keyring_remove_retired() {
  local old_id="" old_fpr=""
  old_id="$(_pacman_repo_json_get '.retired_key.key_id' '76AFFCC217DB9FC4')"
  old_fpr="$(_pacman_repo_json_get '.retired_key.fingerprint' 'CD92AB07B1D24DC9A74EB60E76AFFCC217DB9FC4')"

  if [[ -z "${WC_PACMAN_KEY_BIN:-}" ]] && ! command -v pacman-key >/dev/null 2>&1; then
    return 0
  fi

  if _keyring_pacman_key --list-keys "$old_fpr" >/dev/null 2>&1; then
    log_change "Eliminar clave GPG retirada (${old_id})"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _keyring_pacman_key --delete "$old_fpr"
    fi
  else
    log_ok "Clave GPG retirada (${old_id}) no está en el llavero."
  fi
}

system_keyring_permissions() {
  local gpgdir=""
  gpgdir="$(path_join "etc/pacman.d/gnupg")"
  if is_real_system && [[ -d "$gpgdir" ]]; then
    if [[ "$(stat -c '%a:%G' "$gpgdir" 2>/dev/null || true)" != "750:${WC_SHARED_GROUP}" ]]; then
      log_change "Permitir lectura del keyring público de pacman al grupo ${WC_SHARED_GROUP}"
      record_change
      run_cmd chgrp "${WC_SHARED_GROUP}" "$gpgdir"
      run_cmd chmod 750 "$gpgdir"
      local gf=""
      for gf in pubring.gpg trustdb.gpg tofu.db gpg.conf gpg-agent.conf; do
        if [[ -f "${gpgdir}/${gf}" ]]; then
          run_cmd chgrp "${WC_SHARED_GROUP}" "${gpgdir}/${gf}"
          run_cmd chmod 640 "${gpgdir}/${gf}"
        fi
      done
    else
      log_ok "Keyring público de pacman ya legible por ${WC_SHARED_GROUP}."
    fi
  fi
}

system_keyring_converge() {
  echo ""
  log_info "=== [Sistema] Keyring GPG de pacman ==="
  system_keyring_ensure_active
  system_keyring_remove_retired
  system_keyring_permissions
}
