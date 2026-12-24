#!/usr/bin/env bash
# modules/20-users.sh — Stage 1: least-privilege user model.
#
# root    : bootstrap + emergency only. SSH disabled in stage 2.
# admin   : primary operator. SSH + passwordless sudo + dev environment.
# deploy  : CI/CD. Restricted sudo, no interactive shell by default.
# agent   : AI tooling runtime. nologin, no SSH, no sudo, owned workspace.
#
# Safety contract: this module ends with status=awaiting_admin_validation. The
# runner asks for a confirmed admin login before stage 2 and only then records
# admin_validated (see admin_access_confirm in lib/users.sh).
#
# The admin account, its SSH keys and its sudo rule are never rolled back: once
# root login is disabled they are the only way in.
set -Eeuo pipefail

mod_20_users_description()
{
  echo "Create least-privilege admin/deploy/agent users, SSH keys, sudo"
}
mod_20_users_stage()
{
  echo "1"
}
mod_20_users_dependencies()
{
  echo "10-base"
}
mod_20_users_config_keys()
{
  echo "ADMIN_USER DEPLOY_USER AGENT_USER AGENT_MEMORY_MAX SSH_PUBLIC_KEYS DEPLOY_SUDO_RESTRICTED DEPLOY_SSH_ENABLED SRV_ROOT"
}

# --- sudoers snippets ---

_sudoers_admin()
{
  printf '# bootstrapd: full sudo for %s\n%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$ADMIN_USER" "$ADMIN_USER"
}

# The arguments are regular expressions (sudo 1.9.10+). A plain "restart *"
# would also match options such as --root=/elsewhere.
_sudoers_deploy()
{
  if ! bootstrap_config_bool DEPLOY_SUDO_RESTRICTED; then
    printf '# bootstrapd: full sudo for %s (DEPLOY_SUDO_RESTRICTED=false)\n%s ALL=(ALL:ALL) NOPASSWD: ALL\n' \
      "$DEPLOY_USER" "$DEPLOY_USER"
    return
  fi
  # The last rule that matches wins. Services only: restarting reboot.target
  # reboots the server. No template instances either: podman-kube@FILE runs
  # whatever FILE says as root.
  cat <<EOS
# bootstrapd: restricted sudo for $DEPLOY_USER (CI/CD only)
$DEPLOY_USER ALL=(root) NOPASSWD: /usr/bin/systemctl ^(reload|restart) [A-Za-z0-9][A-Za-z0-9_-]*([.]service)?\$
$DEPLOY_USER ALL=(root) !/usr/bin/systemctl ^(reload|restart) (systemd-.*|initrd-.*|packagekit.*|debug-shell|emergency|rescue)([.]service)?\$
$DEPLOY_USER ALL=(root) NOPASSWD: /usr/bin/podman ^pull [a-z0-9][A-Za-z0-9._/@:-]*\$
$DEPLOY_USER ALL=(root) NOPASSWD: /usr/local/bin/deploy-*
EOS
}

# --- user creation ---

_create_service_user()
{
  local name="$1" home="$2" shell="$3" cmd
  if ! user_exists "$name"; then
    printf -v cmd 'user_remove_account %q' "$name"
    register_rollback "$name" "$cmd"
  fi
  service_account_remember "$name"
  ensure_user "$name" "$home" "$shell"
  if ((!BOOTSTRAP_DRY_RUN)) && ! _password_locked "$name"; then
    bootstrap_action_confirm "lock the password of $name" 0
    passwd -l "$name" >/dev/null
  fi
}

# T3 Code and what it starts. If they need more, the kernel ends one of them
# instead of slowing the whole server down.
_agent_limits()
{
  cat <<EOS
# Managed by bootstrapd, see AGENT_MEMORY_MAX in bootstrap.conf.
[Slice]
MemoryMax=$AGENT_MEMORY_MAX
EOS
}

_limit_agent()
{
  user_exists "$AGENT_USER" || return 0
  ENSURE_CHANGED=0
  ensure_file "$(user_limits_file "$AGENT_USER")" "$(_agent_limits)"$'\n'
  if ((ENSURE_CHANGED)); then
    systemctl daemon-reload
  fi
}

# agent's home does not depend on its name, so a new agent user gets the files of
# the one before, such as T3 Code and its threads.
_hand_over_agent_files()
{
  local former="$1" dir undo
  for dir in "$SRV_ROOT/agent" "$SRV_ROOT/models"; do
    [[ -d "$dir" && -n "$(find "$dir" -user "$former" -print -quit)" ]] || continue
    log_info "giving the files of $former in $dir to $AGENT_USER"
    bootstrap_action_confirm "give the files of $former in $dir to $AGENT_USER" 1
    ((BOOTSTRAP_ACTION_SKIPPED || BOOTSTRAP_DRY_RUN)) && continue
    printf -v undo 'chown -Rh --from=%q %q -- %q' "$AGENT_USER" "$former:$(id -gn -- "$former")" "$dir"
    register_rollback "$dir" "$undo"
    # -h and --from: nothing that the former user links to changes hands.
    chown -Rh --from="$former" "$AGENT_USER:$(id -gn -- "$AGENT_USER")" -- "$dir"
  done
}

_password_locked()
{
  [[ "$(passwd -S "$1" 2>/dev/null | awk '{print $2}')" == L* ]]
}

_deploy_shell()
{
  if bootstrap_config_bool DEPLOY_SSH_ENABLED; then
    echo /bin/bash
  else
    echo /usr/sbin/nologin
  fi
}

# Identifies whose login was confirmed, so that only a new admin user or new
# keys ask for another confirmation.
_admin_fingerprint()
{
  bootstrap_config_checksum ADMIN_USER SSH_PUBLIC_KEYS
}

# --- main entrypoints ---

mod_20_users_check()
{
  local key keys user
  user_exists "$ADMIN_USER" || return 1
  user_exists "$AGENT_USER" || return 1
  user_exists "$DEPLOY_USER" || return 1
  [[ "$(user_shell "$DEPLOY_USER")" == "$(_deploy_shell)" ]] || return 1
  if ! bootstrap_config_bool DEPLOY_SSH_ENABLED; then
    ! ssh_has_managed_keys "$DEPLOY_USER" || return 1
  fi
  for user in $(former_service_accounts); do
    ! service_account_open "$user" || return 1
  done
  ! user_home_open "$ADMIN_USER" && ! user_home_open "$DEPLOY_USER" || return 1
  [[ "$(cat "$(user_limits_file "$AGENT_USER")" 2>/dev/null)" == "$(_agent_limits)" ]] || return 1
  user_can_sudo "$ADMIN_USER" || return 1
  [[ "$(cat "$SUDOERS_DIR/$DEPLOY_USER" 2>/dev/null)" == "$(_sudoers_deploy)" ]] || return 1
  keys="$(cat -- "$(user_home "$ADMIN_USER")/.ssh/authorized_keys")" || return 1
  while IFS= read -r key; do
    grep -xF -- "$key" <<<"$keys" >/dev/null || return 1
  done < <(ssh_configured_keys)
}

mod_20_users_install()
{
  local -a keys=()
  local user
  mapfile -t keys < <(ssh_configured_keys)

  ensure_group "$ADMIN_USER"
  ensure_user "$ADMIN_USER" "/home/$ADMIN_USER" "$(_admin_shell)"
  ensure_user_in_group "$ADMIN_USER" sudo
  _create_service_user "$DEPLOY_USER" "/home/$DEPLOY_USER" "$(_deploy_shell)"
  _create_service_user "$AGENT_USER" "$SRV_ROOT/agent" /usr/sbin/nologin

  for user in $(former_service_accounts); do
    service_account_close "$user"
    _hand_over_agent_files "$user"
  done

  _limit_agent

  # Otherwise agent could read files such as ~/.env.
  ensure_home_private "$ADMIN_USER"
  ensure_home_private "$DEPLOY_USER"

  # agent NEVER gets SSH keys — sandbox by construction.
  if ((${#keys[@]})); then
    ssh_install_authorized_keys "$ADMIN_USER" "${keys[@]}"
    if bootstrap_config_bool DEPLOY_SSH_ENABLED; then
      ssh_install_authorized_keys "$DEPLOY_USER" "${keys[@]}"
    fi
  fi
  if ! bootstrap_config_bool DEPLOY_SSH_ENABLED; then
    ssh_remove_authorized_keys "$DEPLOY_USER"
  fi

  sudoers_install_snippet "$ADMIN_USER" "$(_sudoers_admin)"
  sudoers_install_snippet "$DEPLOY_USER" "$(_sudoers_deploy)"
  ensure_permission /etc/sudoers 0440 root:root
  _keep_admin_access_on_rollback

  local status=awaiting_admin_validation
  if [[ "$(runner_state_get 20-users status)" == "admin_validated" &&
  "$(runner_state_get 20-users admin_fingerprint)" == "$(_admin_fingerprint)" ]]; then
    status=admin_validated
  fi
  runner_record_state 20-users "$status" "admin_fingerprint=$(_admin_fingerprint)"
}

# An admin who switched to zsh (ENABLE_ZSH_DEFAULT or chsh) keeps it.
_admin_shell()
{
  local shell=""
  if user_exists "$ADMIN_USER"; then
    shell="$(user_shell "$ADMIN_USER")"
  fi
  if [[ -x "$shell" && "$shell" != */nologin && "$shell" != */false ]]; then
    printf '%s\n' "$shell"
  else
    echo /bin/bash
  fi
}

_keep_admin_access_on_rollback()
{
  ((BOOTSTRAP_DRY_RUN)) && return 0
  local home path
  home="$(user_home "$ADMIN_USER")"
  for path in "$home/.ssh" "$home/.ssh/authorized_keys" "$SUDOERS_DIR/$ADMIN_USER"; do
    rollback_forget_target "$path"
  done
}

mod_20_users_validate()
{
  local rc=0 shell
  admin_access_check || rc=1

  shell="$(user_shell "$AGENT_USER")"
  if [[ "$shell" != "/usr/sbin/nologin" ]]; then
    log_error "$AGENT_USER must have a nologin shell (is $shell)"
    rc=1
  fi
  _password_locked "$AGENT_USER" || {
    log_error "$AGENT_USER password must be locked"
    rc=1
  }
  if [[ -e "$(user_home "$AGENT_USER")/.ssh/authorized_keys" ]]; then
    log_error "$AGENT_USER has authorized_keys — sandbox violation"
    rc=1
  fi
  if user_can_sudo "$AGENT_USER"; then
    log_error "$AGENT_USER can use sudo — sandbox violation"
    rc=1
  fi
  if ! bootstrap_config_bool DEPLOY_SUDO_RESTRICTED; then
    log_warn "$DEPLOY_USER has unrestricted sudo — review policy"
  fi
  return "$rc"
}

mod_20_users_rollback()
{
  # Accounts that this module created and files it changed are in the rollback
  # registry. Home directories and the admin's access stay.
  systemctl daemon-reload
}
