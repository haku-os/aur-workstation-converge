#!/usr/bin/env bash
# ==============================================================================
# system/packages.sh — Reconciliador declarativo de paquetes (packages.json)
# ==============================================================================
# Instala paquetes oficiales, personales ([haku-arch]) y AUR de forma 100%
# idempotente: segunda corrida consecutiva realiza 0 reinstalaciones.
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_PACKAGES_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_PACKAGES_LOADED=1

_syspkg_pacman() {
  if [[ -n "${WC_PACMAN_BIN:-}" ]]; then
    "$WC_PACMAN_BIN" "$@"
  else
    pacman "$@"
  fi
}

_syspkg_yay() {
  if [[ -n "${WC_YAY_BIN:-}" ]]; then
    "$WC_YAY_BIN" "$@"
  else
    run_as_user "${WC_ADMIN_USER}" yay "$@"
  fi
}

_syspkg_java() {
  if [[ -n "${WC_JAVA_BIN:-}" ]]; then
    "$WC_JAVA_BIN" "$@"
  else
    archlinux-java "$@"
  fi
}

_syspkg_installed() {
  _syspkg_pacman -Qi "${1##*/}" >/dev/null 2>&1
}

system_packages_reconcile_pacman() {
  local manifest="$1"
  local pkg=""
  local -a missing=()

  # Conflicto conocido: folio colisiona con nautilus por FileManager1.service
  if _syspkg_pacman -Qq folio >/dev/null 2>&1; then
    log_change "Retirar 'folio' (colisiona con nautilus por FileManager1.service)"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      _syspkg_pacman -R --noconfirm folio
    fi
  fi

  local -A seen_pkg=()
  local -a declared_pkgs=()
  if [[ -n "${WC_STORAGE_JSON:-}" ]]; then
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && declared_pkgs+=("$pkg"); done < <(jq -r '(.base_packages // [])[]' <<< "$WC_STORAGE_JSON")
  fi
  if [[ -n "${WC_BOOTSTRAP_JSON:-}" ]]; then
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && declared_pkgs+=("$pkg"); done < <(jq -r '(.prereq_packages // [])[], (.tools // [])[].package // empty' <<< "$WC_BOOTSTRAP_JSON")
  fi
  if [[ -n "${WC_DUOS_JSON:-}" ]]; then
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && declared_pkgs+=("$pkg"); done < <(jq -r '.[]?.name // empty' <<< "$WC_DUOS_JSON")
  fi
  if [[ -n "$manifest" && -f "$manifest" ]]; then
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && declared_pkgs+=("$pkg"); done < <(jq -r '(.packages.official // [])[], (.packages.personal // [])[]' "$manifest")
  fi

  for pkg in "${declared_pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    [[ -z "${seen_pkg["$pkg"]:-}" ]] || continue
    seen_pkg["$pkg"]=1
    if ! _syspkg_installed "$pkg"; then
      if _syspkg_pacman -Si "$pkg" >/dev/null 2>&1; then
        missing+=("$pkg")
      else
        log_err "Paquete declarado '${pkg}' no está instalado y pacman -Si no lo encuentra."
        return 1
      fi
    fi
  done

  if _syspkg_pacman -Qu herdr >/dev/null 2>&1; then
    missing+=("herdr")
  fi
  if _syspkg_installed ravn-webapps && _syspkg_pacman -Qu ravn-webapps >/dev/null 2>&1; then
    missing+=("ravn-webapps")
  fi

  if (( ${#missing[@]} == 0 )); then
    log_ok "Todos los paquetes oficiales y personales están al día."
    return 0
  fi

  log_change "Instalar ${#missing[@]} paquete(s) vía pacman: ${missing[*]}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi
  _syspkg_pacman -S --needed --noconfirm "${missing[@]}"
}

system_packages_reconcile_aur() {
  local manifest="$1"
  local pkg=""
  local -a missing=()

  if [[ -z "${WC_YAY_BIN:-}" ]] && ! command -v yay >/dev/null 2>&1; then
    log_ok "yay no disponible; omitiendo paquetes AUR."
    return 0
  fi

  while IFS= read -r pkg; do
    [[ -n "$pkg" ]] || continue
    case "$pkg" in
      mpvpaper|mpvpaper-git) _syspkg_installed mpvpaper && continue ;;
      quickshell|quickshell-git) _syspkg_installed quickshell && continue ;;
      elio|elio-bin) _syspkg_installed elio && continue ;;
    esac
    if ! _syspkg_installed "$pkg"; then
      missing+=("$pkg")
    fi
  done < <(jq -r '(.packages.aur // [])[]' "$manifest")

  if (( ${#missing[@]} == 0 )); then
    log_ok "Todos los paquetes AUR requeridos están al día."
    return 0
  fi

  log_change "Instalar ${#missing[@]} paquete(s) AUR vía yay: ${missing[*]}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi
  _syspkg_yay -S --needed --noconfirm "${missing[@]}"
}

system_packages_ensure_java21() {
  local jvm_dir=""
  jvm_dir="${WC_JAVA21_DIR:-$(path_join "usr/lib/jvm/java-21-openjdk")}"

  if [[ -z "${WC_JAVA_BIN:-}" ]] && ! command -v archlinux-java >/dev/null 2>&1; then
    return 0
  fi
  [[ -d "$jvm_dir" ]] || return 0

  local cur_java=""
  cur_java="$(_syspkg_java get 2>/dev/null || true)"
  if [[ "$cur_java" == "java-21-openjdk" ]]; then
    log_ok "Java 21 ya es el entorno JVM por defecto."
    return 0
  fi

  log_change "Configurar java-21-openjdk como JVM por defecto"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi
  _syspkg_java set java-21-openjdk
}

system_packages_converge() {
  echo ""
  log_info "=== [Sistema] Paquetes declarativos (packages.json) ==="

  if [[ "${WC_SKIP_PACKAGES:-false}" == true || "${RF_SKIP_SYSTEM_PACKAGES:-0}" == "1" ]]; then
    log_ok "Reconciliación de paquetes omitida (--skip-packages / RF_SKIP_SYSTEM_PACKAGES=1)."
    return 0
  fi

  if [[ -n "${WC_PACKAGES_FILE:-}" && ! -f "${WC_PACKAGES_FILE}" ]]; then
    log_err "Manifiesto de paquetes no encontrado: ${WC_PACKAGES_FILE}"
    return 1
  fi
  if [[ -z "${WC_PACKAGES_FILE:-}" && -z "${WC_DUOS_JSON:-}" && -z "${WC_BOOTSTRAP_JSON:-}" && -z "${WC_STORAGE_JSON:-}" ]]; then
    log_ok "Sin packages.json ni catálogos hermanos configurados; se omite reconciliación de paquetes."
    return 0
  fi

  if ! command -v jq >/dev/null 2>&1; then
    log_err "jq es requerido para leer ${WC_PACKAGES_FILE}."
    return 1
  fi

  if [[ -z "${WC_PACMAN_BIN:-}" ]] && ! command -v pacman >/dev/null 2>&1; then
    log_ok "pacman no disponible; omitiendo reconciliación de paquetes."
    return 0
  fi

  system_packages_reconcile_pacman "${WC_PACKAGES_FILE:-}"
  if [[ -n "${WC_PACKAGES_FILE:-}" && -f "${WC_PACKAGES_FILE}" ]]; then
    system_packages_reconcile_aur "${WC_PACKAGES_FILE}"
  fi
  system_packages_ensure_java21
}
