#!/usr/bin/env bash
# ==============================================================================
# sudoers.sh — Convergencia idempotente de reglas sudoers
# ==============================================================================
# Dos piezas, compartidas por la Capa 01 y por la entrada --sudoers-only:
#   1. Precedencia de %wheel: la regla con contraseña vive en un único archivo
#      canónico que ordena antes que las reglas NOPASSWD, y los archivos
#      heredados que repetían esa regla se retiran.
#   2. Reglas NOPASSWD por usuario.
#
# El directorio, los nombres de archivo y el texto de las reglas salen del
# archivo editable sudoers.json; este módulo no escribe ninguno de ellos.
# Fijo por diseño: root nunca recibe reglas propias.
#
# Cada archivo se compara con cmp -s antes de mutar, se valida con visudo -cf
# y se instala 0440 root:root. Con --dry-run o --check no se escribe ni se
# borra nada en el directorio: solo se reportan y cuentan los cambios.
# ==============================================================================

set -Eeuo pipefail

if [[ -n "${_WC_SUDOERS_LOADED:-}" ]]; then
  return 0
fi
_WC_SUDOERS_LOADED=1

readonly WC_SUDOERS_EXCLUDED_USER="root"
readonly WC_SUDOERS_USER_PLACEHOLDER="{user}"
# sudo ignora en sudoers.d los nombres con '.', así que un usuario cuyo nombre
# no cumpla este patrón no puede recibir un archivo propio.
readonly WC_SUDOERS_USER_NAME_RE='^[A-Za-z_][A-Za-z0-9_-]*$'

# Estado cargado desde la configuración por sudoers_load_config.
WC_SUDOERS_DIR=""
WC_SUDOERS_WHEEL_FILE=""
WC_SUDOERS_WHEEL_RULE=""
WC_SUDOERS_LEGACY_WHEEL_PATTERN=""
WC_SUDOERS_USER_FILES=()
WC_SUDOERS_USER_RULES=()
# Prefijo de lectura: vacío, o (sudo -n) si el directorio no es legible.
WC_SUDOERS_READER=()

# ------------------------------------------------------------------------------
# Configuración
# ------------------------------------------------------------------------------

# _sudoers_config_string <archivo> <ruta.jq> imprime un texto requerido.
_sudoers_config_string() {
  local file="$1"
  local path="$2"
  local value=""

  if ! value="$(jq -er --arg path "$path" '
    getpath($path | split(".")) | strings | select(length > 0)
  ' "$file")"; then
    log_err "Falta '${path}' (texto no vacío) en ${file}."
    return 1
  fi
  printf '%s\n' "$value"
}

# _sudoers_config_list <archivo> <ruta.jq> <arreglo destino> carga una lista
# requerida y no vacía de textos no vacíos.
_sudoers_config_list() {
  local file="$1"
  local path="$2"
  local -n _list_out="$3"
  local text=""

  if ! jq -e --arg path "$path" '
    getpath($path | split(".")) | arrays and length > 0 and all(.[]; type == "string" and length > 0)
  ' "$file" > /dev/null; then
    log_err "'${path}' debe ser una lista no vacía de textos en ${file}."
    return 1
  fi
  text="$(jq -r --arg path "$path" 'getpath($path | split("."))[]' "$file")"
  mapfile -t _list_out <<< "$text"
}

_sudoers_require_plain_name() {
  local label="$1"
  local name="$2"

  if [[ "$name" == */* ]]; then
    log_err "${label} debe ser un nombre de archivo, no una ruta: '${name}'."
    return 1
  fi
}

# sudoers_load_config <archivo> [directorio] carga la configuración. Un
# directorio no vacío reemplaza al de la configuración (--sudoers-dir).
sudoers_load_config() {
  local file="$1"
  local dir_override="${2:-}"
  local template=""

  if [[ ! -f "$file" ]]; then
    log_err "No existe la configuración de sudoers: ${file}."
    return 1
  fi
  if ! command -v jq > /dev/null; then
    log_err "jq es requerido para leer ${file}."
    return 1
  fi
  if ! jq -e 'type == "object"' "$file" > /dev/null; then
    log_err "${file} no es un objeto JSON válido."
    return 1
  fi

  WC_SUDOERS_DIR="$(_sudoers_config_string "$file" sudoers.dir)"
  [[ -z "$dir_override" ]] || WC_SUDOERS_DIR="$dir_override"
  WC_SUDOERS_WHEEL_FILE="$(_sudoers_config_string "$file" sudoers.wheel.file)"
  WC_SUDOERS_WHEEL_RULE="$(_sudoers_config_string "$file" sudoers.wheel.rule)"
  WC_SUDOERS_LEGACY_WHEEL_PATTERN="$(_sudoers_config_string "$file" sudoers.wheel.legacy_pattern)"
  _sudoers_config_list "$file" sudoers.user.files WC_SUDOERS_USER_FILES
  _sudoers_config_list "$file" sudoers.user.rules WC_SUDOERS_USER_RULES

  if [[ "$WC_SUDOERS_DIR" != /* ]]; then
    log_err "sudoers.dir debe ser una ruta absoluta: '${WC_SUDOERS_DIR}'."
    return 1
  fi
  _sudoers_require_plain_name sudoers.wheel.file "$WC_SUDOERS_WHEEL_FILE"
  for template in "${WC_SUDOERS_USER_FILES[@]}"; do
    _sudoers_require_plain_name sudoers.user.files "$template"
    if [[ "$template" != *"$WC_SUDOERS_USER_PLACEHOLDER"* ]]; then
      log_err "Cada sudoers.user.files debe incluir ${WC_SUDOERS_USER_PLACEHOLDER}: '${template}'."
      return 1
    fi
  done
}

# ------------------------------------------------------------------------------
# Lectura del directorio (con sudo -n si no es legible)
# ------------------------------------------------------------------------------

sudoers_dir_path() {
  path_join "$WC_SUDOERS_DIR"
}

# El directorio real es 0750 root:root. Sin root, una auditoría (--check o
# --dry-run) lo lee con sudo -n; si sudo pide contraseña, se aborta en vez de
# dar por buena una lectura que no ocurrió.
_sudoers_prepare_reader() {
  local dir=""
  dir="$(sudoers_dir_path)"
  WC_SUDOERS_READER=()

  if ((EUID == 0)) || [[ ! -e "$dir" ]] || [[ -r "$dir" && -x "$dir" ]]; then
    return 0
  fi
  if ! sudo -n true; then
    log_err "No se puede leer ${dir} y 'sudo -n' no está permitido. Ejecuta como root o habilita sudo sin contraseña."
    exit 1
  fi
  WC_SUDOERS_READER=(sudo -n)
}

_sudoers_read() {
  "${WC_SUDOERS_READER[@]}" "$@"
}

# _sudoers_matches <esperado> <destino>: 0 si el destino existe y es idéntico,
# 1 si falta o difiere. Un fallo de lectura aborta.
_sudoers_matches() {
  local expected="$1"
  local target="$2"
  local status=0

  _sudoers_read test -f "$target" || return 1
  _sudoers_read cmp -s "$expected" "$target" || status=$?
  case "$status" in
    0) return 0 ;;
    1) return 1 ;;
    *)
      log_err "No se pudo comparar ${target} (cmp salió con ${status})."
      exit 1
      ;;
  esac
}

# _sudoers_collect_legacy_wheel <arreglo destino>: archivos del directorio,
# distintos del canónico, que repiten la regla %wheel con contraseña.
_sudoers_collect_legacy_wheel() {
  local -n _legacy_out="$1"
  local dir=""
  local listing=""
  local name=""
  local status=0
  _legacy_out=()

  dir="$(sudoers_dir_path)"
  _sudoers_read test -d "$dir" || return 0
  if ! listing="$(_sudoers_read find "$dir" -mindepth 1 -maxdepth 1 -type f -printf '%f\n')"; then
    log_err "No se pudo listar ${dir}."
    exit 1
  fi

  while IFS= read -r name; do
    [[ -n "$name" && "$name" != "$WC_SUDOERS_WHEEL_FILE" ]] || continue
    status=0
    _sudoers_read grep -qE -- "$WC_SUDOERS_LEGACY_WHEEL_PATTERN" "${dir}/${name}" || status=$?
    case "$status" in
      0) _legacy_out+=("$name") ;;
      1) ;;
      *)
        log_err "No se pudo leer ${dir}/${name} (grep salió con ${status})."
        exit 1
        ;;
    esac
  done < <(LC_ALL=C sort <<< "$listing")
}

# ------------------------------------------------------------------------------
# Escritura
# ------------------------------------------------------------------------------

is_simulation() {
  [[ "${WC_DRY_RUN}" == true || "${WC_CHECK_ONLY}" == true ]]
}

# sudoers_ensure_file <nombre> <línea>...: deja ${dir}/<nombre> con esas
# líneas. No toca nada si ya coincide; si no, valida con visudo -cf e instala
# 0440 root:root (en sandbox sin root, solo 0440).
sudoers_ensure_file() {
  local name="$1"
  shift
  local dir=""
  local target=""
  local candidate=""

  dir="$(sudoers_dir_path)"
  target="${dir}/${name}"
  make_temp_file candidate "sudoers-${name}"
  printf '%s\n' "$@" > "$candidate"

  if _sudoers_matches "$candidate" "$target"; then
    log_ok "Regla sudoers al día: ${target}"
    return 0
  fi

  log_change "Regla sudoers: ${target}"
  record_change
  visudo -cf "$candidate" > /dev/null
  if is_simulation; then
    printf '%b[DRY-RUN]%b install -o root -g root -m 0440 %s\n' "$WC_C_WARN" "$WC_C_RESET" "$target"
    return 0
  fi

  [[ -d "$dir" ]] || install -d -m 0750 "$dir"
  if ((EUID == 0)); then
    install -o root -g root -m 0440 "$candidate" "$target"
  else
    install -m 0440 "$candidate" "$target"
  fi
}

# ------------------------------------------------------------------------------
# Convergencia
# ------------------------------------------------------------------------------

# Asegura el archivo canónico de %wheel y retira los heredados. El canónico se
# escribe antes de borrar, así nunca falta la regla de wheel.
sudoers_normalize_wheel() {
  local -a legacy=()
  local dir=""
  local name=""

  dir="$(sudoers_dir_path)"
  _sudoers_collect_legacy_wheel legacy
  sudoers_ensure_file "$WC_SUDOERS_WHEEL_FILE" "$WC_SUDOERS_WHEEL_RULE"

  for name in "${legacy[@]}"; do
    log_change "Retirar ${dir}/${name}: su regla %wheel pasa a ${WC_SUDOERS_WHEEL_FILE}"
    record_change
    run_cmd rm -f -- "${dir}/${name}"
  done
}

# sudoers_collect_users <arreglo destino>: --only-user, o --users más el
# administrador, sin repetidos ni vacíos.
sudoers_collect_users() {
  local -n _users_out="$1"
  local -a requested=()
  local text=""
  _users_out=()

  if [[ -n "${WC_ONLY_USER}" ]]; then
    requested=("${WC_ONLY_USER}")
  else
    split_words "${WC_USERS_RAW}" requested
  fi
  [[ -z "${WC_ADMIN_USER}" ]] || requested+=("${WC_ADMIN_USER}")
  ((${#requested[@]} > 0)) || return 0

  text="$(printf '%s\n' "${requested[@]}" | LC_ALL=C sort -u)"
  mapfile -t _users_out <<< "$text"
}

# sudoers_converge_users <solo_existentes:true|false> <usuario>...
# root siempre se omite. Con solo_existentes=true, un usuario que todavía no
# existe se omite: lo configura la Capa 01 después de crearlo.
sudoers_converge_users() {
  local existing_only="$1"
  shift
  local user=""
  local rule=""
  local template=""
  local -a lines=()

  for user in "$@"; do
    [[ -n "$user" ]] || continue
    if [[ "$user" == "$WC_SUDOERS_EXCLUDED_USER" ]]; then
      log_info "Se omite ${user}: no recibe reglas sudoers propias."
      continue
    fi
    if [[ ! "$user" =~ $WC_SUDOERS_USER_NAME_RE ]]; then
      log_err "Nombre de usuario no válido para sudoers.d: '${user}'."
      exit 1
    fi
    if [[ "$existing_only" == true ]] && ! user_exists "$user"; then
      log_info "Se omite ${user}: la cuenta todavía no existe."
      continue
    fi

    lines=()
    for rule in "${WC_SUDOERS_USER_RULES[@]}"; do
      lines+=("${rule//"$WC_SUDOERS_USER_PLACEHOLDER"/"$user"}")
    done
    for template in "${WC_SUDOERS_USER_FILES[@]}"; do
      sudoers_ensure_file "${template//"$WC_SUDOERS_USER_PLACEHOLDER"/"$user"}" "${lines[@]}"
    done
  done
}

# sudoers_converge <solo_existentes:true|false>: carga la configuración y
# converge %wheel y las reglas por usuario.
sudoers_converge() {
  local existing_only="$1"
  local -a users=()

  sudoers_load_config "${WC_SUDOERS_CONFIG}" "${WC_SUDOERS_DIR_OVERRIDE}"
  if ! command -v visudo > /dev/null; then
    log_err "visudo es requerido para validar reglas sudoers (paquete sudo)."
    exit 1
  fi
  _sudoers_prepare_reader

  sudoers_collect_users users
  sudoers_normalize_wheel
  sudoers_converge_users "$existing_only" "${users[@]}"
  log_ok "Reglas sudoers verificadas en $(sudoers_dir_path) para: ${users[*]:-ninguno}"
}
