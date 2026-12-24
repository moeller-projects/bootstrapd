#!/usr/bin/env bash
# modules/10-base.sh — Stage 1: base system bootstrap.
# Installs the foundational packages required by every other module.
set -Eeuo pipefail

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

mod_10_base_check()
{
  local p
  for p in "${BASE_PACKAGES[@]}"; do
    pkg_installed "$p" || return 1
  done
  [[ "$(hostnamectl --static)" == "$HOSTNAME" ]] || return 1
  cmp -s /etc/localtime "/usr/share/zoneinfo/$TIMEZONE" || return 1
  locale_generated "$LOCALE" || return 1
  microsoft_repo_pinned
}

mod_10_base_install()
{
  if ! microsoft_repo_pinned; then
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
    ensure_file /etc/apt/apt.conf.d/20auto-upgrades \
      'APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
APT::Periodic::Download-Upgradeable-Packages "1";
'
    # Repositories that bootstrapd adds. apt appends this to the distro's list.
    # The Microsoft one is pinned to .NET, see ensure_microsoft_pin.
    ensure_file /etc/apt/apt.conf.d/52bootstrapd-unattended-upgrades \
      '// Managed by bootstrapd.
Unattended-Upgrade::Origins-Pattern {
	"origin=Tailscale";
	"origin=microsoft-*";
};
'
    ensure_service_enabled unattended-upgrades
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
