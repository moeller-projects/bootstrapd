#!/usr/bin/env bash
# lib/log.sh — colored terminal output + persistent log file.
# Deps: none. Globals expected: BOOTSTRAP_STATE, BOOTSTRAP_VERBOSE, BOOTSTRAP_DEBUG.
set -Eeuo pipefail

_LOG_COLORS=1
[[ -t 2 ]] || _LOG_COLORS=0

_log_color()
{
  local code="$1"
  ((_LOG_COLORS)) || return 0
  printf '\033[%sm' "$code"
}

_log_reset()
{
  ((_LOG_COLORS)) || return 0
  printf '\033[0m'
}

_log_now()
{
  date -u +'%Y-%m-%dT%H:%M:%SZ'
}

_log_file()
{
  local level="$1"
  shift
  [[ -n "${BOOTSTRAP_STATE:-}" ]] || return 0
  mkdir -p "$BOOTSTRAP_STATE"
  printf '%s\t%s\t%s\n' "$(_log_now)" "$level" "$*" >>"$BOOTSTRAP_STATE/bootstrap.log"
}

# A closed terminal (dropped SSH session) must not abort a running change, so
# terminal writes never fail the caller.
_log_terminal()
{
  local level="$1" color="$2"
  shift 2
  {
    _log_color "$color"
    printf '%s [%s] %s\n' "$(_log_now)" "$level" "$*"
    _log_reset
  } 2>/dev/null || true
}

_log_emit()
{
  local level="$1" color="$2" stream="$3"
  shift 3
  _log_file "$level" "$@"
  if [[ "$stream" == "stderr" ]]; then
    _log_terminal "$level" "$color" "$@" >&2
  else
    _log_terminal "$level" "$color" "$@"
  fi
}

# Always recorded in the log file. Shown on the terminal with --verbose, and in
# --dry-run, where these messages are the plan.
log_info()
{
  _log_file INFO "$@"
  if ((BOOTSTRAP_VERBOSE || BOOTSTRAP_DRY_RUN)); then
    _log_terminal INFO "36" "$@"
  fi
}
log_warn()
{
  _log_emit WARN "33" stderr "$@"
}
log_error()
{
  _log_emit ERROR "31" stderr "$@"
}
log_success()
{
  _log_emit SUCCESS "32" stdout "$@"
}
log_debug()
{
  ((BOOTSTRAP_DEBUG)) && _log_emit DEBUG "90" stdout "$@" || true
}

# Always printed regardless of --verbose. Used for stage transitions and final summary.
log_step()
{
  _log_emit STEP "1;34" stdout "$@"
}
log_done()
{
  _log_emit DONE "1;32" stdout "$@"
}

die()
{
  log_error "$@"
  exit 1
}

# log_command COMMAND... — runs a program that prints a lot, such as apt, and
# keeps a copy of its output in the log file.
log_command()
{
  if [[ -z "${BOOTSTRAP_STATE:-}" ]]; then
    "$@"
    return
  fi
  if "$@" 2>&1 | tee -a -- "$BOOTSTRAP_STATE/bootstrap.log"; then
    return 0
  else
    return "${PIPESTATUS[0]}"
  fi
}

BOOTSTRAP_LOG_MAX_BYTES="${BOOTSTRAP_LOG_MAX_BYTES:-5000000}"

bootstrap_log_init()
{
  local log
  if [[ -n "${BOOTSTRAP_STATE:-}" ]]; then
    mkdir -p "$BOOTSTRAP_STATE"
    # Backups below this directory can contain secrets.
    chmod 0700 "$BOOTSTRAP_STATE"
    log="$BOOTSTRAP_STATE/bootstrap.log"
    : >>"$log"
    if ((!${BOOTSTRAP_DRY_RUN:-0} && $(stat -c %s -- "$log") > BOOTSTRAP_LOG_MAX_BYTES)); then
      mv -f -- "$log" "$log.1"
      : >"$log"
    fi
  fi
}
