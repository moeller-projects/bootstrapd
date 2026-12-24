#!/usr/bin/env bash
# lib/users.sh — user/group helpers used by ensure_user/ensure_group and the users module.
# Deps: log, fs, rollback, ensure, services (at call time).
set -Eeuo pipefail

user_exists()
{
  id -u -- "$1" >/dev/null 2>&1
}
# user_home NAME, user_shell NAME — empty if the user does not exist.
user_home()
{
  {
    getent passwd "$1" || true
  } | cut -d: -f6
}
user_shell()
{
  {
    getent passwd "$1" || true
  } | cut -d: -f7
}
group_exists()
{
  getent group "$1" >/dev/null
}

user_create()
{
  local name="$1" home="${2:-/home/$1}" shell="${3:-/bin/bash}"
  if user_exists "$name"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would useradd --create-home --home $home --shell $shell $name"
    return 0
  fi
  local -a args=(--create-home --home-dir "$home" --shell "$shell")
  if group_exists "$name"; then
    args+=(--gid "$name")
  fi
  useradd "${args[@]}" "$name"
}

# user_remove_account NAME — removes the account but never its home directory.
user_remove_account()
{
  local name="$1"
  user_exists "$name" || return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would userdel $name"
    return 0
  fi
  # userdel refuses while the user has processes. Give sessions a moment to end,
  # then stop what is left: processes must not outlive their account.
  loginctl disable-linger "$name" 2>/dev/null || true
  loginctl terminate-user "$name" 2>/dev/null || true
  local i
  for ((i = 0; i < 20; i++)); do
    pgrep -u "$name" >/dev/null || break
    ((i < 10)) || pkill -KILL -u "$name" || true
    sleep 0.5
  done
  userdel -- "$name"
}

group_create()
{
  local name="$1"
  group_exists "$name" && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would groupadd $name"
    return 0
  fi
  groupadd "$name"
}

user_add_to_group()
{
  local user="$1" group="$2"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would usermod -aG $group $user"
    return 0
  fi
  usermod -aG "$group" "$user"
}

# user_run USER COMMAND... — runs COMMAND as USER with that user's HOME, from a
# directory everyone can read.
user_run()
{
  local user="$1" uid runtime=()
  shift
  # With lingering on, this lets rootless Podman reach the user's systemd.
  uid="$(id -u "$user" 2>/dev/null)" || uid=""
  if [[ -n "$uid" && -d "/run/user/$uid" ]]; then
    runtime=(env "XDG_RUNTIME_DIR=/run/user/$uid")
  fi
  (cd / && sudo -n -H -u "$user" -- "${runtime[@]}" "$@")
}

# user_run_managed USER COMMAND... — user_run for a command that talks to the
# user's systemd. That runs only while the user is logged in or lingers, so
# lingering is switched on for as long as the command needs it.
user_run_managed()
{
  local user="$1" i state="" borrowed=0 rc=0 uid
  uid="$(id -u -- "$user")"
  # Starting it again while logind still ends the last session does not work.
  for ((i = 0; i < 180; i++)); do
    state="$(loginctl show-user "$user" -p State --value 2>/dev/null)" || state=""
    [[ "$state" == closing ]] || break
    sleep 0.5
  done
  if [[ -z "$state" ]]; then
    loginctl enable-linger "$user" || return 1
    borrowed=1
  fi
  for ((i = 0; i < 60; i++)); do
    [[ ! -S "/run/user/$uid/systemd/private" ]] || break
    sleep 0.5
  done
  user_run "$@" || rc=$?
  ((!borrowed)) || loginctl disable-linger "$user"
  return "$rc"
}

# user_service_stop USER UNIT — stops a user service. Nothing to do if the account
# or its systemd is gone.
user_service_stop()
{
  ! user_run "$1" systemctl --user is-active --quiet "$2" 2>/dev/null ||
    user_run "$1" systemctl --user stop "$2"
}

# ensure_linger USER — lets the user's services run without an open session.
ensure_linger()
{
  local user="$1"
  if user_lingers "$user"; then
    return 0
  fi
  log_info "enabling linger for $user"
  bootstrap_action_confirm "enable login linger for $user" 1 || return 1
  ((BOOTSTRAP_DRY_RUN || BOOTSTRAP_ACTION_SKIPPED)) && return 0
  register_rollback "$user" "! user_exists $user || loginctl disable-linger $user"
  loginctl enable-linger "$user"
}

# user_home_open NAME — true if other users can look into the home directory.
# useradd makes it so on Debian 12. Homes outside /home, such as /var/www of
# www-data, may have to be open.
user_home_open()
{
  local home mode
  home="$(user_home "$1")"
  [[ "$home" == /home/* && -d "$home" ]] || return 1
  mode="$(stat -Lc '%a' -- "$home")"
  ((8#$mode & 8#007))
}

# ensure_home_private NAME
ensure_home_private()
{
  local home mode
  user_home_open "$1" || return 0
  home="$(user_home "$1")"
  mode="$(stat -Lc '%a' -- "$home")"
  ensure_permission "$home" "$(printf '0%o' $((8#$mode & 8#770)))"
}

# --- former service accounts ---
# state/service-accounts lists every account that has been DEPLOY_USER or
# AGENT_USER, so that a new name in the config does not leave the old one open.

# service_account_remember NAME
service_account_remember()
{
  local list="$BOOTSTRAP_STATE/service-accounts" cmd
  if ((BOOTSTRAP_DRY_RUN)) || grep -qxF -- "$1" "$list" 2>/dev/null; then
    return 0
  fi
  printf -v cmd 'service_account_forget %q' "$1"
  register_rollback "$1" "$cmd"
  printf '%s\n' "$1" >>"$list"
}

service_account_forget()
{
  local list="$BOOTSTRAP_STATE/service-accounts"
  [[ -f "$list" ]] || return 0
  sed -i "/^$1\$/d" "$list"
  [[ -s "$list" ]] || rm -f -- "$list"
}

# former_service_accounts — lists the ones that exist but have no role any more.
former_service_accounts()
{
  local name
  [[ -f "$BOOTSTRAP_STATE/service-accounts" ]] || return 0
  while IFS= read -r name; do
    if [[ "$name" != "$ADMIN_USER" && "$name" != "$DEPLOY_USER" && "$name" != "$AGENT_USER" ]] &&
      user_exists "$name"; then
      printf '%s\n' "$name"
    fi
  done <"$BOOTSTRAP_STATE/service-accounts"
}

user_lingers()
{
  [[ "$(loginctl show-user "$1" -p Linger --value 2>/dev/null)" == "yes" ]]
}

# service_account_open NAME — true if it still has keys from bootstrapd, or a
# session or user services that have not ended: sshd refuses only new logins.
service_account_open()
{
  local state
  ssh_has_managed_keys "$1" && return 0
  state="$(loginctl show-user "$1" -p State --value 2>/dev/null)" || return 1
  [[ -n "$state" && "$state" != closing ]]
}

# user_give_files FROM TO DIR — everything below DIR that belongs to FROM becomes
# TO's. Nothing to do if DIR or one of the accounts is gone.
user_give_files()
{
  [[ -d "$3" ]] && user_exists "$1" && user_exists "$2" || return 0
  # -h and --from: nothing that FROM links to changes hands.
  chown -Rh --from="$1" "$2:$(id -gn -- "$2")" -- "$3"
}

# user_limits_file NAME — systemd settings for everything that runs as the user
# in a session or as a user service.
user_limits_file()
{
  printf '%s/user-%s.slice.d/50-bootstrapd.conf\n' "${SYSTEMD_DIR:-/etc/systemd/system}" "$(id -u -- "$1")"
}

# service_account_close NAME — removes the keys and ends sessions and user
# services. System services that somebody runs as this user are left alone, and so
# are the account and its files. sshd refuses it too, see 30-security.
service_account_close()
{
  local user="$1" i
  ensure_file_absent "$(user_limits_file "$user")"
  service_account_open "$user" || return 0
  log_warn "$user is no longer DEPLOY_USER or AGENT_USER: ending its SSH access and its services. The account stays; to delete it: userdel $user"
  ssh_remove_authorized_keys "$user"
  bootstrap_action_confirm "end the sessions and services of $user" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED || BOOTSTRAP_DRY_RUN)) && return 0
  if user_lingers "$user"; then
    register_rollback "$user" "! user_exists $user || loginctl enable-linger $user"
    loginctl disable-linger "$user"
  fi
  loginctl terminate-user "$user" 2>/dev/null || true
  for ((i = 0; i < 40; i++)); do
    loginctl show-user "$user" >/dev/null 2>&1 || return 0
    sleep 0.5
  done
  log_warn "$user still has a session"
}

SUDOERS_DIR="${SUDOERS_DIR:-/etc/sudoers.d}"

# sudoers_install_snippet USER CONTENT — installs /etc/sudoers.d/USER. The
# content is checked with visudo first, so sudo never sees a broken file.
sudoers_install_snippet()
{
  local user="$1" content="$2"
  local path="$SUDOERS_DIR/${user}" tmp
  if command -v visudo >/dev/null; then
    tmp="$(mktemp)"
    printf '%s\n' "$content" >"$tmp"
    if ! visudo -c -f "$tmp" >/dev/null; then
      rm -f -- "$tmp"
      log_error "sudoers snippet for $user is invalid; not installing it"
      return 1
    fi
    rm -f -- "$tmp"
  fi
  ensure_file "$path" "$content"$'\n' 0440 root:root
}

# former_sudo_users — lists users with a sudo rule that bootstrapd wrote for an
# earlier ADMIN_USER or DEPLOY_USER.
former_sudo_users()
{
  local file user
  for file in "$SUDOERS_DIR"/*; do
    user="${file##*/}"
    [[ -f "$file" && "$user" != "$ADMIN_USER" && "$user" != "$DEPLOY_USER" ]] || continue
    if grep -qE "^# bootstrap[dx]: (full|restricted) sudo for ${user}( |\$)" "$file"; then
      printf '%s\n' "$user"
    fi
  done
}

# --- SSH keys ---

# ssh_key_valid LINE — true if LINE is an authorized_keys entry sshd can use.
ssh_key_valid()
{
  ssh-keygen -l -f /dev/stdin <<<"$1" >/dev/null 2>&1
}

# ssh_configured_keys — SSH_PUBLIC_KEYS without blank lines and comments.
ssh_configured_keys()
{
  sed -E '/^[[:space:]]*(#|$)/d; s/^[[:space:]]+//; s/[[:space:]]+$//' <<<"${SSH_PUBLIC_KEYS:-}"
}

# _ssh_unmanaged_keys FILE — prints FILE without the managed block. Reads as the
# user: root would copy whatever a symlink points to into their file.
_ssh_unmanaged_keys()
{
  fs_as_owner "$1" awk '
    $0 == "# BEGIN bootstrapd" {skip = 1; next}
    $0 == "# END bootstrapd" {skip = 0; next}
    !skip' "$1"
}

# ssh_has_managed_keys USER
ssh_has_managed_keys()
{
  local key_file
  key_file="$(user_home "$1")/.ssh/authorized_keys"
  fs_as_owner "$key_file" grep -qxF "# BEGIN bootstrapd" "$key_file" 2>/dev/null
}

# ssh_remove_authorized_keys USER — removes the managed block. Keys that were
# added by hand stay.
ssh_remove_authorized_keys()
{
  local user="$1" key_file
  user_exists "$user" && ssh_has_managed_keys "$user" || return 0
  key_file="$(user_home "$user")/.ssh/authorized_keys"
  log_info "removing the SSH keys of $user"
  ensure_file "$key_file" "$(_ssh_unmanaged_keys "$key_file")"$'\n' 0600 "$user:$(id -gn -- "$user")"
}

# ssh_install_authorized_keys USER KEY...
# Keeps the given keys in a managed block of authorized_keys. Keys outside the
# block, such as ones added by hand, are left alone.
ssh_install_authorized_keys()
{
  local user="$1"
  shift
  local home group ssh_dir key_file
  home="$(user_home "$user")"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would install $# SSH key(s) for $user"
    return 0
  fi
  if [[ -z "$home" ]]; then
    log_error "no home for user: $user"
    return 1
  fi
  group="$(id -gn -- "$user")"
  ssh_dir="$home/.ssh"
  key_file="$ssh_dir/authorized_keys"
  ensure_directory "$ssh_dir" 0700 "$user:$group"

  local keys other="" content
  keys="$(printf '%s\n' "$@")"
  fs_refuse_symlink "$key_file" || return 1
  if [[ -f "$key_file" ]]; then
    other="$(_ssh_unmanaged_keys "$key_file" | grep -vxF -- "$keys" || true)"
  fi
  if grep -qvE '^[[:space:]]*(#|$)' <<<"$other"; then
    log_warn "$key_file has keys that are not in SSH_PUBLIC_KEYS; keeping them"
  fi
  content="${other:+$other
}# BEGIN bootstrapd
${keys}
# END bootstrapd
"
  ensure_file "$key_file" "$content" 0600 "$user:$group"
}

# ssh_user_keycount USER — number of usable keys in the user's authorized_keys.
ssh_user_keycount()
{
  local user="$1" home key_file line count=0
  home="$(user_home "$user")"
  key_file="$home/.ssh/authorized_keys"
  if [[ -n "$home" && -r "$key_file" ]]; then
    while IFS= read -r line; do
      [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
      if ssh_key_valid "$line"; then
        count=$((count + 1))
      fi
    done <"$key_file"
  fi
  printf '%d\n' "$count"
}

# --- admin access: the gate in front of disabling root login ---

# user_can_sudo USER — true if USER itself gets passwordless root. Running
# `sudo -u USER true` as root would only prove that root can become USER.
user_can_sudo()
{
  sudo -n -u "$1" -- sudo -n true >/dev/null 2>&1
}

# _sshd_list_matches PATTERNS NAME... — true if a pattern matches one of the
# names. As in sshd, * and ? are wildcards, and a match with !PATTERN decides
# against the list.
_sshd_list_matches()
{
  local pattern name found=1
  local -a patterns
  read -ra patterns <<<"${1//$'\n'/ }"
  shift
  for pattern in "${patterns[@]}"; do
    for name in "$@"; do
      # shellcheck disable=SC2053  # the pattern is meant to be one
      if [[ "$pattern" == !* ]]; then
        [[ "$name" != ${pattern#!} ]] || return 1
      elif [[ "$name" == $pattern ]]; then
        found=0
      fi
    done
  done
  return "$found"
}

# _sshd_lists_admit USER — reads `sshd -T` output and fails if DenyUsers,
# AllowUsers, DenyGroups, or AllowGroups keep USER out. An entry for certain
# hosts (USER@HOST) may let the user in, so it counts for AllowUsers only.
_sshd_lists_admit()
{
  local user="$1" effective directive list rc=0
  local -a names
  effective="$(cat)"
  for directive in DenyUsers AllowUsers DenyGroups AllowGroups; do
    list="$(sed -n "s/^${directive,,} //p" <<<"$effective")"
    [[ -n "$list" ]] || continue
    case "$directive" in
      *Users) names=("$user") ;;
      *) read -ra names <<<"$(id -nG -- "$user")" ;;
    esac
    [[ "$directive" != AllowUsers ]] || list="$(sed 's/@.*//' <<<"$list")"
    if [[ "$directive" == Deny* ]]; then
      ! _sshd_list_matches "$list" "${names[@]}" || rc=1
    else
      _sshd_list_matches "$list" "${names[@]}" || rc=1
    fi
    if ((rc)); then
      log_error "admin access: $directive in the sshd config keeps $user out"
      return 1
    fi
  done
}

# admin_access_check — every precondition that can be verified from here.
admin_access_check()
{
  local admin="$ADMIN_USER" rc=0 home shell dir mode effective
  if ! user_exists "$admin"; then
    log_error "admin access: user $admin does not exist"
    return 1
  fi
  if [[ "$(ssh_user_keycount "$admin")" == "0" ]]; then
    log_error "admin access: $admin has no valid SSH key; set SSH_PUBLIC_KEYS in bootstrap.conf"
    rc=1
  fi
  if ! user_can_sudo "$admin"; then
    log_error "admin access: $admin cannot use sudo without a password"
    rc=1
  fi
  shell="$(user_shell "$admin")"
  if [[ ! -x "$shell" || "$shell" == */nologin || "$shell" == */false ]]; then
    log_error "admin access: $admin has no usable login shell ($shell)"
    rc=1
  fi
  # sshd's StrictModes ignores keys below a path that others can write to.
  home="$(user_home "$admin")"
  for dir in "$home" "$home/.ssh" "$home/.ssh/authorized_keys"; do
    [[ -e "$dir" ]] || continue
    mode="$(stat -Lc '%a' -- "$dir")"
    if ((8#$mode & 8#022)) || [[ ! "$(stat -Lc '%U' -- "$dir")" =~ ^($admin|root)$ ]]; then
      log_error "admin access: sshd would reject $dir (owner or mode)"
      rc=1
    fi
  done
  if effective="$(sshd_effective_config "$admin")"; then
    if ! grep -qx 'pubkeyauthentication yes' <<<"$effective"; then
      log_error "admin access: sshd does not allow public keys for $admin"
      rc=1
    fi
    _sshd_lists_admit "$admin" <<<"$effective" || rc=1
  fi
  return "$rc"
}

# admin_logins [JOURNALCTL ARGS...] — prints the source address of every key login
# by the admin user. Two things keep others from faking one: _UID is recorded by
# the kernel, so a local user cannot write as root, and the text must start the
# line, because sshd also logs the user names that strangers try.
# shellcheck disable=SC2120 # lib/firewall.sh passes arguments
admin_logins()
{
  journalctl -q --no-pager -o cat -t sshd -t sshd-session _UID=0 "$@" 2>/dev/null |
    sed -nE "s/^Accepted publickey for ${ADMIN_USER} from ([0-9a-fA-F.:]+) port .*/\1/p"
}

admin_login_seen()
{
  [[ -n "$(admin_logins)" ]]
}

# admin_access_confirm — returns 0 only when it is safe to disable root login.
admin_access_confirm()
{
  local answer asked=0 address
  admin_access_check || return 1
  if admin_login_seen; then
    log_success "SSH login as $ADMIN_USER confirmed by the journal"
    return 0
  fi
  if ((BOOTSTRAP_NON_INTERACTIVE)); then
    log_warn "non-interactive: no SSH login as $ADMIN_USER seen yet; relying on the automatic checks"
    return 0
  fi

  address="$(hostname -I 2>/dev/null | awk '{print $1}')"
  printf '\n>>> The next step disables root login over SSH.\n'
  printf '>>> Keep this terminal open. In a NEW terminal, check that this works:\n\n'
  printf '    ssh %s@%s sudo -n id\n\n' "$ADMIN_USER" "${address:-$(hostname)}"
  while :; do
    printf 'Did it print uid=0(root)? [yes/no]: '
    if ! bootstrap_prompt_read answer; then
      printf '\n'
      log_error "no terminal to confirm the $ADMIN_USER login; root login stays enabled"
      return 1
    fi
    case "${answer,,}" in
      yes)
        if admin_login_seen; then
          log_success "SSH login as $ADMIN_USER confirmed by the journal"
          return 0
        fi
        if ((asked)); then
          log_warn "continuing on the operator's word: no SSH login as $ADMIN_USER in the journal"
          return 0
        fi
        asked=1
        printf 'The system journal shows no SSH login as %s. Answer yes again only if you are sure.\n' "$ADMIN_USER"
        ;;
      no)
        log_warn "root login stays enabled; run apply again when $ADMIN_USER can log in"
        return 1
        ;;
    esac
  done
}
