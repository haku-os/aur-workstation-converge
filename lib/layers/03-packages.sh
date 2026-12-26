#!/usr/bin/env bash
# ==============================================================================
# 03-packages.sh — Capa 03: paquetes, toolchain y delegación google-dev-setup
# ==============================================================================
# No hardcodea listas de paquetes: consume --packages-file (SSoT de chezmoi).
# Delega Java 21, adbusers y Android SDK en google-dev-setup (aur-google-dev).
# ==============================================================================

set -euo pipefail

step_03_bootstrap_pkgs() {
  local -a bootstrap=()
  split_words "${WC_BOOTSTRAP_PKGS_RAW}" bootstrap
  [[ ${#bootstrap[@]} -gt 0 ]] || return 0

  command -v pacman >/dev/null 2>&1 || {
    log_warn "pacman no disponible; se omite bootstrap de paquetes."
    record_warn
    return 0
  }

  local -a missing=()
  local pkg
  for pkg in "${bootstrap[@]}"; do
    pkg_installed "$pkg" || missing+=("$pkg")
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    log_change "Instalar paquetes bootstrap: ${missing[*]}"
    record_change
    run_cmd pacman -S --needed --noconfirm "${missing[@]}"
  else
    log_ok "Paquetes bootstrap instalados (${bootstrap[*]})."
  fi
}

step_03_pacman_packages() {
  if [[ -z "${WC_PACKAGES_FILE}" ]]; then
    log_ok "Sin --packages-file especificado; se omite sincronización declarativa de paquetes."
    return 0
  fi
  if [[ ! -f "${WC_PACKAGES_FILE}" ]]; then
    log_warn "No existe --packages-file: ${WC_PACKAGES_FILE}"
    record_warn
    return 0
  fi
  command -v jq >/dev/null 2>&1 || {
    log_warn "jq no disponible; no se puede leer ${WC_PACKAGES_FILE}"
    record_warn
    return 0
  }
  command -v pacman >/dev/null 2>&1 || return 0

  # Conflicto conocido: folio colisiona con nautilus en FileManager1.service
  if pacman -Qq folio >/dev/null 2>&1; then
    log_change "Retirar 'folio' (colisiona con nautilus por FileManager1.service)"
    record_change
    run_cmd pacman -R --noconfirm folio
  fi

  local -a declared=() missing=()
  mapfile -t declared < <(jq -r '(.packages.personal // [])[], (.packages.official // [])[]' "${WC_PACKAGES_FILE}")

  local pkg
  for pkg in "${declared[@]}"; do
    [[ -n "$pkg" ]] || continue
    [[ "$pkg" == "ravn-webapps" && -n "${WC_MIN_WEBAPPS_VERSION}" ]] && continue
    if ! pkg_installed "${pkg##*/}"; then
      if pacman -Si "$pkg" >/dev/null 2>&1; then
        missing+=("$pkg")
      fi
    fi
  done

  if pacman -Qu herdr >/dev/null 2>&1; then
    missing+=("herdr")
  fi

  if [[ ${#missing[@]} -gt 0 ]]; then
    log_change "Instalar ${#missing[@]} paquetes vía pacman: ${missing[*]}"
    record_change
    run_cmd pacman -S --needed --noconfirm "${missing[@]}"
  else
    log_ok "Paquetes oficiales y personales al día según ${WC_PACKAGES_FILE}."
  fi
}

step_03_webapps() {
  [[ -n "${WC_MIN_WEBAPPS_VERSION}" ]] || return 0
  command -v pacman >/dev/null 2>&1 || return 0
  command -v vercmp >/dev/null 2>&1 || return 0

  local repo_ver installed_ver
  repo_ver="$(pacman -Si ravn-webapps 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}' || true)"
  installed_ver="$(pacman -Q ravn-webapps 2>/dev/null | awk '{print $2}' || true)"

  if [[ -n "$repo_ver" ]] && (( $(vercmp "$repo_ver" "${WC_MIN_WEBAPPS_VERSION}") >= 0 )); then
    if [[ -z "$installed_ver" ]] || (( $(vercmp "$installed_ver" "$repo_ver") < 0 )); then
      log_change "Instalar/actualizar ravn-webapps -> ${repo_ver}"
      record_change
      run_cmd pacman -S --needed --noconfirm ravn-webapps
    elif pacman -Qlq ravn-webapps 2>/dev/null | grep -q '/netflix\.png$'; then
      log_change "Reinstalar ravn-webapps ${repo_ver} sin colisión de iconos"
      record_change
      run_cmd pacman -S --noconfirm ravn-webapps
    else
      log_ok "ravn-webapps ${installed_ver} al día."
    fi
  elif [[ -n "${WC_WEBAPPS_PKGBUILD_DIR}" && -f "${WC_WEBAPPS_PKGBUILD_DIR}/PKGBUILD" ]]; then
    if ! pacman -Qq ravn-webapps >/dev/null 2>&1 || pacman -Qlq ravn-webapps 2>/dev/null | grep -q '/netflix\.png$'; then
      log_change "Compilar ravn-webapps desde fallback ${WC_WEBAPPS_PKGBUILD_DIR}"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        local tmp_dir
        tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ravn-webapps-pkg.XXXXXX")"
        cp "${WC_WEBAPPS_PKGBUILD_DIR}/PKGBUILD" "$tmp_dir/PKGBUILD"
        chown -R "${WC_ADMIN_USER}:$(id -gn "${WC_ADMIN_USER}")" "$tmp_dir"
        run_as_user "${WC_ADMIN_USER}" bash -c "cd $(printf '%q' "$tmp_dir") && makepkg -f --noconfirm"
        pacman -U --noconfirm "$tmp_dir"/ravn-webapps-*.pkg.tar.zst
        rm -rf "$tmp_dir"
      fi
    fi
  fi
}

step_03_keyring_and_aur() {
  local gpgdir
  gpgdir="$(path_join "etc/pacman.d/gnupg")"
  if is_real_system && [[ -d "$gpgdir" ]]; then
    if [[ "$(stat -c '%a:%G' "$gpgdir" 2>/dev/null || true)" != "750:${WC_SHARED_GROUP}" ]]; then
      log_change "Permitir lectura del keyring público de pacman al grupo ${WC_SHARED_GROUP}"
      record_change
      run_cmd chgrp "${WC_SHARED_GROUP}" "$gpgdir"
      run_cmd chmod 750 "$gpgdir"
      local gf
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

  [[ -n "${WC_PACKAGES_FILE}" && -f "${WC_PACKAGES_FILE}" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  command -v pacman >/dev/null 2>&1 || return 0

  local -a aur_pkgs=() missing_aur=()
  mapfile -t aur_pkgs < <(jq -r '(.packages.aur // [])[]' "${WC_PACKAGES_FILE}")

  local apkg
  for apkg in "${aur_pkgs[@]}"; do
    [[ -n "$apkg" ]] || continue
    case "$apkg" in
      mpvpaper|mpvpaper-git) pacman -Q mpvpaper >/dev/null 2>&1 && continue ;;
      quickshell|quickshell-git) pacman -Q quickshell >/dev/null 2>&1 && continue ;;
      elio|elio-bin) pacman -Q elio >/dev/null 2>&1 && continue ;;
    esac
    pacman -Q "$apkg" >/dev/null 2>&1 || missing_aur+=("$apkg")
  done

  if [[ ${#missing_aur[@]} -gt 0 ]] && command -v yay >/dev/null 2>&1; then
    log_change "Instalar ${#missing_aur[@]} paquetes AUR como '${WC_ADMIN_USER}': ${missing_aur[*]}"
    record_change
    run_as_user "${WC_ADMIN_USER}" yay -S --needed --noconfirm "${missing_aur[@]}" || true
  else
    log_ok "Paquetes AUR requeridos al día."
  fi
}

step_03_google_dev() {
  if command -v google-dev-setup >/dev/null 2>&1; then
    local -a gd_args=(--root "${WC_ROOT}")
    [[ "${WC_CHECK_ONLY}" == true || "${WC_DRY_RUN}" == true ]] && gd_args+=(--check)
    log_info "Delegando Java/adbusers/Android SDK a google-dev-setup ${gd_args[*]}"
    google-dev-setup "${gd_args[@]}" || {
      log_warn "google-dev-setup devolvió advertencias o error."
      record_warn
    }
  else
    log_warn "google-dev-setup no disponible en PATH (paquete google-dev)."
    record_warn
  fi
}

step_03_env_wrappers() {
  install_managed_file "/etc/environment.d/10-android.conf" "0644" "root:root"
  install_managed_file "/etc/profile.d/android.sh" "0755" "root:root"
  install_managed_file "/etc/fish/conf.d/android.fish" "0644" "root:root"
  install_managed_file "/usr/local/bin/fork-docs" "0755" "root:root"
  install_managed_file "/usr/local/bin/google-chrome" "0755" "root:root"
}

layer_03_run() {
  echo ""
  log_info "=== [Capa 03] Paquetes, toolchain y Android ==="
  step_03_bootstrap_pkgs
  step_03_pacman_packages
  step_03_webapps
  step_03_keyring_and_aur
  step_03_env_wrappers
  step_03_google_dev
}
