# Docs

Work in progress, sometimes I write docs while building features, will systematize later.

## Switching terminal layouts

Change the layout for terminals at runtime with:

```lua
require("neoplane").set_layout("split")
require("neoplane").toggle_layout()
```

`set_layout()` accepts `"float"` or `"split"`; `toggle_layout()` switches between them. After `setup()`, the `:NeoplaneToggleLayout` command does the same. A visible terminal moves to the new layout without restarting its job; later terminal shows use the selected layout. The configured layout remains unchanged. A float terminal hides when focus moves to another non-floating window, such as by clicking it; a split terminal stays open. When another buffer replaces the terminal's in the float, such as with `:edit`, the float closes and that buffer moves to a split placed and sized by `terminal.split`.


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
  - Without `on_failure`, a failed `jobstart` raises, as it always has. When an automatic restart raises, the term first reports `status = "failure"` with `ended = true`.
  - With `on_failure`, `start` returns false. A fresh terminal shuts down and clears `bufnr`, so the next `open` or restart retries with a fresh buffer and, once the job starts, reports `create`, since the failure ended the term. The host shows again the item it showed before (`Terminal:open`), and the term reports `status = "failure"` then `on_failure(nil, reason)`. `Terminal:open` and `Term:focus` return false, and `Term:put` sends nothing. An automatic restart that cannot start preserves the exited buffer and reports the same way.
- **End of a job:** a `status` event whose value comes from a job exit or a failed start carries `ended`: false when `exit_policy = "restart"` is about to start the job again in the same buffer, true otherwise. A `success` or `failure` without `ended` is only what the running program reports. A task stays active until the term detaches or reports `ended = true`; the count of step-level `auto` terminals drops at the first `success` or `failure`.
- **Closing the buffer of a `restart` term:** only a job that ends by itself is started again.
  - While the job runs, deleting, wiping or unloading the buffer ends the term. It reports `detach`, then the exit's `status` with `ended = true`, and calls `on_failure` when the exit code is not 0.
  - Closing the buffer after the job failed but before the automatic restart runs cancels that restart. After the exit's `ended = false` status and `detach`, the term reports `status = "failure"` with `ended = true` and calls `on_failure` with the exit code.
  - A restart requested with `Term:restart`, before or after the buffer closes, still happens.
- **Automatic launches:** a definition started by auto mode carries `auto_launch`, which the forking item, the term and its restarts share. `terms` passes their events to `auto.track` (`lua/neoplane/terms/artifacts/auto.lua`), which counts slots from them in every mode. The launch holds its slot from before the forking item exists, so a deferred start stays counted however long it takes. A forking item that detaches with a `failure`, or without any term when `commands.has_terminal` is true, is a failed launch.
- **Ending an automatic term:** `night` and `max` call `Term:kill(true)` on the terms of a task in review or blocked. The term reports only `detach`: no `status`, no `on_success` and no `on_failure`. Any other `Term:kill` calls `on_failure` unless the first start already failed without attaching a buffer; killing that term reports `detach` without a second failure. Killing a forking item does nothing, and `Term:kill` ignores a term whose job a manual restart is still stopping; both report `create` when the job starts, after which auto mode ends the term.
- **Between an exit and the next job:** what follows an exit (an automatic restart, or the end or restart of the term after `Term:kill` or `Term:restart`) runs one tick later, through `Term:schedule_follow_up`. While `Term:kill` or `Term:restart` is still stopping the job, further kills and restarts are ignored, so the first request wins. Once the job has exited, the last request before that tick wins, including one made from `on_status` while the exit is reported: a kill cancels a pending restart, and a restart after a kill starts the term again. A request made from a callback of another request loses to it: a kill from the `idle` status that `Term:restart` reports, or a restart from the `on_failure` that `Term:kill` calls.
- **Fresh index:** after a mode is selected and after a term is created or ends, auto mode waits for `tasks.refresh` before it ends or starts anything, so a term that writes its task's status and exits is not started again from the old status.
- **Auto panel redraws:** auto-mode notifications schedule the panel's redraw on the next tick, allowing a terminal buffer's detach callback to finish updating the auto launch before the panel changes its buffer's text.
- **New tasks:** the task index starts watching artifact directories before scanning them and keeps its previous watchers until the next index is complete. A task created in a new directory during a rebuild triggers another rebuild if needed, so auto mode can select it as soon as a slot is available.
- **Taken instance number:** a number is reserved only when `make_item` goes on to create the term, after the confirm prompt and command resolution, and it is listed only once the term exists, so another start can take a requested number in between. A start without a forking item that finds its requested number reserved at that point ends without a term, whether it comes from `start`, `focus`, `toggle`, `prepare`, `restart`, `put` (including with `new`) or `run_or_raise`: it reports `on_failure(nil, "Terminal instance N already exists")` as an abandoned start does (below), and without any `on_failure` notifies that reason as an error. The caller's callback does not run, and the number stays with its holder. `run_or_raise` with `raise = true` also ends this way, through the query's `on_failure`, when the number is already reserved by the time its picker would open; with `raise = false` the picker then offers a free number instead.
- **Abandoned start:** when `terms.start` ends before any term exists (a matching term is already preparing, the requested instance number is taken by another item than the start's own forking item, the worktree cannot be created, the confirm prompt is declined, or a middleware returns an error), it reports `on_failure(nil, reason)` once and notifies nothing. Without `on_failure`, it behaves as before: it notifies the instance-number and middleware errors and stays silent on the others. For an automatic launch, auto mode reports the reason instead and turns off; when it is already off, the start behaves like a manual one. The `on_failure` here is the query's. A taken number found at reservation, a declined confirm prompt, a worktree that cannot be created for the command's `cwd` and a middleware error report this way for every caller that creates a term (`start`, `focus`, `toggle`, `prepare`, `restart`, `put`, `run_or_raise`), falling back to the resolved command's own `on_failure` when the query has none. The query's callback is not attached to a configured or template command's term, whose job failures call only the command's own.
- **Raised error:** every continuation of a start with a forking item runs through `start_guard.wrap` (`lua/neoplane/terms/start_guard.lua`), including the completion of a template provider. An error raised there removes the forking item, then is raised again, unless auto mode reported it. The built-in template providers and `git` report their failures through their callback: a provider that cannot run its program adds no command and the start goes on, while a project or worktree that cannot be prepared ends it. An error that a user-written template provider or middleware raises in its own async callback, before calling back, is not covered: the forking item stays, so an automatic launch keeps its slot and auto mode stays on.
- **Confirm prompt:** `make_item` skips it for an automatic launch while `auto.is_unattended()` is true (`night` and `max`).
- **Forked start numbering:** a start with a forking item runs under that item's reserved number, also when the requested number is a different free one.
- **Host invariants** (`lua/neoplane/terms/host.lua`):
  - At most one item is shown. `host.current()` returns it, and it is the only item with a `window`.
  - `window` is computed on each read from what the host window displays (`host.index`). When another buffer replaces the item's in the host window, such as with `:edit`, the item is hidden for every consumer, even if a window other than the host displays its buffer. The host does not focus, resize or reuse that window for its items. The item is shown again if its buffer returns to that window before the host shows anything else.
  - One event-loop tick after another buffer replaces the item's (`BufWinEnter`), the host window becomes ordinary. A float closes and its buffer moves to a new split, placed and sized by `terminal.split`, which takes the focus only when the float had it. A split loses `winfixheight` and `winfixwidth`, and gets them back if the item's buffer returns. An `:edit` run from a non-nested autocommand fires no `BufWinEnter`, so the window then stays as it is until the next `BufWinEnter` in any window, which applies the change; the item is hidden all the same.
  - `host.show(item)` reuses the host window when it displays the shown item (which loses `window`), otherwise opens one. Either way it moves the cursor into the host window.
  - `host.hide()` closes the host window, or blanks it when closing would exit the editor. An item whose window closes by other means, or whose buffer is deleted, is hidden too.
  - `Terminal:shutdown` hides the host only when this terminal is the one shown, then deletes its buffer.
