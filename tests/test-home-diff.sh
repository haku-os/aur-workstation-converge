#!/usr/bin/env bash
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/bin/workstation-home-diff"

PASS=0
FAIL=0

pass() { printf 'ok   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

assert_fails() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    fail "$label (debía fallar pero salió 0)"
  else
    pass "$label"
  fi
}

assert_contains() {
  local label="$1" text="$2" pat="$3"
  if grep -Eq "$pat" <<<"$text"; then
    pass "$label"
  else
    fail "$label (no se encontró /$pat/)"
  fi
}

assert_not_contains() {
  local label="$1" text="$2" pat="$3"
  if grep -Eq "$pat" <<<"$text"; then
    fail "$label (no debía contener /$pat/)"
  else
    pass "$label"
  fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# 1. Ayuda y rechazo de usuarios no *-test
out_help="$(bash "$SCRIPT" --help)"
assert_contains "--help muestra subcomando snapshot" "$out_help" 'snapshot'
assert_contains "--help muestra subcomando diff" "$out_help" 'diff'

for bad_user in omarchy root niri test niri-test-produccion; do
  assert_fails "rechaza usuario no desechable: $bad_user" \
    bash "$SCRIPT" snapshot s1 --user "$bad_user" --dry-run --no-sudo --state-dir "$tmp/state"
done

# 2. diff con fixtures: ignora volátiles y detecta cambios reales
dir_a="$tmp/a"
dir_b="$tmp/b"
state="$tmp/state"
mkdir -p "$dir_a/.cache" "$dir_b/.cache" "$dir_a/.local/state" "$dir_b/.local/state"
printf 'v1\n' >"$dir_a/real.conf"
printf 'v2\n' >"$dir_b/real.conf"
printf 'only-a\n' >"$dir_a/left.txt"
printf 'only-b\n' >"$dir_b/right.txt"
printf 'noise-a\n' >"$dir_a/.cache/blob"
printf 'noise-b\n' >"$dir_b/.cache/blob"
printf 'log-a\n' >"$dir_a/app.log"
printf 'log-b\n' >"$dir_b/app.log"
printf 'hist-a\n' >"$dir_a/.bash_history"
printf 'hist-b\n' >"$dir_b/.bash_history"

out_diff="$(bash "$SCRIPT" diff "$dir_a" "$dir_b" --no-sudo --state-dir "$state")"
assert_contains "diff informa ruta del reporte" "$out_diff" 'Reporte escrito en:'
report="$(find "$state" -name 'diff-*.md' | head -n 1)"
if [[ -f "$report" ]]; then
  pass "diff crea archivo Markdown"
else
  fail "diff no creó reporte Markdown"
fi
body="$(cat "$report")"
assert_contains "diff detecta real.conf modificado" "$body" 'real\.conf'
assert_contains "diff detecta left.txt solo en A" "$body" 'left\.txt'
assert_contains "diff detecta right.txt solo en B" "$body" 'right\.txt'
assert_not_contains "diff ignora .cache/blob" "$body" '\.cache/blob'
assert_not_contains "diff ignora app.log" "$body" 'app\.log'
assert_not_contains "diff ignora .bash_history" "$body" '\.bash_history'

# 3. diff --dry-run no genera reporte
state_dry="$tmp/state-dry"
out_dry="$(bash "$SCRIPT" diff "$dir_a" "$dir_b" --dry-run --no-sudo --state-dir "$state_dry")"
assert_contains "diff --dry-run simula" "$out_dry" 'DRY-RUN'
if [[ ! -d "$state_dry" ]]; then
  pass "diff --dry-run no crea directorio de estado"
else
  fail "diff --dry-run mutó $state_dry"
fi

# 4. Etiqueta inválida con '/' rechazada
if id niri-test >/dev/null 2>&1; then
  assert_fails "snapshot rechaza etiqueta con '/'" \
    bash "$SCRIPT" snapshot bad/label --user niri-test --dry-run --no-sudo --state-dir "$state"
fi

printf 'test-home-diff: %d ok, %d fallas\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
