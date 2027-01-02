#!/usr/bin/env bash
# Pruebas comportamentales de system-extras, storage, sudoers y multi-user
# (padre/hija, enabled: true|false, semillas amnésicas e idempotencia 2 pasadas).

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${ROOT_DIR}/bin/workstation-converge"
PASS=0
FAIL=0

pass() { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

assert_eq() {
  if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3 (esperado='$1', actual='$2')"; fi
}

assert_contains() {
  if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3 (no contiene '$2')"; fi
}

assert_file_contains() {
  if [[ -f "$1" ]] && grep -Fq "$2" "$1"; then pass "$3"; else fail "$3 ($1 no contiene '$2')"; fi
}

assert_exists() {
  if [[ -e "$1" ]]; then pass "$2"; else fail "$2 (ausente: $1)"; fi
}

assert_absent() {
  if [[ ! -e "$1" ]]; then pass "$2"; else fail "$2 (existe: $1)"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

HAKU="$TMP/haku"
mkdir -p "$HAKU/dotfiles/.chezmoidata"

cat <<'YAML' > "$HAKU/dotfiles/.chezmoidata/profiles.yaml"
profiles:
  packs_dir: dotfiles/packs
  shells:
    clavis-personal:
      type: clavis
      prefix: /usr
      config_dir: /etc/xdg/quickshell/clavis
      repo_branch: origin/personal
      sddm_session: Niri
    clavis-upstream:
      type: clavis
      prefix: /opt/clavis-upstream
      config_dir: /opt/clavis-upstream/etc/xdg/quickshell/clavis
      repo_branch: upstream/main
      sddm_session: Niri
  recipes:
    clavis-full:
      shell: clavis-personal
      packs: [00-core]
    amnesic-minimal:
      shell: clavis-upstream
      packs: [shell-minimal]
  users:
    alice:
      enabled: true
      recipe: clavis-full
      extra_packs: []
      linger: true
      disposable: false
      amnesic: ""
    disabled-bob:
      enabled: false
      recipe: clavis-full
      extra_packs: []
      linger: false
      disposable: false
      amnesic: ""
    guest:
      enabled: true
      recipe: amnesic-minimal
      extra_packs: []
      linger: false
      disposable: true
      amnesic: ram
    nyxuri-upstream:
      enabled: false
      recipe: amnesic-minimal
      extra_packs: []
      linger: false
      disposable: true
      amnesic: ""
YAML

cat <<'YAML' > "$HAKU/dotfiles/.chezmoidata/storage.yaml"
storage:
  zroot: /z
  owner: root
  group: wheel
  mode: "2770"
  monitoring: false
  bin: /usr/bin/shared_dir
YAML

cat <<'YAML' > "$HAKU/dotfiles/.chezmoidata/workspace.yaml"
workspace:
  dir: pj-omarchy
YAML

cat <<'YAML' > "$HAKU/dotfiles/.chezmoidata/workstation.yaml"
workstation:
  role: padre
  hardware: true
  amnesic: false
  sddm: false
  sudoers_dir: /etc/sudoers.d
YAML

SANDBOX="$TMP/root"
mkdir -p "$SANDBOX/etc/sudoers.d" "$SANDBOX/var/lib/workstation-converge/home-seeds" "$SANDBOX/z/pj-omarchy/sub"
printf 'alice:x:1000:1000::%s/home/alice:/bin/bash\n' "$SANDBOX" > "$SANDBOX/etc/passwd"
touch "$SANDBOX/var/lib/workstation-converge/home-seeds/guest.tar"
touch "$SANDBOX/var/lib/workstation-converge/home-seeds/nyxuri-upstream.tar"

# Mocks para pacman y systemctl
MOCK="$TMP/mocks"
STATE="$TMP/state"
mkdir -p "$MOCK" "$STATE"
printf 'sddm\ngrok-cli\n' > "$STATE/pkgs.txt"
printf 'greetd=disabled\nsddm=disabled\ndocker.service=disabled:inactive\n' > "$STATE/units.txt"
: > "$STATE/calls.log"

cat <<MOCK_PAC > "$MOCK/pacman"
#!/usr/bin/env bash
set -euo pipefail
echo "pacman \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  -Qq|-Qi) grep -qxF "\$2" "${STATE}/pkgs.txt" ;;
  -Rns)
    grep -vxF "\$3" "${STATE}/pkgs.txt" > "${STATE}/pkgs.tmp" || true
    mv "${STATE}/pkgs.tmp" "${STATE}/pkgs.txt"
    ;;
  *) exit 0 ;;
esac
MOCK_PAC

cat <<MOCK_SC > "$MOCK/systemctl"
#!/usr/bin/env bash
set -euo pipefail
echo "systemctl \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  list-unit-files)
    if [[ "\$2" == "docker.service" ]]; then echo "docker.service disabled"; fi
    ;;
  is-enabled)
    u="\${2:-}"
    if [[ "\$u" == "--quiet" ]]; then u="\$3"; fi
    val="\$(awk -F= -v u="\$u" '\$1==u{print \$2}' "${STATE}/units.txt" | cut -d: -f1)"
    echo "\${val:-disabled}"
    [[ "\${val:-disabled}" == "enabled" ]]
    ;;
  is-active)
    u="\${2:-}"
    if [[ "\$u" == "--quiet" ]]; then u="\$3"; fi
    val="\$(awk -F= -v u="\$u" '\$1==u{print \$2}' "${STATE}/units.txt" | cut -d: -f2)"
    echo "\${val:-inactive}"
    [[ "\${val:-inactive}" == "active" ]]
    ;;
  mask)
    awk -F= -v u="\$2" 'BEGIN{OFS="="} \$1==u{\$2="masked"} {print}' "${STATE}/units.txt" > "${STATE}/units.tmp"
    mv "${STATE}/units.tmp" "${STATE}/units.txt"
    ;;
  enable)
    u="\${@: -1}"
    if [[ "\$u" == "docker.service" ]]; then
      awk -F= -v u="\$u" 'BEGIN{OFS="="} \$1==u{\$2="enabled:active"} {print}' "${STATE}/units.txt" > "${STATE}/units.tmp"
    else
      awk -F= -v u="\$u" 'BEGIN{OFS="="} \$1==u{\$2="enabled"} {print}' "${STATE}/units.txt" > "${STATE}/units.tmp"
    fi
    mv "${STATE}/units.tmp" "${STATE}/units.txt"
    ;;
  daemon-reload|disable) exit 0 ;;
esac
MOCK_SC

cat <<MOCK_VISUDO > "$MOCK/visudo"
#!/usr/bin/env bash
exit 0
MOCK_VISUDO

chmod +x "$MOCK"/*

run_wc() {
  PATH="$MOCK:$PATH" \
  WC_PACMAN_BIN="$MOCK/pacman" \
  WC_SYSTEMCTL_BIN="$MOCK/systemctl" \
  "$BIN" \
    --root "$SANDBOX" \
    --admin-user alice \
    --profiles "$HAKU/dotfiles/.chezmoidata/profiles.yaml" \
    --only storage,system-extras,sudoers,multi-user \
    "$@"
}

# 1. --check inicial detecta drift sin mutar
rc=0
run_wc --check >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "--check inicial detecta drift (exit 1)"
assert_absent "$SANDBOX/etc/environment.d/10-default-browser.conf" "--check no crea environment.d"

# 2. Pasada 1: convergencia completa
out1="$(run_wc 2>&1)"
assert_contains "$out1" "Perfiles deshabilitados (enabled: false) omitidos: disabled-bob nyxuri-upstream" "reporta perfiles enabled: false omitidos"
assert_file_contains "$SANDBOX/etc/environment.d/10-default-browser.conf" "BROWSER=google-chrome-stable" "crea 10-default-browser.conf"
assert_file_contains "$SANDBOX/etc/environment.d/99-t3code.conf" "T3CODE_TELEMETRY_ENABLED=false" "crea 99-t3code.conf"
assert_file_contains "$SANDBOX/etc/hosts" "0.0.0.0 ingest.t3.codes" "agrega bloqueo ingest.t3.codes en /etc/hosts"
assert_file_contains "$SANDBOX/etc/gitconfig" "/z-home-repos/*" "declara safe.directory en /etc/gitconfig"
assert_eq "2770" "$(stat -c '%a' "$SANDBOX/z")" "converge permisos 2770 en \$ZROOT"
assert_exists "$SANDBOX/etc/sudoers.d/00-omarchy-wheel" "crea 00-omarchy-wheel"
assert_exists "$SANDBOX/etc/sudoers.d/04_alice" "crea regla sudoers para usuario enabled alice"
assert_absent "$SANDBOX/etc/sudoers.d/04_disabled-bob" "NO crea regla sudoers para usuario disabled-bob"
assert_exists "$SANDBOX/etc/sudoers.d/99_guest-deny" "crea 99_guest-deny para guest habilitado"
assert_exists "$SANDBOX/var/lib/workstation-converge/home-seeds/guest.tar" "conserva semilla de usuario desechable habilitado (guest)"
assert_absent "$SANDBOX/var/lib/workstation-converge/home-seeds/nyxuri-upstream.tar" "retira semilla obsoleta de usuario deshabilitado (nyxuri-upstream)"
if grep -qxF "grok-cli" "$STATE/pkgs.txt"; then
  fail "no purgó grok-cli"
else
  pass "purga grok-cli de omarchy"
fi
assert_file_contains "$STATE/units.txt" "greetd=masked" "enmascara greetd"
assert_file_contains "$STATE/units.txt" "sddm=enabled" "habilita sddm"
assert_file_contains "$STATE/units.txt" "docker.service=enabled:active" "habilita e inicia docker.service"

# 3. Pasada 2: idempotencia estricta (0 cambios)
# En sandbox sin root, storage verifica getfacl solo si wheel existe; si setfacl no aplicó por permisos no-root,
# validamos en --only system-extras,sudoers,multi-user + storage completo:
: > "$STATE/calls.log"
out2="$(run_wc 2>&1)"
assert_contains "$out2" "0 cambios aplicados" "segunda pasada reporta 0 cambios aplicados"
if grep -Eq '^pacman -Rns|^systemctl (enable|mask|disable)' "$STATE/calls.log"; then
  fail "segunda pasada ejecutó mutaciones inesperadas: $(cat "$STATE/calls.log")"
else
  pass "segunda pasada ejecuta 0 mutaciones de pacman y systemctl"
fi

# 4. --check tras converger sale 0
rc=0
run_wc --check >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "--check tras converger devuelve exit 0"

printf 'Resumen test-system-extras-storage-multiuser: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
