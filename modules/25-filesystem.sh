#!/usr/bin/env bash
# modules/25-filesystem.sh — Stage 1: shared /srv hierarchy.
#
# $SRV_ROOT is the single source of truth for shared runtime data:
#   workspace/   human-readable working area, owned by admin
#   repos/       shared git checkouts. Only admin may write here: a repository can
#                contain hooks, which run with the rights of whoever uses it
#   cache/       package/build cache shared across users
#   artifacts/   build outputs, container images, model snapshots
#   logs/        service logs (besides /var/log)
#   backups/     framework + per-module backups (rsync-friendly), root only
#   models/      LLM weights, fine-tunes (agent-owned)
#
# Per-user dotfiles and personal repos stay under /home/<user>.
# This module sets owner and mode of these directories, not of their contents.
set -Eeuo pipefail

mod_25_filesystem_description()
{
  echo "Create /srv hierarchy with role-based ownership"
}
mod_25_filesystem_stage()
{
  echo "1"
}
mod_25_filesystem_dependencies()
{
  echo "20-users"
}
mod_25_filesystem_config_keys()
{
  echo "SRV_ROOT ADMIN_USER DEPLOY_USER AGENT_USER"
}

# One "<path> <mode> <owner>" per line.
_srv_layout()
{
  cat <<EOS
$SRV_ROOT                  0755 root:root
$SRV_ROOT/workspace        0775 $ADMIN_USER:$ADMIN_USER
$SRV_ROOT/repos            0755 $ADMIN_USER:$ADMIN_USER
$SRV_ROOT/cache            0775 $ADMIN_USER:$ADMIN_USER
$SRV_ROOT/artifacts        0775 $ADMIN_USER:$ADMIN_USER
$SRV_ROOT/logs             0775 $ADMIN_USER:$ADMIN_USER
$SRV_ROOT/backups          0700 root:root
$SRV_ROOT/models           0750 $AGENT_USER:$AGENT_USER
$SRV_ROOT/agent            0750 $AGENT_USER:$AGENT_USER
$SRV_ROOT/agent/workspace  0750 $AGENT_USER:$AGENT_USER
$SRV_ROOT/agent/cache      0750 $AGENT_USER:$AGENT_USER
$SRV_ROOT/agent/logs       0750 $AGENT_USER:$AGENT_USER
$SRV_ROOT/agent/models     0750 $AGENT_USER:$AGENT_USER
EOS
}

mod_25_filesystem_check()
{
  local path mode owner
  while read -r path mode owner; do
    [[ "0$(fs_permission "$path")" == "$mode $owner" ]] || return 1
  done < <(_srv_layout)
}

mod_25_filesystem_install()
{
  local -a layout=()
  local entry path mode owner home sub
  mapfile -t layout < <(_srv_layout)
  for entry in "${layout[@]}"; do
    read -r path mode owner <<<"$entry"
    ensure_directory "$path" "$mode" "$owner"
  done

  # An agent account that existed before keeps its home. Link the runtime
  # directories there for tools that expect them in $HOME.
  if user_exists "$AGENT_USER"; then
    home="$(user_home "$AGENT_USER")"
    if [[ "$home" != "$SRV_ROOT/agent" && -d "$home" ]]; then
      for sub in workspace cache logs models; do
        ensure_symlink "$home/$sub" "$SRV_ROOT/agent/$sub"
      done
    fi
  fi
}

mod_25_filesystem_validate()
{
  if ! mod_25_filesystem_check; then
    log_error "owner or mode below $SRV_ROOT is not as expected"
    return 1
  fi
}

mod_25_filesystem_rollback()
{
  # The rollback registry removes directories this module created, but only
  # while they are empty.
  :
}
