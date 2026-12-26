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

## Pruebas

```bash
make check
make test
```
