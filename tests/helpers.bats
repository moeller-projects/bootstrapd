#!/usr/bin/env bats
# tests/helpers.bats — unit tests for lib/ensure.sh and friends.
# These tests build a minimal sandbox in TEST_TMPDIR and exercise the helpers
# without touching the host filesystem outside that directory.

load test_helper

setup()
{
  setup_sandbox
}

teardown()
{
  teardown_sandbox
}

@test "fs_atomic_write creates a file" {
  fs_atomic_write "$TEST_TMPDIR/hello.txt" "hello world"
  [[ "$(cat "$TEST_TMPDIR/hello.txt")" == "hello world" ]]
}

@test "fs_atomic_write is idempotent" {
  fs_atomic_write "$TEST_TMPDIR/hello.txt" "hello world"
  local before after
  before="$(sha256sum "$TEST_TMPDIR/hello.txt" | awk '{print $1}')"
  fs_atomic_write "$TEST_TMPDIR/hello.txt" "hello world"
  after="$(sha256sum "$TEST_TMPDIR/hello.txt" | awk '{print $1}')"
  [[ "$before" == "$after" ]]
}

@test "ensure_directory is idempotent" {
  ensure_directory "$TEST_TMPDIR/dir" 0755
  ensure_directory "$TEST_TMPDIR/dir" 0755
  [[ -d "$TEST_TMPDIR/dir" ]]
}

@test "ensure_file is idempotent" {
  ensure_file "$TEST_TMPDIR/conf" "key=value" 0644
  ensure_file "$TEST_TMPDIR/conf" "key=value" 0644
  [[ "$(cat "$TEST_TMPDIR/conf")" == "key=value" ]]
}

@test "ensure_file updates content when changed" {
  ensure_file "$TEST_TMPDIR/conf" "key=value"
  ensure_file "$TEST_TMPDIR/conf" "key=newvalue"
  [[ "$(cat "$TEST_TMPDIR/conf")" == "key=newvalue" ]]
}

@test "ensure_line appends when missing" {
  printf '' >"$TEST_TMPDIR/conf"
  ensure_line "$TEST_TMPDIR/conf" "PermitRootLogin no"
  grep -qxF "PermitRootLogin no" "$TEST_TMPDIR/conf"
}

@test "ensure_line replaces existing key" {
  printf 'PermitRootLogin yes\nOther 1\n' >"$TEST_TMPDIR/conf"
  ensure_line "$TEST_TMPDIR/conf" "PermitRootLogin no"
  grep -qxF "PermitRootLogin no" "$TEST_TMPDIR/conf"
  grep -qxF "Other 1" "$TEST_TMPDIR/conf"
}

@test "ensure_block appends on first run" {
  ensure_block "$TEST_TMPDIR/conf" "marker-a" "line1\nline2"
  grep -qF "BEGIN marker-a" "$TEST_TMPDIR/conf"
  grep -qF "END marker-a" "$TEST_TMPDIR/conf"
  grep -qF "line1" "$TEST_TMPDIR/conf"
}

@test "ensure_block replaces on second run" {
  ensure_block "$TEST_TMPDIR/conf" "marker-a" "first"
  ensure_block "$TEST_TMPDIR/conf" "marker-a" "second"
  grep -qF "second" "$TEST_TMPDIR/conf"
  refute grep -qF "first" "$TEST_TMPDIR/conf"
}

@test "ensure_symlink is idempotent" {
  touch "$TEST_TMPDIR/target"
  ensure_symlink "$TEST_TMPDIR/link" "$TEST_TMPDIR/target"
  ensure_symlink "$TEST_TMPDIR/link" "$TEST_TMPDIR/target"
  [[ "$(readlink "$TEST_TMPDIR/link")" == "$TEST_TMPDIR/target" ]]
}

@test "ensure_permission is idempotent" {
  touch "$TEST_TMPDIR/file"
  ensure_permission "$TEST_TMPDIR/file" 0600
  ensure_permission "$TEST_TMPDIR/file" 0600
  [[ "$(stat -c '%a' "$TEST_TMPDIR/file")" == "600" ]]
}

@test "ensure_permission changes when asked" {
  touch "$TEST_TMPDIR/file"
  ensure_permission "$TEST_TMPDIR/file" 0600
  ensure_permission "$TEST_TMPDIR/file" 0644
  [[ "$(stat -c '%a' "$TEST_TMPDIR/file")" == "644" ]]
}

@test "rollback registry records and replays" {
  touch "$TEST_TMPDIR/conf"
  echo "original" >"$TEST_TMPDIR/conf"
  fs_backup_file "$TEST_TMPDIR/conf" >/dev/null
  register_rollback "$TEST_TMPDIR/conf" "fs_restore_backup <backup> $TEST_TMPDIR/conf"
  echo "newcontent" >"$TEST_TMPDIR/conf"
  replay_rollback
  [[ "$(cat "$TEST_TMPDIR/conf")" == "original" ]]
}

@test "rollback restores the exact path when basenames match" {
  mkdir -p "$TEST_TMPDIR/one" "$TEST_TMPDIR/two"
  printf 'one' >"$TEST_TMPDIR/one/config"
  printf 'two' >"$TEST_TMPDIR/two/config"
  fs_backup_file "$TEST_TMPDIR/one/config" >/dev/null
  register_rollback "$TEST_TMPDIR/one/config" "fs_restore_backup <backup> $TEST_TMPDIR/one/config"
  printf 'changed' >"$TEST_TMPDIR/one/config"
  replay_rollback
  [[ "$(cat "$TEST_TMPDIR/one/config")" == "one" ]]
  [[ "$(cat "$TEST_TMPDIR/two/config")" == "two" ]]
}

@test "dry-run mode prints but does not write" {
  BOOTSTRAP_DRY_RUN=1
  ensure_file "$TEST_TMPDIR/conf" "x" 0644
  [[ ! -e "$TEST_TMPDIR/conf" ]]
}

@test "ensure_environment_variable sets a key" {
  ensure_environment_variable BOOTSTRAP_TEST_VAR hello /etc/environment 2>/dev/null ||
    ensure_environment_variable BOOTSTRAP_TEST_VAR hello "$TEST_TMPDIR/env"
  if [[ -f "$TEST_TMPDIR/env" ]]; then
    grep -qF "BOOTSTRAP_TEST_VAR=hello" "$TEST_TMPDIR/env"
  fi
}

@test "ensure_environment_variable is idempotent" {
  f="$TEST_TMPDIR/env"
  ensure_environment_variable BOOTSTRAP_TEST_VAR hello "$f"
  ensure_environment_variable BOOTSTRAP_TEST_VAR hello "$f"
  local count
  count="$(grep -c '^BOOTSTRAP_TEST_VAR=' "$f")"
  [[ "$count" == "1" ]]
}

@test "ensure_environment_variable updates value when changed" {
  f="$TEST_TMPDIR/env"
  ensure_environment_variable BOOTSTRAP_TEST_VAR hello "$f"
  ensure_environment_variable BOOTSTRAP_TEST_VAR world "$f"
  grep -qF "BOOTSTRAP_TEST_VAR=world" "$f"
  refute grep -qF "BOOTSTRAP_TEST_VAR=hello" "$f"
}

@test "user_create reuses an existing same-named group" {
  user_exists()
  {
    return 1
  }
  group_exists()
  {
    [[ "$1" == "admin" ]]
  }
  useradd()
  {
    printf '%s\n' "$*"
  }

  local out
  out="$(user_create admin /home/admin /bin/bash)"
  grep -qF -- "--gid admin" <<<"$out"
}

@test "ensure_renamed moves a legacy path and rolls back" {
  echo data >"$TEST_TMPDIR/old.conf"
  ensure_renamed "$TEST_TMPDIR/old.conf" "$TEST_TMPDIR/new.conf"
  ensure_renamed "$TEST_TMPDIR/old.conf" "$TEST_TMPDIR/new.conf"
  [[ ! -e "$TEST_TMPDIR/old.conf" ]]
  [[ "$(cat "$TEST_TMPDIR/new.conf")" == "data" ]]
  replay_rollback
  [[ "$(cat "$TEST_TMPDIR/old.conf")" == "data" ]]
  [[ ! -e "$TEST_TMPDIR/new.conf" ]]
}

@test "ensure_block_renamed lets ensure_block refresh a legacy block" {
  local rc="$TEST_TMPDIR/rc" before
  echo "user line" >"$rc"
  ensure_block "$rc" "old" "one"
  bootstrap_rollback_clear
  before="$(cat "$rc")"
  ensure_block_renamed "$rc" "old" "new"
  ensure_block "$rc" "new" "two"
  [[ "$(grep -c '^# BEGIN ' "$rc")" == "1" ]]
  [[ "$(grep -c '^# END new$' "$rc")" == "1" ]]
  grep -qx "user line" "$rc"
  grep -qx "two" "$rc"
  refute grep -qx "one" "$rc"
  replay_rollback
  [[ "$(cat "$rc")" == "$before" ]]
}


@test "ensure_line keeps mode and position-independent content" {
  printf 'a 1\nb 2\n' >"$TEST_TMPDIR/conf"
  chmod 0640 "$TEST_TMPDIR/conf"
  ensure_line "$TEST_TMPDIR/conf" "a 9"
  [[ "$(cat "$TEST_TMPDIR/conf")" == $'b 2\na 9' ]]
  [[ "$(stat -c '%a' "$TEST_TMPDIR/conf")" == "640" ]]
}

@test "ensure_block keeps mode, symlink, and backslashes" {
  printf 'mine\n' >"$TEST_TMPDIR/real"
  chmod 0644 "$TEST_TMPDIR/real"
  ln -s real "$TEST_TMPDIR/rc"
  ensure_block "$TEST_TMPDIR/rc" m 'one'
  ensure_block "$TEST_TMPDIR/rc" m 'a\nb\\c &'
  [[ -L "$TEST_TMPDIR/rc" ]]
  [[ "$(stat -c '%a' "$TEST_TMPDIR/real")" == "644" ]]
  grep -qxF 'a\nb\\c &' "$TEST_TMPDIR/real"
  grep -qx mine "$TEST_TMPDIR/real"
  refute grep -qx one "$TEST_TMPDIR/real"
}

@test "ensure_block refuses a block without its end marker" {
  printf '# BEGIN m\nprecious\n' >"$TEST_TMPDIR/rc"
  refute ensure_block "$TEST_TMPDIR/rc" m new
  grep -qx precious "$TEST_TMPDIR/rc"
}

@test "ensure_file does not rewrite content that ends in a newline" {
  ensure_file "$TEST_TMPDIR/conf" $'x\n'
  ENSURE_CHANGED=0
  ensure_file "$TEST_TMPDIR/conf" $'x\n'
  [[ "$ENSURE_CHANGED" == "0" ]]
}

@test "ensure_directory and ensure_file correct a drifted mode" {
  ensure_directory "$TEST_TMPDIR/d" 0750
  ensure_file "$TEST_TMPDIR/d/f" x 0640
  chmod 0777 "$TEST_TMPDIR/d" "$TEST_TMPDIR/d/f"
  ensure_directory "$TEST_TMPDIR/d" 0750
  ensure_file "$TEST_TMPDIR/d/f" x 0640
  [[ "$(stat -c '%a' "$TEST_TMPDIR/d")" == "750" ]]
  [[ "$(stat -c '%a' "$TEST_TMPDIR/d/f")" == "640" ]]
}

@test "ensure_package rejects more than one package" {
  run ensure_package one two
  [[ "$status" -ne 0 ]]
}

@test "ensure_commented_out disables a key in any case, once" {
  printf 'port 22\nPort 2222\n#Port 1\nPortal x\n' >"$TEST_TMPDIR/conf"
  ensure_commented_out "$TEST_TMPDIR/conf" Port
  ensure_commented_out "$TEST_TMPDIR/conf" Port
  [[ "$(grep -c '^# managed by bootstrapd: ' "$TEST_TMPDIR/conf")" == "2" ]]
  grep -qx 'Portal x' "$TEST_TMPDIR/conf"
}

@test "rollback returns to the original after several edits, with odd file names" {
  local f="$TEST_TMPDIR/it's a \$file"
  printf 'A orig\nB orig\n' >"$f"
  ensure_line "$f" "A new"
  ensure_line "$f" "B new"
  ensure_file "$f" "all new"
  replay_rollback
  [[ "$(cat "$f")" == $'A orig\nB orig' ]]
}

@test "restoring a symlink does not write through it" {
  printf 'target\n' >"$TEST_TMPDIR/target"
  ln -s target "$TEST_TMPDIR/link"
  ensure_symlink "$TEST_TMPDIR/link" elsewhere
  replay_rollback
  [[ "$(readlink "$TEST_TMPDIR/link")" == "target" ]]
  [[ "$(cat "$TEST_TMPDIR/target")" == "target" ]]
}

@test "rollback restores the file behind a symlinked dotfile" {
  mkdir "$TEST_TMPDIR/dotfiles"
  printf 'mine\n' >"$TEST_TMPDIR/dotfiles/rc"
  ln -s dotfiles/rc "$TEST_TMPDIR/.rc"
  ensure_line "$TEST_TMPDIR/.rc" "added"
  ensure_block "$TEST_TMPDIR/.rc" old "block"
  ensure_block_renamed "$TEST_TMPDIR/.rc" old new
  grep -qx added "$TEST_TMPDIR/dotfiles/rc"
  replay_rollback
  [[ "$(readlink "$TEST_TMPDIR/.rc")" == "dotfiles/rc" ]]
  [[ "$(cat "$TEST_TMPDIR/dotfiles/rc")" == "mine" ]]
}

@test "log_info reaches the log file even without --verbose" {
  [[ -z "$(log_info "quiet change")" ]]
  grep -q "quiet change" "$BOOTSTRAP_STATE/bootstrap.log"
  BOOTSTRAP_DRY_RUN=1
  [[ "$(log_info "planned change")" == *"planned change"* ]]
}

@test "the log keeps the output of commands, and their exit status" {
  local rc=0
  talk() { echo "out $1"; echo "err $1" >&2; return "$2"; }
  log_command talk a 0 >/dev/null
  log_command talk b 7 >/dev/null || rc=$?
  [[ "$rc" == 7 ]]
  [[ "$(grep -cE '^(out|err) [ab]$' "$BOOTSTRAP_STATE/bootstrap.log")" == 4 ]]
}

@test "the log starts over when it is large, and keeps the previous one" {
  local log="$BOOTSTRAP_STATE/bootstrap.log"
  echo first >"$log"
  bootstrap_log_init
  [[ ! -e "$log.1" && -s "$log" ]]
  BOOTSTRAP_LOG_MAX_BYTES=3
  bootstrap_log_init
  [[ "$(cat "$log.1")" == first && ! -s "$log" ]]
}

@test "a release with the wrong checksum is not installed" {
  net_download() { printf 'evil' >"$2"; }
  fs_track() { echo "must not get this far" >&2; exit 1; }
  run net_install_release yq
  [[ "$status" -ne 0 && "$output" == *"checksum mismatch"* ]]
}

@test "a release is current only if it is the pinned one" {
  local where=/usr/local/bin
  command() { [[ "$1" == -v ]] && echo "$where/$2"; }
  bootstrap_system_arch() { echo amd64; }
  refute net_release_current yq
  echo "${BOOTSTRAP_RELEASES[yq.amd64.sha256]}" >"$BOOTSTRAP_STATE/yq.release"
  net_release_current yq
  BOOTSTRAP_RELEASES[yq.amd64.sha256]=new
  refute net_release_current yq
  # Not ours, so not ours to replace.
  where=/usr/bin
  net_release_current yq
  command() { return 1; }
  refute net_release_current yq
}

@test "every pinned release has a URL and a SHA-256 for both architectures" {
  local name arch
  for name in fnm uv starship yq; do
    for arch in amd64 arm64; do
      [[ "${BOOTSTRAP_RELEASES[$name.$arch.url]}" == https://* ]]
      [[ "${BOOTSTRAP_RELEASES[$name.$arch.sha256]}" =~ ^[0-9a-f]{64}$ ]]
    done
  done
}

@test "an apply after the first one works on a fuller disk" {
  bootstrap_system_supported() { :; }
  bootstrap_system_require_root() { :; }
  net_wait_online() { :; }
  net_dns_resolves() { :; }
  df() { printf 'Avail\n 3G\n'; }
  refute runner_preflight
  runner_record_state 10-base ok
  runner_preflight
}

@test "a home under /home is closed to other users" {
  local fake=750 calls=""
  mkdir "$TEST_TMPDIR/home"
  user_home() { echo "/home/../$TEST_TMPDIR/home"; }
  stat() { echo "$fake"; }
  ensure_permission() { calls+="$1 $2;"; }
  refute user_home_open x
  ensure_home_private x
  [[ -z "$calls" ]]
  fake=755
  user_home_open x
  ensure_home_private x
  [[ "$calls" == *"/home 0750;" ]]
  # Such as /var/www of www-data.
  user_home() { echo "$TEST_TMPDIR/home"; }
  refute user_home_open x
}

@test "a pending restart is reported until it has happened" {
  RESTART_FLAG="$TEST_TMPDIR/reboot-required"
  _doctor_no_restart_pending
  [[ -z "$(bootstrap_system_warn_restart 2>&1)" ]]
  : >"$RESTART_FLAG"
  refute _doctor_no_restart_pending
  [[ "$(bootstrap_system_warn_restart 2>&1)" == *"finish an update. "*"sudo reboot"* ]]
  printf 'linux-image-1\nlibc6\nlinux-image-1\n' >"$RESTART_FLAG.pkgs"
  [[ "$(_doctor_no_restart_pending)" == *"update of: libc6 linux-image-1;"* ]]
}

@test "a download survives a temporary server error" {
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=DNS:localhost \
    -keyout "$TEST_TMPDIR/key" -out "$TEST_TMPDIR/cert" 2>/dev/null
  python3 - "$TEST_TMPDIR" 3>&- <<'PY' &
import http.server, os, ssl, sys
d = sys.argv[1]
count = 0
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        global count
        count += 1
        self.send_response(502 if count == 1 else 200)
        self.end_headers()
        self.wfile.write(b"error" if count == 1 else b"file")
    def log_message(self, *args): pass
server = http.server.HTTPServer(("localhost", 0), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(d + "/cert", d + "/key")
server.socket = context.wrap_socket(server.socket, server_side=True)
open(d + "/port.part", "w").write(str(server.server_port))
os.rename(d + "/port.part", d + "/port")
server.handle_request()
server.handle_request()
PY
  local server=$! rc=0
  for _ in {1..50}; do
    [[ ! -e "$TEST_TMPDIR/port" ]] || break
    sleep 0.1
  done
  CURL_CA_BUNDLE="$TEST_TMPDIR/cert" net_download "https://localhost:$(cat "$TEST_TMPDIR/port")/x" "$TEST_TMPDIR/file" || rc=$?
  kill "$server" 2>/dev/null || true
  ((rc == 0))
  [[ "$(cat "$TEST_TMPDIR/file")" == "file" ]]
}
