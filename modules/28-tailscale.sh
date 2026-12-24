#!/usr/bin/env bash
# modules/28-tailscale.sh — Stage 2: Tailscale mesh VPN.
# Runs after 30-security, so a pending enrollment cannot delay SSH hardening
# and the firewall.
set -Eeuo pipefail

mod_28_tailscale_description()
{
  echo "Tailscale mesh VPN"
}
mod_28_tailscale_stage()
{
  echo "2"
}
mod_28_tailscale_dependencies()
{
  echo "30-security"
}
mod_28_tailscale_config_keys()
{
  echo "ENABLE_TAILSCALE HOSTNAME SSH_ACCESS SSH_PORT"
}

_install_tailscale()
{
  local base codename
  base="https://pkgs.tailscale.com/stable/$(bootstrap_system_distro)"
  codename="$(bootstrap_system_codename)"
  ensure_gpg_key "$base/$codename.noarmor.gpg" /usr/share/keyrings/tailscale-archive-keyring.gpg
  ensure_repo "$base" tailscale /usr/share/keyrings/tailscale-archive-keyring.gpg "$codename" main
  ensure_package tailscale
}

mod_28_tailscale_check()
{
  bootstrap_config_bool ENABLE_TAILSCALE || return 0
  command -v tailscale >/dev/null 2>&1 || return 1
  svc_active tailscaled || return 1
  tailscale_connected || return 1
  if [[ "$SSH_ACCESS" == "tailscale" ]]; then
    [[ -z "$(ssh_public_rules "$SSH_PORT")" ]] || return 1
  fi
}

mod_28_tailscale_install()
{
  bootstrap_config_bool ENABLE_TAILSCALE || return 0

  if ! command -v tailscale >/dev/null 2>&1; then
    log_info "installing Tailscale"
    _install_tailscale
  fi
  ensure_service_enabled tailscaled
  ensure_service_running tailscaled

  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would enroll Tailscale if it is not connected"
    return 0
  fi

  if tailscale_connected; then
    # `up` would insist on repeating every flag set by hand; `set` does not.
    tailscale set --hostname="$HOSTNAME"
  else
    _enroll_tailscale
  fi

  # Only now can SSH_ACCESS=tailscale close the public port.
  ensure_ssh_access
}

_enroll_tailscale()
{
  if [[ -n "${TAILSCALE_AUTH_KEY:-}" ]]; then
    log_info "enrolling Tailscale with auth key"
    bootstrap_action_confirm "enroll Tailscale" 0
    register_rollback tailscale "tailscale down"
    # Passed as a file, because other users can read command lines.
    local key_file rc=0
    key_file="$(mktemp)"
    printf '%s' "$TAILSCALE_AUTH_KEY" >"$key_file"
    tailscale up --hostname="$HOSTNAME" --accept-dns=false --auth-key="file:$key_file" || rc=$?
    rm -f -- "$key_file"
    return "$rc"
  fi
  if ((BOOTSTRAP_NON_INTERACTIVE)); then
    log_warn "Tailscale is installed but not connected; run: sudo tailscale up --accept-dns=false"
    return 0
  fi
  log_step "Tailscale: open the link below to add this server to your tailnet"
  bootstrap_action_confirm "enroll Tailscale" 0
  register_rollback tailscale "tailscale down"
  tailscale up --hostname="$HOSTNAME" --accept-dns=false
}

mod_28_tailscale_validate()
{
  bootstrap_config_bool ENABLE_TAILSCALE || return 0
  svc_active tailscaled || {
    log_error "tailscaled not active"
    return 1
  }
  if ! tailscale_connected; then
    if ((BOOTSTRAP_NON_INTERACTIVE)); then
      return 0
    fi
    log_error "tailscale not connected"
    return 1
  fi
}

mod_28_tailscale_rollback()
{
  # The registry disconnects Tailscale only if this module connected it. An
  # unconditional `tailscale down` could cut the operator's own connection.
  :
}
