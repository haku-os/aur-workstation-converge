#!/usr/bin/env bash
# ==============================================================================
# clavis.sh — Instalador nativo, modular y parametrizado de Niri + Clavis Shell
#             (reemplaza install-clavis.sh e install-haku.sh del repo viejo)
# ==============================================================================
# Toda la configuración (paquetes, repos, ramas, prefijos) vive en clavis.json
# y puede sobrescribirse por CLI (--quickshell-branch, --install-prefix, etc.).
# ==============================================================================

set -euo pipefail

clavis_default_manifest() {
  local assets_manifest="${WC_ASSETS_DIR%/}/etc/workstation-converge/clavis.json"
  local etc_manifest
  etc_manifest="$(path_join "etc/workstation-converge/clavis.json")"
  if [[ -f "$etc_manifest" ]]; then
    printf '%s\n' "$etc_manifest"
  else
    printf '%s\n' "$assets_manifest"
  fi
}

clavis_load_manifest() {
  local manifest="${WC_CLAVIS_MANIFEST:-$(clavis_default_manifest)}"
  if [[ ! -f "$manifest" ]]; then
    log_err "No se encontró el manifiesto de Clavis: ${manifest}"
    return 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    log_err "jq es obligatorio para leer ${manifest}"
    return 1
  fi
  if ! jq empty "$manifest" >/dev/null 2>&1; then
    log_err "Manifiesto de Clavis inválido (JSON malformado): ${manifest}"
    return 1
  fi

  WC_CLAVIS_MANIFEST="$manifest"
  if [[ -z "${WC_QUICKSHELL_BRANCH:-}" ]]; then
    WC_QUICKSHELL_BRANCH="$(jq -r '.defaults.quickshell_branch' "$manifest")"
  fi
  if [[ -z "${WC_INSTALL_PREFIX:-}" ]]; then
    WC_INSTALL_PREFIX="$(jq -r '.defaults.install_prefix' "$manifest")"
  fi
  if [[ -z "${WC_CLAVIS_CONFIG_DIR:-}" ]]; then
    WC_CLAVIS_CONFIG_DIR="$(jq -r '.defaults.config_dir' "$manifest")"
  fi
  if [[ -z "${WC_QUICKSHELL_SRC:-}" ]]; then
    WC_QUICKSHELL_SRC="${WC_BUILD_DIR}/quickshell"
  fi
}

clavis_ensure_packages() {
  if ! is_real_system; then
    log_ok "Sandbox (--root): se omite verificación de paquetes pacman/AUR de Clavis."
    return 0
  fi
  if ! command -v pacman >/dev/null 2>&1; then
    log_warn "pacman no disponible; se omiten paquetes de Clavis."
    record_warn
    return 0
  fi

  local -a repo_pkgs=() missing_repo=() aur_pkgs=() missing_aur=()
  mapfile -t repo_pkgs < <(jq -r '.packages.repo[]?' "${WC_CLAVIS_MANIFEST}")
  local pkg
  for pkg in "${repo_pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    if ! pacman -Q "$pkg" >/dev/null 2>&1 && pacman -Si "$pkg" >/dev/null 2>&1; then
      missing_repo+=("$pkg")
    fi
  done

  if [[ ${#missing_repo[@]} -gt 0 ]]; then
    log_change "Instalar ${#missing_repo[@]} paquetes de repositorio para Clavis: ${missing_repo[*]}"
    record_change
    run_cmd pacman -S --needed --noconfirm "${missing_repo[@]}"
  else
    log_ok "Paquetes de repositorio de Clavis al día."
  fi

  if ! pacman -Q quickshell >/dev/null 2>&1; then
    log_change "Instalar quickshell (proveedor de /usr/bin/qs)"
    record_change
    if pacman -Si quickshell >/dev/null 2>&1; then
      run_cmd pacman -S --needed --noconfirm quickshell
    elif pacman -Si quickshell-git >/dev/null 2>&1; then
      run_cmd pacman -S --needed --noconfirm quickshell-git
    elif command -v yay >/dev/null 2>&1; then
      run_as_user "${WC_ADMIN_USER}" yay -S --needed --noconfirm quickshell-git
    fi
  else
    log_ok "Proveedor de Quickshell al día."
  fi

  mapfile -t aur_pkgs < <(jq -r '.packages.aur[]?' "${WC_CLAVIS_MANIFEST}")
  for pkg in "${aur_pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    pacman -Q "$pkg" >/dev/null 2>&1 || missing_aur+=("$pkg")
  done
  if [[ ${#missing_aur[@]} -gt 0 ]]; then
    if command -v yay >/dev/null 2>&1; then
      log_change "Instalar paquetes AUR de Clavis: ${missing_aur[*]}"
      record_change
      run_as_user "${WC_ADMIN_USER}" yay -S --needed --noconfirm "${missing_aur[@]}"
    else
      log_warn "yay no disponible; no se instalaron paquetes AUR: ${missing_aur[*]}"
      record_warn
    fi
  else
    log_ok "Paquetes AUR de Clavis al día."
  fi
}

_clavis_repo_field() {
  local key="$1"
  local field="$2"
  jq -r --arg k "$key" --arg f "$field" '.repos[$k][$f] // empty' "${WC_CLAVIS_MANIFEST}"
}

clavis_ensure_quickshell_worktree() {
  local base_src="${WC_BUILD_DIR}/quickshell"
  local qs_url qs_upstream
  qs_url="$(_clavis_repo_field quickshell url)"
  qs_upstream="$(_clavis_repo_field quickshell upstream)"

  if [[ "${WC_QUICKSHELL_SRC}" == "$base_src" ]]; then
    ensure_git_repo "$qs_url" "$base_src" "${WC_QUICKSHELL_BRANCH}" "$qs_upstream" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}"
    return 0
  fi

  if [[ -d "${WC_QUICKSHELL_SRC}" ]]; then
    log_ok "Worktree de quickshell presente: ${WC_QUICKSHELL_SRC} (${WC_QUICKSHELL_BRANCH})."
    return 0
  fi

  log_change "Crear worktree de quickshell en ${WC_QUICKSHELL_SRC} (rama ${WC_QUICKSHELL_BRANCH})"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi
  if [[ -d "${base_src}/.git" ]]; then
    run_as_user "${WC_ADMIN_USER}" git -C "$base_src" fetch origin "${WC_QUICKSHELL_BRANCH}"
    if ! run_as_user "${WC_ADMIN_USER}" git -C "$base_src" worktree add "${WC_QUICKSHELL_SRC}" "${WC_QUICKSHELL_BRANCH}" 2>/dev/null; then
      run_as_user "${WC_ADMIN_USER}" git -C "$base_src" worktree add "${WC_QUICKSHELL_SRC}" "origin/${WC_QUICKSHELL_BRANCH}"
    fi
  else
    run_as_user "${WC_ADMIN_USER}" git clone -b "${WC_QUICKSHELL_BRANCH}" "$qs_url" "${WC_QUICKSHELL_SRC}"
  fi
}

clavis_build_shared() {
  local niri_dst
  niri_dst="$(path_join "usr/local/bin/niri")"

  install_managed_file "/usr/bin/pj-niri-cargo-build.sh" "0755" "root:root"

  local key url branch upstream dir
  for key in niri_edge key_cli clavis_fish_theme my_zsh_prompt; do
    url="$(_clavis_repo_field "$key" url)"
    branch="$(_clavis_repo_field "$key" branch)"
    upstream="$(_clavis_repo_field "$key" upstream)"
    dir="$(_clavis_repo_field "$key" dir)"
    [[ -n "$url" && -n "$dir" ]] || continue
    ensure_git_repo "$url" "${WC_BUILD_DIR}/${dir}" "$branch" "$upstream" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}" || true
  done

  if [[ ! -x "$niri_dst" ]]; then
    log_change "Compilar e instalar niri-edge desde ${WC_BUILD_DIR}/niri-edge"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false && -d "${WC_BUILD_DIR}/niri-edge" ]]; then
      (
        cd "${WC_BUILD_DIR}/niri-edge"
        /usr/bin/pj-niri-cargo-build.sh --src-dir "${WC_BUILD_DIR}/niri-edge" --build-user "${WC_ADMIN_USER}"
        install -Dm755 target/release/niri /usr/local/bin/niri
        ln -sf /usr/local/bin/niri /usr/bin/niri
        install -Dm755 resources/niri-session /usr/local/bin/niri-session
        ln -sf /usr/local/bin/niri-session /usr/bin/niri-session
        install -Dm644 resources/niri.desktop /usr/share/wayland-sessions/niri.desktop
        install -Dm644 resources/niri-portals.conf /usr/share/xdg-desktop-portal/niri-portals.conf
        install -Dm644 resources/niri.service /usr/lib/systemd/user/niri.service
        install -Dm644 resources/niri-shutdown.target /usr/lib/systemd/user/niri-shutdown.target
      )
    fi
  else
    log_ok "niri-edge ya instalado en /usr/local/bin/niri."
  fi
}

clavis_ensure_variant_source() {
  local source="$1" branch="$2" remote="$3" url
  if [[ -e "$source/.git" ]]; then
    return 0
  fi
  case "$remote" in
    origin) url="$(_clavis_repo_field quickshell url)" ;;
    upstream) url="$(_clavis_repo_field quickshell upstream)" ;;
    *) log_err "Remoto de Clavis no válido: $remote"; return 2 ;;
  esac
  [[ -n "$url" ]] || { log_err "Falta la URL de Quickshell para $remote."; return 2; }
  log_change "Clonar Quickshell (${branch}) -> ${source}"
  record_change
  run_as_user "${WC_ADMIN_USER}" git clone --origin "$remote" --single-branch --branch "$branch" -- "$url" "$source"
}

clavis_build_quickshell() {
  local source="$1" branch="$2" prefix="$3" config="$4" remote="${5:-}" destination
  destination="$(path_join "$config")"
  if is_real_system; then
    if [[ -n "$remote" ]]; then
      clavis_ensure_variant_source "$source" "$branch" "$remote"
    else
      clavis_ensure_quickshell_worktree
    fi
  fi
  if [[ -r "$destination/shell.qml" ]]; then
    log_ok "Clavis Shell ya instalado en ${destination}."
    return 0
  fi

  if ! is_real_system; then
    log_change "Compilar e instalar Clavis Shell (${branch}) en ${prefix} (sandbox)"
    record_change
    return 0
  fi
  log_change "Compilar e instalar Clavis Shell (${branch}) en ${prefix}"
  record_change
  if [[ "$WC_DRY_RUN" == true || "$WC_CHECK_ONLY" == true ]]; then
    return 0
  fi
  (
    cd "$source"
    if [[ -f scripts/release.py ]]; then
      run_as_user "$WC_ADMIN_USER" /usr/bin/python3 scripts/release.py bundle-resources --cache /tmp/clavis-cache || true
    fi
    run_as_user "$WC_ADMIN_USER" cmake -S . -B build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DBUILD_TESTING=OFF \
      -DCMAKE_INSTALL_PREFIX="$prefix" \
      -DCMAKE_INSTALL_LIBDIR=lib \
      -DCLAVIS_CONFIG_INSTALL_DIR="$config" \
      -DPython3_EXECUTABLE=/usr/bin/python3
    run_as_user "$WC_ADMIN_USER" cmake --build build -j"$(nproc)"
    cmake --install build
  )
  if [[ ! -r "$destination/shell.qml" ]]; then
    log_err "La instalación de Clavis (${branch}) no creó ${destination}/shell.qml."
    return 2
  fi
}

clavis_build_variants() {
  local variants row source branch remote prefix config
  variants="$(jq -r '
    (.variants // [])[] |
    [.source_dir, .branch, .remote, .prefix, .config_dir] |
    if all(.[]; type == "string" and test("^[^[:cntrl:]]+$")) then @tsv
    else error("Variante de Clavis incompleta") end
  ' "$WC_CLAVIS_MANIFEST")" || return 2
  while IFS=$'\t' read -r source branch remote prefix config; do
    [[ -n "$source" ]] || continue
    clavis_build_quickshell "$WC_BUILD_DIR/$source" "$branch" "$prefix" "$config" "$remote"
  done <<< "$variants"
}

clavis_run() {
  local selection="${1:-single}"
  if [[ -n "$WC_QUICKSHELL_BRANCH$WC_QUICKSHELL_SRC$WC_INSTALL_PREFIX$WC_CLAVIS_CONFIG_DIR" ]]; then
    selection=single
  fi
  echo ""
  log_info "=== Clavis Shell + Niri (nativo) ==="
  clavis_load_manifest
  log_info "Perfil: branch=${WC_QUICKSHELL_BRANCH}, prefix=${WC_INSTALL_PREFIX}, config=${WC_CLAVIS_CONFIG_DIR}"
  clavis_ensure_packages
  if [[ "$WC_SKIP_BUILDS" == true ]]; then
    log_ok "Compilaciones de Clavis omitidas (--skip-builds)."
    return 0
  fi
  if is_real_system; then
    clavis_build_shared
  fi
  clavis_build_quickshell "$WC_QUICKSHELL_SRC" "$WC_QUICKSHELL_BRANCH" "$WC_INSTALL_PREFIX" "$WC_CLAVIS_CONFIG_DIR"
  if [[ "$selection" == layer-04 ]]; then
    clavis_build_variants
  fi
}
