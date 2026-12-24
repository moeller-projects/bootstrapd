#!/usr/bin/env bash
# modules/50-dev.sh — Stage 3: language runtimes (Node, Bun, Python, .NET).
# Git/GitHub CLI/delta/Git LFS live in 45-git.sh, shell tooling in 55-shell.sh.
#
# Everything is installed once, by root, into directories that every user can
# read. The admin user adds personal tools without sudo:
#   npm install -g   -> ~/.local (set in ~/.npmrc)
#   fnm install      -> ~/.local/share/fnm (set in /etc/profile.d/fnm.sh)
#   uv tool install  -> ~/.local
set -Eeuo pipefail

FNM_ROOT=/opt/fnm
FNM_BIN="${FNM_BIN:-/usr/local/bin/fnm}"
NODE_LINK="${NODE_LINK:-/usr/local/bin/node}"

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
mod_50_dev_config_keys()
{
  echo "ADMIN_USER AGENT_USER ENABLE_T3CODE NODE_VERSION PYTHON_VERSION DOTNET_CHANNEL"
}

_node_major()
{
  node -v 2>/dev/null | cut -d. -f1 | tr -d v
}

_dotnet_sdk_installed()
{
  dotnet --list-sdks 2>/dev/null | grep -E "^${DOTNET_CHANNEL//./\\.}\." >/dev/null
}

mod_50_dev_check()
{
  local cmd
  [[ "$(_node_major)" == "$NODE_VERSION" ]] || return 1
  for cmd in npm npx fnm bun uv uvx pipx ruff black "python$PYTHON_VERSION"; do
    command -v "$cmd" >/dev/null || return 1
  done
  net_release_current fnm || return 1
  net_release_current uv uv uvx || return 1
  _dotnet_sdk_installed || return 1
  if bootstrap_config_bool ENABLE_T3CODE; then
    _t3code_running
  else
    ! svc_claimed t3code
  fi
}

_install_node_with_fnm()
{
  local node_major="$1" command_name

  ensure_packages libatomic1 unzip
  ensure_directory "$FNM_ROOT" 0755 root:root
  # Another fnm on PATH is left alone, but cannot stand in for this one.
  if [[ -L "$FNM_BIN" || ! -x "$FNM_BIN" ]] || ! net_release_current fnm; then
    log_info "installing fnm"
    bootstrap_action_confirm "install fnm" 1
    ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
    net_install_release fnm fnm
  fi

  # root manages the shared versions in /opt/fnm. Other users get their own
  # directory and fall back to /usr/local/bin/node.
  ensure_file /etc/profile.d/fnm.sh \
    '# Managed by bootstrapd.
if [ -n "${BASH_VERSION:-}" ] && [ -x /usr/local/bin/fnm ]; then
  if [ -w /opt/fnm ]; then
    export FNM_DIR=/opt/fnm
  else
    export FNM_DIR="$HOME/.local/share/fnm"
  fi
  eval "$(/usr/local/bin/fnm env --use-on-cd --shell bash 2>/dev/null)"
fi
' 0644 root:root
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would install Node.js ${node_major} with fnm"
    return 0
  fi

  FNM_DIR="$FNM_ROOT" log_command "$FNM_BIN" install "$node_major"
  FNM_DIR="$FNM_ROOT" log_command "$FNM_BIN" default "$node_major"
  for command_name in node npm npx; do
    ensure_symlink "/usr/local/bin/${command_name}" \
      "$FNM_ROOT/aliases/default/bin/${command_name}"
  done
}

_install_microsoft_repo()
{
  local distro version repo_url tmp rc=0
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
  bootstrap_action_confirm "install Microsoft package repository" 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi

  ensure_microsoft_pin
  tmp="$(mktemp --suffix=.deb)"
  net_download "$repo_url" "$tmp" && dpkg --install "$tmp" || rc=$?
  rm -f -- "$tmp"
  if ((rc != 0)); then
    log_error "Microsoft package repository installation failed"
    return 1
  fi
  register_rollback packages-microsoft-prod "dpkg --purge packages-microsoft-prod"
  pkg_update_index
}

_install_python_tools()
{
  ensure_packages python3 python3-venv python3-pip python3-dev pipx black

  local arch member
  arch="$(uname -m)"
  member="uv-${arch}-unknown-linux-gnu"
  if ! net_release_current uv uv uvx; then
    log_info "installing uv"
    bootstrap_action_confirm "install uv" 1
    ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
    net_install_release uv "$member/uv" "$member/uvx"
  fi

  if ! command -v "python$PYTHON_VERSION" >/dev/null 2>&1; then
    log_info "installing Python $PYTHON_VERSION next to the system Python"
    bootstrap_action_confirm "install Python $PYTHON_VERSION with uv" 0
    if ((!BOOTSTRAP_DRY_RUN)); then
      UV_PYTHON_INSTALL_DIR=/opt/uv/python UV_PYTHON_BIN_DIR=/usr/local/bin \
        log_command uv python install "$PYTHON_VERSION"
    fi
  fi

  # No supported distro packages ruff.
  if ! command -v ruff >/dev/null 2>&1; then
    log_info "installing ruff"
    bootstrap_action_confirm "install ruff from PyPI" 0
    if ((!BOOTSTRAP_DRY_RUN)); then
      UV_TOOL_DIR=/opt/uv/tools UV_TOOL_BIN_DIR=/usr/local/bin \
        log_command uv tool install --python /usr/bin/python3 ruff
    fi
  fi
}

_install_dotnet()
{
  _dotnet_sdk_installed && return 0
  local package="dotnet-sdk-${DOTNET_CHANNEL}"
  log_info "installing .NET SDK ${DOTNET_CHANNEL}"
  # Ubuntu ships its own .NET packages, which conflict with Microsoft's.
  if ! pkg_available "$package"; then
    _install_microsoft_repo
  fi
  if ((!BOOTSTRAP_DRY_RUN)) && ! pkg_available "$package"; then
    log_error "$package is not available for this release and architecture; check DOTNET_CHANNEL"
    return 1
  fi
  ensure_package "$package"
}

# npm's default global directory belongs to root. Point the admin's npm at
# ~/.local instead, unless they already chose a prefix.
_configure_admin_npm()
{
  user_exists "$ADMIN_USER" || return 0
  local home dir
  home="$(user_home "$ADMIN_USER")"
  # Debian's ~/.profile adds ~/.local/bin to PATH only if it exists at login.
  for dir in "$home/.local" "$home/.local/bin"; do
    fs_dir_exists "$dir" || ensure_directory "$dir" 0755 "$ADMIN_USER:$ADMIN_USER"
  done
  if [[ -f "$home/.npmrc" ]] && ! grep -q '^# BEGIN bootstrapd$' "$home/.npmrc" &&
    grep -qE '^[[:space:]]*prefix[[:space:]]*=' "$home/.npmrc"; then
    return 0
  fi
  ensure_block "$home/.npmrc" bootstrapd 'prefix=${HOME}/.local' "$ADMIN_USER:$ADMIN_USER"
}

_t3code_running()
{
  user_run "$AGENT_USER" systemctl --user is-active --quiet t3code.service 2>/dev/null
}

_t3code_port()
{
  local port
  port="$(user_run "$AGENT_USER" sh -c 'sed -n "s/^T3CODE_PORT=//p" "$HOME/.t3/service.env"' 2>/dev/null | tail -n 1)" || true
  [[ "$port" =~ ^[0-9]+$ ]] || port=3773
  echo "$port"
}

# Settings that T3 Code reads at start. agent can replace anything in its home
# with a symlink, so root must not write there: agent writes the file itself.
_configure_t3code()
{
  local port=3773
  while net_port_listening "$port"; do
    port=$((port + 1))
  done
  # agent has no login shell, but T3 Code needs one for terminals and PATH.
  user_run "$AGENT_USER" sh -euc '
    umask 077
    mkdir -p "$HOME/.t3"
    cd "$HOME/.t3"
    touch service.env
    grep -q "^SHELL=" service.env || echo "SHELL=/bin/bash" >>service.env
    grep -q "^T3CODE_PORT=" service.env || [ "$1" = 3773 ] || echo "T3CODE_PORT=$1" >>service.env
  ' sh "$port"
}

# The program and its projects stay.
_remove_t3code_service()
{
  user_run "$AGENT_USER" test -x "$1" || return 0
  user_run "$AGENT_USER" "$1" service uninstall </dev/null
}

# _t3code_undo VAR T3 ARGS... — sets VAR to a rollback command that calls T3 Code,
# unless the user cannot reach it any more: AGENT_USER may have changed since.
_t3code_undo()
{
  local -n _undo_out="$1"
  local t3="$2"
  shift 2
  printf -v _undo_out '! user_run %q test -x %q || user_run_managed %q %q%s </dev/null' \
    "$AGENT_USER" "$t3" "$AGENT_USER" "$t3" "$(printf ' %q' "$@")"
}

# T3 Code installs, updates, and runs entirely as agent. Its coding agents get
# the rights of that account, so it must never run as root or as the admin, who
# has passwordless sudo.
_install_t3code()
{
  local home uid i t3 undo
  home="$(user_home "$AGENT_USER")"
  t3="$home/.local/bin/t3"
  if ! bootstrap_config_bool ENABLE_T3CODE; then
    undo=""
    if svc_claimed t3code && _t3code_running; then
      _t3code_undo undo "$t3" service install
    fi
    svc_release t3code "$undo" _remove_t3code_service "$t3"
    return
  fi
  _t3code_running && return 0
  log_info "installing T3 Code for $AGENT_USER"
  ensure_package dbus-user-session
  ensure_linger "$AGENT_USER"
  bootstrap_action_confirm "install T3 Code with the vendor's installer (unpinned), as $AGENT_USER" 1
  ((BOOTSTRAP_DRY_RUN || BOOTSTRAP_ACTION_SKIPPED)) && return 0

  uid="$(id -u "$AGENT_USER")"
  for ((i = 0; i < 30; i++)); do
    [[ -S "/run/user/$uid/systemd/private" ]] && break
    sleep 1
  done
  # Not started yet if the package came after the user's systemd.
  user_run "$AGENT_USER" systemctl --user start dbus.socket

  svc_claim t3code
  # Undo only what this run does: T3 Code may have been there already.
  if ! user_run "$AGENT_USER" test -x "$t3"; then
    _t3code_undo undo "$t3" uninstall --yes
    register_rollback "$AGENT_USER" "$undo"
    net_run_installer_as "$AGENT_USER" https://t3.codes/install.sh
  elif user_run "$AGENT_USER" test -e "$home/.config/systemd/user/t3code.service"; then
    # It may be starting since linger is on. Its own port must not count as taken.
    user_run "$AGENT_USER" systemctl --user stop t3code.service
    printf -v undo 'user_service_stop %q t3code.service' "$AGENT_USER"
    register_rollback "$AGENT_USER" "$undo"
  else
    _t3code_undo undo "$t3" service uninstall
    register_rollback "$AGENT_USER" "$undo"
  fi
  _configure_t3code
  user_run "$AGENT_USER" "$t3" service install </dev/null
  # Does nothing for a service that is installed already.
  user_run "$AGENT_USER" systemctl --user start t3code.service
  log_step "T3 Code runs as $AGENT_USER; to connect your devices: sudo -u $AGENT_USER -H env -C $home $t3 up"
}

mod_50_dev_install()
{
  if [[ "$(_node_major)" != "$NODE_VERSION" ]] || ! command -v npm >/dev/null 2>&1 ||
    ! net_release_current fnm; then
    log_info "installing Node.js ${NODE_VERSION}.x"
    _install_node_with_fnm "$NODE_VERSION"
  fi
  if ! command -v bun >/dev/null 2>&1; then
    log_info "installing Bun"
    npm_install_global bun
  fi
  _configure_admin_npm
  _install_python_tools
  _install_dotnet
  _install_t3code
}

# The newest patch release of Node.js and Python, and the current Bun and ruff.
mod_50_dev_upgrade()
{
  bootstrap_action_confirm "upgrade Node.js, Python, Bun, and ruff" 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would upgrade Node.js, Python, Bun, and ruff"
    return 0
  fi
  # A Node.js that came from elsewhere is upgraded by whoever installed it.
  if [[ "$(readlink "$NODE_LINK")" == "$FNM_ROOT"/* && -x "$FNM_BIN" ]]; then
    FNM_DIR="$FNM_ROOT" log_command "$FNM_BIN" install "$NODE_VERSION"
    FNM_DIR="$FNM_ROOT" log_command "$FNM_BIN" default "$NODE_VERSION"
  fi
  npm_install_global bun@latest
  # The distro's own Python is upgraded by apt.
  if [[ "$(readlink "/usr/local/bin/python$PYTHON_VERSION")" == /opt/uv/* ]]; then
    UV_PYTHON_INSTALL_DIR=/opt/uv/python UV_PYTHON_BIN_DIR=/usr/local/bin \
      log_command uv python upgrade "$PYTHON_VERSION"
  fi
  if [[ "$(readlink /usr/local/bin/ruff)" == /opt/uv/* ]]; then
    UV_TOOL_DIR=/opt/uv/tools UV_TOOL_BIN_DIR=/usr/local/bin log_command uv tool upgrade ruff
  fi
}

mod_50_dev_validate()
{
  local rc=0 cmd
  [[ "$(_node_major)" == "$NODE_VERSION" ]] || {
    log_error "Node.js $NODE_VERSION is not active (found: $(_node_major))"
    rc=1
  }
  # Running them as the admin also proves that the files are readable.
  for cmd in node npm bun uv ruff black "python$PYTHON_VERSION" dotnet; do
    user_run "$ADMIN_USER" "$cmd" --version >/dev/null 2>&1 || {
      log_error "$ADMIN_USER cannot run $cmd"
      rc=1
    }
  done
  if bootstrap_config_bool ENABLE_T3CODE && ! _t3code_answers; then
    log_error "T3 Code does not answer on port $(_t3code_port); see $(user_home "$AGENT_USER")/.t3/userdata/logs/boot-service.log"
    rc=1
  fi
  return "$rc"
}

_t3code_answers()
{
  local i
  for ((i = 0; i < 30; i++)); do
    if _t3code_running && net_port_listening "$(_t3code_port)"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

mod_50_dev_rollback()
{
  # Links, config files, and T3 Code are in the rollback registry. Installed
  # runtimes in /opt/fnm, /opt/uv, packages, and T3 Code's projects stay.
  :
}
