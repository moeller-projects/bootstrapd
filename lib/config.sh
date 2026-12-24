#!/usr/bin/env bash
# lib/config.sh — load and validate bootstrap.conf.
# Deps: log, system, users.
set -Eeuo pipefail

# Every known key with its default. Keys that are not listed here have no
# effect; loading a config that sets one logs a warning.
_BOOTSTRAP_DEFAULTS=(
  "HOSTNAME="
  "TIMEZONE=UTC"
  "LOCALE=en_US.UTF-8"
  "ADMIN_USER=admin"
  "DEPLOY_USER=deploy"
  "AGENT_USER=agent"
  "AGENT_MEMORY_MAX=80%"
  "DEPLOY_SUDO_RESTRICTED=true"
  "DEPLOY_SSH_ENABLED=false"
  "SSH_PORT=22"
  "SSH_ACCESS=public"
  "SSH_PUBLIC_KEYS="
  "SRV_ROOT=/srv"
  "GIT_DEFAULT_BRANCH=main"
  "GIT_USER_NAME="
  "GIT_USER_EMAIL="
  "ENABLE_ZSH=true"
  "ENABLE_ZSH_DEFAULT=false"
  "ENABLE_STARSHIP=true"
  "ENABLE_TMUX=true"
  "ENABLE_PODMAN=true"
  "ENABLE_OPENCLAW=true"
  "ENABLE_PI=true"
  "ENABLE_CODEX=true"
  "ENABLE_CLAUDE=true"
  "ENABLE_OLLAMA=false"
  "ENABLE_GITHUB_CLI=true"
  "ENABLE_TAILSCALE=true"
  "TAILSCALE_AUTH_KEY="
  "ENABLE_PIGEONS=false"
  "ENABLE_CADDY=false"
  "ENABLE_FAIL2BAN=true"
  "ENABLE_APPARMOR=true"
  "ENABLE_AUTO_UPDATES=true"
  "ENABLE_MONITORING=true"
  "ENABLE_T3CODE=false"
  "NODE_VERSION=26"
  "DOTNET_CHANNEL=10.0"
  "PYTHON_VERSION=3.12"
  "PODMAN_STORAGE=/var/lib/containers/storage"
  "PODMAN_REGISTRIES=docker.io quay.io ghcr.io"
)

bootstrap_config_load()
{
  local path="${BOOTSTRAP_CONFIG:-$BOOTSTRAP_ROOT/bootstrap.conf}"
  if [[ ! -r "$path" ]]; then
    log_warn "config file not readable: $path (using defaults)"
  else
    # An unquoted value with spaces runs its second word as a command. Catch
    # that in a scratch shell before sourcing the file here.
    local problem
    if ! problem="$(bash -c 'set -eu; . "$1"' _ "$(realpath -- "$path")" 2>&1)"; then
      die "invalid config $path: ${problem:-unknown error} (values with spaces need quotes)"
    fi
    # shellcheck disable=SC1090
    . "$(realpath -- "$path")"
    log_debug "loaded config: $path"
    _bootstrap_config_warn_unknown "$path"
  fi

  # Apply defaults for unset and empty keys, then export for child processes.
  local entry key
  for entry in "${_BOOTSTRAP_DEFAULTS[@]}"; do
    key="${entry%%=*}"
    if [[ -z "${!key:-}" ]]; then
      printf -v "$key" '%s' "${entry#*=}"
    fi
    # shellcheck disable=SC2163
    export "$key"
  done
}

_bootstrap_config_warn_unknown()
{
  local path="$1" key known
  known=" $(printf '%s ' "${_BOOTSTRAP_DEFAULTS[@]%%=*}")"
  while IFS= read -r key; do
    [[ "$known" == *" $key "* ]] || log_warn "unknown key in $path has no effect: $key"
  done < <(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Z][A-Z0-9_]*)=.*/\2/p' "$path" | sort -u)
}

# bootstrap_config_validate — reports every invalid value; non-zero if any.
# Runs before the first change so a typo cannot strand a half-applied server.
bootstrap_config_validate()
{
  local rc=0 key
  _config_invalid()
  {
    log_error "bootstrap.conf: $*"
    rc=1
  }

  # A typo must not switch a feature off silently.
  local entry
  for entry in "${_BOOTSTRAP_DEFAULTS[@]}"; do
    key="${entry%%=*}"
    [[ "${entry#*=}" == true || "${entry#*=}" == false ]] || continue
    [[ "${!key,,}" =~ ^(1|true|yes|on|0|false|no|off|)$ ]] || _config_invalid "$key must be true or false: ${!key}"
  done
  for key in ADMIN_USER DEPLOY_USER AGENT_USER; do
    [[ "${!key}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || _config_invalid "$key is not a valid user name: ${!key}"
    [[ "${!key}" != "root" ]] || _config_invalid "$key must not be root"
  done
  if [[ "$ADMIN_USER" == "$DEPLOY_USER" || "$ADMIN_USER" == "$AGENT_USER" || "$DEPLOY_USER" == "$AGENT_USER" ]]; then
    _config_invalid "ADMIN_USER, DEPLOY_USER and AGENT_USER must be different"
  fi
  [[ "$AGENT_MEMORY_MAX" =~ ^([1-9][0-9]?%|100%|[1-9][0-9]*[MG]|infinity)$ ]] ||
    _config_invalid "AGENT_MEMORY_MAX must look like 80%, 6G, or infinity: $AGENT_MEMORY_MAX"
  if [[ ! "$SSH_PORT" =~ ^[1-9][0-9]{0,4}$ ]] || ((SSH_PORT > 65535)); then
    _config_invalid "SSH_PORT must be between 1 and 65535: $SSH_PORT"
  fi
  case "$SSH_ACCESS" in
    public) ;;
    tailscale)
      bootstrap_config_bool ENABLE_TAILSCALE ||
        _config_invalid "SSH_ACCESS=tailscale needs ENABLE_TAILSCALE=true"
      ;;
    *) _config_invalid "SSH_ACCESS must be public or tailscale: $SSH_ACCESS" ;;
  esac
  if bootstrap_config_bool ENABLE_T3CODE && ! bootstrap_config_bool ENABLE_CLAUDE &&
    ! bootstrap_config_bool ENABLE_CODEX && ! bootstrap_config_bool ENABLE_PI; then
    log_warn "ENABLE_T3CODE has no coding agent to work with; also set ENABLE_CLAUDE, ENABLE_CODEX, or ENABLE_PI"
  fi
  [[ "$HOSTNAME" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || _config_invalid "HOSTNAME is not valid: $HOSTNAME"
  # Without these files (a minimal image), 10-base installs them first.
  local zones=/usr/share/zoneinfo locales=/usr/share/i18n/SUPPORTED
  if [[ ! "$TIMEZONE" =~ ^[A-Za-z0-9+_-]+(/[A-Za-z0-9+_-]+)*$ ]] ||
    [[ -d "$zones" && ! -f "$zones/$TIMEZONE" ]]; then
    _config_invalid "TIMEZONE is not a known time zone, such as Europe/Berlin: $TIMEZONE"
  fi
  if [[ ! "$LOCALE" =~ ^[A-Za-z_]+\.UTF-8(@[a-z]+)?$ ]] ||
    {
      [[ "$LOCALE" != C.UTF-8 && -f "$locales" ]] && ! grep -qxF -- "$LOCALE UTF-8" "$locales"
    }; then
    _config_invalid "LOCALE is not a known UTF-8 locale, such as en_US.UTF-8: $LOCALE"
  fi
  [[ "$SRV_ROOT" =~ ^/[A-Za-z0-9._/-]*[A-Za-z0-9]$ ]] || _config_invalid "SRV_ROOT must be an absolute path: $SRV_ROOT"
  [[ "$NODE_VERSION" =~ ^[0-9]+$ ]] || _config_invalid "NODE_VERSION must be a major version: $NODE_VERSION"
  [[ "$DOTNET_CHANNEL" =~ ^[0-9]+\.[0-9]+$ ]] || _config_invalid "DOTNET_CHANNEL must look like 10.0: $DOTNET_CHANNEL"
  [[ "$PYTHON_VERSION" =~ ^3\.[0-9]+$ ]] || _config_invalid "PYTHON_VERSION must look like 3.12: $PYTHON_VERSION"

  if command -v ssh-keygen >/dev/null; then
    local line
    while IFS= read -r line; do
      ssh_key_valid "$line" ||
        _config_invalid "SSH_PUBLIC_KEYS contains a line that is not a valid key: ${line:0:60}"
    done < <(ssh_configured_keys)
  fi
  unset -f _config_invalid
  return "$rc"
}

# bootstrap_config_checksum [KEY...] — fingerprint of the given (default: all)
# effective values. The auth key is left out: replacing it changes nothing.
bootstrap_config_checksum()
{
  local -a keys=("$@")
  ((${#keys[@]})) || keys=("${_BOOTSTRAP_DEFAULTS[@]%%=*}")
  local key
  for key in "${keys[@]}"; do
    [[ "$key" == "TAILSCALE_AUTH_KEY" ]] && continue
    printf '%s=%s\n' "$key" "${!key:-}"
  done | sha256sum | awk '{print $1}'
}

bootstrap_config_summary()
{
  log_debug "config: HOSTNAME=${HOSTNAME:-} TIMEZONE=${TIMEZONE:-} ADMIN_USER=${ADMIN_USER:-}"
}

# Convenience: resolve a boolean config key. Returns 0 (true) or 1 (false).
bootstrap_config_bool()
{
  local key="$1"
  local val=""
  if [[ -n "$key" ]]; then
    val="${!key:-}"
  fi
  case "${val,,}" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}
