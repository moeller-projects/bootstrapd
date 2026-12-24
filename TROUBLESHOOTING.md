# Troubleshooting

## Symptom: `bootstrap.sh: command not found`

The script is not executable, or you ran it from outside its directory.

```bash
chmod +x bootstrap.sh
./bootstrap.sh --version
```

## Symptom: `must be run as root`

bootstrapd needs root for stage 1+. Use `sudo`:

```bash
sudo ./bootstrap.sh apply
```

## Symptom: `sshd: configuration invalid`

`sshd -t` rejected the configuration. bootstrapd has restored the previous files and did not reload sshd. The cause is usually a line that was there before. Inspect:

```bash
sudo sshd -t
sudo cat /etc/ssh/sshd_config
```

Fix the line, then run `apply` again.

## Symptom: `sshd does not apply the hardened settings`

Another file sets the same option before bootstrapd's drop-in. Look for files that sort before `00-bootstrapd.conf`, and for settings above the `Include` line:

```bash
sudo sshd -T | grep -iE '^(port|permitrootlogin|passwordauthentication)'
ls /etc/ssh/sshd_config.d/
```

## Symptom: interactive mode refuses to start

`--interactive` requires a terminal. Run it from an interactive shell:

```bash
sudo ./bootstrap.sh apply --interactive
```

Use `--non-interactive` for CI or cloud-init. Do not combine both flags.

During an interactive apply, answer `y` to execute, `s` to skip reversible work, or `q` to abort and roll back the current module transaction. Non-reversible actions require explicit confirmation and cannot promise complete restoration.

## Symptom: lockout after stage 2

You should not see this in normal operation. If you do:

1. Use the cloud provider's console (Hetzner, DigitalOcean, AWS, etc.) to attach a serial console or mount the volume on another VM.
2. Run `/opt/bootstrapd/bootstrap.sh rollback 30-security`. It restores the previous SSH and firewall configuration.
3. If that is not possible, delete `/etc/ssh/sshd_config.d/00-bootstrapd.conf`, then run `ufw disable` and `systemctl restart ssh`.
4. Log in, fix `bootstrap.conf`, and run `apply` again.

## Symptom: `state/X.state: corrupt`

The state file is plain text. Inspect:

```bash
cat state/20-users.state
```

`status=awaiting_admin_validation` means that no admin login is confirmed yet. Log in once as the admin user over SSH, then run `apply` again.

## Symptom: `module not found: 99-foo`

You added a module file but forgot the `.sh` extension, or the prefix is not two digits. The loader only accepts `NN-name.sh`. Run:

```bash
ls modules/
```

## Symptom: `dependency cycle`

Two modules list each other in `dependencies()`. The runner refuses to continue. Fix one of them — typically a peer dependency is wrong.

## Symptom: `apt: package not found`

The package name changed, or the apt index is stale. Run:

```bash
sudo apt-get update
apt-cache search <name>
```

Update the module to use the correct package name. For packages that only some releases have, use `ensure_packages_available`.

## Symptom: `doctor` reports `sshd listens on port …` as failed

If you changed `SSH_PORT` in `bootstrap.conf`, run `apply` so that sshd and the firewall follow. To compare:

```bash
sudo ufw status
ss -ltn | grep :<SSH_PORT>
```

## Symptom: I want to undo everything

```bash
sudo ./bootstrap.sh rollback
```

See [INSTALL.md](INSTALL.md#removal) for what it restores and what it leaves alone.

## Symptom: admin cannot clone into `/srv/repos`

The directory belongs to root. `sudo ./bootstrap.sh apply` corrects `/srv/repos` itself, but not repositories that root has already cloned into it. Git calls them "dubious", because their hooks could run commands of whoever owns them. Hand those over once:

```bash
sudo chown -R admin:admin /srv/repos/NAME
```

## Symptom: Fail2Ban does not start

On Debian 12 and later, sshd logs to the journal and `/var/log/auth.log` does not exist. bootstrapd 0.3 configures Fail2Ban for the journal and installs `python3-systemd`. Run `apply`, then check:

```bash
sudo fail2ban-client status sshd
```

## Symptom: T3 Code runs as root

T3 Code was installed from a root shell, so every coding agent it starts can change the whole server. bootstrapd does not touch that installation, because it may hold your threads. Move to one that runs as `agent`:

1. Set `ENABLE_T3CODE=true` and run `apply`. Both run side by side; the new one takes the next free port.
2. Connect your devices to the new one: `sudo -u agent -H env -C /srv/agent .local/bin/t3 up`.
3. Push unfinished work and clone the repositories into `/srv/agent/workspace`. Threads do not move.
4. Stop the old one, from an SSH session and not from a T3 Code thread, which would stop itself. `/root/.t3` stays:

```bash
sudo env -u SUDO_USER XDG_RUNTIME_DIR=/run/user/0 /root/.local/bin/t3 service uninstall
```

## Does the server need a restart?

```bash
sudo ./bootstrap.sh doctor
```

`WARN  no restart pending` means that it does, for example because a new kernel is installed but not running yet. `status` and `apply` say so too. Without bootstrapd: the file `/var/run/reboot-required` exists, and `/var/run/reboot-required.pkgs` lists the packages. bootstrapd never restarts the server by itself.

## Getting logs

- Live log: `tail -F state/bootstrap.log`
- Doctor report: `cat state/doctor.json`
- Per-module state: `ls state/*.state`

## Getting help

Open an issue: <https://github.com/moeller-projects/bootstrapd/issues>. Include the output of:

```bash
./bootstrap.sh --version
sudo ./bootstrap.sh doctor
tail -200 state/bootstrap.log
```