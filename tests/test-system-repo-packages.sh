#!/usr/bin/env bash
# Pruebas comportamentales de red, [haku-arch], keyring, hooks de pacman y packages.json
# con idempotencia estricta en 2 pasadas consecutivas.

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${ROOT_DIR}/bin/workstation-converge"
PASS=0
FAIL=0

pass() { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "$expected" == "$actual" ]]; then pass "$msg"; else fail "${msg} (esperado='${expected}', actual='${actual}')"; fi
}

assert_file_contains() {
  local file="$1" needle="$2" msg="$3"
  if [[ -f "$file" ]] && grep -Fq "$needle" "$file"; then pass "$msg"; else fail "${msg} (${file} no contiene '${needle}')"; fi
}

assert_exists() {
  if [[ -f "$1" ]]; then pass "$2"; else fail "$2 (ausente: $1)"; fi
}

assert_absent() {
  if [[ ! -f "$1" ]]; then pass "$2"; else fail "$2 (existe: $1)"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Construir árbol haku fixture
HAKU="$TMP/haku"
mkdir -p "$HAKU/dotfiles/.chezmoidata" "$HAKU/assets/keys"
cp "${ROOT_DIR}/share/keys/haku-arch.pub.asc" "$HAKU/assets/keys/haku-arch.pub.asc"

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
  recipes:
    clavis-full:
      shell: clavis-personal
      packs: [00-core]
  users:
    alice:
      enabled: true
      recipe: clavis-full
      extra_packs: []
      linger: false
      disposable: false
      amnesic: ""
YAML

cat <<'YAML' > "$HAKU/dotfiles/.chezmoidata/pacman-repo.yaml"
pacman_repo:
  signing_key:
    key_id: E954119B629B58F6
    fingerprint: 14EDEAC8B295BB30CA6249A9E954119B629B58F6
    key_url: https://haku-os.github.io/haku-arch/keys/haku-arch.pub.asc
    vendored: assets/keys/haku-arch.pub.asc
  retired_key:
    key_id: 76AFFCC217DB9FC4
    fingerprint: CD92AB07B1D24DC9A74EB60E76AFFCC217DB9FC4
  pacman_conf: /etc/pacman.conf
  pacman_d: /etc/pacman.d
  repo_name: haku-arch
  sig_level: Required DatabaseOptional
  servers:
    - 'https://haku-os.github.io/haku-arch/stable/$arch'
    - 'https://github.com/haku-os/haku-arch/releases/download/pkg-stable'
  dropin_file: haku-arch.conf
  dev_flag_file: haku-arch-dev.flag
  hook_dir: .config/omarchy/hooks/pre-refresh-pacman.d
  hook_file: 10-haku-arch
  sync_db: /var/lib/pacman/sync/haku-arch.db
  ignore_pkgs: [omarchy-dev, omarchy-settings-dev]
  include_anchors: [omarchy, core]
YAML

cat <<'JSON' > "$HAKU/assets/packages.json"
{
  "packages": {
    "official": ["git", "omarchy/hunk"],
    "personal": ["herdr"],
    "aur": ["spicetify-cli"]
  }
}
JSON

# Sandbox root con estado inicial sucio (legado omarchy-personal + hook huérfano)
SANDBOX="$TMP/root"
mkdir -p "$SANDBOX/etc/pacman.d/hooks" "$SANDBOX/var/lib/pacman/sync" "$SANDBOX/home/alice" "$SANDBOX/usr/lib/jvm/java-21-openjdk"
printf 'alice:x:1000:1000::%s/home/alice:/bin/bash\n' "$SANDBOX" > "$SANDBOX/etc/passwd"
cat <<'CONF' > "$SANDBOX/etc/pacman.conf"
[options]
HoldPkg = pacman glibc

[omarchy-personal]
Server = https://old.example/

Include = /etc/pacman.d/omarchy-personal.conf

[core]
Include = /etc/pacman.d/mirrorlist
CONF
touch "$SANDBOX/etc/pacman.d/omarchy-personal.conf"
touch "$SANDBOX/etc/pacman.d/omarchy-personal-dev.flag"
touch "$SANDBOX/etc/pacman.d/hooks/spicetify-permissions.hook"

# Mocks de estado para pacman, pacman-key, yay, archlinux-java
MOCK_DIR="$TMP/mocks"
STATE="$TMP/state"
mkdir -p "$MOCK_DIR" "$STATE"
printf 'git\n' > "$STATE/installed.txt"
printf 'CD92AB07B1D24DC9A74EB60E76AFFCC217DB9FC4\n' > "$STATE/keys.txt"
printf 'java-17-openjdk\n' > "$STATE/java.txt"
: > "$STATE/calls.log"

cat <<MOCK_PACMAN > "$MOCK_DIR/pacman"
#!/usr/bin/env bash
set -euo pipefail
echo "pacman \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  -Qi|-Qq)
    grep -qxF "\$2" "${STATE}/installed.txt"
    ;;
  -Si)
    exit 0
    ;;
  -Qu|-Qo)
    exit 1
    ;;
  -Sy)
    touch "${SANDBOX}/var/lib/pacman/sync/haku-arch.db"
    ;;
  -S)
    shift
    for a in "\$@"; do
      [[ "\$a" == -* ]] && continue
      printf '%s\n' "\${a##*/}" >> "${STATE}/installed.txt"
    done
    ;;
  *)
    exit 0
    ;;
esac
MOCK_PACMAN

cat <<MOCK_KEY > "$MOCK_DIR/pacman-key"
#!/usr/bin/env bash
set -euo pipefail
echo "pacman-key \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  --finger)
    if grep -qxF "14EDEAC8B295BB30CA6249A9E954119B629B58F6" "${STATE}/keys.txt"; then
      echo "      Key fingerprint = 14ED EAC8 B295 BB30 CA62  49A9 E954 119B 629B 58F6"
      exit 0
    fi
    exit 1
    ;;
  --list-keys)
    grep -qxF "\$2" "${STATE}/keys.txt"
    ;;
  --add)
    exit 0
    ;;
  --lsign-key)
    printf '%s\n' "\$2" >> "${STATE}/keys.txt"
    ;;
  --delete)
    grep -vxF "\$2" "${STATE}/keys.txt" > "${STATE}/keys.tmp" || true
    mv "${STATE}/keys.tmp" "${STATE}/keys.txt"
    ;;
esac
MOCK_KEY

cat <<MOCK_YAY > "$MOCK_DIR/yay"
#!/usr/bin/env bash
set -euo pipefail
echo "yay \$*" >> "${STATE}/calls.log"
for a in "\$@"; do
  [[ "\$a" == -* ]] && continue
  printf '%s\n' "\${a##*/}" >> "${STATE}/installed.txt"
done
MOCK_YAY

cat <<MOCK_JAVA > "$MOCK_DIR/archlinux-java"
#!/usr/bin/env bash
set -euo pipefail
echo "archlinux-java \$*" >> "${STATE}/calls.log"
case "\${1:-}" in
  get) cat "${STATE}/java.txt" ;;
  set) printf '%s\n' "\$2" > "${STATE}/java.txt" ;;
esac
MOCK_JAVA

chmod +x "$MOCK_DIR"/*

run_wc() {
  WC_PACMAN_BIN="$MOCK_DIR/pacman" \
  WC_PACMAN_KEY_BIN="$MOCK_DIR/pacman-key" \
  WC_YAY_BIN="$MOCK_DIR/yay" \
  WC_JAVA_BIN="$MOCK_DIR/archlinux-java" \
  "$BIN" \
    --root "$SANDBOX" \
    --admin-user alice \
    --profiles "$HAKU/dotfiles/.chezmoidata/profiles.yaml" \
    --role padre \
    --only network,pacman-repo,keyring,pacman-hooks,packages \
    "$@"
}

# 1. --check antes de converger detecta drift (exit 1) y NO muta nada
rc=0
run_wc --check >/dev/null 2>&1 || rc=$?
assert_eq "1" "$rc" "--check inicial detecta drift (exit 1)"
assert_absent "$SANDBOX/etc/gai.conf" "--check no crea /etc/gai.conf"
assert_exists "$SANDBOX/etc/pacman.d/hooks/spicetify-permissions.hook" "--check no borra hook huérfano"

# 2. --dry-run sale 0 y tampoco muta
run_wc --dry-run >/dev/null 2>&1
assert_absent "$SANDBOX/etc/pacman.d/haku-arch.conf" "--dry-run no crea drop-in haku-arch.conf"

# 3. Pasada 1: convergencia completa
run_wc >/dev/null

assert_file_contains "$SANDBOX/etc/gai.conf" "precedence ::ffff:0:0/96  100" "activa preferencia IPv4 en /etc/gai.conf"
assert_file_contains "$SANDBOX/etc/pacman.d/linuxmobile-mirrorlist" "linuxmobile-PKGBUILD" "instala mirrorlist de [linuxmobile]"
assert_file_contains "$SANDBOX/etc/pacman.conf" "[linuxmobile]" "declara [linuxmobile] en /etc/pacman.conf"
assert_file_contains "$SANDBOX/etc/pacman.d/haku-arch.conf" "[haku-arch]" "instala drop-in [haku-arch]"
assert_absent "$SANDBOX/etc/pacman.d/omarchy-personal.conf" "retira drop-in legado omarchy-personal.conf"
assert_absent "$SANDBOX/etc/pacman.d/omarchy-personal-dev.flag" "retira flag legado omarchy-personal-dev.flag"
assert_exists "$SANDBOX/etc/pacman.d/haku-arch-dev.flag" "crea haku-arch-dev.flag en rol padre"
assert_absent "$SANDBOX/etc/pacman.d/hooks/spicetify-permissions.hook" "elimina hook huérfano spicetify-permissions.hook"
assert_file_contains "$SANDBOX/etc/pacman.conf" "Include = /etc/pacman.d/haku-arch.conf" "inserta Include de haku-arch.conf en pacman.conf"
assert_file_contains "$SANDBOX/etc/pacman.conf" "IgnorePkg = omarchy-dev omarchy-settings-dev" "inserta IgnorePkg en pacman.conf para rol padre"
if grep -Fq "omarchy-personal" "$SANDBOX/etc/pacman.conf"; then
  fail "quedaron referencias a omarchy-personal en pacman.conf"
else
  pass "limpia referencias legadas de omarchy-personal en pacman.conf"
fi
assert_file_contains "$STATE/installed.txt" "hunk" "instala omarchy/hunk desde packages.json"
assert_file_contains "$STATE/installed.txt" "herdr" "instala herdr desde packages.json"
assert_file_contains "$STATE/installed.txt" "spicetify-cli" "instala spicetify-cli vía yay"
assert_eq "java-21-openjdk" "$(cat "$STATE/java.txt")" "fija java-21-openjdk como JVM por defecto"
assert_file_contains "$STATE/keys.txt" "14EDEAC8B295BB30CA6249A9E954119B629B58F6" "importa y firma localmente clave GPG activa"
if grep -Fq "CD92AB07B1D24DC9A74EB60E76AFFCC217DB9FC4" "$STATE/keys.txt"; then
  fail "no eliminó clave GPG retirada"
else
  pass "elimina clave GPG retirada del keyring"
fi

# 4. Pasada 2: idempotencia estricta al 100% (0 cambios, 0 mutaciones, 0 -S, 0 -Sy)
: > "$STATE/calls.log"
out2="$(run_wc 2>&1)"
if [[ "$out2" == *"0 cambios aplicados"* ]]; then
  pass "segunda pasada reporta 0 cambios aplicados"
else
  fail "segunda pasada no reportó 0 cambios aplicados: ${out2}"
fi
if grep -Eq '^pacman -(S|Sy|R)|^yay |^pacman-key --(add|lsign-key|delete)|^archlinux-java set' "$STATE/calls.log"; then
  fail "segunda pasada ejecutó mutaciones inesperadas: $(cat "$STATE/calls.log")"
else
  pass "segunda pasada ejecuta 0 reinstalaciones, 0 pacman -Sy y 0 mutaciones de keyring"
fi

# 5. --check tras converger sale 0
rc=0
run_wc --check >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "--check tras converger devuelve exit 0"

# 6. Rol hija elimina haku-arch-dev.flag de forma idempotente
WC_PACMAN_BIN="$MOCK_DIR/pacman" \
WC_PACMAN_KEY_BIN="$MOCK_DIR/pacman-key" \
WC_YAY_BIN="$MOCK_DIR/yay" \
WC_JAVA_BIN="$MOCK_DIR/archlinux-java" \
"$BIN" --root "$SANDBOX" --admin-user alice --profiles "$HAKU/dotfiles/.chezmoidata/profiles.yaml" --role hija --only pacman-repo >/dev/null
assert_absent "$SANDBOX/etc/pacman.d/haku-arch-dev.flag" "rol hija elimina haku-arch-dev.flag"

rc=0
WC_PACMAN_BIN="$MOCK_DIR/pacman" \
"$BIN" --root "$SANDBOX" --admin-user alice --profiles "$HAKU/dotfiles/.chezmoidata/profiles.yaml" --role hija --only pacman-repo --check >/dev/null 2>&1 || rc=$?
assert_eq "0" "$rc" "rol hija es idempotente (--check exit 0)"

printf 'Resumen test-system-repo-packages: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
