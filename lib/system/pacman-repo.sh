#!/usr/bin/env bash
# ==============================================================================
# system/pacman-repo.sh — Drop-in [haku-arch] y flag de rol padre/hija
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_PACMAN_REPO_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_PACMAN_REPO_LOADED=1

WC_PACMAN_CONFIG_CHANGED="${WC_PACMAN_CONFIG_CHANGED:-false}"

_pacman_repo_json_get() {
  local expr="$1"
  local fallback="${2:-}"
  local val=""
  if [[ -n "${WC_PACMAN_REPO_JSON:-}" ]]; then
    val="$(jq -r "$expr // empty" <<< "$WC_PACMAN_REPO_JSON")"
  fi
  printf '%s\n' "${val:-$fallback}"
}

_pacman_repo_render_dropin() {
  local repo_name="" sig_level="" server=""
  local -a servers=()

  repo_name="$(_pacman_repo_json_get '.repo_name' 'haku-arch')"
  sig_level="$(_pacman_repo_json_get '.sig_level' 'Required DatabaseOptional')"

  if [[ -n "${WC_PACMAN_REPO_JSON:-}" ]]; then
    mapfile -t servers < <(jq -r '.servers[]? // empty' <<< "$WC_PACMAN_REPO_JSON")
  fi
  if (( ${#servers[@]} == 0 )); then
    # shellcheck disable=SC2016
    servers=(
      'https://haku-os.github.io/haku-arch/stable/$arch'
      'https://github.com/haku-os/haku-arch/releases/download/pkg-stable'
    )
  fi

  printf '[%s]\n' "$repo_name"
  printf 'SigLevel = %s\n' "$sig_level"
  for server in "${servers[@]}"; do
    printf 'Server = %s\n' "$server"
  done
}

system_pacman_repo_dropin() {
  local pacman_d_rel="" pacman_d="" dropin_file="" dropin_target="" legacy_dropin="" tmp=""

  pacman_d_rel="$(_pacman_repo_json_get '.pacman_d' '/etc/pacman.d')"
  pacman_d="$(path_join "${pacman_d_rel#/}")"
  dropin_file="$(_pacman_repo_json_get '.dropin_file' 'haku-arch.conf')"
  dropin_target="${pacman_d}/${dropin_file}"
  legacy_dropin="${pacman_d}/omarchy-personal.conf"

  if [[ "$legacy_dropin" != "$dropin_target" && -f "$legacy_dropin" ]]; then
    log_change "Retirar drop-in heredado ${legacy_dropin}"
    record_change
    WC_PACMAN_CONFIG_CHANGED=true
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      rm -f -- "$legacy_dropin"
    fi
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/${dropin_file}.XXXXXX")"
  _pacman_repo_render_dropin > "$tmp"

  if [[ -f "$dropin_target" ]] && cmp -s "$tmp" "$dropin_target"; then
    rm -f "$tmp"
    log_ok "Drop-in ${dropin_target} ya está actualizado."
    return 0
  fi

  log_change "Instalar drop-in de pacman en ${dropin_target}"
  record_change
  WC_PACMAN_CONFIG_CHANGED=true
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    install -Dm644 "$tmp" "$dropin_target"
  fi
  rm -f "$tmp"
}

system_pacman_repo_dev_flag() {
  local pacman_d_rel="" pacman_d="" dev_flag_file="" dev_flag="" legacy_flag="" role=""

  pacman_d_rel="$(_pacman_repo_json_get '.pacman_d' '/etc/pacman.d')"
  pacman_d="$(path_join "${pacman_d_rel#/}")"
  dev_flag_file="$(_pacman_repo_json_get '.dev_flag_file' 'haku-arch-dev.flag')"
  dev_flag="${pacman_d}/${dev_flag_file}"
  legacy_flag="${pacman_d}/omarchy-personal-dev.flag"
  role="${WC_ROLE_RESOLVED:-padre}"

  if [[ "$legacy_flag" != "$dev_flag" && -f "$legacy_flag" ]]; then
    log_change "Retirar flag heredado ${legacy_flag}"
    record_change
    WC_PACMAN_CONFIG_CHANGED=true
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      rm -f -- "$legacy_flag"
    fi
  fi

  case "$role" in
    padre)
      if [[ -f "$dev_flag" ]]; then
        log_ok "Flag de desarrollo ${dev_flag} ya está presente (rol padre)."
        return 0
      fi
      log_change "Crear flag de desarrollo ${dev_flag} (rol padre)"
      record_change
      WC_PACMAN_CONFIG_CHANGED=true
      if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
        mkdir -p -- "$pacman_d"
        touch "$dev_flag"
      fi
      ;;
    hija)
      if [[ -f "$dev_flag" ]]; then
        log_change "Eliminar flag de desarrollo ${dev_flag} (rol hija)"
        record_change
        WC_PACMAN_CONFIG_CHANGED=true
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          rm -f -- "$dev_flag"
        fi
      else
        log_ok "Flag de desarrollo ${dev_flag} ausente (rol hija)."
      fi
      ;;
    *)
      log_err "Rol inválido para el flag de desarrollo: '${role}' (esperado: padre o hija)."
      return 1
      ;;
  esac
}

system_pacman_repo_converge() {
  echo ""
  log_info "=== [Sistema] Repositorio pacman [haku-arch] y flag de rol ==="
  system_pacman_repo_dropin
  system_pacman_repo_dev_flag
}
