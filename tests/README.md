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

Set `NEOPLANE_TEST_WORKERS` to run each spec file in its own Neovim and PID namespace, with up to that many files at a time:

```sh
# Run the suite, four files at a time
NEOPLANE_TEST_WORKERS=4 ./scripts/test

# Run some specs
NEOPLANE_TEST_WORKERS=2 ./scripts/test tests/neoplane/git_spec.lua tests/neoplane/yaml_spec.lua

# Run one file at a time, to find a failure that depends on load
NEOPLANE_TEST_WORKERS=1 ./scripts/test
```

- **Values:** a whole number from `1` to `8`. Anything else stops the run before any spec. Leave the variable unset or empty for a direct run. A single explicit spec always runs directly, and the variable is then ignored.
- **Selection:** as in a direct run, arguments that do not end in `_spec.lua` are ignored, and the whole suite runs when none are left. A path given twice runs once, but two spellings of the same path, such as `tests/a_spec.lua` and `./tests/a_spec.lua`, run twice. A missing file counts as a failed spec.
- **Order:** known slow specs start first, longest first. [The runner's list](runner/contained.lua) records standalone wall times measured on the post-split WSL2 checkout. Other paths start in path order, regardless of argument order; only the exact listed spellings get priority. The next file starts as soon as a worker ends.
- **Cleanup:** when a worker ends, for whatever reason, Linux kills every process it started, including terminal jobs. This also happens when you interrupt the run with Ctrl-C, `SIGTERM` or `SIGHUP`. It does not happen when the runner itself is killed with `SIGKILL`.
- **Timeout:** a worker is killed 10 minutes after its own launch. Time spent waiting for a free slot does not count.
- **Output:** only failures and totals are printed. Each failure shows the spec, what went wrong (failed, killed by a signal, timed out, could not be launched, was interrupted), the worker's output and the log paths. A failure does not stop the other specs. The run exits with status 1 if any spec failed or the run was interrupted.
- **Logs:** each run has its own directory, `.tests/runs/<date>-<time>-<random>/`, so runs can overlap. For each spec it holds `<number>-<spec>.output.log`, with everything the worker printed, and `<number>-<spec>.nvim.log`, the Neovim log. The number is the position in the start order. Old directories are not removed; delete `.tests/runs` when no run is active.

### Requirements

Contained workers need Linux, `unshare` from util-linux 2.35 or later, and unprivileged user namespaces. They have only been verified on WSL2 so far, not on native Linux. When something is missing, `NEOPLANE_TEST_WORKERS=1` prints the reason and runs the specs directly instead; a higher number stops the run before any spec. Direct runs have no such requirements.

To check a host:

```sh
unshare --user --map-current-user --pid --fork --kill-child -- true
```

If this fails, check that `sysctl user.max_user_namespaces` is not `0`, and that no container, sandbox or security policy blocks user namespaces.

## Term and auto mode specs

The term and auto mode cases are spread over several specs. Run any of them by its path.

| Spec | Cases |
| --- | --- |
| `tests/neoplane/terms_queries_spec.lua` | screen status, directory queries, URLs, task tracking, `browse` |
| `tests/neoplane/terms_start_spec.lua` | `terms.start` and failed create notifications |
| `tests/neoplane/terms_end_outcome_spec.lua` | how an ending term reports its outcome |
| `tests/neoplane/terms_end_detach_spec.lua` | ends and restarts while a buffer closes, hides or detaches |
| `tests/neoplane/terms_end_output_spec.lua` | buffers and output of ended terms |
| `tests/neoplane/terms_end_starting_spec.lua` | terms that end, are killed or fail while they start |
| `tests/neoplane/terms/artifacts/auto_modes_isolate_spec.lua` | isolate mode |
| `tests/neoplane/terms/artifacts/auto_modes_capacity_spec.lua` | capacity, scopes and the stalled term policy |
| `tests/neoplane/terms/artifacts/auto_modes_selection_spec.lua` | which tasks start, and confirmations |
| `tests/neoplane/terms/artifacts/auto_modes_merge_spec.lua` | merges in auto mode |
| `tests/neoplane/terms/artifacts/auto_modes_dismissal_spec.lua` | kills, restarts and dismissed tasks |
| `tests/neoplane/terms/artifacts/auto_modes_lifecycle_spec.lua` | active tasks and failed launches |
| `tests/neoplane/terms/artifacts/auto_modes_panel_spec.lua` | the mode picker, auto panel and term panel |

Their shared setup is in the `*_setup.lua` files beside them, which each spec loads with `dofile`.

## Pre-commit hook

`.githooks/pre-commit` runs the whole suite before each commit. Enable it once per clone:

```sh
./scripts/setup.sh
```

This sets `core.hooksPath` to `.githooks` in the repository's git config, which is shared by all its worktrees. A failing suite aborts the commit.

The hook skips the suite when it already passed for the same working tree contents and the same Neovim and Git versions, in any worktree of the clone. Reviewing, committing and merging unchanged code therefore runs the suite once. Passes are recorded in `neoplane-passed` in the common git directory. Run `./scripts/test` to run the suite regardless.
