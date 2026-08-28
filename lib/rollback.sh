#!/usr/bin/env bash
# lib/rollback.sh — action confirmation and transaction-scoped rollback.
# Deps: log, fs.
set -Eeuo pipefail

_ROLLBACK_REGISTRY="${BOOTSTRAP_STATE:-/tmp}/rollback.tsv"
: "${BOOTSTRAP_INTERACTIVE:=0}"
: "${BOOTSTRAP_NON_INTERACTIVE:=0}"
: "${BOOTSTRAP_DRY_RUN:=0}"
BOOTSTRAP_TRANSACTION="${BOOTSTRAP_TRANSACTION:-}"
export BOOTSTRAP_ACTION_SKIPPED=0
# bootstrap_action_confirm LABEL [reversible]
bootstrap_action_confirm()
{
  local label="$1" reversible="${2:-1}" answer input_fd="${BOOTSTRAP_ACTION_INPUT:-0}"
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

  while IFS= read -r answer <&"$input_fd"; do
    case "${answer,,}" in
      y | yes)
        return 0
        ;;
      s | skip)
        if [[ "$reversible" == "1" ]]; then
          BOOTSTRAP_ACTION_SKIPPED=1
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
  mkdir -p "$BOOTSTRAP_STATE"
  local stamp
  stamp="$(date -u +'%Y%m%dT%H%M%S')"
  BOOTSTRAP_TRANSACTION="${module}.${stamp}.$$.$RANDOM"
  export BOOTSTRAP_TRANSACTION
  : >>"$_ROLLBACK_REGISTRY"
}

register_rollback()
{
  local target="$1" cmd="$2"
  [[ -n "${BOOTSTRAP_STATE:-}" ]] || return 0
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
# Transaction records are selected exactly. Legacy records retain module filtering.
replay_rollback()
{
  local selector="${1:-}"
  [[ -f "$_ROLLBACK_REGISTRY" ]] || return 0

  local a b c d tx ts target cmd bk resolved failed=0
  while IFS=$'\t' read -r a b c d; do
    [[ -n "$a" ]] || continue
    if [[ -n "$d" ]]; then
      tx="$a"
      ts="$b"
      target="$c"
      cmd="$d"
      [[ -z "$selector" || "$tx" == "$selector" ]] || continue
    else
      tx=""
      ts="$a"
      target="$b"
      cmd="$c"
      [[ -z "$selector" || "$target" == *"$selector"* ]] || continue
    fi

    bk="$(fs_find_latest_backup_for "$target")"
    resolved="${cmd//<backup>/$bk}"
    log_info "rolling back: $target"
    if ((BOOTSTRAP_DRY_RUN)); then
      log_info "would: $resolved"
    elif eval "$resolved" 2>/dev/null; then
      :
    else
      log_warn "rollback step failed (continuing): $target"
      failed=1
    fi
  done < <(tac "$_ROLLBACK_REGISTRY")

  return "$failed"
}

bootstrap_transaction_clear()
{
  local transaction="${1:-${BOOTSTRAP_TRANSACTION:-}}"
  [[ -n "$transaction" && -f "$_ROLLBACK_REGISTRY" ]] || return 0
  local tmp
  tmp="$(mktemp "${_ROLLBACK_REGISTRY}.XXXXXX")"
  awk -F '\t' -v tx="$transaction" '$1 != tx' "$_ROLLBACK_REGISTRY" >"$tmp"
  mv -f -- "$tmp" "$_ROLLBACK_REGISTRY"
}

bootstrap_transaction_commit()
{
  local transaction="${BOOTSTRAP_TRANSACTION:-}"
  [[ -n "$transaction" ]] || return 0
  bootstrap_transaction_clear "$transaction"
  BOOTSTRAP_TRANSACTION=""
  export BOOTSTRAP_TRANSACTION
}

bootstrap_transaction_abort()
{
  local transaction="${BOOTSTRAP_TRANSACTION:-}" rc=0
  [[ -n "$transaction" ]] || return 0
  replay_rollback "$transaction" || rc=1
  bootstrap_transaction_clear "$transaction"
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
  find "$BOOTSTRAP_STATE/backups/$bucket" -type f -name "$(basename -- "$target").*" 2>/dev/null |
    sort -r | sed -n '1p'
}

bootstrap_rollback_clear()
{
  rm -f -- "$_ROLLBACK_REGISTRY"
}
