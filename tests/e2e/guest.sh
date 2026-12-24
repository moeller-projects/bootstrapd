#!/usr/bin/env bash
# tests/e2e/guest.sh FUNCTION — runs inside the VM as root; see host.sh.
set -Eeuo pipefail
cd /opt/bootstrapd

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
not()
{
  ! "$@"
}
as_admin()
{
  # A login shell, like a real SSH session.
  sudo -iu admin bash -lc "$1"
}
deploy_may()
{
  sudo -n -l -U deploy "$@" >/dev/null 2>&1
}
state()
{
  sed -n 's/^status=//p' "state/$1.state" 2>/dev/null
}

# Lists what bootstrapd manages, to prove that nothing changed. T3 Code and the
# agents it starts write to hidden files in agent's home at any time.
snapshot()
{
  dpkg-query -W
  find /etc /home /srv /usr/local -xdev \( -type f -o -type l -o -type d \) \
    -printf '%p %m %u %g %l %s\n' 2>/dev/null |
    grep -vE '/\.(cache|local|codex)/|^/srv/agent/\.|^/etc/(resolv|mtab)' | sort
}

# unchanged BEFORE — prints what is different from the snapshot BEFORE.
unchanged()
{
  diff <(printf '%s\n' "$1") <(snapshot)
}

# Packages that the distro has too, but whose best version is Microsoft's.
microsoft_replacements()
{
  dpkg-query -W -f '${Package}\n' |
    grep -vE '^(dotnet|aspnetcore|netstandard)-|^packages-microsoft-prod$' |
    xargs apt-cache policy | awk '
      /^[^ ]/ { name = $1; found = 0 }
      /^  Candidate:/ { best = $2; next }
      /^ (\*\*\*|   ) [^ ]/ { found = ($1 == best || $2 == best); next }
      found && /packages.microsoft.com/ { print name }'
}

dry_run()
{
  local before
  before="$(snapshot)"
  check "dry run succeeds" ./bootstrap.sh apply --dry-run
  check "dry run changes nothing" unchanged "$before"
  check "dry run records no state" not compgen -G 'state/*.state' >/dev/null
}

container_online()
{
  podman exec "$1" wget -T 10 -qO /dev/null http://deb.debian.org/
}

first_apply_stops_at_gate()
{
  # Any local user can write this. It must not count as a login.
  sudo -u nobody logger -t sshd 'Accepted publickey for admin from 100.64.0.9 port 1 ssh2'
  # No terminal here, so nobody can answer the question.
  check "apply stops at the gate" not ./bootstrap.sh apply
  check "stage 1 is complete" test "$(state 25-filesystem)" = ok
  check "20-users waits for the admin login" test "$(state 20-users)" = awaiting_admin_validation
  check "30-security has not run" test -z "$(state 30-security)"
}

full_apply()
{
  check "apply succeeds" ./bootstrap.sh apply -y
  check "the gate used the journal" grep -q 'SSH login as admin confirmed by the journal' state/bootstrap.log
}

verify()
{
  check "the log has the output of apt" grep -q '^Setting up caddy' state/bootstrap.log
  check "doctor reports no failure" ./bootstrap.sh doctor --json
  check "doctor JSON is valid" jq -e '.summary.fail == 0' state/doctor.json
  check "admin can clone into /srv/repos" as_admin 'git clone -q --depth 1 https://github.com/octocat/Hello-World.git /srv/repos/hello'
  check "admin can create files in /srv/workspace" as_admin 'touch /srv/workspace/x'
  check "admin runs a rootless container by short name" as_admin 'podman run --rm alpine echo container-ok'
  check "root runs a container" podman run --rm docker.io/library/alpine true
  check "root's containers use the kernel's overlay" grep -q '^overlay on / ' <(podman run --rm docker.io/library/alpine mount)
  podman network create e2e >/dev/null
  podman run -q -d --name long docker.io/library/alpine sleep 7200 >/dev/null
  podman run -q -d --name long2 --network e2e docker.io/library/alpine sleep 7200 >/dev/null
  check "root's containers reach the internet" container_online long
  check "so do those in their own network" container_online long2
  if [[ -e /usr/lib/systemd/user-generators/podman-user-generator ]]; then
    check "the Quadlet example starts" as_admin 'export XDG_RUNTIME_DIR=/run/user/$(id -u); mkdir -p ~/.config/containers/systemd &&
      cp /usr/share/bootstrapd/quadlets/examples/hello.container ~/.config/containers/systemd/ &&
      systemctl --user daemon-reload && systemctl --user start hello'
    check "the Quadlet example answers" curl -fsS --retry 10 --retry-delay 1 --retry-all-errors -o /dev/null http://127.0.0.1:8080
  else
    check "no Quadlet example without Quadlets" test ! -e /usr/share/bootstrapd/quadlets/examples/hello.container
  fi
  check "admin installs npm packages without sudo" as_admin 'npm install -g --silent cowsay && cowsay ok >/dev/null'
  check "admin installs another Node.js version without sudo" as_admin 'fnm install 24 >/dev/null 2>&1 && fnm exec --using=24 node -v | grep -q "^v24"'
  check "admin creates a venv with uv" as_admin 'uv venv -q ~/venv && ~/venv/bin/python -V'
  check "admin shell starts without errors" test -z "$(sudo -iu admin bash -lic true 2>&1 | grep -vE 'job control|terminal process group')"
  check "admin zsh starts without errors" test -z "$(sudo -iu admin script -qec 'zsh -ic true' /dev/null)"
  check "T3 Code answers" curl -fsS -o /dev/null "http://127.0.0.1:3773"
  check "T3 Code runs only as agent" test "$(ps -eo user=,args= | awk '/[.]t3\/runtime/ && !/awk/ {print $1}' | sort -u)" = agent
  check "T3 Code gives its terminals a real shell" grep -qzx 'SHELL=/bin/bash' "/proc/$(pgrep -u agent -f 't3 serve' | head -n 1)/environ"
  check "T3 Code's memory is limited" test "$(cat "/sys/fs/cgroup/user.slice/user-$(id -u agent).slice/memory.max")" != max
  check "T3 Code has no way to root" not sudo -u agent -H sudo -n true
  check "agent runs claude" sudo -u agent -H claude --version
  # The refused root login just before this counts as a failure.
  check "fail2ban sees failed logins" test "$(fail2ban-client status sshd | sed -n 's/.*Total failed:[[:space:]]*//p')" -ge 1
  fail2ban-client set sshd banip 192.0.2.7 >/dev/null
  sleep 2
  check "fail2ban bans reach the firewall" grep -q 192.0.2.7 <(
    nft list ruleset 2>/dev/null
    iptables-save 2>/dev/null
  )
  fail2ban-client set sshd unbanip 192.0.2.7 >/dev/null
  check "deploy may restart services" deploy_may systemctl restart caddy
  check "deploy may pull images" deploy_may podman pull docker.io/library/alpine:latest
  check "deploy may not pass options" not deploy_may systemctl restart --root=/tmp caddy
  check "deploy may not reboot the server" not deploy_may systemctl restart reboot.target
  check "nor through a service" not deploy_may systemctl restart systemd-reboot.service
  check "deploy may not run containers as root" not deploy_may systemctl restart podman-kube@-home-deploy-x.yaml
  check "deploy may not stop services" not deploy_may systemctl stop caddy
  check "caddy answers locally" curl -fsS -o /dev/null http://127.0.0.1
  check "Microsoft's repository replaces no distro package" test -z "$(microsoft_replacements)"
  check "automatic updates cover the added repositories" test \
    "$(unattended-upgrade --dry-run --debug 2>&1 | grep -i 'allowed origins' | grep -oE 'origin=(Tailscale|microsoft-\*)' | sort -u | wc -l)" = 2
  check "no failed units" test -z "$(systemctl --failed --plain --no-legend | grep -v cloud-init)"
}

# check_repair MODULE — what the caller weakened is noticed and put right.
check_repair()
{
  check "validate notices it" grep -q "^NEED  $1" <(./bootstrap.sh validate)
  check "apply repairs it" ./bootstrap.sh apply -y --only "$1"
  check "nothing is left to repair" grep -q "^OK    $1" <(./bootstrap.sh validate)
}

# agent and deploy may be compromised: neither must be able to use root's or
# admin's next command.
accounts_cannot_reach_root()
{
  local victim=/etc/bootstrapd-victim
  mkdir "$victim"
  sudo -u agent sh -c 'rmdir /srv/agent/cache && ln -s "$1" /srv/agent/cache' sh "$victim"
  check "apply refuses a symlink made by agent" not ./bootstrap.sh apply -y --only 25-filesystem
  check "the target keeps its owner and mode" test "$(stat -c '%U:%G %a' "$victim")" = 'root:root 755'
  sudo -u agent rm /srv/agent/cache
  check "apply repairs the directory" ./bootstrap.sh apply -y --only 25-filesystem
  check "agent owns its cache again" test "$(stat -c '%U:%G %a' /srv/agent/cache)" = 'agent:agent 750'
  rmdir "$victim"

  check "agent cannot look into admin's home" not sudo -u agent ls /home/admin
  chmod 0755 /home/admin
  check "doctor notices an open home" grep -q "^FAIL  admin's home is closed" <(./bootstrap.sh doctor)
  check_repair 20-users
  check "admin's home is closed again" not sudo -u agent ls /home/admin
  check "deploy reads admin's repositories" sudo -u deploy -H git -C /srv/repos/hello log -1 --format=%h
  check "deploy cannot add or replace a repository" not sudo -u deploy sh -c 'mv /srv/repos/hello /srv/repos/x || touch /srv/repos/x'
  # A repository can name a command that `git status` runs.
  sudo -u agent -H sh -euc '
    git init -q /tmp/trap
    printf "#!/bin/sh\nid >/tmp/trapped\n" >/tmp/trap/run
    chmod 0755 /tmp/trap/run
    git -C /tmp/trap config core.fsmonitor /tmp/trap/run'
  as_admin 'git -C /tmp/trap status' >/dev/null 2>&1 || true
  check "admin's git runs nothing from agent's repository" test ! -e /tmp/trapped
  rm -r /tmp/trap
}

second_apply_is_noop()
{
  local out before
  before="$(snapshot)"
  out="$(./bootstrap.sh apply -y)"
  # Tailscale stays pending: the test has no tailnet to join.
  check "second apply finds nothing to do" test -z "$(grep -E ' done$' <<<"$out" | grep -v 28-tailscale)"
  check "second apply changes nothing" unchanged "$before"
  check "forced apply succeeds" ./bootstrap.sh apply -y --force
  check "forced apply changes nothing" unchanged "$before"
  check "running containers keep their network" container_online long
  check "so do those in their own network" container_online long2
  podman rm -f -t 0 long long2 >/dev/null
  podman network rm e2e >/dev/null
  check "admin still reads .bashrc" as_admin 'cat ~/.bashrc >/dev/null'
}

weakened_settings_are_repaired()
{
  echo "- the firewall lets everything in"
  ufw default allow incoming >/dev/null
  check "doctor notices it" grep -q '^FAIL  firewall blocks everything else' <(./bootstrap.sh doctor)
  check_repair 30-security
  check "the firewall blocks again" grep -q '^:INPUT DROP\|^-P INPUT DROP' <(
    iptables-save
    iptables -S INPUT
  )
  echo "- the audit log is off"
  systemctl disable -q auditd
  systemctl kill auditd
  sleep 2
  check_repair 30-security
  check "the audit log is on" systemctl is-active -q auditd
  echo "- Fail2Ban allows more attempts"
  sed -i 's/^maxretry.*/maxretry = 5000/' /etc/fail2ban/jail.d/bootstrapd.conf
  check_repair 30-security
  check "Fail2Ban uses the limit" test "$(fail2ban-client get sshd maxretry)" = 5
  echo "- the kernel shows pointers"
  sysctl -qw kernel.kptr_restrict=0
  check_repair 30-security
  echo "- automatic updates have no schedule"
  rm /etc/apt/apt.conf.d/20auto-upgrades
  check "doctor notices it" grep -q '^FAIL  automatic updates enabled' <(./bootstrap.sh doctor)
  check_repair 10-base
}

new_versions_are_installed()
{
  # As if this server had been set up with an older bootstrapd.
  echo old >state/yq.release
  printf '#!/bin/sh\necho old\n' >/usr/local/bin/yq
  check "validate reports an outdated tool" grep -q '^NEED  55-shell' <(./bootstrap.sh validate)
  check "apply updates it" ./bootstrap.sh apply -y --only 55-shell
  check "the tool is the pinned version" grep -q mikefarah <(yq --version)
  npm install --global --prefix /usr/local --silent bun@1.2.0 </dev/null
  check "Bun is old now" test "$(bun --version)" = 1.2.0
  check "apply --upgrade succeeds" ./bootstrap.sh apply -y --upgrade
  check "Bun is upgraded" not test "$(bun --version)" = 1.2.0
}

deploy_ssh_on()
{
  sed -i 's/^DEPLOY_SSH_ENABLED=.*/DEPLOY_SSH_ENABLED=true/' bootstrap.conf
  check "DEPLOY_SSH_ENABLED=true applies" ./bootstrap.sh apply -y
}

deploy_ssh_off()
{
  sed -i 's/^DEPLOY_SSH_ENABLED=.*/DEPLOY_SSH_ENABLED=false/' bootstrap.conf
  check "DEPLOY_SSH_ENABLED=false applies" ./bootstrap.sh apply -y
  check "deploy has no keys any more" test "$(grep -c '^ssh-' /home/deploy/.ssh/authorized_keys)" = 0
  # Even with a key, for example one that agent installed for itself.
  install -d -m 0700 -o agent -g agent /srv/agent/.ssh
  install -m 0600 -o agent -g agent ~admin/.ssh/authorized_keys /srv/agent/.ssh/authorized_keys
  # The refused logins of this test would get its own address banned.
  printf '[sshd]\nignoreip = 127.0.0.1/8 ::1 %s\n' "${SSH_CLIENT%% *}" >/etc/fail2ban/jail.d/zz-e2e.local
  fail2ban-client reload >/dev/null
}

services_off()
{
  sed -i -E 's/^(ENABLE_(CADDY|T3CODE|FAIL2BAN|AUTO_UPDATES))=.*/\1=false/' bootstrap.conf
  check "switching services off applies" ./bootstrap.sh apply -y
  check "caddy is off" not systemctl is-active -q caddy
  check "fail2ban is off" not systemctl is-active -q fail2ban
  check "T3 Code is off" not pgrep -f '[.]t3/runtime'
  check "T3 Code itself stays" test -x /srv/agent/.local/bin/t3
  check "automatic updates are off" grep -q 'Unattended-Upgrade "0"' <(apt-config dump APT::Periodic)
}

services_on()
{
  sed -i -E 's/^(ENABLE_(CADDY|T3CODE|FAIL2BAN|AUTO_UPDATES))=.*/\1=true/' bootstrap.conf
  check "switching them on again applies" ./bootstrap.sh apply -y
  check "caddy is on again" curl -fsS -o /dev/null http://127.0.0.1
  check "fail2ban is on again" fail2ban-client status sshd
  check "T3 Code is on again" curl -fsS -o /dev/null http://127.0.0.1:3773
  check "automatic updates are on again" grep -q 'Unattended-Upgrade "1"' <(apt-config dump APT::Periodic)
}

rename_admin()
{
  sed -i 's/^ADMIN_USER=.*/ADMIN_USER=ops/' bootstrap.conf
  check "apply with a new admin user waits for their login" not ./bootstrap.sh apply
  check "the old admin keeps sudo until then" as_admin 'sudo -n true'
}

admin_renamed()
{
  check "apply continues once the new admin has logged in" ./bootstrap.sh apply -y
  check "the old admin has no sudo any more" not sudo -u admin sudo -n true
  sed -i 's/^ADMIN_USER=.*/ADMIN_USER=admin/' bootstrap.conf
  check "renaming back succeeds" ./bootstrap.sh apply -y
  check "admin has sudo again" as_admin 'sudo -n true'
  check "the interim admin has none" not sudo -u ops sudo -n true
}

rename_service_users()
{
  sed -i 's/^DEPLOY_USER=.*/DEPLOY_USER=ci/; s/^AGENT_USER=.*/AGENT_USER=bot/; s/^DEPLOY_SSH_ENABLED=.*/DEPLOY_SSH_ENABLED=true/' bootstrap.conf
  check "apply with new names for deploy and agent" ./bootstrap.sh apply -y
  check "nothing runs as the old agent user" not pgrep -u agent
  check "the old deploy user's open session has ended" not pgrep -u deploy
  check "T3 Code runs only as the new one" test "$(ps -eo user=,args= | awk '/[.]t3\/runtime/ && !/awk/ {print $1}' | sort -u)" = bot
  check "T3 Code answers on its old port" curl -fsS -o /dev/null http://127.0.0.1:3773
  check "nothing in agent's home belongs to the old user" test -z "$(find /srv/agent /srv/models -user agent)"
  check "the old deploy user has no sudo" not deploy_may systemctl restart caddy
  check "doctor passes with the new names" ./bootstrap.sh doctor
}

service_users_renamed()
{
  sed -i 's/^DEPLOY_USER=.*/DEPLOY_USER=deploy/; s/^AGENT_USER=.*/AGENT_USER=agent/; s/^DEPLOY_SSH_ENABLED=.*/DEPLOY_SSH_ENABLED=false/' bootstrap.conf
  check "renaming them back succeeds" ./bootstrap.sh apply -y
  check "T3 Code runs as agent again" test "$(ps -eo user=,args= | awk '/[.]t3\/runtime/ && !/awk/ {print $1}' | sort -u)" = agent
}

move_ssh_port()
{
  sed -i 's/^SSH_PORT=.*/SSH_PORT=2222/; s/^HOSTNAME=.*/HOSTNAME=moved/' bootstrap.conf
  check "apply moves SSH to port 2222" ./bootstrap.sh apply -y
  check "sshd listens on 2222 only" test "$(sshd -T | grep -c '^port ')$(sshd -T | awk '/^port /{print $2}')" = 12222
  check "firewall no longer allows port 22" not grep -qE '^22/tcp' <(ufw status)
  check "hostname changed" test "$(hostnamectl --static)" = moved
}

after_reboot()
{
  local i
  for ((i = 0; i < 60; i++)); do
    [[ "$(systemctl is-system-running)" =~ running|degraded ]] && break
    sleep 1
  done
  check "doctor passes after a reboot" ./bootstrap.sh doctor
  check "T3 Code starts again after a reboot" curl -fsS --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null "http://127.0.0.1:3773"
  check "no restart is pending after a reboot" grep -q '^OK    no restart pending' <(./bootstrap.sh doctor)
  touch /run/reboot-required
  check "doctor reports a pending restart" grep -q '^WARN  no restart pending' <(./bootstrap.sh doctor)
  rm /run/reboot-required
  check "everything is still as configured after a reboot" test -z "$(./bootstrap.sh validate | grep NEED | grep -v 28-tailscale)"
  check "no failed units after a reboot" test -z "$(systemctl --failed --plain --no-legend | grep -v cloud-init)"
}

# reaches_ssh NAMESPACE ADDRESS — tries to connect to SSH from a namespace.
reaches_ssh()
{
  ip netns exec "$1" timeout 3 bash -c "exec 3<>/dev/tcp/$2/2222" 2>/dev/null
}

# No tailnet here, so a virtual link into a network namespace plays tailscale0
# and a second one plays the internet. UFW filters real connections on both.
ssh_over_tailscale_only()
{
  local fake=/usr/local/bin/tailscale key
  systemctl stop tailscaled
  ip link delete tailscale0 2>/dev/null || true
  ip netns add tailnet
  ip netns add internet
  ip link add tailscale0 type veth peer name peer0 netns tailnet
  ip link add wan0 type veth peer name peer0 netns internet
  ip address add 100.64.0.1/24 dev tailscale0
  ip address add 192.0.2.1/24 dev wan0
  ip link set tailscale0 up
  ip link set wan0 up
  ip -n tailnet address add 100.64.0.2/24 dev peer0
  ip -n internet address add 192.0.2.2/24 dev peer0
  ip -n tailnet link set peer0 up
  ip -n internet link set peer0 up
  printf '#!/bin/sh\n[ "$1" != ip ] || echo 100.64.0.1\n' >"$fake"
  chmod 0755 "$fake"
  sed -i 's/^SSH_ACCESS=.*/SSH_ACCESS=tailscale/' bootstrap.conf

  apply_ssh_access()
  {
    BOOTSTRAP_LIB="$PWD/lib" BOOTSTRAP_STATE="$PWD/state" BOOTSTRAP_CONFIG="$PWD/bootstrap.conf" \
      bash -Eeuo pipefail -c '. lib/load.sh; bootstrap_config_load; BOOTSTRAP_NON_INTERACTIVE=1; ensure_ssh_access'
  }
  check "SSH is reachable from everywhere before" reaches_ssh internet 192.0.2.1
  check "SSH_ACCESS=tailscale without a tailnet login succeeds" apply_ssh_access
  check "SSH stays public without a tailnet login" reaches_ssh internet 192.0.2.1

  key="$(mktemp)"
  ssh-keygen -q -t ed25519 -N '' -f "$key" <<<y >/dev/null
  cp -p ~admin/.ssh/authorized_keys "$key.saved"
  cat "$key.pub" >>~admin/.ssh/authorized_keys
  check "admin logs in over the tailnet" ip netns exec tailnet ssh -i "$key" -p 2222 \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR admin@100.64.0.1 true
  cp -p "$key.saved" ~admin/.ssh/authorized_keys
  check "SSH_ACCESS=tailscale succeeds" apply_ssh_access
  check "SSH is closed to the internet" not reaches_ssh internet 192.0.2.1
  check "SSH is open to the tailnet" reaches_ssh tailnet 100.64.0.1

  sed -i 's/^SSH_ACCESS=.*/SSH_ACCESS=public/' bootstrap.conf
  check "SSH_ACCESS=public succeeds" apply_ssh_access
  check "SSH is open to the internet again" reaches_ssh internet 192.0.2.1
  rm -f -- "$fake" "$key" "$key.pub" "$key.saved"
  ip link delete tailscale0
  ip link delete wan0
  ip netns delete tailnet
  ip netns delete internet
  systemctl start tailscaled
}

rollback_dry_run()
{
  local before
  before="$(snapshot)"
  check "rollback dry run succeeds" ./bootstrap.sh rollback --dry-run
  check "rollback dry run changes nothing" unchanged "$before"
  check "rollback dry run keeps the state" test "$(state 20-users)" = admin_validated
}

rollback_t3code()
{
  check "rollback 50-dev succeeds" ./bootstrap.sh rollback 50-dev
  check "T3 Code is gone" test ! -e /srv/agent/.local/bin/t3
  check "T3 Code no longer runs" not pgrep -f '[.]t3/runtime'
  check "T3 Code keeps its projects" test -d /srv/agent/.t3/userdata
}

rollback_security()
{
  check "rollback 30-security succeeds" ./bootstrap.sh rollback 30-security
  check "hardening drop-in is gone" test ! -e /etc/ssh/sshd_config.d/00-bootstrapd.conf
  check "other modules keep their state" test "$(state 40-podman)" = ok
}

rollback_everything()
{
  # Something that deploy still runs must not keep the account alive.
  systemd-run -q --uid=deploy --unit=busy-deploy sleep 600
  check "full rollback succeeds" ./bootstrap.sh rollback
  check "deploy and agent are gone" test -z "$(getent passwd deploy agent ci bot)"
  check "bootstrapd remembers no accounts" test ! -e state/service-accounts
  check "nothing is left to roll back" test ! -e state/rollback.tsv
  check "admin keeps sudo" as_admin 'sudo -n true'
  check "firewall is off again" grep -q inactive <(ufw status)
}

"$1"
