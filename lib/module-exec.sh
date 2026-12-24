#!/usr/bin/env bash
# lib/module-exec.sh ID PHASE — runs one function of one module; started by
# runner_exec. Must stay free of `if`, `&&`, `||` around the final call, or bash
# would ignore `set -e` inside the module.
set -Eeuo pipefail

id="$1"
phase="$2"

# shellcheck source=lib/load.sh
. "$BOOTSTRAP_LIB/load.sh"

# The effective config is already in the environment.
# shellcheck disable=SC1090
. "$BOOTSTRAP_MODULES/$id.sh"

case "$phase" in
  check) ;; # a failing command only means "not satisfied"
  *) trap '[[ "$BASH_COMMAND" == return* ]] || log_error "$id $phase: command failed (rc=$?) at ${BASH_SOURCE[0]##*/}:$LINENO: $BASH_COMMAND"' ERR ;;
esac

"$(_module_function_name "$id" "$phase")"
