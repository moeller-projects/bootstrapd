#!/usr/bin/env bash
# lib/ensure.sh — every ensure_* idempotency helper.
# Deps: log, fs, packages, users, services, templates, rollback.
set -Eeuo pipefail

# Generic guards reused by every helper.

ensure_dryrun_skip()
{
  ((BOOTSTRAP_DRY_RUN))
}

# ---------- packages ----------

ensure_package()
{
  local name="$1"
  if pkg_installed "$name"; then
    log_debug "package already installed: $name"
    return 0
  fi
  log_info "installing package: $name"
  bootstrap_action_confirm "install package: $name" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  pkg_install "$name"
}

ensure_packages()
{
  local missing=()
  while (($#)); do
    pkg_installed "$1" || missing+=("$1")
    shift
  done
  if ((${#missing[@]} == 0)); then
    log_debug "all packages already installed"
    return 0
  fi
  log_info "installing packages: ${missing[*]}"
  bootstrap_action_confirm "install packages: ${missing[*]}" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  pkg_install_many "${missing[@]}"
}

ensure_repo()
{
  local uri="$1" name="$2" signed_by="${3:-}"
  local path="/etc/apt/sources.list.d/${name}.sources"
  if fs_file_exists "$path" && grep -q "$uri" "$path"; then
    log_debug "repo already configured: $name"
    return 0
  fi
  log_info "adding apt repo: $name ($uri)"
  bootstrap_action_confirm "add apt repository: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  pkg_repo_add "$uri" "$name" "$signed_by"
}

ensure_gpg_key()
{
  local url="$1" dest="$2"
  if fs_file_exists "$dest"; then
    log_debug "GPG key already present: $dest"
    return 0
  fi
  log_info "fetching GPG key: $url"
  bootstrap_action_confirm "fetch GPG key: $dest" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  pkg_gpg_key_install "$url" "$dest"
}

# ---------- users and groups ----------

ensure_user()
{
  local name="$1" home="${2:-/home/$1}" shell="${3:-/bin/bash}"
  if user_exists "$name"; then
    log_debug "user exists: $name"
    return 0
  fi
  log_info "creating user: $name"
  bootstrap_action_confirm "create user: $name" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  user_create "$name" "$home" "$shell"
}

ensure_group()
{
  local name="$1"
  if group_exists "$name"; then
    log_debug "group exists: $name"
    return 0
  fi
  log_info "creating group: $name"
  bootstrap_action_confirm "create group: $name" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  group_create "$name"
}

ensure_user_in_group()
{
  local user="$1" group="$2"
  if id -nG -- "$user" 2>/dev/null | tr ' ' '\n' | grep -qx "$group"; then
    log_debug "$user already in group $group"
    return 0
  fi
  log_info "adding $user to group $group"
  bootstrap_action_confirm "add $user to group $group" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  user_add_to_group "$user" "$group"
}

# ---------- filesystem ----------

ensure_directory()
{
  local dir="$1" mode="${2:-0755}" owner="${3:-root:root}"
  if fs_dir_exists "$dir"; then
    if ((BOOTSTRAP_VERBOSE)); then
      local cur
      cur="$(_fs_path_owner "$dir")"
      log_debug "directory exists: $dir (owner=$cur)"
    fi
    return 0
  fi
  log_info "creating directory: $dir (mode $mode, owner $owner)"
  bootstrap_action_confirm "create directory: $dir" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  register_rollback "$dir" "rmdir -- $dir"
  mkdir -p -- "$dir"
  chmod "$mode" -- "$dir"
  bootstrap_chown_if_root -- "$owner" "$dir"
}

ensure_file()
{
  local path="$1" content="$2" mode="${3:-0644}" owner="${4:-root:root}"
  if fs_file_exists "$path"; then
    if [[ "$(cat -- "$path")" == "$content" ]]; then
      log_debug "file unchanged: $path"
      return 0
    fi
    log_info "updating file: $path"
  else
    log_info "writing file: $path"
  fi
  bootstrap_action_confirm "write file: $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  local existed=0
  fs_file_exists "$path" && existed=1
  if ((existed)); then
    fs_backup_file "$path" >/dev/null || true
    register_rollback "$path" "fs_restore_backup <backup> $path"
  else
    register_rollback "$path" "rm -f -- $path"
  fi
  local dir tmp
  dir="$(dirname -- "$path")"
  fs_mkdir_p "$dir"
  tmp="$(mktemp "$dir/.bootstrapx.XXXXXX")"
  printf '%s' "$content" >"$tmp"
  chmod "$mode" "$tmp"
  bootstrap_chown_if_root -- "$owner" "$tmp"
  mv -f -- "$tmp" "$path"
}

ensure_template()
{
  local src="$1" dest="$2" mode="${3:-0644}" owner="${4:-root:root}"
  local rendered
  rendered="$(envsubst <"$src")"
  if fs_file_exists "$dest" && [[ "$(cat -- "$dest")" == "$rendered" ]]; then
    log_debug "template-rendered file unchanged: $dest"
    return 0
  fi
  log_info "rendering template: $src -> $dest"
  bootstrap_action_confirm "render template: $src -> $dest" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  tpl_render_file "$src" "$dest" "$mode"
  chown -- "$owner" "$dest"
}

# ensure_line FILE LINE — replaces the matching line if any, appends otherwise.
# The match is exact-string on the leading key (first whitespace-delimited token).
ensure_line()
{
  local path="$1" line="$2"
  if fs_file_exists "$path" && grep -qxF "$line" -- "$path"; then
    log_debug "line already present in $path"
    return 0
  fi
  log_info "patching line in $path"
  bootstrap_action_confirm "patch line in $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if fs_file_exists "$path"; then
    fs_backup_file "$path" >/dev/null || true
    register_rollback "$path" "fs_restore_backup <backup> $path"
  else
    register_rollback "$path" "rm -f -- $path"
  fi
  fs_mkdir_p "$(dirname -- "$path")"
  local tmp
  tmp="$(mktemp)"
  if [[ -f "$path" ]]; then
    local key
    key="${line%% *}"
    awk -v key="$key" 'BEGIN{OFS=""} !($1==key)' "$path" >"$tmp" || true
  else
    : >"$tmp"
  fi
  printf '%s\n' "$line" >>"$tmp"
  mv -f -- "$tmp" "$path"
}

# ensure_block FILE MARKER TEXT — replaces text between # BEGIN MARKER / # END MARKER
# in place. Idempotent: a second call with identical content produces an identical file.
ensure_block()
{
  local path="$1" marker="$2" content="$3"
  local begin="# BEGIN ${marker}"
  local end="# END ${marker}"
  local block="${begin}
${content}
${end}"
  if fs_file_exists "$path" &&
    grep -qF "$begin" -- "$path" &&
    grep -qF "$end" -- "$path"; then
    log_info "refreshing block $marker in $path"
  else
    log_info "appending block $marker to $path"
  fi
  bootstrap_action_confirm "update block $marker in $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if fs_file_exists "$path"; then
    fs_backup_file "$path" >/dev/null || true
    register_rollback "$path" "fs_restore_backup <backup> $path"
  else
    register_rollback "$path" "rm -f -- $path"
  fi
  if grep -qF "$begin" -- "$path" 2>/dev/null &&
    grep -qF "$end" -- "$path" 2>/dev/null; then
    local tmp
    tmp="$(mktemp)"
    awk -v b="$begin" -v e="$end" -v nb="$block" '
      $0==b {print nb; skip=1; next}
      $0==e {skip=0; next}
      skip {next}
      {print}
    ' "$path" >"$tmp"
    mv -f -- "$tmp" "$path"
  else
    printf '\n%s\n' "$block" >>"$path"
  fi
}

ensure_symlink()
{
  local link="$1" target="$2"
  if fs_link_exists "$link" && [[ "$(readlink -- "$link")" == "$target" ]]; then
    log_debug "symlink already correct: $link -> $target"
    return 0
  fi
  log_info "creating symlink: $link -> $target"
  bootstrap_action_confirm "create symlink: $link -> $target" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if [[ -e "$link" || -L "$link" ]]; then
    fs_backup_file "$link" >/dev/null || true
    register_rollback "$link" "fs_restore_backup <backup> $link"
    rm -f -- "$link"
  else
    register_rollback "$link" "rm -f -- $link"
  fi
  fs_mkdir_p "$(dirname -- "$link")"
  ln -s -- "$target" "$link"
}

ensure_permission()
{
  local path="$1" mode="$2" owner="${3:-}"
  local cur_mode cur_owner
  cur_mode="$(stat -c '%a' -- "$path" 2>/dev/null || echo "")"
  cur_owner="$(stat -c '%U:%G' -- "$path" 2>/dev/null || echo "")"
  if [[ "$cur_mode" == "$mode" && (-z "$owner" || "$cur_owner" == "$owner") ]]; then
    log_debug "permission already correct: $path"
    return 0
  fi
  log_info "fixing permission on $path ($cur_mode -> $mode${owner:+,$cur_owner -> $owner})"
  bootstrap_action_confirm "fix permission: $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  register_rollback "$path" "chmod $cur_mode -- $path"
  if bootstrap_system_is_root && [[ -n "$cur_owner" ]]; then
    register_rollback "$path" "chown $cur_owner $path"
  fi
  chmod "$mode" -- "$path"
  if [[ -n "$owner" ]]; then
    bootstrap_chown_if_root -- "$owner" "$path"
  fi
}

# ---------- services ----------

ensure_service_enabled()
{
  local name="$1"
  if svc_enabled "$name"; then
    log_debug "service already enabled: $name"
    return 0
  fi
  log_info "enabling service: $name"
  bootstrap_action_confirm "enable service: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  register_rollback "$name" "svc_disable $name"
  svc_enable "$name"
}

ensure_service_disabled()
{
  local name="$1" was_enabled=0 was_active=0
  svc_enabled "$name" && was_enabled=1
  svc_active "$name" && was_active=1
  if ((!was_enabled && !was_active)); then
    log_debug "service already disabled: $name"
    return 0
  fi
  log_info "disabling service: $name"
  bootstrap_action_confirm "disable service: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((was_enabled)) && register_rollback "$name" "svc_enable $name" ||
    register_rollback "$name" "svc_disable $name"
  ((was_active)) && register_rollback "$name" "svc_start $name" ||
    register_rollback "$name" "svc_stop $name"
  svc_disable "$name"
}

ensure_service_running()
{
  local name="$1"
  if svc_active "$name"; then
    log_debug "service already running: $name"
    return 0
  fi
  log_info "starting service: $name"
  bootstrap_action_confirm "start service: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  register_rollback "$name" "svc_stop $name"
  svc_start "$name"
}

# ensure_service_sshd_reload  — special case for sshd: validate then reload.
ensure_service_sshd_reload()
{
  log_info "validating and reloading sshd"
  bootstrap_action_confirm "reload SSH service" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  sshd_reload_safely
}

# ---------- system ----------

ensure_sysctl()
{
  local key="$1" value="$2"
  local cur
  cur="$(sysctl -n "$key" 2>/dev/null || echo "")"
  if [[ "$cur" == "$value" ]]; then
    log_debug "sysctl already correct: $key = $value"
    return 0
  fi
  log_info "setting sysctl $key = $value"
  bootstrap_action_confirm "set sysctl: $key = $value" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  local conf="/etc/sysctl.d/99-bootstrapx.conf"
  [[ -n "$cur" ]] && register_rollback "$key" "sysctl -w $key=$cur"
  ensure_line "$conf" "$key = $value"
  sysctl -w "$key=$value" >/dev/null
}

ensure_hostname()
{
  local name="$1"
  local cur
  cur="$(hostnamectl --static status 2>/dev/null || hostname)"
  if [[ "$cur" == "$name" ]]; then
    log_debug "hostname already $name"
    return 0
  fi
  log_info "setting hostname: $name"
  bootstrap_action_confirm "set hostname: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  register_rollback "$name" "hostnamectl set-hostname $cur"
  hostnamectl set-hostname "$name"
}

ensure_timezone()
{
  local tz="$1"
  local cur="/etc/localtime"
  local want="/usr/share/zoneinfo/$tz"
  if [[ -e "$cur" ]] && cmp -s "$cur" "$want"; then
    log_debug "timezone already $tz"
    return 0
  fi
  log_info "setting timezone: $tz"
  bootstrap_action_confirm "set timezone: $tz" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if [[ -e "$cur" || -L "$cur" ]]; then
    fs_backup_file "$cur" >/dev/null || true
    register_rollback "$cur" "fs_restore_backup <backup> $cur"
  else
    register_rollback "$cur" "rm -f -- $cur"
  fi
  ln -sf -- "$want" "$cur"
  dpkg-reconfigure -f noninteractive tzdata >/dev/null 2>&1 || true
}

ensure_locale()
{
  local loc="$1"
  if locale -a 2>/dev/null | grep -qx "$loc"; then
    log_debug "locale already generated: $loc"
    return 0
  fi
  log_info "generating locale: $loc"
  bootstrap_action_confirm "generate locale: $loc" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  ensure_line /etc/locale.gen "$loc UTF-8"
  locale-gen >/dev/null
  update-locale LANG="$loc" >/dev/null
}

# ---------- scheduled jobs ----------

ensure_cron()
{
  local spec="$1" user="${2:-root}"
  local marker="# bootstrapx-managed"
  local line="$spec $marker"
  if crontab -u "$user" -l 2>/dev/null | grep -qF "$marker"; then
    log_debug "cron already present for $user"
    return 0
  fi
  log_info "installing cron for $user: $spec"
  bootstrap_action_confirm "install cron for $user: $spec" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  crontab -u "$user" -l 2>/dev/null >"$tmp" || true
  printf '%s\n' "$line" >>"$tmp"
  crontab -u "$user" -- "$tmp"
  rm -f -- "$tmp"
}

ensure_timer()
{
  local unit="$1"
  log_info "ensuring timer: $unit"
  bootstrap_action_confirm "enable timer: $unit" 0 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  systemctl enable --now -- "$unit"
}

# ---------- environment ----------

ensure_environment_variable()
{
  local name="$1" value="$2" scope="${3:-/etc/environment}"
  if [[ -f "$scope" ]] && grep -qE "^${name}=" "$scope"; then
    local cur
    cur="$(awk -F= -v n="$name" '$1==n {sub(/^[^=]+=/, ""); print}' "$scope")"
    if [[ "$cur" == "$value" ]]; then
      log_debug "env $name already set"
      return 0
    fi
    log_info "updating env $name"
  else
    log_info "adding env $name"
  fi
  bootstrap_action_confirm "set environment variable: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if [[ -f "$scope" ]]; then
    fs_backup_file "$scope" >/dev/null || true
    register_rollback "$scope" "fs_restore_backup <backup> $scope"
  else
    register_rollback "$scope" "rm -f -- $scope"
  fi
  if grep -qE "^${name}=" "$scope" 2>/dev/null; then
    awk -v n="$name" -v v="$value" '
      BEGIN{FS="="; OFS="="}
      $1==n {print n, v; next}
      {print}
    ' "$scope" >"${scope}.tmp"
    mv -f -- "${scope}.tmp" "$scope"
  else
    fs_mkdir_p "$(dirname -- "$scope")"
    printf '\n%s=%s\n' "$name" "$value" >>"$scope"
  fi
}

# ensure_mount SOURCE TARGET FSTYPE OPTIONS — appends to /etc/fstab if missing.
# SOURCE, TARGET, FSTYPE, OPTIONS are fstab fields. dump/pass default to 0 2.
ensure_mount()
{
  local src="$1" target="$2" fstype="$3" opts="${4:-defaults}" dump="${5:-0}" pass="${6:-2}"
  local fstab="/etc/fstab"
  local entry="${src} ${target} ${fstype} ${opts} ${dump} ${pass}"
  if [[ -f "$fstab" ]] && grep -qF "$src $target" "$fstab"; then
    log_debug "fstab entry already present: $src -> $target"
    return 0
  fi
  log_info "adding fstab mount: $entry"
  bootstrap_action_confirm "add mount: $entry" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  if [[ -f "$fstab" ]]; then
    fs_backup_file "$fstab" >/dev/null || true
    register_rollback "$fstab" "fs_restore_backup <backup> $fstab"
  else
    register_rollback "$fstab" "rm -f -- $fstab"
  fi
  printf '%s\n' "$entry" >>"$fstab"
  if [[ ! -d "$target" ]]; then
    register_rollback "$target" "rmdir -- $target"
  fi
  fs_mkdir_p "$target"
}
