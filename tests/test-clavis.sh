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
touch "${TMP_ROOT}/etc/xdg/quickshell/clavis/shell.qml"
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

"$BIN" --layer 04 --only-user niri --root "$TMP_ROOT" --non-interactive >/dev/null
args=(--layer 04 --only-user niri --root "$TMP_ROOT" --check --non-interactive)
rc=0
out="$("$BIN" "${args[@]}" 2>&1)" || rc=$?
assert_ok "Capa 04 detecta variantes que faltan con Clavis base instalado" test "$rc" -eq 1
assert_ok "Classic usa personal-classic y su prefijo" grep -Fq '(personal-classic) en /opt/clavis-classic ' <<< "$out"
assert_ok "Upstream usa main y su prefijo" grep -Fq '(main) en /opt/clavis-upstream ' <<< "$out"
assert_ok "Hyprland usa codex/hyprland y su prefijo" grep -Fq '(codex/hyprland) en /opt/clavis-hyprland ' <<< "$out"
mkdir -p "$TMP_ROOT"/opt/clavis-{classic/share,upstream/etc/xdg,hyprland/etc/xdg}/quickshell/clavis
for target in "$TMP_ROOT"/opt/clavis-{classic/share,upstream/etc/xdg,hyprland/etc/xdg}/quickshell/clavis; do
  touch "$target/shell.qml"
done
out="$("$BIN" "${args[@]}" 2>&1)"
assert_ok "Capa 04 converge con los cuatro escritorios presentes" grep -q '0 diferencias' <<< "$out"

out="$("$BIN" "${args[@]}" --quickshell-branch haku-shell --install-prefix /opt/custom \
  --clavis-config-dir /opt/custom/etc/xdg/quickshell/clavis 2>&1 || true)"
assert_ok "Capa 04 conserva el perfil único con flags explícitas" grep -Fq '1 diferencias' <<< "$out"
assert_ok "Capa 04 aplica flags explícitas al perfil único" grep -Fq '(haku-shell) en /opt/custom ' <<< "$out"

verify_variant_builds() (
  local build_root="$TMP_ROOT/build-test" origin upstream manifest branch prefix config source
  mkdir -p "$build_root/src" "$build_root/remotes"
  origin="$build_root/remotes/origin"
  upstream="$build_root/remotes/upstream"
  for source in "$origin" "$upstream"; do
    git -c init.defaultBranch=main init -q "$source"
    git -C "$source" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm initial --allow-empty
  done
  git -C "$origin" branch personal-classic
  git -C "$upstream" branch codex/hyprland
  manifest="$build_root/manifest.json"
  jq --arg origin "$origin" --arg upstream "$upstream" --arg dir "$build_root" '
    .repos.quickshell.url = $origin | .repos.quickshell.upstream = $upstream |
    .variants |= map(.prefix |= ($dir + .) | .config_dir |= ($dir + .))
  ' "$MANIFEST" > "$manifest"
  # shellcheck source=../lib/common.sh
  source "$REPO_ROOT/lib/common.sh"
  # shellcheck source=../lib/desktops/clavis.sh
  source "$REPO_ROOT/lib/desktops/clavis.sh"
  WC_ROOT=/ WC_BUILD_DIR="$build_root/src" WC_CLAVIS_MANIFEST="$manifest"
  WC_ADMIN_USER="$(id -un)" WC_DRY_RUN=false WC_CHECK_ONLY=false WC_CHANGES=0
  # shellcheck disable=SC2329 # invoked by the sourced build module
  run_as_user() {
    shift
    "$@"
  }
  # shellcheck disable=SC2329 # invoked by the sourced build module
  cmake() {
    case "$1" in
      -S)
        local arg destination=""
        for arg in "$@"; do
          if [[ "$arg" == "-DCLAVIS_CONFIG_INSTALL_DIR="* ]]; then
            destination="${arg#*=}"
          fi
        done
        test -n "$destination"
        test "$(git branch --show-current)" != ""
        printf '%s\n' "$destination" > expected-destination
        ;;
      --build) test -f expected-destination ;;
      --install)
        mkdir -p -- "$(< expected-destination)"
        touch "$(< expected-destination)/shell.qml"
        ;;
      *) return 1 ;;
    esac
  }
  clavis_build_variants
  test "$WC_CHANGES" = 6
  while IFS=$'\t' read -r source branch prefix config; do
    test "$(git -C "$WC_BUILD_DIR/$source" branch --show-current)" = "$branch"
    test -d "$config"
    [[ "$config" == "$prefix/"* ]]
  done < <(jq -r '.variants[] | [.source_dir,.branch,.prefix,.config_dir]|@tsv' "$manifest")
  WC_CHANGES=0
  clavis_build_variants
  test "$WC_CHANGES" = 0
)
verify_variant_builds
printf 'Layer 04 creates all three clean checkouts, passes their CMake destinations, and does zero additional work.\n'

echo "Resumen test-clavis: ${PASS} OK, ${FAIL} FAIL"
(( FAIL == 0 ))
