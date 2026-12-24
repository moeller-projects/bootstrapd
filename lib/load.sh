#!/usr/bin/env bash
# lib/load.sh — sources every library in dependency order.
# Needs BOOTSTRAP_LIB. Used by bootstrap.sh, module-exec.sh, and the tests.
set -Eeuo pipefail

: "${BOOTSTRAP_DRY_RUN:=0}" "${BOOTSTRAP_VERBOSE:=0}" "${BOOTSTRAP_DEBUG:=0}" "${BOOTSTRAP_FORCE:=0}" "${BOOTSTRAP_UPGRADE:=0}"

# shellcheck source=lib/system.sh
. "$BOOTSTRAP_LIB/system.sh"
# shellcheck source=lib/log.sh
. "$BOOTSTRAP_LIB/log.sh"
# shellcheck source=lib/fs.sh
. "$BOOTSTRAP_LIB/fs.sh"
# shellcheck source=lib/versions.sh
. "$BOOTSTRAP_LIB/versions.sh"
# shellcheck source=lib/network.sh
. "$BOOTSTRAP_LIB/network.sh"
# shellcheck source=lib/packages.sh
. "$BOOTSTRAP_LIB/packages.sh"
# shellcheck source=lib/users.sh
. "$BOOTSTRAP_LIB/users.sh"
# shellcheck source=lib/services.sh
. "$BOOTSTRAP_LIB/services.sh"
# shellcheck source=lib/firewall.sh
. "$BOOTSTRAP_LIB/firewall.sh"
# shellcheck source=lib/templates.sh
. "$BOOTSTRAP_LIB/templates.sh"
# shellcheck source=lib/rollback.sh
. "$BOOTSTRAP_LIB/rollback.sh"
# shellcheck source=lib/config.sh
. "$BOOTSTRAP_LIB/config.sh"
# shellcheck source=lib/ensure.sh
. "$BOOTSTRAP_LIB/ensure.sh"
# shellcheck source=lib/doctor.sh
. "$BOOTSTRAP_LIB/doctor.sh"
# shellcheck source=lib/runner.sh
. "$BOOTSTRAP_LIB/runner.sh"
