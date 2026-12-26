#!/usr/bin/env bash
# ==============================================================================
# 07-timers.sh — Capa 07: verificación de forkhub y activación de timers systemd
# ==============================================================================
# forkhub vive en su propio dúo (haku-os/aur-forkhub / aur-forkhub-arch).
# Esta capa solo verifica su presencia, limpia definiciones obsoletas indicadas
# por parámetro y habilita los timers recibidos vía --timers.
# ==============================================================================

set -euo pipefail

step_07_verify_forkhub() {
  if command -v forkhub >/dev/null 2>&1; then
    log_ok "Dúo externo disponible: forkhub ($(command -v forkhub))"
  else
    log_warn "forkhub no está instalado en PATH (paquete forkhub / aur-forkhub-arch)."
    record_warn
  fi

  local -a obsolete=()
  split_words "${WC_OBSOLETE_FORKHUB_CONFS_RAW}" obsolete
  local fname target
  for fname in "${obsolete[@]}"; do
    target="$(path_join "etc/forkhub/repos.d/${fname}")"
    if [[ -e "$target" || -L "$target" ]]; then
      log_change "Retirar definición obsoleta de forkhub: ${target}"
      record_change
      run_cmd rm -f "$target"
    fi
  done
}

step_07_enable_timers() {
  local -a units=()
  split_words "${WC_TIMERS_RAW}" units
  if [[ ${#units[@]} -eq 0 ]]; then
    log_ok "Sin unidades systemd especificadas (--timers)."
    return 0
  fi

  if ! is_real_system; then
    local u
    for u in "${units[@]}"; do
      log_change "Habilitar unidad systemd (sandbox): ${u}"
      record_change
    done
    return 0
  fi

  command -v systemctl >/dev/null 2>&1 || {
    log_warn "systemctl no disponible; se omite activación de timers."
    record_warn
    return 0
  }

  run_cmd systemctl daemon-reload

  local unit_en
  for unit_en in "${units[@]}"; do
    if [[ "$unit_en" == "sandbox-btrfs-boot-reset.service" ]] && ! should_manage_user "sandbox"; then
      continue
    fi
    if ! systemctl is-enabled --quiet "$unit_en" 2>/dev/null; then
      log_change "Habilitar unidad systemd: ${unit_en}"
      record_change
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        systemctl enable --now "$unit_en" 2>/dev/null || systemctl enable "$unit_en" 2>/dev/null || true
      fi
    else
      log_ok "Unidad habilitada: ${unit_en}"
    fi
  done

  if [[ -f /etc/rclone/rclone.conf ]] && ! systemctl is-active --quiet rclone-gdrive-mount.service 2>/dev/null; then
    log_change "Iniciar rclone-gdrive-mount.service"
    record_change
    run_cmd systemctl start rclone-gdrive-mount.service || true
  fi

  if command -v udevadm >/dev/null 2>&1; then
    run_cmd udevadm control --reload-rules || true
  fi
}

layer_07_run() {
  echo ""
  log_info "=== [Capa 07] forkhub (dúo externo) y timers systemd ==="
  step_07_verify_forkhub
  step_07_enable_timers
}
