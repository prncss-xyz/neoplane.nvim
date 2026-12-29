# Tests

Tests use the standalone `mini.test` runner with an isolated `.tests/` dependency directory.

```sh
# Run the suite
./scripts/test tests

# Run one spec
./scripts/test tests/neoplane/git_spec.lua
```

Place specs under `tests/` and name them `*_spec.lua`. The generated `.tests/` directory is intentionally ignored.

## Pre-commit hook

`.githooks/pre-commit` runs the whole suite before each commit. Enable it once per clone:

```sh
./scripts/setup.sh
```

This sets `core.hooksPath` to `.githooks` in the repository's git config, which is shared by all its worktrees. A failing suite aborts the commit.

The hook skips the suite when it already passed for the same working tree contents and the same Neovim and Git versions, in any worktree of the clone. Reviewing, committing and merging unchanged code therefore runs the suite once. Passes are recorded in `neoplane-passed` in the common git directory. Run `./scripts/test` to run the suite regardless.
