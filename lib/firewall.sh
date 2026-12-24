#!/usr/bin/env bash
# lib/firewall.sh — UFW rules, including who may reach SSH.
# Deps: log, rollback, services, network, users.
set -Eeuo pipefail

ufw_active()
{
  local status
  status="$(LC_ALL=C ufw status 2>/dev/null)" || return 1
  [[ "$status" == "Status: active"* ]]
}

# ufw_blocks_incoming — true if traffic that no rule allows is dropped, both for
# this server and for what it forwards. Rules alone say nothing about the rest.
ufw_blocks_incoming()
{
  local status
  status="$(LC_ALL=C ufw status verbose 2>/dev/null)" || return 1
  grep -qE '^Default: (deny|reject) \(incoming\)' <<<"$status" &&
    ! grep -qE '^Default: .*allow \(routed\)' <<<"$status"
}

# ufw_has_rule RULE — RULE is written as for `ufw`, e.g. "allow 22/tcp".
ufw_has_rule()
{
  local added
  added="$(LC_ALL=C ufw show added 2>/dev/null)" || return 1
  sed "s/ comment '.*'\$//" <<<"$added" | grep -xF -- "ufw $1" >/dev/null
}

ensure_ufw_rule()
{
  local rule="$1"
  if ufw_has_rule "$rule"; then
    log_debug "ufw rule present: $rule"
    return 0
  fi
  log_info "ufw: adding rule: $rule"
  bootstrap_action_confirm "add firewall rule: $rule" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  register_rollback "ufw" "ufw_delete_rule '$rule'"
  # shellcheck disable=SC2086
  ufw $rule >/dev/null
}

# ensure_ufw_reloaded — makes a running firewall use changed settings files.
ensure_ufw_reloaded()
{
  log_info "reloading UFW"
  bootstrap_action_confirm "reload the UFW firewall" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED || BOOTSTRAP_DRY_RUN)) && return 0
  ufw reload >/dev/null
}

# ufw_delete_rule RULE — `ufw delete` does not accept rules that start with "route".
ufw_delete_rule()
{
  local rule="$1"
  # shellcheck disable=SC2086
  if [[ "$rule" == "route "* ]]; then
    ufw route delete ${rule#route } >/dev/null
  else
    ufw --force delete $rule >/dev/null
  fi
}

ensure_ufw_rule_absent()
{
  local rule="$1"
  ufw_has_rule "$rule" || return 0
  log_info "ufw: removing rule: $rule"
  bootstrap_action_confirm "remove firewall rule: $rule" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  register_rollback "ufw" "ufw $rule"
  ufw_delete_rule "$rule"
}

tailscale_connected()
{
  command -v tailscale >/dev/null 2>&1 && [[ -d /sys/class/net/tailscale0 ]] &&
    tailscale ip -4 >/dev/null 2>&1
}

# SSH_ACCESS decides who may reach SSH_PORT:
#
#   public     anyone
#   tailscale  only devices in the tailnet
#
# sshd itself keeps listening on every address. Binding it to the Tailscale
# address instead would leave no SSH at all whenever tailscaled is late or down.

_ssh_private_rule()
{
  echo "allow in on tailscale0 to any port $1 proto tcp"
}

# ssh_public_rules PORT — lists the rules that let anyone reach PORT.
ssh_public_rules()
{
  local rule rules=("allow $1/tcp" "allow $1" "limit $1/tcp" "limit $1")
  [[ "$1" != 22 ]] || rules+=("allow OpenSSH" "limit OpenSSH")
  for rule in "${rules[@]}"; do
    if ufw_has_rule "$rule"; then
      echo "$rule"
    fi
  done
}

# _require_ssh_rule RULE — adds RULE and makes sure that it is there. In interactive
# mode the operator can skip it, and going on without it would close SSH.
_require_ssh_rule()
{
  ensure_ufw_rule "$1" || return 1
  ((BOOTSTRAP_DRY_RUN)) && return 0
  ufw_has_rule "$1" || {
    log_error "the firewall needs the rule '$1' to keep SSH reachable; not continuing without it"
    return 1
  }
}

# ensure_ssh_open OLD_PORT — opens SSH_PORT without closing anything. SSH that
# was already limited to the tailnet on OLD_PORT stays limited.
ensure_ssh_open()
{
  local old="${1:-$SSH_PORT}"
  if [[ "$SSH_ACCESS" == "tailscale" ]] && ufw_has_rule "$(_ssh_private_rule "$old")" &&
    [[ -z "$(ssh_public_rules "$old")" ]]; then
    _require_ssh_rule "$(_ssh_private_rule "$SSH_PORT")"
    return
  fi
  _require_ssh_rule "allow ${SSH_PORT}/tcp"
}

# ensure_ssh_access — applies SSH_ACCESS. Closes the public port only when
# Tailscale is connected and a login through it is confirmed.
ensure_ssh_access()
{
  local rule rules
  ensure_ssh_open "$SSH_PORT" || return 1
  if [[ "$SSH_ACCESS" != "tailscale" ]]; then
    ensure_ufw_rule_absent "$(_ssh_private_rule "$SSH_PORT")"
    return
  fi
  [[ -n "$(ssh_public_rules "$SSH_PORT")" ]] || return 0

  if ! tailscale_connected; then
    log_warn "SSH_ACCESS=tailscale: Tailscale is not connected, so SSH stays public for now"
    return 0
  fi
  _require_ssh_rule "$(_ssh_private_rule "$SSH_PORT")" || return 1
  if ! _confirm_tailscale_ssh; then
    log_warn "SSH stays public; log in over Tailscale once, then run apply again"
    return 0
  fi
  mapfile -t rules < <(ssh_public_rules "$SSH_PORT")
  for rule in "${rules[@]}"; do
    ensure_ufw_rule_absent "$rule" || return 1
  done
}

# tailscale_login_seen — true if the journal shows a key login by the admin user
# from a tailnet address (100.64.0.0/10 or fd7a:115c:a1e0::/48) in the last day.
tailscale_login_seen()
{
  local net='(100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|fd7a:115c:a1e0:)'
  [[ -n "$(admin_logins --since=-1d | grep -E "^${net}")" ]]
}

_confirm_tailscale_ssh()
{
  local answer
  ((BOOTSTRAP_DRY_RUN)) && return 0
  if tailscale_login_seen; then
    log_success "SSH login as $ADMIN_USER over Tailscale confirmed by the journal"
    return 0
  fi
  if ((BOOTSTRAP_NON_INTERACTIVE)); then
    log_warn "no SSH login as $ADMIN_USER over Tailscale seen in the last day"
    return 1
  fi
  printf '\n>>> The next step closes SSH to the public internet.\n'
  printf '>>> In a NEW terminal on a device in your tailnet, check that this works:\n\n'
  printf '    ssh -p %s %s@%s\n\n' "$SSH_PORT" "$ADMIN_USER" "$(tailscale ip -4 | head -n 1)"
  while :; do
    printf 'Did it work? [yes/no]: '
    if ! bootstrap_prompt_read answer; then
      printf '\n'
      return 1
    fi
    case "${answer,,}" in
      yes) return 0 ;;
      no) return 1 ;;
    esac
  done
}
