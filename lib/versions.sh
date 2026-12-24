#!/usr/bin/env bash
# lib/versions.sh — pinned third-party releases and their SHA-256 checksums.
# To update one, change its version, URLs, and both checksums together. GitHub
# lists the checksum of every asset on the release page.
# Deps: none.
set -Eeuo pipefail

# shellcheck disable=SC2034 # used by net_install_release
declare -gA BOOTSTRAP_RELEASES=(
  # fnm 1.39.0
  [fnm.amd64.url]=https://github.com/Schniz/fnm/releases/download/v1.39.0/fnm-linux.zip
  [fnm.amd64.sha256]=7807664f39d39fc518da1c35ba0181e4b3267603c4b1dedeb4b5fc6ae440a224
  [fnm.arm64.url]=https://github.com/Schniz/fnm/releases/download/v1.39.0/fnm-arm64.zip
  [fnm.arm64.sha256]=4eaff58b2c5bf30d0934027572dd0b5bbb60d2a1af309230b53662d4b1d45599

  # uv 0.14.0
  [uv.amd64.url]=https://github.com/astral-sh/uv/releases/download/0.14.0/uv-x86_64-unknown-linux-gnu.tar.gz
  [uv.amd64.sha256]=5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9
  [uv.arm64.url]=https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-unknown-linux-gnu.tar.gz
  [uv.arm64.sha256]=8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef

  # starship 1.28.1
  [starship.amd64.url]=https://github.com/starship/starship/releases/download/v1.28.1/starship-x86_64-unknown-linux-musl.tar.gz
  [starship.amd64.sha256]=e37c84a07c3ed34da273934c2474380ddac1f1c67a6593051e8a938b04e3e168
  [starship.arm64.url]=https://github.com/starship/starship/releases/download/v1.28.1/starship-aarch64-unknown-linux-musl.tar.gz
  [starship.arm64.sha256]=d75976c3c9dc52da148657e7615ac04f7aa93ae0c87e5c67cd938e252812bdb4

  # yq 4.55.1
  [yq.amd64.url]=https://github.com/mikefarah/yq/releases/download/v4.55.1/yq_linux_amd64
  [yq.amd64.sha256]=6e92be74575f4a03255b0aff9f7fcba37071a26c955387d4f62ca21ed4e190e9
  [yq.arm64.url]=https://github.com/mikefarah/yq/releases/download/v4.55.1/yq_linux_arm64
  [yq.arm64.sha256]=69d0349df0e6b6bcedc7261d4672c09169505fbbbce277e4a20dcec8ee7580e9
)
