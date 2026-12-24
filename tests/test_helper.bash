# tests/test_helper.bash — shared setup: a sandbox in TEST_TMPDIR with every
# library loaded and the default configuration in place.
#
# Note on assertions: bats does not notice a failing `! command` unless it is
# the last line of a test. Use `refute command` instead.

setup_sandbox()
{
  TEST_TMPDIR="$(mktemp -d)"
  REPO="$(cd "$BATS_TEST_DIRNAME" && git rev-parse --show-toplevel 2>/dev/null || (cd "$BATS_TEST_DIRNAME/.." && pwd))"
  export BOOTSTRAP_ROOT="$TEST_TMPDIR"
  export BOOTSTRAP_STATE="$TEST_TMPDIR/state"
  export BOOTSTRAP_MODULES="${1:-$TEST_TMPDIR/modules}"
  export BOOTSTRAP_LIB="$REPO/lib"
  export BOOTSTRAP_FILES="$REPO/files"
  export BOOTSTRAP_CONFIG="$TEST_TMPDIR/bootstrap.conf"
  mkdir -p "$BOOTSTRAP_STATE" "$TEST_TMPDIR/modules"
  : >"$BOOTSTRAP_CONFIG"
  export BOOTSTRAP_DRY_RUN=0 BOOTSTRAP_VERBOSE=0 BOOTSTRAP_DEBUG=0 BOOTSTRAP_FORCE=0
  export BOOTSTRAP_NON_INTERACTIVE=1 BOOTSTRAP_INTERACTIVE=0
  export BOOTSTRAP_STAGE="" BOOTSTRAP_ONLY="" BOOTSTRAP_TRANSACTION=""
  . "$BOOTSTRAP_LIB/load.sh"
  bootstrap_config_load
  _block_system_commands
}

# Unit tests may run as root on a real server. A test that needs one of these
# commands defines its own; one that forgets to fails instead of changing the
# machine. Exported, so that it also holds for modules, which run in a new shell.
_block_system_commands()
{
  local cmd
  for cmd in loginctl systemctl hostnamectl update-locale ufw apt-get dpkg npm \
    useradd userdel usermod groupadd gpasswd passwd pkill; do
    eval "$cmd() { echo \"unit test reached the real command: $cmd \$*\" >&2; return 1; }"
    export -f "${cmd?}"
  done
}

teardown_sandbox()
{
  cd /
  rm -rf -- "${TEST_TMPDIR:?}"
}

refute()
{
  if "$@"; then
    printf 'expected to fail: %s\n' "$*" >&2
    return 1
  fi
}

# make_module ID [DEPS] [STAGE] — a module whose functions can be overridden by
# the code on stdin.
make_module()
{
  local id="$1" deps="${2:-}" stage="${3:-1}" p="mod_${1//-/_}"
  {
    printf '%s_description() { echo "test %s"; }\n' "$p" "$id"
    printf '%s_stage() { echo "%s"; }\n' "$p" "$stage"
    printf '%s_dependencies() { echo "%s"; }\n' "$p" "$deps"
    printf '%s_check() { :; }\n' "$p"
    printf '%s_install() { echo %s >>"$BOOTSTRAP_ROOT/installed"; }\n' "$p" "$id"
    printf '%s_validate() { :; }\n' "$p"
    printf '%s_rollback() { :; }\n' "$p"
    if [[ ! -t 0 ]]; then
      cat
    fi
  } >"$BOOTSTRAP_MODULES/$id.sh"
}

# Checks that every module function the runner needs exists.
assert_module_api()
{
  local suffix
  while read -r suffix; do
    declare -F "mod_$1_$suffix" >/dev/null || {
      printf 'missing: mod_%s_%s\n' "$1" "$suffix" >&2
      return 1
    }
  done < <(_module_required_functions)
}
