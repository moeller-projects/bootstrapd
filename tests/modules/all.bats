#!/usr/bin/env bats
# tests/modules/all.bats — properties every shipped module must have, and the
# logic inside modules that can be checked without a machine to configure.
# Real installs are covered by pipelines/e2e.sh.

load ../test_helper

setup()
{
  setup_sandbox "$(cd "$BATS_TEST_DIRNAME/../../modules" && pwd)"
  runner_plan
}

teardown()
{
  teardown_sandbox
}

@test "every module defines the full API" {
  runner_validate_module_api
}

@test "config keys declared by modules exist" {
  local id key fn known=" ${_BOOTSTRAP_DEFAULTS[*]%%=*} "
  for id in "${RUNNER_ORDER[@]}"; do
    fn="$(_module_function_name "$id" config_keys)"
    for key in $("$fn"); do
      [[ "$known" == *" $key "* ]] || { echo "$id: unknown key $key" >&2; return 1; }
    done
  done
}

@test "every config key is read somewhere" {
  local key
  for key in "${_BOOTSTRAP_DEFAULTS[@]%%=*}"; do
    grep -rqE "\\$\{?$key\b|config_bool $key|^$key |[ :]$key:" "$REPO/modules" "$REPO/lib/firewall.sh" "$REPO/lib/users.sh" ||
      { echo "unused key: $key" >&2; return 1; }
  done
}

@test "modules declare the config keys they read" {
  local id key keys
  for id in "${RUNNER_ORDER[@]}"; do
    keys=" $("$(_module_function_name "$id" config_keys)") "
    while read -r key; do
      # The auth key is left out on purpose: see bootstrap_config_checksum.
      [[ "$key" == TAILSCALE_AUTH_KEY || "$keys" == *" $key "* ]] ||
        { echo "$id reads $key but does not declare it" >&2; return 1; }
    done < <(grep -oE '\$\{?[A-Z][A-Z_]+|config_bool [A-Z_]+' "$BOOTSTRAP_MODULES/$id.sh" | grep -oE '[A-Z][A-Z_]+$' | sort -u |
      grep -xF -f <(printf '%s\n' "${_BOOTSTRAP_DEFAULTS[@]%%=*}"))
  done
}

@test "the example config loads without warnings and lists every key" {
  local key
  cp "$REPO/examples/bootstrap.conf.example" "$BOOTSTRAP_CONFIG"
  [[ -z "$(bootstrap_config_load 2>&1)" ]]
  for key in "${_BOOTSTRAP_DEFAULTS[@]%%=*}"; do
    grep -qE "^#? ?$key=" "$BOOTSTRAP_CONFIG" || { echo "missing in example: $key" >&2; return 1; }
    grep -qF "\`$key\`" "$REPO/CONFIGURATION.md" || { echo "missing in CONFIGURATION.md: $key" >&2; return 1; }
  done
}

@test "SSH is hardened before Tailscale can hold up the run" {
  local order=" ${RUNNER_ORDER[*]} "
  [[ "$order" == *" 20-users "*" 30-security "*" 28-tailscale "* ]]
}

@test "optional modules are satisfied when disabled" {
  local id
  ENABLE_TAILSCALE=false ENABLE_PIGEONS=false ENABLE_PODMAN=false ENABLE_CADDY=false ENABLE_MONITORING=false
  for id in 28-tailscale 29-pigeons 40-podman 65-caddy 70-monitoring; do
    "$(_module_function_name "$id" check)"
    "$(_module_function_name "$id" install)"
    "$(_module_function_name "$id" validate)"
  done
}

@test "a switch turned off stops the service only if bootstrapd started it" {
  local running="" calls=""
  caddy() { :; }
  svc_active() { [[ "$running" == *"$1"* ]]; }
  svc_enabled() { svc_active "$1"; }
  ensure_package() { running+=" $1"; }
  ensure_service_enabled() { :; }
  ensure_service_running() { :; }
  systemctl() { calls+="$* "; running=""; }
  ENABLE_CADDY=true
  mod_65_caddy_install
  ENABLE_CADDY=false
  refute mod_65_caddy_check
  mod_65_caddy_install
  [[ "$calls" == "disable --now caddy " ]]
  mod_65_caddy_check
  mod_65_caddy_install
  [[ "$calls" == "disable --now caddy " ]]
  # Now it was there before.
  running=caddy
  ENABLE_CADDY=true
  mod_65_caddy_install
  mod_65_caddy_check
  ENABLE_CADDY=false
  mod_65_caddy_check
  mod_65_caddy_install
  [[ "$running" == caddy* ]]
}

@test "a failed apply starts a switched-off service again" {
  local running="caddy"
  svc_active() { [[ "$running" == *"$1"* ]]; }
  svc_enabled() { svc_active "$1"; }
  systemctl() {
    case "$1" in
      disable) running="" ;;
      start) running="$3" ;;
    esac
  }
  svc_mark caddy
  svc_release_unit caddy
  [[ -z "$running" ]]
  refute svc_claimed caddy
  replay_rollback
  [[ "$running" == "caddy" ]]
  svc_claimed caddy
}

@test "rolling back a module forgets which services it started" {
  svc_claim caddy
  replay_rollback
  refute svc_claimed caddy
}

@test "ENABLE_CADDY notices a stopped Caddy" {
  ENABLE_CADDY=true
  caddy() { :; }
  svc_enabled() { :; }
  svc_active() { return 1; }
  refute mod_65_caddy_check
}

@test "10-base: automatic updates can be switched off again" {
  AUTO_UPGRADES_FILE="$TEST_TMPDIR/20auto-upgrades"
  ENABLE_AUTO_UPDATES=false
  refute _auto_upgrades_left_on
  _auto_upgrades_conf 1 >"$AUTO_UPGRADES_FILE"
  _auto_upgrades_left_on
  _auto_upgrades_conf 0 >"$AUTO_UPGRADES_FILE"
  refute _auto_upgrades_left_on
  _auto_upgrades_conf 1 >"$AUTO_UPGRADES_FILE"
  ENABLE_AUTO_UPDATES=true
  refute _auto_upgrades_left_on
}

@test "10-base: missing or changed update settings count as drift" {
  AUTO_UPGRADES_FILE="$TEST_TMPDIR/20" AUTO_UPGRADES_ORIGINS="$TEST_TMPDIR/52"
  svc_enabled() { :; }
  refute _auto_upgrades_on
  _auto_upgrades_conf 1 >"$AUTO_UPGRADES_FILE"
  _auto_upgrades_origins >"$AUTO_UPGRADES_ORIGINS"
  _auto_upgrades_on
  _auto_upgrades_conf 0 >"$AUTO_UPGRADES_FILE"
  refute _auto_upgrades_on
}

@test "a former deploy or agent user stays closed" {
  local linger=" agent " session=" deploy " ended=""
  user_exists() { [[ "$1" != gone ]]; }
  user_home() { echo "$TEST_TMPDIR/$1"; }
  id() { echo "$3"; }
  loginctl() {
    case "$1" in
      show-user)
        [[ "$linger$session" == *" $2 "* ]] || return 1
        case "${4:-}" in
          Linger) [[ "$linger" != *" $2 "* ]] || echo yes ;;
          State) [[ "$session" == *" $2 "* ]] && echo active || echo lingering ;;
        esac ;;
      disable-linger) linger="${linger/ $2 / }" ;;
      enable-linger) linger+="$2 " ;;
      terminate-user) ended+="$2 "; session="${session/ $2 / }" ;;
    esac
  }
  mkdir -p "$TEST_TMPDIR/deploy/.ssh"
  printf 'mine\n# BEGIN bootstrapd\nkey\n# END bootstrapd\n' >"$TEST_TMPDIR/deploy/.ssh/authorized_keys"
  service_account_remember deploy
  service_account_remember agent
  service_account_remember gone
  [[ -z "$(former_service_accounts)" ]]
  DEPLOY_USER=ci AGENT_USER=bot
  [[ "$(former_service_accounts)" == $'deploy\nagent' ]]
  _sshd_dropin | grep -qx 'DenyUsers bot ci deploy agent'
  refute _doctor_no_open_accounts
  # The keys go, but the operator skips ending the session: still open.
  BOOTSTRAP_INTERACTIVE=1 BOOTSTRAP_NON_INTERACTIVE=0 BOOTSTRAP_ACTION_INPUT=9
  exec 9<<<$'y\ns'
  service_account_close deploy >/dev/null
  exec 9<&-
  BOOTSTRAP_INTERACTIVE=0 BOOTSTRAP_NON_INTERACTIVE=1
  refute ssh_has_managed_keys deploy
  service_account_open deploy
  [[ -z "$ended" ]]
  service_account_close deploy
  service_account_close agent
  service_account_close agent
  [[ "$ended" == "deploy agent " ]]
  _doctor_no_open_accounts
  [[ "$(cat "$TEST_TMPDIR/deploy/.ssh/authorized_keys")" == mine ]]
  replay_rollback
  [[ "$linger" == *" agent "* && ! -e "$BOOTSTRAP_STATE/service-accounts" ]]
}

@test "a new agent user gets the files of the former one, and back on rollback" {
  local calls=""
  SRV_ROOT="$TEST_TMPDIR/srv" AGENT_USER=bot
  mkdir -p "$SRV_ROOT/agent" "$SRV_ROOT/models"
  find() { [[ "$1" != */agent ]] || echo "$1/file"; }
  user_exists() { :; }
  id() { echo "$3"; }
  chown() { calls+="$2 $3 $5;"; }
  _hand_over_agent_files agent
  replay_rollback
  [[ "$calls" == "--from=agent bot:bot $SRV_ROOT/agent;--from=bot agent:agent $SRV_ROOT/agent;" ]]
  calls=""
  _hand_over_agent_files agent
  rmdir "$SRV_ROOT/agent"
  calls=""
  replay_rollback
  [[ -z "$calls" ]]
}

@test "a firewall that lets everything in is not up to date" {
  local defaults
  ufw() { printf 'Status: active\nLogging: on (low)\nDefault: %s\n' "$defaults"; }
  defaults="deny (incoming), allow (outgoing), disabled (routed)"
  ufw_blocks_incoming
  defaults="reject (incoming), deny (outgoing), deny (routed)"
  ufw_blocks_incoming
  defaults="allow (incoming), allow (outgoing), deny (routed)"
  refute ufw_blocks_incoming
  defaults="deny (incoming), allow (outgoing), allow (routed)"
  refute ufw_blocks_incoming
}

@test "30-security notices kernel settings that were changed at runtime" {
  local weak=""
  sysctl() {
    [[ "$2" != net.ipv6.* ]] || return 1
    [[ "$2" != "$weak" ]] || { echo 0; return; }
    _sysctl_conf | awk -v key="$2" '$1 == key {print $3}'
  }
  _sysctl_effective
  weak=kernel.kptr_restrict
  refute _sysctl_effective
}

@test "50-dev: upgrades only the Node.js that bootstrapd installed" {
  local calls=""
  FNM_BIN="$TEST_TMPDIR/fnm" NODE_LINK="$TEST_TMPDIR/node"
  npm_install_global() { calls+="npm:$1 "; }
  readlink() { [[ "$1" != "$NODE_LINK" || ! -L "$1" ]] || command readlink "$1"; }
  uv() { return 1; }
  mod_50_dev_upgrade
  [[ "$calls" == "npm:bun@latest " ]]
  printf '#!/bin/sh\necho "$*" >>"%s/ran"\n' "$TEST_TMPDIR" >"$FNM_BIN"
  chmod +x "$FNM_BIN"
  mod_50_dev_upgrade
  [[ ! -e "$TEST_TMPDIR/ran" ]]
  ln -s "$FNM_ROOT/aliases/default/bin/node" "$NODE_LINK"
  mod_50_dev_upgrade
  [[ "$(cat "$TEST_TMPDIR/ran")" == "install $NODE_VERSION"$'\n'"default $NODE_VERSION" ]]
}

@test "50-dev: turning ENABLE_T3CODE off stops the service" {
  local ran=""
  user_run() { shift; case "$*" in *is-active*) return 1 ;; *) ran+="$* " ;; esac; }
  user_home() { echo /home/agent; }
  svc_claim t3code
  _install_t3code
  [[ "$ran" == *"/home/agent/.local/bin/t3 service uninstall "* ]]
  refute svc_claimed t3code
}

@test "25-filesystem parses its layout" {
  local calls=""
  user_exists() { return 1; }
  ensure_directory() { calls+="$1|$2|$3;"; }
  mod_25_filesystem_install
  [[ "$calls" == *"/srv/backups|0700|root:root;"* ]]
  [[ "$calls" == *"/srv/repos|0755|admin:admin;"* ]]
  [[ "$calls" == *"/srv/models|0750|agent:agent;"* ]]
}

@test "nothing in the shared layout is writable by deploy or agent, except agent's own" {
  local path mode owner
  while read -r path mode owner; do
    [[ "$owner" == agent:agent || "$owner" != *:@(deploy|agent) ]]
    ((8#$mode & 8#002)) && return 1
    [[ "$owner" != agent:agent || "$path" == /srv/@(agent|models)* ]]
  done < <(_srv_layout)
}

@test "45-git: admin does not trust other users' repositories, but keeps own entries" {
  user_home() { printf '%s\n' "$TEST_TMPDIR"; }
  user_run() { shift; HOME="$TEST_TMPDIR" "$@"; }
  HOME="$TEST_TMPDIR" git config --global --add safe.directory '*'
  HOME="$TEST_TMPDIR" git config --global --add safe.directory /mine
  _trust_only_own_repos admin
  _trust_only_own_repos admin
  [[ "$(HOME="$TEST_TMPDIR" git config --global --get-all safe.directory)" == "/mine" ]]
  replay_rollback
  [[ "$(HOME="$TEST_TMPDIR" git config --global --get-all safe.directory)" == $'*\n/mine' ]]
}

@test "30-security does not switch off the forwarding that containers use" {
  refute grep -E '^[^#]*(ip_forward|forwarding)' <(_sysctl_conf)
}

@test "firewall rules for forwarded traffic are added once and rolled back" {
  local FAKE_RULES="" rule="route allow in on podman+"
  ufw_has_rule() { grep -qxF "ufw $1" <<<"$FAKE_RULES"; }
  ufw() {
    # Like the real one, which rejects "delete route ...".
    case "$*" in
      "route delete "*) shift 2; FAKE_RULES="$(grep -vxF "ufw route $*" <<<"$FAKE_RULES")"$'\n' ;;
      *delete*) return 1 ;;
      *) FAKE_RULES+="ufw $*"$'\n' ;;
    esac
  }
  ensure_ufw_rule "$rule"
  ensure_ufw_rule "$rule"
  [[ "$(grep -c . <<<"$FAKE_RULES")" == 1 ]]
  replay_rollback
  refute ufw_has_rule "$rule"
}

@test "40-podman writes one entry per registry" {
  PODMAN_REGISTRIES="docker.io quay.io ghcr.io"
  _registries_conf | grep -qxF 'unqualified-search-registries = ["docker.io", "quay.io", "ghcr.io"]'
}

@test "40-podman switches to the kernel's overlay once no old layer is left" {
  PODMAN_STORAGE="$TEST_TMPDIR/storage"
  refute grep -q mount_program <(_storage_conf)
  _switch_to_kernel_overlay
  mkdir -p "$PODMAN_STORAGE"/overlay/{l,abc}
  printf true >"$PODMAN_STORAGE/overlay/.has-mount-program"
  _switch_to_kernel_overlay
  _overlay_uses_fuse
  rmdir "$PODMAN_STORAGE/overlay/abc"
  _switch_to_kernel_overlay
  refute _overlay_uses_fuse
}

@test "40-podman gives out ID ranges that are free" {
  printf 'a:100000:65536\nb:165536:65536\n' >"$TEST_TMPDIR/subuid"
  _ensure_subids "$TEST_TMPDIR/subuid" admin
  _ensure_subids "$TEST_TMPDIR/subuid" admin
  [[ "$(tail -n 1 "$TEST_TMPDIR/subuid")" == "admin:231072:65536" ]]
  [[ "$(wc -l <"$TEST_TMPDIR/subuid")" == "3" ]]
}

@test "20-users writes sudo rules that visudo accepts" {
  command -v visudo >/dev/null || skip "visudo not installed"
  local value
  for value in true false; do
    DEPLOY_SUDO_RESTRICTED=$value
    _sudoers_deploy >"$TEST_TMPDIR/sudoers"
    visudo -c -f "$TEST_TMPDIR/sudoers"
  done
  _sudoers_admin >"$TEST_TMPDIR/sudoers"
  visudo -c -f "$TEST_TMPDIR/sudoers"
}

@test "20-users: deploy may restart services, but not the system" {
  local allow deny unit
  allow="$(_sudoers_deploy | sed -n 's/.* NOPASSWD: .*systemctl //p')"
  deny="$(_sudoers_deploy | sed -n 's/.* !.*systemctl //p')"
  may() { [[ "$1" =~ $allow && ! "$1" =~ $deny ]]; }
  for unit in caddy caddy.service my-app my_app2.service; do
    may "restart $unit"
    may "reload $unit"
    refute may "stop $unit"
  done
  for unit in reboot.target systemd-reboot systemd-poweroff.service emergency rescue.service \
    debug-shell initrd-switch-root podman-kube@-home-deploy-x.yaml --root=/tmp "caddy ssh"; do
    refute may "restart $unit"
  done
}

@test "20-users keeps a confirmed login only while admin and keys are the same" {
  ensure_group() { :; }
  ensure_user() { :; }
  ensure_user_in_group() { :; }
  ensure_permission() { :; }
  _create_service_user() { :; }
  ssh_install_authorized_keys() { :; }
  sudoers_install_snippet() { :; }
  SSH_PUBLIC_KEYS="key one"
  mod_20_users_install
  [[ "$(runner_state_get 20-users status)" == "awaiting_admin_validation" ]]
  sed -i 's/^status=.*/status=admin_validated/' "$BOOTSTRAP_STATE/20-users.state"
  mod_20_users_install
  [[ "$(runner_state_get 20-users status)" == "admin_validated" ]]
  SSH_PUBLIC_KEYS="key two"
  mod_20_users_install
  [[ "$(runner_state_get 20-users status)" == "awaiting_admin_validation" ]]
}

@test "30-security: former admins lose sudo, everyone else's rules stay" {
  SUDOERS_DIR="$TEST_TMPDIR/sudoers"
  mkdir "$SUDOERS_DIR"
  local groups="old sudo" name
  id() { echo "$groups"; }
  gpasswd() { groups="old"; }
  usermod() { groups="old sudo"; }
  for name in old admin; do
    ADMIN_USER=$name _sudoers_admin >"$SUDOERS_DIR/$name"
  done
  _sudoers_deploy >"$SUDOERS_DIR/deploy"
  echo 'ops ALL=(ALL) NOPASSWD: ALL' >"$SUDOERS_DIR/ops"
  ADMIN_USER=admin
  [[ "$(former_sudo_users)" == "old" ]]
  # Whoever skips the group must be asked again next time.
  BOOTSTRAP_INTERACTIVE=1 BOOTSTRAP_NON_INTERACTIVE=0
  exec {BOOTSTRAP_ACTION_INPUT}<<<"s"
  _retire_former_sudo_users
  [[ "$(former_sudo_users)" == "old" && "$groups" == "old sudo" ]]
  BOOTSTRAP_INTERACTIVE=0
  _retire_former_sudo_users
  [[ "$(echo $(ls "$SUDOERS_DIR"))" == "admin deploy ops" && "$groups" == "old" ]]
  replay_rollback
  [[ -f "$SUDOERS_DIR/old" && "$groups" == "old sudo" ]]
}

@test "30-security: debuggers can still start programs" {
  grep -qx "kernel.yama.ptrace_scope = 1" <(_sysctl_conf)
}

@test "30-security: agent never gets SSH, deploy only if enabled" {
  grep -qx "DenyUsers agent deploy" <(_sshd_dropin)
  DEPLOY_SSH_ENABLED=true
  grep -qx "DenyUsers agent" <(_sshd_dropin)
}

@test "30-security: hardening does not limit how many keys a client may offer" {
  refute grep -qi MaxAuthTries <(_sshd_dropin)
}

@test "30-security: the sshd drop-in wins over a permissive main config" {
  command -v sshd >/dev/null || skip "sshd not installed"
  ((EUID == 0)) || skip "sshd -T needs root"
  mkdir "$TEST_TMPDIR/d"
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_TMPDIR/host"
  SSHD_DROPIN="$TEST_TMPDIR/d/00-bootstrapd.conf"
  _sshd_dropin >"$SSHD_DROPIN"
  echo 'PasswordAuthentication yes' >"$TEST_TMPDIR/d/50-cloud-init.conf"
  printf 'Include %s/*.conf\nHostKey %s\nPermitRootLogin yes\n' "$TEST_TMPDIR/d" "$TEST_TMPDIR/host" >"$TEST_TMPDIR/sshd_config"
  mkdir -p /run/sshd
  sshd_effective_config() {
    sshd -T -f "$TEST_TMPDIR/sshd_config" -C user=root,host=x,addr=192.0.2.1
  }
  sshd_hardened
  # A second port would stay open next to ours.
  echo 'Port 2200' >>"$TEST_TMPDIR/sshd_config"
  refute sshd_hardened
}

@test "SSH_ACCESS=tailscale never closes the public port before Tailscale is up" {
  local FAKE_RULES=$'ufw allow 22/tcp\n'
  ufw_has_rule() { grep -qxF "ufw $1" <<<"$FAKE_RULES"; }
  ufw() {
    case "$1" in
      --force) shift 2; FAKE_RULES="$(grep -vxF "ufw $*" <<<"$FAKE_RULES")"$'\n' ;;
      *) FAKE_RULES+="ufw $*"$'\n' ;;
    esac
  }
  SSH_ACCESS=tailscale
  tailscale_connected() { return 1; }
  ensure_ssh_access
  ufw_has_rule "allow 22/tcp"
  tailscale_connected() { return 0; }
  # Connected, but nobody has logged in that way yet.
  tailscale_login_seen() { return 1; }
  BOOTSTRAP_NON_INTERACTIVE=1
  ensure_ssh_access
  ufw_has_rule "allow 22/tcp"
  tailscale_login_seen() { return 0; }
  ensure_ssh_access
  refute ufw_has_rule "allow 22/tcp"
  ufw_has_rule "allow in on tailscale0 to any port 22 proto tcp"
  # Tailscale being down for a moment does not reopen the port.
  tailscale_connected() { return 1; }
  ensure_ssh_access
  refute ufw_has_rule "allow 22/tcp"
  # Moving the port keeps it private.
  SSH_PORT=2222
  ensure_ssh_open 22
  refute ufw_has_rule "allow 2222/tcp"
  ufw_has_rule "allow in on tailscale0 to any port 2222 proto tcp"
  SSH_PORT=22
  SSH_ACCESS=public
  ensure_ssh_access
  ufw_has_rule "allow 22/tcp"
}

@test "skipping the SSH firewall rule stops before the firewall can close SSH" {
  local FAKE_RULES=""
  ufw_has_rule() { grep -qxF "ufw $1" <<<"$FAKE_RULES"; }
  ufw() { FAKE_RULES+="ufw $*"$'\n'; }
  BOOTSTRAP_INTERACTIVE=1 BOOTSTRAP_NON_INTERACTIVE=0 BOOTSTRAP_ACTION_INPUT=9
  exec 9<<<"s"
  refute ensure_ssh_open 22
  # Neither may the private rule be skipped before the public one goes.
  FAKE_RULES=$'ufw allow 22/tcp\n'
  SSH_ACCESS=tailscale
  tailscale_connected() { return 0; }
  tailscale_login_seen() { return 0; }
  exec 9<<<"s"
  refute ensure_ssh_access
  ufw_has_rule "allow 22/tcp"
  exec 9<<<"y"
  SSH_ACCESS=public FAKE_RULES=""
  ensure_ssh_open 22
  exec 9<&-
}

@test "50-dev: T3 Code is off by default and never runs as root or admin" {
  local ran=""
  net_run_installer_as() { ran+="installer:$1 "; }
  user_run() { ran+="run:$1 "; [[ "$*" != *is-active* && "$*" != *" test "* ]]; }
  user_home() { echo "$TEST_TMPDIR/home"; }
  ensure_package() { :; }
  ensure_linger() { ran+="linger:$1 "; }
  net_port_listening() { return 1; }
  id() { echo 4242; }
  sleep() { :; }
  _install_t3code
  [[ -z "$ran" ]]
  ENABLE_T3CODE=true
  _install_t3code
  [[ "$ran" == *"linger:agent "*"installer:agent "* ]]
  [[ "$ran" != *":root"* && "$ran" != *":admin"* ]]
}

@test "50-dev: rollback uninstalls T3 Code only if bootstrapd installed it" {
  local present running="" ran=""
  net_run_installer_as() { :; }
  user_run() {
    shift
    case "$*" in
      *is-active*) [[ -n "$running" ]] ;;
      "test -x "*) [[ "$present" == *app* ]] ;;
      "test -e "*) [[ "$present" == *unit* ]] ;;
      *"uninstall"* | *" stop "*) ran+="$* " ;;
    esac
  }
  user_home() { echo /home/agent; }
  ensure_package() { :; }
  ensure_linger() { :; }
  user_run_managed() { user_run "$@"; }
  net_port_listening() { return 1; }
  id() { echo 4242; }
  sleep() { :; }
  ENABLE_T3CODE=true
  present="app unit"
  _install_t3code
  # Stopped before its port is chosen: it may have started with linger.
  [[ "$ran" == "systemctl --user stop t3code.service " ]]
  # Already stopped, for example because the account was closed.
  ran=""
  replay_rollback
  [[ -z "$ran" ]]
  _install_t3code
  ran="" running=1
  replay_rollback
  [[ "$ran" == "systemctl --user stop t3code.service " ]]
  ran="" running="" present="app"
  _install_t3code
  replay_rollback
  [[ "$ran" == "/home/agent/.local/bin/t3 service uninstall " ]]
  ran="" present=""
  _install_t3code
  present="app unit"
  replay_rollback
  [[ "$ran" == "/home/agent/.local/bin/t3 uninstall --yes " ]]
  # AGENT_USER has changed since, so this one cannot reach it any more.
  ran="" present=""
  _install_t3code
  replay_rollback
  [[ -z "$ran" ]]
}

@test "undo steps for user services start the user's systemd if it is gone" {
  local calls="" rc=0
  id() { echo 4242; }
  sleep() { [[ "$(cat "$TEST_TMPDIR/logind")" != closing ]] || : >"$TEST_TMPDIR/logind"; }
  loginctl() {
    if [[ "$1" == show-user ]]; then cat "$TEST_TMPDIR/logind"; else calls+="$1;"; fi
  }
  user_run() { calls+="run $*;"; return 3; }
  echo closing >"$TEST_TMPDIR/logind"
  user_run_managed agent tool undo || rc=$?
  [[ "$rc" == 3 && "$calls" == "enable-linger;run agent tool undo;disable-linger;" ]]
  calls=""
  echo lingering >"$TEST_TMPDIR/logind"
  user_run_managed agent tool undo || true
  [[ "$calls" == "run agent tool undo;" ]]
}

@test "50-dev: T3 Code takes the next port when 3773 is in use" {
  user_run() { shift; HOME="$TEST_TMPDIR" "$@"; }
  net_port_listening() { [[ "$1" == 3773 ]]; }
  _configure_t3code
  _configure_t3code
  [[ "$(cat "$TEST_TMPDIR/.t3/service.env")" == $'SHELL=/bin/bash\nT3CODE_PORT=3774' ]]
  [[ "$(_t3code_port)" == 3774 ]]
  echo 'T3CODE_PORT=1;id' >"$TEST_TMPDIR/.t3/service.env"
  [[ "$(_t3code_port)" == 3773 ]]
}

@test "only a recent admin login from a tailnet address counts as proof" {
  local line
  # Records of other users than root do not count.
  journalctl() { [[ " $* " != *" _UID=0 "* ]] || echo "$line"; }
  ADMIN_USER=admin
  line="Accepted publickey for admin from 100.101.2.3 port 5 ssh2"
  tailscale_login_seen
  line="Accepted publickey for admin from fd7a:115c:a1e0::1 port 5 ssh2"
  tailscale_login_seen
  for line in \
    "Accepted publickey for admin from 100.20.2.3 port 5 ssh2" \
    "Accepted publickey for admin from 203.0.113.9 port 5 ssh2" \
    "Accepted publickey for deploy from 100.101.2.3 port 5 ssh2" \
    "Invalid user Accepted publickey for admin from 100.101.2.3 port 5"; do
    refute tailscale_login_seen
  done
  # What sshd logs for: ssh 'Accepted publickey for admin from 1.2.3.4 port 5'@host
  line="Invalid user Accepted publickey for admin from 1.2.3.4 port 5 from 203.0.113.9 port 6"
  refute admin_login_seen
  line="Accepted publickey for admin from 203.0.113.9 port 5 ssh2"
  admin_login_seen
}

@test "Microsoft's repository is pinned before packages are upgraded" {
  local steps=""
  pkg_installed() { return 0; }
  MICROSOFT_PIN="$TEST_TMPDIR/pin"
  refute microsoft_repo_pinned
  refute mod_10_base_check
  pkg_update_index() { steps+="update "; }
  pkg_upgrade() { [[ -f "$MICROSOFT_PIN" ]] && steps+="upgrade-pinned "; return 9; }
  mod_10_base_install || true
  [[ "$steps" == "update upgrade-pinned "* ]]
  microsoft_repo_pinned
}

@test "50-dev: Ubuntu's own .NET packages are preferred over Microsoft's" {
  local installed=""
  _dotnet_sdk_installed() { return 1; }
  pkg_available() { return 0; }
  _install_microsoft_repo() { echo "must not be used" >&2; return 1; }
  ensure_package() { installed="$1"; }
  _install_dotnet
  [[ "$installed" == "dotnet-sdk-10.0" ]]
}

@test "60-ai upgrades only the tools that are enabled" {
  local upgraded=""
  npm_install_global() { upgraded="$*"; }
  ENABLE_OPENCLAW=false ENABLE_PI=false ENABLE_CODEX=true ENABLE_CLAUDE=true
  mod_60_ai_upgrade
  [[ "$upgraded" == "@openai/codex@latest @anthropic-ai/claude-code@latest" ]]
}

@test "50-dev: an npm prefix chosen by the admin is kept" {
  user_exists() { return 0; }
  user_home() { printf '%s\n' "$TEST_TMPDIR"; }
  echo 'prefix=/elsewhere' >"$TEST_TMPDIR/.npmrc"
  _configure_admin_npm
  [[ "$(cat "$TEST_TMPDIR/.npmrc")" == "prefix=/elsewhere" ]]
}
