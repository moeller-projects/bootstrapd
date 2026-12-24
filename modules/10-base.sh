#!/usr/bin/env bash
# modules/10-base.sh — Stage 1: base system bootstrap.
# Installs the foundational packages required by every other module.
set -Eeuo pipefail

AUTO_UPGRADES_FILE="${AUTO_UPGRADES_FILE:-/etc/apt/apt.conf.d/20auto-upgrades}"
AUTO_UPGRADES_ORIGINS="${AUTO_UPGRADES_ORIGINS:-/etc/apt/apt.conf.d/52bootstrapd-unattended-upgrades}"

mod_10_base_description()
{
  echo "Install base packages and configure timezone/locale/hostname"
}
mod_10_base_stage()
{
  echo "1"
}
mod_10_base_dependencies()
{
  echo ""
}
mod_10_base_config_keys()
{
  echo "HOSTNAME TIMEZONE LOCALE ENABLE_AUTO_UPDATES"
}

BASE_PACKAGES=(
  sudo
  openssh-server
  ca-certificates
  curl
  wget
  gnupg
  lsb-release
  locales
  ufw
  chrony
  unattended-upgrades
  vim-tiny
  nano
  jq
  htop
  git
  rsync
  unzip
  bash-completion
)

_auto_upgrades_conf()
{
  cat <<EOS
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "$1";
APT::Periodic::AutocleanInterval "7";
APT::Periodic::Download-Upgradeable-Packages "1";
EOS
}

# Repositories that bootstrapd adds. apt appends this to the distro's list. The
# Microsoft one is pinned to .NET, see ensure_microsoft_pin.
_auto_upgrades_origins()
{
  cat <<'EOS'
// Managed by bootstrapd.
Unattended-Upgrade::Origins-Pattern {
	"origin=Tailscale";
	"origin=microsoft-*";
};
EOS
}

_auto_upgrades_on()
{
  [[ "$(cat "$AUTO_UPGRADES_FILE" 2>/dev/null)" == "$(_auto_upgrades_conf 1)" &&
  "$(cat "$AUTO_UPGRADES_ORIGINS" 2>/dev/null)" == "$(_auto_upgrades_origins)" ]] &&
    svc_enabled unattended-upgrades
}

# True if automatic updates are switched off, but the file that turned them on is
# still there. One that somebody else wrote is none of our business.
_auto_upgrades_left_on()
{
  ! bootstrap_config_bool ENABLE_AUTO_UPDATES &&
    [[ "$(cat "$AUTO_UPGRADES_FILE" 2>/dev/null)" == "$(_auto_upgrades_conf 1)" ]]
}

mod_10_base_check()
{
  local p
  for p in "${BASE_PACKAGES[@]}"; do
    pkg_installed "$p" || return 1
  done
  [[ "$(hostnamectl --static)" == "$HOSTNAME" ]] || return 1
  cmp -s /etc/localtime "/usr/share/zoneinfo/$TIMEZONE" || return 1
  locale_generated "$LOCALE" || return 1
  if bootstrap_config_bool ENABLE_AUTO_UPDATES; then
    _auto_upgrades_on || return 1
  else
    ! _auto_upgrades_left_on || return 1
  fi
  svc_enabled chrony || return 1
  microsoft_repo_pinned
}

mod_10_base_install()
{
  if pkg_installed packages-microsoft-prod; then
    ensure_microsoft_pin
  fi
  pkg_update_index
  bootstrap_action_confirm "upgrade installed system packages" 0
  pkg_upgrade
  ensure_packages "${BASE_PACKAGES[@]}"

  ensure_hostname "$HOSTNAME"
  ensure_timezone "$TIMEZONE"
  ensure_locale "$LOCALE"

  if bootstrap_config_bool ENABLE_AUTO_UPDATES; then
    # Which distro updates qualify stays with 50unattended-upgrades, which
    # covers security updates on Debian and Ubuntu.
    ensure_file "$AUTO_UPGRADES_FILE" "$(_auto_upgrades_conf 1)"$'\n'
    ensure_file "$AUTO_UPGRADES_ORIGINS" "$(_auto_upgrades_origins)"$'\n'
    ensure_service_enabled unattended-upgrades
  elif _auto_upgrades_left_on; then
    ensure_file "$AUTO_UPGRADES_FILE" "$(_auto_upgrades_conf 0)"$'\n'
  fi

  ensure_service_enabled chrony
  ensure_service_running chrony
}

mod_10_base_upgrade()
{
  pkg_update_index
  bootstrap_action_confirm "upgrade installed system packages" 0
  pkg_upgrade
}

mod_10_base_validate()
{
  local p rc=0
  for p in "${BASE_PACKAGES[@]}"; do
    pkg_installed "$p" || {
      log_error "missing package: $p"
      rc=1
    }
  done
  return "$rc"
}

mod_10_base_rollback()
{
  # Removing the base packages would break the system. Changed files are
  # restored from the rollback registry.
  :
}
