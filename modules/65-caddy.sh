#!/usr/bin/env bash
# modules/65-caddy.sh — Stage 5: optional Caddy web server.
#
# The firewall stays closed. To serve the internet, open the ports yourself:
#   sudo ufw allow 80,443/tcp
set -Eeuo pipefail

mod_65_caddy_description()
{
  echo "Optional Caddy web server"
}
mod_65_caddy_stage()
{
  echo "5"
}
mod_65_caddy_dependencies()
{
  echo "30-security"
}
mod_65_caddy_config_keys()
{
  echo "ENABLE_CADDY"
}

mod_65_caddy_check()
{
  if ! bootstrap_config_bool ENABLE_CADDY; then
    ! svc_claimed caddy
    return
  fi
  command -v caddy >/dev/null || return 1
  svc_enabled caddy && svc_active caddy
}

mod_65_caddy_install()
{
  if ! bootstrap_config_bool ENABLE_CADDY; then
    svc_release caddy systemctl disable --now caddy
    return
  fi
  # Before the package, which starts the service itself.
  svc_active caddy || svc_claim caddy
  ensure_package caddy
  ensure_service_enabled caddy
  ensure_service_running caddy
}

mod_65_caddy_validate()
{
  bootstrap_config_bool ENABLE_CADDY || return 0
  svc_active caddy || {
    log_error "caddy is not running; see: sudo journalctl -u caddy"
    return 1
  }
}

mod_65_caddy_rollback()
{
  # The registry stops the service. The package and its config stay.
  :
}
