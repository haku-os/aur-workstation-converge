#!/usr/bin/env bash
# ==============================================================================
# system/storage.sh — Almacenamiento compartido ($ZROOT) y permisos de workspace
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_STORAGE_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_STORAGE_LOADED=1

_storage_json_get() {
  local expr="$1"
  local fallback="${2:-}"
  local val=""
  if [[ -n "${WC_STORAGE_JSON:-}" ]]; then
    val="$(jq -r "$expr // empty" <<< "$WC_STORAGE_JSON")"
  fi
  printf '%s\n' "${val:-$fallback}"
}

_workspace_json_get() {
  local expr="$1"
  local fallback="${2:-}"
  local val=""
  if [[ -n "${WC_WORKSPACE_JSON:-}" ]]; then
    val="$(jq -r "$expr // empty" <<< "$WC_WORKSPACE_JSON")"
  fi
  printf '%s\n' "${val:-$fallback}"
}

_storage_has_required_acls() {
  local target="$1"
  local group="$2"
  local acls=""
  command -v getfacl >/dev/null 2>&1 || return 1
  acls="$(getfacl -p "$target" 2>/dev/null)" || return 1
  grep -qx "group:${group}:rwx" <<< "$acls" &&
    grep -qx "default:group:${group}:rwx" <<< "$acls"
}

system_storage_ensure_zroot() {
  local zroot_rel="" owner="" group="" mode="" monitoring="" shared_bin=""
  zroot_rel="$(_storage_json_get '.zroot' '/z')"
  owner="$(_storage_json_get '.owner' 'root')"
  group="$(_storage_json_get '.group' 'wheel')"
  mode="$(_storage_json_get '.mode' '2770')"
  monitoring="$(_storage_json_get '.monitoring' 'false')"
  shared_bin="$(_storage_json_get '.bin' '/usr/bin/shared_dir')"

  if [[ "$group" != "wheel" ]]; then
    log_err "storage.group='${group}' no es compatible con el contrato shared_dir (esperado: wheel)."
    return 1
  fi
  if [[ "$mode" != "2770" ]]; then
    log_err "storage.mode='${mode}' no es compatible con el contrato shared_dir (esperado: 2770)."
    return 1
  fi

  local zroot=""
  zroot="$(path_join "${zroot_rel#/}")"
  local expected_owner="${owner}:${group}"
  local needs_converge=false

  if [[ ! -d "$zroot" ]]; then
    log_change "Crear directorio raíz compartido ${zroot}"
    record_change
    needs_converge=true
  else
    if is_real_system || [[ $EUID -eq 0 ]]; then
      local cur_owner=""
      cur_owner="$(stat -c '%U:%G' "$zroot" 2>/dev/null || true)"
      if [[ "$cur_owner" != "$expected_owner" ]]; then
        log_change "Asignar propietario ${expected_owner} a ${zroot} (actual: ${cur_owner})"
        record_change
        needs_converge=true
      fi
    fi

    local cur_mode=""
    cur_mode="$(stat -c '%a' "$zroot" 2>/dev/null || true)"
    if [[ "$cur_mode" != "$mode" ]]; then
      log_change "Ajustar permisos de ${zroot} a ${mode} (actual: ${cur_mode})"
      record_change
      needs_converge=true
    fi

    if command -v getfacl >/dev/null 2>&1 && { is_real_system || [[ $EUID -eq 0 ]] || getent group "$group" >/dev/null 2>&1; }; then
      if ! _storage_has_required_acls "$zroot" "$group"; then
        log_change "Configurar ACLs requeridas (group:${group}:rwx y default) en ${zroot}"
        record_change
        needs_converge=true
      fi
    fi
  fi

  if [[ "$needs_converge" != true ]]; then
    log_ok "Raíz compartida ${zroot} ya está convergida (${expected_owner}, ${mode}, ACLs)."
    return 0
  fi

  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  if is_real_system && [[ -x "$shared_bin" ]]; then
    local -a sd_args=()
    if [[ "$monitoring" != "true" ]]; then
      sd_args+=(--no-monitoring)
    fi
    sd_args+=(--owner "$owner" "$zroot")
    "$shared_bin" "${sd_args[@]}"
  else
    install -d -m "$mode" "$zroot"
    if is_real_system || [[ $EUID -eq 0 ]]; then
      chown "${owner}:${group}" "$zroot"
    fi
    chmod "$mode" "$zroot"
    if command -v setfacl >/dev/null 2>&1; then
      if is_real_system || [[ $EUID -eq 0 ]] || getent group "$group" >/dev/null 2>&1; then
        setfacl -m "g:${group}:rwx" "$zroot" 2>/dev/null || true
        setfacl -d -m "g:${group}:rwx" "$zroot" 2>/dev/null || true
      fi
    fi
  fi
}

_storage_detect_workspace_drift() {
  local ws_dir="$1"
  local group="$2"
  local top_group="" acls="" drift_file="" drift_dir=""

  if is_real_system || [[ $EUID -eq 0 ]]; then
    top_group="$(stat -c '%G' "$ws_dir" 2>/dev/null || true)"
    if [[ "$top_group" != "$group" ]]; then
      printf 'grupo raíz no es %s (%s)\n' "$group" "$top_group"
      return 0
    fi
  fi

  if [[ ! -g "$ws_dir" ]]; then
    printf 'setgid ausente en directorio raíz\n'
    return 0
  fi

  if command -v getfacl >/dev/null 2>&1 && { is_real_system || [[ $EUID -eq 0 ]] || getent group "$group" >/dev/null 2>&1; }; then
    acls="$(getfacl -p "$ws_dir" 2>/dev/null || true)"
    if ! grep -q "^default:group:${group}:rwx" <<< "$acls"; then
      printf 'ACL default:group:%s:rwx ausente en directorio raíz\n' "$group"
      return 0
    fi
  fi

  if is_real_system || [[ $EUID -eq 0 ]]; then
    drift_file="$(find "$ws_dir" -not -group "$group" -print -quit 2>/dev/null || true)"
    if [[ -n "$drift_file" ]]; then
      printf 'archivo o carpeta sin grupo %s: %s\n' "$group" "$drift_file"
      return 0
    fi
  fi

  drift_dir="$(find "$ws_dir" -type d -not -perm -2000 -print -quit 2>/dev/null || true)"
  if [[ -n "$drift_dir" ]]; then
    printf 'directorio sin bit setgid: %s\n' "$drift_dir"
    return 0
  fi
}

system_storage_workspace_perms() {
  local zroot_rel="" ws_rel="" group="" ws_dir="" drift_reason=""
  zroot_rel="$(_storage_json_get '.zroot' '/z')"
  ws_rel="$(_workspace_json_get '.dir' 'pj-omarchy')"
  group="$(_storage_json_get '.group' 'wheel')"
  ws_dir="$(path_join "${zroot_rel#/}/${ws_rel#/}")"

  if [[ ! -d "$ws_dir" ]]; then
    log_ok "${ws_dir} no existe todavía; se omite reconciliación de permisos de workspace."
    return 0
  fi

  drift_reason="$(_storage_detect_workspace_drift "$ws_dir" "$group")"
  if [[ -z "$drift_reason" ]]; then
    log_ok "Permisos y ACLs de ${ws_dir} ya están convergidos."
    return 0
  fi

  log_change "Reconciliar permisos y ACLs en ${ws_dir} (${drift_reason})"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  if is_real_system || [[ $EUID -eq 0 ]]; then
    chown -R "${WC_ADMIN_USER}:${group}" "$ws_dir"
  fi
  find "$ws_dir" -type d -exec chmod g+rwxs {} +
  find "$ws_dir" -type f -exec chmod g+rw {} +
  if command -v setfacl >/dev/null 2>&1; then
    setfacl -R -m "g:${group}:rwx" "$ws_dir" 2>/dev/null || true
    setfacl -R -d -m "g:${group}:rwx" "$ws_dir" 2>/dev/null || true
  fi
}

system_storage_ensure_base_packages() {
  [[ -n "${WC_STORAGE_JSON:-}" ]] || return 0
  [[ "${WC_SKIP_PACKAGES:-false}" == true || "${RF_SKIP_SYSTEM_PACKAGES:-0}" == "1" ]] && return 0

  local pac_bin="${WC_PACMAN_BIN:-pacman}"
  if [[ -z "${WC_PACMAN_BIN:-}" ]] && ! command -v pacman >/dev/null 2>&1; then
    return 0
  fi

  local pkg=""
  local -a missing=()
  while IFS= read -r pkg; do
    [[ -n "$pkg" ]] || continue
    if ! "$pac_bin" -Qi "$pkg" >/dev/null 2>&1; then
      missing+=("$pkg")
    fi
  done < <(jq -r '(.base_packages // [])[]' <<< "$WC_STORAGE_JSON")

  if (( ${#missing[@]} == 0 )); then
    return 0
  fi

  log_change "Instalar paquetes base de almacenamiento: ${missing[*]}"
  record_change
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    "$pac_bin" -S --needed --noconfirm "${missing[@]}"
  fi
}

system_storage_workspace_symlinks() {
  [[ -n "${WC_WORKSPACE_JSON:-}" ]] || return 0
  local zroot_rel="" ws_rel="" zroot="" ws_dir=""
  zroot_rel="$(_storage_json_get '.zroot' '/z')"
  ws_rel="$(_workspace_json_get '.dir' 'pj-omarchy')"
  zroot="$(path_join "${zroot_rel#/}")"
  ws_dir="$(path_join "${zroot_rel#/}/${ws_rel#/}")"

  local link_rel="" target_rel="" link_path="" target_path="" cur_target=""
  while IFS=$'\t' read -r link_rel target_rel; do
    [[ -n "$link_rel" && -n "$target_rel" ]] || continue
    link_path="${zroot}/${link_rel#/}"
    target_path="${ws_dir}/${target_rel#/}"

    if [[ -d "$link_path" && ! -L "$link_path" ]]; then
      log_err "La ruta '${link_path}' es un directorio real y no un enlace simbólico; no se sobrescribirá."
      return 1
    fi

    if [[ ! -e "$target_path" ]]; then
      log_ok "Destino de symlink ${target_path} no existe todavía; se omite ${link_path}."
      continue
    fi

    if [[ -L "$link_path" ]]; then
      cur_target="$(readlink "$link_path")"
      if [[ "$cur_target" == "$target_path" ]]; then
        log_ok "Symlink ${link_path} -> ${target_path} ya está convergido."
        continue
      fi
    fi

    log_change "Converger symlink ${link_path} -> ${target_path}"
    record_change
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      ln -sfn "$target_path" "$link_path"
    fi
  done < <(jq -r '(.symlinks // [])[] | [.link, .target] | @tsv' <<< "$WC_WORKSPACE_JSON")
}

system_storage_converge() {
  echo ""
  log_info "=== [Sistema] Almacenamiento compartido y permisos de workspace ==="
  system_storage_ensure_base_packages
  system_storage_ensure_zroot
  if [[ "${WC_ROLE_RESOLVED:-padre}" == "padre" ]]; then
    system_storage_workspace_perms
    system_storage_workspace_symlinks
  fi
}
