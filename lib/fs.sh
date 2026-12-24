#!/usr/bin/env bash
# lib/fs.sh — filesystem primitives: atomic writes, backups, permissions.
# Deps: log.
set -Eeuo pipefail

_fs_path_owner()
{
  # owner_user, owner_group, owner_mode
  stat -c '%U %G %a' -- "$1"
}

fs_dir_exists()
{
  [[ -d "$1" ]]
}
fs_file_exists()
{
  [[ -f "$1" ]]
}
fs_link_exists()
{
  [[ -L "$1" ]]
}
fs_readable()
{
  [[ -r "$1" ]]
}

fs_mkdir_p()
{
  local dir="$1"
  if fs_dir_exists "$dir"; then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would mkdir -p $dir"
    return 0
  fi
  mkdir -p -- "$dir"
}

fs_atomic_write()
{
  # Writes $1 with content $2, mode 0644, atomically (write-then-rename).
  local path="$1" content="$2"
  local dir tmp
  dir="$(dirname -- "$path")"
  fs_mkdir_p "$dir"
  tmp="$(mktemp "$dir/.bootstrapd.XXXXXX")"
  printf '%s' "$content" >"$tmp"
  chmod 0644 "$tmp"
  mv -f -- "$tmp" "$path"
}

# fs_replace_content PATH — atomically replaces the content of an existing file
# with stdin. Keeps mode and owner, and writes through symlinks (dotfiles).
fs_replace_content()
{
  local path tmp
  path="$(readlink -f -- "$1")"
  tmp="$(mktemp "$(dirname -- "$path")/.bootstrapd.XXXXXX")"
  cat >"$tmp"
  chmod --reference="$path" -- "$tmp"
  if bootstrap_system_is_root; then
    chown --reference="$path" -- "$tmp"
  fi
  mv -f -- "$tmp" "$path"
}

# fs_untrusted_user PATH — prints the user who could swap a directory above PATH,
# or PATH itself, for a symlink: the owner of the first directory on the way that
# belongs neither to root nor to the admin (who has full sudo anyway). Prints
# nothing if there is none. Root must not follow such a path. Do the work as that
# user instead, so that a symlink leads nowhere the user could not go already.
fs_untrusted_user()
{
  bootstrap_system_is_root || return 0
  local rest="${1#/}" dir="" owner
  while [[ "$rest" == */* ]]; do
    dir+="/${rest%%/*}"
    rest="${rest#*/}"
    # The link itself, then the directory it leads to.
    for owner in $(
      stat -c %U -- "$dir" 2>/dev/null
      stat -Lc %U -- "$dir" 2>/dev/null
    ); do
      if [[ "$owner" != root && "$owner" != "${ADMIN_USER:-root}" ]]; then
        printf '%s\n' "$owner"
        return 0
      fi
    done
  done
}

# fs_permission PATH — prints "mode user:group". Follows a symlink only where
# root is allowed to.
fs_permission()
{
  if [[ -n "$(fs_untrusted_user "$1")" ]]; then
    stat -c '%a %U:%G' -- "$1" 2>/dev/null
  else
    stat -Lc '%a %U:%G' -- "$1" 2>/dev/null
  fi
}

# fs_refuse_symlink PATH — fails if an unprivileged user put a symlink there.
fs_refuse_symlink()
{
  local user
  [[ -L "$1" ]] || return 0
  user="$(fs_untrusted_user "$1")"
  [[ -n "$user" ]] || return 0
  log_error "$1 is a symlink made by $user; not following it as root. Remove it and run apply again"
  return 1
}

# _fs_chown_in USER USER:GROUP PATH — chown for something in a directory of the
# unprivileged USER. Enters the directory first and makes sure that it is theirs,
# so nobody can point PATH elsewhere in the meantime.
_fs_chown_in()
{
  (
    cd -P -- "$(dirname -- "$3")" || exit 1
    if [[ "$(stat -c %U .)" != "$1" ]]; then
      log_error "not changing the owner of $3: its directory does not belong to $1"
      exit 1
    fi
    chown -h "$2" -- "./$(basename -- "$3")"
  )
}

# fs_set_permission PATH MODE [USER:GROUP] — chown and chmod.
fs_set_permission()
{
  local path="$1" mode="$2" owner="${3:-}" user
  user="$(fs_untrusted_user "$path")"
  if [[ -z "$user" ]]; then
    # chown clears setuid and setgid, so it comes first.
    [[ -z "$owner" ]] || bootstrap_chown_if_root "$owner" -- "$path" || return 1
    chmod "$mode" -- "$path"
    return
  fi
  fs_refuse_symlink "$path" || return 1
  # chmod follows symlinks, so the new owner runs it, and nobody does if that
  # would be root.
  if [[ -n "$owner" ]]; then
    if [[ "$(stat -c %U:%G -- "$path")" != "$owner" ]]; then
      _fs_chown_in "$user" "$owner" "$path" || return 1
    fi
    user="${owner%%:*}"
  fi
  [[ "$user" == root ]] || user_run "$user" chmod "$mode" -- "$path"
}

# fs_write PATH MODE [USER:GROUP] — atomically writes stdin to PATH.
fs_write()
{
  local path="$1" mode="$2" owner="${3:-}" dir tmp user
  dir="$(dirname -- "$path")"
  user="$(fs_untrusted_user "$path")"
  if [[ -n "$user" ]]; then
    user_run "$user" sh -euc '
      umask 077
      tmp="$(mktemp "$1/.bootstrapd.XXXXXX")"
      cat >"$tmp"
      chmod "$3" "$tmp"
      mv -fT -- "$tmp" "$2"' sh "$dir" "$path" "$mode" || return 1
    if [[ -n "$owner" && "$owner" != "$user:"* ]]; then
      _fs_chown_in "$user" "$owner" "$path" || return 1
    fi
    return 0
  fi
  fs_mkdir_p "$dir" || return 1
  tmp="$(mktemp "$dir/.bootstrapd.XXXXXX")" || return 1
  if cat >"$tmp" && chmod "$mode" "$tmp" &&
    {
      [[ -z "$owner" ]] || bootstrap_chown_if_root "$owner" -- "$tmp"
    } &&
    mv -f -- "$tmp" "$path"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

# fs_as_owner PATH COMMAND... — runs COMMAND as root, or as the unprivileged
# user who controls PATH.
fs_as_owner()
{
  local user
  user="$(fs_untrusted_user "$1")"
  shift
  if [[ -n "$user" ]]; then
    user_run "$user" "$@"
  else
    "$@"
  fi
}

# fs_remove_empty_dir PATH — the inverse of creating a directory. Leaves it alone
# if something is in it by now, and succeeds if somebody has removed it already.
fs_remove_empty_dir()
{
  # shellcheck disable=SC2016  # $1 belongs to the inner shell
  fs_as_owner "$1" sh -c '
    [ -L "$1" ] || [ ! -d "$1" ] || rmdir --ignore-fail-on-non-empty -- "$1"' sh "$1"
}

# fs_track PATH — registers the exact inverse of whatever is about to happen to
# PATH: restore this very backup if it exists, remove it if it does not.
fs_track()
{
  local path="$1" backup cmd
  if [[ -e "$path" || -L "$path" ]]; then
    backup="$(fs_backup_file "$path")" || return 1
    printf -v cmd 'fs_restore_backup %q %q' "$backup" "$path"
  else
    printf -v cmd 'fs_as_owner %q rm -f -- %q' "$path" "$path"
  fi
  register_rollback "$path" "$cmd"
}

# fs_track_content PATH — like fs_track, for changes that write through a symlink
# (dotfiles): records the file that the symlink leads to.
fs_track_content()
{
  fs_track "$(readlink -f -- "$1")"
}

fs_copy()
{
  local src="$1" dst="$2"
  if cmp -s -- "$src" "$dst"; then
    return 0
  fi
  bootstrap_action_confirm "copy file: $src -> $dst" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would cp $src $dst"
    return 0
  fi
  fs_track "$dst"
  fs_mkdir_p "$(dirname -- "$dst")"
  cp -f -- "$src" "$dst"
}

fs_chmod()
{
  local mode="$1" path="$2"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would chmod $mode $path"
    return 0
  fi
  chmod "$mode" -- "$path"
}

fs_chown()
{
  local owner="$1" path="$2"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would chown $owner $path"
    return 0
  fi
  bootstrap_chown_if_root -- "$owner" "$path"
}

# bootstrap_chown_if_root OWNER PATH... — chown only when running as root.
# Non-root callers (e.g. tests) silently skip; warns once.
bootstrap_chown_if_root()
{
  if ! bootstrap_system_is_root; then
    return 0
  fi
  chown "$@"
}

# backup_file PATH → echoes backup path.
# Backups live under $BOOTSTRAP_STATE/backups/<sha1-of-path>/<basename>.<timestamp>
fs_backup_file()
{
  local path="$1"
  if [[ ! -e "$path" && ! -L "$path" ]]; then
    return 1
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would back up $path"
    return 0
  fi
  local bucket ts backup
  bucket="$(printf '%s' "$path" | sha1sum | awk '{print $1}')"
  ts="$(date -u +'%Y%m%dT%H%M%S%N')"
  local dir="$BOOTSTRAP_STATE/backups/$bucket"
  fs_mkdir_p "$dir"
  backup="$dir/$(basename -- "$path").$ts"
  cp -a -- "$path" "$backup"
  printf '%s\n' "$backup"
}

fs_restore_backup()
{
  local backup="$1" target="$2"
  if [[ ! -e "$backup" && ! -L "$backup" ]]; then
    log_warn "no backup to restore: $backup"
    return 1
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would restore $backup -> $target"
    return 0
  fi
  if [[ -z "$(fs_untrusted_user "$target")" ]]; then
    fs_mkdir_p "$(dirname -- "$target")"
    cp -aT --remove-destination -- "$backup" "$target"
  elif [[ -L "$backup" ]]; then
    fs_as_owner "$target" ln -sfnT -- "$(readlink -- "$backup")" "$target"
  else
    fs_write "$target" "$(stat -c %a -- "$backup")" "$(stat -c %U:%G -- "$backup")" <"$backup"
  fi
}

# sha256 of a file or stdin. Echoes hex.
fs_sha256_file()
{
  sha256sum -- "$1" | awk '{print $1}'
}
