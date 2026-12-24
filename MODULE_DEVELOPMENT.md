# Module Development

A bootstrapd module is one Bash file under `modules/`. The runner discovers it and calls its functions in a fixed order, each in its own Bash process.

## File name

```
modules/NN-name.sh
```

- `NN` — load-order prefix. Two digits, zero-padded. The runner sorts modules by `NN` first, then by dependency graph.
- `name` — kebab-case short name.

The prefix is **not** authoritative for ordering; `dependencies()` is. The prefix exists so an operator looking at `ls modules/` sees the intended order.

## Required functions

Every module must define these functions. Their names start with `mod_<NN>_<name>_` so the runner can dispatch via shell parameter expansion without parsing.

```bash
mod_NN_name_description()  { echo "Short description of what this module does"; }
mod_NN_name_stage()        { echo "1"; }                      # 0..7
mod_NN_name_dependencies() { echo "10-base"; }               # space-separated module IDs
mod_NN_name_check()        { ... return 0; }                  # 0 = already done; 1 = needs work
mod_NN_name_install()      { ... }                           # apply changes (idempotent)
mod_NN_name_validate()     { ... return 0; }                  # post-install sanity check
mod_NN_name_rollback()     { ... }                           # undo install()
```

The runner builds the function name from the file name, with dashes replaced by underscores: `80-my-tool.sh` defines `mod_80_my_tool_check()`.

A module can also define `mod_NN_name_config_keys()`, which prints the `bootstrap.conf` keys it reads. The module then runs again when one of them changes. Without it, any config change re-runs the module.

If a module installs software that nothing else keeps current, define `mod_NN_name_upgrade()`. It runs with `apply --upgrade` and `update`, after `install()` if that is due, and before `validate()`.

### `check()` semantics

- Return `0` if the module's desired state is already present.
- Return `1` if `install()` needs to run.
- Check the result, not only that a program exists: `podman info` instead of `command -v podman`. The runner handles `--force`, changed config, and changed modules itself.

`check()` must be **fast and read-only**. No file mutations, no service restarts, no package installs. The runner calls `check()` once the module has succeeded before, including in `--dry-run`.

### `install()` semantics

- `set -e` is in effect: the first failing command fails the module. Handle expected failures explicitly.
- It runs again after every relevant config change, so it must be idempotent and correct existing results.
- Always go through `ensure_*` helpers or `bootstrap_action_confirm` for direct operations.
- Reversible actions MUST register an exact inverse before mutation.
- New resources MUST register a removal inverse.
- Non-reversible operations, such as arbitrary remote installers and package upgrades, MUST use a non-reversible action prompt and return failure instead of silently continuing.

### `validate()` semantics

- Return `0` if everything the module was supposed to do is verifiable post-install.
- Return non-zero on any anomaly. The runner treats a non-zero return as a failure and rolls the module back.
- Do not make `validate()` interactive.

### `rollback()` semantics

- Runs after the recorded changes were undone, both when the module fails and on `bootstrap.sh rollback`. Use it to make services pick up restored files; most modules need nothing here.
- Because it also runs after a failure, it must not delete anything the module did not create in this run. Register an inverse instead.
- Be tolerant: if the target is already gone, do not error.

## Choosing helpers

| Want to | Use |
|---|---|
| Install an apt package | `ensure_package curl` |
| Install many apt packages | `ensure_packages curl git jq` |
| Install packages that not every release has | `ensure_packages_available eza` |
| Install a pinned GitHub release | `net_install_release yq` (see `lib/versions.sh`) |
| Install an npm package for all users | `npm_install_global PACKAGE` |
| Add an apt repo | `ensure_repo URI NAME /etc/apt/keyrings/NAME.gpg` |
| Add a GPG key | `ensure_gpg_key URL FILE` |
| Create a user | `ensure_user alice` |
| Create a group | `ensure_group docker` |
| Create a directory | `ensure_directory /opt/foo 0755 user:group` |
| Write a static file | `ensure_file /etc/foo.conf "..."` |
| Render a template | `ensure_template templates/foo.tpl /etc/foo.conf` |
| Patch a line in a file | `ensure_line /etc/smartd.conf "DEVICESCAN -a"` |
| Remove a line or disable a setting | `ensure_line_absent FILE LINE`, `ensure_commented_out FILE KEY` |
| Open or close a port | `ensure_ufw_rule "allow 443/tcp"`, `ensure_ufw_rule_absent` |
| Patch a block | `ensure_block FILE MARKER TEXT` |
| Create or refresh a symlink | `ensure_symlink /usr/local/bin/foo /opt/foo/bin/foo` |
| Fix permissions | `ensure_permission /etc/foo 0644 root:root` |
| Enable a service | `ensure_service_enabled ssh` |
| Disable a service | `ensure_service_disabled telnet` |
| Start a service | `ensure_service_running ssh` |
| Restart after a config change | `ENSURE_CHANGED=0`, helpers, then `ensure_service_restarted foo` if it is 1 |
| Apply a sysctl | `ensure_sysctl net.ipv4.ip_forward 1` |
| Set hostname | `ensure_hostname myhost` |
| Set timezone | `ensure_timezone Europe/Berlin` |
| Install a cron job | `ensure_cron "0 5 * * * /usr/local/bin/foo"` |
| Install a systemd timer | `ensure_timer` (see source) |
| Set an env var globally | `ensure_environment_variable NAME VALUE` |

If no helper fits, add a new one to `lib/ensure.sh` rather than reaching for raw `apt` or `systemctl`. The framework's quality comes from this discipline.

## Example: a complete module

```bash
#!/usr/bin/env bash
# modules/80-nginx.sh — install nginx as a systemd service
set -Eeuo pipefail

mod_80_nginx_description() { echo "Install and enable nginx"; }
mod_80_nginx_stage()       { echo "5"; }
mod_80_nginx_dependencies(){ echo "30-security"; }
mod_80_nginx_config_keys() { echo "ENABLE_NGINX"; }

mod_80_nginx_check() {
  bootstrap_config_bool ENABLE_NGINX || return 0
  svc_active nginx
}

mod_80_nginx_install() {
  bootstrap_config_bool ENABLE_NGINX || return 0
  ensure_package nginx
  ensure_service_enabled nginx
  ensure_service_running nginx
}

mod_80_nginx_validate() {
  bootstrap_config_bool ENABLE_NGINX || return 0
  svc_active nginx
}

mod_80_nginx_rollback() { :; }  # the registry stops and disables the service
```

A new config key also goes into `_BOOTSTRAP_DEFAULTS` in `lib/config.sh`, `examples/bootstrap.conf.example`, and `CONFIGURATION.md`. The tests fail if one is missing.

## Tests

| Where | What |
|---|---|
| `tests/modules/all.bats` | Checks that apply to every module, and module logic that needs no real system. |
| `tests/safety.bats` | Runner guarantees: gate, failures, rollback, dry run. Always through `runner_run_all`. |
| `tests/helpers.bats`, `tests/cli.bats` | `ensure_*` helpers and `bootstrap.sh` itself. |
| `tests/e2e/` | Real installs in VMs: `make e2e`. Add a check to `guest.sh` for what your module promises. |

Bats does not notice a failing `! command` unless it is the last line of a test. Use `refute command` from `tests/test_helper.bash`.

## Style

- `set -Eeuo pipefail` at the top.
- All functions `local`-scope their variables.
- Quote every expansion.
- No `cd` without `pushd`/`popd` or a final absolute path.
- No command substitution in `[[ ]]` without the `-n`/`-z` style.
- Run `shellcheck modules/*.sh` and `shfmt -d modules/*.sh` before committing.

## Adding a new `ensure_*` helper

If your module needs a helper that does not exist, add it to `lib/ensure.sh`. The convention is:

```bash
ensure_thing() {
  local thing="$1" cmd
  if [[ "$(current_thing)" == "$thing" ]]; then
    log_debug "thing already $thing"
    return 0
  fi
  log_info "setting thing to $thing"
  bootstrap_action_confirm "set thing to $thing" 1 || return 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  ((BOOTSTRAP_DRY_RUN)) && return 0
  printf -v cmd 'do_set_thing %q' "$(current_thing)"
  register_rollback thing "$cmd"
  do_set_thing "$thing"
  ENSURE_CHANGED=1
}
```

For files, `fs_track PATH` registers the inverse. Add a unit test to `tests/helpers.bats` and run `make test`.