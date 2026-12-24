# bootstrapd

Idempotent configuration management for Linux AI development servers, written in Bash.

bootstrapd manages the **full lifecycle** of an Ubuntu 24.04 LTS or Debian 12/13 server: initial provisioning, ongoing reconciliation, validation, backup, and rollback. Changes to files, services, users, and firewall rules are recorded and can be undone. Installed packages stay, and so does whatever they changed themselves. See [INSTALL.md](INSTALL.md) for what `rollback` covers.

Every change is tested with full installations in x86_64 virtual machines of all three distributions. arm64 is supported by the installers, but not tested.

```
$ bootstrap status
MODULE                STATUS                 INSTALLED_AT
------------------------------------------------------------
10-base               ok                     2026-07-10T10:42:01Z
20-users              admin_validated        2026-07-10T10:43:18Z
25-filesystem         ok                     2026-07-10T10:43:55Z
30-security           ok                     2026-07-10T10:51:09Z
40-podman             ok                     2026-07-10T10:55:33Z
45-git                ok                     2026-07-10T10:58:11Z
50-dev                ok                     2026-07-10T11:02:48Z
55-shell              ok                     2026-07-10T11:05:01Z
60-ai                 ok                     2026-07-10T11:09:25Z
65-caddy              ok                     2026-07-10T11:09:31Z
70-monitoring         ok                     2026-07-10T11:11:55Z
```

## Why

Long-lived AI development servers drift. Tools get upgraded, kernels change, `apt` autoupgrades pull in patches that change defaults, and the original bootstrap becomes stale. bootstrapd is built around the same idea as Terraform or NixOS: **describe the desired state, reconcile on demand, observe the delta**.

## CLI

```
bootstrap.sh <command> [options]

apply                  Reconcile the system to bootstrap.conf
validate               Verify modules and config without applying
status                 Show the recorded state of every module
doctor                 Run the diagnostic suite; exits 1 if a check fails
update                 Pull the latest framework, re-apply, and upgrade software
backup [DIR]           Snapshot state and config
restore SNAPSHOT       Restore state from a snapshot tarball
rollback [MODULE]      Undo recorded changes
clean                  Remove transient logs and tmp files
version                Print version
```

Common options on `apply/validate/status/update`: `--safe`, `--force`, `--upgrade`, `--dry-run`, `--interactive`, `--non-interactive`, `--verbose`, `--debug`, `--only MODULE`, `--stage N`, `--config FILE`.

`--interactive` confirms each pending state-changing action. Each prompt accepts `y` to execute, `s` to skip reversible work, or `q` to abort and roll back the current module transaction. Use `--non-interactive` for CI and cloud-init.

## User model (least privilege)

| User | Purpose | Shell | SSH | Sudo |
|---|---|---|---|---|
| `root` | bootstrap + emergency only | n/a | disabled after stage 1 | n/a |
| `admin` | primary operator | bash/zsh | key only | full (NOPASSWD) |
| `deploy` | CI/CD | nologin | off by default | restricted (reload/restart services, `podman pull`, `deploy-*`) |
| `agent` | AI tooling runtime | nologin | never | never |

Root installs all software once, for every user. `admin` does not own it but can run it, and adds personal tools without sudo: `npm install -g`, `fnm install`, and `uv tool install` write to `~/.local`.

AI tools are meant to run as `agent`, which has no sudo and no SSH access:

```bash
sudo -u agent -H env -C /srv/agent/workspace claude
```

## Filesystem

Shared runtime lives under `/srv`:

```
/srv/workspace      admin-owned, group-writable
/srv/repos          admin-owned, readable by everyone
/srv/cache          admin-owned
/srv/artifacts      admin-owned (build outputs, container images)
/srv/logs           admin-owned (service logs)
/srv/backups        root only (snapshot rsync target)
/srv/models         agent-owned (LLM weights)
/srv/agent/{workspace,cache,logs,models}  agent-owned runtime
```

Personal dotfiles and repos stay under `/home/<user>`.

## Quick start

```bash
git clone https://github.com/moeller-projects/bootstrapd.git /opt/bootstrapd
cd /opt/bootstrapd
cp examples/bootstrap.conf.example bootstrap.conf
$EDITOR bootstrap.conf         # set HOSTNAME, ADMIN_USER, SSH_PUBLIC_KEYS, GIT_USER_EMAIL

# As root. After stage 1, apply asks you to log in as admin from a second
# terminal. Only when that works does it disable root login and continue.
./bootstrap.sh apply

# Inspect state.
sudo ./bootstrap.sh status
sudo ./bootstrap.sh doctor --json
```

## Documentation

| Document | Purpose |
|---|---|
| [INSTALL.md](INSTALL.md) | Install bootstrapd, run it for the first time |
| [CONFIGURATION.md](CONFIGURATION.md) | Every `bootstrap.conf` knob |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Stages, modules, dependency graph, idempotency model |
| [SECURITY.md](SECURITY.md) | Threat model, safe-bootstrap flow, SSH lockout prevention, agent sandbox |
| [MODULE_DEVELOPMENT.md](MODULE_DEVELOPMENT.md) | Author a new module |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Common failures and recovery |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Code style, testing, PR flow |

## License

MIT — see [LICENSE](LICENSE).