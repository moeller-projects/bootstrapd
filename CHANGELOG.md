# Changelog

All notable changes to bootstrapd are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - Unreleased

After updating, the first `apply` runs every module once, because older state files do not say which configuration they were made for. Settings that older versions wrote to the wrong place are corrected.

### Security
- Root login is disabled only after an admin login is confirmed. The prompt used to read its answer from the list of modules, so it never waited and skipped the next module. The sudo and key checks now test what they claim.
- A failing command stops a module and undoes its changes. Failures inside modules used to be ignored and recorded as `ok`.
- SSH hardening moved to `/etc/ssh/sshd_config.d/00-bootstrapd.conf` and is verified with `sshd -T`, so cloud-init's drop-in can no longer re-enable passwords. Changing `SSH_PORT` works with Ubuntu's `ssh.socket`.
- New `SSH_ACCESS=tailscale` closes SSH to the internet.
- fnm, uv, starship, and yq are pinned with SHA-256 checksums. Tailscale comes from its signed apt repository.
- `bootstrap.conf`, state, and backups are readable by root only. Release tarballs no longer include local files such as `bootstrap.conf`.
- Microsoft's apt repository may only supply .NET. It used to replace distro packages as well, such as Podman's `containernetworking-plugins`.
- `deploy` can no longer pass options to `systemctl`, restart units that reboot or halt the server, or restart template instances. `podman-kube@FILE` would run containers as root. Use a script in `/usr/local/bin/deploy-*` for template instances of your own.
- Turning off `ENABLE_T3CODE`, `ENABLE_CADDY`, `ENABLE_PIGEONS`, `ENABLE_OLLAMA`, `ENABLE_FAIL2BAN`, or `ENABLE_AUTO_UPDATES` stops what bootstrapd had started. It used to keep running. [CONFIGURATION.md](CONFIGURATION.md#switching-something-off) lists what stays.
- `agent`, and `deploy` unless `DEPLOY_SSH_ENABLED` is on, are refused by sshd. A nologin shell still let them open tunnels. Turning `DEPLOY_SSH_ENABLED` off also removes the keys.
- The homes of admin and deploy are closed to other users. On Debian 12, everyone could read them, including AI agents. If a web server serves files from there, move them to `/srv`.
- After a change of `DEPLOY_USER` or `AGENT_USER`, the former account can no longer log in, and its services stop. The new agent user takes over the files of the former one, such as T3 Code.
- After a change of `ADMIN_USER`, the former admin loses sudo as soon as the login of the new one is confirmed. `doctor` reports accounts that still have it.
- Only log records that sshd itself wrote as root count as proof of an admin login. Any local user could fake one, and so could a stranger with a made-up user name.
- `/srv/repos` is writable by admin only, and admin's Git no longer trusts repositories of other users. `deploy` could swap a repository for its own, whose hooks then ran as admin.
- `validate`, `doctor`, and `apply` notice weakened settings and `apply` repairs them: a firewall that lets everything in, a stopped audit log, changed Fail2Ban limits, kernel settings changed at runtime, and missing settings for automatic updates. They used to be reported as up to date.
- Root no longer follows symlinks that `agent` or `deploy` put into their own directories. `agent` could replace `/srv/agent/cache` with a link and get any directory of root's at the next `apply`.

### Added
- `AGENT_MEMORY_MAX` limits the memory of T3 Code and its agents to 80% by default, so that they cannot bring down the whole server.
- `doctor`, `status`, and `apply` say when a restart is needed to finish an update, such as a new kernel.
- `apply --upgrade` upgrades system packages, Node.js, Python, Bun, ruff, and the AI tools. `update` uses it. These stayed at the version that was current when they were installed.
- `65-caddy` implements `ENABLE_CADDY`. `ENABLE_TMUX`, `ENABLE_MONITORING`, `ENABLE_PODMAN`, `PYTHON_VERSION`, and `DEPLOY_SUDO_RESTRICTED=false` now have an effect.
- `ENABLE_T3CODE` installs T3 Code as a service of the agent user. `doctor` fails if T3 Code runs as root.
- `make e2e` installs bootstrapd in VMs with Debian 12, Debian 13, and Ubuntu 24.04.
- Config validation before the first change, warnings for unknown keys, `--verbose`, `-h`, `--version`, and a lock against parallel runs.
- The admin user can run `npm install -g` and `fnm install` without sudo.

### Fixed
- Containers that root runs write files about 6 times faster: they use the kernel's overlay instead of `fuse-overlayfs`. A server that already has images for root switches after they are removed; `apply` says how.
- Containers no longer fill the kernel log with "martian source" messages (`net.ipv4.conf.all.log_martians` is no longer set; UFW switched it off again at every start anyway).
- The check before root login is disabled understands wildcards in `AllowUsers`, and `DenyUsers`, `AllowGroups`, and `DenyGroups`.
- A mistyped `TIMEZONE` or `LOCALE` is reported before the first change.
- An `apply` after the first one needs 1 GiB of free disk space instead of 5.
- A download is tried again after a temporary server error instead of stopping `apply`.
- `doctor` no longer ends with an internal error message when a check fails.
- `update` stops if `git pull` fails. It used to go on with the old version, as if it had been updated.
- Debuggers such as `gdb` and `strace` work without root again (`kernel.yama.ptrace_scope` is 1 instead of 2). They still cannot attach to other running programs.
- Automatic updates include Tailscale and Microsoft's .NET packages.
- New versions of fnm, uv, starship, and yq in `lib/versions.sh` reach servers that already have an older one.
- Containers that root runs have network access on Debian 13, where UFW blocked it, and keep it when `30-security` runs again or settings in `/etc/sysctl.d` are reloaded.
- Rollback of `50-dev` no longer uninstalls a T3 Code that was there before.
- Rollback no longer fails if a directory it should remove is already gone.
- Rollback restores the content of dotfiles that are symlinks. It used to restore only the link.
- Rollback ends the sessions of `deploy` and `agent` before it removes the accounts, which failed while they had processes.
- Turning T3 Code on again no longer fails when it starts by itself at the same moment.
- `state/bootstrap.log` includes the output of apt, npm, and vendor installers, which error messages refer to. It no longer grows without limit.
- System upgrades include new kernels on Debian. They were held back when automatic updates were off.
- The Quadlet example runs a web server. It used to start a container that ended at once, every 10 seconds. Debian 12 no longer gets it, because its Podman 4.3 does not support Quadlets.
- Fixes in `lib/` and `files/` reach servers that are already set up: every module runs once after they change. Only a change in the module's own file used to count.
- `rollback` finishes even if the SSH connection drops. Ctrl-C ends it after the current step, and running it again undoes the rest.
- Rollback keeps the steps that failed, so that running it again can finish them. It used to forget them.
- Skipping the SSH firewall rule in `apply --interactive` stops the module. The firewall used to go up without the rule.
- SSH hardening no longer sets `MaxAuthTries 3`, which locked out admins whose ssh-agent holds several keys.
- `rollback` works after a successful apply, for a single module, and returns to the original file after several edits. `rollback --dry-run` changes nothing. Rolling back no longer deletes the deploy user's home or the admin's access.
- Changed config keys are applied on the next run.
- Fail2Ban reads the journal, so it starts on Debian 12 and later.
- `/srv` directories get their intended owner and mode, so admin can clone into `/srv/repos`.
- Podman's registry list, the `node`, `npm`, and `npx` links, monitoring packages, `needrestart`, `ruff`, `pipx`, and `black`.
- Debian 13 no longer fails on `software-properties-common`.
- `ensure_line` and `ensure_block` keep the mode and owner of the files they edit.
- `doctor` checks that tools work for admin and agent, lists all checks in its JSON, and exits 1 on failure.
- `bootstrap.sh`, `kickstart.sh`, and the pipelines are executable. `kickstart.sh` works with `curl | bash`.

### Removed
- Helpers that nothing used, among them `ensure_cron`, `ensure_timer`, `ensure_mount`, `ensure_sysctl`, `ensure_template`, and `ensure_service_disabled`, and the sample units in `files/systemd`. Podman ships its own `podman-auto-update.timer`.
- `ENABLE_DOCKER`, which never did anything.
- The `pi-agent`, `codex-agent`, and `claude-agent` user services, which called the tools with options they do not have.
- The invalid AppArmor file `/etc/apparmor.d/boot_profile`.

### Changed
- A release is built only if all checks pass, including the installations in VMs, and if the tag matches `VERSION`.
- The tools and GitHub Actions that check this repository have pinned versions and, where they are downloaded directly, checksums.
- `tailscale` and `pigeons` run after SSH hardening.
- Renamed the project from BootstrapX to bootstrapd in all output, docs, URLs, artifact names, and managed paths. When the affected modules' install step next runs, existing `bootstrapx` files and shell blocks are renamed in place.

## [0.2.0] - 2026-07-10

### Changed — framework refactor (one-time bootstrap → configuration management)
- **CLI transformed** to configuration-management style: `apply`, `validate`, `status`, `doctor`, `update`, `backup`, `restore`, `rollback`, `clean`, `version`. `--dry-run / --safe / --force / --verbose / --debug / --only / --stage` retained as flags on `apply / validate / status / update`.
- **User model hardened to least-privilege**:
  - `agent` sandboxed: nologin shell, password locked, no SSH keys, no sudo, owns `/srv/agent/{workspace,cache,logs,models}` with symlinks in `$HOME`.
  - `deploy` sandboxed by default: locked password, restricted sudo (reload / restart / podman pull only), nologin shell; opt in to SSH via `DEPLOY_SSH_ENABLED`.
  - `admin` retains full sudo, SSH-only, snippet at `/etc/sudoers.d/admin`.
- **Filesystem hierarchy**: new `25-filesystem` module creates `/srv/{workspace,repos,cache,artifacts,logs,backups,models}` and `/srv/agent/{workspace,cache,logs,models}` with role-based ownership.
- **AI agents moved under the `agent` account**: systemd user units (pi-agent, codex-agent, claude-agent, ollama) installed in `~/.config/systemd/user/` of `agent`, auto-restart, working dir `/srv/agent/workspace`, logs to journald.
- **Git split into its own module** (`45-git`): Git LFS, gh CLI, delta, safe.directory, signing, rebase, rerere. Removed from `50-dev`.
- **Shell split into its own module** (`55-shell`): zsh, starship, fzf, zoxide, bat, ripgrep, fd, jq, yq, tmux, direnv, fastfetch, btop. Per-user config under admin's `~/.config` and `~/.zshrc` (managed block).

### Added
- New config keys: `DEPLOY_SUDO_RESTRICTED`, `DEPLOY_SSH_ENABLED`, `SRV_ROOT`, `GIT_DEFAULT_BRANCH`, `GIT_USER_NAME`, `GIT_USER_EMAIL`, `ENABLE_ZSH`, `ENABLE_STARSHIP`, `ENABLE_TMUX`.
- AI-aware doctor checks: agent user sandbox (`nologin`, locked password, no `authorized_keys`, no sudo), `/srv` hierarchy ownership, swap, GPU detection (nvidia), linger enabled for `agent`.
- `bootstrap backup` / `bootstrap restore` for state snapshots.
- `bootstrap clean` removes transient logs and tmp files; keeps per-module backups under `state/backups/`.

### Notes
- `apply` is the new default command. Existing usage `./bootstrap.sh --safe` maps to `./bootstrap.sh apply --safe`.

## [0.1.0] - 2026-07-10

### Added
- Initial framework release: runner, staged execution (stages 0–7), and dependency-graph module loader.
- Core libraries: `log`, `config`, `system`, `fs`, `network`, `packages`, `users`, `services`, `templates`, `rollback`, `doctor`, `runner`, `ensure`.
- Idempotency helpers: `ensure_package`, `ensure_packages`, `ensure_repo`, `ensure_gpg_key`, `ensure_user`, `ensure_group`, `ensure_directory`, `ensure_file`, `ensure_template`, `ensure_line`, `ensure_block`, `ensure_symlink`, `ensure_permission`, `ensure_service_enabled`, `ensure_service_disabled`, `ensure_service_running`, `ensure_service_sshd_reload`, `ensure_sysctl`, `ensure_hostname`, `ensure_timezone`, `ensure_locale`, `ensure_cron`, `ensure_timer`, `ensure_environment_variable`, `ensure_mount`.
- Safe-bootstrap flow: `sshd -t` validation before any SSH restart; staged lockout prevention (root login stays enabled until admin validated); `--safe` (default) and `--force` flags; non-root chown no-ops gracefully.
- Modules:
  - `10-base` — apt update + base packages, hostname, timezone, locale, unattended-upgrades, chrony.
  - `20-users` — admin/deploy/agent users, SSH keys, sudoers — the safety-critical module.
  - `30-security` — SSH hardening, UFW, Fail2Ban, AppArmor, auditd, needrestart, unattended-upgrades, curated sysctl.
  - `40-podman` — rootless Podman, buildah, skopeo, fuse-overlayfs, slirp4netns, subuid/subgid, linger, registries.conf, storage.conf, sample Quadlets.
  - `50-dev` — git + delta + LFS + signing, gh, Node.js LTS (NodeSource), Bun, Python + uv + pipx + ruff + black, .NET SDK (Microsoft apt), PowerShell, workspace dirs.
  - `60-ai` — OpenClaw, Pi Coding Agent, Codex CLI, Claude Code, Ollama (optional); per-user systemd user units.
  - `70-monitoring` — btop, fastfetch, smartmontools + smartd config, vnstat, iotop, iftop, lm-sensors.
- Samples: `files/quadlets/hello.container`, `files/systemd/podman-auto-update.{service,timer}`, `templates/sudoers-admin.tpl`, `templates/boot_profile.template`.
- Tests: Bats suites for helpers (`tests/helpers.bats`), runner (`tests/runner.bats`), idempotency (`tests/idempotency.bats`), and per-module (`tests/modules/{10-base,20-users}.bats`).
- CI: GitHub Actions workflow running `shellcheck`, `shfmt`, `markdownlint`, `yamllint`, `bats`, plus a doctor smoke test.
- Release workflow: `.github/workflows/release.yml` produces a tagged tarball on `v*.*.*` pushes.
- Documentation: README, INSTALL, CONFIGURATION, ARCHITECTURE, SECURITY, MODULE_DEVELOPMENT, TROUBLESHOOTING, CONTRIBUTING, docs/README.
- Example config: `examples/bootstrap.conf.example`.
- `Makefile` for `make shellcheck`, `make shfmt`, `make bats`, `make test`, `make doctor`.

[0.3.0]: https://github.com/moeller-projects/bootstrapd/releases/tag/v0.3.0
[0.2.0]: https://github.com/moeller-projects/bootstrapd/releases/tag/v0.2.0
[0.1.0]: https://github.com/moeller-projects/bootstrapd/releases/tag/v0.1.0