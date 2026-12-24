#!/usr/bin/env bash
# lib/services.sh — systemctl wrappers plus sshd validation.
# Deps: log, fs.
set -Eeuo pipefail

svc_active()
{
  systemctl is-active --quiet -- "$1"
}
svc_enabled()
{
  [[ "$(systemctl is-enabled -- "$1" 2>/dev/null)" == "enabled" ]]
}
svc_failed()
{
  systemctl is-failed --quiet -- "$1"
}

svc_enable()
{
  local name="$1"
  if svc_enabled "$name"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl enable $name"
    return 0
  fi
  systemctl enable -- "$name"
}

svc_disable()
{
  local name="$1"
  if ! svc_active "$name" && ! svc_enabled "$name"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl disable --now $name"
    return 0
  fi
  systemctl disable --now -- "$name" || true
}

svc_start()
{
  local name="$1"
  if svc_active "$name"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl start $name"
    return 0
  fi
  systemctl start -- "$name"
}

svc_stop()
{
  local name="$1"
  if ! svc_active "$name"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl stop $name"
    return 0
  fi
  systemctl stop -- "$name" || true
}

svc_reload()
{
  local name="$1"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl reload-or-restart $name"
    return 0
  fi
  systemctl reload-or-restart -- "$name"
}

svc_restart()
{
  local name="$1"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would systemctl restart $name"
    return 0
  fi
  systemctl restart -- "$name"
}

# --- services behind a switch (ENABLE_...) ---
# A marker says that bootstrapd started a service, so turning the switch off
# stops only what was not there before.

# svc_claim NAME — call before starting (or installing) an inactive service.
svc_claim()
{
  ((BOOTSTRAP_DRY_RUN)) || : >"$BOOTSTRAP_STATE/$1.service"
}

svc_claimed()
{
  [[ -e "$BOOTSTRAP_STATE/$1.service" ]]
}

# svc_release NAME COMMAND... — runs COMMAND, which stops the service, if
# bootstrapd started it. For a switch that is off.
svc_release()
{
  local name="$1"
  shift
  svc_claimed "$name" || return 0
  log_info "stopping $name, which is switched off now"
  bootstrap_action_confirm "stop $name" 1
  ((BOOTSTRAP_DRY_RUN || BOOTSTRAP_ACTION_SKIPPED)) && return 0
  "$@" || return 1
  rm -f -- "$BOOTSTRAP_STATE/$name.service"
}

# --- sshd ---

SSHD_CONFIG="${SSHD_CONFIG:-/etc/ssh/sshd_config}"
SSHD_DROPIN="${SSHD_DROPIN:-/etc/ssh/sshd_config.d/00-bootstrapd.conf}"

# sshd_validate — runs `sshd -t`. Returns non-zero instead of exiting, so the
# caller's transaction can restore the previous config.
sshd_validate()
{
  if ! command -v sshd >/dev/null; then
    log_warn "sshd not installed; skipping sshd -t"
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would sshd -t"
    return 0
  fi
  # Missing while sshd is only started on demand by ssh.socket.
  mkdir -p /run/sshd
  if ! sshd -t; then
    log_error "sshd -t failed; not reloading sshd"
    return 1
  fi
  log_debug "sshd -t ok"
}

# sshd_effective_config [USER] — the settings sshd really applies to a login by
# USER from a public address, after every Include and Match.
sshd_effective_config()
{
  local user="${1:-root}"
  command -v sshd >/dev/null || return 1
  mkdir -p /run/sshd
  sshd -T -C "user=${user},host=client.invalid,addr=192.0.2.1" 2>/dev/null
}

# sshd_hardened — true if the effective config matches the baseline.
sshd_hardened()
{
  local effective want
  effective="$(sshd_effective_config root)" || return 1
  for want in "port ${SSH_PORT}" "permitrootlogin no" "passwordauthentication no" \
    "kbdinteractiveauthentication no" "pubkeyauthentication yes"; do
    if ! grep -qx -- "$want" <<<"$effective"; then
      log_debug "sshd setting not effective: $want"
      return 1
    fi
  done
  [[ "$(grep -c '^port ' <<<"$effective")" == "1" ]]
}

# sshd_harden CONTENT — installs CONTENT as the first drop-in. sshd uses the
# first value it finds, so this wins over cloud-init's drop-in and the main file.
sshd_harden()
{
  local content="$1" file
  ensure_directory "$(dirname -- "$SSHD_DROPIN")" 0755 root:root
  ensure_file "$SSHD_DROPIN" "$content" 0600 root:root
  if ! grep -qiE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG"; then
    ensure_first_line "$SSHD_CONFIG" "Include /etc/ssh/sshd_config.d/*.conf"
  fi
  # Port is the exception to "first value wins": sshd listens on all of them.
  for file in "$SSHD_CONFIG" "$(dirname -- "$SSHD_DROPIN")"/*.conf; do
    [[ -f "$file" && "$file" != "$SSHD_DROPIN" ]] || continue
    ensure_commented_out "$file" "Port"
  done
}

# sshd_reload_safely — validate, apply, and check that the port is served.
sshd_reload_safely()
{
  sshd_validate || return 1
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would reload ssh"
    return 0
  fi
  if svc_active ssh.socket; then
    # Ubuntu 24.04: systemd owns the port and derives it from sshd_config.
    # Running sessions are separate processes and survive this.
    systemctl daemon-reload
    systemctl stop ssh.service
    systemctl restart ssh.socket || return 1
  else
    systemctl reload-or-restart ssh.service || return 1
  fi
}

# sshd_wait_listening PORT — waits up to 10 seconds for the SSH port.
sshd_wait_listening()
{
  local port="$1" i
  ((BOOTSTRAP_DRY_RUN)) && return 0
  for ((i = 0; i < 20; i++)); do
    if net_port_listening "$port"; then
      return 0
    fi
    sleep 0.5
  done
  log_error "nothing listens on SSH port $port"
  return 1
}
