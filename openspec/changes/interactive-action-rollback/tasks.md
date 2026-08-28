# Tasks

- [x] Add `--interactive` parsing with TTY and flag-conflict validation.
- [x] Add shared action confirmation with execute, skip, abort, and non-reversible warning paths.
- [x] Add transaction begin, commit, abort, reverse replay, and cleanup primitives.
- [x] Replace basename-based backup resolution with exact target resolution.
- [x] Add removal inverses for newly created files, directories, links, and other tracked resources.
- [x] Preserve and restore service, permission, ownership, sysctl, hostname, timezone, user, group, cron, timer, and mount state where reversible.
- [x] Migrate direct reversible mutations from modules into helpers or explicit action wrappers.
- [x] Classify arbitrary remote installers and package upgrades as non-reversible operations.
- [x] Keep the stage-2 admin reconnect gate mandatory in safe and force modes.
- [x] Add Bats coverage for confirmation, skip, abort, non-interactive execution, transaction rollback, exact backups, and new-resource removal.
- [x] Update README, ARCHITECTURE, INSTALL, SECURITY, MODULE_DEVELOPMENT, and troubleshooting documentation.
- [x] Run focused tests, smoke checks, and OpenSpec validation.
