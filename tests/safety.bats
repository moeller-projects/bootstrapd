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

@test "invalid config values are rejected" {
  local bad
  for bad in SSH_PORT=0 SSH_PORT=70000 SSH_ACCESS=vpn ADMIN_USER=root DEPLOY_USER=admin NODE_VERSION=lts \
    ENABLE_T3CODE=ture ENABLE_MONITORING=trueENABLE_T3CODE=true; do
    echo "$bad" >"$BOOTSTRAP_CONFIG"
    (
      unset SSH_PORT SSH_ACCESS ADMIN_USER DEPLOY_USER NODE_VERSION ENABLE_T3CODE ENABLE_MONITORING
      bootstrap_config_load
      refute bootstrap_config_validate 2>/dev/null
    )
  done
}
