# Docs

Work in progress, sometimes I write docs while building features, will systematize later.

## Switching terminal layouts

Change the layout for terminals at runtime with:

```lua
require("neoplane").set_layout("split")
require("neoplane").toggle_layout()
```

`set_layout()` accepts `"float"` or `"split"`; `toggle_layout()` switches between them. After `setup()`, the `:NeoplaneToggleLayout` command does the same. A visible terminal moves to the new layout without restarting its job; later terminal shows use the selected layout. The configured layout remains unchanged. A float terminal hides when focus moves to another non-floating window, such as by clicking it; a split terminal stays open.


## Term start flow

`terms.start(query)` (`lua/neoplane/terms/init.lua`) reaches a running job through this chain:

```
terms.start
  └─ git.ensure_worktree(cwd)                       async when the worktree must be created
     └─ get_query_commands ─▶ get_commands           direct match on configured commands returns at once;
        │                                            otherwise templates.add_commands, async for make, mise, npm
        └─ make_item                                 confirm prompt and middlewares may be async
           └─ create_and_notify ─▶ Term:new          history "create" event; Term:new spawns at once only when preparing
              └─ Term:focus ─▶ Terminal:open ─▶ start ─▶ jobstart
```

- **Async points:** every step after `terms.start` can run in a later event-loop tick. A `pcall` around `terms.start` catches only errors raised before the first async point. A job-start failure can surface after `terms.start` has returned, so report it through the term's `on_failure` (see below), never through the caller's stack.
- **Entry paths into a start:**
  - `Terminal:open`: a shown term with no buffer (first focus, `Term:focus`, `Term:put`, `toggle`).
  - `Terminal:spawn`: a background start (preparing, a `hidden` query, `exit_policy = "restart"`, restart without reopen).
  - `Term:on_exit` restart: `shutdown`, then `open` or `spawn` again. A manual restart (`Term:restart`) brings a file of the term's directory into view (`ensure_dir`) before `open` only when the term was shown at the request and is still shown when its job exits. Otherwise it only calls `spawn`, so the term restarts hidden.
  - `Term:new` schedules `attach_status` for the next tick, after `bufnr` exists. For a term that is not preparing, it first brings a file of the term's directory into view (`ensure_dir`) and keeps the focus where it was. A preparing term (a `hidden` query or `prepare`) leaves every window alone.
- **Hidden terms and file windows:** an OSC 7 directory change updates the term's `cwd` and reports a `cwd` event. When a listed buffer already holds a file of that directory, it also brings a file of the directory into view (`ensure_dir`) and keeps the focus where it was, but only if the term is shown when that runs, one event-loop tick after the report. Showing a hidden term with `Term:focus` or `Term:toggle` runs `ensure_dir` for its current `cwd`, when that directory exists.
- **Start failure:**
  - Without `on_failure`, a failed `jobstart` raises, as it always has.
  - With `on_failure`, `start` returns false. A fresh terminal shuts down and clears `bufnr`, so the next `open` retries with a fresh buffer. The host shows again the item it showed before (`Terminal:open`), and the term reports `status = "failure"` then `on_failure(nil, reason)`. `Terminal:open` and `Term:focus` return false, and `Term:put` sends nothing. An automatic restart that cannot start preserves the exited buffer and reports only `on_failure(nil, reason)`.
- **Abandoned start:** when `terms.start` ends before any term exists (a matching term is already preparing, the requested instance number is taken by another item than the start's own forking item, the worktree cannot be created, the confirm prompt is declined, or a middleware returns an error), it reports `on_failure(nil, reason)` once and notifies nothing. Without `on_failure`, it behaves as before: it notifies the instance-number and middleware errors and stays silent on the others.
- **Forked start numbering:** a start with a forking item runs under that item's reserved number, also when the requested number is a different free one.
- **Host invariants** (`lua/neoplane/terms/host.lua`):
  - At most one item is shown. `host.current()` returns it, and it is the only item with a `window`.
  - `host.show(item)` reuses the host window when one is open (the previous item loses `window`), otherwise opens one. Either way it moves the cursor into the host window.
  - `host.hide()` closes the host window, or blanks it when closing would exit the editor. A `WinClosed` autocmd forgets the shown item when its window closes by other means.
  - `Terminal:shutdown` hides the host only when this terminal is the one shown, then deletes its buffer.
