# aur-workstation-converge

Motor modular, idempotente y parametrizado de convergencia de estación de trabajo por capas (`01`, `02`, `03`, `04`, `05`, `07`).

## Principios de diseño

- **Parametrización explícita**: sin usuarios, repositorios ni listas de paquetes hardcodeadas en el motor.
- **Chezmoi orquesta, el código vive aquí**: los hooks de chezmoi u `onboard-machine.sh` invocan `workstation-converge --layer ...` con parámetros explícitos.
- **Sin duplicación**: delega en los dúos existentes `shared_dir`, `synchub`, `google-dev-setup` y `forkhub`.
- **Verificable sin root**: soporta `--root <prefijo>`, `--dry-run` y `--check`.

## Uso

```bash
workstation-converge --layer 01 --users "niri nyxuri" --disposable-users "guest sandbox"
workstation-converge --layer 02 --wallpapers-dir /z/wallpaper-collection --wallpapers-repo https://github.com/robert-flo/wallpaper-collection.git
workstation-converge --layer 03 --packages-file /z/rf-dotfiles/.chezmoidata/packages.json
workstation-converge --layer 04 --dotfiles-dir /z/rf-dotfiles --dotfiles-users "niri"
workstation-converge --layer 05 --nvims-dir /z/nvims --nvims-repos "rvim=https://github.com/robert-flo/rvim.git"
workstation-converge --layer 07 --timers "forkhub.timer niri-update.timer"
```

## Escritorios y sesiones amnésicas

La capa 04 nativa prepara Clavis, Classic, Upstream y Hyprland con los repositorios, ramas y prefijos de `clavis.json`. `--clavis-only` o una selección explícita mediante los flags de build conserva el modo de un solo perfil. `--skip-builds` omite todas las variantes.

`--amnesic-only` actualiza solo los hooks de sesión gestionados en `system-login`; preserva las demás reglas PAM. Haku publica archivos `root:root` de modo `0644` en `/var/lib/workstation-converge/home-seeds/<usuario>.tar`. Los gestores los restauran con los permisos del usuario antes de arrancar el escritorio. Si no hay semilla, `guest` y `sandbox` pueden usar la plantilla del paquete y el gestor de desechables no vacía el HOME.

## Sudoers (paso 0)

`--sudoers-only` converge solo sudoers, sin el resto de la Capa 01: deja la regla `%wheel` en un único archivo canónico, retira los archivos heredados que la repetían (por ejemplo `10-installer`) y asegura `04_<user>` y `zz_04_<user>` con `NOPASSWD`. Omite `root` y las cuentas que todavía no existen. Cada archivo se compara antes de mutar, se valida con `visudo -cf` y se instala `0440 root:root`. La Capa 01 usa la misma lógica.

El directorio, los nombres de archivo y el texto de las reglas salen de `/etc/workstation-converge/sudoers.json` (en el repo: `share/system/etc/workstation-converge/sudoers.json`). `--sudoers-config` o `WC_SUDOERS_CONFIG` apuntan a otro archivo, y `--sudoers-dir` reemplaza el directorio.

```bash
sudo workstation-converge --sudoers-only --users "niri nyxuri" --sudoers-dir /etc/sudoers.d -y
workstation-converge --sudoers-only --users "niri" --check   # sin root lee con sudo -n
```


## Pruebas

```bash
make check
make test
```
