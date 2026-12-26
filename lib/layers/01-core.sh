#!/usr/bin/env bash
# ==============================================================================
# 01-core.sh — Capa 01: sudoers, secretos, hardware, usuarios y SDDM
# ==============================================================================

set -euo pipefail

step_01_sudoers() {
  install_managed_file "/etc/sudoers.d/00-omarchy-wheel" "0440" "root:root"

  local assets_sudo="${WC_ASSETS_DIR%/}/etc/sudoers.d"
  if [[ -n "${WC_ONLY_USER}" ]]; then
    install_managed_file "/etc/sudoers.d/04_${WC_ONLY_USER}" "0440" "root:root"
    install_managed_file "/etc/sudoers.d/zz_04_${WC_ONLY_USER}" "0440" "root:root"
    install_managed_file "/etc/sudoers.d/sddm-rice" "0440" "root:root"
    install_managed_file "/etc/sudoers.d/vpn" "0440" "root:root"
  elif [[ -d "$assets_sudo" ]]; then
    local sf
    for sf in "$assets_sudo"/*; do
      [[ -f "$sf" ]] || continue
      install_managed_file "/etc/sudoers.d/$(basename "$sf")" "0440" "root:root"
    done
  fi

  local zz_sudo tmp_zz
  zz_sudo="$(path_join "etc/sudoers.d/zz_04_${WC_ADMIN_USER}")"
  tmp_zz="$(mktemp "${TMPDIR:-/tmp}/zz_sudo.XXXXXX")"
  printf '%s\n' "${WC_ADMIN_USER} ALL=(ALL) NOPASSWD: ALL" "Defaults:${WC_ADMIN_USER} verifypw = any" > "$tmp_zz"

  if [[ -f "$zz_sudo" ]] && cmp -s "$tmp_zz" "$zz_sudo"; then
    log_ok "Regla sudoers final presente: ${zz_sudo}"
  else
    log_change "Regla sudoers final: ${zz_sudo}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      if is_real_system && command -v visudo >/dev/null 2>&1; then
        visudo -cf "$tmp_zz" >/dev/null
      fi
      mkdir -p "$(dirname "$zz_sudo")"
      if is_real_system && [[ $EUID -eq 0 ]]; then
        install -o root -g root -m 0440 "$tmp_zz" "$zz_sudo"
      else
        install -m 0440 "$tmp_zz" "$zz_sudo"
      fi
    fi
  fi
  rm -f "$tmp_zz"
}

step_01_secrets() {
  local rclone_conf ssh_key
  rclone_conf="$(path_join "etc/rclone/rclone.conf")"
  ssh_key="${WC_ADMIN_HOME}/.ssh/id_ed25519"

  if [[ -n "${WC_SECRETS_ARCHIVE}" && -n "${WC_SECRETS_SCRIPT}" && -f "${WC_SECRETS_ARCHIVE}" && -x "${WC_SECRETS_SCRIPT}" ]]; then
    if [[ "${WC_UNLOCK_SECRETS}" == true || ! -f "$rclone_conf" || ! -f "$ssh_key" ]]; then
      if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
        log_change "Se desbloquearían secretos con ${WC_SECRETS_SCRIPT} ${WC_SECRETS_ARCHIVE}"
        record_change
        return 0
      fi
      log_info "Desbloqueando paquete de secretos cifrados (${WC_SECRETS_ARCHIVE})..."
      if ! bash "${WC_SECRETS_SCRIPT}" "${WC_SECRETS_ARCHIVE}"; then
        log_err "El desbloqueo de secretos falló."
        return 1
      fi
      record_change
    else
      log_ok "Secretos esenciales presentes (usa --unlock-secrets para re-desbloquear)."
    fi
  elif [[ "${WC_UNLOCK_SECRETS}" == true ]]; then
    log_warn "Se pidió --unlock-secrets pero faltan --secrets-script o --secrets-archive válidos."
    record_warn
  else
    log_ok "Sin paquete de secretos especificado; se omite desbloqueo."
  fi
}

step_01_hardware() {
  install_managed_file "/etc/environment.d/10-ocr.conf" "0644" "root:root"

  if ! command -v lspci >/dev/null 2>&1; then
    log_ok "lspci no disponible; se omite detección de GPU Intel."
    return 0
  fi

  if lspci 2>/dev/null | grep -iE 'vga|3d|display' | grep -qi 'intel'; then
    local src="${WC_ASSETS_DIR%/}/etc/modprobe.d/i915.conf"
    local dst
    dst="$(path_join "etc/modprobe.d/i915.conf")"
    if [[ -f "$src" && -f "$dst" ]] && cmp -s "$src" "$dst"; then
      log_ok "Fix Intel i915 (enable_sagv=0) ya aplicado."
    else
      install_managed_file "/etc/modprobe.d/i915.conf" "0644" "root:root"
      if is_real_system && command -v mkinitcpio >/dev/null 2>&1; then
        run_cmd mkinitcpio -P || true
      fi
    fi
  else
    log_ok "No se detectó GPU Intel; se omite i915.conf."
  fi
}

step_01_skel_and_users() {
  local skel_src="${WC_ASSETS_DIR%/}/etc/skel"
  if [[ -d "$skel_src" ]]; then
    local skel_f rel
    while IFS= read -r -d '' skel_f; do
      rel="${skel_f#"${WC_ASSETS_DIR%/}"}"
      install_managed_file "$rel" "0644" "root:root"
    done < <(find "$skel_src" \( -type f -o -type l \) -print0 2>/dev/null)
  fi

  if is_real_system && command -v getent >/dev/null 2>&1; then
    if ! getent group adbusers >/dev/null 2>&1; then
      log_change "Crear grupo de sistema 'adbusers'"
      record_change
      run_cmd groupadd -f adbusers
    fi
  fi

  local -a users=()
  if [[ -n "${WC_ONLY_USER}" ]]; then
    users=("${WC_ONLY_USER}")
  else
    split_words "${WC_USERS_RAW}" users
  fi

  if [[ ${#users[@]} -eq 0 ]]; then
    log_ok "Sin usuarios persistentes especificados (--users)."
    return 0
  fi

  local -a grp_list=()
  IFS=',' read -r -a grp_list <<< "${WC_REQ_GROUPS}"

  local wu wu_home grp
  for wu in "${users[@]}"; do
    if ! is_real_system; then
      log_change "Verificar/crear usuario '${wu}' sin /etc/skel (sandbox)"
      continue
    fi
    if ! id "$wu" >/dev/null 2>&1; then
      log_change "Crear usuario '${wu}' sin /etc/skel (grupos: ${WC_REQ_GROUPS})"
      record_change
      if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
        up_create_user_no_skel --dry-run --shell /bin/bash --groups "${WC_REQ_GROUPS}" "$wu"
      else
        up_create_user_no_skel --shell /bin/bash --groups "${WC_REQ_GROUPS}" "$wu"
      fi
    else
      wu_home="$(resolve_user_home "$wu")"
      if [[ -n "$wu_home" && ! -d "$wu_home" ]]; then
        log_change "Crear home vacío sin /etc/skel para '${wu}': ${wu_home}"
        record_change
        if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
          up_ensure_empty_home --dry-run --owner "$(id -u "$wu")" --group "$(id -g "$wu")" "$wu_home"
        else
          up_ensure_empty_home --owner "$(id -u "$wu")" --group "$(id -g "$wu")" "$wu_home"
        fi
      fi
      for grp in "${grp_list[@]}"; do
        if getent group "$grp" >/dev/null 2>&1 && ! id -nG "$wu" | tr ' ' '\n' | grep -qx "$grp"; then
          log_change "Añadir '${wu}' al grupo '${grp}'"
          record_change
          run_cmd usermod -aG "$grp" "$wu"
        fi
      done
    fi

    if [[ ! -f "/var/lib/systemd/linger/${wu}" ]]; then
      log_change "Habilitar systemd linger para '${wu}'"
      record_change
      run_cmd loginctl enable-linger "$wu" || true
    fi
  done

  log_ok "Perfiles persistentes verificados (${users[*]})."
}

step_01_amnesic_users() {
  local -a disp_users=()
  split_words "${WC_DISPOSABLE_USERS_RAW}" disp_users
  if [[ ${#disp_users[@]} -eq 0 ]]; then
    log_ok "Sin usuarios volátiles/amnésicos especificados (--disposable-users)."
    return 0
  fi

  install_managed_file "/etc/pam.d/su" "0644" "root:root"
  install_managed_file "/etc/pam.d/system-login" "0644" "root:root"
  install_managed_file "/etc/ufw/before.rules" "0640" "root:root"
  install_managed_file "/etc/polkit-1/rules.d/00-guest-block.rules" "0644" "root:root"

  local amn_src="${WC_ASSETS_DIR%/}/etc/amnesic-skel"
  if [[ -d "$amn_src" ]]; then
    local amn_f rel
    while IFS= read -r -d '' amn_f; do
      rel="${amn_f#"${WC_ASSETS_DIR%/}"}"
      install_managed_file "$rel" "0644" "root:root"
    done < <(find "$amn_src" \( -type f -o -type l \) -print0 2>/dev/null)
  fi

  install_managed_file "/etc/guest-skel"
  install_managed_file "/etc/sandbox-skel"
  install_managed_file "/etc/systemd/system/user-1500.slice" "0644" "root:root"
  install_managed_file "/etc/systemd/system/user-1501.slice" "0644" "root:root"
  install_managed_file "/etc/systemd/system/user@1500.service.d/cleanup.conf" "0644" "root:root"
  install_managed_file "/etc/systemd/system/user@1501.service.d/rollback.conf" "0644" "root:root"
  install_managed_file "/etc/systemd/system/sandbox-btrfs-boot-reset.service" "0644" "root:root"

  local bin_f
  for bin_f in guest-session-manager.sh sandbox-btrfs-manager.sh disposable-session-manager.sh disposable-session-manager power-menu.sh; do
    install_managed_file "/usr/local/bin/${bin_f}" "0755" "root:root"
  done

  if ! is_real_system; then
    return 0
  fi

  local du target_uid
  for du in "${disp_users[@]}"; do
    should_manage_user "$du" || continue
    target_uid=""
    [[ "$du" == "guest" ]] && target_uid="1500"
    [[ "$du" == "sandbox" ]] && target_uid="1501"
    if ! id "$du" >/dev/null 2>&1; then
      log_change "Crear usuario amnésico '${du}'${target_uid:+ (UID ${target_uid})}"
      record_change
      local -a args=(--shell /bin/bash --groups "render,video,audio,input,storage,users")
      [[ -n "$target_uid" ]] && args+=(--uid "$target_uid")
      if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
        up_create_user_no_skel --dry-run "${args[@]}" "$du"
      else
        up_create_user_no_skel "${args[@]}" "$du" || true
      fi
    fi
  done
}

sync_sddm_rice_fonts() {
  is_real_system || return 0
  command -v fc-list >/dev/null 2>&1 || return 0
  local fonts_dir="/usr/share/sddm/themes/rice/fonts"
  local w src target
  for w in Regular Light Medium; do
    target="${fonts_dir}/MapleMono-${w}.ttf"
    [[ -f "$target" && ! -L "$target" ]] && continue
    src="$(fc-list : file 2>/dev/null | grep -i -m1 "MapleMono.*${w}\.ttf" | cut -d: -f1 || true)"
    [[ -n "$src" && -f "$src" ]] || continue
    if [[ ! -L "$target" || "$(readlink -f "$target" 2>/dev/null || true)" != "$(readlink -f "$src")" ]]; then
      log_change "Enlazar fuente SDDM Rice: MapleMono-${w}.ttf -> ${src}"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        mkdir -p "$fonts_dir"
        ln -sfn "$src" "$target"
        chmod a+rX "$fonts_dir"
      fi
    fi
  done
}

step_01_sddm() {
  local autologin disabled_dir
  autologin="$(path_join "etc/sddm.conf.d/autologin.conf")"
  disabled_dir="$(path_join "etc/sddm.conf.d-disabled")"

  if [[ -f "$autologin" ]]; then
    log_change "Desactivar autologin SDDM -> ${disabled_dir}/autologin.conf"
    record_change
    run_cmd mkdir -p "$disabled_dir"
    run_cmd mv "$autologin" "${disabled_dir}/autologin.conf"
  else
    log_ok "Autologin de SDDM desactivado."
  fi

  local f
  for f in 10-theme.conf 10-wayland.conf 99-omarchy-login.conf greeter.conf theme.conf; do
    install_managed_file "/etc/sddm.conf.d/${f}" "0644" "root:root"
  done
  install_managed_file "/usr/share/sddm/hyprland.lua" "0644" "root:root"
  install_managed_file "/usr/local/bin/sddm-rice-sync" "0755" "root:root"
  install_managed_file "/etc/sudoers.d/sddm-rice" "0440" "root:root"

  local rice_src="${WC_ASSETS_DIR%/}/usr/share/sddm/themes/rice"
  local rice_dst
  rice_dst="$(path_join "usr/share/sddm/themes/rice")"
  if [[ -d "$rice_src" ]] && command -v rsync >/dev/null 2>&1; then
    local rice_diff
    rice_diff="$(rsync -acn --delete "$rice_src/" "$rice_dst/" 2>/dev/null | grep -v '/$' || true)"
    if [[ ! -d "$rice_dst" || -n "$rice_diff" ]]; then
      log_change "Sincronizar tema SDDM Rice en ${rice_dst}"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        mkdir -p "$rice_dst"
        rsync -a --delete "$rice_src/" "$rice_dst/"
        if is_real_system && [[ $EUID -eq 0 ]]; then
          chown -R root:root "$rice_dst"
        fi
        chmod -R a+rX "$rice_dst"
      fi
    else
      log_ok "Tema SDDM Rice sincronizado en ${rice_dst}."
    fi
    sync_sddm_rice_fonts
  fi
}

layer_01_run() {
  echo ""
  log_info "=== [Capa 01] Core: sudoers, secretos, hardware, usuarios y SDDM ==="
  step_01_sudoers
  step_01_secrets
  step_01_hardware
  step_01_skel_and_users
  step_01_amnesic_users
  step_01_sddm
}
