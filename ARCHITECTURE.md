# Architecture

bootstrapd is a small declarative configuration-management framework. The whole thing is one entry script, a set of libraries, and a directory of self-describing modules. The framework's job is to run the same set of idempotent modules whenever state drifts, with the same observable end state.

## Flow

```
bootstrap.sh <command> [options]
   │
   ▼
preflight (stage 0, on apply)
   │ distro / arch / root / net / dns / disk / memory / time
   ▼
load bootstrap.conf
   │
   ▼
discover modules in modules/*.sh
   │
   ▼
topological sort by dependencies()
   │
   ▼
for each module (in order, gated by stage / --only):
   ├─ up to date?         ← last run ok, module and its config keys unchanged,
   │                         and check() returns 0; then nothing else runs
   ├─ begin module transaction
   ├─ install()            ← each mutation may prompt in --interactive
   │     │
   │     ▼ each reversible mutation:
   │       - confirm action when interactive
   │       - register exact inverse before mutation
   │       - apply change
   │       - log
   ├─ validate()           ← failure aborts transaction
   ├─ commit transaction   ← records stay for a later rollback
   └─ record state (state/<module>.state)
```

## Commands

| Command | Maps to | Description |
|---|---|---|
| `apply` | preflight + runner_run_all | Reconcile to desired state |
| `validate` | runner_plan + runner_pending_reason | List modules that apply would run, and why |
| `status` | read state files | Print last-known module status |
| `doctor` | doctor_run | Diagnostics; exits 1 if a check fails |
| `update` | git pull + apply --upgrade | Pull latest framework, re-apply with it, and upgrade software |
| `backup` | tar state/ + bootstrap.conf | Snapshot |
| `restore` | tar extract | Restore from snapshot |
| `rollback` | runner_rollback_all | Undo module(s) |
| `clean` | find + delete | Remove transient state |

## Modules

The module set is intentionally narrow. Each module is a single Bash file under `modules/`. The runner discovers them, sources them once, and calls functions whose names start with `mod_<NN>_<name>_`.

### Module roster

| ID | Stage | Purpose |
|---|---|---|
| `10-base` | 1 | apt update + base packages; hostname, timezone, locale; chrony; unattended-upgrades |
| `20-users` | 1 | Least-privilege users: admin (full sudo + SSH), deploy (restricted sudo, locked password), agent (nologin, no SSH, no sudo) |
| `25-filesystem` | 1 | `/srv` hierarchy with role-based ownership and `/srv/agent` runtime dirs |
| `28-tailscale` | 2 | Tailscale; runs after `30-security`; applies `SSH_ACCESS=tailscale` |
| `29-pigeons` | 2 | Optional SSH-over-QUIC service |
| `30-security` | 2 | SSH hardening, UFW, Fail2Ban, AppArmor, auditd, needrestart, curated sysctl |
| `40-podman` | 4 | Rootless Podman, buildah, skopeo, fuse-overlayfs, slirp4netns, subuid/subgid, linger, registries.conf, storage.conf |
| `45-git` | 3 | git + LFS + gh CLI + delta; per-user global config (admin + deploy) |
| `50-dev` | 3 | Language runtimes: Node via fnm, Bun, Python, uv, pipx, ruff, black, .NET SDK, optional T3 Code (runs as agent) |
| `55-shell` | 3 | Modern shell: zsh, starship, fzf, zoxide, bat, eza, ripgrep, fd, jq, yq, tmux, direnv, btop |
| `60-ai` | 5 | OpenClaw, Pi, Codex CLI, Claude Code, Ollama — installed system-wide, to be run as `agent` |
| `65-caddy` | 5 | Optional Caddy web server; does not open the firewall |
| `70-monitoring` | 6 | btop, fastfetch, smartmontools + smartd config, vnstat, iotop, iftop, lm-sensors |

The numeric prefix is **not** authoritative for execution order — `dependencies()` is. The prefix exists so `ls modules/` reflects the intended order.

### Module interface

```bash
mod_NN_name_description()  { echo "Short description"; }
mod_NN_name_stage()        { echo "1"; }
mod_NN_name_dependencies() { echo "10-base 30-security"; }
mod_NN_name_check()        { ... return 0; }     # 0 = already done
mod_NN_name_install()      { ... }                # apply changes (idempotent)
mod_NN_name_validate()     { ... return 0; }      # post-install sanity check
mod_NN_name_rollback()     { ... }                # runs after recorded changes were undone
mod_NN_name_config_keys()  { echo "SSH_PORT"; }   # optional: keys that re-run the module
mod_NN_name_upgrade()      { ... }                # optional: runs with --upgrade, before validate
```

### Module processes

Every module function runs in its own Bash process (`lib/module-exec.sh`). Bash ignores `set -e` in any function that is called from `if`, `!`, `&&`, or `||`, including everything that function calls. The runner has to test the result of `install()`, so calling it directly would let a module continue after a failed command and still be recorded as `ok`. The separate process keeps `set -e` working and contains `exit`, `cd`, and `PATH` changes.

`check()` must be **fast and read-only**. No file mutations, no service restarts, no package installs.

`install()` always goes through `ensure_*` helpers. Never call `apt`, `systemctl`, `useradd`, `cp`, `mv`, or `echo >>` directly. Wrap risky operations in backup + register.

`validate()` returns 0 only if every post-condition holds. The runner treats non-zero as a failure and rolls the module back.

## Idempotency model

Every mutation flows through an `ensure_*` helper or an explicitly wrapped module action. The helper:

1. Inspects current state.
2. Returns immediately if the desired state is already met.
3. In interactive mode, requests an explicit decision.
4. Registers an exact inverse before mutation.
5. Applies the change and reports failure.

Examples:

- `ensure_user alice` is a no-op if `id alice` already works.
- `ensure_file /etc/motd "Welcome\n"` overwrites only if the contents differ.
- `ensure_line /etc/smartd.conf "DEVICESCAN -a"` adds the line if missing, replaces it if it differs.
- `ensure_service_enabled ssh` runs `systemctl enable ssh` only if `is-enabled` is not `enabled`.

## Dry-run

`--dry-run` sets `BOOTSTRAP_DRY_RUN=1`. The helpers print what they would do instead of doing it. `install()` runs with every helper in this mode; `validate()` and `rollback()` do not run, and no state is written. Direct commands in a module need their own `BOOTSTRAP_DRY_RUN` guard.

## Rollback

Each module has a transaction. Registered actions replay in reverse order when an action or validation fails. Existing resources restore their exact prior state; newly created resources register a removal inverse. A successful validation commits the transaction. Its records stay in `state/rollback.tsv`, each with the exact backup it restores.

`./bootstrap.sh rollback MODULE` replays that module's records, newest first, then calls its `rollback()` and deletes its state file. `./bootstrap.sh rollback` does this for every module, dependents first. Steps that fail are kept, along with older steps for the same target, so running rollback again can finish them. `20-users` drops the records for the admin account, so rollback cannot lock the operator out.

## State

`state/<module>.state` contains:

```
status=ok
installed_at=2026-07-10T08:13:42Z
module_checksum=...
config_checksum=...
```

`status` is `ok`, `partial` (you skipped an action), or `failed`; `20-users` uses `awaiting_admin_validation` and `admin_validated`. A module is skipped if the last run succeeded, both checksums still match, and `check()` finds no drift. `module_checksum` covers the module, `lib/`, and `files/`, so a new version of bootstrapd runs every module once. Pass `--force` to run it anyway.

`./bootstrap.sh status` prints the table:

```
MODULE                 STATUS                 INSTALLED_AT
------------------------------------------------------------
10-base                ok                     2026-07-10T08:13:42Z
20-users               admin_validated        2026-07-10T08:14:00Z
```

## Configuration loading

`lib/config.sh` reads `bootstrap.conf` (or `--config FILE`) once and exports every key. `apply` validates the values before it changes anything. Unknown keys log a warning.

## Logging

`lib/log.sh` writes to `state/bootstrap.log` and to the terminal with ANSI colors when stderr is a TTY. Levels: `INFO`, `WARN`, `ERROR`, `SUCCESS`, `DEBUG`. The log file always has `INFO`, and the output of apt, npm, and vendor installers. When it exceeds 5 MB, it becomes `bootstrap.log.1` and a new one starts. `--verbose` and `--dry-run` show it on the terminal; `--debug` adds `DEBUG` to both.

## Safety

See [SECURITY.md](SECURITY.md). The runner refuses to enter stage 2 unless the admin login is confirmed, and `sshd` is only reloaded if `sshd -t` accepts the configuration.

The `agent` user is sandboxed by construction: `passwd -l` (locked), `/usr/sbin/nologin`, no `~/.ssh/authorized_keys`, no sudo. The doctor validates every one of these properties at runtime.

## Backups and restores

`./bootstrap.sh backup` snapshots `state/` and `bootstrap.conf` to a gzipped tarball under `./backups/` (or a directory you specify). `./bootstrap.sh restore <file>` extracts it back. The runner itself does not depend on backups; backups are a safety net for the operator.

## Extensibility

Adding a module is a single new file under `modules/`. No registration step, no central manifest. See [MODULE_DEVELOPMENT.md](MODULE_DEVELOPMENT.md).