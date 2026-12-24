#!/usr/bin/env bash
# modules/55-shell.sh — Stage 3: modern shell environment for the admin user.
#
# Tools installed:
#   zsh, starship, tmux (each optional), fzf, zoxide, bat, ripgrep, fd, jq, yq,
#   direnv, btop; eza where the distro packages it
#
# All per-user config lives under admin's home. Shell startup files get a
# managed block; everything outside that block belongs to the user.
set -Eeuo pipefail

mod_55_shell_description()
{
  echo "Modern shell: zsh, starship, fzf, zoxide, bat, eza, ripgrep, fd, jq, yq, tmux, direnv, btop"
}
mod_55_shell_stage()
{
  echo "3"
}
mod_55_shell_dependencies()
{
  echo "30-security"
}
mod_55_shell_config_keys()
{
  echo "ADMIN_USER ENABLE_ZSH ENABLE_ZSH_DEFAULT ENABLE_STARSHIP ENABLE_TMUX"
}

SHELL_PACKAGES=(jq btop fzf zoxide bat ripgrep fd-find direnv)

mod_55_shell_check()
{
  local package cmd
  for package in "${SHELL_PACKAGES[@]}"; do
    pkg_installed "$package" || return 1
  done
  for cmd in bat fd; do
    command -v "$cmd" >/dev/null || return 1
  done
  if bootstrap_config_bool ENABLE_ZSH; then
    command -v zsh >/dev/null || return 1
  fi
  if bootstrap_config_bool ENABLE_TMUX; then
    command -v tmux >/dev/null || return 1
  fi
  if bootstrap_config_bool ENABLE_STARSHIP; then
    net_release_current starship || return 1
  fi
  net_release_current yq
}

_write_starship_config()
{
  local home="$1" owner="$2"
  # Written once; afterwards the prompt is the user's to change.
  [[ -e "$home/.config/starship.toml" ]] && return 0
  if ! fs_dir_exists "$home/.config"; then
    ensure_directory "$home/.config" 0755 "$owner"
  fi
  ensure_file "$home/.config/starship.toml" \
    'add_newline = true
command_timeout = 1000

[character]
success_symbol = "[➜](bold green)"
error_symbol = "[✗](bold red)"

[directory]
truncation_length = 4
truncation_symbol = "…/"

[git_branch]
symbol = " "

[git_status]
ahead = "⇡${count}"
diverged = "⇕⇡${ahead_count}⇣${behind_count}"
behind = "⇣${count}"
' 0644 "$owner"
}

_write_zshrc()
{
  local home="$1" owner="$2"
  ensure_block_renamed "$home/.zshrc" "bootstrapx" "bootstrapd"
  ensure_block "$home/.zshrc" "bootstrapd" \
    '# Managed by bootstrapd. Put your own settings outside this block.
export PATH="$HOME/.local/bin:$PATH"

for f in /usr/share/doc/fzf/examples/{key-bindings,completion}.zsh; do
  [[ -f "$f" ]] && source "$f"
done
unset f
(( $+commands[zoxide] )) && eval "$(zoxide init zsh)"
(( $+commands[direnv] )) && eval "$(direnv hook zsh)"
(( $+commands[starship] )) && eval "$(starship init zsh)"

if (( $+commands[bat] )); then
  export MANPAGER="sh -c '\''col -bx | bat -l man -p --paging always'\''"
  export BAT_THEME="ansi"
fi

HISTFILE="$HOME/.zsh_history"
HISTSIZE=100000
SAVEHIST=100000
setopt INC_APPEND_HISTORY_TIME EXTENDED_HISTORY HIST_IGNORE_DUPS' "$owner"
}

_write_bashrc()
{
  local home="$1" owner="$2"
  ensure_block_renamed "$home/.bashrc" "bootstrapx" "bootstrapd"
  ensure_block "$home/.bashrc" "bootstrapd" \
    '# Managed by bootstrapd. Put your own settings outside this block.
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
if command -v starship >/dev/null; then
  eval "$(starship init bash)"
fi
if command -v direnv >/dev/null; then
  eval "$(direnv hook bash)"
fi
if command -v zoxide >/dev/null; then
  eval "$(zoxide init bash)"
fi' "$owner"
}

mod_55_shell_install()
{
  ensure_packages "${SHELL_PACKAGES[@]}"
  ensure_packages_available eza
  if bootstrap_config_bool ENABLE_ZSH; then
    ensure_package zsh
  fi
  if bootstrap_config_bool ENABLE_TMUX; then
    ensure_package tmux
  fi

  # Debian renames these two to avoid clashes with unrelated packages.
  ensure_symlink /usr/local/bin/bat /usr/bin/batcat
  ensure_symlink /usr/local/bin/fd /usr/bin/fdfind

  if bootstrap_config_bool ENABLE_STARSHIP && ! net_release_current starship; then
    log_info "installing starship"
    bootstrap_action_confirm "install starship" 1
    ((BOOTSTRAP_ACTION_SKIPPED)) || net_install_release starship starship
  fi
  if ! net_release_current yq; then
    log_info "installing yq"
    bootstrap_action_confirm "install yq" 1
    ((BOOTSTRAP_ACTION_SKIPPED)) || net_install_release yq
  fi

  user_exists "$ADMIN_USER" || return 0
  local home owner
  home="$(user_home "$ADMIN_USER")"
  owner="$ADMIN_USER:$(id -gn -- "$ADMIN_USER")"
  if bootstrap_config_bool ENABLE_STARSHIP; then
    _write_starship_config "$home" "$owner"
  fi
  _write_bashrc "$home" "$owner"
  if bootstrap_config_bool ENABLE_ZSH; then
    _write_zshrc "$home" "$owner"
    if bootstrap_config_bool ENABLE_ZSH_DEFAULT; then
      ensure_user "$ADMIN_USER" "$home" /usr/bin/zsh
    fi
  fi
}

mod_55_shell_validate()
{
  mod_55_shell_check || {
    log_error "at least one shell tool is missing"
    return 1
  }
  local home file
  home="$(user_home "$ADMIN_USER")"
  for file in .bashrc .zshrc; do
    [[ -e "$home/$file" ]] || continue
    user_run "$ADMIN_USER" test -r "$home/$file" || {
      log_error "$ADMIN_USER cannot read $home/$file"
      return 1
    }
  done
}

mod_55_shell_rollback()
{
  # Files, links, and the login shell are in the rollback registry.
  :
}
