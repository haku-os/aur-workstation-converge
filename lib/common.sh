#!/usr/bin/env bash
# ==============================================================================
# common.sh — Primitivas compartidas de workstation-converge
# ==============================================================================
# Provee logging estructurado, manejo de --root/--dry-run/--check, instalación
# idempotente de archivos y clonado/actualización de repositorios git.
# Ninguna función hardcodea usuarios, repositorios ni rutas de estación.
# ==============================================================================

set -euo pipefail

if [[ -n "${_WC_COMMON_LOADED:-}" ]]; then
  return 0
fi
_WC_COMMON_LOADED=1

if [[ -t 1 ]]; then
  WC_C_RESET="\033[0m"
  WC_C_INFO="\033[1;34m"
  WC_C_OK="\033[1;32m"
  WC_C_WARN="\033[1;33m"
  WC_C_ERR="\033[1;31m"
else
  WC_C_RESET="" WC_C_INFO="" WC_C_OK="" WC_C_WARN="" WC_C_ERR=""
fi

log_info()   { printf '%b[INFO]%b %s\n' "$WC_C_INFO" "$WC_C_RESET" "$*"; }
log_ok()     { printf '%b[OK]%b   %s\n' "$WC_C_OK" "$WC_C_RESET" "$*"; }
log_change() { printf '%b[DIFF]%b %s\n' "$WC_C_WARN" "$WC_C_RESET" "$*"; }
log_warn()   { printf '%b[WARN]%b %s\n' "$WC_C_WARN" "$WC_C_RESET" "$*" >&2; }
log_err()    { printf '%b[ERR]%b  %s\n' "$WC_C_ERR" "$WC_C_RESET" "$*" >&2; }

record_change() {
  WC_CHANGES=$((WC_CHANGES + 1))
}

record_warn() {
  WC_WARNINGS=$((WC_WARNINGS + 1))
}

path_join() {
  local rel="${1#/}"
  if [[ "${WC_ROOT}" == "/" ]]; then
    printf '/%s\n' "$rel"
  else
    printf '%s/%s\n' "${WC_ROOT%/}" "$rel"
  fi
}

require_flag_val() {
  local flag="$1"
  local remaining="$2"
  local val="${3:-}"
  if (( remaining < 2 )) || [[ -z "$val" || "$val" == -* ]]; then
    log_err "La opción ${flag} requiere un valor."
    return 2
  fi
}

split_words() {
  local raw="${1:-}"
  local -n _out="$2"
  _out=()
  [[ -n "$raw" ]] || return 0
  read -r -a _out <<< "$raw"
}

should_manage_user() {
  [[ -z "${WC_ONLY_USER}" || "${WC_ONLY_USER}" == "$1" ]]
}

run_cmd() {
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    printf '%b[DRY-RUN]%b %s\n' "$WC_C_WARN" "$WC_C_RESET" "$*"
    return 0
  fi
  if ! is_real_system; then
    case "${1:-}" in
      pacman|yay|groupadd|usermod|chgrp)
        log_warn "sandbox (--root=${WC_ROOT}): se omite comando de host: $*"
        return 0
        ;;
    esac
  fi
  "$@"
}

run_as_user() {
  local user="$1"
  shift
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    printf '%b[DRY-RUN]%b (as %s) %s\n' "$WC_C_WARN" "$WC_C_RESET" "$user" "$*"
    return 0
  fi
  if ! is_real_system; then
    case "${1:-}" in
      yay|pacman|makepkg)
        log_warn "sandbox (--root=${WC_ROOT}): se omite comando de host como ${user}: $*"
        return 0
        ;;
    esac
  fi
  if [[ "${WC_ROOT}" == "/" && $EUID -eq 0 && "$user" != "root" ]]; then
    sudo -u "$user" -H "$@"
  else
    "$@"
  fi
}

is_real_system() {
  [[ "${WC_ROOT}" == "/" ]]
}

resolve_admin_user() {
  if [[ -n "${WC_ADMIN_USER}" ]]; then
    printf '%s\n' "${WC_ADMIN_USER}"
    return 0
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    printf '%s\n' "${SUDO_USER}"
    return 0
  fi
  local cur
  cur="$(id -un 2>/dev/null || echo "root")"
  if [[ "$cur" != "root" ]]; then
    printf '%s\n' "$cur"
    return 0
  fi
  awk -F: '$3 >= 1000 && $3 < 60000 { print $1; exit }' "$(path_join "etc/passwd")" 2>/dev/null || printf 'root\n'
}

resolve_user_home() {
  local user="$1"
  local home=""
  if is_real_system; then
    home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6 || true)"
    if [[ -n "$home" ]]; then
      printf '%s\n' "$home"
    else
      printf '/home/%s\n' "$user"
    fi
  else
    local passwd_file
    passwd_file="$(path_join "etc/passwd")"
    if [[ -f "$passwd_file" ]]; then
      awk -F: -v u="$user" '$1 == u { print $6; exit }' "$passwd_file"
    else
      path_join "home/${user}"
    fi
  fi
}

# Instala de forma idempotente un archivo o symlink desde ${WC_ASSETS_DIR}<rel_path>
# hacia $(path_join "<rel_path>").
install_managed_file() {
  local rel_path="$1"
  local mode="${2:-0644}"
  local owner="${3:-root:root}"

  if [[ -z "${WC_ASSETS_DIR}" ]]; then
    return 0
  fi

  local src="${WC_ASSETS_DIR%/}${rel_path}"
  local dst
  dst="$(path_join "$rel_path")"

  if [[ ! -e "$src" && ! -L "$src" ]]; then
    return 0
  fi

  if [[ -L "$src" ]]; then
    local target_link
    target_link="$(readlink "$src")"
    if [[ -L "$dst" && "$(readlink "$dst")" == "$target_link" ]]; then
      return 0
    fi
    log_change "Symlink ${dst} -> ${target_link}"
    record_change
    if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
      return 0
    fi
    mkdir -p "$(dirname "$dst")"
    ln -sfn "$target_link" "$dst"
    return 0
  fi

  if [[ -f "$dst" ]] && cmp -s "$src" "$dst"; then
    if ! is_real_system; then
      return 0
    fi
    local cur_mode
    cur_mode="$(stat -c '%a' "$dst" 2>/dev/null || echo "")"
    if [[ "0${cur_mode}" == "$mode" || "$cur_mode" == "${mode#0}" ]]; then
      return 0
    fi
  fi

  log_change "Archivo ${dst} (${mode} ${owner})"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  if is_real_system && [[ $EUID -eq 0 ]]; then
    install -D -m "$mode" -o "${owner%:*}" -g "${owner#*:}" "$src" "$dst"
  else
    install -D -m "$mode" "$src" "$dst"
  fi
}

# Clona o actualiza (pull --ff-only) un repositorio git con grupo compartido opcional.
ensure_git_repo() {
  local repo_url="$1"
  local target_dir="$2"
  local branch="${3:-}"
  local upstream_url="${4:-}"
  local owner_user="${5:-}"
  local shared_group="${6:-}"

  if [[ -d "${target_dir}/.git" ]]; then
    if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
      local pull_args=(pull --ff-only)
      [[ -n "$branch" ]] && pull_args+=(origin "$branch")
      if [[ -n "$owner_user" ]]; then
        run_as_user "$owner_user" git -C "$target_dir" "${pull_args[@]}" >/dev/null 2>&1 || true
      else
        git -C "$target_dir" "${pull_args[@]}" >/dev/null 2>&1 || true
      fi
    fi
    log_ok "Repositorio al día: ${target_dir}"
    return 0
  fi

  log_change "Clonar ${repo_url}${branch:+ (rama ${branch})} -> ${target_dir}"
  record_change
  if [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]; then
    return 0
  fi

  mkdir -p "$(dirname "$target_dir")"
  local -a clone_cmd=(git clone)
  [[ -n "$branch" ]] && clone_cmd+=(-b "$branch")
  clone_cmd+=("$repo_url" "$target_dir")

  if [[ -n "$owner_user" ]]; then
    run_as_user "$owner_user" "${clone_cmd[@]}"
  else
    "${clone_cmd[@]}"
  fi

  if [[ -n "$upstream_url" ]]; then
    git -C "$target_dir" remote add upstream "$upstream_url" 2>/dev/null || true
    git -C "$target_dir" remote set-url --push upstream DISABLE 2>/dev/null || true
  fi

  if [[ -n "$shared_group" ]] && is_real_system && [[ $EUID -eq 0 ]]; then
    if [[ -n "$owner_user" ]]; then
      chown -R "${owner_user}:${shared_group}" "$target_dir"
    else
      chgrp -R "$shared_group" "$target_dir"
    fi
    chmod -R g+rwX "$target_dir"
    chmod g+s "$target_dir"
    git -C "$target_dir" config core.fileMode false || true
  fi
}

# Comprueba si un paquete está instalado (con stub-friendly PATH).
pkg_installed() {
  pacman -Qi "$1" >/dev/null 2>&1
}

# Valida que exista una única lista de capas solicitadas y la normaliza.
parse_layers() {
  local raw="${1:-all}"
  local -n _layers_out="$2"
  _layers_out=()

  if [[ "$raw" == "all" || -z "$raw" ]]; then
    _layers_out=(01 02 03 04 05 07)
    return 0
  fi

  local IFS=','
  local token
  for token in $raw; do
    case "$token" in
      01|1) _layers_out+=(01) ;;
      02|2) _layers_out+=(02) ;;
      03|3) _layers_out+=(03) ;;
      04|4) _layers_out+=(04) ;;
      05|5) _layers_out+=(05) ;;
      07|7) _layers_out+=(07) ;;
      *)
        log_err "Capa desconocida: '${token}' (válidas: 01, 02, 03, 04, 05, 07, all)."
        return 2
        ;;
    esac
  done
}
