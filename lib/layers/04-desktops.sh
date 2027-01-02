#!/usr/bin/env bash
# ==============================================================================
# 04-desktops.sh — Capa 04: escritorios, display manager y orquestación chezmoi
# ==============================================================================

set -euo pipefail

step_04_build_dir() {
  local bdir
  bdir="$(path_join "${WC_BUILD_DIR}")"
  if [[ ! -d "$bdir" ]]; then
    log_change "Crear directorio de compilación ${bdir} (2770 ${WC_SHARED_GROUP})"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      if is_real_system && [[ $EUID -eq 0 ]]; then
        install -d -o "${WC_ADMIN_USER}" -g "${WC_SHARED_GROUP}" -m 2770 "$bdir"
      else
        mkdir -p "$bdir"
      fi
    fi
  fi

  if is_real_system && command -v git >/dev/null 2>&1; then
    local safe_dirs=""
    safe_dirs="$(git -C / config --system --get-all safe.directory 2>/dev/null || true)"
    if ! grep -qxF "${WC_BUILD_DIR}/*" <<< "$safe_dirs"; then
      log_change "Registrar safe.directory ${WC_BUILD_DIR}/*"
      record_change
      run_cmd git -C / config --system --add safe.directory "${WC_BUILD_DIR}/*"
    fi
  fi
}

_layer04_shell_enabled() {
  local family="$1"
  [[ -n "${WC_PROFILES_JSON:-}" ]] || return 0
  jq -e --arg fam "$family" '
    . as $root |
    any(.users | to_entries[]; .value.enabled == true and (($root.recipes[.value.recipe].shell // "") | startswith($fam)))
  ' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1
}

step_04_desktop_installers() {
  local -a args=(--embedded --skip-chezmoi)
  [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]] && args+=(--dry-run)
  [[ "${WC_SKIP_BUILDS}" == true ]] && args+=(--skip-builds)

  if _layer04_shell_enabled "clavis"; then
    if [[ "${WC_ONLY_USER}" == "niri-haku" && -n "${WC_HAKU_INSTALLER}" && -x "${WC_HAKU_INSTALLER}" ]]; then
      log_info "Delegando en ${WC_HAKU_INSTALLER}"
      INVOKING_USER="${WC_ADMIN_USER}" BUILD_DIR="${WC_BUILD_DIR}" bash "${WC_HAKU_INSTALLER}" "${args[@]}"
    elif [[ -z "${WC_ONLY_USER}" || "${WC_ONLY_USER}" == niri* ]] && [[ -n "${WC_CLAVIS_INSTALLER}" && -x "${WC_CLAVIS_INSTALLER}" ]]; then
      [[ -n "${WC_ONLY_USER}" ]] && args+=(--user "${WC_ONLY_USER}")
      log_info "Delegando en ${WC_CLAVIS_INSTALLER}"
      INVOKING_USER="${WC_ADMIN_USER}" BUILD_DIR="${WC_BUILD_DIR}" bash "${WC_CLAVIS_INSTALLER}" "${args[@]}"
    elif [[ -z "${WC_ONLY_USER}" || "${WC_ONLY_USER}" == niri* ]]; then
      # shellcheck source=../desktops/clavis.sh
      source "${WC_LIB_DIR}/desktops/clavis.sh"
      clavis_run layer-04
    fi
  fi

  if should_manage_user "alexsh" && _layer04_shell_enabled "alexsh"; then
    if [[ -n "${WC_ALEXSH_INSTALLER}" && -x "${WC_ALEXSH_INSTALLER}" ]]; then
      local -a alex_args=(--embedded)
      [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]] && alex_args+=(--dry-run)
      [[ "${WC_SKIP_BUILDS}" == true ]] && alex_args+=(--skip-builds)
      log_info "Delegando en ${WC_ALEXSH_INSTALLER}"
      INVOKING_USER="${WC_ADMIN_USER}" bash "${WC_ALEXSH_INSTALLER}" "${alex_args[@]}"
    else
      # shellcheck source=../desktops/alexsh.sh
      source "${WC_LIB_DIR}/desktops/alexsh.sh"
      alexsh_run
    fi
  fi
}

step_04_nyxuri() {
  if [[ -z "${WC_NYXURI_REPO}" && -z "${WC_NYXURI_UPSTREAM}" ]]; then
    return 0
  fi
  if [[ -n "${WC_ONLY_USER}" && "${WC_ONLY_USER}" != nyxuri* ]]; then
    return 0
  fi
  if ! _layer04_shell_enabled "nyxuri"; then
    return 0
  fi

  if is_real_system && command -v pacman >/dev/null 2>&1; then
    if ! pacman -Q nyxuri >/dev/null 2>&1; then
      log_change "Instalar nyxuri desde [haku-arch] (FHS /usr)"
      record_change
      run_cmd pacman -S --needed --noconfirm nyxuri
    else
      log_ok "nyxuri ya instalado bajo /usr."
    fi
  fi
  if [[ -n "${WC_NYXURI_UPSTREAM}" ]]; then
    ensure_git_repo "${WC_NYXURI_UPSTREAM}" "${WC_BUILD_DIR}/nyxuri-upstream" "main" "" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}"
  fi

  install_managed_file "/usr/bin/update-nyxuri-desktop.sh" "0755" "root:root"
  install_managed_file "/usr/bin/noctalia" "0755" "root:root"
  install_managed_file "/etc/greetd/config.toml" "0644" "root:root"
  install_managed_file "/etc/polkit-1/rules.d/50-noctalia-greeter.rules" "0644" "root:root"
}

step_04_display_manager() {
  install_managed_file "/usr/bin/update-niri-desktop.sh" "0755" "root:root"
  install_managed_file "/etc/systemd/system/niri-update.service" "0644" "root:root"
  install_managed_file "/etc/systemd/system/niri-update.timer" "0644" "root:root"

  is_real_system || return 0
  command -v systemctl >/dev/null 2>&1 || return 0

  if [[ ! -f /usr/lib/systemd/system/sddm.service && ! -f /etc/systemd/system/sddm.service ]]; then
    log_ok "sddm.service no está instalado; se omite habilitación de Display Manager."
    return 0
  fi

  if ! systemctl is-enabled sddm.service >/dev/null 2>&1 || systemctl is-enabled greetd.service >/dev/null 2>&1; then
    log_change "Habilitar sddm.service y deshabilitar greetd.service"
    record_change
    if [[ -f /usr/lib/systemd/system/greetd.service || -f /etc/systemd/system/greetd.service ]]; then
      run_cmd systemctl disable greetd.service || true
    fi
    run_cmd systemctl enable --force sddm.service
  else
    log_ok "SDDM ya está habilitado como Display Manager."
  fi
}

step_04_chezmoi() {
  local -a df_users=()
  split_words "${WC_DOTFILES_USERS_RAW}" df_users

  if [[ -z "${WC_DOTFILES_DIR}" || ${#df_users[@]} -eq 0 ]]; then
    log_ok "Sin --dotfiles-dir o --dotfiles-users; se omite chezmoi apply."
    return 0
  fi
  if [[ ! -d "${WC_DOTFILES_DIR}" ]]; then
    log_warn "No existe --dotfiles-dir: ${WC_DOTFILES_DIR}"
    record_warn
    return 0
  fi
  command -v chezmoi >/dev/null 2>&1 || {
    log_warn "chezmoi no está disponible en PATH."
    record_warn
    return 0
  }

  local du du_home status_out file_count script_count du_uid
  for du in "${df_users[@]}"; do
    du_home="$(resolve_user_home "$du")"
    [[ -d "$du_home" ]] || continue

    if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
      status_out="$(run_as_user "$du" chezmoi status --source="${WC_DOTFILES_DIR}" 2>/dev/null || true)"
      file_count="$(printf '%s\n' "$status_out" | awk 'NF && $1 != "R" {n++} END {print n+0}')"
      if (( file_count > 0 )); then
        log_change "Usuario '${du}' tiene ${file_count} entradas con drift en chezmoi."
        record_change
      else
        log_ok "Dotfiles de '${du}' sincronizados con ${WC_DOTFILES_DIR}."
      fi
      continue
    fi

    du_uid="$(id -u "$du" 2>/dev/null || echo "")"
    local -a cz_env=()
    if [[ -n "$du_uid" ]]; then
      cz_env+=(XDG_RUNTIME_DIR="/run/user/${du_uid}")
      [[ -S "/run/user/${du_uid}/bus" ]] && cz_env+=(DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${du_uid}/bus")
    fi

    status_out="$(sudo -u "$du" -H chezmoi status --source="${WC_DOTFILES_DIR}" 2>/dev/null || true)"
    file_count="$(printf '%s\n' "$status_out" | awk 'NF && $1 != "R" {n++} END {print n+0}')"
    script_count="$(printf '%s\n' "$status_out" | awk '$1 == "R" {n++} END {print n+0}')"

    if (( file_count > 0 )) || [[ ! -f "${du_home}/.config/chezmoi/chezmoistate.boltdb" ]]; then
      log_change "Aplicar chezmoi (--force) para '${du}'"
      record_change
      sudo -u "$du" -H env "${cz_env[@]}" chezmoi apply --source="${WC_DOTFILES_DIR}" --force || true
    elif (( script_count > 0 )); then
      sudo -u "$du" -H env "${cz_env[@]}" chezmoi apply --include=scripts --source="${WC_DOTFILES_DIR}" --force || true
    else
      log_ok "Dotfiles de '${du}' sincronizados."
    fi
  done
}

step_04_omarchy_test_seed() {
  should_manage_user "omarchy-test" || return 0
  [[ -n "${WC_OMARCHY_SRC}" ]] || return 0
  is_real_system || return 0
  id omarchy-test >/dev/null 2>&1 || return 0

  local ot_home
  ot_home="$(resolve_user_home "omarchy-test")"
  if [[ ! -f "${ot_home}/.config/hypr/hyprland.lua" && ! -f "${ot_home}/.config/hypr/hyprland.conf" ]]; then
    log_change "Sembrar config Hyprland inicial para 'omarchy-test' desde ${WC_OMARCHY_SRC}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      mkdir -p "${ot_home}/.config"
      if [[ -d "${WC_OMARCHY_SRC}/config/hypr" ]]; then
        cp -R "${WC_OMARCHY_SRC}/config/hypr" "${ot_home}/.config/"
      fi
      chown -R omarchy-test:omarchy-test "${ot_home}"
    fi
  fi
}

layer_04_run() {
  echo ""
  log_info "=== [Capa 04] Escritorios y orquestación chezmoi ==="
  step_04_build_dir
  step_04_desktop_installers
  step_04_nyxuri
  step_04_display_manager
  step_04_chezmoi
  step_04_omarchy_test_seed
}
