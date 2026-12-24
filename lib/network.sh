#!/usr/bin/env bash
# lib/network.sh — connectivity checks and downloads.
# Deps: log, fs, system, versions.
set -Eeuo pipefail

# Wait up to N seconds for the network to come up. Many networks drop ICMP, so a
# TCP connection counts as well.
net_wait_online()
{
  local seconds="${1:-30}"
  local i host="1.1.1.1"
  for ((i = 0; i < seconds; i++)); do
    if ping -c1 -W2 "$host" >/dev/null 2>&1 || net_tcp_probe "$host" 443; then
      return 0
    fi
    sleep 1
  done
  return 1
}

net_dns_resolves()
{
  local host="$1"
  getent hosts "$host" >/dev/null 2>&1
}

# net_download URL DEST [mode]
net_download()
{
  local url="$1" dest="$2" mode="${3:-}"
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would download $url -> $dest"
    return 0
  fi
  fs_mkdir_p "$(dirname -- "$dest")"
  curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 \
    --retry 5 --connect-timeout 15 --max-time 600 -o "$dest" -- "$url" || return $?
  if [[ -n "$mode" ]]; then
    chmod "$mode" -- "$dest"
  fi
}

# net_release_current NAME [COMMAND...] — true if /usr/local/bin has the release
# that lib/versions.sh pins. NAME is also its command unless COMMANDs are given.
# A command that comes from elsewhere, such as a distro package, is left alone.
net_release_current()
{
  local name="$1" cmd path sum
  shift
  for cmd in "${@:-$name}"; do
    path="$(command -v "$cmd")" || return 1
    [[ "$path" == /usr/local/bin/* ]] || return 0
  done
  sum="${BOOTSTRAP_RELEASES[$name.$(bootstrap_system_arch).sha256]:-}"
  [[ "$(cat "$BOOTSTRAP_STATE/$name.release" 2>/dev/null)" == "$sum" ]]
}

# net_install_release NAME [MEMBER...] — installs a pinned release from
# lib/versions.sh to /usr/local/bin after checking its SHA-256. MEMBERs are the
# paths of the binaries inside a .tar.gz or .zip archive.
net_install_release()
{
  local name="$1" arch url sum dir rc=0
  shift
  arch="$(bootstrap_system_arch)"
  url="${BOOTSTRAP_RELEASES[$name.$arch.url]:-}"
  sum="${BOOTSTRAP_RELEASES[$name.$arch.sha256]:-}"
  if [[ -z "$url" || -z "$sum" ]]; then
    log_error "no pinned $name release for $arch"
    return 1
  fi
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would install $name from $url"
    return 0
  fi
  dir="$(mktemp -d)"
  _net_install_release_from "$dir" "$url" "$sum" "$name" "$@" || rc=$?
  rm -rf -- "$dir"
  return "$rc"
}

_net_install_release_from()
{
  local dir="$1" url="$2" sum="$3" name="$4" file="$1/artifact" member dest
  shift 4
  net_download "$url" "$file" || return 1
  if ! printf '%s  %s\n' "$sum" "$file" | sha256sum --check --status; then
    log_error "checksum mismatch, not installing: $url"
    return 1
  fi
  case "$url" in
    *.tar.gz) tar -xzf "$file" -C "$dir" || return 1 ;;
    *.zip) unzip -q "$file" -d "$dir" || return 1 ;;
    *)
      mv -- "$file" "$dir/$name"
      set -- "$name"
      ;;
  esac
  for member in "$@"; do
    dest="/usr/local/bin/${member##*/}"
    fs_track "$dest" || return 1
    rm -f -- "$dest"
    install -m 0755 -- "$dir/$member" "$dest" || return 1
  done
  fs_track "$BOOTSTRAP_STATE/$name.release" || return 1
  printf '%s\n' "$sum" >"$BOOTSTRAP_STATE/$name.release"
}

# net_run_installer URL [ARGS...] — downloads a vendor install script completely
# before running it, so a cut connection cannot execute half a script. The
# content is whatever the vendor serves today: prefer net_install_release.
net_run_installer()
{
  local url="$1" script rc=0
  shift
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would run installer $url"
    return 0
  fi
  script="$(mktemp)"
  net_download "$url" "$script" || rc=$?
  if ((rc == 0)); then
    log_command bash "$script" "$@" </dev/null || rc=$?
  fi
  rm -f -- "$script"
  if ((rc != 0)); then
    log_error "installer failed: $url"
  fi
  return "$rc"
}

# net_port_listening PORT  — true if anything is listening on the local port.
net_port_listening()
{
  local port="$1"
  [[ -n "$(ss -Hltn "sport = :${port}" 2>/dev/null)" ]]
}

# net_tcp_probe HOST PORT  — true if HOST:PORT accepts a TCP connection within 5s.
net_tcp_probe()
{
  local host="$1" port="$2"
  timeout 5 bash -c "exec 3<>/dev/tcp/${host}/${port}" >/dev/null 2>&1
}

# net_run_installer_as USER URL — like net_run_installer, but without root
# rights, for installers that write to the home directory of USER.
net_run_installer_as()
{
  local user="$1" url="$2" script rc=0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would run installer $url as $user"
    return 0
  fi
  script="$(mktemp)"
  net_download "$url" "$script" || rc=$?
  if ((rc == 0)); then
    log_command user_run "$user" sh -s <"$script" || rc=$?
  fi
  rm -f -- "$script"
  return "$rc"
}
