#!/usr/bin/env bash
# modules/30-security.sh — Stage 2: SSH hardening, UFW, Fail2Ban, AppArmor, sysctl, auditd.
# Also takes sudo away from former admin users, because it runs after the gate.
# Gated by runner_safety_prerequisite(): the runner refuses to enter stage 2
# unless the admin login is confirmed.
#
# Order matters: the firewall opens SSH_PORT before sshd moves there, and is
# switched on only after sshd is known to listen.
set -Eeuo pipefail

mod_30_security_description()
{
  echo "SSH hardening, UFW, Fail2Ban, AppArmor, sysctl, auditd"
}
mod_30_security_stage()
{
  echo "2"
}
mod_30_security_dependencies()
{
  echo "20-users"
}
mod_30_security_config_keys()
{
  echo "ADMIN_USER DEPLOY_USER AGENT_USER DEPLOY_SSH_ENABLED SSH_PORT SSH_ACCESS ENABLE_FAIL2BAN ENABLE_APPARMOR ENABLE_AUTO_UPDATES ENABLE_TAILSCALE"
}

SYSCTL_FILE=/etc/sysctl.d/99-bootstrapd.conf
FAIL2BAN_JAIL=/etc/fail2ban/jail.d/bootstrapd.conf

# No MaxAuthTries: every key that the operator's ssh-agent offers counts as a try.
# A lower limit than before could refuse the login that was just confirmed.
_sshd_dropin()
{
  # A nologin shell alone still allows port forwarding.
  local deny="$AGENT_USER" user
  if ! bootstrap_config_bool DEPLOY_SSH_ENABLED; then
    deny+=" $DEPLOY_USER"
  fi
  for user in $(former_service_accounts); do
    deny+=" $user"
  done
  cat <<EOS
# Managed by bootstrapd. sshd uses the first value it reads, and this file
# sorts first. To change the port, set SSH_PORT in bootstrap.conf.
Port $SSH_PORT
PermitRootLogin no
DenyUsers $deny
PasswordAuthentication no
PubkeyAuthentication yes
KbdInteractiveAuthentication no
PermitEmptyPasswords no
X11Forwarding no
AllowAgentForwarding yes
AllowTcpForwarding yes
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
UsePAM yes
EOS
}

_sysctl_conf()
{
  cat <<'EOS'
# Managed by bootstrapd.
# kernel: hide pointers and dmesg, no magic SysRq. Debuggers may
# only attach to their own children, which is enough for gdb and strace to work.
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
kernel.randomize_va_space = 2
kernel.sysrq = 0
# IPv4: no redirects or source routing. Forwarding is not mentioned: it is off
# unless something needs it, such as Podman, and turning it off again would cut
# the network of running containers. UFW drops forwarded traffic by default.
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1
net.ipv4.tcp_syncookies = 1
# IPv6: no redirects or source routing
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
# fs: protect hard and soft link handling
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
EOS
}

# Debian 12+ has no /var/log/auth.log: sshd logs to the journal only.
_fail2ban_jail()
{
  local ignore="127.0.0.1/8 ::1"
  if bootstrap_config_bool ENABLE_TAILSCALE; then
    # Tailscale's address range. It cannot arrive from the internet.
    ignore+=" 100.64.0.0/10 fd7a:115c:a1e0::/48"
  fi
  cat <<EOS
# Managed by bootstrapd.
[sshd]
enabled = true
backend = systemd
port = $SSH_PORT
ignoreip = $ignore
maxretry = 5
findtime = 600
bantime = 3600
EOS
}

# The gate has just confirmed that the current admin user can log in and use
# sudo, so nobody depends on the old account any more. The account itself, its
# files, and its SSH keys stay.
_retire_former_sudo_users()
{
  local user undo
  for user in $(former_sudo_users); do
    log_warn "$user is no longer ADMIN_USER or DEPLOY_USER: removing its sudo rights. The account stays; to delete it: userdel $user"
    if id -nG -- "$user" 2>/dev/null | tr ' ' '\n' | grep -qx sudo; then
      bootstrap_action_confirm "remove $user from group sudo" 1
      ((BOOTSTRAP_ACTION_SKIPPED)) && continue
      if ((!BOOTSTRAP_DRY_RUN)); then
        printf -v undo 'usermod -aG sudo %q' "$user"
        register_rollback "$user" "$undo"
        gpasswd --delete "$user" sudo >/dev/null
      fi
    fi
    # Last: this file is how the next apply finds a user who was skipped above.
    ensure_file_absent "$SUDOERS_DIR/$user"
  done
}

_fail2ban_ok()
{
  fail2ban-client status sshd >/dev/null 2>&1
}

# _sysctl_effective — true if the kernel uses every value of _sysctl_conf. A
# kernel without IPv6 lacks some of the keys.
_sysctl_effective()
{
  local key value current
  while read -r key _ value; do
    current="$(sysctl -n "$key" 2>/dev/null)" || continue
    [[ "$current" == "$value" ]] || {
      log_debug "sysctl not effective: $key is $current, expected $value"
      return 1
    }
  done < <(_sysctl_conf | grep -v '^#')
}

mod_30_security_check()
{
  sshd_hardened || return 1
  [[ "$(cat "$SSHD_DROPIN" 2>/dev/null)" == "$(_sshd_dropin)" ]] || return 1
  ufw_active && ufw_blocks_incoming && svc_enabled ufw || return 1
  [[ -z "$(former_sudo_users)" ]] || return 1
  [[ "$(cat "$SYSCTL_FILE" 2>/dev/null)" == "$(_sysctl_conf)" ]] || return 1
  _sysctl_effective || return 1
  svc_active auditd && svc_enabled auditd || return 1
  if bootstrap_config_bool ENABLE_FAIL2BAN; then
    _fail2ban_ok && svc_enabled fail2ban || return 1
    [[ "$(cat "$FAIL2BAN_JAIL" 2>/dev/null)" == "$(_fail2ban_jail)" ]] || return 1
  else
    ! svc_claimed fail2ban || return 1
  fi
  if bootstrap_config_bool ENABLE_APPARMOR; then
    aa-enabled --quiet && svc_enabled apparmor || return 1
  fi
}

mod_30_security_install()
{
  _retire_former_sudo_users
  _configure_firewall_and_ssh
  if bootstrap_config_bool ENABLE_FAIL2BAN; then
    _configure_fail2ban
  else
    svc_release_unit fail2ban
  fi
  if bootstrap_config_bool ENABLE_APPARMOR; then
    _configure_apparmor
  fi
  _configure_sysctl

  log_info "configuring auditd and needrestart"
  ensure_packages auditd needrestart
  ensure_service_enabled auditd
  ensure_service_running auditd
  if bootstrap_config_bool ENABLE_AUTO_UPDATES; then
    ensure_packages apt-listchanges
  fi
}

_configure_firewall_and_ssh()
{
  local old_port ufw_changed
  ensure_package ufw
  ENSURE_CHANGED=0
  # Lines that versions before 0.3 wrote to the wrong files.
  ensure_line_absent /etc/default/ufw 'IPT_DEFAULT_POLICY="DROP"'
  ensure_line_absent /etc/ufw/ufw.conf 'DEFAULT_INPUT_POLICY="DROP"'
  ensure_line_absent /etc/ufw/ufw.conf 'DEFAULT_OUTPUT_POLICY="ACCEPT"'
  ensure_line_absent /etc/ufw/ufw.conf 'DEFAULT_FORWARD_POLICY="DROP"'
  if fs_file_exists /etc/default/ufw; then
    ensure_permission /etc/default/ufw 0644 root:root
    ensure_permission /etc/ufw/ufw.conf 0644 root:root
    ensure_environment_variable DEFAULT_INPUT_POLICY '"DROP"' /etc/default/ufw
    ensure_environment_variable DEFAULT_OUTPUT_POLICY '"ACCEPT"' /etc/default/ufw
    ensure_environment_variable DEFAULT_FORWARD_POLICY '"DROP"' /etc/default/ufw
  fi
  ufw_changed="$ENSURE_CHANGED"
  old_port="$(sshd_effective_config root | awk '$1 == "port" {print $2; exit}' || true)"
  # Only opens. 28-tailscale closes the public side, once that is safe.
  ensure_ssh_open "$old_port"

  log_info "hardening SSH"
  ENSURE_CHANGED=0
  sshd_harden "$(_sshd_dropin)"$'\n'
  if ((ENSURE_CHANGED)) || ! net_port_listening "$SSH_PORT"; then
    ensure_service_sshd_reload
  fi
  sshd_wait_listening "$SSH_PORT"

  ensure_service_enabled ufw
  if ! ufw_active; then
    log_info "enabling UFW"
    bootstrap_action_confirm "enable the UFW firewall" 1
    if ((!BOOTSTRAP_ACTION_SKIPPED && !BOOTSTRAP_DRY_RUN)); then
      register_rollback ufw "ufw disable >/dev/null"
      ufw --force enable >/dev/null
    fi
  elif ((ufw_changed)); then
    ensure_ufw_reloaded
  fi
  if [[ -n "$old_port" && "$old_port" != "$SSH_PORT" ]]; then
    ensure_ufw_rule_absent "allow ${old_port}/tcp"
    ensure_ufw_rule_absent "$(_ssh_private_rule "$old_port")"
  fi
}

_configure_fail2ban()
{
  log_info "configuring Fail2Ban"
  # Before the package, which starts the service itself.
  svc_active fail2ban || svc_claim fail2ban
  # python3-systemd reads the journal; Fail2Ban only recommends it.
  ensure_packages fail2ban python3-systemd nftables
  ENSURE_CHANGED=0
  ensure_renamed /etc/fail2ban/jail.d/bootstrapx.conf "$FAIL2BAN_JAIL"
  ensure_file "$FAIL2BAN_JAIL" "$(_fail2ban_jail)"$'\n'
  ensure_service_enabled fail2ban
  if ((ENSURE_CHANGED)) || ! svc_active fail2ban; then
    ensure_service_restarted fail2ban
  fi
}

_configure_apparmor()
{
  log_info "enabling AppArmor"
  ensure_packages apparmor apparmor-utils
  # Versions before 0.3 wrote a file here that is not a valid profile.
  if [[ "$(cat /etc/apparmor.d/boot_profile 2>/dev/null)" == "boot_profile=attach" ]]; then
    ensure_file_absent /etc/apparmor.d/boot_profile
  fi
  ensure_service_enabled apparmor
  ensure_service_running apparmor
}

_configure_sysctl()
{
  log_info "applying sysctl hardening"
  ensure_renamed /etc/sysctl.d/99-bootstrapx.conf "$SYSCTL_FILE"
  local key value current
  while read -r key _ value; do
    current="$(sysctl -n "$key" 2>/dev/null)" || continue
    if [[ "$current" != "$value" ]]; then
      register_rollback "$key" "sysctl -qw $key=$current"
    fi
  done < <(_sysctl_conf | grep -v '^#')
  ensure_file "$SYSCTL_FILE" "$(_sysctl_conf)"$'\n'
  if ((!BOOTSTRAP_DRY_RUN && !BOOTSTRAP_ACTION_SKIPPED)); then
    # -e: a kernel without IPv6 lacks some of these keys.
    sysctl -q -e -p "$SYSCTL_FILE"
  fi
}

mod_30_security_validate()
{
  local rc=0 i
  sshd_validate || rc=1
  if ! sshd_hardened; then
    log_error "sshd does not apply the hardened settings; another file overrides them. Compare: sudo sshd -T"
    rc=1
  fi
  ufw_active || {
    log_error "ufw is not active"
    rc=1
  }
  ufw_blocks_incoming || {
    log_error "the firewall lets in traffic that no rule allows; see: sudo ufw status verbose"
    rc=1
  }
  svc_active auditd || {
    log_error "auditd is not running"
    rc=1
  }
  if bootstrap_config_bool ENABLE_FAIL2BAN; then
    for ((i = 0; i < 20; i++)); do
      _fail2ban_ok && break
      sleep 0.5
    done
    _fail2ban_ok || {
      log_error "the Fail2Ban sshd jail is not running; see: sudo journalctl -u fail2ban"
      rc=1
    }
  fi
  [[ -f "$SYSCTL_FILE" ]] || {
    log_error "missing: $SYSCTL_FILE"
    rc=1
  }
  return "$rc"
}

mod_30_security_rollback()
{
  # The registry has restored the files by now; make the services use them.
  if command -v sshd >/dev/null; then
    sshd_reload_safely
  fi
  if svc_active fail2ban; then
    svc_restart fail2ban
  fi
  if ufw_active; then
    ufw reload >/dev/null
  fi
}
