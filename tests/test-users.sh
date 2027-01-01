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

# 6. Nuevos flags quirúrgicos (C3/C5/C6): --help, exclusión mutua y cero efectos laterales
for mode in amnesic hardware sddm; do
  assert_ok "--help expone --${mode}-only" grep -q -- "--${mode}-only" <<< "$help_out"
  rc=0
  "$BIN" "--${mode}-only" --layer 01 >/dev/null 2>&1 || rc=$?
  assert_ok "--${mode}-only con --layer devuelve exit 2" test "$rc" -eq 2
  rc=0
  "$BIN" "--${mode}-only" --users-only >/dev/null 2>&1 || rc=$?
  assert_ok "--${mode}-only con --users-only devuelve exit 2" test "$rc" -eq 2
done

# 7. --amnesic-only sin --disposable-users es limpio y no toca sudoers/sddm
amn_out="$("$BIN" --amnesic-only --root "$TMP_ROOT" --check --non-interactive 2>&1)"
assert_ok "--amnesic-only sin --disposable-users sale 0" grep -q 'Sin usuarios volátiles/amnésicos' <<< "$amn_out"
assert_ok "--amnesic-only no toca /etc/sudoers.d" test ! -e "${TMP_ROOT}/etc/sudoers.d"

# 8. up_set_disposable_users reemplaza la lista canónica como SSoT
# shellcheck source=../lib/user-provisioning.sh
source "${REPO_ROOT}/lib/user-provisioning.sh"
up_set_disposable_users "tmp-disp-1" "tmp-disp-2"
assert_ok "up_set_disposable_users reconoce cuenta configurada" up_is_disposable_user "tmp-disp-1"
assert_ok "up_set_disposable_users ignora lista canónica si hay override" bash -c 'source "'"${REPO_ROOT}"'/lib/user-provisioning.sh"; up_set_disposable_users "only-me"; ! up_is_disposable_user "niri-test"'

# 9. --help expone --linger-users (opt-in) y step_01_audio_guard enmascara fluidsynth y limpia pipewire de default.target.wants
assert_ok "--help expone --linger-users" grep -q -- '--linger-users' <<< "$help_out"
AUDIO_ROOT="$(mktemp -d)"
mkdir -p "${AUDIO_ROOT}/usr/lib/systemd/user" \
  "${AUDIO_ROOT}/home/niri/.config/systemd/user/default.target.wants"
: > "${AUDIO_ROOT}/usr/lib/systemd/user/fluidsynth.service"
ln -s /usr/lib/systemd/user/pipewire.service "${AUDIO_ROOT}/home/niri/.config/systemd/user/default.target.wants/pipewire.service"
ln -s /usr/lib/systemd/user/pipewire-pulse.service "${AUDIO_ROOT}/home/niri/.config/systemd/user/default.target.wants/pipewire-pulse.service"
ln -s /usr/lib/systemd/user/filter-chain.service "${AUDIO_ROOT}/home/niri/.config/systemd/user/default.target.wants/filter-chain.service"
# shellcheck disable=SC2034,SC2329
_test_audio_guard() (
  WC_ROOT="${AUDIO_ROOT}"
  WC_DRY_RUN=false
  WC_CHECK_ONLY=false
  WC_CHANGES=0
  log_ok() { :; }
  log_change() { :; }
  record_change() { WC_CHANGES=$((WC_CHANGES + 1)); }
  path_join() { printf "%s/%s" "${WC_ROOT%/}" "${1#/}"; }
  is_real_system() { return 1; }
  # shellcheck source=../lib/layers/01-core.sh
  source "${REPO_ROOT}/lib/layers/01-core.sh"
  step_01_audio_guard
  [[ -L "${WC_ROOT}/etc/systemd/user/fluidsynth.service" ]] &&
  [[ "$(readlink "${WC_ROOT}/etc/systemd/user/fluidsynth.service")" == "/dev/null" ]] &&
  [[ ! -e "${WC_ROOT}/home/niri/.config/systemd/user/default.target.wants/pipewire.service" ]] &&
  [[ ! -e "${WC_ROOT}/home/niri/.config/systemd/user/default.target.wants/pipewire-pulse.service" ]] &&
  [[ ! -e "${WC_ROOT}/home/niri/.config/systemd/user/default.target.wants/filter-chain.service" ]] &&
  [[ "$WC_CHANGES" -eq 4 ]]
  WC_CHANGES=0
  step_01_audio_guard
  [[ "$WC_CHANGES" -eq 0 ]]
)
assert_ok "step_01_audio_guard enmascara fluidsynth y retira pipewire de default.target.wants (idempotente)" _test_audio_guard
rm -rf "$AUDIO_ROOT"

# 10. Scripts de build diarios usan setpriv (sin PAM) en vez de runuser/sudo -u
assert_ok "update-niri-desktop.sh usa setpriv y no runuser" bash -c '
  grep -q "setpriv " "'"${REPO_ROOT}"'/share/system/usr/bin/update-niri-desktop.sh" &&
  ! grep -q "runuser " "'"${REPO_ROOT}"'/share/system/usr/bin/update-niri-desktop.sh"
'
assert_ok "update-nyxuri-desktop.sh usa setpriv y no runuser ni sudo -u" bash -c '
  grep -q "setpriv " "'"${REPO_ROOT}"'/share/system/usr/bin/update-nyxuri-desktop.sh" &&
  ! grep -qE "^[^#]*(runuser |sudo -u )" "'"${REPO_ROOT}"'/share/system/usr/bin/update-nyxuri-desktop.sh"
'
assert_ok "pj-niri-cargo-build.sh usa setpriv y no sudo -u" bash -c '
  grep -q "setpriv " "'"${REPO_ROOT}"'/share/system/usr/bin/pj-niri-cargo-build.sh" &&
  ! grep -qE "^[^#]*sudo -u " "'"${REPO_ROOT}"'/share/system/usr/bin/pj-niri-cargo-build.sh"
'

echo "Resumen test-users: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
