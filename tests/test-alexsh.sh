#!/usr/bin/env bash
# ==============================================================================
# test-alexsh.sh — Pruebas del módulo nativo alexsh (--alexsh-only)
# ==============================================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${REPO_ROOT}/bin/workstation-converge"
MANIFEST="${REPO_ROOT}/share/system/etc/workstation-converge/alexsh.json"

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

# 1. alexsh.json válido, 13 symlinks y sin gpu-screen-recorder
assert_ok "alexsh.json es JSON válido" jq empty "$MANIFEST"
assert_ok "alexsh.json define exactamente 13 symlinks" bash -c "test \"\$(jq '.symlinks | length' '$MANIFEST')\" -eq 13"
assert_ok "alexsh.json no incluye gpu-screen-recorder" bash -c "! jq -r '.packages.repo[]' '$MANIFEST' | grep -qx 'gpu-screen-recorder'"

# 2. --help y exclusión mutua
help_out="$("$BIN" --help)"
assert_ok "--help expone --alexsh-only" grep -q -- '--alexsh-only' <<< "$help_out"
rc=0
"$BIN" --alexsh-only --layer 04 >/dev/null 2>&1 || rc=$?
assert_ok "--alexsh-only con --layer sale 2" test "$rc" -eq 2
rc=0
"$BIN" --alexsh-only --clavis-only >/dev/null 2>&1 || rc=$?
assert_ok "--alexsh-only con --clavis-only sale 2" test "$rc" -eq 2

# 3. Sandbox Run 1 (crea 13 symlinks) y Run 2 (--check -> 0 diferencias)
"$BIN" --alexsh-only --root "$TMP_ROOT" --non-interactive >/dev/null 2>&1
assert_ok "run 1 crea .bashrc symlink en sandbox" test -L "${TMP_ROOT}/home/alexsh/.bashrc"
assert_ok "run 1 crea .config/hypr symlink en sandbox" test -L "${TMP_ROOT}/home/alexsh/.config/hypr"

out2="$("$BIN" --alexsh-only --root "$TMP_ROOT" --check --non-interactive 2>&1)"
assert_ok "run 2 idempotente (0 diferencias)" grep -q '0 diferencias' <<< "$out2"

echo "Resumen test-alexsh: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
