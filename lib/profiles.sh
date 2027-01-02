#!/usr/bin/env bash
# ==============================================================================
# profiles.sh — Contrato declarativo versionado profiles.yaml -> workstation-converge
# ==============================================================================
# Parsea y valida estrictamente profiles.yaml (esquema v1) y descubre las
# configuraciones hermanas desde la raíz de haku (pacman-repo.yaml, storage.yaml,
# workstation.yaml, converge.yaml, workspace.yaml, assets/packages.json).
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_PROFILES_LOADED:-}" ]]; then
  return 0
fi
_WC_PROFILES_LOADED=1

WC_PROFILES_SCHEMA_VERSION=1
WC_PROFILES_JSON=""
WC_PACMAN_REPO_JSON=""
WC_STORAGE_JSON=""
WC_WORKSTATION_JSON=""
WC_CONVERGE_JSON=""
WC_WORKSPACE_JSON=""
WC_DUOS_JSON=""
WC_BOOTSTRAP_JSON=""
WC_SYNCHUB_JSON=""
WC_GOOGLE_DEV_JSON=""
WC_HAKU_ROOT_RESOLVED=""
WC_ROLE_RESOLVED=""

_profiles_require_python_yaml() {
  if ! command -v python3 >/dev/null 2>&1; then
    log_err "python3 es requerido para leer y validar --profiles."
    return 1
  fi
  if ! python3 -c 'import yaml' >/dev/null 2>&1; then
    log_err "python-yaml (PyYAML) es requerido para leer y validar --profiles."
    return 1
  fi
}

_profiles_derive_haku_root() {
  local profiles_path="$1"
  local explicit_root="${2:-}"

  if [[ -n "$explicit_root" ]]; then
    readlink -f "$explicit_root"
    return 0
  fi

  local abs_path dir parent grand
  abs_path="$(readlink -f "$profiles_path")"
  dir="$(dirname "$abs_path")"
  parent="$(dirname "$dir")"
  grand="$(dirname "$parent")"

  if [[ "$(basename "$dir")" == ".chezmoidata" && "$(basename "$parent")" == "dotfiles" ]]; then
    printf '%s\n' "$grand"
    return 0
  fi

  printf '%s\n' "$dir"
}

_profiles_load_optional_yaml() {
  local path="$1"
  local expected_key="$2"
  local expected_type="${3:-dict}"
  local empty_json="{}"
  [[ "$expected_type" == "list" ]] && empty_json="[]"

  if [[ -z "$path" || ! -f "$path" ]]; then
    printf '%s\n' "$empty_json"
    return 0
  fi

  python3 - "$path" "$expected_key" "$expected_type" <<'PY'
import json, sys, yaml

path, expected_key, expected_type = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path, "r", encoding="utf-8") as fh:
        data = yaml.safe_load(fh)
except Exception as exc:
    print(f"Error al parsear YAML '{path}': {exc}", file=sys.stderr)
    sys.exit(1)

if expected_type == "list":
    if not isinstance(data, dict) or expected_key not in data or not isinstance(data[expected_key], list):
        print(f"Esquema inválido en '{path}': se esperaba lista raíz '{expected_key}'.", file=sys.stderr)
        sys.exit(1)
    print(json.dumps(data[expected_key], ensure_ascii=False))
    sys.exit(0)

if not isinstance(data, dict) or expected_key not in data or not isinstance(data[expected_key], dict):
    print(f"Esquema inválido en '{path}': se esperaba objeto raíz '{expected_key}'.", file=sys.stderr)
    sys.exit(1)

print(json.dumps(data[expected_key], ensure_ascii=False))
PY
}

# Valida profiles.yaml contra el esquema v1 y emite JSON normalizado en stdout.
profiles_validate_and_parse() {
  local profiles_path="$1"

  if [[ -z "$profiles_path" ]]; then
    log_err "--profiles requiere una ruta a profiles.yaml."
    return 2
  fi
  if [[ ! -f "$profiles_path" ]]; then
    log_err "Archivo de perfiles no encontrado: ${profiles_path}"
    return 1
  fi

  _profiles_require_python_yaml || return 1

  python3 - "$profiles_path" "$WC_PROFILES_SCHEMA_VERSION" <<'PY'
import json, re, sys, yaml

path = sys.argv[1]
supported_version = int(sys.argv[2])
user_re = re.compile(r"^[a-z_][a-z0-9_-]{0,31}$")
pack_re = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_-]*$")

def fail(msg):
    print(f"profiles.yaml inválido ({path}): {msg}", file=sys.stderr)
    sys.exit(1)

try:
    with open(path, "r", encoding="utf-8") as fh:
        raw = yaml.safe_load(fh)
except Exception as exc:
    fail(f"error de sintaxis YAML: {exc}")

if not isinstance(raw, dict):
    fail("la raíz debe ser un mapeo YAML.")

if "profiles" not in raw or not isinstance(raw["profiles"], dict):
    fail("falta la clave raíz obligatoria 'profiles' (mapeo).")

p = raw["profiles"]

schema_ver = p.get("schema_version", supported_version)
if isinstance(schema_ver, bool) or not isinstance(schema_ver, int) or schema_ver != supported_version:
    fail(f"'profiles.schema_version' debe ser entero {supported_version} (recibido: {schema_ver!r}).")

shells = p.get("shells")
if not isinstance(shells, dict) or not shells:
    fail("'profiles.shells' debe ser un mapeo no vacío.")

for sname, sdata in shells.items():
    if not isinstance(sname, str) or not sname:
        fail("clave inválida en 'profiles.shells'.")
    if not isinstance(sdata, dict):
        fail(f"'profiles.shells.{sname}' debe ser un mapeo.")
    stype = sdata.get("type")
    if not isinstance(stype, str) or not stype:
        fail(f"'profiles.shells.{sname}.type' debe ser un string no vacío.")
    prefix = sdata.get("prefix")
    if not isinstance(prefix, str) or not prefix.startswith("/"):
        fail(f"'profiles.shells.{sname}.prefix' debe ser una ruta absoluta (ej. '/usr').")
    for opt_str in ("config_dir", "repo_branch", "sddm_session"):
        if opt_str in sdata and not isinstance(sdata[opt_str], str):
            fail(f"'profiles.shells.{sname}.{opt_str}' debe ser string.")

recipes = p.get("recipes")
if not isinstance(recipes, dict) or not recipes:
    fail("'profiles.recipes' debe ser un mapeo no vacío.")

for rname, rdata in recipes.items():
    if not isinstance(rname, str) or not rname:
        fail("clave inválida en 'profiles.recipes'.")
    if not isinstance(rdata, dict):
        fail(f"'profiles.recipes.{rname}' debe ser un mapeo.")
    shell_ref = rdata.get("shell")
    if not isinstance(shell_ref, str) or shell_ref not in shells:
        fail(f"'profiles.recipes.{rname}.shell' referencia un shell inexistente: {shell_ref!r}.")
    packs = rdata.get("packs")
    if not isinstance(packs, list) or not all(isinstance(x, str) and pack_re.match(x) for x in packs):
        fail(f"'profiles.recipes.{rname}.packs' debe ser una lista de nombres de pack válidos.")

users = p.get("users")
if not isinstance(users, dict) or not users:
    fail("'profiles.users' debe ser un mapeo no vacío.")

for uname, udata in users.items():
    if not isinstance(uname, str) or not user_re.match(uname) or uname == "root":
        fail(f"usuario inválido o protegido en 'profiles.users': {uname!r}.")
    if not isinstance(udata, dict):
        fail(f"'profiles.users.{uname}' debe ser un mapeo.")
    for req_bool in ("enabled", "linger", "disposable"):
        if req_bool not in udata or not isinstance(udata[req_bool], bool):
            fail(f"'profiles.users.{uname}.{req_bool}' es obligatorio y debe ser booleano (true/false).")
    recipe_ref = udata.get("recipe")
    if not isinstance(recipe_ref, str) or recipe_ref not in recipes:
        fail(f"'profiles.users.{uname}.recipe' referencia una receta inexistente: {recipe_ref!r}.")
    extra_packs = udata.get("extra_packs", [])
    if not isinstance(extra_packs, list) or not all(isinstance(x, str) and pack_re.match(x) for x in extra_packs):
        fail(f"'profiles.users.{uname}.extra_packs' debe ser una lista de nombres de pack válidos.")
    amnesic = udata.get("amnesic")
    if not isinstance(amnesic, str) or amnesic not in ("", "ram", "btrfs"):
        fail(f"'profiles.users.{uname}.amnesic' debe ser '', 'ram' o 'btrfs' (recibido: {amnesic!r}).")
    if "personal_agents" in udata and not isinstance(udata["personal_agents"], bool):
        fail(f"'profiles.users.{uname}.personal_agents' debe ser booleano.")

normalized = {
    "schema_version": schema_ver,
    "packs_dir": p.get("packs_dir", "dotfiles/packs"),
    "shells": shells,
    "recipes": recipes,
    "users": users,
}
print(json.dumps(normalized, ensure_ascii=False))
PY
}

# Carga profiles.yaml y datos hermanos en memoria, poblando variables WC_* derivadas.
profiles_load() {
  local profiles_path="$1"

  WC_PROFILES_JSON="$(profiles_validate_and_parse "$profiles_path")" || return $?
  WC_HAKU_ROOT_RESOLVED="$(_profiles_derive_haku_root "$profiles_path" "${WC_HAKU_ROOT:-}")"

  local data_dir
  data_dir="$(dirname "$(readlink -f "$profiles_path")")"

  local pacman_repo_yaml="${WC_PACMAN_REPO_CONFIG:-${data_dir}/pacman-repo.yaml}"
  local storage_yaml="${WC_STORAGE_CONFIG:-${data_dir}/storage.yaml}"
  local workstation_yaml="${WC_WORKSTATION_CONFIG:-${data_dir}/workstation.yaml}"
  local converge_yaml="${WC_CONVERGE_CONFIG:-${data_dir}/converge.yaml}"
  local workspace_yaml="${WC_WORKSPACE_CONFIG:-${data_dir}/workspace.yaml}"
  local duos_yaml="${WC_DUOS_CONFIG:-${data_dir}/duos.yaml}"
  local bootstrap_yaml="${WC_BOOTSTRAP_CONFIG:-${data_dir}/bootstrap.yaml}"
  local synchub_yaml="${WC_SYNCHUB_CONFIG:-${data_dir}/synchub.yaml}"
  local google_dev_yaml="${WC_GOOGLE_DEV_CONFIG:-${data_dir}/google-dev.yaml}"

  WC_PACMAN_REPO_JSON="$(_profiles_load_optional_yaml "$pacman_repo_yaml" "pacman_repo")" || return 1
  WC_STORAGE_JSON="$(_profiles_load_optional_yaml "$storage_yaml" "storage")" || return 1
  WC_WORKSTATION_JSON="$(_profiles_load_optional_yaml "$workstation_yaml" "workstation")" || return 1
  WC_CONVERGE_JSON="$(_profiles_load_optional_yaml "$converge_yaml" "converge")" || return 1
  WC_WORKSPACE_JSON="$(_profiles_load_optional_yaml "$workspace_yaml" "workspace")" || return 1
  WC_DUOS_JSON="$(_profiles_load_optional_yaml "$duos_yaml" "duos" "list")" || return 1
  WC_BOOTSTRAP_JSON="$(_profiles_load_optional_yaml "$bootstrap_yaml" "bootstrap")" || return 1
  WC_SYNCHUB_JSON="$(_profiles_load_optional_yaml "$synchub_yaml" "synchub")" || return 1
  WC_GOOGLE_DEV_JSON="$(_profiles_load_optional_yaml "$google_dev_yaml" "google_dev")" || return 1

  # Resolver rol: flag explícito > HAKU_ROLE > workstation.yaml > padre
  local yaml_role=""
  yaml_role="$(jq -r '.role // empty' <<< "$WC_WORKSTATION_JSON")"
  WC_ROLE_RESOLVED="${WC_ROLE:-${HAKU_ROLE:-${yaml_role:-padre}}}"
  case "$WC_ROLE_RESOLVED" in
    padre|hija) ;;
    *)
      log_err "Rol inválido: '${WC_ROLE_RESOLVED}' (esperado: padre o hija)."
      return 2
      ;;
  esac

  # Descubrir assets/packages.json si no fue pasado por --packages-file
  if [[ -z "${WC_PACKAGES_FILE:-}" && -f "${WC_HAKU_ROOT_RESOLVED}/assets/packages.json" ]]; then
    WC_PACKAGES_FILE="${WC_HAKU_ROOT_RESOLVED}/assets/packages.json"
  fi

  # Poblar listas de usuarios desde profiles.yaml si no fueron sobrescritas por flags:
  # - WC_USERS_RAW: SOLO perfiles base (enabled == true y disposable == false) -> wheel/sudoers
  # - WC_DISPOSABLE_USERS_RAW: TODOS los perfiles disposable == true habilitados -> sin wheel/sudoers
  if [[ -z "${WC_USERS_RAW:-}" ]]; then
    WC_USERS_RAW="$(profiles_list_users base | paste -sd ' ' -)"
  fi
  if [[ -z "${WC_DISPOSABLE_USERS_RAW:-}" ]]; then
    WC_DISPOSABLE_USERS_RAW="$(profiles_list_users disposable | paste -sd ' ' -)"
  fi
  if [[ -z "${WC_LINGER_USERS_RAW:-}" ]]; then
    WC_LINGER_USERS_RAW="$(profiles_list_users linger | paste -sd ' ' -)"
  fi
}

# Lista usuarios según categoría:
#   enabled    -> enabled == true
#   disabled   -> enabled == false
#   persistent -> enabled == true and amnesic == ""
#   disposable -> enabled == true and disposable == true
#   amnesic    -> enabled == true and amnesic != ""
#   linger     -> enabled == true and linger == true
#   base       -> enabled == true and disposable == false
profiles_list_users() {
  local kind="$1"
  local jq_filter=""

  case "$kind" in
    enabled)    jq_filter='.users | to_entries[] | select(.value.enabled == true) | .key' ;;
    disabled)   jq_filter='.users | to_entries[] | select(.value.enabled == false) | .key' ;;
    persistent) jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.amnesic == "") | .key' ;;
    disposable) jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.disposable == true) | .key' ;;
    amnesic)    jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.amnesic != "") | .key' ;;
    linger)     jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.linger == true) | .key' ;;
    base)       jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.disposable == false) | .key' ;;
    disposable-non-amnesic) jq_filter='.users | to_entries[] | select(.value.enabled == true and .value.disposable == true and .value.amnesic == "") | .key' ;;
    revoked-sudo) jq_filter='.users | to_entries[] | select(.value.enabled == false or .value.disposable == true) | .key' ;;
    *)
      log_err "Categoría de usuarios desconocida en profiles_list_users: '${kind}'"
      return 2
      ;;
  esac

  jq -r "$jq_filter" <<< "$WC_PROFILES_JSON"
}

profiles_user_enabled() {
  local user="$1"
  jq -e --arg u "$user" '.users[$u].enabled == true' <<< "$WC_PROFILES_JSON" >/dev/null
}

profiles_user_shell() {
  local user="$1"
  jq -r --arg u "$user" '.users[$u].recipe as $r | .recipes[$r].shell // empty' <<< "$WC_PROFILES_JSON"
}

profiles_shell_field() {
  local shell_name="$1"
  local field="$2"
  jq -r --arg s "$shell_name" --arg f "$field" '.shells[$s][$f] // empty' <<< "$WC_PROFILES_JSON"
}
