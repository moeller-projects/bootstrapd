#!/usr/bin/env bash
# modules/29-pigeons.sh — Stage 2: optional SSH-over-QUIC access via Pigeons.
set -Eeuo pipefail

mod_29_pigeons_description()
{
  echo "Optional Pigeons SSH tunnel service"
}
mod_29_pigeons_stage()
{
  echo "2"
}
mod_29_pigeons_dependencies()
{
  echo "30-security"
}
mod_29_pigeons_config_keys()
{
  echo "ENABLE_PIGEONS SSH_PORT"
}

mod_29_pigeons_check()
{
  if ! bootstrap_config_bool ENABLE_PIGEONS; then
    ! svc_claimed pigeons
    return
  fi
  command -v pigeons >/dev/null 2>&1 || return 1
  svc_active pigeons.service
}

mod_29_pigeons_install()
{
  if ! bootstrap_config_bool ENABLE_PIGEONS; then
    local undo=""
    if svc_active pigeons.service; then
      undo="pigeons service install --ssh-port $SSH_PORT"
    fi
    svc_release pigeons "$undo" pigeons service uninstall
    return
  fi

  if ! command -v pigeons >/dev/null 2>&1; then
    log_info "installing Pigeons"
    bootstrap_action_confirm "install Pigeons from the vendor's installer (unpinned)" 0
    net_run_installer https://vorc.s3.us-east-2.amazonaws.com/pigeons-install.sh
  fi

  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would install and enable pigeons.service"
    return 0
  fi

  bootstrap_action_confirm "install and enable pigeons.service" 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ! svc_active pigeons.service; then
    register_rollback pigeons "pigeons service uninstall"
    svc_claim pigeons
  fi
  pigeons service install --ssh-port "$SSH_PORT"
}

mod_29_pigeons_validate()
{
  bootstrap_config_bool ENABLE_PIGEONS || return 0
  svc_active pigeons.service || {
    log_error "pigeons.service not active"
    return 1
  }
}

mod_29_pigeons_rollback()
{
  # The registry uninstalls the service only if this module installed it.
  :
}
