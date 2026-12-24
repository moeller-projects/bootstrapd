#!/usr/bin/env bash
# lib/packages.sh — apt wrappers used by ensure_package(s) and ensure_repo.
# Deps: log, fs, network.
set -Eeuo pipefail

pkg_installed()
{
  local name="$1"
  dpkg-query -W -f='${Status}' -- "$name" 2>/dev/null |
    grep -q '^install ok installed$'
}

# pkg_available NAME — true if the configured apt sources offer NAME.
pkg_available()
{
  local candidate
  candidate="$(LC_ALL=C apt-cache policy -- "$1" 2>/dev/null | awk '/Candidate:/ {print $2}')"
  [[ -n "$candidate" && "$candidate" != "(none)" ]]
}

# apt-get without questions: keeps locally modified conffiles and waits for
# cloud-init or unattended-upgrades to release the lock.
_apt_get()
{
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE="${NEEDRESTART_MODE:-l}" apt-get \
    -o DPkg::Lock::Timeout=300 -o Acquire::Retries=3 \
    -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    "$@" </dev/null
}

pkg_install()
{
  local name="$1"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would apt-get install -y $name"
    return 0
  fi
  _apt_get install -y --no-install-recommends "$name"
}

pkg_install_many()
{
  local -a names=()
  while (($#)); do
    names+=("$1")
    shift
  done
  if ((${#names[@]} == 0)); then
    return 0
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would apt-get install -y ${names[*]}"
    return 0
  fi
  _apt_get install -y --no-install-recommends "${names[@]}"
}

pkg_update_index()
{
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would apt-get update"
    return 0
  fi
  _apt_get update
}

pkg_upgrade()
{
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would apt-get -y upgrade"
    return 0
  fi
  _apt_get -y upgrade
}

# pkg_repo_add URI NAME [SIGNED_BY] [SUITE] [COMPONENTS] — writes
# /etc/apt/sources.list.d/<name>.sources and refreshes the index. SUITE defaults
# to the release codename (bookworm, noble).
pkg_repo_add()
{
  local uri="$1" name="$2" signed_by="${3:-}" suite="${4:-}" components="${5:-main}"
  local path="/etc/apt/sources.list.d/${name}.sources"
  local body
  suite="${suite:-$(bootstrap_system_codename)}"
  body="Types: deb
URIs: ${uri}
Suites: ${suite}
Components: ${components}
"
  if [[ -n "$signed_by" ]]; then
    body+="Signed-By: ${signed_by}
"
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would write $path and apt-get update"
    return 0
  fi
  fs_track "$path" || return 1
  fs_atomic_write "$path" "$body" || return 1
  pkg_update_index
}

# pkg_gpg_key URL DEST  — downloads a GPG key to /etc/apt/keyrings/<name>.
pkg_gpg_key_install()
{
  local url="$1" dest="$2"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would fetch GPG key $url -> $dest"
    return 0
  fi
  fs_track "$dest" || return 1
  net_download "$url" "$dest" "0644"
}

# pkg_gpg_key_dearmor FILE DEST  — converts ASCII-armored key to binary.
pkg_gpg_key_dearmor()
{
  local src="$1" dest="$2"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would dearmor $src -> $dest"
    return 0
  fi
  fs_mkdir_p "$(dirname -- "$dest")"
  gpg --dearmor <"$src" >"$dest"
  chmod 0644 "$dest"
}

# npm_install_global PACKAGE... — installs npm packages for all users, with
# their commands in /usr/local/bin. The default prefix would tie them to one
# Node.js version and keep them off everyone else's PATH.
npm_install_global()
{
  bootstrap_action_confirm "install from npm: $*" 0 || return 1
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would npm install -g $*"
    return 0
  fi
  npm install --global --prefix /usr/local --no-fund --no-audit --loglevel=error "$@" </dev/null
}
