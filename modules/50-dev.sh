#!/usr/bin/env bash
# modules/50-dev.sh — Stage 3: language runtimes (Node, Bun, Python, .NET).
# Git/GitHub CLI/delta/Git LFS live in 45-git.sh.
# Shell tooling (zsh, starship, fzf, zoxide, bat, eza, ripgrep, fd, jq, yq,
# tmux, direnv, fastfetch, btop) lives in 55-shell.sh.
#
# This module's job is purely: install the language toolchains and let users
# opt into per-tool versions.
set -Eeuo pipefail

mod_50_dev_description()
{
  echo "Language runtimes: Node via fnm, Bun, Python, uv, pipx, .NET SDK"
}
mod_50_dev_stage()
{
  echo "3"
}
mod_50_dev_dependencies()
{
  echo "30-security"
}

mod_50_dev_check()
{
  local node_major="${NODE_VERSION:-26}"
  command -v git >/dev/null || return 1 # 45-git should have installed it
  command -v node >/dev/null || return 1
  [[ "$(node -v 2>/dev/null | cut -d. -f1 | tr -d v)" == "$node_major" ]] || return 1
  return 0
}
_install_gh_binary()
{
  # _install_gh_binary REPO ASSET DEST
  local repo="$1" asset="$2" dest="$3"
  local tmp url
  url="https://github.com/${repo}/releases/latest/download/${asset}"
  bootstrap_action_confirm "download ${asset} to ${dest}" 0 || return 1
  tmp="$(mktemp -d)"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would download $url -> $dest"
    rm -rf "$tmp"
    return 0
  fi
  if ! curl --fail --location --silent --show-error \
    --connect-timeout 15 --max-time 600 \
    -o "${tmp}/artifact" -- "$url"; then
    rm -rf "$tmp"
    log_error "download failed: $url"
    return 1
  fi
  install -m 0755 "${tmp}/artifact" "$dest"
  rm -rf "$tmp"
}

_install_node_with_fnm()
{
  local node_major="$1"
  local fnm_dir=/opt/fnm

  ensure_packages libatomic1 unzip
  ensure_directory "$fnm_dir" 0755 root:root
  if [[ ! -x "$fnm_dir/fnm" ]]; then
    log_info "installing fnm"
    bootstrap_action_confirm "install fnm" 0 || return 1
    ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
    if ((!BOOTSTRAP_DRY_RUN)) &&
      ! curl --fail --location --silent --show-error \
        --connect-timeout 15 --max-time 300 \
        https://fnm.vercel.app/install |
      bash -s -- --install-dir "$fnm_dir" --skip-shell; then
      log_error "fnm install failed"
      return 1
    fi
  fi

  ensure_symlink /usr/local/bin/fnm "$fnm_dir/fnm"
  local fnm_profile=$'export FNM_DIR=/opt/fnm\neval "$(/usr/local/bin/fnm env --use-on-cd --shell bash)"\n'
  ensure_file /etc/profile.d/fnm.sh "$fnm_profile" 0644 root:root
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi

  export FNM_DIR="$fnm_dir"
  export PATH="/usr/local/bin:$PATH"
  eval "$(fnm env --shell bash)"
  local installed_pattern="${fnm_dir}/node-versions/v${node_major}*/installation/bin/node"
  if ! compgen -G "$installed_pattern" >/dev/null; then
    fnm install "$node_major" --use || {
      log_error "Node.js ${node_major} install failed"
      return 1
    }
  else
    fnm use "$node_major" >/dev/null || {
      log_error "Node.js ${node_major} activation failed"
      return 1
    }
  fi
  fnm default "$node_major" >/dev/null || {
    log_error "could not set Node.js ${node_major} as default"
    return 1
  }
  eval "$(fnm env --shell bash)"

  local command_name
  for command_name in node npm npx; do
    ensure_symlink "/usr/local/bin/${command_name}" \
      "${fnm_dir}/aliases/default/installation/bin/${command_name}"
  done
  [[ "$(node -v 2>/dev/null | cut -d. -f1 | tr -d v)" == "$node_major" ]] || {
    log_error "Node.js ${node_major} is not active"
    return 1
  }
}

_install_microsoft_repo()
{
  local distro version repo_url tmp
  distro="$(bootstrap_system_distro)"
  version="$(bootstrap_system_version)"
  case "$distro" in
    debian) repo_url="https://packages.microsoft.com/config/debian/${version}/packages-microsoft-prod.deb" ;;
    ubuntu) repo_url="https://packages.microsoft.com/config/ubuntu/${version}/packages-microsoft-prod.deb" ;;
    *)
      log_error "Microsoft packages are unsupported on ${distro} ${version}"
      return 1
      ;;
  esac

  if pkg_installed packages-microsoft-prod; then
    return 0
  fi
  log_info "installing Microsoft package repository for ${distro} ${version}"
  bootstrap_action_confirm "install Microsoft package repository" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi

  tmp="$(mktemp --suffix=.deb)"
  if ! net_download "$repo_url" "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  if ! dpkg --install "$tmp"; then
    rm -f -- "$tmp"
    log_error "Microsoft package repository installation failed"
    return 1
  fi
  rm -f -- "$tmp"
  pkg_update_index
}

mod_50_dev_install()
{
  # ---------- Node.js (fnm) ----------
  local node_major="${NODE_VERSION:-26}"
  if ! command -v node >/dev/null 2>&1 ||
    [[ "$(node -v 2>/dev/null | cut -d. -f1 | tr -d v)" != "$node_major" ]]; then
    log_info "installing Node.js ${node_major}.x via fnm"
    _install_node_with_fnm "$node_major" || return 1
  fi

  # ---------- Bun ----------
  if ! command -v bun >/dev/null 2>&1; then
    log_info "installing Bun"
    bootstrap_action_confirm "install Bun" 0 || return 1
    if ((!BOOTSTRAP_DRY_RUN)); then
      if command -v npm >/dev/null; then
        npm install -g bun 2>/dev/null || {
          log_error "bun npm install failed"
          return 1
        }
      else
        local arch
        arch="$(uname -m)"
        case "$arch" in
          x86_64) arch=x64 ;;
          aarch64) arch=aarch64 ;;
        esac
        _install_gh_binary "oven-sh/bun" "bun-linux-${arch}.zip" /tmp/bun.zip
        mkdir -p /usr/local/bun
        unzip -o -q /tmp/bun.zip -d /usr/local/bun
        ln -sf /usr/local/bun/bun /usr/local/bin/bun
        rm -f /tmp/bun.zip
      fi
    fi
  fi

  # ---------- Python (system) + uv + pipx + ruff + black ----------
  ensure_packages python3 python3-venv python3-pip python3-dev
  ensure_packages pipx ruff black

  if ! command -v uv >/dev/null 2>&1; then
    log_info "installing uv"
    bootstrap_action_confirm "install uv" 0 || return 1
    if ((!BOOTSTRAP_DRY_RUN)); then
      if ! curl --fail --location --silent --show-error \
        --connect-timeout 15 --max-time 300 \
        https://astral.sh/uv/install.sh | env INSTALLER_NO_MODIFY_PATH=1 sh; then
        log_error "uv install failed"
        return 1
      fi
      if [[ -f "$HOME/.local/bin/uv" ]]; then
        install -m 0755 "$HOME/.local/bin/uv" /usr/local/bin/uv
      elif [[ -f /root/.local/bin/uv ]]; then
        install -m 0755 /root/.local/bin/uv /usr/local/bin/uv
      fi
    fi
  fi

  # ---------- .NET SDK ----------
  local channel="${DOTNET_CHANNEL:-10.0}"
  if ! command -v dotnet >/dev/null 2>&1; then
    log_info "installing .NET SDK ${channel}"
    _install_microsoft_repo || return 1
    ensure_package "dotnet-sdk-${channel}"
  fi

}

mod_50_dev_validate()
{
  command -v node >/dev/null || {
    log_error "node missing"
    return 1
  }
  command -v python3 >/dev/null || {
    log_error "python3 missing"
    return 1
  }
  command -v dotnet >/dev/null || log_warn "dotnet not installed"
  command -v bun >/dev/null || log_warn "bun not installed"
  command -v uv >/dev/null || log_warn "uv not installed"
  return 0
}

mod_50_dev_rollback()
{
  :
}
