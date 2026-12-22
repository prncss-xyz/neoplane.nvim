# Neoplane

My agentic control plane as a Neovim plugin. You can think of it as an amalgam of [overseer](https://github.com/stevearc/overseer.nvim), [sidekick](https://github.com/folke/sidekick.nvim) and [toggleterm](https://github.com/akinsho/toggleterm.nvim). This is still in heavy development, it is still too early to create accurate documentation. You can still have a look at my personal config for an example of how to use it: [here](https://github.com/prncss-xyz/nvim/tree/main/lua/plugins/neoplane), and [here](https://github.com/prncss-xyz/nvim/tree/main/lua/neoplane)

## Core concepts

A shared artifact repo contains artifact files for every project. It is a common ground for planning the work (think personal kanban and project notes) and executing it (artifacts are prompts and handoffs between agent sessions).

A simple task can be a simple file. A complex task is a directory containing many files. 

The lifecycle of a task can be understood as build system that creates target artifact files from source artifact files. Code change happens as a side effect of this. The configuration determines rules (steps) for these transformations. Most of the time, it will mean launching a terminal prompted to use a skill on the content of the source artifact, but it can be an arbitrary shell command. Steps can be triggered manually or automatically; a terminal started automatically, from the presence of artifact files or by auto mode, starts hidden. A middleware system can be used to wrap the agent in a sandbox or add credential injection. 

Configure `steps` for the ordered task lifecycle and `task_commands` for additional commands with the same schema. Both appear in the step menu, provide templates and artifact names, and can use step-level `auto` triggers. Running a task command does not update the source's `step` or `time` frontmatter. Names must be unique across both lists.

Auto mode queues unblocked, unsettled tasks with at least one enabled entry in `steps`, and runs the first enabled entry in configuration order using its first variant. It checks availability in the project's default checkout using the first present source or the task file. Entries in `task_commands` are never selected by auto mode. Once enabled, auto mode stays on until toggled off or a trigger fails: it launches the next task as soon as a slot frees or a new task becomes available, and reports `waiting for new tasks` while idle.

Step-level `auto` triggers start at most `max_parallel_auto_steps` terminals at once (a positive integer, default `4`). A terminal counts until it detaches, succeeds or fails. A ready step beyond the limit is deferred, not dropped: it starts in task order when a slot frees. Auto mode flows, manual steps and merges neither count toward the limit nor are held by it.

The path of a task directory also determines the name of a branch and the commit message. The plugin takes care of creating and merging worktrees as needed. Projects are laid out as `<projects>/<project>/<branch>`. A repository directly under the projects directory (`<projects>/<project>` holds the `.git` and no default branch directory) cannot fork, and its other steps run at the repository root. Its writable steps (`fork = "fork"` or `fork = "required"`) are unavailable, the worktree pickers leave out its artifacts, and creating a worktree, marking a task mergeable or opening a branch directory of it is refused with an error notification.

A terminal panel monitors the status of active terminals, and send notifications when they change status. For a non-default branch, it also shows the first non-empty line after frontmatter when exactly one task file matches the checkout. A directory that no longer exists is listed without a git status. The panel window only ever shows the panel (`winfixbuf`).

A task panel lets you navigate tasks by status and by project. A task with subtasks is not listed itself; it only appears as the ancestor of its subtasks.

When working in an interactive manner, bindings let you send strings and prompts to relevant terminals or artifact files.

Most features of this plugin are not AI specific and can be used as a very configurable terminal manager. For example I use it to launch and restart dev servers.

Tasks can have multiple block reasons. A `{reason}.blocked.md` file marks an active reason until a matching `{reason}.unblocked.md` exists; flat task files prefix both names with the task name. When task names overlap, the longest matching flat task name that leaves a nonempty reason owns the marker. Block markers record UTC `created` and `checked` timestamps, and unblock markers record `created`. Blocking the same reason again removes its unblock marker. The task panel exposes `block` and `unblock` operations for configurable keybindings; the prompt helpers `block_task` and `unblock_task` also select a task when none is supplied. Active blocks stop automatic steps and use the configured blocking status where applicable.

Task panel operations for configurable keybindings act on the row under the cursor, never on the current buffer. `block`, `unblock`, `cancel` (prompts for `cancellation.md`), `mergeable` (both refuse a flat task; marks a folder task mergeable at the head of its own checkout), `add_dependency` and `update_status` act on that row's task; all but `block` and `unblock` warn when the row is not a task. `create` creates the task in the directory of the row, with the status of the row's status group, and prompts for a status on the root row and on rows of `ERROR:` groups.

Writable steps (`fork = "fork"` or `fork = "required"`) are unavailable while any task in the project has a queued or running merge. Automatic steps wait until the merge queue clears. A merge terminal starts hidden, after neoplane kills the task worktree's terminals, moves the working directories set inside it to its parent directory and wipes its buffers. It closes file buffers with the configured `bdelete` first; the windows of other buffers, such as a file explorer's, close with them. A buffer that the configured `bdelete` leaves with unsaved changes skips the merge. Starting the merge terminal leaves every other window, buffer and working directory as it was, including the focused window.

Running a step from a markdown source file sets its `step` frontmatter entry to `{step}:{variant}`, or `{step}` for a step without variants, and its `time` entry to the current UTC timestamp (`2026-01-01T00:00:00Z`), replacing any previous values and creating the frontmatter if needed. `resume_current_file` reads that entry from the current buffer and resumes the agent session of the recorded step.

When creating a task in an input term, press `<C-s>` to choose an existing scope or name a new one. The scope is created when the task is submitted.

Call `require("neoplane").select_agent()` to choose the default agent with `vim.ui.select`. The choice is saved globally in `stdpath("state")/neoplane/default-agent` and applies to subsequent default agent launches, including after restarting Neovim. Explicit agent choices take precedence. If the saved agent is no longer configured, the first configured agent is used. Cancelling the picker keeps the previous choice; existing terminals are unchanged. The first line of the auto panel shows the default agent in parentheses, as in `auto mode: off (claude)`, and follows a new choice while the panel is open, including one made in another Neovim instance; with no configured agent the parentheses are omitted. If the state directory cannot be created or watched, the line only updates when the panel redraws for another reason.
