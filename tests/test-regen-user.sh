#!/usr/bin/env bash
# ==============================================================================
# test-regen-user.sh — Pruebas de workstation-regen-user (sin mutaciones reales)
# ==============================================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${REPO_ROOT}/bin/workstation-regen-user"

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

# 1. --help expone flags principales
help_out="$("$BIN" --help)"
assert_ok "--help expone --batch" grep -q -- '--batch' <<< "$help_out"
assert_ok "--help expone --disposable-users" grep -q -- '--disposable-users' <<< "$help_out"
assert_ok "--help expone --reprovision-cmd" grep -q -- '--reprovision-cmd' <<< "$help_out"

# 2. Validación de flags
rc=0
"$BIN" >/dev/null 2>&1 || rc=$?
assert_ok "sin argumentos sale 2" test "$rc" -eq 2

rc=0
"$BIN" --batch alice >/dev/null 2>&1 || rc=$?
assert_ok "--batch combinado con usuario sale 2" test "$rc" -eq 2

rc=0
"$BIN" --unknown-flag >/dev/null 2>&1 || rc=$?
assert_ok "flag desconocido sale 2" test "$rc" -eq 2

# 3. Bloqueo incondicional sobre root y admin invocador
rc=0
out="$("$BIN" --dry-run --admin-user alice root 2>&1)" || rc=$?
assert_ok "bloquea root en --dry-run" test "$rc" -eq 1
assert_ok "mensaje menciona cuenta protegida (root)" grep -q 'BLOQUEADO' <<< "$out"

rc=0
out="$("$BIN" --dry-run --admin-user alice alice 2>&1)" || rc=$?
assert_ok "bloquea admin invocador en --dry-run" test "$rc" -eq 1
assert_ok "mensaje menciona cuenta protegida (admin)" grep -q 'BLOQUEADO' <<< "$out"

# 4. --batch con cuentas inexistentes en --dry-run es limpio y sin mutaciones
out="$("$BIN" --batch --dry-run --disposable-users "no-existe-a no-existe-b" 2>&1)"
assert_ok "--batch con cuentas inexistentes completa en --dry-run" grep -q 'completada' <<< "$out"

# 5. --batch bloquea si una cuenta del lote es protegida
rc=0
out="$("$BIN" --batch --dry-run --admin-user alice --disposable-users "root" 2>&1)" || rc=$?
assert_ok "--batch bloquea cuenta protegida" test "$rc" -eq 1
assert_ok "--batch reporta BLOQUEADO" grep -q 'BLOQUEADO' <<< "$out"

# 6. --reprovision-cmd se invoca con --dry-run
tmp_cmd="$(mktemp)"
trap 'rm -f "$tmp_cmd"' EXIT
printf '#!/usr/bin/env bash\necho "REPROV:$*"\n' > "$tmp_cmd"
chmod +x "$tmp_cmd"
out="$("$BIN" --batch --dry-run --disposable-users "no-existe-x" --reprovision-cmd "$tmp_cmd" --skip-builds 2>&1)"
assert_ok "--reprovision-cmd recibe --dry-run y --skip-builds" grep -q 'REPROV:--dry-run --skip-builds' <<< "$out"

echo "Resumen test-regen-user: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
