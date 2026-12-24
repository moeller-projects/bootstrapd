#!/usr/bin/env bash
# lib/doctor.sh — diagnostics: a human-readable report and, with --json,
# state/doctor.json. Exits non-zero if a check fails.
# Deps: all other libraries (at call time).
set -Eeuo pipefail

# One "status<TAB>name<TAB>detail" entry per finished check.
_DOCTOR_RESULTS=()

# _doctor_run LEVEL NAME COMMAND [ARGS...] — LEVEL is what a non-zero exit
# means: "fail" for a broken guarantee, "warn" for something worth knowing.
_doctor_run()
{
  local level="$1" name="$2" out status
  shift 2
  if out="$("$@" 2>&1 </dev/null)"; then
    status=ok
    out=""
  else
    status="$level"
    out="$(head -n 3 <<<"$out")"
  fi
  printf '%-5s %s\n' "${status^^}" "$name"
  if [[ -n "$out" ]]; then
    sed 's/^/      /' <<<"$out"
  fi
  _DOCTOR_RESULTS+=("$status"$'\t'"$name"$'\t'"${out//$'\n'/ | }")
}

_doctor_check()
{
  _doctor_run fail "$@"
}
_doctor_note()
{
  _doctor_run warn "$@"
}
_doctor_section()
{
  printf '\n-- %s --\n' "$1"
}

_doctor_not()
{
  ! "$@"
}

_doctor_disk()
{
  local avail
  avail="$(df --output=avail -BG / | awk 'NR==2 {gsub("G",""); print $1}')"
  ((avail >= 5)) || {
    echo "${avail}G free on /"
    return 1
  }
}

_doctor_memory()
{
  (($(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo) >= 900))
}

_doctor_swap()
{
  (($(awk '/SwapTotal/ {print $2}' /proc/meminfo) > 0))
}

_doctor_no_restart_pending()
{
  local packages
  if packages="$(bootstrap_system_restart_pending)"; then
    echo "the server needs one to finish an update${packages:+ of: $packages}; run: sudo reboot"
    return 1
  fi
}

_doctor_time_synced()
{
  [[ "$(timedatectl show -p NTPSynchronized --value)" == "yes" ]]
}

_doctor_dns()
{
  net_dns_resolves deb.debian.org || net_dns_resolves archive.ubuntu.com
}

# What apt really uses, whichever file says so, and the timer that acts on it.
_doctor_auto_updates()
{
  svc_enabled unattended-upgrades || {
    echo "the service unattended-upgrades is disabled"
    return 1
  }
  grep -q '"1"' <(apt-config dump APT::Periodic::Unattended-Upgrade) || {
    echo "apt is not set to install updates; run apply"
    return 1
  }
  svc_active apt-daily-upgrade.timer || {
    echo "the timer is off; run: sudo systemctl enable --now apt-daily.timer apt-daily-upgrade.timer"
    return 1
  }
}

_doctor_no_root_t3code()
{
  if [[ -e /root/.config/systemd/user/t3code.service ]]; then
    echo "its coding agents have full root access; see TROUBLESHOOTING.md"
    return 1
  fi
}

_doctor_no_former_admins()
{
  local former
  former="$(former_sudo_users)"
  [[ -z "$former" ]] || {
    echo "still have it: ${former//$'\n'/ }; run apply"
    return 1
  }
}

_doctor_no_open_accounts()
{
  local user open=""
  for user in $(former_service_accounts); do
    ! service_account_open "$user" || open+=" $user"
  done
  [[ -z "$open" ]] || {
    echo "still open:$open; run apply"
    return 1
  }
}

_doctor_shell_is()
{
  local shell
  shell="$(user_shell "$1")"
  [[ "$shell" == "$2" ]] || {
    echo "shell is $shell"
    return 1
  }
}

_doctor_password_locked()
{
  [[ "$(passwd -S "$1" | awk '{print $2}')" == L* ]]
}

_doctor_no_keys()
{
  [[ ! -e "$(user_home "$1")/.ssh/authorized_keys" ]]
}

_doctor_keys()
{
  [[ "$(ssh_user_keycount "$1")" -gt 0 ]]
}

_doctor_owner()
{
  local actual
  actual="0$(fs_permission "$1")"
  [[ "$actual" == "$2 $3" ]] || {
    echo "is $actual, expected $2 $3"
    return 1
  }
}

# Lists SSH rules that apply to everyone although SSH_ACCESS=tailscale.
_doctor_ssh_exposure()
{
  if [[ -z "$(ssh_public_rules "$SSH_PORT")" ]]; then
    return 0
  fi
  if [[ "$SSH_ACCESS" == "tailscale" ]]; then
    echo "SSH_ACCESS=tailscale, but the firewall still allows port $SSH_PORT from anywhere"
  else
    echo "port $SSH_PORT is open to the internet; SSH_ACCESS=tailscale would close it"
  fi
  return 1
}

# Tools must work for the person who uses them, not only for root.
_doctor_as()
{
  local user="$1"
  shift
  user_run "$user" "$@"
}

doctor_run()
{
  bootstrap_config_load
  bootstrap_system_require_root || return 1
  local cmd entry
  _DOCTOR_RESULTS=()

  printf '== bootstrapd Doctor ==\n'

  _doctor_section system
  _doctor_check "supported OS and architecture" bootstrap_system_supported
  _doctor_check "bootstrap.conf is valid" bootstrap_config_validate
  _doctor_check "disk free >=5G" _doctor_disk
  _doctor_check "memory >=1G" _doctor_memory
  _doctor_note "swap present" _doctor_swap
  _doctor_note "no restart pending" _doctor_no_restart_pending

  _doctor_section network
  _doctor_check "internet" net_tcp_probe 1.1.1.1 443
  _doctor_check "dns" _doctor_dns
  _doctor_note "time synced" _doctor_time_synced
  if bootstrap_config_bool ENABLE_TAILSCALE; then
    _doctor_note "tailscale connected" tailscale_connected
  fi

  _doctor_section "users (least-privilege model)"
  _doctor_check "$ADMIN_USER exists" user_exists "$ADMIN_USER"
  _doctor_check "$ADMIN_USER has a valid SSH key" _doctor_keys "$ADMIN_USER"
  _doctor_check "$ADMIN_USER has passwordless sudo" user_can_sudo "$ADMIN_USER"
  _doctor_check "$ADMIN_USER's home is closed to other users" _doctor_not user_home_open "$ADMIN_USER"
  _doctor_check "$AGENT_USER exists" user_exists "$AGENT_USER"
  _doctor_check "$AGENT_USER has nologin shell" _doctor_shell_is "$AGENT_USER" /usr/sbin/nologin
  _doctor_check "$AGENT_USER password locked" _doctor_password_locked "$AGENT_USER"
  _doctor_check "$AGENT_USER has no authorized_keys" _doctor_no_keys "$AGENT_USER"
  _doctor_check "former admin users have no sudo" _doctor_no_former_admins
  _doctor_check "former service accounts are closed" _doctor_no_open_accounts
  _doctor_check "$AGENT_USER cannot sudo" _doctor_not user_can_sudo "$AGENT_USER"

  _doctor_section filesystem
  _doctor_check "$SRV_ROOT/workspace" _doctor_owner "$SRV_ROOT/workspace" 0775 "$ADMIN_USER:$ADMIN_USER"
  _doctor_check "$SRV_ROOT/repos" _doctor_owner "$SRV_ROOT/repos" 0755 "$ADMIN_USER:$ADMIN_USER"
  _doctor_check "$SRV_ROOT/backups" _doctor_owner "$SRV_ROOT/backups" 0700 root:root
  _doctor_check "$SRV_ROOT/models" _doctor_owner "$SRV_ROOT/models" 0750 "$AGENT_USER:$AGENT_USER"
  _doctor_check "$SRV_ROOT/agent" _doctor_owner "$SRV_ROOT/agent" 0750 "$AGENT_USER:$AGENT_USER"

  _doctor_section security
  _doctor_check "sshd config valid" sshd_validate
  _doctor_check "sshd hardening effective" sshd_hardened
  _doctor_check "sshd listens on port $SSH_PORT" net_port_listening "$SSH_PORT"
  _doctor_check "firewall active" ufw_active
  _doctor_check "firewall blocks everything else" ufw_blocks_incoming
  _doctor_check "audit log running" svc_active auditd
  _doctor_note "SSH not open to the internet" _doctor_ssh_exposure
  if bootstrap_config_bool ENABLE_FAIL2BAN; then
    _doctor_check "fail2ban sshd jail running" fail2ban-client status sshd
  fi
  if bootstrap_config_bool ENABLE_APPARMOR; then
    _doctor_check "apparmor enabled" aa-enabled
    _doctor_check "apparmor profiles loaded" _doctor_not svc_failed apparmor
  fi
  if bootstrap_config_bool ENABLE_AUTO_UPDATES; then
    _doctor_check "automatic updates enabled" _doctor_auto_updates
  fi

  if bootstrap_config_bool ENABLE_PODMAN; then
    _doctor_section containers
    _doctor_check "podman works for root" podman info
    _doctor_check "podman works for $ADMIN_USER" _doctor_as "$ADMIN_USER" podman info
  fi

  _doctor_section "tools, run as $ADMIN_USER"
  local -a tools=(git git-lfs node npm bun python3 "python$PYTHON_VERSION" uv pipx ruff black dotnet
    rg fd bat fzf yq direnv btop)
  bootstrap_config_bool ENABLE_GITHUB_CLI && tools+=(gh)
  bootstrap_config_bool ENABLE_ZSH && tools+=(zsh)
  bootstrap_config_bool ENABLE_STARSHIP && tools+=(starship)
  for cmd in "${tools[@]}"; do
    _doctor_check "$cmd" _doctor_as "$ADMIN_USER" "$cmd" --version
  done
  if bootstrap_config_bool ENABLE_TMUX; then
    _doctor_check "tmux" _doctor_as "$ADMIN_USER" tmux -V
  fi
  if bootstrap_config_bool ENABLE_MONITORING; then
    _doctor_check "vnstat running" svc_active vnstat
    _doctor_check "smartctl" _doctor_as "$ADMIN_USER" /usr/sbin/smartctl --version
  fi

  _doctor_section "ai tools, run as $AGENT_USER"
  for entry in ENABLE_OPENCLAW:openclaw ENABLE_PI:pi ENABLE_CODEX:codex ENABLE_CLAUDE:claude ENABLE_OLLAMA:ollama; do
    if bootstrap_config_bool "${entry%%:*}"; then
      _doctor_check "${entry#*:}" _doctor_as "$AGENT_USER" "${entry#*:}" --version
    fi
  done
  if bootstrap_config_bool ENABLE_T3CODE; then
    _doctor_check "T3 Code runs as $AGENT_USER" _doctor_as "$AGENT_USER" systemctl --user is-active t3code.service
  fi
  _doctor_check "T3 Code does not run as root" _doctor_no_root_t3code
  _doctor_note "$AGENT_USER has linger enabled" user_lingers "$AGENT_USER"

  local fails=0 warns=0
  for entry in "${_DOCTOR_RESULTS[@]}"; do
    case "${entry%%$'\t'*}" in
      fail) fails=$((fails + 1)) ;;
      warn) warns=$((warns + 1)) ;;
    esac
  done
  printf '\n%d checks: %d failed, %d warnings\n' "${#_DOCTOR_RESULTS[@]}" "$fails" "$warns"

  if [[ "${DOCTOR_JSON_OUTPUT:-0}" == "1" ]]; then
    _doctor_json "$fails" "$warns" >"$BOOTSTRAP_STATE/doctor.json"
    printf 'JSON report written to %s\n' "$BOOTSTRAP_STATE/doctor.json"
  fi
  ((fails == 0)) || return 1
}

_doctor_json()
{
  local fails="$1" warns="$2" total="${#_DOCTOR_RESULTS[@]}" entry status name detail sep=""
  printf '{\n  "summary": {"ok": %d, "warn": %d, "fail": %d},\n  "checks": [' \
    $((total - fails - warns)) "$warns" "$fails"
  for entry in "${_DOCTOR_RESULTS[@]}"; do
    IFS=$'\t' read -r status name detail <<<"$entry"
    printf '%s\n    {"status": "%s", "name": "%s", "detail": "%s"}' "$sep" \
      "$status" "$(_doctor_json_escape "$name")" "$(_doctor_json_escape "$detail")"
    sep=","
  done
  printf '\n  ]\n}\n'
}

_doctor_json_escape()
{
  local s="${1//[[:cntrl:]]/ }"
  s="${s//\\/\\\\}"
  printf '%s' "${s//\"/\\\"}"
}
