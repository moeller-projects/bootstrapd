#!/usr/bin/env bash
# lib/rollback.sh — action confirmation and transaction-scoped rollback.
# Deps: log, fs.
#
# state/rollback.tsv holds one record per reversible change:
#   <module>.<stamp>.<pid>.<random> \t time \t target \t shell command
# Records outlive a successful run so `rollback [MODULE]` can undo it later.
# They are replayed newest first, which ends at the original state even when a
# file was changed several times.
set -Eeuo pipefail

_ROLLBACK_REGISTRY="${BOOTSTRAP_STATE:-/tmp}/rollback.tsv"
: "${BOOTSTRAP_INTERACTIVE:=0}"
: "${BOOTSTRAP_NON_INTERACTIVE:=0}"
: "${BOOTSTRAP_DRY_RUN:=0}"
BOOTSTRAP_TRANSACTION="${BOOTSTRAP_TRANSACTION:-}"
export BOOTSTRAP_ACTION_SKIPPED=0
# Set to 1 by a signal handler: replay_rollback ends after the current step.
_ROLLBACK_STOP=0

# bootstrap_prompt_read VAR — reads one line from the operator. Uses
# BOOTSTRAP_ACTION_INPUT (a file descriptor) if set, else stdin if it is a
# terminal, else /dev/tty. Fails when there is nobody to ask.
bootstrap_prompt_read()
{
  local -n _prompt_out="$1"
  _prompt_out=""
  if [[ -n "${BOOTSTRAP_ACTION_INPUT:-}" ]]; then
    IFS= read -r _prompt_out <&"$BOOTSTRAP_ACTION_INPUT"
  elif [[ -t 0 ]]; then
    IFS= read -r _prompt_out
  elif {
    : </dev/tty
  } 2>/dev/null; then
    IFS= read -r _prompt_out </dev/tty
  else
    return 1
  fi
}

# bootstrap_action_confirm LABEL [reversible]
bootstrap_action_confirm()
{
  local label="$1" reversible="${2:-1}" answer
  BOOTSTRAP_ACTION_SKIPPED=0

  if ((BOOTSTRAP_DRY_RUN)) || ((!BOOTSTRAP_INTERACTIVE)) || ((BOOTSTRAP_NON_INTERACTIVE)); then
    return 0
  fi

  printf '\nACTION: %s\n' "$label"
  if [[ "$reversible" == "1" ]]; then
    printf 'Continue? [y]es, [s]kip, [q]uit: '
  else
    printf 'WARNING: this action is not automatically reversible. Continue? [y/N]: '
  fi

  while bootstrap_prompt_read answer; do
    case "${answer,,}" in
      y | yes)
        return 0
        ;;
      s | skip)
        if [[ "$reversible" == "1" ]]; then
          BOOTSTRAP_ACTION_SKIPPED=1
          # Tells the runner to record "partial", so the next run asks again.
          if [[ -n "${BOOTSTRAP_STATE:-}" ]]; then
            : >"$BOOTSTRAP_STATE/.skipped"
          fi
          log_warn "skipped action: $label"
          return 0
        fi
        ;;
      q | quit | n | no | '')
        log_warn "aborted before action: $label"
        return 1
        ;;
    esac
    if [[ "$reversible" == "1" ]]; then
      printf 'Enter y, s, or q: '
    else
      printf 'Enter y to continue or n to abort: '
    fi
  done

  log_warn "input closed before action: $label"
  return 1
}

bootstrap_transaction_begin()
{
  local module="$1"
  [[ -n "${BOOTSTRAP_STATE:-}" ]] || return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  mkdir -p "$BOOTSTRAP_STATE"
  local stamp
  stamp="$(date -u +'%Y%m%dT%H%M%S')"
  BOOTSTRAP_TRANSACTION="${module}.${stamp}.$$.$RANDOM"
  export BOOTSTRAP_TRANSACTION
  : >>"$_ROLLBACK_REGISTRY"
}

# register_rollback TARGET COMMAND — COMMAND is evaluated by bash on rollback,
# so quote paths with printf %q. Use fs_track for files.
register_rollback()
{
  local target="$1" cmd="$2"
  [[ -n "${BOOTSTRAP_STATE:-}" ]] || return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  mkdir -p "$BOOTSTRAP_STATE"
  local ts
  ts="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  if [[ -n "${BOOTSTRAP_TRANSACTION:-}" ]]; then
    printf '%s\t%s\t%s\t%s\n' "$BOOTSTRAP_TRANSACTION" "$ts" "$target" "$cmd" >>"$_ROLLBACK_REGISTRY"
  else
    printf '%s\t%s\t%s\n' "$ts" "$target" "$cmd" >>"$_ROLLBACK_REGISTRY"
  fi
  log_debug "rollback registered: $target"
}

# replay_rollback [TRANSACTION_OR_MODULE]
# Replays matching records newest first and then forgets them. Without a
# selector, every record is replayed, including those made outside a module.
# Records of a failed step stay for the next attempt, and so do older ones of the
# same target, because they only work after it. Also if _ROLLBACK_STOP is set.
replay_rollback()
{
  local selector="${1:-}"
  [[ -f "$_ROLLBACK_REGISTRY" ]] || return 0

  local -a lines=()
  mapfile -t lines < <(tac -- "$_ROLLBACK_REGISTRY")
  local line a b c d target cmd bk failed=0 i
  local -A blocked=() done_lines=()
  for i in "${!lines[@]}"; do
    if ((_ROLLBACK_STOP)); then
      failed=1
      break
    fi
    line="${lines[i]}"
    IFS=$'\t' read -r a b c d <<<"$line"
    [[ -n "$a" ]] || continue
    if [[ -n "$d" ]]; then
      target="$c"
      cmd="$d"
      [[ -z "$selector" || "$a" == "$selector" || "$a" == "$selector".* ]] || continue
    else
      target="$b"
      cmd="$c"
      [[ -z "$selector" ]] || continue
    fi

    # Records written before v0.3 name no specific backup.
    if [[ "$cmd" == *"<backup>"* ]]; then
      bk="$(fs_find_latest_backup_for "$target")"
      cmd="${cmd//<backup>/$bk}"
    fi
    if ((BOOTSTRAP_DRY_RUN)); then
      log_info "would roll back $target: $cmd"
      continue
    fi
    if [[ -n "${blocked[$target]:-}" ]]; then
      log_warn "keeping an older rollback step for later: $target"
      continue
    fi
    log_info "rolling back: $target"
    if eval "$cmd" </dev/null; then
      done_lines[$i]=1
    else
      log_warn "rollback step failed (continuing): $target"
      blocked[$target]=1
      failed=1
    fi
  done

  if ((!BOOTSTRAP_DRY_RUN)); then
    local tmp
    tmp="$(mktemp "${_ROLLBACK_REGISTRY}.XXXXXX")"
    for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
      [[ -n "${done_lines[$i]:-}" ]] || printf '%s\n' "${lines[i]}"
    done >"$tmp"
    mv -f -- "$tmp" "$_ROLLBACK_REGISTRY"
    [[ -s "$_ROLLBACK_REGISTRY" ]] || bootstrap_rollback_clear
  fi
  return "$failed"
}

# Ends the transaction but keeps its records for a later `rollback`.
bootstrap_transaction_commit()
{
  BOOTSTRAP_TRANSACTION=""
  export BOOTSTRAP_TRANSACTION
}

bootstrap_transaction_abort()
{
  local transaction="${BOOTSTRAP_TRANSACTION:-}" rc=0
  [[ -n "$transaction" ]] || return 0
  replay_rollback "$transaction" || rc=1
  BOOTSTRAP_TRANSACTION=""
  export BOOTSTRAP_TRANSACTION
  return "$rc"
}

# Find the most recent backup for an exact target path.
fs_find_latest_backup_for()
{
  local target="$1"
  local bucket
  bucket="$(printf '%s' "$target" | sha1sum | awk '{print $1}')"
  [[ -d "$BOOTSTRAP_STATE/backups/$bucket" ]] || return 0
  find "$BOOTSTRAP_STATE/backups/$bucket" -mindepth 1 -maxdepth 1 -name "$(basename -- "$target").*" 2>/dev/null |
    sort -r | sed -n '1p'
}

bootstrap_rollback_clear()
{
  rm -f -- "$_ROLLBACK_REGISTRY"
}

# rollback_forget_target TARGET — drops the records of the current transaction
# for TARGET, for changes that must survive even a failed run.
rollback_forget_target()
{
  local target="$1" tmp
  [[ -n "${BOOTSTRAP_TRANSACTION:-}" && -f "$_ROLLBACK_REGISTRY" ]] || return 0
  tmp="$(mktemp "${_ROLLBACK_REGISTRY}.XXXXXX")"
  TX="$BOOTSTRAP_TRANSACTION" TARGET="$target" awk -F '\t' \
    '!($1 == ENVIRON["TX"] && $3 == ENVIRON["TARGET"])' "$_ROLLBACK_REGISTRY" >"$tmp"
  mv -f -- "$tmp" "$_ROLLBACK_REGISTRY"
}
