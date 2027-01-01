#!/usr/bin/env bash
#
# sandbox-btrfs-manager.sh: Gestor de Sesión Amnésica Desechable con Btrfs CoW
# Restaura instantáneamente /home/sandbox desde la plantilla /home/.sandbox-golden
# al arrancar el sistema, al iniciar sesión, al cerrar sesión o por comando manual.
#

set -eo pipefail

# shellcheck source=/dev/null
source /usr/lib/workstation-converge/session-home.sh

LOG_FILE="/var/log/sandbox-btrfs.log"
TARGET_USER="sandbox"
TARGET_HOME="/home/sandbox"
GOLDEN_SUBVOL="/home/.sandbox-golden"

log() {
    local msg
    msg="[$(date "+%Y-%m-%d %H:%M:%S")] [sandbox-btrfs] $*"
    echo "$msg"
    if [[ -w "$LOG_FILE" ]] || [[ ! -e "$LOG_FILE" && -w "/var/log" ]]; then
        echo "$msg" >> "$LOG_FILE" 2>/dev/null || true
    fi
}

ensure_golden() {
    [[ ! -L "$GOLDEN_SUBVOL" ]] || return 1
    if [[ ! -e "$GOLDEN_SUBVOL" && ! -L "$GOLDEN_SUBVOL" ]]; then
        log "Creando subvolumen dorado en $GOLDEN_SUBVOL..."
        btrfs subvolume create "$GOLDEN_SUBVOL"
        if [[ -d /etc/amnesic-skel ]]; then
            cp -RT /etc/amnesic-skel "$GOLDEN_SUBVOL"
        fi
    fi
    [[ "$(stat -c %u -- "$GOLDEN_SUBVOL")" == 0 ]] || return 1
    btrfs subvolume show "$GOLDEN_SUBVOL" >/dev/null
}

do_rollback() {
    log "Ejecutando rollback instantáneo CoW para '$TARGET_USER'..."
    local record
    record="$(getent -s files passwd "$TARGET_USER")" || return 0
    [[ "$(cut -d: -f6 <<< "$record")" == "$TARGET_HOME" ]] || return 1
    [[ "$(realpath -m -- "$TARGET_HOME")" == "$TARGET_HOME" ]] || return 1
    if mountpoint -q "$TARGET_HOME"; then
        log "El HOME de '$TARGET_USER' es un punto de montaje; se cancela el rollback."
        return 1
    fi
    ensure_golden

    # 1. Terminar de forma contundente cualquier proceso residual del usuario
    if id "$TARGET_USER" &>/dev/null; then
        local user_uid
        user_uid=$(id -u "$TARGET_USER")
        pkill -u "$TARGET_USER" -9 2>/dev/null || true
    fi

    sleep 0.3

    # 2. Eliminar subvolumen modificado si existe
    if [[ -d "$TARGET_HOME" ]]; then
        if btrfs subvolume show "$TARGET_HOME" >/dev/null 2>&1; then
            log "Eliminando subvolumen anterior de $TARGET_HOME..."
            btrfs subvolume delete "$TARGET_HOME" >/dev/null
        else
            log "$TARGET_HOME no es un subvolumen; se conserva como respaldo."
            [[ ! -e "${TARGET_HOME}.pre-amnesic" && ! -L "${TARGET_HOME}.pre-amnesic" ]] || return 1
            mv -T -- "$TARGET_HOME" "${TARGET_HOME}.pre-amnesic"
        fi
    fi

    # 3. Crear nuevo snapshot instantáneo desde la plantilla dorada
    log "Creando nuevo snapshot limpio en $TARGET_HOME..."
    btrfs subvolume snapshot "$GOLDEN_SUBVOL" "$TARGET_HOME" >/dev/null

    # 4. Asegurar propiedad y permisos estrictos
    chown -R "${TARGET_USER}:${TARGET_USER}" "$TARGET_HOME"
    chmod 700 "$TARGET_HOME"
    session_restore_seed "$TARGET_USER" "$TARGET_HOME"

    log "¡Rollback completado con éxito! Entorno restaurado a estado de fábrica."
}

# Invocación desde PAM (pam_exec.so)
if [[ -n "${PAM_USER:-}" ]]; then
    if [[ "$PAM_USER" != "$TARGET_USER" ]] || ! session_uses_pam; then
        exit 0
    fi

    case "${PAM_TYPE:-}" in
        open_session)
            # En login inicial, garantizar un snapshot 100% fresco y limpio
            log "PAM open_session detectado para '$TARGET_USER'. Forzando snapshot limpio..."
            do_rollback
            exit 0
            ;;
        close_session)
            log "PAM close_session detectado para '$TARGET_USER'. Ejecutando limpieza y rollback..."
            do_rollback
            exit 0
            ;;
        *)
            exit 0
            ;;
    esac
fi

# Invocación manual / CLI / systemd
case "${1:-}" in
    reset|rollback|start|stop)
        do_rollback
        ;;
    status)
        if [[ -d "$TARGET_HOME" ]] && btrfs subvolume show "$TARGET_HOME" >/dev/null 2>&1; then
            echo "Estado: [ACTIVO] Subvolumen Btrfs operativo en $TARGET_HOME:"
            btrfs subvolume show "$TARGET_HOME" | grep -E "Name|Creation time|Subvolume ID"
            df -h "$TARGET_HOME"
        else
            echo "Estado: [INACTIVO] $TARGET_HOME no es un subvolumen activo."
        fi
        ;;
    *)
        echo "Uso: sandbox-btrfs-manager.sh [reset|rollback|status]"
        exit 1
        ;;
esac
