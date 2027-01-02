#!/usr/bin/env bash
# ==============================================================================
# system/remove-user.sh — Eliminación protegida de cuentas locales
# ==============================================================================
# Preserva 100% de las salvaguardas de seguridad:
#   - TTY real obligatorio (rechaza stdin/stdout redirigidos)
#   - Contraseña independiente en /etc/haku/remove-user.hash (root:root 0600,
#     sha512-crypt salteado con openssl passwd -6)
#   - Protección incondicional de root, invocador/SUDO_USER, UID < 1000, 65534
#   - Verificación de HOME canónico, propiedad UID, sin montajes activos
#   - Verificación de sesiones activas (loginctl), stop user@<uid>, 0 procesos
#   - Confirmación explícita escribiendo el nombre del usuario en /dev/tty
#   - Limpieza de subvolúmenes Btrfs (sandbox), sudoers.d y home-seeds
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SYS_REMOVE_USER_LOADED:-}" ]]; then
  return 0
fi
_WC_SYS_REMOVE_USER_LOADED=1

remove_user_error() {
  printf 'remove-user: %s\n' "$*" >&2
  return 1
}

remove_user_require_tty() {
  if [[ -t 0 && -t 1 ]] && { : < /dev/tty; } 2>/dev/null; then
    return 0
  fi
  remove_user_error "se requiere un terminal interactivo; no se acepta entrada redirigida."
}

remove_user_read_secret() {
  local -n secret="$1"
  local prompt="$2"

  IFS= read -rs -p "$prompt" secret < /dev/tty || return 1
  printf '\n' >&2
  [[ -n "$secret" ]] || remove_user_error "la contraseña no puede estar vacía."
}

remove_user_init_hash() (
  local path="$1" password="" repeated="" temp=""

  if [[ -e "$path" || -L "$path" ]]; then
    remove_user_error "ya existe $path; no se sobrescribirá."
    return 1
  fi
  remove_user_read_secret password "Nueva contraseña independiente de sudo: "
  remove_user_read_secret repeated "Repite la contraseña: "
  if [[ "$password" != "$repeated" ]]; then
    remove_user_error "las contraseñas no coinciden."
    return 1
  fi
  umask 077
  temp="$(mktemp -- "${path}.XXXXXXXXXX")"
  trap 'rm -f -- "$temp"' EXIT
  printf '%s\n' "$password" | openssl passwd -6 -stdin > "$temp"
  ln -T -- "$temp" "$path"
  printf 'Contraseña configurada en %s (0600).\n' "$path"
)

remove_user_authenticate() {
  local path="$1" stored="" password="" salt="" attempt=""
  local pattern='^[$]6[$]([A-Za-z0-9./]{1,16})[$][A-Za-z0-9./]{86}$'

  if [[ ! -f "$path" || -L "$path" ]]; then
    remove_user_error "falta $path; ejecuta workstation-remove-user init."
    return 1
  fi
  if [[ "$(stat -c '%u:%g:%a' -- "$path")" != "0:0:600" ]]; then
    remove_user_error "$path debe pertenecer a root:root y tener modo 0600."
    return 1
  fi
  stored="$(< "$path")"
  if [[ ! "$stored" =~ $pattern ]]; then
    remove_user_error "$path no contiene un hash sha512-crypt válido."
    return 1
  fi
  salt="${BASH_REMATCH[1]}"
  remove_user_read_secret password "Contraseña de remove-user: " || return 1
  attempt="$(printf '%s\n' "$password" | openssl passwd -6 -salt "$salt" -stdin)"
  [[ "$attempt" == "$stored" ]] || remove_user_error "contraseña incorrecta."
}

remove_user_validate_target() {
  local user="$1" invoker="$2"
  if [[ ! "$user" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    remove_user_error "nombre de usuario local inválido."
  elif [[ "$user" == "$invoker" || "$user" == "root" ]]; then
    remove_user_error "cuenta protegida: $user."
  fi
}

remove_user_check_home() {
  local user="$1" uid="$2" home="$3" mounted="" mounts=""
  local passwd_file="${WC_REMOVE_USER_PASSWD:-/etc/passwd}"
  local home_root="${WC_REMOVE_USER_HOME_ROOT:-/home}"

  if [[ ! "$uid" =~ ^[0-9]+$ ]] || (( uid < 1000 || uid == 65534 || uid == ${SUDO_UID:-0} )); then
    remove_user_error "UID protegido: $uid."
    return 1
  fi
  if [[ "$home" != "${home_root%/}/${user}" || "$(realpath -m -- "$home")" != "$home" ]] ||
    ! awk -F: -v uid="$uid" -v home="$home" '
      $3 == uid || $6 == home { count++ } END { exit(count != 1) }
    ' "$passwd_file"; then
    remove_user_error "HOME no canónico o cuenta compartida: $home."
    return 1
  fi
  if [[ -e "$home" ]]; then
    if [[ ! -d "$home" || "$(stat -c %u -- "$home")" != "$uid" ]]; then
      remove_user_error "HOME no pertenece a la cuenta: $home."
      return 1
    fi
  fi
  mounts="$(findmnt --noheadings --raw --output TARGET)" || return 1
  while IFS= read -r mounted; do
    if [[ "$mounted" == "$home" || "$mounted" == "$home/"* ]]; then
      remove_user_error "desmonta $mounted antes de eliminar la cuenta."
      return 1
    fi
  done <<< "$mounts"
}

remove_user_stop_linger() {
  local user="$1" uid="$2" sessions="" status=0

  sessions="$(loginctl show-user "$uid" --property=Sessions --value 2>/dev/null)" || status=$?
  if [[ -n "$sessions" ]]; then
    remove_user_error "cierra las sesiones de ${user} antes de eliminar la cuenta."
    return 1
  fi
  if (( status != 0 )) && [[ -e "/run/user/$uid" || -e "/var/lib/systemd/linger/$user" ]]; then
    remove_user_error "no se pudo comprobar el estado de sesión de ${user}."
    return 1
  fi
  loginctl disable-linger "$user" 2>/dev/null || true
  if [[ -d "/run/user/$uid" ]]; then
    systemctl stop "user@${uid}.service"
  fi
  status=0
  pgrep -u "$uid" >/dev/null || status=$?
  if (( status != 1 )); then
    remove_user_error "${user} aún tiene procesos en ejecución."
    return 1
  fi
}

remove_user_delete_subvolume() {
  local path="$1"
  [[ -e "$path" ]] || return 0
  if [[ ! -d "$path" || -L "$path" ]] || ! btrfs subvolume delete -- "$path"; then
    remove_user_error "no se pudo eliminar el subvolumen $path."
    return 1
  fi
}

remove_user_confirm_and_delete() {
  local user="$1" account="" uid="" home="" usage="" confirmation=""
  local golden="/home/.sandbox-golden"

  account="$(getent -s files passwd "$user")" || {
    remove_user_error "no existe la cuenta local $user."
    return 1
  }
  IFS=: read -r _ _ uid _ _ home _ <<< "$account"
  remove_user_check_home "$user" "$uid" "$home"

  if [[ -d "$home" ]]; then
    usage="$(du -shx -- "$home")"
    printf 'HOME a eliminar: %s\n' "$usage"
  else
    printf 'HOME a eliminar: %s (no existe)\n' "$home"
  fi
  if [[ "$user" == "sandbox" && -d "$golden" && ! -L "$golden" ]]; then
    usage="$(du -shx -- "$golden")"
    printf 'Plantilla Btrfs a eliminar: %s (puede compartir bloques con HOME)\n' "$usage"
  fi
  printf 'Esto elimina la cuenta %s y sus archivos (incluido el estado de packs).\n' "$user"
  IFS= read -r -p "Escribe ${user} para confirmar: " confirmation < /dev/tty || return 1
  if [[ "$confirmation" != "$user" ]]; then
    remove_user_error "eliminación cancelada."
    return 1
  fi

  remove_user_stop_linger "$user" "$uid"
  remove_user_check_home "$user" "$uid" "$home"
  if [[ "$user" == "sandbox" ]]; then
    systemctl disable --now sandbox-btrfs-boot-reset.service 2>/dev/null || true
    if [[ -d "$home" ]] && btrfs subvolume show "$home" >/dev/null 2>&1; then
      remove_user_delete_subvolume "$home"
    fi
    remove_user_delete_subvolume "$golden"
  fi
  userdel -r -- "$user"
  rm -f -- "/etc/sudoers.d/04_${user}" "/etc/sudoers.d/zz_04_${user}"
  rm -f -- "/var/lib/workstation-converge/home-seeds/${user}.tar"
  if [[ "$user" == "guest" ]]; then
    rm -f -- /etc/sudoers.d/99_guest-deny
  fi
  printf 'Cuenta %s eliminada.\n' "$user"
}

remove_user_cli_main() {
  local mode="${1:-}"
  local target="${2:-}"
  case "${mode}:$#" in
    init:1|remove:2) ;;
    *) remove_user_error "uso: workstation-remove-user init | workstation-remove-user remove <usuario>" ;;
  esac
  remove_user_require_tty

  local invoking_user=""
  invoking_user="$(id -un)"
  if (( EUID == 0 )); then
    invoking_user="${SUDO_USER:-$invoking_user}"
  fi
  if [[ "$mode" == "remove" ]]; then
    remove_user_validate_target "$target" "$invoking_user"
  fi
  if (( EUID != 0 )); then
    remove_user_error "se requieren privilegios root (ejecutá con sudo)."
    return 1
  fi

  export PATH=/usr/bin:/usr/sbin LC_ALL=C
  local hash_dir="${WC_REMOVE_USER_HASH_DIR:-/etc/haku}"
  local hash_file="${WC_REMOVE_USER_HASH_FILE:-${hash_dir}/remove-user.hash}"
  if [[ -e "$hash_dir" || -L "$hash_dir" ]]; then
    local dir_mode=""
    dir_mode="$(stat -c %a -- "$hash_dir")"
    if [[ ! -d "$hash_dir" || -L "$hash_dir" || "$(stat -c '%u:%g' -- "$hash_dir")" != "0:0" ]] ||
      ((( 8#$dir_mode & 022 ) != 0)); then
      remove_user_error "$hash_dir debe pertenecer a root:root y no ser escribible por otros."
      return 1
    fi
  elif [[ "$mode" == "init" ]]; then
    install -d -m 0700 -- "$hash_dir"
  fi

  if [[ "$mode" == "init" ]]; then
    remove_user_init_hash "$hash_file"
  else
    remove_user_authenticate "$hash_file"
    remove_user_confirm_and_delete "$target"
  fi
}
