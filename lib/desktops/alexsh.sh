#!/usr/bin/env bash
# ==============================================================================
# alexsh.sh — Instalador nativo, modular y parametrizado del perfil alexsh
#             (reemplaza install-alexsh.sh del repo viejo de workstation)
# ==============================================================================
# Toda la configuración (paquetes, repo, rama, 13 symlinks) vive en alexsh.json.
# ==============================================================================

set -euo pipefail

alexsh_default_manifest() {
  local assets_manifest="${WC_ASSETS_DIR%/}/etc/workstation-converge/alexsh.json"
  local etc_manifest
  etc_manifest="$(path_join "etc/workstation-converge/alexsh.json")"
  if [[ -f "$etc_manifest" ]]; then
    printf '%s\n' "$etc_manifest"
  else
    printf '%s\n' "$assets_manifest"
  fi
}

alexsh_load_manifest() {
  local manifest="${WC_ALEXSH_MANIFEST:-$(alexsh_default_manifest)}"
  if [[ ! -f "$manifest" ]]; then
    log_err "No se encontró el manifiesto de alexsh: ${manifest}"
    return 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    log_err "jq es obligatorio para leer ${manifest}"
    return 1
  fi
  if ! jq empty "$manifest" >/dev/null 2>&1; then
    log_err "Manifiesto de alexsh inválido (JSON malformado): ${manifest}"
    return 1
  fi

  WC_ALEXSH_MANIFEST="$manifest"
  WC_ALEXSH_USER="${WC_ONLY_USER:-$(jq -r '.defaults.user' "$manifest")}"
  WC_ALEXSH_REPO_DIR="$(jq -r '.defaults.repo_dir' "$manifest")"
  WC_ALEXSH_REPO_URL="$(jq -r '.defaults.repo_url' "$manifest")"
  WC_ALEXSH_BRANCH="$(jq -r '.defaults.branch' "$manifest")"
  WC_ALEXSH_UPSTREAM="$(jq -r '.defaults.upstream' "$manifest")"
}

alexsh_ensure_packages() {
  if ! is_real_system; then
    log_ok "Sandbox (--root): se omite verificación de paquetes pacman/AUR de alexsh."
    return 0
  fi
  if ! command -v pacman >/dev/null 2>&1; then
    log_warn "pacman no disponible; se omiten paquetes de alexsh."
    record_warn
    return 0
  fi

  local -a repo_pkgs=() missing_repo=() aur_pkgs=() missing_aur=()
  mapfile -t repo_pkgs < <(jq -r '.packages.repo[]?' "${WC_ALEXSH_MANIFEST}")
  local pkg
  for pkg in "${repo_pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    if ! pacman -Q "$pkg" >/dev/null 2>&1 && pacman -Si "$pkg" >/dev/null 2>&1; then
      missing_repo+=("$pkg")
    fi
  done

  if [[ ${#missing_repo[@]} -gt 0 ]]; then
    log_change "Instalar ${#missing_repo[@]} paquetes de repositorio para alexsh: ${missing_repo[*]}"
    record_change
    run_cmd pacman -S --needed --noconfirm "${missing_repo[@]}"
  else
    log_ok "Paquetes de repositorio de alexsh al día."
  fi

  mapfile -t aur_pkgs < <(jq -r '.packages.aur[]?' "${WC_ALEXSH_MANIFEST}")
  for pkg in "${aur_pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    local check_pkg="$pkg"
    [[ "$pkg" == "elio-bin" ]] && check_pkg="elio"
    pacman -Q "$check_pkg" >/dev/null 2>&1 || missing_aur+=("$pkg")
  done

  if [[ ${#missing_aur[@]} -gt 0 ]]; then
    if command -v yay >/dev/null 2>&1; then
      log_change "Instalar paquetes AUR de alexsh: ${missing_aur[*]}"
      record_change
      run_as_user "${WC_ADMIN_USER}" yay -S --needed --noconfirm "${missing_aur[@]}"
    else
      log_warn "yay no disponible; no se instalaron paquetes AUR: ${missing_aur[*]}"
      record_warn
    fi
  else
    log_ok "Paquetes AUR de alexsh al día."
  fi
}

alexsh_ensure_symlinks() {
  local target_home repo_abs
  if is_real_system; then
    target_home="$(resolve_user_home "${WC_ALEXSH_USER}")"
  else
    target_home="$(path_join "home/${WC_ALEXSH_USER}")"
  fi
  repo_abs="${target_home}/${WC_ALEXSH_REPO_DIR}"

  if is_real_system && [[ ! -d "$repo_abs" && "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    ensure_git_repo "${WC_ALEXSH_REPO_URL}" "$repo_abs" "${WC_ALEXSH_BRANCH}" "${WC_ALEXSH_UPSTREAM}" "${WC_ALEXSH_USER}" "${WC_SHARED_GROUP}"
  fi

  local -a pairs=()
  mapfile -t pairs < <(jq -r '.symlinks[]?' "${WC_ALEXSH_MANIFEST}")
  local pair src_rel dst_rel src_abs dst_abs drift=0
  for pair in "${pairs[@]}"; do
    [[ -n "$pair" ]] || continue
    src_rel="${pair%%:*}"
    dst_rel="${pair#*:}"
    src_abs="${repo_abs}/${src_rel}"
    dst_abs="${target_home}/${dst_rel}"

    if [[ -L "$dst_abs" && "$(readlink "$dst_abs" 2>/dev/null || true)" == "$src_abs" ]]; then
      continue
    fi
    drift=$((drift + 1))
    log_change "Enlazar ${dst_abs} -> ${src_abs}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      mkdir -p "$(dirname "$dst_abs")"
      if [[ -e "$dst_abs" && ! -L "$dst_abs" ]]; then
        rm -rf "$dst_abs"
      fi
      ln -sfn "$src_abs" "$dst_abs"
    fi
  done

  if (( drift == 0 )); then
    log_ok "Los ${#pairs[@]} symlinks de '${WC_ALEXSH_USER}' ya están convergidos."
  fi
}

alexsh_run() {
  echo ""
  log_info "=== Perfil alexsh (nativo) ==="
  alexsh_load_manifest
  log_info "Usuario: ${WC_ALEXSH_USER}, repo: ${WC_ALEXSH_REPO_DIR} (${WC_ALEXSH_BRANCH})"
  alexsh_ensure_packages
  alexsh_ensure_symlinks
}
