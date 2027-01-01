#!/usr/bin/env bash
set -euo pipefail

session_seed_path() {
  local user="$1" archive
  [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || return 1
  archive="/var/lib/workstation-converge/home-seeds/${user}.tar"
  [[ -f "$archive" && ! -L "$archive" && "$(stat -c '%u:%g:%a' -- "$archive")" == "0:0:644" ]] || return 1
  printf '%s\n' "$archive"
}

session_as_user() {
  local user="$1" home="$2" uid gid
  shift 2
  uid="$(id -u "$user")" || return 1
  gid="$(id -g "$user")" || return 1
  [[ "$uid" != 0 ]] || return 1
  setpriv --reuid "$uid" --regid "$gid" --init-groups --no-new-privs -- \
    env -i PATH=/usr/bin:/bin HOME="$home" USER="$user" LOGNAME="$user" "$@"
}

session_restore_seed() {
  local user="$1" home="$2" archive
  if archive="$(session_seed_path "$user")"; then
    session_as_user "$user" "$home" tar --extract --file "$archive" --directory "$home" --no-same-owner
  fi
}

session_uses_pam() {
  case "${PAM_SERVICE:-}" in
    sddm|sddm-autologin|login|sshd) return 0 ;;
    *) return 1 ;;
  esac
}
