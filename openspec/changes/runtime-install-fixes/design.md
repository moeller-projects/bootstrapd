## Context

`modules/50-dev.sh` currently installs Node with a NodeSource apt repository and hard-codes the Microsoft repository to Debian 12. The generic apt repository writer also supplies the detected distro ID as the suite, which is not a reliable fit for these vendor repositories. Debian 13 hosts need the Microsoft `packages-microsoft-prod.deb` bootstrap package, and current Node binaries need `libatomic1`.

## Goals / Non-Goals

**Goals:**

- Make Debian 13 pass platform preflight.
- Install configured Node majors, including Node 26, with the official `fnm` installer and Node distribution archive.
- Make the selected Node toolchain available to the current bootstrap process, future login shells, and downstream npm-based modules.
- Select the matching Microsoft repository package from the detected OS and version.

**Non-Goals:**

- Redesigning the generic apt repository helper.
- Installing per-user Node versions or adding a new version-management configuration surface.
- Removing already-installed distro Node packages.

## Decisions

- Use `fnm` in `/opt/fnm` and expose the selected default through `/usr/local/bin`. This keeps one root-managed installation usable by later modules and non-login bootstrap execution while retaining fnm's version selection.
- Persist `FNM_DIR` and `fnm env` in `/etc/profile.d/fnm.sh`; the runtime module also evaluates `fnm env` immediately so downstream modules use the selected Node.
- Use the Microsoft repository `.deb` package rather than hand-writing a vendor apt source. That package owns the correct key and source format for the detected OS release.
- Keep the existing configured major/channel knobs, changing only their defaults to Node 26 and .NET 10.0.

## Risks / Trade-offs

- `/opt/fnm` is root-managed; per-user Node versions remain out of scope. Users can still use the shared default through the profile setup.
- Existing distro Node packages remain installed but are shadowed by `/usr/local/bin`; removal is avoided to prevent unrelated package changes.
- The vendor installers remain network-dependent, as does the existing bootstrap design.
