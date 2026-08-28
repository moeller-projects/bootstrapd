## ADDED Requirements

### Requirement: Explicit interactive apply mode

The CLI MUST provide an explicit interactive mode for `apply` and `update`, and MUST reject simultaneous interactive and non-interactive flags.

#### Scenario: Interactive mode is selected

- **GIVEN** the operator runs `bootstrap.sh apply --interactive` with a TTY on stdin
- **WHEN** the command parses its options
- **THEN** the apply run enters interactive action-confirmation mode

#### Scenario: Conflicting modes are selected

- **GIVEN** the operator passes both `--interactive` and `--non-interactive`
- **WHEN** the command parses its options
- **THEN** it exits non-zero with an actionable conflict message before running a module

#### Scenario: Interactive mode has no TTY

- **GIVEN** the operator selects `--interactive` with stdin connected to a non-TTY
- **WHEN** the apply run starts
- **THEN** it exits non-zero instead of blocking for input

### Requirement: Confirm every pending state-changing action

Interactive apply MUST request an explicit decision immediately before each pending reversible state-changing action and MUST NOT prompt for read-only checks.

#### Scenario: Operator executes an action

- **GIVEN** a module check reports that a mutation is required
- **WHEN** the operator answers `y` to the action prompt
- **THEN** the action executes exactly once and the runner proceeds to the next action

#### Scenario: Operator skips an action

- **GIVEN** a module has a pending state-changing action
- **WHEN** the operator answers `s`
- **THEN** the action does not execute, no success state is recorded for that action, and module validation determines whether the run may continue

#### Scenario: Operator aborts before an action

- **GIVEN** a module has a pending state-changing action
- **WHEN** the operator answers `q`
- **THEN** the current transaction is rolled back and the apply exits non-zero without running that action

### Requirement: Non-interactive execution never reads input

Non-interactive execution MUST bypass action prompts and MUST remain usable by CI and cloud-init.

#### Scenario: Non-interactive apply runs

- **GIVEN** the operator passes `--non-interactive` and stdin is closed
- **WHEN** a pending state-changing action is reached
- **THEN** the action executes without reading stdin or blocking for confirmation

### Requirement: Module transactions rollback on failure

The runner MUST treat each module installation and validation sequence as a transaction, replaying registered inverses in reverse order when an action or validation fails and committing only after validation succeeds.

#### Scenario: An action fails after prior mutations

- **GIVEN** a module has completed at least one registered mutation and a later action returns non-zero
- **WHEN** the runner handles the failure
- **THEN** it replays the module's registered inverses in reverse order, reports rollback failures separately, and exits the module non-zero

#### Scenario: Validation fails after installation

- **GIVEN** `install()` returns zero but `validate()` returns non-zero
- **WHEN** the runner handles validation failure
- **THEN** it runs module and transaction rollback handlers before returning non-zero

#### Scenario: Successful validation commits

- **GIVEN** all requested actions complete and `validate()` returns zero
- **WHEN** the module transaction completes
- **THEN** its rollback records are committed and are not replayed by a later failed module

### Requirement: Rollback records restore exact pre-action state

Every reversible mutation MUST register an inverse against the exact resource before changing it, and newly created resources MUST register a removal inverse.

#### Scenario: Existing file is changed

- **GIVEN** a target file exists before an action
- **WHEN** the action changes that file and a later action fails
- **THEN** rollback restores the original contents and metadata of that exact file

#### Scenario: New file is created

- **GIVEN** a target file does not exist before an action
- **WHEN** the action creates it and the transaction fails
- **THEN** rollback removes the created file

#### Scenario: Identical basenames are used

- **GIVEN** two different paths have the same basename
- **WHEN** one path is rolled back
- **THEN** only that exact path's prior state is restored

### Requirement: Non-reversible actions are explicit

Operations without a safe generic inverse MUST be classified as non-reversible, require an explicit warning confirmation in interactive mode, and MUST NOT claim complete restoration after failure.

#### Scenario: Non-reversible action is selected

- **GIVEN** an action is classified as non-reversible
- **WHEN** interactive mode reaches the action
- **THEN** the prompt identifies the non-reversible risk and requires explicit confirmation before execution

#### Scenario: Non-reversible action fails

- **GIVEN** a confirmed non-reversible action returns non-zero
- **WHEN** the runner handles the failure
- **THEN** it aborts the apply, runs all available rollback handlers, and reports that the non-reversible side effect may remain

### Requirement: Safety gates remain mandatory

Interactive and force controls MUST NOT bypass the stage-2 admin reconnect prerequisite or SSH configuration validation.

#### Scenario: Force mode reaches stage 2

- **GIVEN** `--force` is supplied and `20-users.state` does not contain `status=admin_validated`
- **WHEN** a stage-2 module is about to run
- **THEN** the runner refuses to continue

#### Scenario: SSH configuration is invalid

- **GIVEN** an action changes SSH configuration and `sshd -t` fails
- **WHEN** the action is evaluated
- **THEN** SSH reload/restart does not occur and the transaction fails into rollback handling
