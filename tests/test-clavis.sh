#!/usr/bin/env bash
# ==============================================================================
# test-clavis.sh — Pruebas del módulo nativo Clavis / Haku Shell (--clavis-only)
# ==============================================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${REPO_ROOT}/bin/workstation-converge"
MANIFEST="${REPO_ROOT}/share/system/etc/workstation-converge/clavis.json"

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

# 1. clavis.json válido y con perfiles clavis + haku
assert_ok "clavis.json es JSON válido" jq empty "$MANIFEST"
assert_ok "clavis.json define perfil clavis" jq -e '.profiles.clavis.quickshell_branch == "personal"' "$MANIFEST"
assert_ok "clavis.json define perfil haku" jq -e '.profiles.haku.install_prefix == "/opt/clavis-haku"' "$MANIFEST"

# 2. Flags en --help y exclusión mutua
help_out="$("$BIN" --help)"
assert_ok "--help expone --clavis-only" grep -q -- '--clavis-only' <<< "$help_out"
assert_ok "--help expone --quickshell-branch" grep -q -- '--quickshell-branch' <<< "$help_out"
assert_ok "--help expone --install-prefix" grep -q -- '--install-prefix' <<< "$help_out"

rc=0
"$BIN" --clavis-only --layer 04 >/dev/null 2>&1 || rc=$?
assert_ok "--clavis-only con --layer sale 2" test "$rc" -eq 2

rc=0
"$BIN" --clavis-only --users-only >/dev/null 2>&1 || rc=$?
assert_ok "--clavis-only con --users-only sale 2" test "$rc" -eq 2

# 3. Sandbox Run 1 (ausente -> detecta 1 cambio) y Run 2 (presente -> 0 diferencias)
out1="$("$BIN" --clavis-only --root "$TMP_ROOT" --check --non-interactive 2>&1 || true)"
assert_ok "run 1 detecta Clavis ausente en sandbox" grep -q 'Compilar e instalar Clavis Shell' <<< "$out1"

mkdir -p "${TMP_ROOT}/etc/xdg/quickshell/clavis"
out2="$("$BIN" --clavis-only --root "$TMP_ROOT" --check --non-interactive 2>&1)"
assert_ok "run 2 idempotente (0 diferencias)" grep -q '0 diferencias' <<< "$out2"

# 4. Perfil Haku Shell parametrizado sin install-haku.sh
haku_out="$("$BIN" --clavis-only --root "$TMP_ROOT" --dry-run --non-interactive \
  --quickshell-branch haku-shell \
  --install-prefix /opt/clavis-haku \
  --clavis-config-dir /opt/clavis-haku/etc/xdg/quickshell/clavis 2>&1)"
assert_ok "perfil haku usa rama haku-shell" grep -q 'branch=haku-shell' <<< "$haku_out"
assert_ok "perfil haku usa prefijo /opt/clavis-haku" grep -q 'prefix=/opt/clavis-haku' <<< "$haku_out"

# 5. --skip-builds no intenta compilar
skip_out="$("$BIN" --clavis-only --root "$TMP_ROOT" --check --skip-builds --non-interactive 2>&1)"
assert_ok "--skip-builds mantiene 0 diferencias" grep -q '0 diferencias' <<< "$skip_out"

echo "Resumen test-clavis: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
