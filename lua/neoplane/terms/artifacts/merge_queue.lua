local discovery = require("neoplane.helpers.discovery")
local M = {}
local text_lock = require("neoplane.helpers.text_lock")

---@class neoplane.MergeConfig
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
---@field approved? string approved commit hash, not read by `schedule`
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
---@return { max_parallel: integer, poll_interval: integer, on_success?: function }
function M.settings()
	---@type neoplane.MergeConfig
	local merge = require("neoplane.config").merge or {}
	local function positive(name, default)
		local value = merge[name] == nil and default or merge[name]
		return require("neoplane.helpers.positive_integer")(value, "merge." .. name)
	end
	assert(merge.on_success == nil or type(merge.on_success) == "function", "merge.on_success must be a function")
	return {
		max_parallel = positive("max_parallel", 4),
		poll_interval = positive("poll_interval", 30000),
		on_success = merge.on_success,
	}
end

-- Runs on a libuv worker during startup; it must not use editor state or captured locals.
local function has_queued_merge(root, recursive)
	local function has_marker(dir)
		return vim.uv.fs_stat(vim.fs.joinpath(dir, "mergeable.txt")) ~= nil
			and vim.uv.fs_stat(vim.fs.joinpath(dir, "merged.txt")) == nil
	end
	if not recursive then
		return has_marker(root)
	end
	local function visit(dir)
		local handle = vim.uv.fs_scandir(dir)
		if not handle then
			return false
		end
		local task = vim.uv.fs_lstat(vim.fs.joinpath(dir, "task.md"))
		if task and task.type == "file" and has_marker(dir) then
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
	return visit(root)
end

local marker_revision = 0

---Publish a mergeable marker and invalidate worker scans waiting to dispatch in this session.
function M.write_mergeable(path, hash)
	assert(vim.fn.writefile({ hash }, path) == 0, "Failed to write " .. path)
	marker_revision = marker_revision + 1
end

function M.marker_revision()
	return marker_revision
end

---Whether the task at `task_path` is in the merge queue: a folder task whose folder has `mergeable.txt` and no
---`merged.txt` on disk. `mergeable.txt` holds the commit hash to merge; only the
---machine whose task worktree has that commit checked out merges it.
---@param task_path string
function M.is_queued(task_path)
	return require("neoplane.terms.artifacts.paths").task_exists(task_path)
		and discovery.walk(has_queued_merge, vim.fs.dirname(task_path), false)
end

function M.has_running_merge(project)
	for _, entry in pairs(running) do
		if entry.project == project then
			return true
		end
	end
	return false
end

function M.blocks_writable(project)
	return M.has_running_merge(project)
		or discovery.walk(has_queued_merge, vim.fs.joinpath(require("neoplane.config").dirs.artifacts, project), true)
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
	local stat = discovery.stat(vim.fs.joinpath(vim.fs.dirname(path), "mergeable.txt"))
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

---Queue entry of a queued `task`, with the problem that prevents merging it, if any, or the reason this machine
---leaves it to another one.
local function resolve_target(task)
	local paths = require("neoplane.terms.artifacts.paths")
	local git = require("neoplane.git")
	local identity = paths.source(task.path)
	if identity.task ~= task.path then
		return nil
	end
	local mtime = stamp(task.path)
	if discovery.is_async() and not mtime then
		return nil
	end
	local entry = {
		task = task,
		path = task.path,
		project = task.project,
		branch = identity.branch,
		mtime = assert(mtime, "mergeable.txt disappeared for " .. task.path),
	}
	entry.cwd = paths.checkout(task.project, entry.branch)
	if identity.default or not require("neoplane.terms.artifacts.tasks").fork(task.path) then
		return entry, "the task does not fork"
	end
	local marker = vim.fs.joinpath(task.cwd, "mergeable.txt")
	local wanted
	if discovery.is_async() then
		local text = discovery.read(marker)
		if not text then
			return nil
		end
		wanted = vim.trim(text:match("^[^\n]*"))
	else
		wanted = vim.trim(vim.fn.readfile(marker)[1] or "")
	end
	if not is_hash(wanted) then
		return entry, "mergeable.txt does not hold a commit hash: " .. wanted
	end
	if not paths.is_directory(entry.cwd) then
		return entry, nil, "no worktree " .. entry.cwd
	end
	entry.approved = wanted
	entry.rebasing = paths.in_rebase(entry.cwd) and entry.cwd or nil
	if not entry.rebasing and git.head(entry.cwd) ~= wanted then
		if not paths.in_rebase(entry.cwd) then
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
	if not entry.rebasing and entry.target_cwd and (target_rebasing or paths.in_rebase(entry.target_cwd)) then
		entry.rebasing = entry.target_cwd
	end
	if not entry.rebasing and not entry.target_cwd then
		return entry, "no worktree has " .. target .. " checked out"
	end
	return entry
end

local function entries_for(tasks)
	local entries, next_elsewhere, problems, obsolete = {}, {}, {}, {}
	local async = discovery.is_async()
	if not async then
		elsewhere = next_elsewhere
	end
	for _, task in ipairs(tasks) do
		if not running[task.path] and M.is_queued(task.path) then
			local entry, problem, absent = resolve_target(task)
			if entry and absent then
				next_elsewhere[entry.path] = absent
			elseif entry then
				local already_skipped = is_skipped(entry)
				if problem and not already_skipped then
					if async then
						table.insert(problems, { entry = entry, reason = problem })
					else
						skip(entry, problem)
					end
				end
				entry.status = (problem or already_skipped) and "skipped" or nil
				table.insert(entries, entry)
			end
		end
	end
	vim.list_extend(entries, vim.tbl_values(running))
	for path, key in pairs(async and vim.deepcopy(skipped) or skipped) do
		local mtime = stamp(path)
		if not mtime or stamp_key(mtime) ~= key then
			if async then
				obsolete[path] = key
			else
				skipped[path] = nil
			end
		end
	end
	return entries, next_elsewhere, problems, obsolete
end

local function fail(entry, reason)
	if running[entry.path] == entry then
		skip(entry, reason)
		refresh()
	end
end

---End the merge of `entry`, recorded in `merged.txt`. What the cleanup could not remove is only a warning.
local function finish(entry, settings, vars, output, leftovers, kept)
	end_running(entry)
	notify_listeners()
	refresh()
	if #leftovers > 0 then
		vim.notify(
			string.format("%s is merged, but its cleanup failed:\n%s", entry.task.path, table.concat(leftovers, "\n")),
			vim.log.levels.WARN,
			{ title = "Merge queue" }
		)
	end
	if #kept > 0 then
		vim.notify(table.concat(kept, "\n"), vim.log.levels.INFO, { title = "Merge queue" })
	end
	if settings.on_success then
		settings.on_success(vars, output)
	end
end

---Record that the merge target of `entry` is at `hash` with its task merged.
local function record(entry, hash)
	local merged = vim.fs.joinpath(entry.task.cwd, "merged.txt")
	local ok, err = pcall(vim.fn.writefile, { hash }, merged)
	if not ok then
		error(
			string.format("%s has the task at %s, but %s could not be written: %s", entry.target, hash, merged, err),
			0
		)
	end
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
	local opts = vim.tbl_extend("force", vars, {
		target_cwd = entry.target_cwd,
		approved = entry.approved,
		artifact_dir = entry.task.cwd,
	})
	local leftovers, kept
	local ok, err = pcall(require("neoplane.terms").start, {
		name = name,
		key = name,
		display_name = name,
		workflow = function(console)
			local workflow = require("neoplane.terms.artifacts.rebase_workflow")
			local hash = workflow.merge(opts, console, function(commit)
				record(entry, commit)
			end)
			leftovers, kept = workflow.cleanup(opts, hash, console)
			return #leftovers > 0
		end,
		cwd = entry.cwd,
		hidden = true,
		exit_policy = "keep_on_error",
		artifact_dir = entry.task.cwd,
		artifact_source = entry.path,
		task_path = entry.path,
		task_project = entry.project,
		on_success = function(output)
			finish(entry, settings, vars, output, leftovers, kept)
		end,
		on_failure = function(code, reason)
			fail(entry, code and reason or "the merge could not start: " .. reason)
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
---@param still_leading? fun(): boolean recheck the lease before publishing async discovery
function M.evaluate(tasks, processing, still_leading)
	local settings = M.settings()
	local dirty = {}
	local function is_dirty(path)
		if dirty[path] == nil then
			dirty[path] = require("neoplane.git").dirty(path)
		end
		return dirty[path]
	end
	local previous = elsewhere
	local async = discovery.is_async()
	local entries, next_elsewhere, problems, obsolete = entries_for(tasks)
	local result = M.schedule(entries, settings.max_parallel, function(entry)
		if entry.rebasing then
			return "rebasing " .. entry.rebasing
		end
		for _, path in ipairs({ entry.target_cwd, entry.cwd }) do
			if is_dirty(path) then
				return "dirty " .. path
			end
		end
	end)
	discovery.on_main(function()
		if still_leading and not still_leading() then
			return
		end
		if async then
			elsewhere = next_elsewhere
		end
		for path, key in pairs(obsolete) do
			if skipped[path] == key then
				skipped[path] = nil
			end
		end
		for _, problem in ipairs(problems) do
			local entry = problem.entry
			if not is_skipped(entry) then
				skip(entry, problem.reason)
			end
		end
		local starting = processing and result.start or {}
		if #starting > 0 and text_lock.is_locked() then
			starting = {}
			wait_for_lock()
		end
		local changed = not vim.deep_equal(held, result.held)
			or not vim.deep_equal(previous, elsewhere)
			or #starting > 0
		held = result.held
		for _, entry in ipairs(starting) do
			if M.is_queued(entry.path) then
				launch(entry, settings)
			end
		end
		poll(settings.poll_interval)
		if changed then
			notify_listeners()
		end
	end)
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
