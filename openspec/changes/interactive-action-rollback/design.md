# Design

## Action boundary

An action is one state-changing helper invocation or one direct module operation wrapped by the shared action runner. Read-only discovery, `check()`, dependency resolution, and `validate()` probes are not actions and do not prompt.

A module is the transaction boundary. The runner begins a transaction immediately before `install()`, records inverses as actions mutate state, validates the module, then commits the transaction. A failed action or failed validation aborts the module transaction and replays its inverses in reverse order.

## Interactive state machine

Interactive mode is explicit via `--interactive` (with `--step` as an alias if retained by implementation). For each pending reversible action, the terminal prompt offers:

- `y`: execute the action;
- `s`: skip the action and continue the module;
- `q`: abort the apply and rollback the current module transaction.

Interactive mode requires stdin to be a TTY. `--non-interactive` bypasses prompts and never reads stdin. The two flags are mutually exclusive. `validate`, `status`, `doctor`, `backup`, `restore`, `rollback`, and `clean` do not gain per-action prompts.

A skipped action leaves the desired state unsatisfied. The module's normal validation determines whether execution can continue; a validation failure rolls back and aborts.

## Rollback records

Rollback records are transaction-scoped and identify the exact target path or resource. The implementation must not resolve backups by basename or replay records from earlier committed runs. New resources register delete/remove inverses. Existing resources register an exact backup or captured prior state before mutation.

Committed records are cleared after module validation succeeds. Aborted records are replayed once and then cleared, with rollback failures reported separately from the original failure.

The rollback command continues to support explicit operator rollback of retained historical state where available.

## Non-reversible operations

Some operations cannot safely provide a generic inverse: arbitrary downloaded installers, package-manager upgrades, and external service enrollment. These operations are explicitly classified as non-reversible. Interactive mode displays a warning and requires an explicit confirmation distinct from the normal action prompt. A failure aborts the apply and runs all available module and transaction rollback handlers; the implementation must not report that the non-reversible side effect was restored.

## Error handling

Bash does not provide native try/catch. The runner uses explicit guarded calls around `install()`, each wrapped action, and `validate()`. The global `ERR` trap remains diagnostic only and must not be the sole rollback mechanism.

The stage-2 admin reconnect prerequisite remains mandatory in safe and force modes. Interactive controls must not weaken SSH lockout protection.

## Compatibility

Without `--interactive`, existing execution remains automatic. `--non-interactive` remains suitable for CI and cloud-init and must not block on input. Existing module API functions remain unchanged; modules gain only shared transaction/action integration.
