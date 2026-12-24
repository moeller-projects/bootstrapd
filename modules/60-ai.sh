#!/usr/bin/env bash
# modules/60-ai.sh — Stage 5: AI tooling for the sandboxed `agent` account.
#
# Tools installed:
#   OpenClaw, Pi Coding Agent, Codex CLI, Claude Code, Ollama (optional)
#
# The programs are installed system-wide by root. They are interactive command
# line tools, so there is nothing to run as a service. Start them as agent:
#   sudo -u agent -H env -C /srv/agent/workspace claude
set -Eeuo pipefail

mod_60_ai_description()
{
  echo "AI tooling: OpenClaw, Pi, Codex CLI, Claude Code (under agent account)"
}
mod_60_ai_stage()
{
  echo "5"
}
mod_60_ai_dependencies()
{
  echo "25-filesystem 50-dev 55-shell"
}
mod_60_ai_config_keys()
{
  echo "AGENT_USER ENABLE_OPENCLAW ENABLE_PI ENABLE_CODEX ENABLE_CLAUDE ENABLE_OLLAMA"
}

# "<config key> <command> <npm package>" per line.
_ai_npm_tools()
{
  cat <<'EOS'
ENABLE_OPENCLAW openclaw openclaw
ENABLE_PI pi @earendil-works/pi-coding-agent
ENABLE_CODEX codex @openai/codex
ENABLE_CLAUDE claude @anthropic-ai/claude-code
EOS
}

# The vendor's installer sets up a service. Other installations may have none.
_ollama_stopped()
{
  systemctl cat ollama.service >/dev/null 2>&1 && ! svc_active ollama
}

mod_60_ai_check()
{
  local key cmd package
  while read -r key cmd package; do
    if bootstrap_config_bool "$key"; then
      command -v "$cmd" >/dev/null || return 1
    fi
  done < <(_ai_npm_tools)
  if bootstrap_config_bool ENABLE_OLLAMA; then
    command -v ollama >/dev/null || return 1
    ! _ollama_stopped || return 1
  else
    ! svc_claimed ollama || return 1
  fi
}

mod_60_ai_install()
{
  local -a tools=()
  local entry key cmd package home unit
  mapfile -t tools < <(_ai_npm_tools)
  for entry in "${tools[@]}"; do
    read -r key cmd package <<<"$entry"
    if bootstrap_config_bool "$key" && ! command -v "$cmd" >/dev/null 2>&1; then
      log_info "installing $cmd"
      npm_install_global "$package"
    fi
  done

  if ! bootstrap_config_bool ENABLE_OLLAMA; then
    svc_release ollama systemctl disable --now ollama
  elif ! command -v ollama >/dev/null 2>&1; then
    log_info "installing Ollama"
    bootstrap_action_confirm "install Ollama from the vendor's installer (unpinned)" 0
    svc_claim ollama
    net_run_installer https://ollama.com/install.sh
  elif _ollama_stopped; then
    svc_claim ollama
    ensure_service_enabled ollama
    ensure_service_running ollama
  fi

  # Versions before 0.3 wrote units that called the tools with options they do
  # not have. They were never enabled.
  if user_exists "$AGENT_USER"; then
    home="$(user_home "$AGENT_USER")"
    for unit in pi-agent codex-agent claude-agent; do
      unit="$home/.config/systemd/user/$unit.service"
      if grep -qE '^Description=bootstrap[dx] managed:' "$unit" 2>/dev/null; then
        ensure_file_absent "$unit"
      fi
    done
  fi

  # Lingering lets services that agent sets up run without an open session.
  ensure_linger "$AGENT_USER"
}

mod_60_ai_upgrade()
{
  local key cmd package
  local -a packages=()
  while read -r key cmd package; do
    if bootstrap_config_bool "$key"; then
      packages+=("$package@latest")
    fi
  done < <(_ai_npm_tools)
  if ((${#packages[@]})); then
    npm_install_global "${packages[@]}"
  fi
  if bootstrap_config_bool ENABLE_OLLAMA; then
    bootstrap_action_confirm "upgrade Ollama with the vendor's installer (unpinned)" 0
    net_run_installer https://ollama.com/install.sh
  fi
}

mod_60_ai_validate()
{
  local rc=0 key cmd package
  while read -r key cmd package; do
    if bootstrap_config_bool "$key" &&
      ! user_run "$AGENT_USER" "$cmd" --version </dev/null >/dev/null 2>&1; then
      log_error "$AGENT_USER cannot run $cmd ($package)"
      rc=1
    fi
  done < <(_ai_npm_tools)
  return "$rc"
}

mod_60_ai_rollback()
{
  # Removed units and linger are in the rollback registry. Programs stay.
  :
}
