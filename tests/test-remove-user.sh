#!/usr/bin/env bash
# Pruebas dedicadas de salvaguardas de seguridad de workstation-remove-user

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${ROOT_DIR}/bin/workstation-remove-user"
WC_BIN="${ROOT_DIR}/bin/workstation-converge"
PASS=0
FAIL=0

pass() { printf '[OK]   %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

assert_fails_with() {
  local expected="$1" msg="$2"
  shift 2
  local out="" rc=0
  out="$("$@" 2>&1)" || rc=$?
  if (( rc != 0 )) && [[ "$out" == *"$expected"* ]]; then
    pass "$msg"
  else
    fail "$msg (rc=${rc}, esperado='${expected}', out='${out}')"
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 1. --help funciona en workstation-remove-user y workstation-converge
bin_help="$("$BIN" --help)"
if grep -Fq "remove-user.hash" <<< "$bin_help"; then
  pass "workstation-remove-user --help documenta remove-user.hash"
else
  fail "workstation-remove-user --help incompleto"
fi
wc_help="$("$WC_BIN" --help)"
if grep -Fq -- "--remove-user" <<< "$wc_help"; then
  pass "workstation-converge --help expone --remove-user"
else
  fail "workstation-converge --help no expone --remove-user"
fi

# 2. Rechazo estricto sin TTY real (stdin redirigido)
assert_fails_with "se requiere un terminal interactivo" "rechaza ejecución sin TTY real (init)" \
  bash -c "printf 'secret\n' | '${BIN}' init"
assert_fails_with "se requiere un terminal interactivo" "rechaza ejecución sin TTY real (remove)" \
  bash -c "printf 'secret\n' | '${BIN}' remove alice"
assert_fails_with "se requiere un terminal interactivo" "workstation-converge --remove-user rechaza sin TTY" \
  bash -c "printf 'secret\n' | '${WC_BIN}' --remove-user alice"

# 3. Cargar librería para pruebas directas de salvaguardas
# shellcheck source=../lib/system/remove-user.sh
source "${ROOT_DIR}/lib/system/remove-user.sh"

# Validación de nombres y cuentas protegidas
assert_fails_with "nombre de usuario local inválido" "rechaza traversal ../root" \
  remove_user_validate_target "../root" "niri"
assert_fails_with "nombre de usuario local inválido" "rechaza mayúsculas" \
  remove_user_validate_target "Alice" "niri"
assert_fails_with "cuenta protegida: root" "protege root incondicionalmente" \
  remove_user_validate_target "root" "niri"
assert_fails_with "cuenta protegida: niri" "protege usuario invocador" \
  remove_user_validate_target "niri" "niri"
if remove_user_validate_target "disposable-01" "niri"; then
  pass "acepta usuario local desechable válido"
else
  fail "rechazó usuario local válido"
fi

# Validación de UID y HOME canónico
FAKE_PASSWD="$TMP/passwd"
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME/alice" "$FAKE_HOME/shared"
cat <<PASSWD > "$FAKE_PASSWD"
root:x:0:0:root:/root:/bin/bash
sysuser:x:999:999::${FAKE_HOME}/sysuser:/bin/bash
nobody:x:65534:65534::${FAKE_HOME}/nobody:/bin/bash
alice:x:1500:1500::${FAKE_HOME}/alice:/bin/bash
dup1:x:1501:1501::${FAKE_HOME}/shared:/bin/bash
dup2:x:1502:1502::${FAKE_HOME}/shared:/bin/bash
PASSWD

WC_REMOVE_USER_PASSWD="$FAKE_PASSWD" WC_REMOVE_USER_HOME_ROOT="$FAKE_HOME" \
  assert_fails_with "UID protegido: 0" "rechaza UID 0" \
  remove_user_check_home "root" "0" "/root"

WC_REMOVE_USER_PASSWD="$FAKE_PASSWD" WC_REMOVE_USER_HOME_ROOT="$FAKE_HOME" \
  assert_fails_with "UID protegido: 999" "rechaza UID < 1000" \
  remove_user_check_home "sysuser" "999" "${FAKE_HOME}/sysuser"

WC_REMOVE_USER_PASSWD="$FAKE_PASSWD" WC_REMOVE_USER_HOME_ROOT="$FAKE_HOME" \
  assert_fails_with "UID protegido: 65534" "rechaza UID 65534 (nobody)" \
  remove_user_check_home "nobody" "65534" "${FAKE_HOME}/nobody"

WC_REMOVE_USER_PASSWD="$FAKE_PASSWD" WC_REMOVE_USER_HOME_ROOT="$FAKE_HOME" \
  assert_fails_with "HOME no canónico o cuenta compartida" "rechaza HOME fuera de /home/<user>" \
  remove_user_check_home "alice" "1500" "/tmp/alice"

WC_REMOVE_USER_PASSWD="$FAKE_PASSWD" WC_REMOVE_USER_HOME_ROOT="$FAKE_HOME" \
  assert_fails_with "HOME no canónico o cuenta compartida" "rechaza HOME compartido entre dos cuentas" \
  remove_user_check_home "dup1" "1501" "${FAKE_HOME}/shared"

# 4. Salvaguardas del archivo hash (no sobrescribir, rechazar symlink, rechazar permisos/dueño inválidos, formato sha512-crypt)
HASH_EXISTING="$TMP/existing.hash"
touch "$HASH_EXISTING"
assert_fails_with "ya existe" "remove_user_init_hash no sobrescribe archivo existente" \
  remove_user_init_hash "$HASH_EXISTING"

ln -s "$HASH_EXISTING" "$TMP/link.hash"
assert_fails_with "falta" "remove_user_authenticate rechaza symlink" \
  remove_user_authenticate "$TMP/link.hash"
assert_fails_with "falta" "remove_user_authenticate rechaza archivo inexistente" \
  remove_user_authenticate "$TMP/missing.hash"

# 5. Prueba real con PTY (python3 pty) para remove_user_init_hash + verificación sha512-crypt salteada
PTY_HASH="$TMP/pty.hash"
python3 - "$ROOT_DIR/lib/system/remove-user.sh" "$PTY_HASH" <<'PY'
import os, pty, select, sys, time

lib_path, hash_path = sys.argv[1], sys.argv[2]
pid, master = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", f"source '{lib_path}' && remove_user_init_hash '{hash_path}'"])

out = b""
sent = 0
deadline = time.time() + 10
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
        if sent == 0 and b"Nueva contrase" in out:
            os.write(master, b"HakuTestSecret!42\n")
            sent = 1
        elif sent == 1 and b"Repite la contrase" in out:
            os.write(master, b"HakuTestSecret!42\n")
            sent = 2
    wpid, status = os.waitpid(pid, os.WNOHANG)
    if wpid == pid:
        os.close(master)
        rc = os.waitstatus_to_exitcode(status)
        if rc != 0:
            print(f"PTY init failed rc={rc}: {out.decode(errors='replace')}", file=sys.stderr)
            sys.exit(1)
        sys.exit(0)
os.close(master)
_, status = os.waitpid(pid, 0)
rc = os.waitstatus_to_exitcode(status)
if rc != 0:
    print(f"PTY init failed rc={rc}: {out.decode(errors='replace')}", file=sys.stderr)
    sys.exit(1)
PY

if [[ -f "$PTY_HASH" && "$(stat -c '%a' "$PTY_HASH")" == "600" ]]; then
  pass "remove_user_init_hash con PTY real crea archivo modo 0600"
else
  fail "remove_user_init_hash no creó archivo 0600"
fi

stored_hash="$(< "$PTY_HASH")"
if [[ "$stored_hash" =~ ^\$6\$([A-Za-z0-9./]{1,16})\$[A-Za-z0-9./]{86}$ ]]; then
  pass "remove_user_init_hash genera hash sha512-crypt salteado válido"
  salt="${BASH_REMATCH[1]}"
  good="$(printf '%s\n' "HakuTestSecret!42" | openssl passwd -6 -salt "$salt" -stdin)"
  bad="$(printf '%s\n' "WrongSecret" | openssl passwd -6 -salt "$salt" -stdin)"
  if [[ "$good" == "$stored_hash" && "$bad" != "$stored_hash" ]]; then
    pass "verificación sha512-crypt acepta contraseña correcta y rechaza incorrecta"
  else
    fail "verificación sha512-crypt falló"
  fi
else
  fail "formato de hash inválido: ${stored_hash}"
fi

printf 'Resumen test-remove-user: %d OK, %d FAIL\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
