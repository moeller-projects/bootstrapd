#!/usr/bin/env bash
# kickstart.sh — first run on a fresh server:
#   curl -fsSL https://raw.githubusercontent.com/moeller-projects/bootstrapd/main/kickstart.sh | bash
set -Eeuo pipefail

repo_url="https://github.com/moeller-projects/bootstrapd.git"
dest_dir="/opt/bootstrapd"

fail()
{
  printf 'kickstart.sh: %s\n' "$*" >&2
  exit 1
}

# Everything is in a function that is called on the last line, so a download
# that breaks off halfway runs nothing.
main()
{
  [[ ${EUID:-$(id -u)} -eq 0 ]] || fail "run as root"

  if ! command -v git >/dev/null 2>&1; then
    apt-get update
    apt-get install -y git ca-certificates
  fi

  if [[ -d "$dest_dir/.git" ]]; then
    git -C "$dest_dir" pull --ff-only
  elif [[ -e "$dest_dir" ]]; then
    fail "$dest_dir exists and is not a git checkout"
  else
    git clone "$repo_url" "$dest_dir"
  fi
  cd "$dest_dir"

  # With `curl | bash`, stdin is this script. Ask on the terminal instead.
  local has_tty=0
  if {
    : </dev/tty
  } 2>/dev/null; then
    has_tty=1
  fi

  if [[ ! -r bootstrap.conf ]]; then
    install -m 0600 examples/bootstrap.conf.example bootstrap.conf
    ((has_tty)) || fail "edit $dest_dir/bootstrap.conf, then run $dest_dir/bootstrap.sh apply"
    local editor="${EDITOR:-}"
    if [[ -z "$editor" ]]; then
      editor="$(command -v nano || command -v vi)" || fail "no editor found; edit $dest_dir/bootstrap.conf"
    fi
    $editor bootstrap.conf </dev/tty >/dev/tty
  fi

  ((has_tty)) || fail "no terminal; run $dest_dir/bootstrap.sh apply --non-interactive"
  exec ./bootstrap.sh apply --safe </dev/tty
}

main "$@"
