## Why

bootstrapd currently prompts only for the stage-1 admin handoff. Module installation is otherwise opaque, and a failed install or validation invokes module rollback without replaying all registered rollback actions. Several helpers and modules also mutate state without registering an inverse operation.

Operators need a safe apply mode that pauses before each state-changing action, permits explicit continuation or skipping, and automatically reverts the active transaction when a reversible action or module validation fails.

## What Changes

- Add an explicit interactive action mode for `apply` and `update`.
- Prompt before each state-changing helper or explicitly wrapped module action.
- Support explicit execute, skip, and abort decisions; never read stdin in non-interactive mode.
- Add transaction-scoped rollback with reverse-order replay and commit after successful validation.
- Make rollback records exact and support removal of newly created resources.
- Migrate direct mutations that can be safely represented by existing helpers or explicit action wrappers.
- Classify inherently non-reversible operations, such as arbitrary remote installers and system-wide upgrades, instead of claiming they can be fully restored.
- Add focused tests and update operator/module documentation.

## Capabilities

- Interactive action confirmation
- Transactional action rollback
- Safe failure handling for module execution

## Impact

- Affects `bootstrap.sh`, runner and rollback libraries, mutation helpers, selected modules, Bats tests, and operator documentation.
- Default non-interactive behavior remains compatible unless `--interactive` is explicitly selected.
- The change touches SSH hardening, account management, package installation, services, and external installers; risk tier is High because it changes cross-module failure behavior and security-sensitive execution flow.
