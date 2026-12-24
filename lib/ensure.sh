#!/usr/bin/env bash
# lib/ensure.sh — every ensure_* idempotency helper.
# Deps: log, fs, packages, users, services, templates, rollback.
set -Eeuo pipefail

# Set to 1 whenever a helper changes something. Reset it to 0 before a group of
# calls to learn whether a service needs a reload afterwards.
export ENSURE_CHANGED=0

# ---------- packages ----------

ensure_package()
{
  (($# == 1)) || die "ensure_package takes one package; use ensure_packages: $*"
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

# ensure_packages_available NAME... — installs the packages this release offers
# and warns about the rest. For extras that not every supported distro has.
ensure_packages_available()
{
  local name
  local -a found=()
  for name in "$@"; do
    if pkg_installed "$name" || pkg_available "$name"; then
      found+=("$name")
    else
      log_warn "package not available on this release, skipping: $name"
    fi
  done
  if ((${#found[@]})); then
    ensure_packages "${found[@]}"
  fi
}

# ensure_repo URI NAME [SIGNED_BY] [SUITE] [COMPONENTS]
ensure_repo()
{
  local uri="$1" name="$2"
  local path="/etc/apt/sources.list.d/${name}.sources"
  if fs_file_exists "$path" && grep -qF -- "$uri" "$path"; then
    log_debug "repo already configured: $name"
    return 0
  fi
  log_info "adding apt repo: $name ($uri)"
  bootstrap_action_confirm "add apt repository: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  shift 2
  pkg_repo_add "$uri" "$name" "$@"
}

MICROSOFT_PIN=/etc/apt/preferences.d/bootstrapd-microsoft

# ensure_microsoft_pin — limits Microsoft's apt repository to .NET. It also
# carries newer builds of distro packages, such as Podman's
# containernetworking-plugins, that would replace the tested ones. Other
# packages from it can still be installed when the distro has none.
ensure_microsoft_pin()
{
  local codename
  codename="$(bootstrap_system_codename)"
  ensure_file "$MICROSOFT_PIN" "# Managed by bootstrapd: only .NET comes from Microsoft's repository.
Package: dotnet-* aspnetcore-* netstandard-* packages-microsoft-prod
Pin: release o=microsoft-$(bootstrap_system_distro)-${codename}-prod ${codename}
Pin-Priority: 500

Package: *
Pin: release o=microsoft-$(bootstrap_system_distro)-${codename}-prod ${codename}
Pin-Priority: 100
"
}

# microsoft_repo_pinned — true unless the repository is there without the pin.
microsoft_repo_pinned()
{
  ! pkg_installed packages-microsoft-prod || [[ -f "$MICROSOFT_PIN" ]]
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

# ensure_user NAME [HOME] [SHELL] — creates the user or corrects its login shell.
ensure_user()
{
  local name="$1" home="${2:-/home/$1}" shell="${3:-/bin/bash}" current cmd
  if user_exists "$name"; then
    current="$(user_shell "$name")"
    if [[ "$current" == "$shell" ]]; then
      log_debug "user exists: $name"
      return 0
    fi
    log_info "changing login shell of $name: $current -> $shell"
    bootstrap_action_confirm "change login shell of $name to $shell" 1 || return 1
    ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
    ((BOOTSTRAP_DRY_RUN)) && return 0
    printf -v cmd 'usermod --shell %q %q' "$current" "$name"
    register_rollback "$name" "$cmd"
    usermod --shell "$shell" "$name"
    return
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

# ensure_directory DIR [MODE] [OWNER] — creates DIR or corrects its mode and
# owner. Does not touch what is inside.
ensure_directory()
{
  local dir="$1" mode="${2:-0755}" owner="${3:-root:root}" cmd
  if fs_dir_exists "$dir"; then
    ensure_permission "$dir" "$mode" "$owner"
    return
  fi
  log_info "creating directory: $dir (mode $mode, owner $owner)"
  bootstrap_action_confirm "create directory: $dir" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  # Leave the directory alone on rollback if something is in it by then.
  printf -v cmd 'rmdir --ignore-fail-on-non-empty -- %q' "$dir"
  register_rollback "$dir" "$cmd"
  mkdir -p -- "$dir"
  chmod "$mode" -- "$dir"
  bootstrap_chown_if_root -- "$owner" "$dir"
  ENSURE_CHANGED=1
}

# ensure_file PATH CONTENT [MODE] [OWNER] — PATH has exactly these bytes.
ensure_file()
{
  local path="$1" content="$2" mode="${3:-0644}" owner="${4:-root:root}"
  if fs_file_exists "$path"; then
    if cmp -s -- "$path" <(printf '%s' "$content"); then
      ensure_permission "$path" "$mode" "$owner"
      return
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
  fs_track "$path" || return 1
  local dir tmp
  dir="$(dirname -- "$path")"
  fs_mkdir_p "$dir"
  tmp="$(mktemp "$dir/.bootstrapd.XXXXXX")"
  printf '%s' "$content" >"$tmp"
  chmod "$mode" "$tmp"
  bootstrap_chown_if_root -- "$owner" "$tmp"
  mv -f -- "$tmp" "$path"
  ENSURE_CHANGED=1
}

# ensure_file_absent PATH
ensure_file_absent()
{
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || return 0
  log_info "removing file: $path"
  bootstrap_action_confirm "remove file: $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  fs_track "$path" || return 1
  rm -f -- "$path"
  ENSURE_CHANGED=1
}

# ensure_template SRC DEST [MODE] [OWNER] — expands ${VAR} and $VAR in SRC.
ensure_template()
{
  local src="$1" dest="$2" mode="${3:-0644}" owner="${4:-root:root}"
  if [[ ! -r "$src" ]]; then
    log_error "template not readable: $src"
    return 1
  fi
  ensure_file "$dest" "$(tpl_render "$(cat -- "$src")")"$'\n' "$mode" "$owner"
}

# ensure_renamed OLD NEW — moves a path managed under a former name to its new one.
ensure_renamed()
{
  local old="$1" new="$2"
  [[ -e "$old" ]] || return 0
  if [[ -e "$new" ]]; then
    log_warn "both $old and $new exist; review and remove $old"
    return 0
  fi
  log_info "renaming $old -> $new"
  bootstrap_action_confirm "rename: $old -> $new" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  local cmd
  printf -v cmd 'mv -- %q %q' "$new" "$old"
  register_rollback "$new" "$cmd"
  mv -- "$old" "$new"
}

# ensure_block_renamed FILE OLD NEW — renames ensure_block markers in place, so
# that ensure_block refreshes the existing block instead of appending another.
ensure_block_renamed()
{
  local path="$1" old="$2" new="$3"
  fs_file_exists "$path" || return 0
  grep -qxF "# BEGIN ${old}" -- "$path" || return 0
  if grep -qxF "# BEGIN ${new}" -- "$path"; then
    log_warn "both $old and $new blocks exist in $path; review and remove the $old block"
    return 0
  fi
  log_info "renaming block $old -> $new in $path"
  bootstrap_action_confirm "rename block $old -> $new in $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  fs_track "$path" || return 1
  local updated
  updated="$(sed -E "s/^# (BEGIN|END) ${old}\$/# \\1 ${new}/" "$path")"
  printf '%s\n' "$updated" | fs_replace_content "$path"
}

# _ensure_file_filtered PATH LABEL FILTER [ARGS...] — runs FILTER with PATH on
# stdin and stores the result in PATH if it differs.
_ensure_file_filtered()
{
  local path="$1" label="$2"
  shift 2
  local updated
  # The trailing x keeps $() from eating trailing newlines.
  updated="$("$@" <"$path" && printf x)" || return 1
  updated="${updated%x}"
  if cmp -s -- "$path" <(printf '%s' "$updated"); then
    return 0
  fi
  log_info "$label in $path"
  bootstrap_action_confirm "$label in $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  fs_track "$path" || return 1
  printf '%s' "$updated" | fs_replace_content "$path"
  ENSURE_CHANGED=1
}

# ensure_line FILE LINE — replaces the lines with the same key (first
# whitespace-delimited token) if any, appends otherwise.
ensure_line()
{
  local path="$1" line="$2"
  if ! fs_file_exists "$path"; then
    ensure_file "$path" "$line"$'\n'
    return
  fi
  if grep -qxF -- "$line" "$path"; then
    log_debug "line already present in $path"
    return 0
  fi
  LINE="$line" _ensure_file_filtered "$path" "patching line" awk '
    BEGIN {line = ENVIRON["LINE"]; split(line, field, /[ \t]+/); key = field[1]}
    $1 != key
    END {print line}'
}

# ensure_first_line FILE LINE — makes LINE the first line of FILE.
ensure_first_line()
{
  local path="$1" line="$2"
  LINE="$line" _ensure_file_filtered "$path" "adding first line" awk '
    BEGIN {print ENVIRON["LINE"]}
    $0 != ENVIRON["LINE"]'
}

# ensure_line_absent FILE LINE — removes every exact occurrence of LINE.
ensure_line_absent()
{
  local path="$1" line="$2"
  fs_file_exists "$path" || return 0
  LINE="$line" _ensure_file_filtered "$path" "removing line" awk '$0 != ENVIRON["LINE"]'
}

# ensure_commented_out FILE KEY — disables settings whose first word is KEY.
ensure_commented_out()
{
  local path="$1" key="$2"
  fs_file_exists "$path" || return 0
  KEY="$key" _ensure_file_filtered "$path" "disabling $key" awk '
    tolower($1) == tolower(ENVIRON["KEY"]) {print "# managed by bootstrapd: " $0; next}
    {print}'
}

# ensure_block FILE MARKER TEXT [OWNER] — keeps TEXT between "# BEGIN MARKER" and
# "# END MARKER". Everything outside the block is left alone. OWNER is applied
# only if FILE has to be created.
ensure_block()
{
  local path="$1" marker="$2" content="$3" owner="${4:-root:root}"
  local begin="# BEGIN ${marker}" end="# END ${marker}"
  local block="${begin}
${content%$'\n'}
${end}"
  if ! fs_file_exists "$path"; then
    ensure_file "$path" "$block"$'\n' 0644 "$owner"
    return
  fi
  # A block without its end marker would swallow the rest of the file.
  if [[ "$(grep -cxF -- "$begin" "$path")" != "$(grep -cxF -- "$end" "$path")" ]]; then
    log_error "unbalanced $marker markers in $path; fix them by hand"
    return 1
  fi
  BEGIN_MARK="$begin" END_MARK="$end" BLOCK="$block" _ensure_file_filtered "$path" "updating block $marker" awk '
    $0 == ENVIRON["BEGIN_MARK"] {if (!done) print ENVIRON["BLOCK"]; done = 1; skip = 1; next}
    $0 == ENVIRON["END_MARK"] {skip = 0; next}
    skip {next}
    {print}
    END {if (!done) print "\n" ENVIRON["BLOCK"]}'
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
  if [[ -d "$link" && ! -L "$link" ]]; then
    log_error "refusing to replace directory with a symlink: $link"
    return 1
  fi
  fs_track "$link" || return 1
  rm -f -- "$link"
  fs_mkdir_p "$(dirname -- "$link")"
  ln -s -- "$target" "$link"
  ENSURE_CHANGED=1
}

ensure_permission()
{
  local path="$1" mode="$2" owner="${3:-}"
  local cur_mode cur_owner
  cur_mode="$(stat -c '%a' -- "$path" 2>/dev/null || echo "")"
  cur_owner="$(stat -c '%U:%G' -- "$path" 2>/dev/null || echo "")"
  # Without root the owner cannot be changed, so it is not compared either.
  bootstrap_system_is_root || owner=""
  if [[ -z "$cur_mode" ]]; then
    ((BOOTSTRAP_DRY_RUN)) && return 0
    log_error "cannot set permissions, no such path: $path"
    return 1
  fi
  if ((8#$cur_mode == 8#$mode)) && [[ -z "$owner" || "$cur_owner" == "$owner" ]]; then
    log_debug "permission already correct: $path"
    return 0
  fi
  log_info "fixing permission on $path ($cur_mode -> $mode${owner:+,$cur_owner -> $owner})"
  bootstrap_action_confirm "fix permission: $path" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    return 0
  fi
  local cmd
  printf -v cmd 'chmod %q -- %q' "$cur_mode" "$path"
  if [[ -n "$owner" ]]; then
    # chown clears setuid and setgid, so restore the owner first.
    printf -v cmd 'chown %q -- %q && %s' "$cur_owner" "$path" "$cmd"
  fi
  register_rollback "$path" "$cmd"
  if [[ -n "$owner" ]]; then
    chown "$owner" -- "$path"
  fi
  chmod "$mode" -- "$path"
  ENSURE_CHANGED=1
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
  if ((was_active)); then
    register_rollback "$name" "svc_start $name"
  fi
  if ((was_enabled)); then
    register_rollback "$name" "svc_enable $name"
  fi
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

# ensure_service_restarted NAME — restarts after a config change; also starts it.
ensure_service_restarted()
{
  local name="$1"
  log_info "restarting service: $name"
  bootstrap_action_confirm "restart service: $name" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  systemctl reset-failed -- "$name" 2>/dev/null || true
  systemctl restart -- "$name"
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
  local conf="/etc/sysctl.d/99-bootstrapd-extra.conf"
  if [[ -n "$cur" ]]; then
    register_rollback "$key" "sysctl -qw $key='$cur'"
  fi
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
  if [[ ! -e "$want" ]]; then
    log_error "unknown time zone: $tz"
    return 1
  fi
  fs_track "$cur" || return 1
  ln -sfn -- "$want" "$cur"
  dpkg-reconfigure -f noninteractive tzdata >/dev/null 2>&1 || true
}

# locale -a prints en_US.utf8 for what everything else calls en_US.UTF-8.
locale_generated()
{
  local want="${1,,}"
  locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' | sed 's/utf-8/utf8/' |
    grep -xF -- "${want/utf-8/utf8}" >/dev/null
}

ensure_locale()
{
  local loc="$1" current=""
  if ! locale_generated "$loc"; then
    log_info "generating locale: $loc"
    bootstrap_action_confirm "generate locale: $loc" 0 || return 1
    if ((!BOOTSTRAP_DRY_RUN)); then
      if ! grep -qxF -- "$loc UTF-8" /etc/locale.gen 2>/dev/null; then
        fs_track /etc/locale.gen || return 1
        printf '%s UTF-8\n' "$loc" >>/etc/locale.gen
      fi
      locale-gen >/dev/null
    fi
  fi
  if [[ -r /etc/default/locale ]]; then
    current="$(sed -n 's/^LANG=//p' /etc/default/locale | tr -d '"')"
  fi
  if [[ "$current" != "$loc" ]]; then
    log_info "setting default locale: $loc"
    bootstrap_action_confirm "set default locale: $loc" 1 || return 1
    ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
    ((BOOTSTRAP_DRY_RUN)) && return 0
    fs_track /etc/default/locale || return 1
    update-locale LANG="$loc" >/dev/null
  fi
}

# ---------- scheduled jobs ----------

ensure_cron()
{
  local spec="$1" user="${2:-root}"
  local line="$spec # bootstrapd-managed"
  if crontab -u "$user" -l 2>/dev/null | grep -xF -- "$line" >/dev/null; then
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
  if svc_enabled "$unit" && svc_active "$unit"; then
    return 0
  fi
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
  if ! fs_file_exists "$scope"; then
    ensure_file "$scope" "${name}=${value}"$'\n'
    return
  fi
  NAME="$name" VALUE="$value" _ensure_file_filtered "$scope" "setting $name" awk '
    index($0, ENVIRON["NAME"] "=") == 1 {
      if (!done) print ENVIRON["NAME"] "=" ENVIRON["VALUE"]
      done = 1
      next
    }
    {print}
    END {if (!done) print ENVIRON["NAME"] "=" ENVIRON["VALUE"]}'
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
  fs_track "$fstab" || return 1
  printf '%s\n' "$entry" >>"$fstab"
  if [[ ! -d "$target" ]]; then
    local cmd
    printf -v cmd 'rmdir -- %q' "$target"
    register_rollback "$target" "$cmd"
  fi
  fs_mkdir_p "$target"
}
