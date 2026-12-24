#!/usr/bin/env bash
# tests/e2e/host.sh REPO DIR PORT — the operator's side of the end-to-end test.
# Drives a fresh VM over SSH (PORT -> 22, PORT+1 -> 2222).
set -Eeuo pipefail

repo="$1"
dir="$2"
port="$3"
ssh_opts=(-i "$dir/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes)

as()
{
  local user="$1"
  shift
  ssh "${ssh_opts[@]}" -p "$port" "$user@127.0.0.1" "$@" </dev/null
}

check()
{
  local name="$1"
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"
  else
    printf 'FAIL  %s\n' "$name"
    exit 1
  fi
}

# Like a login from an ssh-agent that offers four other keys first.
login_with_many_keys()
{
  local i
  local -a keys=()
  for i in 1 2 3 4; do
    [[ -f "$dir/other$i" ]] || ssh-keygen -q -t ed25519 -N '' -f "$dir/other$i"
    keys+=(-i "$dir/other$i")
  done
  ssh "${keys[@]}" "${ssh_opts[@]}" -p "$port" admin@127.0.0.1 true </dev/null
}

# A login without a command, as for port forwarding, needs no shell. If it is
# accepted, ssh stays connected until the timeout ends it (status 124).
no_tunnel()
{
  local rc=0
  timeout 8 ssh "${ssh_opts[@]}" -p "$port" -N "$1@127.0.0.1" </dev/null 2>/dev/null || rc=$?
  ((rc == 255))
}

refused()
{
  ! as "$@" true 2>/dev/null
}

wait_ssh()
{
  local i
  for ((i = 0; i < 90; i++)); do
    if as "$1" true 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# guest FUNCTION — runs one function of guest.sh as root through admin's sudo.
guest()
{
  printf '\n=== %s (%ss) ===\n' "$1" "$SECONDS"
  as "${guest_user:-admin}" "sudo -n SSH_CLIENT=\"\$SSH_CLIENT\" bash /opt/bootstrapd/tests/e2e/guest.sh $1"
}

check "fresh VM reachable as root" wait_ssh root
as root 'cloud-init status --wait >/dev/null; mkdir -p /opt/bootstrapd'
# The working tree, uncommitted changes included.
(cd "$repo" && git ls-files -coz --exclude-standard | {
  xargs -0 ls -d 2>/dev/null || true
} | tar --files-from=- -cz) |
  ssh "${ssh_opts[@]}" -p "$port" root@127.0.0.1 'tar -xz --no-same-owner -C /opt/bootstrapd'
sed "/^SSH_PUBLIC_KEYS=\"\$/,/^\"\$/c SSH_PUBLIC_KEYS=\"$(cat "$dir/key.pub")\"" \
  "$repo/examples/bootstrap.conf.example" |
  sed 's/^ENABLE_CADDY=.*/ENABLE_CADDY=true/; s/^ENABLE_T3CODE=.*/ENABLE_T3CODE=true/; s/^GIT_USER_NAME=.*/GIT_USER_NAME="E2E Test"/' |
  ssh "${ssh_opts[@]}" -p "$port" root@127.0.0.1 'cat >/opt/bootstrapd/bootstrap.conf'

guest_user=root
guest dry_run
guest first_apply_stops_at_gate
check "root can still log in before the gate" as root true
unset guest_user
check "admin can log in and use sudo" as admin 'sudo -n true'

guest full_apply
check "root login is refused" refused root
check "admin can log in with several keys in the agent" login_with_many_keys
guest verify
guest accounts_cannot_reach_root
guest second_apply_is_noop
guest weakened_settings_are_repaired
guest new_versions_are_installed
guest deploy_ssh_on
check "deploy can log in" as deploy true
guest deploy_ssh_off
check "deploy cannot open a tunnel" no_tunnel deploy
check "agent cannot open a tunnel, even with a key" no_tunnel agent
check "sshd refused both because of DenyUsers" as admin \
  'test "$(sudo journalctl -b | grep -oE "User (agent|deploy) from .* listed in DenyUsers" | cut -d" " -f2 | sort -u | wc -l)" = 2'
as admin 'sudo rm -r /srv/agent/.ssh'
guest services_off
guest services_on
guest rename_admin
check "the new admin can log in" as ops 'sudo -n true'
guest_user=ops
guest admin_renamed
unset guest_user
guest deploy_ssh_on
check "deploy can log in before the change" as deploy true
as deploy 'sleep 900' >/dev/null 2>&1 &
sleep 3
check "deploy has an open session" as admin 'pgrep -u deploy sleep >/dev/null'
guest rename_service_users
check "the new deploy user can log in" as ci true
check "the old one cannot" refused deploy
check "nor open a tunnel" no_tunnel deploy
guest service_users_renamed
check "the interim deploy user cannot log in" no_tunnel ci
guest move_ssh_port
check "old SSH port is closed" refused admin
port=$((port + 1))
check "admin can log in on the new port" wait_ssh admin

printf '\n=== reboot ===\n'
as admin 'sudo -n systemctl reboot' || true
sleep 5
check "admin can log in after a reboot" wait_ssh admin
guest after_reboot
guest ssh_over_tailscale_only
guest rollback_dry_run
guest rollback_t3code
guest rollback_security
port=$((port - 1))
check "root can log in again after rolling back 30-security" wait_ssh root
check "admin keeps access after the rollback" as admin 'sudo -n true'
guest rollback_everything
check "root can log in after the full rollback" as root true
printf '\nall checks passed in %ss\n' "$SECONDS"
