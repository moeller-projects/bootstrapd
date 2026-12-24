#!/usr/bin/env bash
# bootstrapd — main entry point.
# See README.md, ARCHITECTURE.md.
set -Eeuo pipefail

BOOTSTRAP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export BOOTSTRAP_ROOT
BOOTSTRAP_VERSION="$(<"$BOOTSTRAP_ROOT/VERSION")"

# Locations
export BOOTSTRAP_LIB="$BOOTSTRAP_ROOT/lib"
export BOOTSTRAP_MODULES="$BOOTSTRAP_ROOT/modules"
export BOOTSTRAP_STATE="$BOOTSTRAP_ROOT/state"
export BOOTSTRAP_FILES="$BOOTSTRAP_ROOT/files"
export BOOTSTRAP_CONFIG="${BOOTSTRAP_CONFIG:-$BOOTSTRAP_ROOT/bootstrap.conf}"
export BOOTSTRAP_LOG_FORMAT="${BOOTSTRAP_LOG_FORMAT:-text}"

# Modes / flags (set by CLI parsing). Marked export so shellcheck treats them
# as consumed; the parse_args function sets them and other functions read them.
export BOOTSTRAP_CMD="apply"
export BOOTSTRAP_DRY_RUN=0
export BOOTSTRAP_FORCE=0
export BOOTSTRAP_UPGRADE=0
export BOOTSTRAP_SAFE=1
export BOOTSTRAP_VERBOSE=0
export BOOTSTRAP_DEBUG=0
export BOOTSTRAP_NON_INTERACTIVE=0
export BOOTSTRAP_INTERACTIVE=0
export BOOTSTRAP_ONLY=""
export BOOTSTRAP_STAGE=""
export BOOTSTRAP_CMD_ARGS=()
export DOCTOR_JSON_OUTPUT=0

# shellcheck source=lib/load.sh
. "$BOOTSTRAP_LIB/load.sh"

# Functions that return an error have already explained it.
trap '[[ "$BASH_COMMAND" == return* ]] || log_error "failed at line $LINENO: ${BASH_COMMAND:-?}"' ERR

usage()
{
  cat <<EOF
bootstrapd v${BOOTSTRAP_VERSION}

Usage:
  bootstrap.sh <command> [options]

Commands:
  apply                  Reconcile the system to the desired state in bootstrap.conf
  validate               Verify modules and config without applying
  status                 Show the recorded state of every module
  doctor                 Run the diagnostic suite; exits 1 if a check fails
  update                 Pull the latest framework, re-apply, and upgrade software
  backup [DIR]           Snapshot state and config to DIR (default ./backups)
  restore SNAPSHOT       Restore state from a snapshot tarball
  rollback [MODULE]      Undo recorded changes; with MODULE, only that module's
  clean                  Remove transient state (logs, plan files); keep backups
  version                Print version and exit
  help                   Show this message

Options:
  --safe                 Default safety mode (also default)
  --force                Re-run every module; safety gates still apply
  --upgrade              With apply: also upgrade installed packages and tools
  --dry-run              Plan and report without mutating
  --interactive          Confirm each state-changing action
  --non-interactive, -y  Never prompt; automatic safety checks still apply
  --verbose, -v          Show every change on the terminal
  --debug                Maximum verbosity (implies --verbose)
  --config FILE          Path to bootstrap.conf (default: ./bootstrap.conf)
  --only MODULE          Run only the named module (e.g. 20-users)
  --stage N              Run only modules whose stage() returns N
  --json                 With doctor: also write state/doctor.json

Examples:
  sudo ./bootstrap.sh apply
  sudo ./bootstrap.sh apply --only 30-security
  sudo ./bootstrap.sh status
  sudo ./bootstrap.sh doctor --json
  sudo ./bootstrap.sh backup /var/backups
  sudo ./bootstrap.sh restore /var/backups/bootstrapd-20260710.tgz
EOF
}

parse_args()
{
  BOOTSTRAP_CMD="apply"
  # `update` hands these on to the freshly pulled version.
  BOOTSTRAP_APPLY_FLAGS=()
  while (($#)); do
    case "$1" in
      --config | --only | --stage)
        (($# >= 2)) || die "$1 needs a value"
        BOOTSTRAP_APPLY_FLAGS+=("$1" "$2")
        ;;
      --dry-run | --force | --upgrade | --safe | --interactive | --non-interactive | -y | --debug | --verbose | -v)
        BOOTSTRAP_APPLY_FLAGS+=("$1")
        ;;
    esac
    case "$1" in
      --dry-run) BOOTSTRAP_DRY_RUN=1 ;;
      --force) BOOTSTRAP_FORCE=1 ;;
      --upgrade) BOOTSTRAP_UPGRADE=1 ;;
      --safe) BOOTSTRAP_SAFE=1 ;;
      --interactive) BOOTSTRAP_INTERACTIVE=1 ;;
      --non-interactive | -y) BOOTSTRAP_NON_INTERACTIVE=1 ;;
      --verbose | -v) BOOTSTRAP_VERBOSE=1 ;;
      --debug)
        BOOTSTRAP_DEBUG=1
        BOOTSTRAP_VERBOSE=1
        ;;
      --config)
        shift
        BOOTSTRAP_CONFIG="$1"
        [[ -r "$BOOTSTRAP_CONFIG" ]] || die "config file not readable: $BOOTSTRAP_CONFIG"
        ;;
      --only)
        shift
        BOOTSTRAP_ONLY="$1"
        ;;
      --stage)
        shift
        BOOTSTRAP_STAGE="$1"
        ;;
      --json) DOCTOR_JSON_OUTPUT=1 ;;
      -h | --help) BOOTSTRAP_CMD="help" ;;
      --version) BOOTSTRAP_CMD="version" ;;
      apply | validate | status | doctor | update | backup | restore | rollback | clean | version | help)
        BOOTSTRAP_CMD="$1"
        ;;
      -*) die "unknown flag: $1 (try --help)" ;;
      *) BOOTSTRAP_CMD_ARGS+=("$1") ;;
    esac
    shift
  done

  case "$BOOTSTRAP_CMD" in
    backup | restore | rollback) ;;
    *) ((${#BOOTSTRAP_CMD_ARGS[@]} == 0)) || die "unexpected argument: ${BOOTSTRAP_CMD_ARGS[0]} (try --help)" ;;
  esac
  if ((BOOTSTRAP_INTERACTIVE && BOOTSTRAP_NON_INTERACTIVE)); then
    die "--interactive and --non-interactive cannot be used together"
  fi
}

# --- commands ---

main_apply()
{
  bootstrap_log_init
  if ((BOOTSTRAP_INTERACTIVE)) && [[ ! -t 0 ]] && ! {
    : </dev/tty
  } 2>/dev/null; then
    die "--interactive requires a terminal"
  fi
  log_step "bootstrapd v${BOOTSTRAP_VERSION} — apply"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "DRY RUN: no changes will be made"
  elif bootstrap_system_is_root && [[ -f "$BOOTSTRAP_CONFIG" ]]; then
    # The file may contain TAILSCALE_AUTH_KEY.
    chmod go-rwx -- "$BOOTSTRAP_CONFIG"
  fi
  runner_run_all
}

main_validate()
{
  bootstrap_log_init
  bootstrap_config_load
  bootstrap_system_require_root
  log_step "bootstrapd v${BOOTSTRAP_VERSION} — validate"
  local id reason rc=0
  bootstrap_config_validate || rc=1
  runner_plan || return 1
  for id in "${RUNNER_ORDER[@]}"; do
    reason="$(runner_pending_reason "$id")"
    if [[ -z "$reason" ]]; then
      printf 'OK    %s\n' "$id"
    else
      printf 'NEED  %s (%s)\n' "$id" "$reason"
      rc=1
    fi
  done
  return "$rc"
}

main_status()
{
  bootstrap_log_init
  bootstrap_config_load
  log_step "bootstrapd v${BOOTSTRAP_VERSION} — status"
  local ids id f status installed_at
  ids="$(runner_discover_modules)"
  printf '%-22s %-22s %-25s\n' "MODULE" "STATUS" "INSTALLED_AT"
  printf -- '------------------------------------------------------------\n'
  while read -r id; do
    [[ -z "$id" ]] && continue
    f="$BOOTSTRAP_STATE/${id}.state"
    if [[ -f "$f" ]]; then
      status="$(awk -F= '/^status=/{print $2}' "$f")"
      installed_at="$(awk -F= '/^installed_at=/{print $2}' "$f")"
      printf '%-22s %-22s %-25s\n' "$id" "$status" "$installed_at"
    else
      printf '%-22s %-22s %-25s\n' "$id" "never_run" "-"
    fi
  done <<<"$ids"
  bootstrap_system_warn_restart
}

main_doctor()
{
  bootstrap_log_init
  doctor_run
}

main_update()
{
  bootstrap_log_init
  log_step "bootstrapd v${BOOTSTRAP_VERSION} — update"
  if [[ -d "$BOOTSTRAP_ROOT/.git" ]]; then
    log_info "git pull in $BOOTSTRAP_ROOT"
    if ((!BOOTSTRAP_DRY_RUN)); then
      git -C "$BOOTSTRAP_ROOT" pull --ff-only || {
        log_error "git pull failed; nothing was applied. To upgrade with the current version: $0 apply --upgrade"
        exit 1
      }
    fi
  else
    log_warn "no .git in $BOOTSTRAP_ROOT; skipping pull"
  fi
  # Start over: this process still has the old libraries loaded.
  exec bash "$BOOTSTRAP_ROOT/bootstrap.sh" apply --upgrade "${BOOTSTRAP_APPLY_FLAGS[@]}"
}

main_backup()
{
  bootstrap_log_init
  local dest="${BOOTSTRAP_CMD_ARGS[0]:-$BOOTSTRAP_ROOT/backups}"
  local out
  dest="$(realpath -m -- "$dest")"
  out="$dest/bootstrapd-$(date -u +'%Y%m%dT%H%M%SZ').tgz"
  log_step "snapshotting state -> $out"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would write $out"
    return 0
  fi
  local -a items=(state)
  if [[ -f "$BOOTSTRAP_ROOT/bootstrap.conf" ]]; then
    items+=(bootstrap.conf)
  fi
  mkdir -p -- "$dest"
  # Snapshots hold the config and copies of system files, so only root may read
  # them. state/backups is included because rollback needs those copies.
  (umask 077 && tar -C "$BOOTSTRAP_ROOT" --exclude=state/.lock -czf "$out" "${items[@]}") ||
    die "backup failed; do not use $out"
  log_success "wrote $out"
}

main_restore()
{
  bootstrap_log_init
  local snapshot="${BOOTSTRAP_CMD_ARGS[0]:-}" entries
  [[ -n "$snapshot" ]] || die "usage: bootstrap restore <snapshot.tgz>"
  [[ -f "$snapshot" ]] || die "snapshot not found: $snapshot"
  entries="$(tar -tzf "$snapshot")" || die "not a readable snapshot: $snapshot"
  if grep -qvE '^(state(/.*)?|bootstrap\.conf)$' <<<"$entries"; then
    die "not a bootstrapd snapshot: $snapshot"
  fi
  log_step "restoring state from $snapshot"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would restore $(wc -l <<<"$entries") entries"
    return 0
  fi
  runner_lock
  tar -xzf "$snapshot" -C "$BOOTSTRAP_ROOT"
  log_success "restored state and config; run apply to change the system"
}

main_rollback()
{
  bootstrap_log_init
  runner_rollback_all "${BOOTSTRAP_CMD_ARGS[0]:-}"
}

main_clean()
{
  bootstrap_log_init
  log_step "bootstrapd v${BOOTSTRAP_VERSION} — clean"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would remove *.log, *.log.1, and *.tmp under state/"
    return 0
  fi
  find "$BOOTSTRAP_STATE" -maxdepth 1 -type f \
    \( -name '*.log' -o -name '*.log.1' -o -name '*.tmp' \) -delete 2>/dev/null || true
  log_success "cleaned"
}

main_version()
{
  printf 'bootstrapd %s\n' "$BOOTSTRAP_VERSION"
  printf 'Bash %s\n' "$BASH_VERSION"
  printf 'Root: %s\n' "$BOOTSTRAP_ROOT"
}

main_help()
{
  usage
}

main()
{
  BOOTSTRAP_CMD_ARGS=()
  parse_args "$@"
  case "$BOOTSTRAP_CMD" in
    apply) main_apply ;;
    validate) main_validate ;;
    status) main_status ;;
    doctor) main_doctor ;;
    update) main_update ;;
    backup) main_backup ;;
    restore) main_restore ;;
    rollback) main_rollback ;;
    clean) main_clean ;;
    version) main_version ;;
    help) main_help ;;
    *) die "unknown command: $BOOTSTRAP_CMD (try --help)" ;;
  esac
}

main "$@"
