#!/usr/bin/env bash
# lib/runner.sh — module discovery, dependency-graph resolution, staged execution.
# Deps: log, fs, system, config, ensure (transitively).
set -Eeuo pipefail

# _module_id_from_filename FILE  → "10-base"
_module_id_from_filename()
{
  local f="$1" bn
  bn="$(basename -- "$f")"
  bn="${bn%.sh}"
  printf '%s\n' "$bn"
}

# _module_function_name ID SUFFIX  → "mod_10_base_description"
# Replaces dashes with underscores for valid bash identifiers.
_module_function_name()
{
  local id="$1" suffix="$2"
  local safe="${id//-/_}"
  printf 'mod_%s_%s\n' "$safe" "$suffix"
}

# _module_required_functions  → echoes the list of required function suffixes.
_module_required_functions()
{
  printf '%s\n' description stage dependencies check install validate rollback
}

# Discover modules in $BOOTSTRAP_MODULES, sorted by NN prefix.
# Echoes module IDs, one per line.
runner_discover_modules()
{
  local f id
  for f in "$BOOTSTRAP_MODULES"/*.sh; do
    [[ -e "$f" ]] || continue
    id="$(_module_id_from_filename "$f")"
    if [[ ! "$id" =~ ^[0-9]{2}- ]]; then
      log_warn "skipping module without NN- prefix: $f"
      continue
    fi
    printf '%s\n' "$id"
  done | sort
}

# Load (source) every module file directly from the modules directory.
# Idempotent: skips files without a NN- prefix and dedupes by ID.
runner_load_modules()
{
  local -A seen=()
  local f id
  for f in "$BOOTSTRAP_MODULES"/*.sh; do
    [[ -e "$f" ]] || continue
    id="$(_module_id_from_filename "$f")"
    if [[ ! "$id" =~ ^[0-9]{2}- ]]; then
      log_warn "skipping module without NN- prefix: $f"
      continue
    fi
    [[ -n "${seen[$id]:-}" ]] && {
      log_warn "duplicate module id: $id"
      continue
    }
    seen[$id]=1
    # shellcheck disable=SC1090
    . "$f"
    log_debug "loaded module: $id"
  done
}

# Validate that all required functions are defined for every module.
runner_validate_module_api()
{
  local -A seen=()
  local f id fn suf missing=0
  for f in "$BOOTSTRAP_MODULES"/*.sh; do
    [[ -e "$f" ]] || continue
    id="$(_module_id_from_filename "$f")"
    [[ ! "$id" =~ ^[0-9]{2}- ]] && continue
    [[ -n "${seen[$id]:-}" ]] && continue
    seen[$id]=1
    while read -r suf; do
      fn="$(_module_function_name "$id" "$suf")"
      if ! declare -F -- "$fn" >/dev/null; then
        log_error "module $id: missing function $fn"
        missing=1
      fi
    done < <(_module_required_functions)
  done
  return "$missing"
}

# Topological sort lives entirely in Bash below (runner_toposort_bash).
# The pure-Bash version handles our small graph (typically <30 modules) without
# needing a Python interpreter on the target.

# _module_dependencies ID  → space-separated dep IDs (resolved by sourcing the module's
# mod_NN_dependencies() function — but the runner sources all modules first, so this is just
# a function call).
_module_dependencies()
{
  local id="$1"
  local fn
  fn="$(_module_function_name "$id" "dependencies")"
  "$fn"
}

# Topological sort using a pure-Bash implementation (fallback if python3 is absent).
runner_toposort_bash()
{
  local id
  local ids=()
  while read -r id; do
    ids+=("$id")
  done
  [[ ${#ids[@]} -eq 0 ]] && return 0
  declare -A DEP
  for id in "${ids[@]}"; do
    DEP[$id]="$(_module_dependencies "$id")"
  done
  local placed=0 placed_max=${#ids[@]}
  declare -A PLACED
  local pass=0
  while ((placed < placed_max)); do
    ((pass++)) || true
    if ((pass > placed_max + 5)); then
      log_error "dependency cycle detected"
      return 1
    fi
    for id in "${ids[@]}"; do
      [[ -n "${PLACED[$id]:-}" ]] && continue
      local ready=1 d
      for d in ${DEP[$id]}; do
        if [[ -z "${PLACED[$d]:-}" ]] && [[ " ${ids[*]} " == *" $d "* ]]; then
          ready=0
          break
        fi
      done
      if ((ready)); then
        printf '%s\n' "$id"
        PLACED[$id]=1
        placed=$((placed + 1))
      fi
    done
  done
}

# runner_exec ID PHASE — runs one module function in its own bash process.
# `set -e` is ignored in any function called from `if`, `!`, `&&` or `||`, and
# that applies to everything below it. A separate process has no such caller, so
# the first failing command really stops the module. It also contains `die`,
# `cd`, and PATH changes.
runner_exec()
{
  local id="$1" phase="$2"
  export BOOTSTRAP_ROOT BOOTSTRAP_LIB BOOTSTRAP_MODULES BOOTSTRAP_STATE BOOTSTRAP_CONFIG
  export BOOTSTRAP_FILES BOOTSTRAP_ACTION_INPUT
  export BOOTSTRAP_DRY_RUN BOOTSTRAP_VERBOSE BOOTSTRAP_DEBUG BOOTSTRAP_FORCE BOOTSTRAP_UPGRADE
  export BOOTSTRAP_INTERACTIVE BOOTSTRAP_NON_INTERACTIVE
  # 8 is the lock; a daemon started by a module must not keep it.
  bash "$BOOTSTRAP_LIB/module-exec.sh" "$id" "$phase" 8>&-
}

# runner_module_selected ID STAGE — honours --only and --stage.
runner_module_selected()
{
  local id="$1" stage="$2"
  [[ -z "${BOOTSTRAP_STAGE:-}" || "$stage" == "$BOOTSTRAP_STAGE" ]] &&
    [[ -z "${BOOTSTRAP_ONLY:-}" || "$id" == "$BOOTSTRAP_ONLY" ]]
}

# runner_config_checksum ID — fingerprint of the config keys the module declares
# in mod_NN_name_config_keys, or of the whole config if it declares none.
runner_config_checksum()
{
  local fn
  fn="$(_module_function_name "$1" config_keys)"
  if declare -F -- "$fn" >/dev/null; then
    # shellcheck disable=SC2046
    bootstrap_config_checksum $("$fn")
  else
    bootstrap_config_checksum
  fi
}

# runner_module_checksum ID — fingerprint of the module and of the code and files
# it shares with others. A module that runs again for nothing changes nothing,
# but a fix in lib/ that no module picks up would never reach the server.
runner_module_checksum()
{
  {
    (cd "$BOOTSTRAP_LIB" && find . "$BOOTSTRAP_FILES" -type f -print0 | LC_ALL=C sort -z | xargs -0 cat --)
    cat -- "$BOOTSTRAP_MODULES/$1.sh"
  } | sha256sum | awk '{print $1}'
}

# runner_pending_reason ID — prints why install() has to run; prints nothing if
# the module is up to date.
runner_pending_reason()
{
  local id="$1"
  if ((BOOTSTRAP_FORCE)); then
    echo "forced"
    return
  fi
  case "$(runner_state_get "$id" status)" in
    ok | admin_validated | awaiting_admin_validation) ;;
    "")
      echo "not applied yet"
      return
      ;;
    *)
      echo "last run did not complete"
      return
      ;;
  esac
  if [[ "$(runner_state_get "$id" module_checksum)" != "$(runner_module_checksum "$id")" ]]; then
    echo "bootstrapd changed"
  elif [[ "$(runner_state_get "$id" config_checksum)" != "$(runner_config_checksum "$id")" ]]; then
    echo "its configuration changed"
  elif ! runner_exec "$id" check >&2; then
    echo "the system drifted"
  fi
}

# Without a full run nothing guarantees that prerequisites are in place.
runner_dependencies_met()
{
  local id="$1" dep missing=""
  [[ -n "${BOOTSTRAP_ONLY:-}${BOOTSTRAP_STAGE:-}" ]] || return 0
  for dep in $(_module_dependencies "$id"); do
    case "$(runner_state_get "$dep" status)" in
      "" | failed) missing+=" $dep" ;;
    esac
  done
  [[ -n "$missing" ]] || return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_warn "$id needs modules that are not applied yet:$missing"
    return 0
  fi
  log_error "$id needs modules that are not applied yet:$missing"
  return 1
}

# runner_upgrades ID — true if --upgrade was given and the module has something to
# upgrade, in its optional function mod_NN_name_upgrade.
runner_upgrades()
{
  ((BOOTSTRAP_UPGRADE)) && declare -F -- "$(_module_function_name "$1" upgrade)" >/dev/null
}

# Run a single module end to end.
runner_run_module()
{
  local id="$1"
  local -a phases=()
  local desc stage reason
  desc="$("$(_module_function_name "$id" description)")"
  stage="$("$(_module_function_name "$id" stage)")"

  if ! runner_module_selected "$id" "$stage"; then
    log_debug "skipping $id (not selected)"
    return 0
  fi

  log_step "module $id (stage $stage): $desc"

  runner_dependencies_met "$id" || return 1
  if [[ "$stage" == "2" ]] && ! runner_safety_prerequisite; then
    log_error "refusing to run $id: login as ${ADMIN_USER:-the admin user} is not confirmed"
    return 1
  fi

  reason="$(runner_pending_reason "$id")"
  if [[ -n "$reason" ]]; then
    phases+=(install)
  fi
  if runner_upgrades "$id"; then
    phases+=(upgrade)
    reason="${reason:-upgrade requested}"
  fi
  if [[ -z "$reason" ]]; then
    log_success "$id is up to date"
    return 0
  fi
  log_info "$id: $reason"

  local phase
  if ((BOOTSTRAP_DRY_RUN)); then
    for phase in "${phases[@]}"; do
      if ! runner_exec "$id" "$phase"; then
        log_error "$id dry run failed"
        return 1
      fi
    done
    log_success "$id would be applied ($reason)"
    return 0
  fi

  rm -f -- "${BOOTSTRAP_STATE:?}/.skipped"
  bootstrap_transaction_begin "$id"
  for phase in "${phases[@]}" validate; do
    if ! runner_exec "$id" "$phase"; then
      log_error "$id $phase failed; undoing its changes"
      bootstrap_transaction_abort || log_warn "$id: some changes could not be undone; to retry: rollback $id"
      runner_exec "$id" rollback || log_warn "$id rollback hook failed"
      runner_record_state "$id" failed
      return 1
    fi
  done
  bootstrap_transaction_commit

  if [[ -e "$BOOTSTRAP_STATE/.skipped" ]]; then
    rm -f -- "${BOOTSTRAP_STATE:?}/.skipped"
    runner_record_state "$id" partial
    log_warn "$id done, except for the actions you skipped"
    return 0
  fi
  # 20-users records its own status, which gates stage 2.
  case "$(runner_state_get "$id" status)" in
    admin_validated | awaiting_admin_validation) ;;
    *) runner_record_state "$id" ok ;;
  esac
  log_success "$id done"
}

# --- state files ---

# runner_state_get ID KEY
runner_state_get()
{
  local path="$BOOTSTRAP_STATE/$1.state"
  [[ -r "$path" ]] || return 0
  sed -n "s/^$2=//p" "$path" | tail -n 1
}

# runner_record_state ID STATUS [KEY=VALUE...]
runner_record_state()
{
  local id="$1" status="$2"
  shift 2
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  {
    printf 'status=%s\n' "$status"
    printf 'installed_at=%s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf 'module_checksum=%s\n' "$(runner_module_checksum "$id")"
    printf 'config_checksum=%s\n' "$(runner_config_checksum "$id")"
    if (($#)); then
      printf '%s\n' "$@"
    fi
  } >"$BOOTSTRAP_STATE/${id}.state"
}

# The gate in front of stage 2: root login may only be disabled once the admin
# user is known to work. --force does not bypass it.
runner_safety_prerequisite()
{
  case "$(runner_state_get 20-users status)" in
    admin_validated) return 0 ;;
    awaiting_admin_validation)
      if ((BOOTSTRAP_DRY_RUN)); then
        log_info "would ask you to confirm the login as $ADMIN_USER"
        return 0
      fi
      admin_access_confirm || return 1
      sed -i 's/^status=.*/status=admin_validated/' "$BOOTSTRAP_STATE/20-users.state"
      ;;
    *)
      if ((BOOTSTRAP_DRY_RUN)); then
        log_info "would ask you to confirm the login as $ADMIN_USER"
        return 0
      fi
      log_error "20-users has not been applied"
      return 1
      ;;
  esac
}

# Only one run may change the system at a time.
runner_lock()
{
  ((BOOTSTRAP_DRY_RUN)) && return 0
  exec 8>"$BOOTSTRAP_STATE/.lock"
  if ! flock -n 8; then
    log_error "another bootstrapd run is in progress"
    return 1
  fi
}

runner_preflight()
{
  bootstrap_system_supported || return 1
  bootstrap_system_require_root || return 1
  log_info "distro=$(bootstrap_system_distro) version=$(bootstrap_system_version) arch=$(bootstrap_system_arch)"
  net_wait_online 30 || {
    log_error "no internet after 30s"
    return 1
  }
  net_dns_resolves deb.debian.org || net_dns_resolves archive.ubuntu.com ||
    {
      log_error "DNS resolution failed"
      return 1
    }
  # The first run installs most of it. Later ones must work on a fuller disk.
  local disk needed=5
  [[ -z "$(runner_state_get 10-base status)" ]] || needed=1
  disk="$(df --output=avail -BG / | awk 'NR==2 {gsub("G",""); print $1}')"
  ((disk >= needed)) || {
    log_error "less than $needed GiB free on /"
    return 1
  }
  # A "1 GB" server reports a little less than 1024 MiB.
  local mem
  mem="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
  ((mem >= 900)) || {
    log_error "less than 1 GiB RAM"
    return 1
  }
  log_success "preflight ok (${disk}G disk free, ${mem} MiB RAM)"
}

# runner_plan — loads every module and sets RUNNER_ORDER to their IDs in
# dependency order.
runner_plan()
{
  RUNNER_ORDER=()
  local ids ordered
  ids="$(runner_discover_modules)"
  if [[ -z "$ids" ]]; then
    log_warn "no modules found in $BOOTSTRAP_MODULES"
    return 0
  fi
  runner_load_modules || return 1
  runner_validate_module_api || return 1
  if ! ordered="$(runner_toposort_bash <<<"$ids")" || [[ -z "$ordered" ]]; then
    log_error "toposort failed"
    return 1
  fi
  mapfile -t RUNNER_ORDER <<<"$ordered"
}

runner_run_all()
{
  bootstrap_log_init
  bootstrap_config_load
  bootstrap_config_validate || return 1
  bootstrap_config_summary
  runner_preflight || return 1
  runner_lock || return 1
  runner_plan || return 1

  local id selected=0
  log_info "execution plan: ${RUNNER_ORDER[*]}"
  for id in "${RUNNER_ORDER[@]}"; do
    if runner_module_selected "$id" "$("$(_module_function_name "$id" stage)")"; then
      selected=1
    fi
  done
  if ((!selected)); then
    log_error "no module matches --only '${BOOTSTRAP_ONLY:-}' --stage '${BOOTSTRAP_STAGE:-}' (available: ${RUNNER_ORDER[*]:-none})"
    return 1
  fi

  # Ctrl-C and a dropped connection end the running module, which then counts as
  # failed. The runner itself survives to undo the module's changes.
  trap 'log_warn "interrupted"' INT TERM HUP

  local rc=0
  # A for loop, not `while read`: modules and prompts need the real stdin.
  for id in "${RUNNER_ORDER[@]}"; do
    if ! runner_run_module "$id"; then
      rc=1
      log_error "stopped at $id; fix the cause and run apply again"
      break
    fi
  done
  trap - INT TERM HUP

  if ((rc == 0)); then
    log_done "bootstrap complete"
    bootstrap_system_warn_restart
  fi
  return "$rc"
}

# runner_rollback_all [MODULE] — undoes recorded changes, dependents first.
runner_rollback_all()
{
  local target="${1:-}" i id rc=0 found=0
  bootstrap_log_init
  bootstrap_config_load
  runner_lock || return 1
  runner_plan || return 1
  log_step "rolling back ${target:-everything}"
  # Rolling back SSH or Tailscale can cut the connection. That must not leave the
  # server half undone, so the commands that run from here ignore it as well.
  # Ctrl-C ends the current step, and the ones after it are kept for next time.
  trap '' HUP
  trap '_ROLLBACK_STOP=1' INT TERM
  for ((i = ${#RUNNER_ORDER[@]} - 1; i >= 0; i--)); do
    id="${RUNNER_ORDER[i]}"
    [[ -z "$target" || "$id" == "$target" ]] || continue
    found=1
    log_info "rolling back module $id"
    replay_rollback "$id" || rc=1
    if ((BOOTSTRAP_DRY_RUN)); then
      continue
    fi
    runner_exec "$id" rollback || {
      log_warn "rollback hook failed: $id"
      rc=1
    }
    rm -f -- "${BOOTSTRAP_STATE:?}/${id:?}.state"
    ((!_ROLLBACK_STOP)) || break
  done
  trap - INT TERM HUP
  if ((_ROLLBACK_STOP)); then
    log_error "stopped at $id; the changes that are left are kept: run rollback again to undo them"
    return 1
  fi
  if ((!found)); then
    log_error "no such module: $target (available: ${RUNNER_ORDER[*]:-none})"
    return 1
  fi
  # Records made outside a module.
  if [[ -z "$target" ]]; then
    replay_rollback || rc=1
  fi
  if ((rc == 0)); then
    log_done "rollback complete"
  else
    log_error "rollback finished with errors; see $BOOTSTRAP_STATE/bootstrap.log"
    log_error "the failed steps are kept: fix the cause and run rollback again"
  fi
  return "$rc"
}
