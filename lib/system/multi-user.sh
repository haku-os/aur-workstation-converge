#!/usr/bin/env bash
# ==============================================================================
# system/multi-user.sh — Convergencia declarativa multi-usuario (padre/hija,
#                        matriz enabled: true|false, sudoers, hardware,
#                        amnésicos + semillas, SDDM y capas 02/04/05/07)
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_MULTI_USER_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_MULTI_USER_LOADED=1

_workstation_bool() {
  local key="$1"
  local fallback="${2:-true}"
  local val=""
  if [[ -n "${WC_WORKSTATION_JSON:-}" ]]; then
    val="$(jq -r "if has(\"${key}\") then .\"${key}\" else empty end" <<< "$WC_WORKSTATION_JSON")"
  fi
  printf '%s\n' "${val:-$fallback}"
}

_converge_bool() {
  local key="$1"
  local fallback="${2:-false}"
  local val=""
  if [[ -n "${WC_CONVERGE_JSON:-}" ]]; then
    val="$(jq -r "if has(\"${key}\") then .\"${key}\" else empty end" <<< "$WC_CONVERGE_JSON")"
  fi
  printf '%s\n' "${val:-$fallback}"
}

system_multi_user_sudoers() {
  echo ""
  log_info "=== [Sistema] Sudoers declarativo (%wheel y NOPASSWD) ==="
  local sudoers_dir=""
  if [[ -n "${WC_WORKSTATION_JSON:-}" && -z "${WC_SUDOERS_DIR_OVERRIDE:-}" ]]; then
    sudoers_dir="$(jq -r '.sudoers_dir // empty' <<< "$WC_WORKSTATION_JSON")"
    if [[ -n "$sudoers_dir" ]]; then
      WC_SUDOERS_DIR_OVERRIDE="$sudoers_dir"
    fi
  fi

  sudoers_converge false

  if [[ -n "${WC_PROFILES_JSON:-}" ]] && jq -e '.users.guest | .enabled == true and .amnesic != ""' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1; then
    install_managed_file "/etc/sudoers.d/99_guest-deny" "0440" "root:root"
  fi
}

system_multi_user_accounts() {
  # shellcheck source=../layers/01-core.sh
  source "${WC_LIB_DIR}/layers/01-core.sh"

  local -a disabled=()
  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t disabled < <(profiles_list_users disabled)
  fi
  if (( ${#disabled[@]} > 0 )); then
    log_ok "Perfiles deshabilitados (enabled: false) omitidos: ${disabled[*]}"
  fi

  users_only_run

  if [[ "$(_workstation_bool hardware true)" == "true" ]]; then
    hardware_only_run
  else
    log_ok "Hardware desactivado en workstation.yaml (hardware: false)."
  fi

  if [[ "$(_workstation_bool amnesic true)" == "true" ]]; then
    if [[ -n "${WC_DISPOSABLE_USERS_RAW:-}" ]]; then
      amnesic_only_run
    else
      log_ok "Sin usuarios amnésicos habilitados en profiles.yaml."
    fi
  else
    log_ok "Usuarios amnésicos desactivados en workstation.yaml (amnesic: false)."
  fi

  # Limpiar semillas amnésicas obsoletas de usuarios deshabilitados o ya no desechables
  local seeds_dir="" u="" seed_file=""
  seeds_dir="$(path_join "var/lib/workstation-converge/home-seeds")"
  if [[ -n "${WC_PROFILES_JSON:-}" && -d "$seeds_dir" ]]; then
    for u in guest sandbox niri-upstream nyxuri-upstream; do
      seed_file="${seeds_dir}/${u}.tar"
      [[ -f "$seed_file" ]] || continue
      if ! jq -e --arg u "$u" '.users[$u] | .enabled == true and .disposable == true' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1; then
        log_change "Retirar semilla amnésica obsoleta ${seed_file} (${u} deshabilitado o no desechable)"
        record_change
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          rm -f -- "$seed_file"
        fi
      fi
    done
  fi

  step_01_audio_guard

  if [[ "$(_workstation_bool sddm true)" == "true" ]]; then
    sddm_only_run
  else
    log_ok "SDDM desactivado en workstation.yaml (sddm: false)."
  fi
}

system_multi_user_layers() {
  echo ""
  log_info "=== [Sistema] Capas declarativas (02, 04, 05, 07) ==="

  if [[ "$(_converge_bool layer_02 false)" == "true" ]]; then
    if [[ -z "${WC_WALLPAPERS_DIR:-}" ]]; then
      WC_WALLPAPERS_DIR="$(jq -r '.wallpapers_dir // empty' <<< "${WC_CONVERGE_JSON:-{}}")"
    fi
    if [[ -z "${WC_WALLPAPERS_REPO:-}" ]]; then
      WC_WALLPAPERS_REPO="$(jq -r '.wallpapers_repo // empty' <<< "${WC_CONVERGE_JSON:-{}}")"
    fi
    # shellcheck source=../layers/02-wallpapers.sh
    source "${WC_LIB_DIR}/layers/02-wallpapers.sh"
    layer_02_run
  fi

  if [[ "$(_converge_bool layer_04 false)" == "true" ]]; then
    local saved_only_user="${WC_ONLY_USER}"
    # Sin --only-user, layer_04 ejecutaría alexsh aunque esté enabled: false
    if [[ -z "${WC_ONLY_USER}" && -n "${WC_PROFILES_JSON:-}" ]]; then
      if ! jq -e '.users.alexsh.enabled == true' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1; then
        WC_ONLY_USER="niri"
      fi
    fi
    # shellcheck source=../layers/04-desktops.sh
    source "${WC_LIB_DIR}/layers/04-desktops.sh"
    layer_04_run
    WC_ONLY_USER="$saved_only_user"
  fi

  if [[ "$(_converge_bool layer_05 false)" == "true" ]]; then
    if [[ -z "${WC_NVIMS_DIR:-}" ]]; then
      WC_NVIMS_DIR="$(jq -r '.nvims_dir // empty' <<< "${WC_CONVERGE_JSON:-{}}")"
    fi
    if [[ -z "${WC_NVIMS_REPOS_RAW:-}" ]]; then
      WC_NVIMS_REPOS_RAW="$(jq -r '(.nvims_repos // []) | join(" ")' <<< "${WC_CONVERGE_JSON:-{}}")"
    fi
    # shellcheck source=../layers/05-neovim.sh
    source "${WC_LIB_DIR}/layers/05-neovim.sh"
    layer_05_run
  fi

  if [[ "$(_converge_bool layer_07 false)" == "true" ]]; then
    if [[ -z "${WC_TIMERS_RAW:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      local -a raw_timers=() filtered_timers=()
      local unit=""
      mapfile -t raw_timers < <(jq -r '(.timers // [])[]' <<< "$WC_CONVERGE_JSON")
      for unit in "${raw_timers[@]}"; do
        [[ -n "$unit" ]] || continue
        if [[ "$unit" == "sandbox-btrfs-boot-reset.service" && -n "${WC_PROFILES_JSON:-}" ]] &&
          ! jq -e '.users.sandbox.enabled == true' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1; then
          continue
        fi
        filtered_timers+=("$unit")
      done
      WC_TIMERS_RAW="${filtered_timers[*]}"
    fi
    if [[ -z "${WC_OBSOLETE_FORKHUB_CONFS_RAW:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_OBSOLETE_FORKHUB_CONFS_RAW="$(jq -r '(.obsolete_forkhub_confs // []) | join(" ")' <<< "$WC_CONVERGE_JSON")"
    fi
    # shellcheck source=../layers/07-timers.sh
    source "${WC_LIB_DIR}/layers/07-timers.sh"
    layer_07_run
  fi
}

system_multi_user_converge() {
  system_multi_user_sudoers
  system_multi_user_accounts
}
