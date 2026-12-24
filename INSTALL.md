# Install

bootstrapd is shipped as a directory of portable Bash files. There is no installer, no compiler, no runtime daemon. Copy the directory to the target server (or a Git clone) and invoke `bootstrap.sh`.

## Requirements

- Bash ≥ 5.0 (Ubuntu 24.04 and Debian 12/13 ship 5.2)
- x86_64, or arm64 (not covered by the tests)
- `apt` (provided by the target OS)
- `systemctl` (provided by the target OS, which uses systemd)
- `sshd`, `sshd -t` (provided by the target OS)
- Root or `sudo` for stages 1+ (modules are explicit about requirements)
- Outbound HTTPS to distro mirrors and configured package sources

## Bootstrap a fresh server

### 1. Initial root connection

```bash
ssh root@your-new-server
```

The very first run begins with root because the bootstrap needs to create the admin user.

### 2. Install bootstrapd

```bash
git clone https://github.com/moeller-projects/bootstrapd.git /opt/bootstrapd
cd /opt/bootstrapd
cp examples/bootstrap.conf.example bootstrap.conf
$EDITOR bootstrap.conf
```

At minimum, set in `bootstrap.conf`:

- `HOSTNAME` — desired hostname
- `TIMEZONE` — IANA name (e.g. `Europe/Berlin`)
- `LOCALE` — e.g. `en_US.UTF-8`
- `ADMIN_USER` — the user you will SSH as after stage 1 (e.g. `admin`)
- `SSH_PUBLIC_KEYS` — one key per line; this key authenticates the admin user

### 3. Run apply

```bash
./bootstrap.sh apply
```

The runner:

1. Checks `bootstrap.conf`, including every SSH key, and the system (distro, architecture, network, DNS, disk, memory).
2. Runs **stage 1**: updates apt, installs base packages, creates the users, installs SSH keys, configures sudo. **Root login stays enabled.**
3. Checks that the admin account has a valid key, correct permissions, and working sudo. Then it asks you to log in as admin.

### 4. Confirm the admin login

Leave the first terminal open. In a **second terminal**, run the command that apply shows:

```bash
ssh admin@your-new-server sudo -n id
```

If it prints `uid=0(root)`, answer `yes` in the first terminal. apply looks for the login in the system journal and asks again if it finds none. Then stage 2 disables root login and the other stages follow.

If the login fails, answer `no`. Nothing is locked; fix the cause and run `apply` again.

### Optional network access

- `SSH_ACCESS=tailscale` closes SSH to the internet once Tailscale works. See [SECURITY.md](SECURITY.md#who-can-reach-ssh).
- Tailscale is enabled by default.
- For unattended enrollment, set `TAILSCALE_AUTH_KEY` in `bootstrap.conf`.
- If you do not want Tailscale on a host, set `ENABLE_TAILSCALE=false`.
- `ENABLE_PIGEONS=true` installs the optional Pigeons roost service on the server.

### 5. Validate

```bash
sudo ./bootstrap.sh doctor
```

Prints a report and exits with 1 if a check fails. `--json` also writes `state/doctor.json`.

## T3 Code

`ENABLE_T3CODE=true`, together with `ENABLE_CLAUDE`, `ENABLE_CODEX`, or `ENABLE_PI`, installs [T3 Code](https://t3.codes), which lets you use the coding agents on this server from a browser or phone. It runs as `agent`, so the coding agents it starts have no root rights and no sudo, and cannot change the admin's files. They can read what every user can read, including the repositories in `/srv/repos`.

After `apply`, connect your devices and sign in to the coding agents, all as `agent`:

```bash
sudo -u agent -H env -C /srv/agent .local/bin/t3 up
sudo -u agent -H env -C /srv/agent claude auth login
sudo -u agent -H env -C /srv/agent gh auth login
sudo -u agent -H env -C /srv/agent git config --global user.name "Your Name"
sudo -u agent -H env -C /srv/agent git config --global user.email you@example.com
```

Keep its projects in `/srv/agent/workspace`: agents can read `/srv/repos` but not write there. T3 Code listens on localhost only until you choose otherwise in `t3 up`.

bootstrapd does not update T3 Code. To do that:

```bash
sudo -u agent -H env -C /srv/agent .local/bin/t3 update
```

`ENABLE_T3CODE=false` and `apply` stop it. To remove the program as well (projects and threads stay):

```bash
sudo -u agent -H env -C /srv/agent .local/bin/t3 uninstall
```

If T3 Code already runs as root, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#symptom-t3-code-runs-as-root).

## Upgrades

`sudo ./bootstrap.sh update` pulls the latest version, applies it, and upgrades system packages, Node.js, Python, Bun, ruff, and the AI tools. `apply --upgrade` does the same without pulling. Major versions stay as configured in `bootstrap.conf`.

A plain `apply` upgrades nothing that works. A module runs again if its code changed, a config key it uses changed, a pinned version changed, or the system no longer matches.

For a manually controlled upgrade:

```bash
sudo ./bootstrap.sh apply --interactive
```

bootstrapd asks before each pending mutation. Answer `y` to execute, `s` to skip reversible work, or `q` to abort and roll back the current module transaction. Non-reversible operations display an additional warning.

## Dry-run

```bash
sudo ./bootstrap.sh apply --dry-run
```

Prints every action it would take without touching anything.

## Unattended

```bash
sudo ./bootstrap.sh apply --non-interactive
```

For CI and cloud-init. There is nobody to confirm the admin login, so apply relies on its automatic checks: a valid key, correct permissions, working sudo, and an sshd that accepts the key. Test your key before you use this on a machine without a provider console.

Without `TAILSCALE_AUTH_KEY`, Tailscale is installed but left disconnected.

## Removal

bootstrapd writes nothing outside its own directory except via the modules. To uninstall:

```bash
sudo /opt/bootstrapd/bootstrap.sh rollback
```

That restores every file bootstrapd changed since version 0.3, newest change first, and removes the deploy and agent accounts it created, ending whatever they still run (their home directories stay). Installed packages stay too. The admin account, its SSH keys, and its sudo rule are never removed, because they may be your only way in. Preview it with `rollback --dry-run`.

To delete the framework afterwards, simply `rm -rf /opt/bootstrapd`.

## CI install (for testing)

```bash
sudo apt-get update
sudo apt-get install -y shellcheck shfmt bats
make ci    # lint, unit tests, doctor smoke test
make e2e   # full installs of all three distributions in VMs; needs KVM
```