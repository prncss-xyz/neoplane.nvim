# Tests

Tests use the standalone `mini.test` runner with an isolated `.tests/` dependency directory. The first run clones `mini.test` into `.tests/mini.test`. The clone appears there only once it is complete, so a failed or interrupted first run can simply be repeated.

```sh
# Run the suite
./scripts/test tests

# Run one spec
./scripts/test tests/neoplane/git_spec.lua
```

Place specs under `tests/` and name them `*_spec.lua`. The generated `.tests/` directory is intentionally ignored.

By default, all selected specs run in one Neovim, which logs to `.tests/nvim.log`.

## Contained workers

Set `NEOPLANE_TEST_WORKERS=1` to run each spec file in its own Neovim and PID namespace, one file at a time:

```sh
# Run the suite
NEOPLANE_TEST_WORKERS=1 ./scripts/test

# Run some specs
NEOPLANE_TEST_WORKERS=1 ./scripts/test tests/neoplane/git_spec.lua tests/neoplane/yaml_spec.lua
```

- **Values:** `1` is the only supported value. Leave the variable unset or empty for a direct run. A single explicit spec always runs directly, and the variable is then ignored.
- **Cleanup:** when a worker ends, for whatever reason, Linux kills every process it started, including terminal jobs. This also happens when you interrupt the run with Ctrl-C, `SIGTERM` or `SIGHUP`. It does not happen when the runner itself is killed with `SIGKILL`.
- **Timeout:** a worker is killed 10 minutes after its launch. The run then goes on with the next spec.
- **Output:** only failures and totals are printed. Each failure shows the spec, what went wrong, the worker's output and the log paths. The run exits with status 1 if any spec failed.
- **Logs:** each run has its own directory, `.tests/runs/<date>-<time>-<random>/`. For each spec it holds `<number>-<spec>.output.log`, with everything the worker printed, and `<number>-<spec>.nvim.log`, the Neovim log. Old directories are not removed; delete `.tests/runs` when no run is active.

### Requirements

Contained workers need Linux, `unshare` from util-linux 2.35 or later, and unprivileged user namespaces. They have only been verified on WSL2 so far, not on native Linux. When something is missing, the run stops before any spec with the reason. Direct runs have no such requirements.

To check a host:

```sh
unshare --user --map-current-user --pid --fork --kill-child -- true
```

If this fails, check that `sysctl user.max_user_namespaces` is not `0`, and that no container, sandbox or security policy blocks user namespaces.

## Pre-commit hook

`.githooks/pre-commit` runs the whole suite before each commit. Enable it once per clone:

```sh
./scripts/setup.sh
```

This sets `core.hooksPath` to `.githooks` in the repository's git config, which is shared by all its worktrees. A failing suite aborts the commit.

The hook skips the suite when it already passed for the same working tree contents and the same Neovim and Git versions, in any worktree of the clone. Reviewing, committing and merging unchanged code therefore runs the suite once. Passes are recorded in `neoplane-passed` in the common git directory. Run `./scripts/test` to run the suite regardless.
