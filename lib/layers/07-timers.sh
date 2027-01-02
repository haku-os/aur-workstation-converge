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
    local u wants_dir wants_link
    wants_dir="$(path_join "etc/systemd/system/multi-user.target.wants")"
    for u in "${units[@]}"; do
      wants_link="${wants_dir}/${u}"
      if [[ -L "$wants_link" || -f "$wants_link" ]]; then
        log_ok "Unidad habilitada (sandbox): ${u}"
      else
        log_change "Habilitar unidad systemd (sandbox): ${u}"
        record_change
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          install -d -m 755 "$wants_dir"
          ln -sfn "/usr/lib/systemd/system/${u}" "$wants_link"
        fi
      fi
    done
    return 0
  fi

  command -v systemctl >/dev/null 2>&1 || {
    log_warn "systemctl no disponible; se omite activación de timers."
    record_warn
    return 0
  }

  local unit_en="" list_out="" units_changed=false

  for unit_en in "${units[@]}"; do
    if [[ "$unit_en" == "sandbox-btrfs-boot-reset.service" ]] && ! should_manage_user "sandbox"; then
      continue
    fi
    list_out="$(systemctl list-unit-files "$unit_en" --no-legend 2>/dev/null || true)"
    if [[ -z "$list_out" ]]; then
      log_ok "Unidad opcional no instalada; se omite: ${unit_en}"
      continue
    fi
    if ! systemctl is-enabled --quiet "$unit_en" 2>/dev/null; then
      log_change "Habilitar unidad systemd: ${unit_en}"
      record_change
      units_changed=true
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        systemctl daemon-reload
        systemctl enable --now "$unit_en" 2>/dev/null || systemctl enable "$unit_en" 2>/dev/null || true
      fi
    else
      log_ok "Unidad habilitada: ${unit_en}"
    fi
  done

  if [[ "$units_changed" == true && "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    systemctl daemon-reload
    if command -v udevadm >/dev/null 2>&1; then
      udevadm control --reload-rules || true
    fi
  fi
}

layer_07_run() {
  echo ""
  log_info "=== [Capa 07] forkhub (dúo externo) y timers systemd ==="
  step_07_verify_forkhub
  step_07_enable_timers
}
