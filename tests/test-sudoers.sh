#!/usr/bin/env bash
# Pruebas de la convergencia de sudoers (--sudoers-only y Capa 01) en sandbox
# --root. Nunca tocan el /etc/sudoers.d real.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="${REPO_ROOT}/bin/workstation-converge"
CONFIG="${REPO_ROOT}/share/system/etc/workstation-converge/sudoers.json"
PASS=0
FAIL=0

ok() { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }
check() {
  local label="$1"
  shift
  if "$@"; then ok "$label"; else fail "$label"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="${WORK}/tmp"
mkdir -p "$TMPDIR"

# visudo envuelto: registra cada llamada y delega en el visudo real.
REAL_VISUDO="$(command -v visudo)"
STUBS="${WORK}/stubs"
VISUDO_LOG="${WORK}/visudo.log"
mkdir -p "$STUBS"
cat > "${STUBS}/visudo" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${VISUDO_LOG}"
exec "${REAL_VISUDO}" "\$@"
EOF
chmod +x "${STUBS}/visudo"
export PATH="${STUBS}:${PATH}"

USER_RULE=$'alice ALL=(ALL) NOPASSWD: ALL\nDefaults:alice verifypw = any'

# new_root <dir>: sandbox con passwd (root y alice existen; ghost no) y los
# archivos heredados del instalador de Omarchy.
new_root() {
  local root="$1"
  mkdir -p "${root}/etc/sudoers.d"
  printf '%s\n' 'root:x:0:0::/root:/bin/bash' 'alice:x:1000:1000::/home/alice:/bin/bash' > "${root}/etc/passwd"
  printf '%s\n' '%wheel ALL=(ALL) ALL' > "${root}/etc/sudoers.d/10-installer"
  printf '%s\n' '%wheel ALL=(ALL:ALL) ALL' > "${root}/etc/sudoers.d/wheel"
  printf '%s\n' 'Defaults timestamp_timeout=5' > "${root}/etc/sudoers.d/50-other"
}

converge() {
  "$CLI" --sudoers-only --sudoers-config "$CONFIG" --admin-user root -y "$@"
}

snapshot() {
  find "$1" -printf '%P %i %s %T@ %m\n' | sort
}

file_is() {
  [[ -f "$1" && "$(< "$1")" == "$2" ]]
}

mode_is() {
  [[ "$(stat -c '%a' "$1")" == "$2" ]]
}

# 1. Primera corrida: migra heredados, crea 04_ y zz_04_, omite root y ghost.
ROOT1="${WORK}/root1"
new_root "$ROOT1"
D1="${ROOT1}/etc/sudoers.d"
OUT="$(converge --root "$ROOT1" --users "root alice ghost")"
check "crea 00-omarchy-wheel con la regla canónica" file_is "${D1}/00-omarchy-wheel" '%wheel ALL=(ALL:ALL) ALL'
check "00-omarchy-wheel queda 0440" mode_is "${D1}/00-omarchy-wheel" 440
check "retira el heredado 10-installer" test ! -e "${D1}/10-installer"
check "retira el heredado wheel" test ! -e "${D1}/wheel"
check "conserva archivos sin la regla %wheel" test -f "${D1}/50-other"
check "crea 04_alice" file_is "${D1}/04_alice" "$USER_RULE"
check "crea zz_04_alice" file_is "${D1}/zz_04_alice" "$USER_RULE"
check "04_alice queda 0440" mode_is "${D1}/04_alice" 440
check "omite root" test ! -e "${D1}/04_root" -a ! -e "${D1}/zz_04_root"
check "omite cuentas que no existen" test ! -e "${D1}/04_ghost" -a ! -e "${D1}/zz_04_ghost"
check "valida cada regla nueva con visudo -cf" test "$(grep -c '^-cf ' "$VISUDO_LOG")" -eq 3
check "cuenta 5 cambios (wheel, 2 heredados, 2 reglas)" grep -q 'Convergencia completada: 5 cambios' <<< "$OUT"
check "no deja temporales" test -z "$(find "$TMPDIR" -mindepth 1)"

# 2. Idempotencia: la segunda corrida no cambia nada ni llama a visudo.
BEFORE="$(snapshot "$D1")"
: > "$VISUDO_LOG"
OUT="$(converge --root "$ROOT1" --users "root alice ghost")"
check "segunda corrida: 0 cambios" grep -q 'Convergencia completada: 0 cambios' <<< "$OUT"
check "segunda corrida: sin mutaciones en el directorio" test "$BEFORE" == "$(snapshot "$D1")"
check "segunda corrida: sin visudo" test ! -s "$VISUDO_LOG"
check "--check tras converger sale 0" bash -c '"$@" > /dev/null' _ "$CLI" --sudoers-only --sudoers-config "$CONFIG" --admin-user root -y --root "$ROOT1" --users alice --check

# 3. Drift en una regla de usuario: se restaura y cuenta 1 cambio.
chmod u+w "${D1}/04_alice"
printf '%s\n' 'alice ALL=(ALL) ALL' > "${D1}/04_alice"
OUT="$(converge --root "$ROOT1" --users "alice")"
check "restaura 04_alice con drift" file_is "${D1}/04_alice" "$USER_RULE"
check "el drift cuenta 1 cambio" grep -q 'Convergencia completada: 1 cambios' <<< "$OUT"

# 4. DRY_RUN: no escribe ni borra, pero cuenta los cambios previstos.
ROOT2="${WORK}/root2"
new_root "$ROOT2"
D2="${ROOT2}/etc/sudoers.d"
BEFORE="$(snapshot "$D2")"
OUT="$(converge --root "$ROOT2" --users "alice" --dry-run)"
check "--dry-run no muta el directorio" test "$BEFORE" == "$(snapshot "$D2")"
check "--dry-run cuenta 5 cambios previstos" grep -q 'Simulación completada: 5 cambios previstos' <<< "$OUT"
check "--check con drift sale 1" bash -c '"$@" > /dev/null; test $? -eq 1' _ "$CLI" --sudoers-only --sudoers-config "$CONFIG" --admin-user root -y --root "$ROOT2" --users alice --check

# 5. Sin heredados y con el canónico al día: wheel no cuenta cambios.
ROOT3="${WORK}/root3"
mkdir -p "${ROOT3}/etc/sudoers.d"
printf '%s\n' '%wheel ALL=(ALL:ALL) ALL' > "${ROOT3}/etc/sudoers.d/00-omarchy-wheel"
OUT="$(converge --root "$ROOT3")"
check "wheel al día y sin heredados: 0 cambios" grep -q 'Convergencia completada: 0 cambios' <<< "$OUT"

# 6. --sudoers-dir y una configuración propia reemplazan los valores por defecto.
ROOT4="${WORK}/root4"
new_root "$ROOT4"
jq '.sudoers.wheel.file = "01-wheel" | .sudoers.user.files = ["10_{user}"]' "$CONFIG" > "${WORK}/custom.json"
"$CLI" --sudoers-only --sudoers-config "${WORK}/custom.json" --sudoers-dir /srv/sudoers.d \
  --admin-user root -y --root "$ROOT4" --users alice > /dev/null
check "--sudoers-dir y la configuración deciden destino y nombres" \
  test -f "${ROOT4}/srv/sudoers.d/01-wheel" -a -f "${ROOT4}/srv/sudoers.d/10_alice" -a ! -e "${ROOT4}/srv/sudoers.d/04_alice"
check "--sudoers-dir no toca el directorio por defecto" test -f "${ROOT4}/etc/sudoers.d/10-installer"

# 7. Errores claros.
check "--sudoers-only con --layer sale 2" bash -c '"$@" 2> /dev/null; test $? -eq 2' _ "$CLI" --sudoers-only --layer 01 --root "$ROOT4"
check "una configuración que falta aborta" bash -c '! "$@" 2>/dev/null' _ "$CLI" --sudoers-only --sudoers-config "${WORK}/nope.json" --root "$ROOT4"
jq '.sudoers.user.files = ["04_static"]' "$CONFIG" > "${WORK}/bad.json"
check "un nombre sin {user} aborta" bash -c '! "$@" 2>/dev/null' _ "$CLI" --sudoers-only --sudoers-config "${WORK}/bad.json" --root "$ROOT4" --users alice

# 8. Sin root y con el directorio ilegible se lee con sudo -n; si sudo no lo
#    permite, aborta en vez de seguir.
if ((EUID != 0)); then
  ROOT5="${WORK}/root5"
  new_root "$ROOT5"
  chmod 000 "${ROOT5}/etc/sudoers.d"
  cat > "${STUBS}/sudo" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${WORK}/sudo.log"
exit 1
EOF
  chmod +x "${STUBS}/sudo"
  set +e
  ERR="$("$CLI" --sudoers-only --sudoers-config "$CONFIG" --admin-user root -y --root "$ROOT5" --users alice --dry-run 2>&1 > /dev/null)"
  STATUS=$?
  set -e
  chmod 755 "${ROOT5}/etc/sudoers.d"
  rm -f "${STUBS}/sudo"
  check "directorio ilegible: intenta sudo -n" grep -qx -- '-n true' "${WORK}/sudo.log"
  check "directorio ilegible sin sudo -n: aborta" test "$STATUS" -ne 0
  check "directorio ilegible sin sudo -n: explica el motivo" grep -q "sudo -n" <<< "$ERR"
else
  ok "lectura con sudo -n (omitida: las pruebas corren como root)"
fi

# 9. La Capa 01 usa la misma convergencia: omite root, crea cuentas aún no existentes.
ROOT6="${WORK}/root6"
mkdir -p "${ROOT6}/etc"
"$CLI" --layer 01 --root "$ROOT6" --admin-user bob --users "root" --assets-dir "${REPO_ROOT}/share/system" > /dev/null
check "Capa 01 crea 00-omarchy-wheel" test -f "${ROOT6}/etc/sudoers.d/00-omarchy-wheel"
check "Capa 01 crea reglas de bob aunque todavía no exista" test -f "${ROOT6}/etc/sudoers.d/zz_04_bob"
check "Capa 01 omite root" test ! -e "${ROOT6}/etc/sudoers.d/04_root"

printf 'Resumen test-sudoers: %d OK, %d FAIL\n' "$PASS" "$FAIL"
((FAIL == 0))
