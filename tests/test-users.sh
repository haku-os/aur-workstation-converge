#!/usr/bin/env bash
# ==============================================================================
# test-users.sh — Pruebas de --users-only (sin efectos laterales de Capa 01)
# ==============================================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${REPO_ROOT}/bin/workstation-converge"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASS=0
FAIL=0

assert_ok() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "[OK]   ${label}"
    PASS=$((PASS + 1))
  else
    echo "[FAIL] ${label}" >&2
    FAIL=$((FAIL + 1))
  fi
}

# 1. --help expone --users-only
help_out="$("$BIN" --help)"
assert_ok "--help expone --users-only" grep -q -- '--users-only' <<< "$help_out"

# 2. Rechaza combinarse con --layer y --sudoers-only (exit 2)
rc=0
"$BIN" --users-only --layer 01 >/dev/null 2>&1 || rc=$?
assert_ok "--users-only con --layer devuelve exit 2" test "$rc" -eq 2

rc=0
"$BIN" --users-only --sudoers-only >/dev/null 2>&1 || rc=$?
assert_ok "--users-only con --sudoers-only devuelve exit 2" test "$rc" -eq 2

# 3. Sin usuarios especificados: idempotente (exit 0) y no crea sudoers/hardware/sddm
empty_out="$("$BIN" --users-only --root "$TMP_ROOT" --check --non-interactive 2>&1)"
assert_ok "--users-only sin --users es limpio en --check" grep -q 'Sin usuarios persistentes especificados' <<< "$empty_out"
assert_ok "--users-only no toca /etc/sudoers.d" test ! -e "${TMP_ROOT}/etc/sudoers.d"
assert_ok "--users-only no toca /etc/modprobe.d" test ! -e "${TMP_ROOT}/etc/modprobe.d"
assert_ok "--users-only no toca /usr/share/sddm" test ! -e "${TMP_ROOT}/usr/share/sddm"

# 4. Con usuarios en sandbox --root: reporta acción y sigue sin tocar sudoers/hardware/sddm
dry_out="$("$BIN" --users-only --root "$TMP_ROOT" --dry-run --non-interactive --users "disp-a disp-b" 2>&1)"
assert_ok "--users-only --dry-run procesa usuarios en sandbox" grep -q "disp-a" <<< "$dry_out"
assert_ok "--users-only --dry-run procesa segundo usuario" grep -q "disp-b" <<< "$dry_out"
assert_ok "--users-only --dry-run no escribe /etc/sudoers.d" test ! -e "${TMP_ROOT}/etc/sudoers.d"

# 5. Segunda corrida en sandbox sin mutaciones mantiene el mismo estado limpio
dry_out2="$("$BIN" --users-only --root "$TMP_ROOT" --check --non-interactive 2>&1)"
assert_ok "--users-only --check mantiene 0 diferencias sin --users" grep -q '0 diferencias' <<< "$dry_out2"

echo "Resumen test-users: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
