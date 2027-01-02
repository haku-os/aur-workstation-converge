#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source /usr/lib/workstation-converge/session-home.sh

DISPOSABLE_USERS_FILE="${WC_DISPOSABLE_USERS_FILE:-/etc/workstation-converge/disposable-users}"
DISPOSABLE_USERS=()
if [[ -r "$DISPOSABLE_USERS_FILE" ]]; then
  while IFS= read -r _du_line; do
    _du_line="${_du_line%%#*}"
    _du_line="${_du_line//[[:space:]]/}"
    [[ -n "$_du_line" ]] && DISPOSABLE_USERS+=("$_du_line")
  done < "$DISPOSABLE_USERS_FILE"
else
  DISPOSABLE_USERS=(niri-upstream hypr-upstream niri-test nyxuri-upstream omarchy-test)
fi
readonly -a DISPOSABLE_USERS

disposable_user() {
  local user
  for user in "${DISPOSABLE_USERS[@]}"; do
    [[ "$user" != "$1" ]] || return 0
  done
  return 1
}

reset_user() {
  local user="$1" account uid gid home seed mounts mount
  if ! disposable_user "$user"; then
    printf 'El usuario %s no está habilitado para reset amnésico.\n' "$user" >&2
    return 1
  fi
  if ! seed="$(session_seed_path "$user")"; then
    printf 'No hay semilla de sesión para %s; no se modifica su HOME.\n' "$user" >&2
    return 0
  fi
  account="$(getent -s files passwd "$user")" || return 1
  IFS=: read -r _ _ uid gid _ home _ <<< "$account"
  if [[ "$uid" == 0 || "$home" != "/home/$user" || "$(realpath -m -- "$home")" != "$home" ]]; then
    printf 'HOME no canónico para %s: %s.\n' "$user" "$home" >&2
    return 1
  fi
  mounts="$(findmnt --noheadings --raw --output TARGET)" || return 1
  while IFS= read -r mount; do
    if [[ "$mount" == "$home" || "$mount" == "$home/"* ]]; then
      printf 'HOME de %s contiene un punto de montaje: %s.\n' "$user" "$mount" >&2
      return 1
    fi
  done <<< "$mounts"
  if [[ ! -e "$home" ]]; then
    install -d -m 0700 -o "$uid" -g "$gid" -- "$home"
  fi
  if [[ ! -d "$home" || "$(stat -c %u -- "$home")" != "$uid" ]]; then
    printf 'HOME de %s no le pertenece: %s.\n' "$user" "$home" >&2
    return 1
  fi
  session_as_user "$user" "$home" tar --list --file "$seed" >/dev/null
  session_as_user "$user" "$home" find "$home" -xdev -mindepth 1 -delete
  session_as_user "$user" "$home" tar --extract --file "$seed" --directory "$home" --no-same-owner
}

if [[ -n "${PAM_USER:-}" ]]; then
  if [[ "${PAM_TYPE:-}" == open_session ]] && session_uses_pam && disposable_user "$PAM_USER"; then
    reset_user "$PAM_USER"
  fi
  exit 0
fi

case "${1:-help}" in
  reset)
    if [[ "${2:-}" == all ]]; then
      for user in "${DISPOSABLE_USERS[@]}"; do
        reset_user "$user"
      done
    else
      reset_user "${2:?indica un usuario o all}"
    fi
    ;;
  list)
    printf '%s\n' "${DISPOSABLE_USERS[@]}"
    ;;
  status)
    for user in "${DISPOSABLE_USERS[@]}"; do
      if session_seed_path "$user" >/dev/null; then
        printf '%s: semilla de sesión lista\n' "$user"
      else
        printf '%s: sin semilla de sesión\n' "$user"
      fi
    done
    ;;
  help|--help|-h)
    printf 'Uso: %s {reset <usuario|all>|list|status}\n' "$0"
    ;;
  *)
    printf 'Comando desconocido: %s\n' "$1" >&2
    exit 1
    ;;
esac
