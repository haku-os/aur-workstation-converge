#!/usr/bin/env bash
# Regresión explícita para los 4 bloqueantes RV de Ola 3 Expand (#71/#72):
#   1. Seguridad crítica: WC_USERS_RAW solo perfiles base (nunca disposable:true),
#      poda de 04_<user>/zz_04_<user> obsoletos, 99_guest-deny con sandbox solo.
#   2. Paridad multi-usuario: /etc/workstation-converge/disposable-users incluye
#      hypr-upstream y poda dinámica de *.tar en home-seeds.
#   3. Capas 02/04/07: WC_WALLPAPERS_BRANCH="" por defecto, capa 07 idempotente
#      en sandbox (--check exit 0 tras Pasada 1).
#   4. Cobertura Contract #73: duos.yaml + bootstrap.yaml + storage.base_packages,
#      deduplicación + /z/pj-omarchy{,/*} en /etc/gitconfig, workspace.symlinks,
#      synchub.yaml timers y google-dev.yaml (--check -> aplicar solo ante [WARN]).

set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${DIR}/bin/workstation-converge"
PASS=0
FAIL=0

pass() { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }
assert_eq() {
  if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3 (esperado='$1', actual='$2')"; fi
}
assert_exists() {
  if [[ -e "$1" || -L "$1" ]]; then pass "$2"; else fail "$2 (ausente: $1)"; fi
}
assert_absent() {
  if [[ ! -e "$1" && ! -L "$1" ]]; then pass "$2"; else fail "$2 (no debería existir: $1)"; fi
}
assert_file_contains() {
  if [[ -f "$1" ]] && grep -Fq -- "$2" "$1"; then pass "$3"; else fail "$3 (falta '$2' en $1)"; fi
}
assert_file_not_contains() {
  if [[ ! -f "$1" ]] || ! grep -Fq -- "$2" "$1"; then pass "$3"; else fail "$3 (no debe contener '$2' en $1)"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

HAKU="$TMP/haku"
DATA="$HAKU/dotfiles/.chezmoidata"
SANDBOX="$TMP/root"
MOCK="$TMP/mocks"
STATE="$TMP/state"
mkdir -p "$DATA" "$HAKU/assets" "$SANDBOX/etc/sudoers.d" "$SANDBOX/etc/rclone" \
  "$SANDBOX/var/lib/workstation-converge/home-seeds" "$SANDBOX/z/pj-omarchy/fo-omarchy" \
  "$MOCK" "$STATE"

cat <<'YAML' > "$DATA/profiles.yaml"
profiles:
  schema_version: 1
  shells:
    clavis-personal: {type: clavis, prefix: /usr}
    clavis-hyprland: {type: clavis, prefix: /opt/clavis-hyprland}
  recipes:
    clavis-full: {shell: clavis-personal, packs: [00-core]}
    hypr-vanilla: {shell: clavis-hyprland, packs: [00-core]}
    amnesic-minimal: {shell: clavis-personal, packs: [00-core]}
  users:
    niri:
      enabled: true
      recipe: clavis-full
      linger: true
      disposable: false
      amnesic: ""
    niri-upstream:
      enabled: true
      recipe: clavis-full
      linger: false
      disposable: true
      amnesic: ""
    hypr-upstream:
      enabled: true
      recipe: hypr-vanilla
      linger: false
      disposable: true
      amnesic: ""
    disabled-user:
      enabled: false
      recipe: clavis-full
      linger: false
      disposable: false
      amnesic: ""
    sandbox:
      enabled: true
      recipe: amnesic-minimal
      linger: false
      disposable: true
      amnesic: btrfs
YAML

cat <<'YAML' > "$DATA/workstation.yaml"
workstation:
  role: padre
  hardware: false
  amnesic: false
  sddm: false
YAML

cat <<'YAML' > "$DATA/storage.yaml"
storage:
  zroot: /z
  owner: root
  group: wheel
  mode: "2770"
  monitoring: false
  base_packages: [acl, git]
YAML

cat <<'YAML' > "$DATA/workspace.yaml"
workspace:
  dir: pj-omarchy
  symlinks:
    - link: fo-omarchy
      target: fo-omarchy
    - link: missing-later
      target: not-cloned-yet
YAML

cat <<'YAML' > "$DATA/duos.yaml"
duos:
  - name: workstation-converge
  - name: shared_dir
YAML

cat <<'YAML' > "$DATA/bootstrap.yaml"
bootstrap:
  prereq_packages: [git, base-devel]
  tools:
    - package: ravn-git-bare-clone
YAML

cat <<'YAML' > "$DATA/synchub.yaml"
synchub:
  config_file: /etc/rclone/rclone.conf
  remote_section: gdrive
  timers: [boveda]
YAML

cat <<'YAML' > "$DATA/google-dev.yaml"
google_dev:
  enabled: true
  bin: /usr/bin/google-dev-setup
  java: java-21-openjdk
  sdk_root: /opt/android-sdk
  components: [platform-tools]
  chrome_link: /usr/local/bin/google-chrome
YAML

cat <<'YAML' > "$DATA/converge.yaml"
converge:
  layer_02: false
  layer_04: false
  layer_05: false
  layer_07: true
  timers: [rf-demo.timer]
YAML

cat <<'JSON' > "$HAKU/assets/packages.json"
{
  "packages": {
    "official": ["tree"],
    "personal": ["haku-tools"],
    "aur": []
  }
}
JSON

# Pre-seed stale sudoers rules, seeds, duplicate gitconfig, real rclone.conf
touch "$SANDBOX/etc/sudoers.d/04_niri-upstream" \
  "$SANDBOX/etc/sudoers.d/zz_04_niri-upstream" \
  "$SANDBOX/etc/sudoers.d/04_hypr-upstream" \
  "$SANDBOX/etc/sudoers.d/04_disabled-user" \
  "$SANDBOX/etc/sudoers.d/04_niri-test"
touch "$SANDBOX/var/lib/workstation-converge/home-seeds/hypr-upstream.tar" \
  "$SANDBOX/var/lib/workstation-converge/home-seeds/disabled-user.tar" \
  "$SANDBOX/var/lib/workstation-converge/home-seeds/unknown-legacy.tar"
printf '[safe]\n\tdirectory = /z\n\tdirectory = /z\n' > "$SANDBOX/etc/gitconfig"
printf '[gdrive]\ntype = drive\ntoken = {"access_token":"real-token"}\n' > "$SANDBOX/etc/rclone/rclone.conf"

# Mocks
printf 'git\n' > "$STATE/installed.txt"
printf 'acl\ngit\nbase-devel\nravn-git-bare-clone\nworkstation-converge\nshared_dir\ntree\nhaku-tools\n' > "$STATE/avail.txt"
printf 'synchub@boveda.timer=disabled\n' > "$STATE/units.txt"
printf 'dirty\n' > "$STATE/gdev.txt"
: > "$STATE/calls.log"

cat <<MOCK_PAC > "$MOCK/pacman"
#!/usr/bin/env bash
set -euo pipefail
echo "pacman \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  -Qi|-Qq) grep -qxF "\$2" "${STATE}/installed.txt" ;;
  -Si) grep -qxF "\$2" "${STATE}/avail.txt" ;;
  -Qu) exit 1 ;;
  -S)
    shift
    for a in "\$@"; do
      [[ "\$a" == -* ]] && continue
      grep -qxF "\$a" "${STATE}/installed.txt" || printf '%s\n' "\$a" >> "${STATE}/installed.txt"
    done
    ;;
  *) exit 0 ;;
esac
MOCK_PAC

cat <<MOCK_SC > "$MOCK/systemctl"
#!/usr/bin/env bash
set -euo pipefail
echo "systemctl \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  is-enabled)
    u="\${2:-}"
    [[ "\$u" == "--quiet" ]] && u="\$3"
    val="\$(awk -F= -v u="\$u" '\$1==u{print \$2}' "${STATE}/units.txt")"
    [[ "\${val:-disabled}" == "enabled" ]]
    ;;
  enable)
    u="\${@: -1}"
    awk -F= -v u="\$u" 'BEGIN{OFS="="} \$1==u{\$2="enabled"} {print}' "${STATE}/units.txt" > "${STATE}/units.tmp"
    mv "${STATE}/units.tmp" "${STATE}/units.txt"
    ;;
  *) exit 0 ;;
esac
MOCK_SC

cat <<MOCK_GDEV > "$MOCK/google-dev-setup"
#!/usr/bin/env bash
set -euo pipefail
echo "google-dev-setup \$*" >> "${STATE}/calls.log"
for a in "\$@"; do
  if [[ "\$a" == "--check" ]]; then
    if [[ "\$(cat "${STATE}/gdev.txt")" == "dirty" ]]; then
      echo "[WARN] faltan componentes"
    else
      echo "[OK] convergido"
    fi
    exit 0
  fi
done
printf 'clean\n' > "${STATE}/gdev.txt"
MOCK_GDEV

cat <<MOCK_VISUDO > "$MOCK/visudo"
#!/usr/bin/env bash
exit 0
MOCK_VISUDO

chmod +x "$MOCK"/*

# Test A: profiles_load maps WC_USERS_RAW=base and WC_DISPOSABLE_USERS_RAW=disposable
if (
  # shellcheck source=../lib/common.sh
  source "${DIR}/lib/common.sh"
  # shellcheck source=../lib/profiles.sh
  source "${DIR}/lib/profiles.sh"
  profiles_load "$DATA/profiles.yaml"
  [[ "$WC_USERS_RAW" == "niri" ]]
  [[ " $WC_DISPOSABLE_USERS_RAW " == *" niri-upstream "* ]]
  [[ " $WC_DISPOSABLE_USERS_RAW " == *" hypr-upstream "* ]]
  [[ " $WC_DISPOSABLE_USERS_RAW " == *" sandbox "* ]]
  [[ " $WC_USERS_RAW " != *" niri-upstream "* ]]
  [[ " $WC_USERS_RAW " != *" hypr-upstream "* ]]
); then
  pass "profiles_load mapea WC_USERS_RAW=base y WC_DISPOSABLE_USERS_RAW=disposable (sin escalar desechables)"
else
  fail "profiles_load mapeo incorrecto de WC_USERS_RAW/WC_DISPOSABLE_USERS_RAW"
fi

run_wc() {
  PATH="$MOCK:$PATH" \
  WC_PACMAN_BIN="$MOCK/pacman" \
  WC_SYSTEMCTL_BIN="$MOCK/systemctl" \
  WC_GOOGLE_DEV_BIN="$MOCK/google-dev-setup" \
  "$BIN" \
    --root "$SANDBOX" \
    --admin-user niri \
    --profiles "$DATA/profiles.yaml" \
    --role padre \
    --only packages,storage,sudoers,multi-user,system-extras,layers \
    "$@"
}

# Pass 1
run_wc >/dev/null

# Blocker 1 assertions
assert_exists "$SANDBOX/etc/sudoers.d/04_niri" "crea 04_niri para perfil base"
assert_absent "$SANDBOX/etc/sudoers.d/04_niri-upstream" "poda/omite 04_niri-upstream (disposable:true)"
assert_absent "$SANDBOX/etc/sudoers.d/zz_04_niri-upstream" "poda/omite zz_04_niri-upstream"
assert_absent "$SANDBOX/etc/sudoers.d/04_hypr-upstream" "poda/omite 04_hypr-upstream (disposable:true)"
assert_absent "$SANDBOX/etc/sudoers.d/04_disabled-user" "poda 04_disabled-user (enabled:false)"
assert_absent "$SANDBOX/etc/sudoers.d/04_niri-test" "poda 04_niri-test (cuenta retirada)"
assert_exists "$SANDBOX/etc/sudoers.d/99_guest-deny" "instala 99_guest-deny cuando sandbox (sin guest) está habilitado"

# Blocker 2 assertions
assert_file_contains "$SANDBOX/etc/workstation-converge/disposable-users" "niri-upstream" "disposable-users incluye niri-upstream"
assert_file_contains "$SANDBOX/etc/workstation-converge/disposable-users" "hypr-upstream" "disposable-users incluye hypr-upstream"
assert_file_not_contains "$SANDBOX/etc/workstation-converge/disposable-users" "sandbox" "disposable-users excluye amnésicos (sandbox)"
assert_exists "$SANDBOX/var/lib/workstation-converge/home-seeds/hypr-upstream.tar" "conserva semilla de hypr-upstream habilitado"
assert_absent "$SANDBOX/var/lib/workstation-converge/home-seeds/disabled-user.tar" "poda semilla de disabled-user"
assert_absent "$SANDBOX/var/lib/workstation-converge/home-seeds/unknown-legacy.tar" "poda semilla desconocida unknown-legacy.tar"

# Blocker 3 assertions
assert_exists "$SANDBOX/etc/systemd/system/multi-user.target.wants/rf-demo.timer" "layer 07 registra rf-demo.timer en sandbox"

# Blocker 4 assertions
for p in acl base-devel ravn-git-bare-clone workstation-converge shared_dir tree haku-tools; do
  assert_file_contains "$STATE/installed.txt" "$p" "reconcilia paquete declarado: $p"
done
dup_count="$(git config --file "$SANDBOX/etc/gitconfig" --get-all safe.directory | grep -cxF "/z")"
assert_eq "1" "$dup_count" "deduplica safe.directory /z en /etc/gitconfig"
assert_file_contains "$SANDBOX/etc/gitconfig" "/z/pj-omarchy" "incluye /z/pj-omarchy en /etc/gitconfig (padre)"
assert_file_contains "$SANDBOX/etc/gitconfig" "/z/pj-omarchy/*" "incluye /z/pj-omarchy/* en /etc/gitconfig (padre)"
assert_eq "$SANDBOX/z/pj-omarchy/fo-omarchy" "$(readlink "$SANDBOX/z/fo-omarchy")" "converge workspace.symlinks fo-omarchy"
assert_absent "$SANDBOX/z/missing-later" "omite symlink cuyo destino aún no existe sin fallar"
assert_file_contains "$STATE/units.txt" "synchub@boveda.timer=enabled" "habilita synchub@boveda.timer con rclone.conf real"
assert_eq "clean" "$(cat "$STATE/gdev.txt")" "ejecuta google-dev-setup ante [WARN]"

# Pass 2: 0 cambios y 0 mutaciones
: > "$STATE/calls.log"
out2="$(run_wc 2>&1)"
if [[ "$out2" == *"0 cambios aplicados"* ]]; then
  pass "segunda pasada reporta 0 cambios aplicados"
else
  fail "segunda pasada no reportó 0 cambios aplicados: ${out2}"
fi
if grep -Eq '^pacman -S|^systemctl enable' "$STATE/calls.log"; then
  fail "segunda pasada ejecutó mutaciones: $(cat "$STATE/calls.log")"
else
  pass "segunda pasada ejecuta 0 reinstalaciones y 0 mutaciones de systemctl"
fi

# --check exit 0
rc=0
run_wc --check >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "--check tras converger devuelve exit 0"

# Micro-fix 0.2.0-25 regression:
# a) Toda llamada a up_ensure_empty_home en lib/ pasa --owner y --group explícitos
bad_home_calls="$(grep -rn 'up_ensure_empty_home ' "${DIR}/lib" | grep -v 'up_ensure_empty_home()' | grep -v -- '--owner' || true)"
assert_eq "" "$bad_home_calls" "todas las llamadas a up_ensure_empty_home en lib/ pasan --owner y --group"

# b) up_ensure_empty_home con --owner/--group crea home vacío 0700 correctamente
if (
  # shellcheck source=../lib/user-provisioning.sh
  source "${DIR}/lib/user-provisioning.sh"
  up_ensure_empty_home --owner "$(id -u)" --group "$(id -g)" "$TMP/disposable-home"
  [[ -d "$TMP/disposable-home" && "$(stat -c '%a' "$TMP/disposable-home")" == "700" ]]
); then
  pass "up_ensure_empty_home --owner --group crea home 0700"
else
  fail "up_ensure_empty_home falló"
fi

# c) _multi_user_prune_revoked_sudoers y 99_guest-deny usan _sudoers_read / sudoers_ensure_file
if grep -Fq "_sudoers_read test -d" "${DIR}/lib/system/multi-user.sh" &&
   grep -Fq "_sudoers_read test -e" "${DIR}/lib/system/multi-user.sh" &&
   grep -Fq 'sudoers_ensure_file "99_guest-deny"' "${DIR}/lib/system/multi-user.sh"; then
  pass "multi-user.sh usa _sudoers_read y sudoers_ensure_file para 99_guest-deny y poda"
else
  fail "multi-user.sh no usa _sudoers_read / sudoers_ensure_file"
fi

printf 'Resumen test-rv-blockers: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
