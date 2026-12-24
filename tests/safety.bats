#!/usr/bin/env bats
# tests/safety.bats — the guarantees that keep an operator from being locked
# out. Everything runs through runner_run_all, because calling modules directly
# hides how the runner treats their input, errors, and records.

load test_helper

setup()
{
  setup_sandbox
  runner_preflight() { :; }
}

teardown()
{
  exec 9<&- 2>/dev/null || true
  teardown_sandbox
}

installed()
{
  tr '\n' ' ' <"$TEST_TMPDIR/installed" 2>/dev/null || true
}

# Modules 20-users (waiting for the login) and 30-security (stage 2).
make_gate_modules()
{
  make_module 20-users "" 1 <<'EOM'
mod_20_users_install() { runner_record_state 20-users awaiting_admin_validation; }
EOM
  make_module 25-files 20-users </dev/null
  make_module 30-security 20-users 2 </dev/null
  admin_access_check() { :; }
  admin_login_seen() { return 1; }
}

@test "T3 Code without a coding agent gives a warning" {
  ENABLE_T3CODE=true ENABLE_CLAUDE=false ENABLE_CODEX=false ENABLE_PI=false
  [[ "$(bootstrap_config_validate 2>&1)" == *"no coding agent"* ]]
  ENABLE_CLAUDE=true
  [[ "$(bootstrap_config_validate 2>&1)" != *"no coding agent"* ]]
}

@test "a module that reads stdin does not swallow the next module" {
  make_module 10-a <<'EOM'
mod_10_a_install() { cat >/dev/null; }
EOM
  make_module 20-b 10-a </dev/null
  make_module 30-c 20-b </dev/null
  runner_run_all </dev/null
  [[ "$(installed)" == "20-b 30-c " ]]
}

@test "a failing command in the middle of install fails the module" {
  make_module 10-a <<'EOM'
mod_10_a_install() { false; echo "still running" >"$BOOTSTRAP_ROOT/continued"; }
EOM
  make_module 20-b 10-a </dev/null
  refute runner_run_all
  [[ ! -e "$TEST_TMPDIR/continued" ]]
  [[ -z "$(installed)" ]]
  [[ "$(runner_state_get 10-a status)" == "failed" ]]
}

@test "a failing command inside a helper function fails the module" {
  make_module 10-a <<'EOM'
_helper() { ls /does/not/exist; echo "still running" >"$BOOTSTRAP_ROOT/continued"; }
mod_10_a_install() { _helper; }
EOM
  refute runner_run_all
  [[ ! -e "$TEST_TMPDIR/continued" ]]
}

@test "die inside a module still rolls its changes back" {
  printf 'original\n' >"$TEST_TMPDIR/conf"
  make_module 10-a <<'EOM'
mod_10_a_install() { ensure_file "$BOOTSTRAP_ROOT/conf" "changed"; die "stop"; }
EOM
  refute runner_run_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
}

@test "the gate stops without a terminal and keeps stage 2 from running" {
  make_gate_modules
  BOOTSTRAP_NON_INTERACTIVE=0
  bootstrap_prompt_read() { return 1; }
  refute runner_run_all
  [[ "$(installed)" == "25-files " ]]
  [[ "$(runner_state_get 20-users status)" == "awaiting_admin_validation" ]]
}

@test "the gate really waits for the operator's answer" {
  make_gate_modules
  BOOTSTRAP_NON_INTERACTIVE=0
  exec 9<<<$'no'
  BOOTSTRAP_ACTION_INPUT=9
  refute runner_run_all
  [[ "$(installed)" == "25-files " ]]
}

@test "the gate asks twice when the journal shows no login" {
  make_gate_modules
  BOOTSTRAP_NON_INTERACTIVE=0
  exec 9<<<$'yes'
  BOOTSTRAP_ACTION_INPUT=9
  refute runner_run_all
  exec 9<<<$'yes\nyes'
  runner_run_all
  [[ "$(installed)" == "25-files 30-security " ]]
  [[ "$(runner_state_get 20-users status)" == "admin_validated" ]]
}

@test "a login in the journal passes the gate without a question" {
  make_gate_modules
  BOOTSTRAP_NON_INTERACTIVE=0
  admin_login_seen() { return 0; }
  bootstrap_prompt_read() { echo "must not ask" >&2; exit 1; }
  runner_run_all
  [[ "$(installed)" == "25-files 30-security " ]]
}

@test "--non-interactive and --force do not skip the automatic checks" {
  make_gate_modules
  admin_access_check() { return 1; }
  BOOTSTRAP_FORCE=1
  refute runner_run_all
  [[ "$(installed)" == "25-files " ]]
}

@test "the example's placeholder key is rejected before any change" {
  make_module 10-a </dev/null
  cp "$REPO/examples/bootstrap.conf.example" "$BOOTSTRAP_CONFIG"
  run runner_run_all
  [[ "$status" -ne 0 && "$output" == *"not a valid key"* ]]
  [[ -z "$(installed)" ]]
}

@test "the admin check understands sshd's user and group lists" {
  id() { echo "admin sudo"; }
  admits() { _sshd_lists_admit admin <<<"$1"; }
  admits $'port 22'
  admits $'allowusers deploy\nallowusers admin'
  admits $'allowusers adm*'
  admits $'allowusers admin@192.0.2.*'
  admits $'denyusers agent\ndenyusers deploy'
  admits $'allowgroups ssh\nallowgroups sudo'
  refute admits $'allowusers deploy'
  refute admits $'allowusers admin2'
  refute admits $'denyusers a*'
  refute admits $'allowgroups ssh'
  refute admits $'denygroups sudo'
  refute admits $'allowusers admin\nallowgroups ssh'
}

@test "ssh_user_keycount counts only keys that sshd accepts" {
  mkdir -p "$TEST_TMPDIR/home/.ssh"
  user_home() { printf '%s\n' "$TEST_TMPDIR/home"; }
  ssh-keygen -q -t ed25519 -N '' -f "$TEST_TMPDIR/key"
  {
    echo "# comment"
    echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExamplek7XQ7ZQx fake"
    cat "$TEST_TMPDIR/key.pub"
  } >"$TEST_TMPDIR/home/.ssh/authorized_keys"
  [[ "$(ssh_user_keycount admin)" == "1" ]]
}

@test "installing keys keeps keys that were added by hand" {
  local me
  me="$(id -un)"
  mkdir -p "$TEST_TMPDIR/home/.ssh"
  user_home() { printf '%s\n' "$TEST_TMPDIR/home"; }
  printf 'ssh-ed25519 AAAA manual\nssh-ed25519 BBBB old\n' >"$TEST_TMPDIR/home/.ssh/authorized_keys"
  ssh_install_authorized_keys "$me" "ssh-ed25519 BBBB old" "ssh-ed25519 CCCC new"
  ssh_install_authorized_keys "$me" "ssh-ed25519 CCCC new"
  [[ "$(grep -v '^#' "$TEST_TMPDIR/home/.ssh/authorized_keys")" == $'ssh-ed25519 AAAA manual\nssh-ed25519 CCCC new' ]]
  ssh_remove_authorized_keys "$me"
  ssh_remove_authorized_keys "$me"
  [[ "$(cat "$TEST_TMPDIR/home/.ssh/authorized_keys")" == "ssh-ed25519 AAAA manual" ]]
}

# --- paths that unprivileged users control ---

# A directory that belongs to nobody, in a place nobody can reach, and a
# directory of root's next to it.
make_untrusted_home()
{
  ((EUID == 0)) || skip "needs root"
  chmod 0755 "$TEST_TMPDIR"
  mkdir -m 0750 "$TEST_TMPDIR/home"
  chown nobody:nogroup "$TEST_TMPDIR/home"
  mkdir -m 0700 "$TEST_TMPDIR/secret"
  echo secret >"$TEST_TMPDIR/secret/file"
}

@test "root does not follow a symlink that an unprivileged user made" {
  make_untrusted_home
  local home="$TEST_TMPDIR/home" secret="$TEST_TMPDIR/secret"
  user_run nobody ln -s "$secret" "$home/cache"
  refute ensure_directory "$home/cache" 0750 nobody:nogroup
  refute ensure_permission "$home/cache" 0750 nobody:nogroup
  refute ensure_file "$home/cache/new" x 0600 nobody:nogroup
  user_run nobody ln -s "$secret/file" "$home/link"
  refute ensure_file "$home/link" x 0600 nobody:nogroup
  replay_rollback || true
  [[ "$(stat -c '%a %U' "$secret")" == "700 root" ]]
  [[ "$(ls "$secret") $(cat "$secret/file")" == "file secret" ]]
  # The same content, reached through a parent directory that is a symlink.
  refute ensure_file "$home/cache/file" $'secret\n' 0644 nobody:nogroup
  [[ "$(stat -c '%a %U' "$secret/file")" == "644 root" ]]
}

@test "a symlink planted after the change cannot redirect the rollback" {
  make_untrusted_home
  local home="$TEST_TMPDIR/home" secret="$TEST_TMPDIR/secret"
  user_run nobody mkdir "$home/d"
  user_run nobody sh -c 'echo planted >"$1/d/file"' sh "$home"
  ensure_file "$home/d/file" managed 0600 nobody:nogroup
  ensure_permission "$home/d" 0700 nobody:nogroup
  user_run nobody sh -c 'rm -r "$1/d" && ln -s "$2" "$1/d"' sh "$home" "$secret"
  refute replay_rollback
  [[ "$(stat -c '%a %U' "$secret")" == "700 root" ]]
  [[ "$(cat "$secret/file")" == "secret" ]]
}

@test "files and directories below an unprivileged home get their owner and mode" {
  make_untrusted_home
  local home="$TEST_TMPDIR/home"
  ensure_directory "$home/.ssh" 0700 nobody:nogroup
  ensure_file "$home/.ssh/keys" one 0600 nobody:nogroup
  ensure_file "$home/.ssh/keys" two 0600 nobody:nogroup
  [[ "$(fs_permission "$home/.ssh")" == "700 nobody:nogroup" ]]
  [[ "$(fs_permission "$home/.ssh/keys")" == "600 nobody:nogroup" ]]
  # root created something there by hand
  mkdir -m 0755 "$home/by-root"
  ensure_directory "$home/by-root" 0750 nobody:nogroup
  [[ "$(fs_permission "$home/by-root")" == "750 nobody:nogroup" ]]
  replay_rollback
  [[ "$(ls -A "$home")" == "by-root" ]]
}

@test "keys of an unprivileged user are not read through a symlink" {
  make_untrusted_home
  local home="$TEST_TMPDIR/home"
  user_home() { printf '%s\n' "$TEST_TMPDIR/home"; }
  user_run nobody mkdir -m 0700 "$home/.ssh"
  user_run nobody ln -s "$TEST_TMPDIR/secret/file" "$home/.ssh/authorized_keys"
  refute ssh_install_authorized_keys nobody "ssh-ed25519 AAAA key"
  [[ "$(cat "$TEST_TMPDIR/secret/file")" == "secret" ]]
}

@test "a symlink that root made is followed" {
  mkdir -m 0700 "$TEST_TMPDIR/disk"
  ln -s disk "$TEST_TMPDIR/data"
  ensure_directory "$TEST_TMPDIR/data" 0755
  [[ "$(stat -c '%a' "$TEST_TMPDIR/disk")" == "755" ]]
  replay_rollback
  [[ "$(stat -c '%a' "$TEST_TMPDIR/disk")" == "700" ]]
}

# --- rollback ---

make_editing_module()
{
  printf 'original\n' >"$TEST_TMPDIR/conf"
  make_module 10-a <<'EOM'
mod_10_a_install() {
  ensure_file "$BOOTSTRAP_ROOT/conf" "first"
  ensure_file "$BOOTSTRAP_ROOT/conf" "second"
  ensure_file "$BOOTSTRAP_ROOT/new" "new"
}
mod_10_a_rollback() { echo hook >>"$BOOTSTRAP_ROOT/hooks"; }
EOM
  make_module 20-b 10-a <<'EOM'
mod_20_b_install() { ensure_file "$BOOTSTRAP_ROOT/other" "other"; }
EOM
}

@test "rollback after a successful apply restores the original" {
  make_editing_module
  runner_run_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "second" ]]
  runner_rollback_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
  [[ ! -e "$TEST_TMPDIR/new" && ! -e "$TEST_TMPDIR/other" ]]
  [[ -z "$(runner_state_get 10-a status)" ]]
}

@test "rollback MODULE undoes only that module" {
  make_editing_module
  runner_run_all
  runner_rollback_all 10-a
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
  [[ -e "$TEST_TMPDIR/other" ]]
  [[ "$(runner_state_get 20-b status)" == "ok" ]]
}

@test "rollback of an unknown module is an error" {
  make_editing_module
  refute runner_rollback_all 99-nope
}

@test "rollback finishes after a dropped connection, and stops cleanly on Ctrl-C" {
  local signal pid
  # TERM stands in for Ctrl-C (INT), which programs started with & ignore.
  for signal in HUP TERM; do
    : >"$TEST_TMPDIR/steps"
    make_module 10-a <<<''
    make_module 20-b 10-a <<<''
    printf '%s\n' "10-a.x"$'\tt\tone\techo one >>"$TEST_TMPDIR/steps"' \
      "20-b.x"$'\tt\ttwo\techo two >>"$TEST_TMPDIR/steps"' \
      "20-b.x"$'\tt\tthree\techo three >>"$TEST_TMPDIR/steps"; sleep 1' >"$_ROLLBACK_REGISTRY"
    (runner_rollback_all && echo complete >>"$TEST_TMPDIR/steps") &
    pid=$!
    while [[ ! -s "$TEST_TMPDIR/steps" ]]; do sleep 0.1; done
    kill -s "$signal" "$pid"
    wait "$pid" || true
    if [[ "$signal" == HUP ]]; then
      [[ "$(xargs <"$TEST_TMPDIR/steps")" == "three two one complete" ]]
      [[ ! -e "$_ROLLBACK_REGISTRY" ]]
    else
      [[ "$(xargs <"$TEST_TMPDIR/steps")" == "three" ]]
      runner_rollback_all
      [[ "$(xargs <"$TEST_TMPDIR/steps")" == "three two one" ]]
    fi
  done
}

@test "rollback --dry-run changes nothing" {
  make_editing_module
  runner_run_all
  BOOTSTRAP_DRY_RUN=1
  runner_rollback_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "second" ]]
  [[ "$(runner_state_get 10-a status)" == "ok" ]]
  [[ ! -e "$TEST_TMPDIR/hooks" ]]
  BOOTSTRAP_DRY_RUN=0
  runner_rollback_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
}

@test "a failed later run does not undo an earlier successful one" {
  make_editing_module
  runner_run_all
  make_module 10-a <<'EOM'
mod_10_a_install() { ensure_file "$BOOTSTRAP_ROOT/conf" "third"; false; }
EOM
  refute runner_run_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "second" ]]
}

@test "rollback of a directory that is gone or in use is not a failure" {
  local me
  me="$(id -un):$(id -gn)"
  ensure_directory "$TEST_TMPDIR/gone" 0755 "$me"
  ensure_directory "$TEST_TMPDIR/used" 0755 "$me"
  ensure_directory "$TEST_TMPDIR/empty" 0755 "$me"
  rmdir "$TEST_TMPDIR/gone"
  touch "$TEST_TMPDIR/used/file"
  replay_rollback
  [[ -e "$TEST_TMPDIR/used/file" && ! -e "$TEST_TMPDIR/empty" ]]
}

@test "a failed rollback step is kept, with older ones of the same target, and can be retried" {
  register_rollback a 'echo a1 >>"$TEST_TMPDIR/undone"'
  register_rollback b 'echo b >>"$TEST_TMPDIR/undone"'
  register_rollback a '[[ -e "$TEST_TMPDIR/fixed" ]] && echo a2 >>"$TEST_TMPDIR/undone"'
  refute replay_rollback
  [[ "$(cat "$TEST_TMPDIR/undone")" == "b" ]]
  touch "$TEST_TMPDIR/fixed"
  replay_rollback
  [[ "$(cat "$TEST_TMPDIR/undone")" == $'b\na2\na1' ]]
  [[ ! -e "$BOOTSTRAP_STATE/rollback.tsv" ]]
}

@test "a failed module rollback can be retried through the runner" {
  make_module 10-a <<'EOM'
mod_10_a_install() { register_rollback thing 'test -e "$BOOTSTRAP_ROOT/fixed" && touch "$BOOTSTRAP_ROOT/undone"'; }
EOM
  runner_run_all
  refute runner_rollback_all 10-a
  touch "$TEST_TMPDIR/fixed"
  runner_rollback_all 10-a
  [[ -e "$TEST_TMPDIR/undone" ]]
}

@test "an account is removed once its processes have ended" {
  local calls="" left=2
  user_exists() { :; }
  loginctl() { calls+="$1 "; }
  pgrep() { ((left-- > 0)); }
  sleep() { calls+="wait "; }
  userdel() { calls+="userdel"; }
  user_remove_account deploy
  [[ "$calls" == "disable-linger terminate-user wait wait userdel" ]]
}

# --- reconciliation and selection ---

@test "apply --dry-run changes nothing and records nothing" {
  make_editing_module
  BOOTSTRAP_DRY_RUN=1
  runner_run_all
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
  [[ ! -e "$TEST_TMPDIR/new" && ! -e "$BOOTSTRAP_STATE/rollback.tsv" ]]
  refute compgen -G "$BOOTSTRAP_STATE/*.state"
}

@test "a changed config key re-runs the modules that use it, and only those" {
  make_module 10-a <<'EOM'
mod_10_a_config_keys() { echo "TIMEZONE"; }
EOM
  make_module 20-b <<'EOM'
mod_20_b_config_keys() { echo "LOCALE"; }
EOM
  runner_run_all
  runner_run_all
  echo "TIMEZONE=Europe/Berlin" >"$BOOTSTRAP_CONFIG"
  runner_run_all
  [[ "$(installed)" == "10-a 20-b 10-a " ]]
}

@test "drift and a changed module re-run install" {
  make_module 10-a <<'EOM'
mod_10_a_check() { [[ ! -e "$BOOTSTRAP_ROOT/drift" ]]; }
EOM
  runner_run_all
  touch "$TEST_TMPDIR/drift"
  runner_run_all
  rm "$TEST_TMPDIR/drift"
  echo "# updated" >>"$BOOTSTRAP_MODULES/10-a.sh"
  runner_run_all
  [[ "$(installed)" == "10-a 10-a 10-a " ]]
}

@test "a change in lib/ or files/ re-runs the modules" {
  make_module 10-a </dev/null
  cp -r "$BOOTSTRAP_LIB" "$TEST_TMPDIR/lib"
  BOOTSTRAP_LIB="$TEST_TMPDIR/lib"
  runner_run_all
  runner_run_all
  [[ "$(installed)" == "10-a " ]]
  echo "# fixed" >>"$BOOTSTRAP_LIB/ensure.sh"
  [[ "$(runner_pending_reason 10-a)" == "bootstrapd changed" ]]
  runner_run_all
  [[ "$(installed)" == "10-a 10-a " ]]
}

@test "--upgrade upgrades modules that are up to date, inside a transaction" {
  make_module 10-a <<'EOM'
mod_10_a_upgrade() { ensure_file "$BOOTSTRAP_ROOT/conf" "upgraded"; ((BOOTSTRAP_DRY_RUN)) || echo up >>"$BOOTSTRAP_ROOT/installed"; }
EOM
  make_module 20-b </dev/null
  runner_run_all
  BOOTSTRAP_UPGRADE=1
  runner_run_all
  [[ "$(installed)" == "10-a 20-b up " ]]
  BOOTSTRAP_DRY_RUN=1
  runner_run_all
  [[ "$(installed)" == "10-a 20-b up " ]]
  BOOTSTRAP_DRY_RUN=0
  runner_rollback_all 10-a
  [[ ! -e "$TEST_TMPDIR/conf" ]]
}

@test "--only with a typo is an error" {
  make_module 10-a </dev/null
  BOOTSTRAP_ONLY=10-typo
  refute runner_run_all
}

@test "--only refuses to run before its dependencies" {
  make_module 10-a </dev/null
  make_module 20-b 10-a </dev/null
  BOOTSTRAP_ONLY=20-b
  refute runner_run_all
  [[ -z "$(installed)" ]]
}

@test "a skipped action is offered again on the next run" {
  make_module 10-a <<'EOM'
mod_10_a_install() { ensure_file "$BOOTSTRAP_ROOT/conf" "x"; }
EOM
  BOOTSTRAP_INTERACTIVE=1
  BOOTSTRAP_NON_INTERACTIVE=0
  exec 9<<<"s"
  BOOTSTRAP_ACTION_INPUT=9
  runner_run_all
  [[ ! -e "$TEST_TMPDIR/conf" && "$(runner_state_get 10-a status)" == "partial" ]]
  exec 9<<<"y"
  runner_run_all
  [[ -e "$TEST_TMPDIR/conf" && "$(runner_state_get 10-a status)" == "ok" ]]
}

@test "two runs cannot overlap" {
  make_module 10-a </dev/null
  exec 7>"$BOOTSTRAP_STATE/.lock"
  flock 7
  refute runner_run_all
  exec 7>&-
}

# --- config ---

@test "an unquoted value with a space is reported, not executed" {
  echo 'GIT_USER_NAME=Ada Lovelace' >"$BOOTSTRAP_CONFIG"
  run bootstrap_config_load
  [[ "$status" -ne 0 && "$output" == *"need quotes"* ]]
}

@test "unknown config keys are reported" {
  echo 'ENABLE_DOKCER=true' >"$BOOTSTRAP_CONFIG"
  run bootstrap_config_load
  [[ "$status" -eq 0 && "$output" == *"ENABLE_DOKCER"* ]]
}

@test "valid time zones and locales are accepted" {
  local value
  for value in TIMEZONE=Etc/GMT+5 TIMEZONE=America/Argentina/Buenos_Aires LOCALE=C.UTF-8 LOCALE=de_DE.UTF-8; do
    export "${value?}"
    bootstrap_config_validate
  done
}

@test "invalid config values are rejected" {
  local bad
  for bad in SSH_PORT=0 SSH_PORT=70000 SSH_ACCESS=vpn ADMIN_USER=root DEPLOY_USER=admin NODE_VERSION=lts \
    TIMEZONE=Europe/Berlni TIMEZONE=../passwd LOCALE=de_DE LOCALE=xx_XX.UTF-8 \
    ENABLE_T3CODE=ture ENABLE_MONITORING=trueENABLE_T3CODE=true AGENT_MEMORY_MAX=0% AGENT_MEMORY_MAX=lots; do
    echo "$bad" >"$BOOTSTRAP_CONFIG"
    (
      unset AGENT_MEMORY_MAX SSH_PORT SSH_ACCESS ADMIN_USER DEPLOY_USER NODE_VERSION TIMEZONE LOCALE ENABLE_T3CODE ENABLE_MONITORING
      bootstrap_config_load
      refute bootstrap_config_validate 2>/dev/null
    )
  done
}
