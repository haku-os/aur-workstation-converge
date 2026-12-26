#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="${REPO_ROOT}/bin/workstation-converge"
PASS=0
FAIL=0

ok()   { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

# 1. --help responde 0 y documenta --layer, --root y --check
HELP_OUT="$("$CLI" --help)"
if grep -q -- '--layer' <<< "$HELP_OUT" \
   && grep -q -- '--root' <<< "$HELP_OUT" \
   && grep -q -- '--check' <<< "$HELP_OUT"; then
  ok "workstation-converge --help expone flags principales"
else
  fail "workstation-converge --help no expone flags esperados"
fi

# 2. Capa inválida falla con exit != 0
if "$CLI" --layer 99 --dry-run >/dev/null 2>&1; then
  fail "workstation-converge --layer 99 debió fallar"
else
  ok "workstation-converge rechaza capas inválidas"
fi

# 3. Sandbox --root con --check detecta drift en Capa 01 y no escribe nada
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
if "$CLI" --layer 01 --root "$SANDBOX" --check --admin-user alice --assets-dir "${REPO_ROOT}/share/system" >/dev/null 2>&1; then
  fail "Capa 01 --check en sandbox vacío debió detectar drift (exit 1)"
else
  if [[ ! -e "${SANDBOX}/etc/sudoers.d/zz_04_alice" ]]; then
    ok "Capa 01 --check detecta drift sin modificar el sandbox"
  else
    fail "Capa 01 --check escribió archivos en el sandbox"
  fi
fi

# 4. Sandbox --root en modo real crea regla sudoers final e idempotencia (2da corrida = 0 diffs)
if "$CLI" --layer 01 --root "$SANDBOX" --admin-user alice --assets-dir "${REPO_ROOT}/share/system" >/dev/null 2>&1; then
  if [[ -f "${SANDBOX}/etc/sudoers.d/zz_04_alice" ]]; then
    if "$CLI" --layer 01 --root "$SANDBOX" --check --admin-user alice --assets-dir "${REPO_ROOT}/share/system" >/dev/null 2>&1; then
      ok "Capa 01 es idempotente (2da corrida --check = 0 diffs)"
    else
      fail "Capa 01 no quedó idempotente tras aplicar en sandbox"
    fi
  else
    fail "Capa 01 no creó zz_04_alice en sandbox"
  fi
else
  fail "Capa 01 falló al aplicar en sandbox"
fi

# 5. Capa 02 / 03 / 05 / 07 en sandbox --dry-run sin parámetros opcionales salen 0
if "$CLI" --layer 02,03,05,07 --root "$SANDBOX" --dry-run >/dev/null 2>&1; then
  ok "Capas 02, 03, 05 y 07 corren limpias en --dry-run sin hardcodeos"
else
  fail "Capas 02, 03, 05 y 07 fallaron en --dry-run"
fi

# 6. Capa 07 retira definición obsoleta de forkhub en sandbox
mkdir -p "${SANDBOX}/etc/forkhub/repos.d"
touch "${SANDBOX}/etc/forkhub/repos.d/legacy.conf"
if "$CLI" --layer 07 --root "$SANDBOX" --obsolete-forkhub-confs "legacy.conf" >/dev/null 2>&1 \
   && [[ ! -e "${SANDBOX}/etc/forkhub/repos.d/legacy.conf" ]]; then
  ok "Capa 07 retira definiciones obsoletas indicadas por parámetro"
else
  fail "Capa 07 no retiró legacy.conf"
fi

# 7. make DESTDIR install coloca binario, libs, layers y assets
STAGE="$(mktemp -d)"
trap 'rm -rf "$SANDBOX" "$STAGE"' EXIT
make -C "$REPO_ROOT" DESTDIR="$STAGE" PREFIX=/usr install >/dev/null
if [[ -x "${STAGE}/usr/bin/workstation-converge" \
   && -f "${STAGE}/usr/lib/workstation-converge/common.sh" \
   && -f "${STAGE}/usr/lib/workstation-converge/user-provisioning.sh" \
   && -f "${STAGE}/usr/lib/workstation-converge/layers/01-core.sh" \
   && -f "${STAGE}/usr/lib/workstation-converge/layers/07-timers.sh" ]]; then
  ok "make install coloca binario, librerías y módulos de capa"
else
  fail "make install omitió artefactos esperados"
fi

printf 'Resumen test-cli: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
