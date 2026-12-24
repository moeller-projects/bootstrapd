# New server setup

## How-to

This guide shows the first-time bootstrap flow for a fresh Ubuntu 24.04 LTS or Debian 12/13 server.

## Prerequisites

- A fresh server with SSH access as `root`
- Bash 5.x, `apt`, `systemctl`, and `sshd` available on the target system
- Outbound HTTPS access to distro mirrors and package sources
- Your SSH public key ready for the admin account

## What bootstrapd does

bootstrapd is a directory of portable Bash files. There is no installer or daemon. The repo is cloned onto the server, configured with `bootstrap.conf`, and then run with `bootstrap.sh`.

One run does everything, with a stop in the middle:

- Stage 1 creates the admin user, installs SSH keys, and configures sudo while leaving root login enabled.
- Then it asks you to log in as admin from a second terminal. Stage 2 disables root login only after that worked.

## Fast path

If you already have root access on the new host, this one-liner boots the first run:

```bash
curl -fsSL https://raw.githubusercontent.com/moeller-projects/bootstrapd/main/kickstart.sh | bash
```

It installs git if needed, clones bootstrapd, seeds `bootstrap.conf` when missing, opens `$EDITOR`, and runs `./bootstrap.sh apply`. With no terminal attached, it stops after creating `bootstrap.conf`.

It still stops for the config edit on first run and the admin handoff between stage 1 and stage 2.

## 1) Connect as root

Start from the provider console or SSH:

```bash
ssh root@your-new-server
```

If root login is not available yet, use whatever bootstrap console the provider gives you and become root first.

## 2) Clone the repo and configure it

```bash
git clone https://github.com/moeller-projects/bootstrapd.git /opt/bootstrapd
cd /opt/bootstrapd
cp examples/bootstrap.conf.example bootstrap.conf
$EDITOR bootstrap.conf
```

At minimum, set these values:

- `HOSTNAME` — the server hostname you want
- `TIMEZONE` — for example `Europe/Berlin`
- `LOCALE` — for example `en_US.UTF-8`
- `ADMIN_USER` — the primary human login, usually `admin`
- `SSH_PUBLIC_KEYS` — one key per line; these keys are installed for `ADMIN_USER`. Replace the example key: apply refuses invalid keys.

Common optional settings:

- `DEPLOY_USER` and `DEPLOY_SSH_ENABLED` if you want a CI/CD account
- `AGENT_USER` if you plan to run AI tooling on the host
- `ENABLE_PODMAN`, `ENABLE_GITHUB_CLI`, `ENABLE_MONITORING`, and the other feature toggles in `bootstrap.conf.example`

By default, bootstrapd installs Tailscale after SSH is hardened and shows a login link. To close SSH to the internet afterwards, set `SSH_ACCESS=tailscale`. If you want unattended enrollment, set `TAILSCALE_AUTH_KEY`; if you do not want Tailscale on a server, set `ENABLE_TAILSCALE=false`.

`ENABLE_PIGEONS=true` installs the optional Pigeons roost service.

## 3) Run apply

```bash
./bootstrap.sh apply
```

What happens:

1. `bootstrap.conf` and the system are checked before anything changes.
2. Base packages are installed.
3. The admin, deploy, and agent users are created, with SSH keys and sudo for admin.
4. Root login stays enabled.
5. apply verifies the admin account and asks you to log in with it.

## 4) Confirm the admin login

Leave the first terminal open. Open a second one and run the command that apply shows:

```bash
ssh admin@your-new-server sudo -n id
```

If it prints `uid=0(root)`, answer `yes` in the first terminal. apply then disables root login and runs the remaining stages. If it does not work, answer `no`: root login stays enabled, and you can fix the cause and run `apply` again.

## 5) Verify the host

After the bootstrap completes, run the diagnostics:

```bash
sudo ./bootstrap.sh doctor
```

This prints a human-readable report and writes machine-readable output to `state/doctor.json`.

Useful follow-ups:

```bash
sudo ./bootstrap.sh status
sudo ./bootstrap.sh validate
```

- `status` shows the recorded state of each module.
- `validate` checks the desired state without applying changes.

## 6) Optional: preview first

If you want to see what would happen before touching the machine:

```bash
sudo ./bootstrap.sh apply --dry-run
```

Dry-run is read-only.

## 7) Optional: roll back

If you want to undo bootstrapd-managed changes later:

```bash
sudo ./bootstrap.sh rollback
```

That restores changed files, newest change first. Packages and the admin account stay; see [INSTALL.md](../INSTALL.md#removal). After that, you can remove the repo directory if you no longer need it.

## Operational notes

- `sudo ./bootstrap.sh update` is the normal upgrade path. Modules only change what drifted.
- Keep `bootstrap.conf` under version control only if the secrets and host-specific values are handled safely.
- Stage 2 is the dangerous part: it hardens SSH and disables root login only after the admin login is confirmed.
- Put your own SSH settings in a separate file in `/etc/ssh/sshd_config.d/`.
- Clone repositories into `/srv/repos` as admin, not as root. Clones made by root belong to root.

## Minimal checklist

- [ ] root SSH access works
- [ ] repo cloned to the server
- [ ] `bootstrap.conf` edited
- [ ] admin SSH key added
- [ ] admin login tested in a second terminal
- [ ] `apply` completed
- [ ] `doctor` passed
