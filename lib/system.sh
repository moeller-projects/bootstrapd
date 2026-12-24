#!/usr/bin/env bash
# lib/system.sh — OS detection, root check, command availability.
# No deps.
set -Eeuo pipefail

bootstrap_system_distro()
{
  local id=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    id="${ID:-unknown}"
  fi
  printf '%s\n' "$id"
}

bootstrap_system_version()
{
  local v=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    v="${VERSION_ID:-unknown}"
  fi
  printf '%s\n' "$v"
}

bootstrap_system_codename()
{
  (
    # shellcheck disable=SC1091
    . /etc/os-release
    printf '%s\n' "${VERSION_CODENAME:-}"
  )
}

bootstrap_system_arch()
{
  local a
  a="$(uname -m)"
  case "$a" in
    x86_64) printf 'amd64\n' ;;
    aarch64) printf 'arm64\n' ;;
    *) printf '%s\n' "$a" ;;
  esac
}

bootstrap_system_is_root()
{
  ((EUID == 0))
}

bootstrap_system_require_root()
{
  if ! bootstrap_system_is_root; then
    printf 'ERROR: bootstrap must be run as root (use sudo).\n' >&2
    return 1
  fi
}

RESTART_FLAG="${RESTART_FLAG:-/run/reboot-required}"

# bootstrap_system_restart_pending — true if an installed update, such as a new
# kernel, only takes effect after a restart. apt's hooks write the file, and it is
# gone after the restart. Prints the packages that asked for it.
bootstrap_system_restart_pending()
{
  [[ -e "$RESTART_FLAG" ]] || return 1
  sort -u -- "$RESTART_FLAG.pkgs" 2>/dev/null | paste -sd ' ' || true
}

bootstrap_system_warn_restart()
{
  local packages
  if packages="$(bootstrap_system_restart_pending)"; then
    log_warn "restart the server to finish an update${packages:+ of: $packages}. When it suits you: sudo reboot"
  fi
}

bootstrap_system_supported()
{
  local d
  d="$(bootstrap_system_distro)"
  if [[ "$d" != "ubuntu" && "$d" != "debian" ]]; then
    printf 'ERROR: unsupported distro: %s (need ubuntu or debian)\n' "$d" >&2
    return 1
  fi
  local v
  v="$(bootstrap_system_version)"
  case "$d" in
    ubuntu) [[ "$v" == "24.04" ]] || {
      printf 'ERROR: ubuntu %s not supported (need 24.04)\n' "$v" >&2
      return 1
    } ;;
    debian) [[ "$v" == "12" || "$v" == "13" ]] || {
      printf 'ERROR: debian %s not supported (need 12 or 13)\n' "$v" >&2
      return 1
    } ;;
  esac
  local a
  a="$(uname -m)"
  case "$a" in
    x86_64 | aarch64) ;;
    *)
      printf 'ERROR: unsupported architecture: %s (need x86_64 or aarch64)\n' "$a" >&2
      return 1
      ;;
  esac
}
