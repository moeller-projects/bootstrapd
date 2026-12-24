#!/usr/bin/env bash
# modules/40-podman.sh — Stage 4: rootless Podman, buildah, skopeo, registries.
set -Eeuo pipefail

mod_40_podman_description()
{
  echo "Podman rootless, buildah, skopeo, Quadlets, registries"
}
mod_40_podman_stage()
{
  echo "4"
}
mod_40_podman_dependencies()
{
  echo "30-security"
}
mod_40_podman_config_keys()
{
  echo "ENABLE_PODMAN ADMIN_USER PODMAN_STORAGE PODMAN_REGISTRIES"
}

# What root's containers need from UFW: a way out, and the name server that Podman
# runs on the host for networks other than the default. Netavark brings its own
# nftables rules, but UFW's default to drop still applies (Debian 13). Rootless
# containers are ordinary processes to the firewall.
PODMAN_UFW_RULES=(
  "route allow in on podman+"
  "allow in on podman+ to any port 53"
)

# "docker.io quay.io" -> "docker.io", "quay.io"
_registries_conf()
{
  local registry list=""
  for registry in $PODMAN_REGISTRIES; do
    list+="${list:+, }\"$registry\""
  done
  cat <<EOS
unqualified-search-registries = [$list]
short-name-mode = "permissive"
EOS
}

_storage_conf()
{
  cat <<EOS
[storage]
driver = "overlay"
runroot = "/run/containers/storage"
graphroot = "$PODMAN_STORAGE"

[storage.options]
mountopt = "nodev"
EOS
}

# Versions before 0.3 made root's containers use fuse-overlayfs, which is several
# times slower than the kernel's overlay. Podman notes that in this file and keeps
# using it, because the kernel reads such layers differently: deleted files would
# come back. So the switch has to wait until no layer is left.
_overlay_uses_fuse()
{
  [[ "$(cat "$PODMAN_STORAGE/overlay/.has-mount-program" 2>/dev/null)" == true ]]
}

_overlay_empty()
{
  [[ -z "$(find "$PODMAN_STORAGE/overlay" -mindepth 1 -maxdepth 1 -type d ! -name l ! -name staging -print -quit)" ]]
}

_switch_to_kernel_overlay()
{
  _overlay_uses_fuse || return 0
  if ! _overlay_empty; then
    log_warn "root's containers stay on the slower fuse-overlayfs while images from before exist. To switch, remove root's containers and images (sudo podman rm -af; sudo podman rmi -af), then run apply"
    return 0
  fi
  log_info "switching root's containers to the kernel's overlay"
  ((BOOTSTRAP_DRY_RUN)) || rm -f -- "$PODMAN_STORAGE/overlay/.has-mount-program"
}

# _ensure_subids FILE USER — gives USER 65536 subordinate IDs after the highest
# range in use. useradd does this for new users, not for existing ones.
_ensure_subids()
{
  local file="$1" user="$2" start
  if grep -qE "^${user}:" "$file" 2>/dev/null; then
    return 0
  fi
  start="$(awk -F: 'BEGIN {max = 100000} $2 + $3 > max {max = $2 + $3} END {print max}' "$file" 2>/dev/null || echo 100000)"
  ensure_line "$file" "${user}:${start}:65536"
}

mod_40_podman_check()
{
  bootstrap_config_bool ENABLE_PODMAN || return 0
  local cmd
  for cmd in podman buildah skopeo; do
    command -v "$cmd" >/dev/null || return 1
  done
  local rule
  for rule in "${PODMAN_UFW_RULES[@]}"; do
    ufw_has_rule "$rule" || return 1
  done
  ! _overlay_uses_fuse || ! _overlay_empty || return 1
  # Fails if registries.conf or storage.conf is broken.
  podman info >/dev/null 2>&1
}

mod_40_podman_install()
{
  bootstrap_config_bool ENABLE_PODMAN || return 0
  # Before the packages: Podman's services start right after installation and
  # would record another storage driver, which it refuses to change later.
  ensure_file /etc/containers/registries.conf "$(_registries_conf)"$'\n'
  ensure_file /etc/containers/storage.conf "$(_storage_conf)"$'\n'
  ensure_packages podman buildah skopeo uidmap fuse-overlayfs slirp4netns \
    dbus-user-session
  # Podman only recommends these. Which ones it uses depends on its version.
  ensure_packages_available passt netavark aardvark-dns containernetworking-plugins crun catatonit

  _switch_to_kernel_overlay

  local rule
  for rule in "${PODMAN_UFW_RULES[@]}"; do
    ensure_ufw_rule "$rule"
  done

  _ensure_subids /etc/subuid "$ADMIN_USER"
  _ensure_subids /etc/subgid "$ADMIN_USER"

  # Lingering lets user services (Quadlets) start without an open session.
  ensure_linger "$ADMIN_USER"

  _install_quadlet_example
}

# Quadlets need Podman 4.4; Debian 12 has 4.3.
_podman_has_quadlets()
{
  [[ -e /usr/lib/systemd/user-generators/podman-user-generator ]]
}

_install_quadlet_example()
{
  local dir=/usr/share/bootstrapd/quadlets
  ensure_renamed /usr/share/bootstrapx /usr/share/bootstrapd
  if ((!BOOTSTRAP_DRY_RUN)) && ! _podman_has_quadlets; then
    log_info "this release's Podman does not support Quadlets; not installing the example"
    ensure_file_absent "$dir/examples/hello.container"
    return
  fi
  ensure_directory /usr/share/bootstrapd 0755 root:root
  ensure_directory "$dir" 0755 root:root
  ensure_directory "$dir/examples" 0755 root:root
  fs_copy "$BOOTSTRAP_FILES/quadlets/hello.container" "$dir/examples/hello.container"
}

mod_40_podman_validate()
{
  bootstrap_config_bool ENABLE_PODMAN || return 0
  local rc=0
  podman info >/dev/null || {
    log_error "podman does not work as root"
    rc=1
  }
  user_run "$ADMIN_USER" podman info >/dev/null || {
    log_error "podman does not work for $ADMIN_USER"
    rc=1
  }
  return "$rc"
}

mod_40_podman_rollback()
{
  # Config files and linger are in the rollback registry. Packages, images,
  # and containers stay.
  :
}
