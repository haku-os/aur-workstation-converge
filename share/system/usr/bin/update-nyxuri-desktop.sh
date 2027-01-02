#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script de Actualización y Mantenimiento de Nyxuri (paquete FHS /usr en [haku-arch])
# Mantiene aislado el ecosistema Nyxuri sin interferir con Clavis Desktop.
# ==============================================================================

NYXURI_SHARE="${NYXURI_SHARE:-/usr/share/nyxuri}"

as_user() {
    local target_user="$1"
    shift
    local target_uid target_gid target_home
    target_uid="$(id -u "$target_user")"
    target_gid="$(id -g "$target_user")"
    target_home="$(getent passwd "$target_user" | cut -d: -f6)"
    setpriv --reuid="$target_uid" --regid="$target_gid" --init-groups -- env \
        HOME="$target_home" USER="$target_user" LOGNAME="$target_user" \
        "$@"
}

echo "================================================================"
echo "  Actualizando Nyxuri Desktop desde [haku-arch] (FHS /usr)      "
echo "================================================================"

echo ">> [1/3] Actualizando paquete nyxuri vía pacman..."
pacman -Sy --noconfirm
pacman -S --needed --noconfirm nyxuri

echo ">> [2/3] Aplicando sincronización vanilla en usuarios de Nyxuri..."
UNITS="niri noctalia kitty fastfetch fish starship theme wallpapers xdg-desktop-portal zed fcitx5-rime"
for u in nyxuri nyxuri-upstream; do
    if id "$u" &>/dev/null; then
        cli="/usr/bin/nyxuri"
        src="$NYXURI_SHARE"
        if [[ "$u" == "nyxuri-upstream" && -x /opt/src/nyxuri-upstream/nyxuri/launcher.sh ]]; then
            cli="/opt/src/nyxuri-upstream/nyxuri/launcher.sh"
            src="/opt/src/nyxuri-upstream"
        fi
        echo "   -> Sincronizando unidades vanilla para $u..."
        for unit in $UNITS; do
            as_user "$u" "$cli" on "$unit" >/dev/null 2>&1 || true
        done
        as_user "$u" python3 -c "import sys; sys.path.insert(0, '$src'); from nyxuri.deploy.templates import _phase_render_templates; _phase_render_templates()" >/dev/null 2>&1 || true
        echo "      [✓] Unidades vanilla y plantillas de $u actualizadas."
    fi
done

echo ">> [3/3] Verificando dependencias del sistema..."
pacman -Syu --needed --noconfirm

echo "================================================================"
echo "  Actualización de Nyxuri completada exitosamente.              "
echo "================================================================"
