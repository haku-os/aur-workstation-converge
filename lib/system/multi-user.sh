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

_multi_user_write_disposable_list() {
  local dst="" tmp=""
  local -a disp_non_amnesic=()
  dst="$(path_join "etc/workstation-converge/disposable-users")"

  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t disp_non_amnesic < <(profiles_list_users disposable-non-amnesic)
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/wc-disp-users.XXXXXX")"
  {
    printf '# Managed by workstation-converge (from profiles.yaml)\n'
    local u=""
    for u in "${disp_non_amnesic[@]}"; do
      [[ -n "$u" ]] && printf '%s\n' "$u"
    done
  } > "$tmp"

  if [[ -f "$dst" ]] && cmp -s "$tmp" "$dst"; then
    rm -f "$tmp"
    return 0
  fi

  log_change "Actualizar lista de cuentas desechables en ${dst}"
  record_change
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    install -Dm644 "$tmp" "$dst"
  fi
  rm -f "$tmp"
}

_multi_user_prune_revoked_sudoers() {
  local sdir="" u="" f=""
  local -a revoked=()
  sdir="$(sudoers_dir_path)"
  _sudoers_read test -d "$sdir" || return 0

  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t revoked < <(profiles_list_users revoked-sudo)
  fi
  revoked+=("niri-test" "omarchy-test")

  local -A seen=()
  for u in "${revoked[@]}"; do
    [[ -n "$u" ]] || continue
    [[ -z "${seen["$u"]:-}" ]] || continue
    seen["$u"]=1
    [[ "$u" == "root" || "$u" == "${WC_ADMIN_USER:-}" ]] && continue
    for f in "${sdir}/04_${u}" "${sdir}/zz_04_${u}"; do
      if _sudoers_read test -e "$f" || _sudoers_read test -L "$f"; then
        log_change "Retirar regla sudoers revocada/obsoleta: ${f}"
        record_change
        if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
          rm -f -- "$f"
        fi
      fi
    done
  done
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
  _multi_user_prune_revoked_sudoers

  local -a amnesic_users=()
  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    mapfile -t amnesic_users < <(profiles_list_users amnesic)
  fi
  if (( ${#amnesic_users[@]} > 0 )); then
    sudoers_ensure_file "99_guest-deny" \
      "# Bloqueo total e inapelable de sudo para usuarios amnésicos/sandbox" \
      "guest ALL=(ALL:ALL) !ALL" \
      "sandbox ALL=(ALL:ALL) !ALL"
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
      log_ok "Sin usuarios desechables/amnésicos habilitados en profiles.yaml."
    fi
  else
    log_ok "Usuarios amnésicos desactivados en workstation.yaml (amnesic: false)."
  fi

  if [[ -n "${WC_PROFILES_JSON:-}" ]]; then
    _multi_user_write_disposable_list
  fi

  # Limpiar cualquier semilla *.tar obsoleta de usuarios deshabilitados o no desechables
  local seeds_dir="" u="" seed_file=""
  seeds_dir="$(path_join "var/lib/workstation-converge/home-seeds")"
  if [[ -n "${WC_PROFILES_JSON:-}" && -d "$seeds_dir" ]]; then
    for seed_file in "${seeds_dir}"/*.tar; do
      [[ -f "$seed_file" ]] || continue
      u="$(basename "$seed_file" .tar)"
      if ! jq -e --arg u "$u" '.users[$u] | .enabled == true and .disposable == true' <<< "$WC_PROFILES_JSON" >/dev/null 2>&1; then
        log_change "Retirar semilla obsoleta ${seed_file} (${u} deshabilitado o no desechable)"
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
    if [[ -z "${WC_WALLPAPERS_DIR:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_WALLPAPERS_DIR="$(jq -r '.wallpapers_dir // empty' <<< "$WC_CONVERGE_JSON")"
    fi
    if [[ -z "${WC_WALLPAPERS_REPO:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_WALLPAPERS_REPO="$(jq -r '.wallpapers_repo // empty' <<< "$WC_CONVERGE_JSON")"
    fi
    if [[ -z "${WC_WALLPAPERS_BRANCH:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_WALLPAPERS_BRANCH="$(jq -r '.wallpapers_branch // empty' <<< "$WC_CONVERGE_JSON")"
    fi
    # shellcheck source=../layers/02-wallpapers.sh
    source "${WC_LIB_DIR}/layers/02-wallpapers.sh"
    layer_02_run
  fi

  if [[ "$(_converge_bool layer_04 false)" == "true" ]]; then
    # shellcheck source=../layers/04-desktops.sh
    source "${WC_LIB_DIR}/layers/04-desktops.sh"
    layer_04_run
  fi

  if [[ "$(_converge_bool layer_05 false)" == "true" ]]; then
    if [[ -z "${WC_NVIMS_DIR:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_NVIMS_DIR="$(jq -r '.nvims_dir // empty' <<< "$WC_CONVERGE_JSON")"
    fi
    if [[ -z "${WC_NVIMS_REPOS_RAW:-}" && -n "${WC_CONVERGE_JSON:-}" ]]; then
      WC_NVIMS_REPOS_RAW="$(jq -r '(.nvims_repos // []) | join(" ")' <<< "$WC_CONVERGE_JSON")"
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
