#!/usr/bin/env bash
# ==============================================================================
# 05-neovim.sh — Capa 05: Suite Neovim parametrizada y wrappers
# ==============================================================================

set -euo pipefail

step_05_neovim_repos() {
  local -a specs=()
  split_words "${WC_NVIMS_REPOS_RAW}" specs
  if [[ -z "${WC_NVIMS_DIR}" || ${#specs[@]} -eq 0 ]]; then
    log_ok "Sin --nvims-dir o --nvims-repos; se omite clonado de distribuciones Neovim."
    return 0
  fi

  local base_dir
  base_dir="$(path_join "${WC_NVIMS_DIR}")"
  if [[ "${WC_DRY_RUN}" == false && "${WC_CHECK_ONLY}" == false ]]; then
    mkdir -p "$base_dir"
  fi

  local spec name rhs url branch
  for spec in "${specs[@]}"; do
    [[ "$spec" == *=* ]] || {
      log_warn "Especificación --nvims-repos inválida (esperado nombre=url[@rama]): ${spec}"
      record_warn
      continue
    }
    name="${spec%%=*}"
    rhs="${spec#*=}"
    if [[ "$rhs" == *@* ]]; then
      url="${rhs%@*}"
      branch="${rhs##*@}"
    else
      url="$rhs"
      branch=""
    fi
    ensure_git_repo "$url" "${base_dir}/${name}" "$branch" "" "${WC_ADMIN_USER}" "${WC_SHARED_GROUP}"
  done

  if [[ -d "${base_dir}/dotfiles-craftzdog/dot_config/nvim" && ! -L "${base_dir}/cvim" ]]; then
    log_change "Symlink ${base_dir}/cvim -> dotfiles-craftzdog/dot_config/nvim"
    record_change
    run_cmd ln -sfn dotfiles-craftzdog/dot_config/nvim "${base_dir}/cvim"
  elif [[ -d "${base_dir}/dotfiles-craftzdog/.config/nvim" && ! -L "${base_dir}/cvim" ]]; then
    log_change "Symlink ${base_dir}/cvim -> dotfiles-craftzdog/.config/nvim"
    record_change
    run_cmd ln -sfn dotfiles-craftzdog/.config/nvim "${base_dir}/cvim"
  fi
  if [[ -d "${base_dir}/nvim2k" && ! -L "${base_dir}/2kvim" ]]; then
    log_change "Symlink ${base_dir}/2kvim -> nvim2k"
    record_change
    run_cmd ln -sfn nvim2k "${base_dir}/2kvim"
  fi
  if [[ -d "${base_dir}/rvim" && ! -L "${base_dir}/nvim" ]]; then
    log_change "Symlink ${base_dir}/nvim -> rvim"
    record_change
    run_cmd ln -sfn rvim "${base_dir}/nvim"
  fi
}

step_05_neovim_wrappers() {
  local nv_bin
  for nv_bin in nvim rvim cvim 2kvim; do
    install_managed_file "/usr/local/bin/${nv_bin}" "0755" "root:root"
  done
  install_managed_file "/usr/local/bin/craftvim"
}

layer_05_run() {
  echo ""
  log_info "=== [Capa 05] Suite Neovim y wrappers ==="
  step_05_neovim_repos
  step_05_neovim_wrappers
}
