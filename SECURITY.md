# Security

## Threat model

bootstrapd is invoked as root on a server whose admin endpoint is initially `ssh root@server`. The threat is straightforward: every step that touches authentication or network exposure is a candidate for locking the operator out of their own machine.

The framework's defenses:

1. **Staged lockout prevention.** Stage 1 leaves root login enabled. Before stage 2, the runner checks that the admin account has a key sshd accepts, permissions sshd accepts, and its own passwordless sudo. Then it looks for an SSH login by admin in the journal, or asks you to make one. `--force` does not skip this. `--non-interactive` skips only the question.
2. **sshd is checked by effect.** Settings go to `/etc/ssh/sshd_config.d/00-bootstrapd.conf`, which sshd reads first. After `sshd -t`, the runner reads the result back with `sshd -T`, so a setting that another file overrides counts as a failure.
3. **The port is opened before it is used.** The firewall allows `SSH_PORT` before sshd moves there, and is enabled only once sshd listens.
4. **Failures stop.** Each module runs in its own process with `set -e` in effect. The first failing command ends the module, and its recorded changes are undone.
5. **Transactional mutation.** Reversible actions register an exact inverse before mutation. Records are kept after success, so `rollback` works later.
6. **Admin access is never rolled back.** The admin account, its keys, and its sudo rule survive failures and `rollback`.
7. **Untrusted directories.** In directories that `agent` or `deploy` control, root does not follow symlinks and writes with the rights of that user. Otherwise a symlink could give them files that belong to root.
8. **Repositories run code.** Git runs commands that a repository configures. Only admin can write to `/srv/repos`, and admin's Git refuses repositories that belong to someone else.
9. **Private homes.** Other users cannot look into the homes of admin and deploy, so AI agents cannot read files such as `~/.env`. Debian 12 creates homes that everyone can read. Share files in `/srv` instead.
10. **Interactive control.** `--interactive` confirms each pending mutation. Non-reversible actions display a warning and require explicit confirmation.
11. **Dry-run.** `--dry-run` prints the plan and changes nothing, for `apply` and `rollback`.

## Who can reach SSH

sshd listens on all interfaces. The firewall decides who gets through:

| `SSH_ACCESS` | Firewall | Trade-off |
|---|---|---|
| `public` (default) | `SSH_PORT` open to everyone | Always reachable. Key login only, root login disabled, Fail2Ban active. |
| `tailscale` | `SSH_PORT` open on `tailscale0` only | Invisible to the internet. If Tailscale breaks, you need the provider's console. |

With `tailscale`, the public rule is removed only after Tailscale is connected and an SSH login through it is confirmed: by you at the prompt, or by the journal (an admin login from a tailnet address in the last day). Without that proof, SSH stays public and `validate` keeps reporting `28-tailscale`.

Binding sshd to the Tailscale address with `ListenAddress` looks similar but is fragile: the address does not exist until `tailscaled` is up, so sshd can fail to start at boot.

## Who installs software

Everything runs as root, not as admin. Programs end up in root-owned directories (`/usr/bin`, `/usr/local/bin`, `/opt/fnm`, `/opt/uv`) that all users can read. No compromised user account can replace a tool that others run. Validation and `doctor` start the tools as admin (and AI tools as agent), so a tool that only root can use is reported as a failure.

T3 Code is the exception: it installs into the home directory of `agent` and runs as `agent`, because the coding agents it starts get the rights of its account. `doctor` fails if it runs as root.

| Source | Integrity |
|---|---|
| Debian, Ubuntu, Tailscale, Microsoft packages | apt signatures |
| Microsoft's repository, for .NET only | pinned in `/etc/apt/preferences.d/bootstrapd-microsoft`, so it cannot replace distro packages |
| fnm, uv, starship, yq | version and SHA-256 pinned in `lib/versions.sh` |
| Node.js, Python, npm and PyPI packages | current version over HTTPS, not pinned |
| Ollama, Pigeons (both off by default) | vendor install script run as root, not pinned |
| T3 Code (off by default) | vendor install script run as agent, not pinned; updates itself |

## SSH hardening baseline

```
Port <SSH_PORT>
PermitRootLogin no
DenyUsers <AGENT_USER> <DEPLOY_USER, unless DEPLOY_SSH_ENABLED> <former ones>
PasswordAuthentication no
PubkeyAuthentication yes
KbdInteractiveAuthentication no
PermitEmptyPasswords no
X11Forwarding no
AllowAgentForwarding yes
AllowTcpForwarding yes
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
UsePAM yes
```

These values win over the rest of the sshd configuration. `MaxAuthTries` is left alone, because every key in your ssh-agent counts as a try: a low limit locks out people with several keys. Settings that are not in this list can be added in another file in `/etc/ssh/sshd_config.d/`.

## Secrets

`bootstrap.conf`, `state/`, and backups are readable by root only. Backups contain the config, including `TAILSCALE_AUTH_KEY`, and copies of system files: store them accordingly. Release tarballs contain only files tracked by git.

## Reporting a vulnerability

Open a private security advisory on GitHub: <https://github.com/moeller-projects/bootstrapd/security/advisories/new>. Do not file a public issue.