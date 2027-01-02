#!/usr/bin/env bash
# ==============================================================================
# system/pacman-hooks.sh — Hook pre-refresh, convergencia de pacman.conf,
#                          limpieza de hooks huérfanos y sync condicional
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_PACMAN_HOOKS_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_PACMAN_HOOKS_LOADED=1

WC_PACMAN_CONFIG_CHANGED="${WC_PACMAN_CONFIG_CHANGED:-false}"

_hooks_pacman_bin() {
  if [[ -n "${WC_PACMAN_BIN:-}" ]]; then
    "$WC_PACMAN_BIN" "$@"
  else
    pacman "$@"
  fi
}

_hooks_admin_hook_dir() {
  local rel_dir=""
  rel_dir="$(_pacman_repo_json_get '.hook_dir' '.config/omarchy/hooks/pre-refresh-pacman.d')"
  if is_real_system; then
    printf '%s/%s\n' "${WC_ADMIN_HOME%/}" "${rel_dir#/}"
  else
    if [[ "${WC_ADMIN_HOME}" == "${WC_ROOT%/}/"* ]]; then
      printf '%s/%s\n' "${WC_ADMIN_HOME%/}" "${rel_dir#/}"
    else
      path_join "${WC_ADMIN_HOME#/}/${rel_dir#/}"
    fi
  fi
}

_hooks_render_pre_refresh() {
  local pacman_conf_rel="" pacman_d_rel="" repo_name="" dropin_file="" dev_flag_file=""
  local -a ignore_pkgs=() anchors=()

  pacman_conf_rel="$(_pacman_repo_json_get '.pacman_conf' '/etc/pacman.conf')"
  pacman_d_rel="$(_pacman_repo_json_get '.pacman_d' '/etc/pacman.d')"
  repo_name="$(_pacman_repo_json_get '.repo_name' 'haku-arch')"
  dropin_file="$(_pacman_repo_json_get '.dropin_file' 'haku-arch.conf')"
  dev_flag_file="$(_pacman_repo_json_get '.dev_flag_file' 'haku-arch-dev.flag')"

  if [[ -n "${WC_PACMAN_REPO_JSON:-}" ]]; then
    mapfile -t ignore_pkgs < <(jq -r '.ignore_pkgs[]? // empty' <<< "$WC_PACMAN_REPO_JSON")
    mapfile -t anchors < <(jq -r '.include_anchors[]? // empty' <<< "$WC_PACMAN_REPO_JSON")
  fi
  if (( ${#ignore_pkgs[@]} == 0 )); then
    ignore_pkgs=(omarchy-dev omarchy-settings-dev)
  fi
  if (( ${#anchors[@]} == 0 )); then
    anchors=(omarchy core)
  fi

  local ignore_line="${ignore_pkgs[*]}"
  local anchors_line="${anchors[*]}"
  local first_ignore="${ignore_pkgs[0]:-}"

  cat <<INNER_HDR
#!/usr/bin/env bash
set -Eeuo pipefail

PACMAN_CONF="\${PACMAN_CONF:-${pacman_conf_rel}}"
PACMAN_D="\${PACMAN_D:-${pacman_d_rel}}"
REPO_NAME="${repo_name}"
DEV_FLAG="\${DEV_FLAG:-\${PACMAN_D}/${dev_flag_file}}"
DROPIN_PATH="\${DROPIN_PATH:-\${PACMAN_D}/${dropin_file}}"
IGNORE_LINE="${ignore_line}"
FIRST_IGNORE="${first_ignore}"
INCLUDE_ANCHORS="${anchors_line}"
INNER_HDR

  cat <<'INNER_BODY'

if [[ ! -f $PACMAN_CONF ]]; then
  echo "Error: no se encontró $PACMAN_CONF" >&2
  exit 1
fi

TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/pacman.conf.XXXXXX")"
trap 'rm -f "$TMP_FILE"' EXIT

cp "$PACMAN_CONF" "$TMP_FILE"

# (1) Remove legacy inline [repo_name] / [omarchy-personal] sections and legacy Include lines.
for legacy_repo in "$REPO_NAME" "omarchy-personal"; do
  if grep -qE "^[[:space:]]*\\[${legacy_repo}\\]" "$TMP_FILE"; then
    awk -v repo="$legacy_repo" '
      BEGIN { skipping = 0 }
      $0 ~ "^[[:space:]]*\\[" repo "\\]" { skipping = 1; next }
      skipping && /^[[:space:]]*\[/ { skipping = 0 }
      skipping && /^[[:space:]]*$/ { skipping = 0; next }
      !skipping { print }
    ' "$TMP_FILE" > "${TMP_FILE}.migrated"
    mv "${TMP_FILE}.migrated" "$TMP_FILE"
  fi
done
if grep -qE "^[[:space:]]*Include[[:space:]]*=[[:space:]]*.*/omarchy-personal\.conf[[:space:]]*$" "$TMP_FILE"; then
  grep -vE "^[[:space:]]*Include[[:space:]]*=[[:space:]]*.*/omarchy-personal\.conf[[:space:]]*$" "$TMP_FILE" > "${TMP_FILE}.migrated" || true
  mv "${TMP_FILE}.migrated" "$TMP_FILE"
fi

# (2) Ensure Include = $DROPIN_PATH before the first matching anchor section.
INCLUDE_LINE="Include = ${DROPIN_PATH}"
if ! grep -qF "$INCLUDE_LINE" "$TMP_FILE"; then
  inserted_include=false
  for anchor in $INCLUDE_ANCHORS; do
    if grep -qE "^[[:space:]]*\\[${anchor}\\]" "$TMP_FILE"; then
      awk -v inc="$INCLUDE_LINE" -v anchor="$anchor" '
        !inserted && $0 ~ "^[[:space:]]*\\[" anchor "\\]" { print inc; inserted = 1 }
        { print }
      ' "$TMP_FILE" > "${TMP_FILE}.inc"
      mv "${TMP_FILE}.inc" "$TMP_FILE"
      inserted_include=true
      break
    fi
  done
  if [[ $inserted_include != "true" ]]; then
    printf '%s\n' "$INCLUDE_LINE" >> "$TMP_FILE"
  fi
fi

# (3) When the dev flag exists, ensure IgnorePkg follows [options].
if [[ -f $DEV_FLAG && -n $IGNORE_LINE ]]; then
  if [[ -z $FIRST_IGNORE ]] || ! grep -qE "^[[:space:]]*IgnorePkg.*${FIRST_IGNORE}" "$TMP_FILE"; then
    awk -v line="IgnorePkg = ${IGNORE_LINE}" '
      { print }
      !inserted && /^[[:space:]]*\[options\]/ {
        print line
        inserted = 1
      }
    ' "$TMP_FILE" > "${TMP_FILE}.ign"
    mv "${TMP_FILE}.ign" "$TMP_FILE"
  fi
fi

if ! cmp -s "$TMP_FILE" "$PACMAN_CONF"; then
  install -m 644 "$TMP_FILE" "$PACMAN_CONF"
fi
INNER_BODY
}

system_pacman_hooks_ensure_pre_refresh() {
  local hook_dir="" hook_name="" hook_file="" tmp_hook=""
  hook_dir="$(_hooks_admin_hook_dir)"
  hook_name="$(_pacman_repo_json_get '.hook_file' '10-haku-arch')"
  hook_file="${hook_dir}/${hook_name}"

  tmp_hook="$(mktemp "${TMPDIR:-/tmp}/${hook_name}.XXXXXX")"
  _hooks_render_pre_refresh > "$tmp_hook"
  chmod +x "$tmp_hook"

  if [[ -f "$hook_file" ]] && cmp -s "$tmp_hook" "$hook_file"; then
    rm -f "$tmp_hook"
    log_ok "Hook pre-refresh ${hook_file} ya está actualizado."
    return 0
  fi

  log_change "Instalar hook pre-refresh en ${hook_file}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    rm -f "$tmp_hook"
    return 0
  fi

  mkdir -p -- "$hook_dir"
  if is_real_system && [[ $EUID -eq 0 && "${WC_ADMIN_USER}" != "root" ]] && id "${WC_ADMIN_USER}" >/dev/null 2>&1; then
    local admin_grp=""
    admin_grp="$(id -gn "${WC_ADMIN_USER}")"
    chown "${WC_ADMIN_USER}:${admin_grp}" "$hook_dir"
    install -m 0755 -o "${WC_ADMIN_USER}" -g "$admin_grp" "$tmp_hook" "$hook_file"
  else
    install -m 0755 "$tmp_hook" "$hook_file"
  fi
  rm -f "$tmp_hook"
}

system_pacman_hooks_converge_conf() {
  local pacman_conf_rel="" pacman_d_rel="" dropin_file="" dev_flag_file=""
  local pacman_conf="" pacman_d="" dropin_logical="" dev_flag_real=""
  local tmp_pc="" tmp_hook=""

  pacman_conf_rel="$(_pacman_repo_json_get '.pacman_conf' '/etc/pacman.conf')"
  pacman_d_rel="$(_pacman_repo_json_get '.pacman_d' '/etc/pacman.d')"
  dropin_file="$(_pacman_repo_json_get '.dropin_file' 'haku-arch.conf')"
  dev_flag_file="$(_pacman_repo_json_get '.dev_flag_file' 'haku-arch-dev.flag')"

  pacman_conf="$(path_join "${pacman_conf_rel#/}")"
  pacman_d="$(path_join "${pacman_d_rel#/}")"
  dropin_logical="${pacman_d_rel}/${dropin_file}"
  dev_flag_real="${pacman_d}/${dev_flag_file}"

  if [[ ! -f "$pacman_conf" ]]; then
    log_ok "${pacman_conf} ausente; se omite convergencia de pacman.conf."
    return 0
  fi

  tmp_pc="$(mktemp "${TMPDIR:-/tmp}/pacman.conf.cand.XXXXXX")"
  tmp_hook="$(mktemp "${TMPDIR:-/tmp}/hook.cand.XXXXXX")"
  cp "$pacman_conf" "$tmp_pc"
  _hooks_render_pre_refresh > "$tmp_hook"
  chmod +x "$tmp_hook"

  local effective_dev_flag="$dev_flag_real"
  local tmp_flag_dir=""
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    tmp_flag_dir="$(mktemp -d "${TMPDIR:-/tmp}/wc-devflag.XXXXXX")"
    effective_dev_flag="${tmp_flag_dir}/${dev_flag_file}"
    if [[ "${WC_ROLE_RESOLVED:-padre}" == "padre" ]]; then
      touch "$effective_dev_flag"
    fi
  fi

  env \
    PACMAN_CONF="$tmp_pc" \
    PACMAN_D="$pacman_d" \
    DROPIN_PATH="$dropin_logical" \
    DEV_FLAG="$effective_dev_flag" \
    bash "$tmp_hook"

  if ! cmp -s "$pacman_conf" "$tmp_pc"; then
    log_change "Converger ${pacman_conf} mediante hook pre-refresh"
    record_change
    WC_PACMAN_CONFIG_CHANGED=true
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      install -m 644 "$tmp_pc" "$pacman_conf"
    fi
  else
    log_ok "${pacman_conf} ya está convergido."
  fi

  rm -f "$tmp_pc" "$tmp_hook"
  if [[ -n "$tmp_flag_dir" ]]; then
    rm -rf "$tmp_flag_dir"
  fi
}

system_pacman_hooks_cleanup_orphans() {
  local hook=""
  hook="$(path_join "etc/pacman.d/hooks/spicetify-permissions.hook")"

  [[ -e "$hook" ]] || {
    log_ok "Sin hooks huérfanos legados en /etc/pacman.d/hooks."
    return 0
  }

  if [[ -n "${WC_PACMAN_BIN:-}" ]] || command -v pacman >/dev/null 2>&1; then
    if _hooks_pacman_bin -Qo "$hook" >/dev/null 2>&1; then
      log_ok "Hook ${hook} pertenece a un paquete instalado; se conserva."
      return 0
    fi
  fi

  log_change "Eliminar hook huérfano legado ${hook}"
  record_change
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    rm -f -- "$hook"
  fi
}

system_pacman_hooks_sync_db() {
  local sync_db_rel="" sync_db="" repo_name=""
  sync_db_rel="$(_pacman_repo_json_get '.sync_db' '/var/lib/pacman/sync/haku-arch.db')"
  sync_db="$(path_join "${sync_db_rel#/}")"
  repo_name="$(_pacman_repo_json_get '.repo_name' 'haku-arch')"

  if [[ "${WC_PACMAN_CONFIG_CHANGED}" == true || ! -f "$sync_db" ]]; then
    log_change "Sincronizar base de datos [${repo_name}] con pacman -Sy"
    record_change
    if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
      return 0
    fi
    if [[ -n "${WC_PACMAN_BIN:-}" ]]; then
      "$WC_PACMAN_BIN" -Sy --noconfirm
    elif is_real_system && command -v pacman >/dev/null 2>&1; then
      pacman -Sy --noconfirm
    else
      log_warn "sandbox/sin pacman: se omite pacman -Sy."
    fi
  else
    log_ok "Base de datos de pacman [${repo_name}] ya sincronizada."
  fi
}

system_pacman_hooks_converge() {
  echo ""
  log_info "=== [Sistema] Hooks de pacman, pacman.conf y sincronización ==="
  system_pacman_hooks_ensure_pre_refresh
  system_pacman_hooks_converge_conf
  system_pacman_hooks_cleanup_orphans
  system_pacman_hooks_sync_db
}
