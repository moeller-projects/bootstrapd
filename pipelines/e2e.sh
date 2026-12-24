#!/usr/bin/env bash
# pipelines/e2e.sh — installs bootstrapd in fresh virtual machines, one per
# supported distribution, all at the same time.
# Usage: ./pipelines/e2e.sh [debian-12] [debian-13] [ubuntu-24.04]
#
# Needs /dev/kvm, qemu-system-x86, qemu-utils, cloud-image-utils, and roughly
# 3 GB of RAM per machine. The host is not modified. Logs: $E2E_DIR.
# E2E_KEEP=1 leaves a machine running after a failure, for a look inside.
set -Eeuo pipefail

# shellcheck source=./_lib.sh
. "$(dirname "$0")/_lib.sh"

E2E_IMAGES="${E2E_IMAGES:-$TOOLS_DIR/images}"
E2E_DIR="${E2E_DIR:-$(mktemp -d)}"
E2E_MEMORY="${E2E_MEMORY:-3072}"
E2E_CPUS="${E2E_CPUS:-2}"

image_url()
{
  case "$1" in
    debian-12) echo https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2 ;;
    debian-13) echo https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2 ;;
    ubuntu-24.04) echo https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img ;;
    *) die "unknown distribution: $1" ;;
  esac
}

# run_vm DISTRO INDEX — boots DISTRO and runs tests/e2e/host.sh against it.
run_vm()
{
  local distro="$1" dir="$E2E_DIR/$1" port=$((22100 + $2 * 10)) url image pid rc=0
  mkdir -p "$dir" "$E2E_IMAGES"
  url="$(image_url "$distro")"
  image="$E2E_IMAGES/${url##*/}"
  if [[ ! -s "$image" ]]; then
    curl -fsSL --retry 5 -o "$image.part" "$url"
    mv -- "$image.part" "$image"
  fi

  ssh-keygen -q -t ed25519 -N '' -C e2e -f "$dir/key" <<<y >/dev/null
  # Like many providers: root logs in with a key, and cloud-init's own sshd
  # drop-in allows passwords.
  cat >"$dir/user-data" <<EOS
#cloud-config
disable_root: false
ssh_pwauth: true
users:
  - name: root
    ssh_authorized_keys: ["$(cat "$dir/key.pub")"]
EOS
  printf 'instance-id: e2e\nlocal-hostname: fresh\n' >"$dir/meta-data"
  cloud-localds "$dir/seed.img" "$dir/user-data" "$dir/meta-data"
  qemu-img create -q -f qcow2 -F qcow2 -b "$(realpath "$image")" "$dir/disk.qcow2" 20G

  qemu-system-x86_64 -enable-kvm -cpu host -smp "$E2E_CPUS" -m "$E2E_MEMORY" \
    -display none -serial "file:$dir/console.log" \
    -drive "file=$dir/disk.qcow2,if=virtio,cache=unsafe" \
    -drive "file=$dir/seed.img,if=virtio,format=raw" \
    -netdev "user,id=n,hostfwd=tcp:127.0.0.1:$port-:22,hostfwd=tcp:127.0.0.1:$((port + 1))-:2222" \
    -device virtio-net-pci,netdev=n &
  pid=$!
  bash "$REPO_ROOT/tests/e2e/host.sh" "$REPO_ROOT" "$dir" "$port" || rc=$?
  if ((rc != 0)) && [[ "${E2E_KEEP:-0}" == "1" ]]; then
    printf 'kept running: ssh -i %s/key -p %s admin@127.0.0.1\n' "$dir" "$port"
    wait "$pid" || true
  fi
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return "$rc"
}

[[ -w /dev/kvm ]] || die "/dev/kvm is not accessible"
distros=("$@")
((${#distros[@]})) || distros=(debian-12 debian-13 ubuntu-24.04)

step "e2e: ${distros[*]} (logs in $E2E_DIR)"
pids=()
for i in "${!distros[@]}"; do
  image_url "${distros[i]}" >/dev/null
  mkdir -p "$E2E_DIR/${distros[i]}"
  run_vm "${distros[i]}" "$i" >"$E2E_DIR/${distros[i]}/run.log" 2>&1 &
  pids+=("$!")
done
fail=0
for i in "${!distros[@]}"; do
  if wait "${pids[i]}"; then
    ok "${distros[i]}: $(grep -c '^PASS' "$E2E_DIR/${distros[i]}/run.log") checks passed"
  else
    err "${distros[i]} failed:"
    tail -n 40 "$E2E_DIR/${distros[i]}/run.log" >&2
    fail=1
  fi
done
((fail == 0)) || die "e2e failed; logs in $E2E_DIR"
ok "e2e passed"
