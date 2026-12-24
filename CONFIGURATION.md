# Configuration

Every tunable lives in `bootstrap.conf`. The file is a `KEY=value` sourceable shell snippet; comments start with `#`. Nothing else is read from disk at runtime.

A working example is at [`examples/bootstrap.conf.example`](examples/bootstrap.conf.example).

## Identity

| Key | Type | Default | Description |
|---|---|---|---|
| `HOSTNAME` | string | — | Desired hostname. Applied with `hostnamectl set-hostname`. |
| `TIMEZONE` | IANA name | `UTC` | e.g. `Europe/Berlin`. Linked into `/etc/localtime`. |
| `LOCALE` | locale name | `en_US.UTF-8` | Generated with `locale-gen`. |
| `ADMIN_USER` | username | `admin` | First non-root user. Created in stage 1. If you change it, the former admin loses sudo once the new one has logged in; the account stays. |
| `DEPLOY_USER` | username | `deploy` | Used by CI/CD. If you change it, the former user loses its keys, sudo, and SSH access; the account and its files stay. |
| `AGENT_USER` | username | `agent` | Used by AI agents. If you change it, the new user takes over the files in `$SRV_ROOT/agent` and `$SRV_ROOT/models`. The former one keeps its account, but its services stop. |
| `AGENT_MEMORY_MAX` | percentage, size, or `infinity` | `80%` | The most memory that everything `AGENT_USER` runs as a service may use together, such as T3 Code and its agents. Tools you start with `sudo -u agent` count towards your own session. |
| `DEPLOY_SUDO_RESTRICTED` | bool | `true` | `true`: may only reload/restart services (not system ones or template instances such as `app@1`), `podman pull IMAGE`, and run `/usr/local/bin/deploy-*`. `false`: full sudo. |
| `DEPLOY_SSH_ENABLED` | bool | `false` | Gives `DEPLOY_USER` the SSH keys and a login shell. `false` removes the keys again and makes sshd refuse the user. |
| `SRV_ROOT` | path | `/srv` | Root of the shared directories. |

## Git

| Key | Type | Default | Description |
|---|---|---|---|
| `GIT_DEFAULT_BRANCH` | string | `main` | `init.defaultBranch` for admin and deploy. |
| `GIT_USER_NAME` | string | — | Git identity of `ADMIN_USER`. Quote names with spaces. |
| `GIT_USER_EMAIL` | string | — | Git identity of `ADMIN_USER`. |

## Network

| Key | Type | Default | Description |
|---|---|---|---|
| `SSH_PORT` | port | `22` | The only port sshd listens on. The firewall opens a new port before sshd moves to it. |
| `SSH_ACCESS` | `public` or `tailscale` | `public` | Who may reach SSH through the firewall. See [SECURITY.md](SECURITY.md#who-can-reach-ssh). |
| `SSH_PUBLIC_KEYS` | multi-line | — | One key per line, for `ADMIN_USER` (and `DEPLOY_USER` with `DEPLOY_SSH_ENABLED`). Keys added by hand to `authorized_keys` are kept. |
| `ENABLE_TAILSCALE` | bool | `true` | Install and enroll Tailscale. |
| `TAILSCALE_AUTH_KEY` | string | — | Optional auth key for unattended Tailscale enrollment. |
| `ENABLE_PIGEONS` | bool | `false` | Install the optional Pigeons SSH-over-QUIC service. |

## Packages

| Key | Type | Default | Description |
|---|---|---|---|
| `ENABLE_PODMAN` | bool | `true` | Install Podman, buildah, and skopeo, and configure rootless use for `ADMIN_USER`. The firewall lets root's containers connect out. |
| `ENABLE_GITHUB_CLI` | bool | `true` | Install `gh`. |
| `ENABLE_T3CODE` | bool | `false` | Install [T3 Code](https://t3.codes) and run it as a service of `AGENT_USER`. Needs `ENABLE_CLAUDE`, `ENABLE_CODEX`, or `ENABLE_PI`. See [INSTALL.md](INSTALL.md#t3-code). |
| `NODE_VERSION` | major | `26` | Node.js major version installed with fnm. |
| `DOTNET_CHANNEL` | string | `10.0` | .NET SDK channel. |
| `PYTHON_VERSION` | major.minor | `3.12` | Installed with uv as `python3.12`, next to the system `python3`. |

## Shell

| Key | Type | Default | Description |
|---|---|---|---|
| `ENABLE_ZSH` | bool | `true` | Install zsh and manage a block in `~/.zshrc`. |
| `ENABLE_ZSH_DEFAULT` | bool | `false` | Make zsh the login shell of `ADMIN_USER`. |
| `ENABLE_STARSHIP` | bool | `true` | Install the starship prompt. |
| `ENABLE_TMUX` | bool | `true` | Install tmux. |

## AI tooling

| Key | Type | Default | Description |
|---|---|---|---|
| `ENABLE_OPENCLAW` | bool | `true` | Install OpenClaw. |
| `ENABLE_PI` | bool | `true` | Install Pi Coding Agent. |
| `ENABLE_CODEX` | bool | `true` | Install Codex CLI. |
| `ENABLE_CLAUDE` | bool | `true` | Install Claude Code. |
| `ENABLE_OLLAMA` | bool | `false` | Install Ollama. |

## Security

| Key | Type | Default | Description |
|---|---|---|---|
| `ENABLE_FAIL2BAN` | bool | `true` | Install and enable fail2ban. |
| `ENABLE_APPARMOR` | bool | `true` | Enable AppArmor profiles. |
| `ENABLE_AUTO_UPDATES` | bool | `true` | `unattended-upgrades` for security patches, Tailscale, and Microsoft's .NET packages. |
| `ENABLE_MONITORING` | bool | `true` | btop, smartmontools, vnstat, etc. |
| `ENABLE_CADDY` | bool | `false` | Install and start Caddy. The firewall stays closed: `sudo ufw allow 80,443/tcp`. |

## Podman

| Key | Type | Default | Description |
|---|---|---|---|
| `PODMAN_STORAGE` | path | `/var/lib/containers/storage` | Image storage for root. Rootless storage stays in `~/.local/share/containers`. |
| `PODMAN_REGISTRIES` | list | `docker.io quay.io ghcr.io` | Registries search path. |

## Validation pattern

`apply` checks the values in `lib/config.sh` before it changes anything: user names, port, time zone, locale, versions, and each SSH key. Unknown keys log a warning and have no effect. Empty values fall back to the default.

The file is sourced by Bash as root, so values with spaces need quotes. `apply` makes it readable by root only, because it can contain `TAILSCALE_AUTH_KEY`.

## Switching something off

`apply` stops what a switch had started: Caddy, Pigeons, Ollama, T3 Code, fail2ban, and automatic updates. It leaves them alone if they were already running before bootstrapd. Installed packages, command line tools, and data stay; remove them yourself.

These switches have no effect once they have been on: `ENABLE_TAILSCALE` (turning it off could cut your connection; use `sudo tailscale down`), `ENABLE_APPARMOR`, `ENABLE_MONITORING`, and the ones for command line tools, shells, and Podman.

## Reloading

There is no hot-reload. Edit `bootstrap.conf` and run `sudo ./bootstrap.sh apply`. It re-runs the modules that use a changed key, plus any module whose result no longer matches the system. `sudo ./bootstrap.sh validate` lists them without changing anything.