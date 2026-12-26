local M = {}
local text_lock = require("neoplane.helpers.text_lock")

---@class neoplane.MergeConfig
---@field cmd? string|string[] Command run in the task worktree; enables the merge queue. Its strings may use `{target_branch}`, `{branch}`, `{message}` and `{cwd}`.
---@field max_parallel? integer Running merges across all merge targets; defaults to 4.
---@field poll_interval? integer Milliseconds between re-evaluations while a merge is held; defaults to 30000.
---@field on_success? fun(vars: { target_branch: string, branch: string, message: string, cwd: string }, output: table) Called after `merged.txt` is written.

---A queued task as the scheduler sees it. Entries sharing `project` and `target` share a merge target.
---@class neoplane.MergeEntry
---@field path string
---@field project string
---@field branch string
---@field target? string
---@field mtime { sec: integer, nsec: integer }
---@field status? "running"|"skipped"
---@field cwd? string task worktree, not read by `schedule`
---@field target_cwd? string worktree with the target checked out or being rebased, else one with signs of an apply-backend rebase whose branch Git has yet to record, not read by `schedule`
---@field rebasing? string `cwd` or `target_cwd` when a rebase or signs of one hold the entry, not read by `schedule`

---@class neoplane.MergeState
---@field task table
---@field target? string
---@field state "waiting"|"running"|"skipped"
---@field reason? string

local running = {}
local skipped = {}
local held = {}
local elsewhere = {}
local listeners = {}
local timer
local target_tasks
local targets = {}
local last_targets = {}
local waiting_for_lock = false

---Merge settings from `config.merge`, with defaults applied.
---@return { cmd?: string|string[], max_parallel: integer, poll_interval: integer, on_success?: function }
function M.settings()
	---@type neoplane.MergeConfig
	local merge = require("neoplane.config").merge or {}
	local function positive(name, default)
		local value = merge[name] == nil and default or merge[name]
		return require("neoplane.helpers.positive_integer")(value, "merge." .. name)
	end
	assert(
		merge.cmd == nil or type(merge.cmd) == "string" or vim.islist(merge.cmd),
		"merge.cmd must be a string or an array"
	)
	assert(merge.on_success == nil or type(merge.on_success) == "function", "merge.on_success must be a function")
	return {
		cmd = merge.cmd,
		max_parallel = positive("max_parallel", 4),
		poll_interval = positive("poll_interval", 30000),
		on_success = merge.on_success,
	}
end

---Whether the merge queue can run merges: `merge.cmd` is configured. The auto mode decides whether it does.
---@return boolean
function M.enabled()
	return M.settings().cmd ~= nil
end

---Whether the task at `task_path` is in the merge queue: a folder task whose folder has `mergeable.txt` and no
---`merged.txt` on disk. Flat tasks are never queued. `mergeable.txt` holds the commit hash to merge; only the
---machine whose task worktree has that commit checked out merges it.
---@param task_path string
---@return boolean
function M.is_queued(task_path)
	local folder = vim.fs.dirname(task_path)
	return vim.fs.basename(task_path) == "task.md"
		and vim.uv.fs_stat(vim.fs.joinpath(folder, "mergeable.txt")) ~= nil
		and vim.uv.fs_stat(vim.fs.joinpath(folder, "merged.txt")) == nil
end

function M.blocks_writable(project)
	for _, entry in pairs(running) do
		if entry.project == project then
			return true
		end
	end
	local function visit(dir)
		local handle = vim.uv.fs_scandir(dir)
		if not handle then
			return false
		end
		if vim.uv.fs_stat(vim.fs.joinpath(dir, "task.md")) and M.is_queued(vim.fs.joinpath(dir, "task.md")) then
			return true
		end
		while true do
			local name, kind = vim.uv.fs_scandir_next(handle)
			if not name then
				return false
			end
			if kind == "directory" and not vim.startswith(name, ".") and visit(vim.fs.joinpath(dir, name)) then
				return true
			end
		end
	end
	return visit(vim.fs.joinpath(require("neoplane.config").dirs.artifacts, project))
end

local function older(left, right)
	if left.mtime.sec ~= right.mtime.sec then
		return left.mtime.sec < right.mtime.sec
	end
	if left.mtime.nsec ~= right.mtime.nsec then
		return left.mtime.nsec < right.mtime.nsec
	end
	return left.path < right.path
end

---Entries to start now. At most one merge runs per (project, target) and `max_parallel` overall. An entry whose
---branch is the target of another entry waits for it; skipped entries never start. Candidates go oldest
---`mergeable.txt` first; `hold` is asked only about a candidate that would start, and a held one takes no slot.
---@param entries neoplane.MergeEntry[]
---@param max_parallel integer
---@param hold fun(entry: neoplane.MergeEntry): string|nil reason to hold the entry
---@return { start: neoplane.MergeEntry[], held: table<string, string> } `held` maps entry paths to reasons
function M.schedule(entries, max_parallel, hold)
	local busy = {}
	local targets = {}
	local count = 0
	for _, entry in ipairs(entries) do
		if entry.target then
			targets[entry.project .. "\0" .. entry.target] = true
			if entry.status == "running" then
				busy[entry.project .. "\0" .. entry.target] = true
			end
		end
		if entry.status == "running" then
			count = count + 1
		end
	end
	local candidates = vim.tbl_filter(function(entry)
		return entry.target ~= nil and entry.status == nil and not targets[entry.project .. "\0" .. entry.branch]
	end, entries)
	table.sort(candidates, older)
	local result = { start = {}, held = {} }
	for _, entry in ipairs(candidates) do
		if count >= max_parallel then
			break
		end
		local target = entry.project .. "\0" .. entry.target
		if not busy[target] then
			local reason = hold(entry)
			if reason then
				result.held[entry.path] = reason
			else
				busy[target] = true
				count = count + 1
				table.insert(result.start, entry)
			end
		end
	end
	return result
end

local function notify_listeners()
	for listener in pairs(listeners) do
		listener()
	end
end

---@param listener fun()
---@return fun() unsubscribe
function M.subscribe(listener)
	listeners[listener] = true
	return function()
		listeners[listener] = nil
	end
end

local function stamp(path)
	local stat = vim.uv.fs_stat(vim.fs.joinpath(vim.fs.dirname(path), "mergeable.txt"))
	return stat and { sec = stat.mtime.sec, nsec = stat.mtime.nsec }
end

local function stamp_key(mtime)
	return mtime.sec .. "." .. mtime.nsec
end

local function is_skipped(entry)
	return skipped[entry.path] == stamp_key(entry.mtime)
end

---End the running merge of `entry`, which stops occupying its task apart from the merge term.
local function end_running(entry)
	running[entry.path] = nil
	require("neoplane.terms.artifacts.active").remove(entry.path, entry)
end

local function skip(entry, reason)
	end_running(entry)
	skipped[entry.path] = stamp_key(entry.mtime)
	vim.notify(
		string.format("Merge of %s skipped: %s", entry.task.path, reason),
		vim.log.levels.ERROR,
		{ title = "Merge queue" }
	)
	notify_listeners()
end

local function refresh()
	vim.schedule(require("neoplane.terms.artifacts.auto").wake)
end

---Whether a merge that could start waits until Neovim accepts changes again. `auto.wake` then decides anew what starts.
---@return boolean
function M.is_waiting_for_lock()
	return waiting_for_lock
end

local function wait_for_lock()
	if waiting_for_lock then
		return
	end
	waiting_for_lock = true
	text_lock.schedule(function()
		waiting_for_lock = false
		require("neoplane.terms.artifacts.auto").wake()
	end)
end

local function is_hash(text)
	return (#text == 40 or #text == 64) and not text:find("%X")
end

---Whether a merge into `target` is running in `project`. Its command may leave the target checked out in no worktree
---meanwhile.
local function is_merging_into(project, target)
	return vim.iter(running):any(function(_, entry)
		return entry.project == project and entry.target == target
	end)
end

local function in_rebase(checkout)
	local paths = require("neoplane.terms.artifacts.paths")
	return paths.rebase_head(checkout) ~= nil or paths.in_apply_rebase(checkout)
end

---Queue entry of a queued `task`, with the problem that prevents merging it, if any, or the reason this machine
---leaves it to another one.
local function resolve_target(task)
	local paths = require("neoplane.terms.artifacts.paths")
	local git = require("neoplane.git")
	local identity = paths.source(task.path)
	local entry = {
		task = task,
		path = task.path,
		project = task.project,
		branch = identity.branch,
		mtime = assert(stamp(task.path), "mergeable.txt disappeared for " .. task.path),
	}
	entry.cwd = paths.checkout(task.project, entry.branch)
	if identity.default or not require("neoplane.terms.artifacts.tasks").fork(task.path) then
		return entry, "the task does not fork"
	end
	local wanted = vim.trim(vim.fn.readfile(vim.fs.joinpath(task.cwd, "mergeable.txt"))[1] or "")
	if not is_hash(wanted) then
		return entry, "mergeable.txt does not hold a commit hash: " .. wanted
	end
	if not paths.is_directory(entry.cwd) then
		return entry, nil, "no worktree " .. entry.cwd
	end
	entry.rebasing = in_rebase(entry.cwd) and entry.cwd or nil
	if not entry.rebasing and git.head(entry.cwd) ~= wanted then
		if not in_rebase(entry.cwd) then
			return entry, nil, entry.cwd .. " is not at " .. wanted
		end
		entry.rebasing = entry.cwd
	end
	local target = git.default_branch_ref(entry.cwd)
	if not target then
		return entry, "no default branch in " .. entry.cwd
	end
	entry.target = target
	local target_rebasing
	entry.target_cwd, target_rebasing = git.worktree(entry.cwd, target)
	if not entry.rebasing and entry.target_cwd and (target_rebasing or in_rebase(entry.target_cwd)) then
		entry.rebasing = entry.target_cwd
	end
	if not entry.rebasing and not entry.target_cwd and not is_merging_into(entry.project, target) then
		return entry, "no worktree has " .. target .. " checked out"
	end
	return entry
end

local function entries_for(tasks)
	local entries = {}
	elsewhere = {}
	for _, task in ipairs(tasks) do
		if not running[task.path] and M.is_queued(task.path) then
			local entry, problem, absent = resolve_target(task)
			if absent then
				elsewhere[entry.path] = absent
			else
				if problem and not is_skipped(entry) then
					skip(entry, problem)
				end
				entry.status = is_skipped(entry) and "skipped" or nil
				table.insert(entries, entry)
			end
		end
	end
	vim.list_extend(entries, vim.tbl_values(running))
	for path, key in pairs(skipped) do
		local mtime = stamp(path)
		if not mtime or stamp_key(mtime) ~= key then
			skipped[path] = nil
		end
	end
	return entries
end

local function fail(entry, reason)
	if running[entry.path] == entry then
		skip(entry, reason)
		refresh()
	end
end

local function finish(entry, settings, vars, output)
	if running[entry.path] ~= entry then
		return
	end
	local line = vim.trim(output.last_line() or "")
	if not is_hash(line) then
		return fail(entry, "the last output line is not a commit hash: " .. line)
	end
	local merged = vim.fs.joinpath(entry.task.cwd, "merged.txt")
	assert(vim.fn.writefile({ line }, merged) == 0, "Could not write " .. merged)
	end_running(entry)
	notify_listeners()
	if settings.on_success then
		settings.on_success(vars, output)
	end
	refresh()
end

local function expand_cmd(cmd, vars)
	local apply_template = require("neoplane.terms.artifacts.commands").apply_template
	if type(cmd) == "table" then
		return vim.tbl_map(function(item)
			return apply_template(item, vars)
		end, cmd)
	end
	return apply_template(cmd, vars)
end

---Start the merge of `entry`, which occupies its task from now on until it ends; its term does so until removed.
local function launch(entry, settings)
	local vars = {
		target_branch = entry.target,
		branch = entry.branch,
		message = require("neoplane.terms.artifacts.paths").commit_message(entry.path),
		cwd = entry.cwd,
	}
	entry.status = "running"
	running[entry.path] = entry
	require("neoplane.terms.artifacts.active").add(entry.path, entry.project, entry)
	local unsaved = require("neoplane.git").unsaved_buffers(entry.cwd)
	if #unsaved > 0 then
		return fail(entry, "unsaved changes in " .. table.concat(unsaved, ", "))
	end
	local vacated, problem = pcall(require("neoplane.git").vacate_worktree, entry.cwd, true)
	if not vacated then
		return fail(entry, "could not vacate " .. entry.cwd .. ": " .. tostring(problem))
	end
	local name = "merge:" .. entry.branch
	local ok, err = pcall(require("neoplane.terms").start, {
		name = name,
		key = name,
		display_name = name,
		cmd = expand_cmd(settings.cmd, vars),
		cmd_expanded = true,
		cwd = entry.cwd,
		hidden = true,
		exit_policy = "keep_on_error",
		artifact_dir = entry.task.cwd,
		artifact_source = entry.path,
		task_path = entry.path,
		task_project = entry.project,
		on_success = function(output)
			finish(entry, settings, vars, output)
		end,
		on_failure = function(code, reason)
			fail(entry, reason and "the command could not start: " .. reason or "the command exited with code " .. code)
		end,
	})
	if not ok then
		fail(entry, "the merge could not start: " .. tostring(err))
	end
end

local function poll(interval)
	if next(held) == nil then
		if timer then
			timer:stop()
			timer:close()
			timer = nil
		end
		return
	end
	if timer == nil then
		timer = assert(vim.uv.new_timer())
		timer:start(interval, interval, refresh)
	end
end

---Update the queue for `tasks` and, when `processing`, start every merge the scheduler allows. Call it only in the
---instance holding the auto lock. While a merge is held by a rebase or a dirty worktree, the queue is re-evaluated
---every `merge.poll_interval`. While Neovim refuses changes, nothing starts: see `M.is_waiting_for_lock`.
---@param tasks table[] indexed tasks
---@param processing boolean
function M.evaluate(tasks, processing)
	local settings = M.settings()
	assert(settings.cmd, "The merge queue requires merge.cmd")
	local dirty = {}
	local function is_dirty(path)
		if dirty[path] == nil then
			dirty[path] = require("neoplane.git").dirty(path)
		end
		return dirty[path]
	end
	local previous = elsewhere
	local result = M.schedule(entries_for(tasks), settings.max_parallel, function(entry)
		if entry.rebasing then
			return "rebasing " .. entry.rebasing
		end
		for _, path in ipairs({ entry.target_cwd, entry.cwd }) do
			if is_dirty(path) then
				return "dirty " .. path
			end
		end
	end)
	local starting = processing and result.start or {}
	if #starting > 0 and text_lock.is_locked() then
		starting = {}
		wait_for_lock()
	end
	local changed = not vim.deep_equal(held, result.held) or not vim.deep_equal(previous, elsewhere) or #starting > 0
	held = result.held
	for _, entry in ipairs(starting) do
		launch(entry, settings)
	end
	poll(settings.poll_interval)
	if changed then
		notify_listeners()
	end
end

---Merge queue state of the indexed `task`, or nil when it is not queued. Only the instance holding the auto lock
---knows about running, skipped and held merges; elsewhere every queued task is waiting.
---@param task table
---@return neoplane.MergeState|nil
function M.state(task)
	if running[task.path] then
		return { task = task, target = running[task.path].target, state = "running" }
	end
	if not M.is_queued(task.path) then
		return nil
	end
	local mtime = stamp(task.path)
	if mtime and skipped[task.path] == stamp_key(mtime) then
		return { task = task, state = "skipped" }
	end
	local reason = held[task.path] and "held: " .. held[task.path]
		or elsewhere[task.path] and "elsewhere: " .. elsewhere[task.path]
	return { task = task, state = "waiting", reason = reason }
end

local function panel_target(task, previous)
	local cached = targets[task.path]
	if cached then
		return cached.target
	end
	cached = {}
	targets[task.path] = cached
	local paths = require("neoplane.terms.artifacts.paths")
	local identity = paths.source(task.path)
	local cwd = paths.checkout(task.project, identity.branch)
	if
		identity.default
		or not require("neoplane.terms.artifacts.tasks").fork(task.path)
		or not paths.is_directory(cwd)
	then
		return nil
	end
	cached.target = previous
	local branches = vim.deepcopy(require("neoplane.config").default_branches)
	local function settle(branch)
		if cached.target ~= branch then
			cached.target = branch
			last_targets[task.path] = branch
			notify_listeners()
		end
	end
	local function find(index)
		local branch = branches[index]
		if not branch then
			return settle(nil)
		end
		vim.system(
			{ "git", "-C", cwd, "show-ref", "--verify", "--quiet", "refs/heads/" .. branch },
			{},
			vim.schedule_wrap(function(result)
				if targets[task.path] ~= cached then
					return
				end
				if result.code == 0 then
					settle(branch)
				else
					find(index + 1)
				end
			end)
		)
	end
	find(1)
	return cached.target
end

---Merge queue state of every queued or running task among `tasks`, with its merge target when it resolves.
---A new `tasks` list resolves the targets again, keeping the previous ones meanwhile; subscribers are notified when a
---lookup changes one.
---@param tasks table[]
---@return neoplane.MergeState[]
function M.entries(tasks)
	local previous = last_targets
	last_targets = {}
	if target_tasks ~= tasks then
		target_tasks = tasks
		targets = {}
	end
	local result = {}
	for _, task in ipairs(tasks) do
		local state = M.state(task)
		if state then
			state.target = state.target or panel_target(task, previous[task.path])
			last_targets[task.path] = state.target
			table.insert(result, state)
		end
	end
	return result
end

return M
