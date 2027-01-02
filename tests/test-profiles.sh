#!/usr/bin/env bash
# Pruebas unitarias del contrato declarativo --profiles (profiles.yaml v1)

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

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$msg"; else fail "${msg} (no contiene '${needle}')"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 1. --help expone flags del contrato declarativo
help_out="$("$BIN" --help)"
assert_contains "$help_out" "--profiles" "--help expone --profiles"
assert_contains "$help_out" "--validate-profiles" "--help expone --validate-profiles"
assert_contains "$help_out" "--role" "--help expone --role"
assert_contains "$help_out" "--only <csv>" "--help expone --only"

# 2. Fixture válido replicando estructura haku
mkdir -p "$TMP/haku/dotfiles/.chezmoidata" "$TMP/haku/assets"
cat <<'YAML' > "$TMP/haku/dotfiles/.chezmoidata/profiles.yaml"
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
      packs: [00-core, shell-clavis]
    amnesic-minimal:
      shell: clavis-upstream
      packs: [shell-minimal]
  users:
    niri:
      enabled: true
      recipe: clavis-full
      extra_packs: [40-owner]
      linger: true
      disposable: false
      personal_agents: true
      amnesic: ""
    nyxuri:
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
    sandbox:
      enabled: true
      recipe: amnesic-minimal
      extra_packs: []
      linger: false
      disposable: true
      amnesic: btrfs
YAML

cat <<'YAML' > "$TMP/haku/dotfiles/.chezmoidata/workstation.yaml"
workstation:
  role: hija
YAML

echo '{"packages":{"official":["git"],"personal":[],"aur":[]}}' > "$TMP/haku/assets/packages.json"

out="$("$BIN" --profiles "$TMP/haku/dotfiles/.chezmoidata/profiles.yaml" --validate-profiles 2>&1)"
assert_contains "$out" "Esquema profiles.yaml válido (v1, rol=hija)" "profiles.yaml válido pasa --validate-profiles y deriva rol desde workstation.yaml"

out_override="$("$BIN" --profiles "$TMP/haku/dotfiles/.chezmoidata/profiles.yaml" --role padre --validate-profiles 2>&1)"
assert_contains "$out_override" "rol=padre" "--role padre sobrescribe workstation.yaml"

# 3. Verificar helpers de categorías y descubrimiento de hermanos
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/lib/common.sh"
# shellcheck source=../lib/profiles.sh
source "${ROOT_DIR}/lib/profiles.sh"
WC_HAKU_ROOT=""
WC_ROLE=""
WC_PACMAN_REPO_CONFIG=""
WC_STORAGE_CONFIG=""
WC_WORKSTATION_CONFIG=""
WC_CONVERGE_CONFIG=""
WC_WORKSPACE_CONFIG=""
WC_PACKAGES_FILE=""
WC_USERS_RAW=""
WC_DISPOSABLE_USERS_RAW=""
WC_LINGER_USERS_RAW=""
profiles_load "$TMP/haku/dotfiles/.chezmoidata/profiles.yaml"

assert_eq "$TMP/haku" "$WC_HAKU_ROOT_RESOLVED" "deriva raíz de haku desde dotfiles/.chezmoidata/profiles.yaml"
assert_eq "$TMP/haku/assets/packages.json" "$WC_PACKAGES_FILE" "descubre assets/packages.json hermano"
assert_eq "niri" "$(profiles_list_users persistent | paste -sd ' ' -)" "profiles_list_users persistent"
assert_eq "guest sandbox" "$(profiles_list_users amnesic | paste -sd ' ' -)" "profiles_list_users amnesic"
assert_eq "niri" "$(profiles_list_users linger | paste -sd ' ' -)" "profiles_list_users linger"
assert_eq "nyxuri" "$(profiles_list_users disabled | paste -sd ' ' -)" "profiles_list_users disabled"

# 4. Casos inválidos rechazados con mensajes claros
run_invalid() {
  local name="$1" file="$2" expected_err="$3"
  local err="" rc=0
  err="$("$BIN" --profiles "$file" --validate-profiles 2>&1)" || rc=$?
  if (( rc != 0 )) && [[ "$err" == *"$expected_err"* ]]; then
    pass "rechaza ${name} (exit=${rc})"
  else
    fail "debió rechazar ${name} con '${expected_err}' (rc=${rc}, out='${err}')"
  fi
}

run_invalid "archivo inexistente" "$TMP/no-existe.yaml" "no encontrado"

printf 'profiles: [unclosed\n' > "$TMP/bad-yaml.yaml"
run_invalid "YAML malformado" "$TMP/bad-yaml.yaml" "sintaxis YAML"

printf 'other: {}\n' > "$TMP/no-root.yaml"
run_invalid "sin raíz profiles" "$TMP/no-root.yaml" "clave raíz obligatoria 'profiles'"

cat <<'YAML' > "$TMP/bad-ver.yaml"
profiles:
  schema_version: 2
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: s, packs: []}}
  users: {alice: {enabled: true, recipe: r, linger: false, disposable: false, amnesic: ""}}
YAML
run_invalid "schema_version no soportada" "$TMP/bad-ver.yaml" "schema_version"

cat <<'YAML' > "$TMP/bad-shell-ref.yaml"
profiles:
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: ghost, packs: []}}
  users: {alice: {enabled: true, recipe: r, linger: false, disposable: false, amnesic: ""}}
YAML
run_invalid "referencia a shell inexistente" "$TMP/bad-shell-ref.yaml" "shell inexistente"

cat <<'YAML' > "$TMP/bad-recipe-ref.yaml"
profiles:
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: s, packs: []}}
  users: {alice: {enabled: true, recipe: nope, linger: false, disposable: false, amnesic: ""}}
YAML
run_invalid "referencia a receta inexistente" "$TMP/bad-recipe-ref.yaml" "receta inexistente"

cat <<'YAML' > "$TMP/bad-bool.yaml"
profiles:
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: s, packs: []}}
  users: {alice: {enabled: "true", recipe: r, linger: false, disposable: false, amnesic: ""}}
YAML
run_invalid "enabled no booleano" "$TMP/bad-bool.yaml" "debe ser booleano"

cat <<'YAML' > "$TMP/bad-amnesic.yaml"
profiles:
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: s, packs: []}}
  users: {alice: {enabled: true, recipe: r, linger: false, disposable: false, amnesic: tmpfs}}
YAML
run_invalid "amnesic inválido" "$TMP/bad-amnesic.yaml" "debe ser '', 'ram' o 'btrfs'"

cat <<'YAML' > "$TMP/bad-root-user.yaml"
profiles:
  shells: {s: {type: clavis, prefix: /usr}}
  recipes: {r: {shell: s, packs: []}}
  users: {root: {enabled: true, recipe: r, linger: false, disposable: false, amnesic: ""}}
YAML
run_invalid "usuario root protegido" "$TMP/bad-root-user.yaml" "inválido o protegido"

printf 'Resumen test-profiles: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
