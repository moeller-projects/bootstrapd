#!/usr/bin/env bash
# modules/70-monitoring.sh — Stage 6: monitoring tools.
set -Eeuo pipefail

mod_70_monitoring_description()
{
  echo "Monitoring: btop, fastfetch, smartctl, vnstat, iotop, iftop, lm-sensors"
}
mod_70_monitoring_stage()
{
  echo "6"
}
mod_70_monitoring_dependencies()
{
  echo "30-security"
}
mod_70_monitoring_config_keys()
{
  echo "ENABLE_MONITORING"
}

MONITORING_PACKAGES=(btop vnstat iotop iftop lm-sensors smartmontools)
SMARTD_LINE='DEVICESCAN -a -o on -S on -n standby,q -W 4,35,40'

# Virtual disks and sensors have nothing to report.
_on_real_hardware()
{
  ! systemd-detect-virt --quiet
}

mod_70_monitoring_check()
{
  bootstrap_config_bool ENABLE_MONITORING || return 0
  local package
  for package in "${MONITORING_PACKAGES[@]}"; do
    pkg_installed "$package" || return 1
  done
  svc_active vnstat
}

mod_70_monitoring_install()
{
  bootstrap_config_bool ENABLE_MONITORING || return 0
  ensure_packages "${MONITORING_PACKAGES[@]}"
  # Not in Debian 12 or Ubuntu 24.04.
  ensure_packages_available fastfetch

  ensure_service_enabled vnstat
  ensure_service_running vnstat

  _on_real_hardware || return 0

  # smartd: periodic short self-tests. `smartd` itself is only an alias.
  ENSURE_CHANGED=0
  if fs_file_exists /etc/smartd.conf; then
    ensure_line /etc/smartd.conf "$SMARTD_LINE"
  fi
  ensure_service_enabled smartmontools
  if ((ENSURE_CHANGED)) || ! svc_active smartmontools; then
    ensure_service_restarted smartmontools
  fi

  if ((!BOOTSTRAP_DRY_RUN)); then
    bootstrap_action_confirm "detect hardware sensors" 0
    sensors-detect --auto </dev/null >/dev/null 2>&1 || log_warn "sensors-detect found no sensors"
  fi
}

mod_70_monitoring_validate()
{
  mod_70_monitoring_check || {
    log_error "monitoring packages are missing or vnstat is not running"
    return 1
  }
}

mod_70_monitoring_rollback()
{
  # Config and service changes are in the rollback registry. Packages stay.
  :
}
