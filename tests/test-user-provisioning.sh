#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/user-provisioning.sh
source "${REPO_ROOT}/lib/user-provisioning.sh"

PASS=0
FAIL=0

ok()   { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

# 1. Validación de nombres de usuario
if _up_validate_username "niri-test" >/dev/null 2>&1; then
  ok "valida nombre de usuario válido"
else
  fail "rechazó nombre válido"
fi

if _up_validate_username "../root" >/dev/null 2>&1; then
  fail "debió rechazar '../root'"
else
  ok "rechaza path traversal en nombre de usuario"
fi

# 2. Clasificación de cuentas desechables y protegidas
if up_is_disposable_user "niri-test" && ! up_is_disposable_user "alice"; then
  ok "clasifica cuentas desechables correctamente"
else
  fail "falló clasificación de cuentas desechables"
fi

if up_is_protected_user "root" "alice" && up_is_protected_user "alice" "alice" && ! up_is_protected_user "bob" "alice"; then
  ok "protege root y admin invocador"
else
  fail "falló protección de cuentas"
fi

# 3. up_ensure_empty_home crea directorio 0700 vacío
TMP_HOME="$(mktemp -d)"
trap 'rm -rf "$TMP_HOME"' EXIT
TARGET="${TMP_HOME}/u1"
up_ensure_empty_home --owner "$(id -u)" --group "$(id -g)" "$TARGET"
if [[ -d "$TARGET" && "$(stat -c '%a' "$TARGET")" == "700" ]]; then
  ok "up_ensure_empty_home crea directorio 0700"
else
  fail "up_ensure_empty_home no creó directorio 0700"
fi

# 4. up_create_user_no_skel --dry-run usa useradd -M y no copia /etc/skel
DRY_OUT="$(up_create_user_no_skel --dry-run --shell /bin/bash --groups wheel nonexistent_user_test)"
if grep -q 'useradd -M' <<< "$DRY_OUT"; then
  ok "up_create_user_no_skel --dry-run invoca useradd -M"
else
  fail "up_create_user_no_skel --dry-run no mostró useradd -M"
fi

printf 'Resumen test-user-provisioning: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
