#!/usr/bin/env bash
# ==============================================================================
# 01-core.sh — Capa 01: sudoers, secretos, hardware, usuarios y SDDM
# ==============================================================================

set -Eeuo pipefail

step_01_sudoers() {
  # Las cuentas nuevas se crean más adelante en esta capa, así que aquí reciben
  # sus reglas aunque todavía no existan (root siempre se omite).
  sudoers_converge false

  local -a disp_users=()
  local u
  split_words "${WC_DISPOSABLE_USERS_RAW}" disp_users
  for u in "${disp_users[@]}"; do
    if [[ "$u" == "guest" ]]; then
      install_managed_file "/etc/sudoers.d/99_guest-deny" "0440" "root:root"
      break
    fi
  done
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
    log_ok "Secretos delegados al dúo externo (aur-secrets); se omite desbloqueo aquí."
  fi
}

step_01_hardware() {
  install_managed_file "/etc/environment.d/10-ocr.conf" "0644" "root:root"

  if ! command -v lspci >/dev/null 2>&1; then
    log_ok "lspci no disponible; se omite detección de GPU Intel."
    return 0
  fi

  local lspci_vga=""
  lspci_vga="$(lspci 2>/dev/null | grep -iE 'vga|3d|display' || true)"
  if grep -qi 'intel' <<< "$lspci_vga"; then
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

_resolve_password_hashes() {
  WC_PASS_DESKTOP_HASH=""
  WC_PASS_VOLATILE_HASH=""

  is_real_system || return 0
  [[ $EUID -eq 0 ]] || return 0

  local admin_hash=""
  admin_hash="$(awk -F: -v u="${WC_ADMIN_USER}" '$1 == u { print $2 }' /etc/shadow 2>/dev/null || true)"

  local -a check_users=()
  if [[ -n "${WC_ONLY_USER}" ]]; then
    check_users=("${WC_ONLY_USER}")
  else
    local -a _u=() _d=()
    split_words "${WC_USERS_RAW}" _u
    split_words "${WC_DISPOSABLE_USERS_RAW}" _d
    check_users=("${_u[@]}" "${_d[@]}")
  fi

  local need_setup=false chk_u
  for chk_u in "${check_users[@]}"; do
    [[ -n "$chk_u" ]] || continue
    if ! id "$chk_u" >/dev/null 2>&1 || [[ "$(passwd -S "$chk_u" 2>/dev/null | awk '{print $2}' || echo "")" != "P" ]]; then
      need_setup=true
      break
    fi
  done

  if [[ "$need_setup" == false ]]; then
    return 0
  fi

  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false && "${WC_NON_INTERACTIVE}" == false && -t 0 ]]; then
    local p_desk="" p_desk2="" p_vol="" p_vol2=""
    read -r -s -p "Contraseña para perfiles de escritorio (Enter = heredar clave de ${WC_ADMIN_USER}): " p_desk
    echo ""
    if [[ -n "$p_desk" ]]; then
      read -r -s -p "Confirma contraseña para perfiles de escritorio: " p_desk2
      echo ""
      if [[ "$p_desk" == "$p_desk2" ]]; then
        WC_PASS_DESKTOP_HASH="$(openssl passwd -6 "$p_desk")"
      else
        log_warn "Las contraseñas no coinciden; se hereda el hash de '${WC_ADMIN_USER}'."
        record_warn
      fi
    fi

    if [[ -n "${WC_DISPOSABLE_USERS_RAW}" ]]; then
      read -r -s -p "Contraseña para perfiles volátiles (Enter = usar la misma): " p_vol
      echo ""
      if [[ -n "$p_vol" ]]; then
        read -r -s -p "Confirma contraseña para perfiles volátiles: " p_vol2
        echo ""
        if [[ "$p_vol" == "$p_vol2" ]]; then
          WC_PASS_VOLATILE_HASH="$(openssl passwd -6 "$p_vol")"
        else
          log_warn "Las contraseñas de volátiles no coinciden; se usa la de escritorio."
          record_warn
        fi
      fi
    fi
  fi

  [[ -z "$WC_PASS_DESKTOP_HASH" ]] && WC_PASS_DESKTOP_HASH="$admin_hash"
  [[ -z "$WC_PASS_VOLATILE_HASH" ]] && WC_PASS_VOLATILE_HASH="$WC_PASS_DESKTOP_HASH"
}

_ensure_user_password() {
  local user="$1"
  local hash="$2"

  is_real_system || return 0
  id "$user" >/dev/null 2>&1 || return 0

  local status
  status="$(passwd -S "$user" 2>/dev/null | awk '{print $2}' || echo "")"
  if [[ "$status" == "P" ]]; then
    return 0
  fi

  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    log_change "Establecer contraseña y desbloquear cuenta '${user}' en SDDM"
    record_change
    return 0
  fi

  if [[ -z "$hash" || "$hash" == "!"* || "$hash" == "*" ]]; then
    log_warn "No hay hash válido disponible para desbloquear '${user}'."
    record_warn
    return 0
  fi

  log_change "Establecer contraseña y desbloquear cuenta '${user}' en SDDM"
  record_change
  usermod -p "$hash" "$user"
}

step_01_users() {
  if is_real_system && command -v getent >/dev/null 2>&1; then
    if ! getent group adbusers >/dev/null 2>&1; then
      log_change "Crear grupo de sistema 'adbusers'"
      record_change
      run_cmd groupadd -fr adbusers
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
        if getent group "$grp" >/dev/null 2>&1 && ! grep -qx "$grp" < <(id -nG "$wu" | tr ' ' '\n'); then
          log_change "Añadir '${wu}' al grupo '${grp}'"
          record_change
          run_cmd usermod -aG "$grp" "$wu"
        fi
      done
    fi

    if [[ -n "${WC_LINGER_USERS_RAW:-}" ]]; then
      local -a linger_users=()
      local lu want_linger=false
      split_words "${WC_LINGER_USERS_RAW}" linger_users
      for lu in "${linger_users[@]}"; do
        [[ "$lu" == "$wu" ]] && want_linger=true && break
      done
      if [[ "$want_linger" == true && ! -f "/var/lib/systemd/linger/${wu}" ]]; then
        log_change "Habilitar systemd linger para '${wu}' (solicitado en --linger-users)"
        record_change
        run_cmd loginctl enable-linger "$wu" || true
      fi
    fi

    _ensure_user_password "$wu" "${WC_PASS_DESKTOP_HASH:-}"
  done

  log_ok "Perfiles persistentes verificados (${users[*]})."

  if is_real_system && [[ -n "${WC_ADMIN_USER}" && "${WC_ADMIN_USER}" != "root" ]] && id "${WC_ADMIN_USER}" >/dev/null 2>&1; then
    for grp in "${grp_list[@]}"; do
      if getent group "$grp" >/dev/null 2>&1 && ! grep -qx "$grp" < <(id -nG "${WC_ADMIN_USER}" | tr ' ' '\n'); then
        log_change "Añadir administrador '${WC_ADMIN_USER}' al grupo '${grp}'"
        record_change
        run_cmd usermod -aG "$grp" "${WC_ADMIN_USER}"
      fi
    done
  fi
}

converge_session_pam() {
  local source="$WC_DEFAULT_SESSION_PAM" pam hooks rendered
  if [[ -n "$WC_ASSETS_DIR" && -r "${WC_ASSETS_DIR%/}/etc/pam.d/system-login" ]]; then
    source="${WC_ASSETS_DIR%/}/etc/pam.d/system-login"
  fi
  pam="$(path_join /etc/pam.d/system-login)"
  if [[ ! -r "$source" || -L "$pam" ]]; then
    log_err "No se puede converger PAM: falta $source o $pam es un enlace."
    return 2
  fi
  if [[ ! -f "$pam" ]]; then
    if is_real_system; then
      log_err "Falta $pam; instala o repara pambase antes de converger PAM."
      return 2
    fi
    log_change "Instalar configuración PAM en $pam (sandbox)"
    record_change
    run_cmd install -Dm644 -- "$source" "$pam"
    return
  fi
  hooks="$(awk '$1 == "-session" && $3 == "pam_exec.so" { print }' "$source")"
  if ! rendered="$(awk -v hooks="$hooks" '
    $1 ~ /^-?session$/ && $3 == "pam_exec.so" &&
      $NF ~ /^\/usr\/(local\/)?bin\/(guest-session-manager|sandbox-btrfs-manager|disposable-session-manager)\.sh$/ { next }
    !inserted && $1 ~ /^-?session$/ && $2 == "include" && $3 == "system-auth" {
      print hooks
      inserted = 1
    }
    { print }
    END { if (!inserted) exit 2 }
  ' "$pam")"; then
    log_err "No se encontró la inclusión de sesión system-auth en $pam."
    return 2
  fi
  if cmp -s "$pam" <(printf '%s\n' "$rendered"); then
    return 0
  fi
  log_change "Actualizar hooks de sesión amnésica en $pam"
  record_change
  if [[ "$WC_DRY_RUN" == true || "$WC_CHECK_ONLY" == true ]]; then
    return 0
  fi
  (
    local temporary
    temporary="$(mktemp "${pam}.XXXXXXXX")"
    trap 'rm -f -- "$temporary"' EXIT
    printf '%s\n' "$rendered" > "$temporary"
    chmod --reference="$pam" "$temporary"
    mv -fT -- "$temporary" "$pam"
  )
}

step_01_amnesic_users() {
  local -a disp_users=()
  split_words "${WC_DISPOSABLE_USERS_RAW}" disp_users
  if [[ ${#disp_users[@]} -eq 0 ]]; then
    log_ok "Sin usuarios volátiles/amnésicos especificados (--disposable-users)."
    return 0
  fi

  install_managed_file "/etc/ufw/before.rules" "0640" "root:root"
  if is_real_system && command -v ufw >/dev/null 2>&1 && systemctl is-active --quiet ufw 2>/dev/null; then
    run_cmd ufw reload >/dev/null 2>&1 || true
  fi
  install_managed_file "/etc/polkit-1/rules.d/00-guest-block.rules" "0644" "root:root"

  local legacy_uid
  for legacy_uid in 1007 1008; do
    local legacy_slice legacy_dropin
    legacy_slice="$(path_join "etc/systemd/system/user-${legacy_uid}.slice")"
    legacy_dropin="$(path_join "etc/systemd/system/user@${legacy_uid}.service.d")"
    if [[ -e "$legacy_slice" || -d "$legacy_dropin" ]]; then
      log_change "Retirar unidades heredadas del UID ${legacy_uid} (guest/sandbox)"
      record_change
      run_cmd rm -f "$legacy_slice"
      run_cmd rm -rf "$legacy_dropin"
    fi
  done

  if is_real_system; then
    local ann_pair ann_user ann_uid cur_uid ann_home
    for ann_pair in "guest:1500" "sandbox:1501"; do
      ann_user="${ann_pair%%:*}"
      ann_uid="${ann_pair##*:}"
      [[ " ${disp_users[*]} " == *" $ann_user "* ]] || continue
      should_manage_user "$ann_user" || continue
      if id "$ann_user" >/dev/null 2>&1; then
        cur_uid="$(id -u "$ann_user")"
        if [[ "$cur_uid" != "$ann_uid" ]]; then
          log_change "Migrar cuenta amnésica '${ann_user}' de UID ${cur_uid} a ${ann_uid}"
          record_change
          ann_home="$(resolve_user_home "$ann_user")"
          run_cmd systemctl stop "user@${cur_uid}.service" 2>/dev/null || true
          run_cmd usermod -u "$ann_uid" "$ann_user"
          if [[ -n "$ann_home" && -d "$ann_home" ]]; then
            run_cmd chown -R "${ann_user}:${ann_user}" "$ann_home" || true
          fi
        fi
      fi
    done
  fi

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
    install_managed_file "/usr/bin/${bin_f}" "0755" "root:root"
  done

  converge_session_pam

  if ! is_real_system; then
    return 0
  fi

  local du target_uid
  for du in "${disp_users[@]}"; do
    should_manage_user "$du" || continue
    target_uid=""
    [[ "$du" == "guest" ]] && target_uid="1500"
    [[ "$du" == "sandbox" ]] && target_uid="1501"
    local target_groups="render,video,audio,input,storage,users"
    if ! id "$du" >/dev/null 2>&1; then
      log_change "Crear usuario desechable '${du}'${target_uid:+ (UID ${target_uid})}"
      record_change
      local -a args=(--shell /bin/bash --groups "$target_groups")
      [[ -n "$target_uid" ]] && args+=(--uid "$target_uid")
      if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
        up_create_user_no_skel --dry-run "${args[@]}" "$du"
      else
        up_create_user_no_skel "${args[@]}" "$du" || true
      fi
    else
      local primary_grp="" cur_grps="" exp_grps="" du_home=""
      primary_grp="$(id -gn "$du")"
      cur_grps="$(id -nG "$du" | tr ' ' '\n' | LC_ALL=C sort -u | paste -sd, -)"
      exp_grps="$(printf '%s\n' "$primary_grp" render video audio input storage users | LC_ALL=C sort -u | paste -sd, -)"
      if [[ "$cur_grps" != "$exp_grps" ]]; then
        log_change "Reconciliar grupos de cuenta desechable '${du}' -> ${target_groups} (actual: ${cur_grps})"
        record_change
        run_cmd usermod -G "$target_groups" "$du"
      fi
      du_home="$(resolve_user_home "$du")"
      if [[ -n "$du_home" && ! -d "$du_home" ]]; then
        log_change "Crear directorio personal 0700 para cuenta desechable '${du}': ${du_home}"
        record_change
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          up_ensure_empty_home --owner "$(id -u "$du")" --group "$(id -g "$du")" "$du_home"
        fi
      fi
    fi
    _ensure_user_password "$du" "${WC_PASS_VOLATILE_HASH:-}"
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
    local fc_out=""
    fc_out="$(fc-list : file 2>/dev/null || true)"
    src="$(grep -i -m1 "MapleMono.*${w}\.ttf" <<< "$fc_out" | cut -d: -f1 || true)"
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
  install_managed_file "/usr/bin/sddm-rice-sync" "0755" "root:root"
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

  if [[ -n "${WC_SDDM_WALLPAPER}" ]]; then
    if [[ ! -f "${WC_SDDM_WALLPAPER}" ]]; then
      log_warn "Imagen --sddm-wallpaper no encontrada: ${WC_SDDM_WALLPAPER}"
      record_warn
    else
      local wp_dst="${rice_dst}/background.jpg"
      if [[ -f "$wp_dst" ]] && cmp -s "${WC_SDDM_WALLPAPER}" "$wp_dst"; then
        log_ok "Fondo SDDM Rice al día: ${wp_dst}"
      else
        log_change "Fijar fondo SDDM Rice: ${WC_SDDM_WALLPAPER} -> ${wp_dst}"
        record_change
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          mkdir -p "$rice_dst"
          install -m 0644 "${WC_SDDM_WALLPAPER}" "$wp_dst"
          if is_real_system && [[ $EUID -eq 0 ]]; then
            chown root:root "$wp_dst"
          fi
        fi
      fi
    fi
  fi
}

_sync_disposable_users_override() {
  if [[ -n "${WC_DISPOSABLE_USERS_RAW:-}" ]]; then
    local -a disp_override=()
    split_words "${WC_DISPOSABLE_USERS_RAW}" disp_override
    up_set_disposable_users "${disp_override[@]}"
  fi
}

hardware_only_run() {
  echo ""
  log_info "=== Hardware: Intel i915 y OCR global ==="
  step_01_hardware
}

users_only_run() {
  echo ""
  log_info "=== Usuarios: provisión sin /etc/skel, grupos y linger ==="
  _sync_disposable_users_override
  _resolve_password_hashes
  step_01_users
}

amnesic_only_run() {
  echo ""
  log_info "=== Usuarios amnésicos: PAM, UFW, polkit y plantilla ==="
  _sync_disposable_users_override
  _resolve_password_hashes
  step_01_amnesic_users
}

sddm_only_run() {
  echo ""
  log_info "=== SDDM: tema Rice, fuentes y sin autologin ==="
  step_01_sddm
}

step_01_audio_guard() {
  local unit_src unit_mask target_dir home_root wants_dir unit_link unit_name
  unit_src="$(path_join "usr/lib/systemd/user/fluidsynth.service")"
  unit_mask="$(path_join "etc/systemd/user/fluidsynth.service")"
  if [[ -e "$unit_src" || -L "$unit_mask" ]]; then
    if [[ -L "$unit_mask" && "$(readlink "$unit_mask")" == "/dev/null" ]]; then
      log_ok "fluidsynth.service ya enmascarado globalmente."
    else
      log_change "Enmascarar fluidsynth.service globalmente (/etc/systemd/user/fluidsynth.service -> /dev/null)"
      record_change
      if [[ "${WC_DRY_RUN}" != true && "${WC_CHECK_ONLY}" != true ]]; then
        target_dir="$(dirname "$unit_mask")"
        mkdir -p "$target_dir"
        ln -sfn /dev/null "$unit_mask"
        if is_real_system && command -v systemctl >/dev/null 2>&1; then
          systemctl --global mask fluidsynth.service >/dev/null 2>&1 || true
        fi
      fi
    fi
  fi

  # Evitar arranque prematuro de PipeWire/WirePlumber en default.target bajo linger
  # antes de que exista sesión gráfica en seat0 (Arch ya provee socket activation
  # global en /etc/systemd/user/sockets.target.wants/{pipewire,pipewire-pulse}.socket).
  home_root="$(path_join "home")"
  if [[ -d "$home_root" ]]; then
    for wants_dir in "${home_root}"/*/.config/systemd/user/default.target.wants; do
      [[ -d "$wants_dir" ]] || continue
      for unit_name in pipewire.service pipewire-pulse.service filter-chain.service; do
        unit_link="${wants_dir}/${unit_name}"
        [[ -L "$unit_link" || -e "$unit_link" ]] || continue
        log_change "Retirar ${unit_name} de default.target.wants (${unit_link}) para evitar carrera de audio en boot"
        record_change
        if [[ "${WC_DRY_RUN}" != true && "${WC_CHECK_ONLY}" != true ]]; then
          rm -f "$unit_link"
        fi
      done
    done
  fi
}

layer_01_run() {
  echo ""
  log_info "=== [Capa 01] Core: sudoers, secretos, hardware, usuarios, audio y SDDM ==="
  _sync_disposable_users_override
  step_01_sudoers
  step_01_secrets
  step_01_hardware
  _resolve_password_hashes
  step_01_users
  step_01_amnesic_users
  step_01_audio_guard
  step_01_sddm
}
