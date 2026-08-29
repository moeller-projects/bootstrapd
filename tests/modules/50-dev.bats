#!/usr/bin/env bats
# tests/modules/50-dev.bats — focused runtime selection tests.

setup() {
  export NODE_VERSION=26
  export BOOTSTRAP_DRY_RUN=0
  export BOOTSTRAP_ACTION_SKIPPED=0
  node() {
    [[ "${1:-}" == "-v" ]] && printf 'v18.20.0\n'
  }
  log_info() { :; }
  . "$BATS_TEST_DIRNAME/../../modules/50-dev.sh"
}

@test "50-dev: check rejects a different Node major" {
  ! mod_50_dev_check
}

@test "50-dev: check accepts the configured Node major" {
  node() {
    [[ "${1:-}" == "-v" ]] && printf 'v26.0.0\n'
  }
  mod_50_dev_check
}

@test "50-dev: Node install declares fnm runtime dependencies" {
  local installed_packages=""
  ensure_packages() { installed_packages="$*"; }
  ensure_directory() { :; }
  ensure_symlink() { :; }
  ensure_file() { :; }
  bootstrap_action_confirm() { BOOTSTRAP_ACTION_SKIPPED=0; }
  BOOTSTRAP_DRY_RUN=1

  _install_node_with_fnm 26

  [[ "$installed_packages" == "libatomic1 unzip" ]]
}

@test "50-dev: Debian 13 uses the Microsoft repository package" {
  local downloaded_url=""
  bootstrap_system_distro() { printf 'debian\n'; }
  bootstrap_system_version() { printf '13\n'; }
  pkg_installed() { return 1; }
  bootstrap_action_confirm() { BOOTSTRAP_ACTION_SKIPPED=0; }
  net_download() {
    downloaded_url="$1"
    printf 'package' >"$2"
  }
  dpkg() { [[ "$1" == "--install" && -s "$2" ]]; }
  pkg_update_index() { :; }

  _install_microsoft_repo

  [[ "$downloaded_url" == "https://packages.microsoft.com/config/debian/13/packages-microsoft-prod.deb" ]]
}
