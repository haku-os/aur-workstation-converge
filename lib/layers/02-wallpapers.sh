#!/usr/bin/env bash
# ==============================================================================
# 02-wallpapers.sh — Capa 02: fondos y repositorios compartidos
# ==============================================================================
# No duplica aur-shared_dir (directorios/ACLs/watchers) ni aur-synchub
# (rclone/sync-*). Solo verifica su presencia y gestiona repos/fondos por
# parámetros explícitos.
# ==============================================================================

set -euo pipefail

step_02_check_delegated_duos() {
  local tool
  for tool in shared_dir synchub; do
    if command -v "$tool" >/dev/null 2>&1; then
      log_ok "Dúo externo disponible: ${tool}"
    else
      log_warn "Dúo externo no instalado en PATH: ${tool} (no se duplica aquí)."
      record_warn
    fi
  done
}

step_02_git_repos() {
  if [[ -n "${WC_DOTFILES_DIR}" && -n "${WC_DOTFILES_REPO}" ]]; then
    ensure_git_repo "${WC_DOTFILES_REPO}" "$(path_join "${WC_DOTFILES_DIR}")" "${WC_DOTFILES_BRANCH}" "" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}"
  fi

  if [[ -n "${WC_WALLPAPERS_DIR}" && -n "${WC_WALLPAPERS_REPO}" ]]; then
    ensure_git_repo "${WC_WALLPAPERS_REPO}" "$(path_join "${WC_WALLPAPERS_DIR}")" "${WC_WALLPAPERS_BRANCH}" "" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}"
  fi
}

step_02_backgrounds() {
  local -a urls=()
  split_words "${WC_BACKGROUND_URLS_RAW}" urls
  if [[ ${#urls[@]} -eq 0 ]]; then
    log_ok "Sin fondos globales especificados (--background-urls)."
    return 0
  fi

  local bg_dir
  bg_dir="$(path_join "usr/share/backgrounds")"
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    mkdir -p "$bg_dir"
  fi

  local url fname dst
  for url in "${urls[@]}"; do
    fname="$(basename "${url%%\?*}")"
    dst="${bg_dir}/${fname}"
    if [[ -f "$dst" ]]; then
      log_ok "Fondo global presente: ${dst}"
      continue
    fi
    log_change "Descargar fondo global: ${url} -> ${dst}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$dst" "$url" || {
          log_warn "No se pudo descargar ${url}"
          record_warn
        }
      else
        log_warn "curl no disponible; no se pudo descargar ${url}"
        record_warn
      fi
    fi
  done
}

layer_02_run() {
  echo ""
  log_info "=== [Capa 02] Fondos y repositorios compartidos ==="
  step_02_check_delegated_duos
  step_02_git_repos
  step_02_backgrounds
}
