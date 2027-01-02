# Neoplane

My agentic control plane as a Neovim plugin. You can think of it as an amalgam of [overseer](https://github.com/stevearc/overseer.nvim), [sidekick](https://github.com/folke/sidekick.nvim) and [toggleterm](https://github.com/akinsho/toggleterm.nvim). This is still in heavy development. Start with [Setup](#setup). My personal config is a further example: [here](https://github.com/prncss-xyz/nvim/tree/main/lua/plugins/neoplane), and [here](https://github.com/prncss-xyz/nvim/tree/main/lua/neoplane)

## Core concepts

A shared artifact repo contains artifact files for every project. It is a common ground for planning the work (think personal kanban and project notes) and executing it (artifacts are prompts and handoffs between agent sessions).

A simple task can be a simple file. A complex task is a directory containing many files. 

Tasks live inside a project's artifact directory. A task file stored directly in the artifacts directory belongs to no project: it is not indexed as a task, so no panel lists it, it fires no step-level `auto` trigger, it is never queued for a merge and auto mode never starts it. A dependency on such a file is ignored, so it never blocks a task.

The lifecycle of a task can be understood as build system that creates target artifact files from source artifact files. Code change happens as a side effect of this. The configuration determines rules (steps) for these transformations. Most of the time, it will mean launching a terminal prompted to use a skill on the content of the source artifact, but it can be an arbitrary shell command. Steps can be triggered manually or automatically; a terminal started automatically, from the presence of artifact files or by auto mode, starts hidden. A middleware system can be used to wrap the agent in a sandbox or add credential injection. 

Configure `steps` for the ordered task lifecycle and `task_commands` for additional commands with the same schema. Both appear in the step menu, provide templates and artifact names, and can use step-level `auto` triggers. Running a task command does not update the [step record](#step-records) of its source. Names must be unique across both lists.

A task is a directory containing `task.md`. Existing `<name>.task.md` files and their companions remain ordinary artifacts: Neoplane does not move or rewrite them, list them as tasks, or select them for auto mode or merges. An artifact uses its nearest enclosing task for checkout context, resolved status, and task activity. Without one, ordinary checkout defaults apply, status-gated commands are unavailable, and command terms take no task capacity.

Only directory tasks can start new lifecycle runs. A lifecycle step with a configured `source` uses the last existing file in that list (a string names one file). It never falls back past an existing file. The winning file supplies `{source}` and is the only file where the step appears in the buffer menu. If it is a `.md` file, it must have saved `approved: true` as a YAML boolean, no saved `step` key, and no unsaved edits in this Neovim session. Other file types need neither approval nor a marker. With no `source` configured, directory-task steps keep their usual behavior without this gate. Task commands and resuming a recorded step are exempt.

A step's `command` table cannot define `on_failure`; validation rejects it before resolving the command.

### Task order

Auto mode starts tasks in **task order**, and the task panel shows them in it. It compares two tasks by these criteria, each one only when the criteria before it tie:

1. **Eligible step:** the position in `steps` of the latest step the task is eligible for, which is what the task panel [colors](#panel-behavior). A later step comes first, and a task without one comes last, even when an unsourced step can run for it.
2. **Priority:** the `priority` field in the frontmatter of `task.md`, a whole number such as `priority: 2` or `priority: -1`. A higher one comes first. A missing field or any other value counts as `0`, without a warning.
3. **Age:** the creation time of the task directory, older first. Editing or replacing `task.md` does not change it, but a directory that was copied, cloned or restored is as old as the copy. Tasks tie where the filesystem gives no creation time.
4. **Path:** a plain text comparison, so that the result is always the same. Number prefixes have no meaning: `10 x` comes before `2 x`.

The lists used to pick a task, the merges that the auto panel groups together and the steps started by step-level `auto` triggers follow the path alone.

### Auto mode

Auto mode queues unsettled tasks that are neither in review nor blocked and have at least one enabled entry in `steps`, and runs the first enabled entry in configuration order using its variant named after the default agent (see `select_agent` below), or its first variant when none is. It checks availability in the project's default checkout using the same winning source as the buffer menu, or the task file for an unsourced step. Entries in `task_commands` are never selected by auto mode. A step’s `status` requires an exact match with the task’s resolved status; use a list such as `status = { "ready", "active" }` to allow several statuses. An omitted `status` allows any status, and an empty list allows none. This condition also applies to manual commands, but not to resuming a recorded step.

`require("neoplane.terms.artifacts.auto").auto_trigger_next()` selects the auto mode with `vim.ui.select`; cancelling keeps the current one, and `mode()` returns it. Every Neovim session starts with `off`.

| Mode | Merge queue | Starts a new task |
| --- | --- | --- |
| `off` | starts no merge | never |
| `merge` | runs | never |
| `project` | runs | in a project without any active task |
| `scope` | runs | in a scope without any active task, idle projects first |
| `max` | runs | in any project, idle projects first, then idle scopes |
| `isolate` | runs | one isolated task at a time, in [task order](#task-order) |

An **isolated task** has `isolate: true` in its own `task.md` frontmatter; absent, false and unrecognized values leave it ordinary. This does not change its status, availability or checkout. **Isolate mode** is the only mode that automatically starts isolated tasks, whether through lifecycle advancement or a presence trigger. Ordinary presence triggers wait in Isolate mode; outside it they run as usual, including in `off`.

Isolate waits for task work and running merges in this Neovim session to become quiet, reserves its place before preparation, and prevents other automatic task and merge starts until that step ends or fails to start. Idle retained terms and terminal-free retry holds do not keep that reservation. Under the `discount` [stalled term policy](#auto-mode), running jobs of discounted terms neither keep the session busy nor keep the reservation of a task step, so the next isolated task starts; a step started by a presence trigger keeps its reservation until it ends. When such a task can be worked on again while its job runs, or `keep` is selected, nothing running ends, so two isolated jobs can overlap, but no further isolated task starts until that job ends; merges can start beside it. A presence trigger of an isolated task also waits for the jobs of that task, discounted or not. Switching modes or changing the flag does not revoke a reservation. Deferred triggers and merges are reconsidered on release; a still-ready trigger that already fired does not replay. Manual starts remain available and can overlap; isolation does not coordinate other Neovim sessions or processes. When free, the scheduler keeps presence-before-merge-before-advancement priority.

A task is active while a term of it exists, whatever started that term: auto mode, a manual start, a step-level `auto` trigger or the merge queue. The term counts whether it is shown or hidden and whether its job runs or has ended, until it is killed or its buffer is deleted; `exit_policy` decides whether that happens by itself. A task that is about to start is active too, and several terms of one task count once. The scope is the first directory below the project; `misc` and tasks stored without a scope count as one scope of their project.

In `project`, `scope` and `max`, auto mode starts a new task only while fewer than `max_parallel_flows` tasks (a positive integer, required for `project`, `scope` and `max`) are active. Tasks of the same preference start in [task order](#task-order). Manual starts, step-level `auto` triggers and merges ignore this limit, so they can exceed it, but the tasks they make active delay new ones. Retained terms normally continue to hold capacity until they are removed.

The auto panel shows the limit in effect on its third line, as `max tasks: 4`, or `max tasks: unset`. Clicking the number, or running `require("neoplane.terms.artifacts.auto").input_max_parallel_flows()`, asks for another one with `vim.ui.input`, and `max_parallel_flows()` returns it. An entered limit applies at once, lasts until Neovim exits and replaces the configured value, including an unset one, without changing the configuration. A lower limit ends no task; it only delays new ones. Cancelling or entering nothing keeps the current limit, and anything but a positive integer is reported and ignored.

In `project`, `scope` and `max`, an active task goes on with its next step as soon as none of its terms runs or prepares a job, even when the limit is reached or exceeded. `off` and `merge` do not continue tasks.

Auto mode does not start a task while it could start one of its subtasks, at any depth and whatever their task order and preference. A subtask that cannot start now does not hold its parent: for example one that is blocked, in review, finished, dismissed or already running, or that the current mode or task limit leaves out. In `project`, `scope` and `max`, a parent that is already active still goes on with its next step. In every mode, a parent can be started by hand.

The auto panel lists the upcoming steps from first to last, each with the name of the step before the full path of its task, and `require("neoplane.terms.artifacts.auto").trigger_next()` runs the first one. Both use task order without the preferences and limits of the mode. Every listed subtask comes before its parent, which keeps its own place or comes right after its last listed subtask if that is later.

`require("neoplane.terms.artifacts.auto").select_stalled_term()` selects `keep`, `discount`, or `kill` with `vim.ui.select`; cancelling keeps the current choice, and `stalled_term()` returns it. Every session starts with `keep`. A stalled task is in review or blocked by a reason, an unmet dependency, or the configured blocking status. In every mode, including `off`, `keep` retains its terms and capacity; `discount` retains terms of every origin while releasing their task, project and scope capacity for as long as their task cannot be worked on; and `kill` ends only terms that auto mode started for stalled tasks, including ended terms. Manual, presence-triggered and merge terms are exempt from `kill`. Pending launches, preparing or forking placeholders, merge reservations and terminal-free holds still occupy capacity even alongside discounted terms. Running retained jobs remain busy and cannot overlap another step of their task. When its task can be worked on again or `keep` is selected, a discounted term immediately counts again; excess occupancy delays new admissions without ending terms. These calls replace `select_term_killer()` and `term_killer()`; replace the `term_killer` auto panel keybinding operation with `stalled_term`.

For `discount`, a task cannot be worked on while it is stalled, or while its status is `review`, comes after `review` in [`tasks.status`](#tasks) or is in `tasks.blocking.unblock`, whether or not it was stalled before. Without a `review` status, no status counts because of its position. The policy follows the task index, so a change of status applies at its next refresh. When auto mode itself starts a step for a task in such a status, that task takes a place until it stalls or its status changes, so the limits still hold.

Deleting or unloading the buffer of a preparing or running automatic term, or killing that term, dismisses its task: auto mode does not select it again in this Neovim session, whatever the mode or `exit_policy`, and neither a status or step change nor selecting a mode again brings it back. Its place goes to other tasks, and auto mode stays on. A term also counts as running while it is about to restart its failed job. Removing a worktree kills its terms, so it dismisses the tasks of the automatic ones still running there. The merge queue also kills the terms of a worktree it merges, but this dismisses nothing: auto mode can select such a task again if it is still unfinished, for example after a failed merge. Nothing is dismissed when a job ends by itself, even if its buffer is closed or its term killed afterwards, when `Term:restart` restarts a term (closing its buffer before the requested restart starts the next job dismisses nothing either), or when the kill policy ends a term. A restart that replaces a kill, or that `on_working_change` or a `TermClose` autocmd requests while the buffer closes, lifts the dismissal only if the next job starts. A dismissed task can still be started from the step menu. The auto panel and `require("neoplane.terms.artifacts.auto").trigger_next()` leave it out, as both follow what auto mode would run.

A task is in review when its status is `review`. It is blocked by an active block reason or by a dependency whose status is not in `tasks.blocking.unblock`, even when its own status hides that, or when its status is `tasks.blocking.status`. It can be selected again once none of these holds.

A new mode applies at once to what starts next: running terminals stay, and those beyond the new limits only delay new ones. Auto mode stays on while idle, reporting `waiting for new tasks` (`waiting for new merges` in `merge`), and starts tasks as others stop being active or tasks become available. A step that fails to start, now or after a delay, turns it off with an error notification, which leaves the stalled term policy as it is. A step that runs no terminal keeps its task active for 30 seconds. A selected step whose source becomes unavailable instead releases its place quietly, without stopping auto mode or keeping a retry hold.

A step started by auto mode starts without asking even when its command sets `confirm = true`, and so do step-level `auto` triggers. Steps started manually always ask.

Step-level `auto` triggers start at most `max_parallel_auto_steps` terminals at once (a positive integer, default `4`). A terminal counts until it detaches, succeeds, fails or is killed. A ready step beyond the limit is deferred, not dropped: it starts once a slot frees, in the order of the task paths. Tasks started by auto mode, manual steps and merges neither count toward the limit nor are held by it. Lifecycle presence triggers apply the same source gate as the step menu and auto mode. Saving approval can make a trigger ready on its next check even when no files were added. For a gated Markdown source, only one variant can claim it; later checks use the saved marker rather than remembering that the trigger fired.

### Branches and checkouts

The path of a task directory also determines the name of a branch and the commit message. A task created with status `todo` has the leading commit type of its generated name (`feat`, `fix`, ...) replaced by `todo`, or `todo` prepended when the name starts with none; changing the status of an existing task does not rename it. The replaced type is stored as `type` in the task file's frontmatter. The commit subject of a `todo` task drops `todo` and takes its type from that field, so `fix search` in the `stores` scope, named `todo search`, commits as `fix(stores): search`; without a recognised `type` it is a `feat`, and a task named just `todo` keeps that word as its description. The plugin takes care of creating and merging worktrees as needed. Projects are laid out as `<projects>/<project>/<branch>`. Giving a project its checkout raises an assertion error, before anything is created, when the branch to clone contains `/`: the default branch on GitHub, or the first of `default_branches` for an empty repository. The projects directory itself is not a project and has no associated artifact folder. A repository directly under the projects directory (`<projects>/<project>` holds the `.git` and no default branch directory) cannot fork, and its other steps run at the repository root. Its writable steps (`fork = "fork"` or `fork = "required"`) are unavailable, and creating a worktree, marking a task mergeable or opening a branch directory of it is refused with an error notification. `clone_github` never clones into a `<projects>/<project>` that holds a `.git`, even beside a directory named after a default branch. When the `origin` of that repository is the requested GitHub repository, it opens the existing checkout as it is, on its current branch and without fetching: the repository root, or, for a bare repository, its worktree at `<projects>/<project>/<branch>`, where the branch is the default one on GitHub or else the first of `default_branches` that has a worktree. When the `origin` differs or cannot be verified, or a bare repository has no such worktree, it refuses with an error notification. When `gh repo view` reports that there is no repository to clone, by `clone_github` or to give a project its checkout, and `<projects>/<project>` has no directory named after one of `default_branches`, you are asked whether to create it on GitHub as a public repository. A name with characters other than ASCII letters, digits, `.`, `_` and `-`, which GitHub would rewrite, is never offered. Neither is a name ending in `.git` with a capital letter, such as `.GIT`, which `gh` reports as missing even when the repository exists. Only `y` confirms: the repository is then created with `gh repo create`, cloned, and given an initial commit that is pushed, and the operation continues. Declining, dismissing or closing the prompt creates nothing. Then, as after any other lookup failure, which never asks, an error notification says why the lookup failed and the operation fails. If `<projects>/<project>` has become a repository while you were asked, nothing is created either and an error is notified. A creation that fails is notified as an error. `clone_github` opens nothing after a failed lookup, even when a default branch checkout already exists. Overlapping starts and `clone_github` requests for the same project directory share the acquisition, with its one creation prompt, when their repository names match. A later request for a different repository fails with an error. Comparison ignores case, trailing slashes and `.git`, and equates GitHub HTTPS and `git@github.com:owner/repo` forms with `owner/repo`; an unqualified name remains distinct from `owner/repo`. `clone_github` trims whitespace around the request, cuts an HTTP(S) URL of a page inside a repository on `github.com` or `www.github.com` (such as `https://github.com/user/repo/tree/main`, or one with a query or fragment) to the repository, and drops trailing slashes and a `.git` suffix, so that a URL pasted from the browser or a clone URL names the same project as `user/repo`. A blank request is ignored. A request that then names no repository, or whose only `/` were trailing ones, such as `user/` or `repo/`, is refused with an error notification.

### Panel behavior

A terminal panel monitors the status of active terminals. When a status changes out of view, whether or not the panel is open, neoplane calls `on_status`, which can send a notification. For a non-default branch, it also shows the first non-empty line after frontmatter when exactly one task file matches the checkout. A directory that no longer exists is listed without a git status. A step preparing a worktree shows its git status once the worktree exists.

A task panel lets you navigate tasks by status and by project. A task with subtasks is not listed itself; it only appears as the ancestor of its subtasks. Under the row of a task, without indentation, it lists the terminals in the task's worktree or task directory, or below either, including ended terminals that are still kept, on the same status lines as the terminal panel. A checkout linked to artifacts belongs to the tasks its links select instead of the task whose branch names it: a linked file selects the nearest task at or above it, and a linked folder every task inside it, so a link to an ordinary artifact selects its enclosing task if it has one. When the links select no task, the terminals of the checkout are listed nowhere. A checkout that is itself a task directory also lists its terminals under that task, whatever its links or branch select, and never twice under the same task. In a direct repository, whose checkout is the project directory itself, a first-level directory that holds a `.git` or no longer exists, such as a removed worktree, is a checkout of its own, so its terminals do not count for the root. Tasks that share a worktree each list its terminals. This includes the ancestor row of a task with subtasks, and the header row when the panel root is that task's directory. The `open` operation on such a line focuses the terminal. Each status heading shows, in parentheses, how many tasks that status lists under the panel root; filtering neither changes nor matches it.

In each status group, tasks are in [task order](#task-order), and a folder takes the place of its best task in that group; folders and tasks that tie are placed by name. This is not exactly the order auto mode follows, since status groups, folders, the preference for idle projects and scopes, and the tasks auto mode skips also play a part. When the panel opens, the order only uses priority and age. The rows move to the full order once the background check described below ends, and the cursor stays on its row.

The title of a listed task has the `NeoplaneEligibleTask` highlight when the step menu would offer at least one entry of `steps` with a `source` in the buffer of its winning source, such as `plan.md`. Unsourced steps, `task_commands` and resuming a step do not count, and neither does whether auto mode would run the step. When several checkouts match the source, the panel ignores the working directory, which the menu prefers; it takes the checkout holding the source or else, like the menu, the one with the most recently used file, or else the default checkout. The color is a hint: a step still checks its source when it runs, and its `command` function, which the panel does not call, can fail. The panel checks again in the background each time it refreshes: when a task file, the merge queue or a terminal changes, when you enter a file buffer, and every minute. Until a check finishes, the titles keep the colors of the last one, and the rows its eligible steps. A refresh during a check leads to another one after it, so both can be one check behind for a moment. A change that refreshes nothing, such as unsaved edits or a branch switch, shows after the next refresh. A step that cannot be checked, such as when the frontmatter of its source is malformed or `yq` fails, does not count, and a warning says why; the task is still colored and placed for another step, whatever their order. When the whole check fails, such as with an invalid entry in `steps`, a warning says why, no title is colored and the order only uses priority and age. The step menu leaves out a step whose source cannot be read or parsed without a warning. The highlight links to `DiagnosticOk` unless your color scheme or configuration defines it.

The terminal, task and auto panel windows only ever show their panel (`winfixbuf`): `:edit` and `:buffer` raise E1513 there. A file neoplane opens while a panel is focused goes to the last file window, or to a new split beside the panel when there is none. Actions that only ever use an existing file window, such as the `open` operation of the task and auto panels and `edit_file_under_cursor`, do nothing in that last case. When a panel is focused once `create_worktree_from_input` has created the worktree, focus moves to such a window before its callback runs, even if the callback opens nothing, so the callback can use `:edit`. The `on_success` callbacks of steps and of `merge` run in whichever window is focused; open a file from them with `require("neoplane.helpers.file_windows").show(path)`, which chooses the window the same way. A panel's filter popup sets `winfixbuf` too, and a file opened while it is focused goes to the same window; the popup stays open with its text and leaves insert mode, which resumes when you return to it. Closing, toggling off, or moving a panel to another tab closes its filter popup. Closing or toggling off a panel wipes its buffer, including from windows split by the user. Closing or toggling off a panel that is the only non-floating window of the only tabpage keeps the window, with an empty buffer and the panel window options reset.

### Interactive use

When working in an interactive manner, bindings let you send strings and prompts to relevant terminals or artifact files.

Most features of this plugin are not AI specific and can be used as a very configurable terminal manager. For example I use it to launch and restart dev servers.

### Block reasons

Tasks can have multiple block reasons. A `{reason}.blocked.md` file marks an active reason until a matching `{reason}.unblocked.md` exists beside `task.md`. The entire name before `.blocked.md` is the reason: `x.need-access.blocked.md` records `x.need-access`. Block markers record UTC `created` and `checked` timestamps, and unblock markers record `created`. Blocking the same reason again removes its unblock marker. The task panel exposes `block` and `unblock` operations for configurable keybindings; the prompt helpers `block_task` and `unblock_task` also select a task when none is supplied. Active blocks stop automatic steps and use the configured blocking status where applicable.

### Task operations of the panels

Task panel operations for configurable keybindings act on the row under the cursor, never on the current buffer. `block`, `unblock`, `cancel` (prompts for `cancellation.md`), `mergeable` (marks the task at the head of its own checkout and refuses while that checkout is in a rebase), `add_dependency` and `update_status` act on that row's task; all but `block` and `unblock` warn when the row is not a task. `create` and `delete` do nothing on a terminal row of the task panel. On other rows, `create` creates the task in the directory of the row, with the status of the row's status group, and prompts for a status on the root row and on rows of `ERROR:` groups. When the panel root is the artifacts directory itself (`.`), the root row and status heading rows belong to no project, so `create` warns and creates nothing there. Confirming deletion of a leaf task removes its directory recursively, including any ordinary artifacts it contains.

The auto panel's configurable keybindings take the `open`, `block`, `unblock`, `cancel`, `create`, `add_dependency`, `update_status` and `delete` operations of the task panel, which act the same way on the task of the row under the cursor, whether it is an upcoming step or a queued merge. Unlike the task panel, the auto panel also lists tasks that have subtasks; `delete` warns and deletes nothing for such a folder task. `open` opens that task's most recently used file, not necessarily the source of its step. On the `auto mode` line it selects the auto mode, on the `stalled term` line the stalled term policy and on the `max tasks` line it asks for the task limit; it does nothing on other rows. `create` does nothing on rows that are not tasks; the task panel can create a task in any folder. Four more operations are specific to the auto panel. `trigger` runs the upcoming step of the task under the cursor as `require("neoplane.terms.artifacts.auto").trigger_next()` runs the first one: in any mode, whatever tasks are active, asking the step's confirmation and counting its terminal as a manual one. It warns on a row that is not a task and reports `No auto task` for a task with no upcoming step, such as one only in the merge queue. If a sourced step has ambiguous checkouts, the trigger warns and does not launch it; an ambiguous unsourced step still raises an error. `auto_mode` calls `auto_trigger_next()` to select the auto mode, `stalled_term` calls `select_stalled_term()`, and `max_parallel_flows` calls `input_max_parallel_flows()`. None of the three depends on the row. A left click on the number of the `max tasks` line also asks for the limit, from Insert and Replace mode too, and a left click anywhere in the auto panel leaves those modes, unless `<LeftRelease>` is bound to an operation.

### Steps during merges

Writable steps (`fork = "fork"` or `fork = "required"`) are unavailable while any task in the project has a queued or running merge. Automatic steps wait until the merge queue clears, also while the auto mode is `off` and starts no merge. In every other mode, a merge starts when the queue allows it and no isolated step holds a reservation, before the new tasks that compete with it; a merge that already runs finishes whatever the mode becomes. Only one Neovim session at a time runs merges and step-level `auto` triggers: the first one that needs to, until it exits. Selecting a mode in another session does not make that session run merges. A session other than the one that runs merges does not check the queue, whatever its mode, so it shows every queued merge as plain `waiting`, without saying whether it is held, skipped or left to another machine. A merge whose task worktree holds a buffer with unsaved changes is skipped, and the notification names the buffers: no terminal is killed, no directory moves, no buffer closes and the configured `bdelete` is not called. Otherwise, a merge term starts hidden, after neoplane kills the task worktree's terminals, moves the working directories set inside it to its parent directory and wipes its buffers. It closes file buffers with the configured `bdelete` first; the windows of other buffers, such as a file explorer's, close with them. Starting the merge term leaves every other window, buffer and working directory as it was, including the focused window.

### Step records

Running a step from a markdown source file sets its `step` frontmatter entry to `{step}:{variant}`, or `{step}` for a step without variants, and its `time` entry to the current UTC timestamp (`2026-01-01T00:00:00Z`), replacing any previous values and creating the frontmatter if needed. A step that runs an agent also sets `agent` to the name of that agent, even when it is the default one, and `session` to the `title` the step has at launch, if any; an entry the run has no value for is removed.

`resume_current_file` reads these entries from the current buffer and resumes the session of the recorded agent, whatever the default agent, the title of the step or the status of the task are by now. `claude` and `pi` find it by the recorded title. `codex` and `fx` do not get the title when they start, so they resume their last session in the checkout, as `claude` and `pi` do for a run without a title. If several sessions of the agent ran there, that may not be the one of the step. `agy` cannot resume a step.

Other options, such as `env`, `exit_policy` and `alias`, come from the current configuration of the step, except that `alias` is left out when the step names another agent than the recorded one. `prompt`, `skill`, `provider`, `model` and `effort` are not applied on resume, whether they come from the step, its alias or the `command` of the agent. Neither are the `confirm` and `on_success` of the step itself, but callbacks in the alias or the `command` of the agent are. The `cmd` of an alias is ignored, so that it does not start a new session; one in the `command` of the agent still replaces the command line. A record without `agent`, written by an earlier version, is resumed with the agent and title the step has now.

### Scope of a new task

A new task that is not created from a task panel row first asks for its scope among the scopes of all projects, offering those of the current checkout first. A task folder of that checkout is offered as its scope, and a project itself as its `misc` scope.

When creating a task in an input term, press `<C-s>` to choose an existing scope or name a new one. The task creation skill creates a missing scope when it files the task. Submitting hides the input term. If you submit a blank text or dismiss the status picker, no task is created: the input stays hidden with its draft kept, and a warning says so. If creation cannot be confirmed, the input stays hidden, and [showing it again](#task-actions) lets you edit and retry. When `create_task(true)` uses a visual selection, it deletes that selection with the black-hole register only after creation is confirmed. If the lines it is on change before then, or its buffer is closed or is not modifiable, the selection is left alone and a warning is shown.

### Default agent

Call `require("neoplane").select_agent()` to choose the default agent with `vim.ui.select`. The choice is saved globally in `stdpath("state")/neoplane/default-agent` and applies to subsequent default agent launches, including after restarting Neovim. Explicit agent choices take precedence. If the saved agent is no longer configured, the first configured agent is used. Cancelling the picker keeps the previous choice; existing terminals are unchanged. The second line of the auto panel shows the stalled term policy. The first one shows the default agent in parentheses, after the current auto mode, as in `auto mode: off (claude)`, and follows a new choice while the panel is open, including one made in another Neovim instance; with no configured agent the parentheses are omitted. If the state directory cannot be created or watched, the line only updates when the panel redraws for another reason.

### Task creation skill

The current default agent runs `tasks.create_task_skill` (default `create-task-from-input`) without opening an agent terminal. Use Pi, Claude or Codex, with the skill installed and discoverable by that backend. The agent needs access to its model, the skill instructions and project context, and permission to write to `dirs.artifacts`. Neoplane keeps the default agent's configured environment and command wrappers; Codex without an external sandbox uses workspace-write with the artifacts root included. Other backends are refused rather than using another agent.

The skill receives the artifacts-root-relative destination on the first line, the selected status on the second, and the untrimmed draft on the remaining lines. A project-only destination means `misc`. Neoplane runs the skill in the destination project's checkout, or in an existing artifact directory of that project when there is no checkout. The stock skill expects the local task skill's artifacts layout and status configuration; use a compatible skill for a different layout. Neoplane passes the whole prefixed prompt as one argument without shell interpretation; a backend may rewrite it before the model sees it.

The skill owns naming, filing, and judging readiness and isolation. Success requires a zero exit and exactly one new task in the destination: a `task.md` exactly one child directory below it. `plan.md` and `<name>.task.md` do not count. Install a compatible version of the stock skills before using this confirmation rule; custom skills must follow it too. Neoplane shows the confirmed path with the skill's report, including any planning warning. The submitted status is not changed by Neoplane. Only one submission can run at a time per project and first-level scope in the same Neovim session, even when destinations are nested. A failed, refused or ambiguous run can leave partial artifacts; inspect them before retrying. Neoplane leaves those files untouched.

## Setup

`require("neoplane").setup(options)` merges `options` into the configuration. Other neoplane modules read it when they load, so call `setup` before requiring them; `neoplane.helpers.prompt` is safe to require while building the options. [`terminal`](#terminal-window) has defaults. You can also leave out `agents`, `templates`, `steps`, `task_commands`, `merge`, `prompts`, and the options described below as optional or with a default; state the others. This is a small configuration:

```lua
require("neoplane").setup({
	dirs = {
		projects = vim.fs.normalize("~/projects"),
		artifacts = vim.fs.normalize("~/artifacts"),
	},
	default_branches = { "main", "master" },
	rooter_patterns = { ".git" },
	open_files_do_not_replace_types = {},
	create = function(path)
		vim.cmd.edit(vim.fn.fnameescape(path))
	end,
	browser = vim.ui.open,
	notify = function(title, message)
		vim.notify(message, vim.log.levels.INFO, { title = title })
	end,
	on_status = function(item)
		vim.notify(string.format("%s in %s: %s", item.key, item.cwd, item.status))
	end,
	agents = { { name = "claude" } },
	middlewares = { "agents" },
	templates = { "agents", "make", "npm" },
	commands = { shell = {} },
	default_command = "shell",
	filter = { keybindings = { ["<C-n>"] = "next", ["<C-p>"] = "previous", ["<CR>"] = "accept" } },
	term_panel = { width = 40, keybindings = { ["<CR>"] = "focus", x = "kill", q = "close", h = "help" } },
	task_panel = { width = 40, keybindings = { ["<CR>"] = "open", c = "create", q = "close", h = "help" } },
	auto_panel = { width = 40, keybindings = { ["<CR>"] = "open", t = "trigger", q = "close", h = "help" } },
	git_status_icons = {
		ahead = "⇡",
		behind = "⇣",
		diverged = "⇕",
		conflicted = "=",
		stashed = "$",
		deleted = "✘",
		renamed = "»",
		modified = "!",
		staged = "+",
		untracked = "?",
	},
	tasks = {
		create_task_skill = "create-task-from-input",
		default_status = "ready",
		status = {
			{ name = "ready" },
			{ name = "done", files = { "merged.txt" } },
		},
	},
})
```

Some features rely on events that you connect yourself:

```lua
local group = vim.api.nvim_create_augroup("neoplane-user", { clear = true })
vim.api.nvim_create_autocmd("BufEnter", {
	group = group,
	nested = true,
	callback = function()
		require("neoplane.rooter").on_buf_enter()
	end,
})
vim.api.nvim_create_autocmd("WinEnter", {
	group = group,
	callback = function()
		require("neoplane.helpers.win_history").on_win_enter()
	end,
})
require("neoplane.terms.artifacts.auto").start()
```

- `rooter.on_buf_enter()` changes the working directory to the root of the entered file, see `rooter_patterns` below. It calls `on_zone` when the zone changes.
- `win_history.on_win_enter()` records the visited windows, which decides which file window is the last one.
- `auto.start()` starts watching tasks and enables the step-level `auto` triggers. Until it is called, these triggers never fire. In the default `off` mode, startup discovery reads tasks, checkouts and the merge queue asynchronously. It can fire ready presence triggers but does not start merges or advance tasks. The lock-owning session alone can dispatch those triggers or update the merge queue; lock acquisition and the final ownership checks still use small synchronous reads.

Reading and writing frontmatter uses the `lyaml` Lua module when it is installed, or else the `yq` command. The project pickers and `toggle_index_file` need [snacks.nvim](https://github.com/folke/snacks.nvim), and the `{hunk}` placeholder needs [gitsigns.nvim](https://github.com/lewis6991/gitsigns.nvim).

### General options

| Option | Meaning |
| --- | --- |
| `dirs.projects`, `dirs.artifacts` | The projects directory and the shared artifact repo. |
| `default_branches` | Names of default branches, by preference. |
| `rooter_patterns` | Names that mark the root of a project, such as `.git`, by preference: the root of a file is the closest parent holding the first name that any parent holds. |
| `create(path)` | Opens `path` in the current window, whether or not the file exists. Call it as `require("neoplane.config").create(path)` to open a file the same way. |
| `bdelete(bufnr)` | Closes a file buffer. Optional: the buffer is force-deleted without it. |
| `browser(url)` | Opens a URL chosen in the terminal panel or with `browse()`. |
| `detect_urls` | Optional. When true, collects the URLs that terminals print, so the terminal panel and `browse()` list them. |
| `open_files_do_not_replace_types` | Filetypes of windows that are never used to show another file. |
| `min_runtime` | How many milliseconds a job must run before `exit_policy = "restart"` restarts it; default `0`. |
| `notify(title, message)` | Shows a notification that a terminal program sends with OSC 777. |
| `on_status(item)` | Called when the status of a terminal changes out of view. `item` has `key`, `cwd`, `title`, `status` and `changed`, which is true until the terminal is seen. The status is `idle`, `working`, `blocked`, `success`, `failure` or `killed`. |
| `on_working_change(working)` | Optional. Called when the first terminal starts working, and when the last one stops. |
| `on_lock()` | Optional. Called once on the main loop for each new acquisition of the shared auto lock, including in off mode if a conditional automatic command takes the lock with no tasks queued. Already owning the lock does not count. Delivery waits until a term can be started and is skipped if Neovim starts exiting or no longer holds that acquisition. The return value is ignored; a synchronous error is reported without retrying or stopping automation. The callback inherits the auto lock's PID and stale-file rules; it is not a separate process-wide singleton. |
| `on_zone(zone)` | Optional. Called with the directory of the new zone: the checkout an artifact file belongs to, or else the root of the file, or its directory when it has no root. It can set a theme for each project. |

To keep the computer awake while agents work, on macOS and WSL, use `require("neoplane.helpers.inhibit_sleep").set` as `on_working_change`; elsewhere it does nothing:

```lua
on_working_change = function(working)
	require("neoplane.helpers.inhibit_sleep").set(working)
end
```

For task creation, install a compatible skill for your default backend; see [Task creation skill](#task-creation-skill). `max_parallel_flows` is only needed for the `project`, `scope` and `max` modes of auto mode, and `max_parallel_auto_steps` has a default; both are described in [Auto mode](#auto-mode).

### Terminal window

`terminal` places the window that shows the terminals. Each field has a default, so state only those you change:

```lua
terminal = {
	layout = "split",
	split = { side = "right", size = 80 },
}
```

| Field | Meaning |
| --- | --- |
| `layout` | `"float"` (default) or `"split"`. |
| `split.side` | `"bottom"` (default), `"top"`, `"left"` or `"right"`. |
| `split.size` | Height of a `"bottom"` or `"top"` split, width of a `"left"` or `"right"` one; default a third of the editor. A function receives `"height"` or `"width"`. |
| `float.width`, `float.height` | Size of the float; by default at most 80 columns, and the full height. |
| `float.row`, `float.col` | Position of the float in the editor; by default against the right edge. A function receives the `{ width, height }` of the float. |
| `float.border` | Border as in `nvim_open_win()`; by default a line on the left. |

`split.size` and the fields of `float` are values, or functions evaluated each time the window opens. To switch layouts while Neovim runs, see [docs.md](docs.md#switching-terminal-layouts).

## Commands and agents

### Commands

`commands` maps names to terminal commands. The name is the `key` used to find the terminal.

```lua
commands = {
	shell = { exit_policy = "keep_on_error" },
	["home shell"] = { cwd = vim.env.HOME },
	["git push"] = { cmd = "git push" },
	["projects agent"] = { agent = "claude", tag = "agent", cwd = vim.fs.normalize("~/projects") },
	repl = function()
		return ({ lua = "lua", javascript = "node" })[vim.bo.filetype]
	end,
}
```

| Field | Meaning |
| --- | --- |
| `cmd` | A shell command line, or a list of arguments that are escaped for you. The default is the shell itself. |
| `cwd` | Working directory; defaults to the current one. |
| `env` | Environment variables. |
| `tag` | Group of the terminal; defaults to its name. The `agent` tag marks agents. |
| `agent` | Agent to run, with `tag = "agent"`. |
| `confirm` | When true, asks before starting. |
| `exit_policy` | What happens when the job ends, see below. |

A command can also be a string, used as `cmd`, or a function evaluated each time commands are looked up. The function returns a table, a string, or nil to leave the command out. `cmd` and `env` can use the [placeholders](#sending-text) of `put`, such as `{artifacts}`. `default_command` names the command that `toggle_or_default` starts.

| `exit_policy` | When the job ends |
| --- | --- |
| `keep` (default) | The terminal stays. |
| `keep_on_error` (default of agents) | The terminal closes on success and stays on failure. |
| `close` | The terminal closes. |
| `restart` | A failed job that ran for at least `min_runtime` starts again. Otherwise the terminal stays. |

### Agents

`agents` lists the agents you use, the first one being the initial default. The built-in ones are `agy`, `claude`, `codex`, `fx` and `pi`.

```lua
agents = {
	{
		name = "claude",
		command = { env = { NOTES_DIR = "{artifacts}" } },
		alias = {
			deep = { model = "opus", effort = "high" },
			fast = { model = "haiku", effort = "low" },
		},
	},
	{ name = "pi", alias = { fast = { provider = "openai-codex", model = "gpt-6-luna" } } },
}
```

`command` holds fields added to every launch of the agent: `env`, `exit_policy`, `cmd`, which replaces the command line neoplane builds, the launch options below, or any field that one of your [middlewares](#middlewares) reads. `cwd`, `tag` and `confirm` have no effect there; set them on a [command](#commands). `alias` maps names to launch options (`provider`, `model`, `effort`, or any other field). A field of the command or step being launched takes precedence over the alias, and the alias over `command`; a table such as `env` is replaced, not merged. The `agents` template offers each alias as `<agent>:<alias>`. `require("neoplane.agent_selection").default()` returns the name of the current default agent.

Agents only run when `"agents"` is in `middlewares`, which turns these fields into the command line of the agent.

### Templates

`templates` lists the providers that add commands for the current project:

| Template | Commands |
| --- | --- |
| `agents` | Each configured agent found on `PATH`: `<agent>`, `<agent>:<alias>`, and `<agent>:resume` except for `agy`. |
| `make` | `make <target>` for the closest `Makefile` in the directory or its parents. |
| `mise` | `mise <task>` for the closest mise configuration. |
| `npm` | The scripts of a `package.json` and of the packages up to two directories below it, plus `install`, with npm, pnpm, yarn or bun. The file is searched up to two directories above, or else below. The closest one with a `packageManager` field or a lockfile beside it wins, so a package of a monorepo leads to its root; when there is none, the closest one is used with npm. |
| `scripts` | `scripts/<path>` for each executable file under `scripts/`. |

Any other name `foo` loads your own provider from `lua/neoplane/templates/foo.lua` on the runtimepath. A provider is a function that returns a list of commands, or returns nothing and calls `callback` once with the list, or with nil when it has none. Each entry is a command as above, with a `name` and a `cmd`, an `agent` or `tag = "agent"`. `opts` has `cwd`, `file`, `filetype`, `agents` and `steps`.

```lua
local executable = require("neoplane.helpers.term_templates").executable

return function(opts, callback)
	executable("just", function(installed)
		if not installed then
			return callback(nil)
		end
		callback({ { name = "just", cmd = { "just" }, cwd = opts.cwd, exit_policy = "keep" } })
	end)
end
```

`executable(command, callback)` checks for a program without blocking.

### Middlewares

`middlewares` lists functions that each launch goes through, in order, before its job starts. `"agents"` is built in; any other name `foo` loads `lua/neoplane/middlewares/foo.lua` from the runtimepath. A middleware receives the item to launch, with `cmd`, `cwd`, `env`, `tag`, `agent` and any extra field of its command, agent or alias. It returns the item, or returns nothing and later calls `callback(item)`, or `callback(nil, message)` to give up with an error.

A merge or a `tag = "rebase"` step has a `workflow` instead of a `cmd`, and a `cmd` or `env` that a middleware sets on it has no effect. The agent that [resolves its conflicts](#conflicts) goes through the middlewares on its own, with `agent`, `cmd` and `env` but no `tag`.

For [task creation](#task-creation-skill), the headless adapter builds `cmd` itself. Neoplane skips the interactive `"agents"` middleware but still runs configured wrappers; they must keep `cmd` as an argument list. The wrapper must permit writes to the filing destination (`item.artifact_dir`), which can be outside `cwd` and may not exist yet. `item.artifacts_dir` is the configured artifacts root; granting writes there also lets the skill create a missing scope.

This wrapper makes `cwd`, the artifacts and the agent's writable directories writable for commands that set `sandbox = "bwrap"`:

```lua
return function(item)
	if item.sandbox ~= "bwrap" then
		return item
	end
	local cmd = { "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc" }
	local writable = { item.cwd }
	local artifacts = item.artifacts_dir
	if artifacts then
		table.insert(writable, artifacts)
	end
	for _, dir in ipairs(vim.list_extend(writable, item.writable_dirs or {})) do
		vim.list_extend(cmd, { "--bind-try", vim.fs.abspath(dir), vim.fs.abspath(dir) })
	end
	local inner = item.cmd or vim.o.shell
	vim.list_extend(cmd, type(inner) == "table" and inner or { vim.o.shell, vim.o.shellcmdflag, inner })
	item.cmd = cmd
	return item
end
```

For interactive launches, put it after `"agents"`, which sets `cmd` and `writable_dirs`.

`sandbox` is also read by the `agents` middleware: when it is set, `claude` and `codex` start with their own permission prompts and sandbox disabled, and `agy` with its permission prompts disabled. Only set it together with a middleware that isolates them.

For a middleware that injects credentials with [varlock](https://varlock.dev), `require("neoplane.proxy_schema").ensure(source, target)` writes to `target` a copy of the schema `source` and returns `target`. In the copy, a sensitive key whose decorator line has no `@proxy` gets `@proxy=passthrough`, or a route to `opencode.ai` for `OPENCODE_API_KEY`.

## Steps

`steps` and `task_commands` are lists of entries such as this one:

```lua
steps = {
	{
		name = "implementation",
		source = { "task.md", "plan.md" },
		target = { "implementation.md", "merged.txt" },
		fork = "fork",
		status = { "ready", "active" },
		variants = { "claude", "codex" },
		command = {
			tag = "agent",
			agent = "{variant}",
			title = "{name}",
			skill = "{step}",
			prompt = "@{source}",
		},
	},
}
```

| Field | Meaning |
| --- | --- |
| `name` | Name of the step, unique across both lists. |
| `source` | Artifact file the step starts from, or an ordered list of files. For lifecycle steps, only the last existing file is considered; it must pass the source gate. With no `source`, a lifecycle step can be offered on other artifacts of its directory task. Manual task commands match the configured filename, or its `.<source>` suffix if there is no target, without requiring approval. Presence triggers for task commands look only in task directories and match configured source filenames exactly. |
| `target` | File the step creates, or a list of them. The step is not offered while any of them exists. |
| `fork` | `"fork"` runs in the worktree of the task, created when needed. `"required"` does too, but is only offered once that worktree exists. The default is the checkout of the default branch, which `fork: false` in the frontmatter of a task also selects for its `"fork"` steps. |
| `status` | Statuses in which the step is offered, see above. Resuming ignores them. |
| `variants` | Names offered as separate entries, usually agents. |
| `command` | What to run, see below. Without it, only `on_success` is called. |
| `auto` | Starts the step by itself when its source is eligible, all the files in this list exist, and none of its targets do. An empty list only needs the source. Tasks with an active block reason are left out. |
| `on_success(vars, output)` | Called when the job exits with code 0. |

`command` is a shell command line, a table with the fields of a [command](#commands), or a function returning either. In a table, `tag` selects special commands, which take no `cmd`:

- `tag = "agent"` runs `agent`, or the default agent, with these optional fields: `prompt`; `skill`, the skill to invoke before the prompt, written in the syntax of the agent; `title`, the name of the session, which is [recorded](#step-records) and by which `claude` and `pi` find it when the step is resumed; and `alias`, `provider`, `model` and `effort`.
- `tag = "open"` opens a file of the checkout, the one `get_project_file` returns (see [Files and windows](#files-and-windows)), or else a new `README.md`.
- `tag = "rebase"` rebases the task worktree onto the local branch named by `onto`. It requires `fork = "required"`. The default agent [resolves conflicts](#conflicts), and the output term stays after the end unless `exit_policy` says otherwise.

Strings anywhere in `command` can use these placeholders, and a function in place of any value receives them as a table, except `branch`. `{target}` raises an error in a step without targets, `{branch}` on a detached HEAD outside the rebase of a branch, and `{source_branch}` when none of `default_branches` is a local branch; the error keeps the whole step menu from opening. Any other placeholder without a value is left as it is.

During startup discovery, the first resolution of `vars.source_branch` inside a command function uses a snapshot taken before the function runs. An explicit `{source_branch}` in its return value is resolved again after it returns. Manual commands retain their live lookup behavior.

| Placeholder | Value |
| --- | --- |
| `{source}`, `{target}` | Quoted path of the source, and of the first target. |
| `{step}`, `{variant}` | Name of the step, and the chosen variant. |
| `{name}` | Name of the terminal: step, variant and task. |
| `{message}` | Commit message of the enclosing task on its own branch; absent otherwise. |
| `{branch}` | Branch of the checkout the step is started from, or the one being rebased there. |
| `{source_branch}` | Default branch of the repository. |

`on_success` receives the same table, with the directory of the job as `vars.cwd`. For a terminal, `output.lines(count)` returns the last lines of its output and `output.last_line()` the last one; `output` is nil when the step runs no terminal. This entry asks before rebasing and reports the result:

```lua
{
	name = "rebase",
	fork = "required",
	command = { tag = "rebase", onto = "{source_branch}", confirm = true },
	on_success = function(vars, output)
		vim.notify(vars.cwd .. ": " .. (output.last_line() or ""))
	end,
}
```

These functions help in `on_success`:

| Function | Effect |
| --- | --- |
| `require("neoplane.helpers.confirm")(prompt, callback)` | Asks a yes/no question and calls `callback(confirmed)` once: the first answer wins, and closing the input window unanswered counts as no. |
| `require("neoplane.terms.artifacts.paths").current_branch(cwd)` | Returns the branch checked out in `cwd`, or the one being rebased while a rebase has HEAD detached there. Returns nil for any other detached HEAD, including while an apply-backend rebase runs without having stopped, and outside a repository. |
| `require("neoplane.helpers.project_file").get_diff_file(cwd, base)` | Returns the first readable file that differs from the branch `base`, or nil. |
| `require("neoplane.helpers.file_windows").open(path)` | Opens `path` in the last file window and focuses it. Returns false when there is no such window, unlike `show`, which makes one. |
| `require("neoplane.git").remove_worktree(path, on_success, force)` | Removes a worktree, its terminals and its buffers without asking. `force` also discards uncommitted changes. |
| `require("neoplane.git").remove_clean_worktree(path, on_success)` | Removes a linked worktree without asking. `path` can be a file or directory in the worktree, or a file in the artifacts directory with exactly one associated non-default checkout. Calls `on_success(worktree_path)` only after removal. |

`remove_clean_worktree` leaves main, locked and default-branch checkouts alone. It does not vacate an initially ineligible worktree: a pending merge, rebase, cherry-pick, revert, bisect or `git am`, unsaved edits, uncommitted changes (including non-ignored untracked files), commits absent from the local default branch, a populated submodule, or index flags that can hide edits all prevent removal. Artifact lookup accepts either spelling of a symlinked artifacts directory. Worktree aliases count both when checking unsaved buffers and when vacating buffers, working directories and terminals. Ignored files do not prevent removal and are deleted with the worktree.

Before invoking Git, the function checks eligibility again. It keeps a worktree that still has a buffer, a Neovim working directory, or a non-artifact terminal that is not shutting down. A late hold does not undo terminal kills, buffer closures, or working-directory changes already made. Safe removal wipes clean buffers without force, without calling `config.bdelete`, and without firing autocommands during those wipes. Directory-change events still run.

### Running steps

In an artifact file, `require("neoplane.terms.artifacts.commands").select_for_current_file()` opens the step menu. It hides unavailable steps and explains the refusal if the selected source becomes unavailable before launch; it does not redirect the run to another file. From a `task.md`, the menu also offers the executable files beside it, and in any executable file, that file. `require("neoplane.terms.artifacts.auto").trigger_next()` runs the first step auto mode would run, in any mode, and `auto_trigger_next()` selects the mode.

Before handing off a gated Markdown run, Neoplane saves the whole [step record](#step-records) at once, leaving approval in place. The marker records an attempt, not success: once saved it blocks all new gated runs from that source, across Neovim sessions, even if that attempt fails or approval is toggled. To allow another attempt, remove the `step` key and save the still-approved source. Unsourced steps are recorded too, so their saved markers also block later gated runs from the same artifact. `resume_current_file()` resumes the recorded agent step without applying the new-run gate. Manual starts and auto-mode advancement do not acquire the presence/merge lock; truly simultaneous claims across different sessions on these routes can race.

## Tasks

`tasks` selects the task creation skill and describes the statuses and how they follow from artifact files:

```lua
tasks = {
	create_task_skill = "create-task-from-input",
	default_status = "ready",
	default_mode = "present",
	forked = "active",
	blocking = { status = "blocked", unblock = { "done" } },
	status = {
		{ name = "later", modes = { "future" } },
		{ name = "ready", modes = { "present" } },
		{ name = "active", modes = { "present" } },
		{ name = "review", files = { "implementation.md" }, modes = { "present" } },
		{ name = "blocked", modes = { "present" } },
		{ name = "done", files = { "merged.txt" }, modes = { "past" } },
	},
}
```

| Option | Meaning |
| --- | --- |
| `create_task_skill` | Skill to run for a new task. Defaults to `create-task-from-input`. |
| `status` | Statuses in order. List every status in which a task is still worked on before `review`: the `discount` [stalled term policy](#auto-mode) treats `review` and every status after it as one in which the task cannot be worked on. `files`, optional, lists files that give the status to a task when one of them exists. `modes`, optional, lists the task panel modes that show the status; a mode named `all` shows every status. |
| `default_status` | Status of a task whose frontmatter has none. |
| `default_mode` | Optional. Mode the task panel opens in at first; without it, the first mode in alphabetical order, `all` included. |
| `forked` | Optional. Status given to a task whose worktree exists. |
| `blocking.status`, `blocking.unblock` | Optional. Status shown for a blocked task, and the statuses a dependency must have to stop blocking. |

A task has the status of its `status` frontmatter field, unless `files` or `forked` gives it one that comes later in the list. A blocked task shows `blocking.status` when its own status comes before that one.

### Task actions

In an artifact buffer, task actions use the nearest enclosing `task.md`, if there is one. In a project file, they use the only task file that matches its checkout.

| Function | Effect |
| --- | --- |
| `require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true))` | Creates a task after asking for its scope, text and status. In visual mode, the selection is the text. `true` also deletes it from its buffer once the task is created, without filling a register. If the lines it is on have changed by then, or its buffer was closed or is not modifiable, the task is still created, nothing is deleted and a warning is shown. If creation cannot be confirmed, the text stays in place. |
| `require("neoplane.harness").focus_last_created_artifact()` | Opens the last task whose creation was confirmed in this session. |
| `require("neoplane.helpers.frontmatter").update_status()` | Selects the status written to the current artifact’s enclosing task, or the unique task of the current checkout. `REMOVE` deletes the field. |
| `require("neoplane.helpers.frontmatter").add_dependency()` | Selects a dependency to add to the same task that `update_status` would edit. References that do not resolve to a task, including references to former flat files, are ignored. |
| `require("neoplane.helpers.prompt").create_artifact_file("cancellation.md")` | Asks for a text and saves it under that name in the artifact directory of the current checkout. `cancellation.md` cancels the task when a status lists it in `files`. |
| `require("neoplane.helpers.prompt").mark_mergeable()` | After confirmation, puts the task of the current checkout in the merge queue at its current commit. If there is no task or the checkout is in a rebase, it notifies an error and writes nothing. A task already mergeable at that commit is only put back when this Neovim session skipped its merge. |
| `require("neoplane.prompts").run(require("neoplane.helpers.prompt").block_task(), "Block")` | Selects any task and asks for a block reason, named after its first line. |
| `require("neoplane.prompts").run(require("neoplane.helpers.prompt").unblock_task(), "Unblock")` | Selects any task and one of its block reasons, then asks for the text of the unblock marker. |

These texts are typed in an input term, a terminal-like window holding a markdown buffer. Its winbar starts with its instance count, the number used to address it with count-based mappings. `<C-CR>` or `:w` submits it and `<C-c>` cancels it. Submitting hides it. A deferred submission, such as creating a task, keeps its input term and locks editing until it completes. While locked, its winbar and term listing show `◌`. On success the term goes away; on failure it keeps the draft and unlocks editing for retry. A submission that is not deferred, such as a block or unblock reason, discards its input term. In normal mode, `q` hides it, keeping the text. While an input term is kept and hidden, it is listed like a [terminal](#terminals), so `toggle({ cwd = require("neoplane.terms.get_query_fn").any })` shows it again as long as it is the last one used. When creating a task, its directory is a checkout of the project the task is filed in, wherever you create it from: that of the first of `default_branches` that has one, else the project directory when it is itself a checkout, else `$HOME`. A branch without a checkout does not count, and choosing another scope keeps the directory. It is the checkout when saving an artifact file, and the directory of the task when blocking or unblocking one. An input term that your own code opens with `require("neoplane.terms").input(opts)` and no `opts.cwd` gets the checkout of the artifact file it is opened from, else the working directory of the current window. Removing or merging a worktree also discards the input terms whose directory is inside it, with their drafts.

### Merge queue

The merge queue merges the tasks marked mergeable, in every auto mode except `off`. `merge` is optional. Its former `cmd` field was removed and has no effect.

```lua
merge = {
	max_parallel = 4,
	poll_interval = 30000,
	on_success = function(vars)
		vim.notify("Merged " .. vars.branch)
	end,
}
```

A merge runs these steps, showing their output in a hidden term:

1. In the task worktree, it rebases the task onto the current commit of the merge target. Only the commit the task was marked mergeable at is merged; a task that moved since is not.
2. It turns the task into one commit with the task message, running the commit hooks in the task worktree. A task without changes left makes no commit.
3. It fast-forwards the merge target and its worktree. This needs the worktree to be still clean, on the target branch and at the commit of step 1, without an untracked or ignored file where the task adds one. Git cannot switch, commit or stage there meanwhile.
4. It writes the hash of the merge target to `merged.txt`.
5. It removes the task worktree, then the local and remote branches of the task, without prompting. The remote branch is the one with the name of the task branch, on the remote that the task branch tracks or else on `origin`. It stays when it has commits that the task branch never had, or when the merge target tracks it. A branch with another name that the task branch tracks always stays. A notification names each remote branch kept because of its name or because the merge target tracks it.

   Git refuses to remove a worktree with initialised submodules, so neoplane checks it and then forces the removal. The worktree and its submodules must have no change and no untracked file. Every commit in a branch, HEAD, stash or reflog of a submodule, even one no longer checked out, must be in a remote-tracking branch of that submodule. Otherwise the worktree and the branches stay, and the warning says why. A commit that only a tag holds is not checked, and is deleted with the worktree. Ignored files are deleted without notice, as in any worktree. The check does not contact the remotes, so it trusts what the submodule last fetched or pushed.

`on_success(vars, output)` is then called once. `vars` holds `target_branch`, `branch`, `message` and `cwd`.

A failure in steps 1 to 3 leaves the merge target as it was, except for files that others changed meanwhile or that Git cannot write back or compare, which the error names. It skips the merge until the task is marked mergeable again. The term stays, and so does the progress in the task worktree: a stopped rebase, or the staged changes when a hook rejects the commit. Finish there by hand, then mark the new commit mergeable. When the merge target moved a submodule that the task worktree has initialised, the rebase leaves that worktree dirty, which skips the merge: run `git submodule update` there, then mark the task mergeable again.

When the merge target removed a submodule that the task worktree has initialised, the directory of that submodule stays there as untracked, which skips the merge too, and `git submodule update` leaves it. First save what you want to keep from the directory: push the commits, and copy the uncommitted changes and the untracked and ignored files, which are deleted with it. Commits and stashes left in the submodule stay in the Git directory of the task worktree, where step 5 checks them. If `.git` in the directory is itself a directory, they are in it instead and are deleted with it, so save the stashes too. Then delete the directory and mark the task mergeable again.

If `merged.txt` cannot be written in step 4, the error gives the hash: the target already has the task, but the task counts as skipped and nothing is removed. Write that hash to `merged.txt` in the task directory, then remove the worktree and branches by hand.

A failure in step 5 is a warning that says what is left; the task is merged and its term stays.

Killing the term, or deleting its buffer, stops the running rebase, agent or commit and skips the merge. It does not interrupt steps 3 to 5. Quitting Neovim interrupts any step but 3 and 4, which it waits for, up to 10 seconds. No merge or automatic step starts meanwhile. A quit that ends within the 10 seconds leaves nothing to repair.

A quit that runs past the 10 seconds, or a kill or crash of Neovim during step 3, can leave the target half updated and locked. To repair it, first wait until no Git process is still running in the target, since the one updating its files outlives Neovim. Then remove `index.lock` and `index.neoplane-*` from its Git directory. Save your own uncommitted changes to tracked files there, then run `git reset --hard`, which discards them. If it reports another lock file, such as `HEAD.lock`, remove that file and run `git reset --hard` again, until it succeeds. A file of your own may already have been where the task adds one. Do not delete such a file if it differs from what `git show <task branch>:<file>` prints: move it out of the target, as the task does not merge while it is there. Then delete the other files the task added that `git status --ignored --untracked-files=all` still lists, as untracked or ignored. If the task moved a submodule, also run `git submodule update` in the target.

A quit that runs past the 10 seconds, or a kill or crash of Neovim during step 3 or 4, can also leave the target with the task but `merged.txt` unwritten. After any of them, repair the target if needed, then mark the task mergeable again. If the target already has the task, this writes the hash of the target to `merged.txt` and runs step 5. Otherwise the task is merged as usual.

#### Conflicts

When a rebase stops at conflicts, the default agent resolves them without a user, with the launch options, `env` and middlewares of its configuration. Only `claude`, `codex` and `pi` can, and only without a `cmd` of their own. Before the rebase continues, neoplane checks that every conflict is staged as resolved, without the closing `>>>>>>>` marker of that conflict in the staged file. It does not look for other leftovers, such as a lone `=======`. When the agent fails, leaves conflicts or cannot resolve them, the rebase stays as it is in the task worktree.

#### Scheduling

`max_parallel` limits the merges running at once (default `4`), with at most one per target branch of each project. A merge is held while its task worktree or the target worktree is in a rebase or has uncommitted changes. An apply-backend rebase can also hold a merge into a target that no worktree has checked out before Git records the rebasing branch. At startup, the queue looks for a rebase start in the latest HEAD reflog entry of detached worktrees. An interrupted startup or a fast-forward rebase from detached HEAD can leave that entry in place after Git exits, so the merge can remain held while the target stays absent. Disabled reflogs or custom reflog actions can hide the startup. A held merge stays queued, and the queue is checked again every `poll_interval` milliseconds (default `30000`).

## Terminals

A launch that needs preparation is listed under the intended checkout after any confirmation, even if that directory is still being created. Foreground launches normally open a blank term; background launches and sourced lifecycle steps prepare hidden. Use the instance count to show or hide a preparing term. If its blank view is open at handoff, the job takes it over without changing the focused window or switching modes. Closing its window only hides it; killing the term or deleting its blank buffer cancels the launch.

Term listings show `◌` during preparation or completion work, including merge and rebase workflows and completion callbacks. `●` still marks interactive job activity. The glyph does not change the term's status or whether Neoplane counts it as working.

The functions of `require("neoplane.terms")` take a query, a table that selects terminals:

| Field | Selects |
| --- | --- |
| `key` | Terminals of the command with that name. |
| `type` | With the value `input`, the input terms, which have no `key`. |
| `instance_count` | The terminal with this number. If the call starts a terminal, this is its requested number. |
| `tag` | Terminals with that tag, such as `agent`. |
| `cwd` | Terminals running in that directory, its parents or its subdirectories; for `$HOME`, only those in it or its parents. The default is the current directory, the checkout of the current artifact file and `$HOME`. `require("neoplane.terms.get_query_fn").any` selects every directory. |
| `prompt` | Asks which one to use with `vim.ui.select`, under this title. It lists the terminals, or the commands when there is none. |

Without `prompt`, the last used match is chosen; when there is none, a matching command is started. When no command matches either, a query with a `key` but no `cmd` opens a shell under that key, so a misspelled `key` does too; without a `key`, it raises an error. A `cmd` in the query runs a command that is not configured, with its own `key` and `display_name`:

```lua
local terms = require("neoplane.terms")
terms.focus({ key = "shell" })
terms.focus({ tag = "agent" })
terms.toggle({ prompt = "Select terminal", cwd = require("neoplane.terms.get_query_fn").any })
terms.focus({ key = "word count", display_name = "word count", cmd = "wc README.md" })
```

Each terminal has a number, shown after its name. A count typed before a mapping normally supplies that number, overriding `query.instance_count`. `prepare(query, { ignore_count = true })` ignores the keyboard count and uses the query's number if one is given.

| Function | Effect |
| --- | --- |
| `focus(query)` | Shows a terminal. |
| `toggle(query)` | Shows a terminal, or hides it when it is shown. |
| `start(query)` | Starts a new terminal even when one matches. A count is the number to give it. |
| `prepare(query, opts?)` | Reuses a matching terminal without showing or restarting it, or starts one in the background. For automatic callers, `{ ignore_count = true }` ignores the keyboard count and still honors an explicit `query.instance_count`. |
| `restart(query)` | Stops and starts again the job of a terminal. When none matches, it starts and shows one, as `focus` does. |
| `run_or_raise(true)` | Selects among running terminals and the commands available here. With `false`, it only lists commands. |
| `toggle_or_default()` | Toggles the last used terminal, or starts `default_command` when there is none. |
| `toggle_unseen_or_latest(query)` | Shows the terminal whose status changed out of view the longest ago, or toggles the last used one. |
| `put(query, text, options)` | Sends text, see below. |
| `toggle_panel(query)`, `raise_panel()` | Toggles the terminal panel for the matching terminals; opens or focuses it with its last query. |
| `browse()` | Lists the URLs printed by terminals in every directory with `vim.ui.select`, each after its terminal and directory, and opens the chosen one with `browser`. Each terminal’s URLs appear in the order collected. URLs are collected only when `detect_urls` is true. If there are no URLs, sends an informational notification instead. |
| `has_changed()`, `has_working()` | Whether a terminal has an unseen status change, and whether one is working. |

The last two suit a status line. This function works as a component without loading neoplane:

```lua
local function terminal_status()
	local terms = package.loaded["neoplane.terms"]
	if not terms then
		return ""
	end
	return (terms.has_changed() and "*" or "") .. (terms.has_working() and "●" or "")
end
```

Terminal number 1 is not a terminal but the artifacts of the current checkout, with the key `artifact`. `toggle({ key = "artifact" })` switches between the project and its artifacts: from a project file to the last used artifact file of the checkout, and back.

### Sending text

`put(query, text, options)` pastes `text` in a terminal without submitting it, and shows the terminal. If the paste launches a new term, it is delivered when the job starts, even if you hide the blank term first. Sends to a term that is already preparing are discarded. With `{ new = true }` as `options`, it starts a new terminal. The placeholders of `text` describe the current file and cursor, or, outside a file, the last ones in the same working directory. From an input term, a query without a count or a `prompt` that matches agents or any terminal sends the text to that input term, at its cursor, whatever its directory. A `cwd` in the query must still match, and `{ new = true }` still starts a new terminal:

```lua
local terms = require("neoplane.terms")
terms.put({ tag = "agent" }, "{position}")
terms.put({ tag = "agent" }, "{selection_span}\n{selection_contents}", { new = true })
```

| Placeholder | Value |
| --- | --- |
| `{path}`, `{line}`, `{position}` | The file, with its line, with its line and column. |
| `{selection_span}`, `{selection_contents}` | Position and text of the visual selection, or of the last one. A blockwise selection extended with `$` holds every line to its end, and its span runs from the left column of the block on the first line to the last character of the last line. Under textlock in an expression mapping, the last selection uses the continuous range between the saved Visual marks. |
| `{hunk}` | The Git hunk under the cursor, or the next one. |
| `{next_diagnostic}`, `{file_diagnostic}`, `{project_diagnostic}` | The next diagnostic from the cursor, those of the file, and those of the files under the working directory; each with its position, message and text. |
| `{artifacts}` | Artifact directory of the checkout. |
| `{nvim_messages}` | The last line of `:messages`. |
| `{filename}`, `{directory}`, `{extension}`, `{filetype}`, `{row}`, `{column}` | Parts of the path, and the cursor. |

Paths and positions are written as references for agents and input terms (`@lua/init.lua:L3`), and as `lua/init.lua:3` for other terminals.

`{path}`, `{line}` and `{position}` name the file that is current when `put` is called, even if choosing the terminal moves to another buffer. The path starts at the root of the file's checkout when the terminal's directory is in that same checkout, including a subdirectory of it. Otherwise it is absolute, with the home directory written `~`: between two worktrees of a project, between repositories, and for a file or directory outside Git. An artifact file is named where it is stored, not in the checkout linked to it. The other placeholders and functions passed as `text` take the path relative to Neovim's working directory, or from `~` for an artifact file.

The artifact term has no directory and is an exception. It takes the file and cursor from the buffer that is active when the text is inserted, not when `put` is called. For a file of a project, `{path}`, `{line}`, `{position}`, `{hunk}`, `{directory}` and the `ctx.path` of a `text` function are relative to the root of that project, as `rooter_patterns` finds it. The selection and diagnostic placeholders still take the path relative to the working directory.

An unknown placeholder raises an error, so pass a function returning the text when it can contain braces:

```lua
require("neoplane.terms").put({ key = "repl" }, function()
	return "print({value})"
end)
```

### Prompts

`prompts` maps names to texts, and `require("neoplane.prompts").prompt()` selects one and sends it to an agent, or to the input term it is called from. A text can use the placeholders above. `sender()` makes a prompt that first asks for an input, unless there is a visual selection, and sends the name of the prompt followed by the input; `sender(prefix)` sends `prefix` instead of the name.

```lua
prompts = {
	explain = "explain this: {position}",
	["Find where this is implemented:"] = require("neoplane.helpers.prompt").sender(),
}
```

## Panels

| Function | Panel | Filetype |
| --- | --- | --- |
| `require("neoplane.terms").toggle_panel(query)` | Terminals | `neoplane-panel` |
| `require("neoplane.task_panel").toggle()` | Tasks | `neoplane-task-panel` |
| `require("neoplane.auto_panel").toggle()` | Upcoming automatic steps and merge queue | `neoplane-auto-panel` |

`term_panel`, `task_panel` and `auto_panel` each take a `width` and `keybindings`, which map normal mode keys to operations. No key is bound by default. Every panel has these operations:

| Operation | Effect |
| --- | --- |
| `filter` | Opens a popup that keeps the rows containing every typed word. |
| `close` | Closes the panel. |
| `help` | Shows the key bindings of the panel. |

`filter.keybindings` binds keys in the filter popup, in normal and insert mode: `next` and `previous` move the selection, and `accept` closes the popup and runs `focus` or `open` on the selected row. `<Esc>` always cancels, returning the cursor to the row it was on, or to its line when that row is gone.

The terminal panel adds:

| Operation | Effect |
| --- | --- |
| `focus` | Shows the terminal of the row. On a URL, opens it with `browser`; on a directory, opens a file of it. |
| `restart` | Restarts the terminal. |
| `kill` | Stops the terminal and removes it. On a URL, removes the URL from the list. |
| `create` | Calls `focus` with a `prompt` for the directory of the row. |

Beside a directory that is the root of a checkout, it shows the `git_status_icons` that apply: `conflicted`, `stashed`, `deleted`, `renamed`, `modified`, `staged` and `untracked`, then `ahead`, `behind`, or `diverged` for both.

The task panel adds these to its [operations on tasks](#task-operations-of-the-panels):

| Operation | Effect |
| --- | --- |
| `open` | Opens the last used file of the tasks under the row. |
| `delete` | Deletes the task after confirmation. |
| `next_mode`, `previous_mode` | Changes which statuses are shown. |
| `set_root` | Shows only the tasks under the directory of the row, when the row has rows below it. |
| `up_root` | Moves the root to the parent directory, or does the same as `project_root` when the root is already the artifacts directory. |
| `project_root` | Moves the root to the project of the last used file. |

The auto panel has some of these operations and its own, see [Task operations of the panels](#task-operations-of-the-panels).

## Projects, worktrees and files

| Function | Effect |
| --- | --- |
| `require("neoplane.git").clone_github()` | Asks for a GitHub repository, clones it as a project and opens it. Offers to create a repository GitHub does not have. |
| `require("neoplane.git").create_worktree_from_input(callback)` | Asks for a branch, creates its worktree beside the current one when it does not exist, and calls `callback(file, worktree)`. `file` is the counterpart of the current file, or else a file to open there. |
| `require("neoplane.git").merge_to_default()` | After confirmation, rebases the branch of the current file on the default branch, squashes it to one commit, fast-forwards the default branch and removes the worktree. Both worktrees must be clean. The branch itself is kept. |
| `require("neoplane.git").remove_current_worktree()` | Removes the worktree of the current file. It only asks when the branch has commits that the default branch lacks, so uncommitted changes of a branch without any are discarded silently. |

`require("neoplane.pickers.projects").pick_project()` and `pick_worktree()` open a snacks picker with the checkouts of all projects, or the other worktrees of the current repository. Confirming sets the working directory of the tab, then runs the snacks picker action `open_project`, which you define. Read the working directory before closing the picker, because focusing the previous file again can change it back:

```lua
require("snacks").setup({
	picker = {
		actions = {
			open_project = function(picker)
				local cwd = vim.fn.getcwd()
				picker:close()
				local file = require("neoplane.helpers.project_file").get_project_file(cwd)
				if file then
					vim.cmd.edit(vim.fn.fnameescape(file))
				end
			end,
		},
	},
})
```

In the picker, `<C-e>`, `<C-f>`, `<C-g>` and `<C-r>` open the explorer, or pick a file, a text or a recent file in the chosen directory. `<C-w>` only sets the working directory, and `<C-t>` picks in a new tab.

### Files and windows

| Function | Effect |
| --- | --- |
| `require("neoplane.helpers.edit_file_under_cursor")()` | Opens the path under the cursor in the last file window. A `:line` or `:line:column` suffix sets the cursor. |
| `require("neoplane.helpers.win_history").focus_last_win()` | Goes back to the last window that is not floating, entering terminal mode in a terminal. A terminal buffer left without its terminal does not enter insert mode unless it is `modifiable`. It needs the `WinEnter` autocommand of [Setup](#setup). |
| `require("neoplane.helpers.win_history").get_last_file_win()` | Returns the current window when it shows a file, or else the last one that did, or nil. |
| `require("neoplane.helpers.toggle_index_file")()` | Renames the current file between its flat and nested forms: `a.lua` and `a/init.lua`, or `a.b.md` and `a/b.md`. `a/index.md` becomes `a.md`. It does not flatten a directory that holds other files. |
| `require("neoplane.helpers.project_file").get_project_file(dir, exclude)` | Returns the last used file under `dir`, or else, when `dir` is a repository, a changed or tracked one, or else its `README.md`. `exclude` lists files and directories to leave out. |
| `require("neoplane.helpers.ensure_dir").open_dir(dir, win, false)` | Opens that file of `dir` in the window `win`; `0` is the current one. With `true` instead of `false`, it focuses a window that already shows the file. |

`require("neoplane.terms.artifacts.cwd")` relates checkouts and artifacts, for your own pickers and mappings:

A checkout links to artifacts through the `neoterm-artifact-source` and `neoterm-artifacts` keys of its branch in the local Git config. Only links inside the artifacts of the checkout's own project count, either as written or after resolving symlinks: any other link is ignored without a message, as if it were not there.

| Function | Effect |
| --- | --- |
| `context_dir()` | Returns the checkout of the artifact file in the current buffer, or the directory of the current terminal. Returns nil in other buffers. |
| `resolve_all(file)` | Returns the list of checkouts an artifact file belongs to. It is empty for other files. |
| `select_checkout(file, callback)` | Calls `callback(checkout)` with the checkout of an artifact file, after asking when there are several. |
| `select_artifacts(checkout, callback)` | Calls `callback(directory)` with the artifact directory of a checkout, creating it when there is none. |
