#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
package="$temp/package"
root="$temp/root"
pam="$root/etc/pam.d/system-login"
mkdir -p "${pam%/*}"
make --no-print-directory -C "$repo" DESTDIR="$package" install >/dev/null
test ! -e "$package/etc/pam.d/system-login"
test -r "$package/usr/share/workstation-converge/pam/system-login"

cat > "$pam" <<'EOF'
# prueba: configuración local
auth required pam_shells.so
session required pam_limits.so
-session optional pam_exec.so seteuid /usr/local/bin/guest-session-manager.sh
-session optional pam_exec.so seteuid /usr/local/bin/sandbox-btrfs-manager.sh
-session optional pam_exec.so seteuid /usr/local/bin/disposable-session-manager.sh
session include system-auth
-session optional pam_systemd.so
EOF
cp -- "$pam" "$temp/old"
args=(--amnesic-only --root "$root" --disposable-users "guest sandbox" --non-interactive)
status=0
out="$("$package/usr/bin/workstation-converge" "${args[@]}" --check)" || status=$?
test "$status" = 1
grep -q 'Actualizar hooks de sesión amnésica' <<< "$out"
cmp "$temp/old" "$pam"

"$package/usr/bin/workstation-converge" "${args[@]}"
grep -Fxq '# prueba: configuración local' "$pam"
grep -Fxq 'session required pam_limits.so' "$pam"
grep -Fxq 'session include system-auth' "$pam"
if grep -q '/usr/local/bin/' "$pam"; then
  exit 1
fi
for hook in guest-session-manager sandbox-btrfs-manager disposable-session-manager; do
  test -x "$package/usr/bin/$hook.sh"
  test "$(grep -c "/usr/bin/$hook.sh" "$pam")" = 1
done
test -r "$package/usr/lib/workstation-converge/session-home.sh"
out="$("$package/usr/bin/workstation-converge" "${args[@]}" --check)"
grep -q '0 diferencias' <<< "$out"
printf 'Amnesic PAM: the staged package repairs legacy hooks, preserves local PAM rules, and converges on the second check.\n'
