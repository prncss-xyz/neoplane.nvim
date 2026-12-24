local M = {}

local started = false
local fired = {}

---Task files auto mode no longer selects in this session.
---@type table<string, true>
local dismissed = {}

---@alias neoplane.AutoMode "off"|"series"|"night"|"max"

---@type neoplane.AutoMode
local mode = "off"

---One automatic launch, shared by every term it goes through.
---@class neoplane.AutoLaunch
---@field path string task file
---@field project string
---@field scope string
---@field step string
---@field terminal? boolean whether the step runs a terminal
---@field started? boolean whether a term other than the preparing one was created
---@field held? boolean whether it keeps its slot without ever having run a terminal
---@field failed? boolean

---Terms of each launch, mapped to whether they have not ended.
---@type table<neoplane.AutoLaunch, table<table, boolean>>
local launches = {}
local refreshing = 0
local refresh_scheduled = false
local watching = false
local auto_listeners = {}

local function lock_path()
	return vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
end

local function holder(path)
	local fd = vim.uv.fs_open(path, "r", 420)
	if not fd then
		return nil
	end
	local data = vim.uv.fs_read(fd, 32, 0)
	vim.uv.fs_close(fd)
	return tonumber(data) or 0
end

local function acquire()
	local path = lock_path()
	local pid = vim.uv.os_getpid()
	local current = holder(path)
	if current == pid then
		return true
	end
	if current and current > 0 and require("neoplane.helpers.process_alive")(current) then
		return false
	end
	if current then
		vim.uv.fs_unlink(path)
	end
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	local temporary = path .. "." .. pid
	assert(vim.fn.writefile({ tostring(pid) }, temporary) == 0, "Could not write auto lock: " .. temporary)
	vim.uv.fs_link(temporary, path)
	vim.uv.fs_unlink(temporary)
	return holder(path) == pid
end

function M.release()
	local path = lock_path()
	if holder(path) == vim.uv.os_getpid() then
		vim.uv.fs_unlink(path)
	end
end

local function list(value)
	if value == nil then
		return {}
	end
	return type(value) == "table" and value or { value }
end

local function unconditional(step)
	return #step.auto == 0 and #list(step.source) == 0
end

local function auto_steps()
	local result = {}
	for _, step in ipairs(require("neoplane.terms.artifacts.steps").all()) do
		if step.auto ~= nil and not unconditional(step) then
			table.insert(result, step)
		end
	end
	return result
end

local function ready_source(step, task)
	for _, name in ipairs(step.auto) do
		if not task.present[name] then
			return nil
		end
	end
	for _, name in ipairs(list(step.target)) do
		if task.present[name] then
			return nil
		end
	end
	local sources = list(step.source)
	if #sources == 0 then
		return task.path
	end
	for _, name in ipairs(sources) do
		if task.present[name] then
			return vim.fs.joinpath(task.cwd, name)
		end
	end
end

local function trigger(step, task, source)
	local checkouts = require("neoplane.terms.artifacts.paths").checkouts(source)
	if #checkouts ~= 1 then
		vim.notify(
			string.format(
				"Auto step %s skipped for %s: expected one checkout, found %d%s",
				step.name,
				task.cwd,
				#checkouts,
				#checkouts > 0 and " (" .. table.concat(checkouts, ", ") .. ")" or ""
			),
			vim.log.levels.WARN
		)
		return
	end
	local cwd = checkouts[1]
	local commands = require("neoplane.terms.artifacts.commands")
	for _, definition in ipairs(commands.for_file({ cwd = cwd, file = source, steps = { step }, executables = false })) do
		definition.confirm = false
		definition.hidden = true
		definition.auto_step = true
		commands.run(definition)
	end
end

local function positive_integer_option(name, default)
	local value = require("neoplane.config")[name]
	if value == nil then
		value = default
	end
	return require("neoplane.helpers.positive_integer")(value, name)
end

---Fire presence-based auto steps for `tasks` and run the merge queue, in the instance holding the auto lock.
---At most `max_parallel_auto_steps` auto-step terminals run at once; a ready step beyond that keeps its unfired mark
---and starts in task order once a slot frees.
---A writable step refused because its project has a queued or running merge keeps its fired mark as it was.
---@param tasks table[] indexed tasks
function M.check(tasks)
	local steps = auto_steps()
	local merge_queue = require("neoplane.terms.artifacts.merge_queue")
	local merging = merge_queue.enabled()
	local leading = (#steps > 0 or merging) and acquire()
	local limit = positive_integer_option("max_parallel_auto_steps", 4)
	local active = require("neoplane.terms.artifacts.active")
	local ordered = vim.list_slice(tasks)
	local precedes = require("neoplane.terms.artifacts.tasks").precedes
	table.sort(ordered, function(left, right)
		return precedes(left.parts, right.parts)
	end)
	local next_fired = {}
	for _, task in ipairs(ordered) do
		if not task.flat and not task.blocked then
			local queued = merge_queue.blocks_writable(task.project)
			for _, step in ipairs(steps) do
				local source = ready_source(step, task)
				local key = task.path .. "\0" .. step.name
				if source and queued and (step.fork == "fork" or step.fork == "required") then
					next_fired[key] = fired[key]
				elseif source then
					local due = leading and not fired[key]
					if not (due and active.auto_step_count() >= limit) then
						next_fired[key] = true
						if due then
							local ok, err = pcall(trigger, step, task, source)
							if not ok then
								vim.notify(
									string.format("Auto step %s failed for %s: %s", step.name, task.cwd, err),
									vim.log.levels.ERROR
								)
							end
						end
					end
				end
			end
		end
	end
	fired = next_fired
	if leading and merging then
		merge_queue.evaluate(tasks)
	end
end

function M.start()
	if started then
		return
	end
	started = true
	for _, step in ipairs(require("neoplane.terms.artifacts.steps").all()) do
		if step.auto ~= nil and unconditional(step) then
			vim.notify(
				string.format("Step %s has an empty auto and no source; it will not auto-trigger", step.name),
				vim.log.levels.WARN
			)
		end
	end
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("neoterm-auto-lock", { clear = true }),
		callback = M.release,
	})
	local tasks = require("neoplane.terms.artifacts.tasks")
	tasks.subscribe(function()
		M.check(tasks.get())
	end)
	require("neoplane.terms.artifacts.active").subscribe_auto_steps(function()
		vim.schedule(function()
			M.check(tasks.get())
		end)
	end)
	tasks.start()
end

local function auto_file(task, step)
	for _, name in ipairs(list(step.source)) do
		if task.present[name] then
			return vim.fs.joinpath(task.cwd, task.flat and task.branch .. "." .. name or name)
		end
	end
	return task.path
end

local function default_checkout(task)
	local config = require("neoplane.config")
	return require("neoplane.terms.artifacts.paths").checkout(task.project, config.default_branches[1])
end

local function settled(task)
	local blocking = require("neoplane.config").tasks.blocking
	return blocking ~= nil and vim.tbl_contains(blocking.unblock, task.logical_status)
end

---Whether `task` waits for a human or for another task: in review, or blocked by a reason or a dependency.
local function paused(task)
	local blocking = require("neoplane.config").tasks.blocking
	return task.status == "review"
		or task.blocked
		or task.dependency_blocked
		or (blocking ~= nil and task.logical_status == blocking.status)
end

local function step_selector()
	local paths = require("neoplane.terms.artifacts.paths")
	local commands = require("neoplane.terms.artifacts.commands")
	local branches = {}
	local queued_projects = {}
	local function blocks_writable(project)
		if queued_projects[project] == nil then
			queued_projects[project] = require("neoplane.terms.artifacts.merge_queue").blocks_writable(project)
		end
		return queued_projects[project]
	end
	local function current_branch(checkout)
		local cached = branches[checkout]
		if cached == nil then
			cached = { paths.current_branch(checkout) }
			branches[checkout] = cached
		end
		return cached[1]
	end
	local resolve = paths.checkout_resolver(current_branch)
	local validated = false
	local function auto_step(task)
		if dismissed[task.path] or paused(task) or settled(task) then
			return nil
		end
		if not validated then
			require("neoplane.terms.artifacts.steps").all()
			validated = true
		end
		local cwd = default_checkout(task)
		return vim.iter(require("neoplane.config").steps or {}):find(function(step)
			return commands.is_enabled({
				cwd = cwd,
				file = auto_file(task, step),
				step = step,
				variant = (step.variants or {})[1],
				current_branch = current_branch,
				checkouts = resolve,
				blocks_writable = blocks_writable,
			})
		end)
	end
	return { select = auto_step, resolve = resolve }
end

---Steps auto mode would run, in execution order, before its limits apply; dismissed tasks have none. `checkouts`
---lists every checkout matching `file`; `cwd` is the one the step runs in, nil when that is ambiguous.
---@return { task: table, step: table, variant?: string, file: string, checkouts: string[], cwd?: string }[]
function M.upcoming()
	local selector = step_selector()
	local selected = {}
	local agent = require("neoplane.agent_selection").default()
	return vim.tbl_map(
		function(task)
			local step = assert(selected[task])
			local file = auto_file(task, step)
			local checkouts = selector.resolve(file)
			local variants = step.variants or {}
			return {
				task = task,
				step = step,
				variant = vim.tbl_contains(variants, agent) and agent or variants[1],
				file = file,
				checkouts = checkouts,
				cwd = #checkouts <= 1 and (checkouts[1] or default_checkout(task)) or nil,
			}
		end,
		require("neoplane.terms.artifacts.tasks").auto_tasks(function(task)
			selected[task] = selector.select(task)
			return selected[task] ~= nil
		end)
	)
end

local function run(item, launch)
	assert(
		item.cwd,
		"Expected at most one checkout for " .. item.file .. ", found " .. table.concat(item.checkouts, ", ")
	)
	local step = vim.deepcopy(item.step)
	step.variants = item.variant and { item.variant } or nil
	local commands = require("neoplane.terms.artifacts.commands")
	local definitions = commands.for_file({ cwd = item.cwd, file = item.file, steps = { step }, executables = false })
	assert(#definitions == 1, "Expected one definition for " .. step.name .. " on " .. item.file)
	local definition = definitions[1]
	if launch then
		definition.hidden = true
		definition.auto_launch = launch
		launch.terminal = commands.has_terminal(definition)
	end
	commands.run(definition)
end

---@param item? { task: table, step: table, variant?: string, file: string, checkouts: string[], cwd?: string } an entry of `M.upcoming()`
local function run_once(item)
	if not item then
		vim.notify("No auto task")
		return
	end
	run(item)
	return item.task
end

---Run the first upcoming auto step once, in any mode. Its terminal counts as a manual one.
---@return table? task
function M.trigger_next()
	return run_once(M.upcoming()[1])
end

---Run the upcoming auto step of the task file `path` once, as `trigger_next` does for the first one.
---@param path string
---@return table? task
function M.trigger_task(path)
	return run_once(vim.iter(M.upcoming()):find(function(item)
		return item.task.path == path
	end))
end

local function notify_auto(report)
	for listener in pairs(auto_listeners) do
		if report then
			local ok, err = pcall(listener)
			if not ok then
				report(err)
			end
		else
			listener()
		end
	end
end

local function stop(reason, report)
	if mode == "off" then
		return
	end
	mode = "off"
	vim.notify("Auto mode stopped: " .. reason, vim.log.levels.ERROR)
	notify_auto(report)
end

---Scope of `task`: the first directory below its project, or `misc` when it is stored without one.
local function scope_key(task)
	local depth = task.flat and #task.parts - 1 or #task.parts
	return task.project .. "\0" .. (depth >= 2 and task.parts[2] or "misc")
end

local function paused_paths()
	local result = {}
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		result[task.path] = paused(task)
	end
	return result
end

---Launches holding an auto slot, by task file. A launch holds one while it has no term yet or one of its terms has not
---ended; series also keeps it while a term of a paused task exists.
---@return table<string, neoplane.AutoLaunch>
local function occupied_slots()
	local retained = mode == "series" and paused_paths() or {}
	local result = {}
	for launch, items in pairs(launches) do
		if next(items) == nil or retained[launch.path] or vim.tbl_contains(vim.tbl_values(items), true) then
			result[launch.path] = launch
		end
	end
	return result
end

local function next_item(occupied)
	local active = require("neoplane.terms.artifacts.active")
	local scopes = {}
	local projects = vim.deepcopy(active.projects())
	for _, launch in pairs(occupied) do
		scopes[launch.scope] = true
	end
	for launch, items in pairs(launches) do
		if next(items) == nil then
			projects[launch.project] = true
		end
	end
	local eligible = vim.tbl_filter(function(item)
		return not occupied[item.task.path]
			and not active.has(item.task.path)
			and (mode == "max" or not scopes[scope_key(item.task)])
	end, M.upcoming())
	return vim.iter(eligible):find(function(item)
		return not projects[item.task.project]
	end) or eligible[1]
end

local advance

local function fail(launch, reason, report)
	launch.failed = true
	stop(string.format("step %s of %s: %s", launch.step, launch.path, reason), report)
end

---Release a launch left without any term. A launch that never had one is a failure when its step runs a terminal;
---otherwise it keeps its slot for a while, so that a step that changed nothing does not run again at once.
local function settle(launch, report)
	local items = launches[launch]
	if items == nil or next(items) ~= nil then
		return
	end
	if launch.terminal and not launch.started and not launch.failed then
		fail(launch, "no terminal started", report)
	end
	if launch.started or launch.failed then
		launches[launch] = nil
	elseif not launch.held then
		launch.held = true
		vim.defer_fn(function()
			launches[launch] = nil
			advance()
		end, 30000)
	end
end

local function start(item)
	local launch = {
		path = item.task.path,
		project = item.task.project,
		scope = scope_key(item.task),
		step = item.step.name,
	}
	launches[launch] = {}
	local ok, err = pcall(run, item, launch)
	if not ok then
		fail(launch, tostring(err))
	end
	settle(launch)
end

local function retire_paused()
	local paused_tasks = paused_paths()
	for launch, items in pairs(launches) do
		if paused_tasks[launch.path] then
			for item in pairs(items) do
				item.term:kill(true)
			end
		end
	end
end

advance = function()
	if mode == "off" or refreshing > 0 then
		return
	end
	local limit = positive_integer_option("max_parallel_flows")
	if M.is_unattended() then
		retire_paused()
	end
	local launched = false
	while mode ~= "off" do
		local occupied = occupied_slots()
		if vim.tbl_count(occupied) >= limit then
			break
		end
		local ok, result = pcall(function()
			local item = next_item(occupied)
			if item then
				start(item)
			end
			return item
		end)
		if not ok then
			return stop(tostring(result))
		end
		if result == nil then
			break
		end
		launched = true
	end
	if launched then
		notify_auto()
	end
end

---Advance once the task index reflects what is on disk now, such as what an ended term just wrote.
local function reconsider(report)
	notify_auto(report)
	if mode == "off" or refresh_scheduled then
		return
	end
	refresh_scheduled = true
	refreshing = refreshing + 1
	vim.schedule(function()
		refresh_scheduled = false
		require("neoplane.terms.artifacts.tasks").refresh(function()
			refreshing = refreshing - 1
			advance()
		end)
	end)
end

---Follow a term of an automatic launch, identified by `item.auto_launch`, in every mode including off. A `detach`
---with `dismissed` set, because the user ended a term that had not ended, dismisses the task.
---@param event table term event
---@param item table
function M.track(event, item)
	local launch = item.auto_launch
	if event.type == "create" then
		launches[launch] = launches[launch] or {}
		launches[launch][item] = true
		launch.started = launch.started or item.status ~= "preparing"
	elseif launches[launch] == nil then
		return
	elseif event.type == "detach" then
		if event.dismissed then
			dismissed[launch.path] = true
		end
		launches[launch][item] = nil
		if event.failure then
			fail(launch, event.failure)
		end
		settle(launch)
	elseif event.ended then
		launches[launch][item] = false
	else
		return
	end
	reconsider()
end

function M.rollback(item, report)
	local launch = item.auto_launch
	local items = launches[launch]
	if not items or items[item] == nil then
		return
	end
	items[item] = nil
	local ok, err = pcall(settle, launch, report)
	if not ok then
		report(err)
	end
	if next(items) == nil and (launch.started or launch.failed) then
		launches[launch] = nil
	end
	ok, err = pcall(reconsider, report)
	if not ok then
		report(err)
	end
end

local function set_mode(value)
	mode = value
	if not watching then
		watching = true
		require("neoplane.terms.artifacts.tasks").subscribe(advance)
	end
	reconsider()
end

---Select the auto mode with `vim.ui.select`; cancelling keeps the current one.
function M.auto_trigger_next()
	vim.ui.select({ "off", "series", "night", "max" }, { prompt = "Auto mode: " }, function(choice)
		if choice then
			set_mode(choice)
		end
	end)
end

---@return neoplane.AutoMode
function M.mode()
	return mode
end

---Whether the auto mode is any other than `off`.
---@return boolean
function M.is_enabled()
	return mode ~= "off"
end

---Whether auto mode runs without a human around: it ends the terms of tasks waiting for one and accepts the confirm
---prompts of the steps it starts.
---@return boolean
function M.is_unattended()
	return mode == "night" or mode == "max"
end

function M.auto_status()
	if mode == "off" then
		return
	end
	local active = require("neoplane.terms.artifacts.active")
	local occupied = occupied_slots()
	local names = {}
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		if active.has(task.path) or occupied[task.path] then
			table.insert(names, table.concat(task.parts, "/"))
		end
	end
	if #names == 0 then
		return "waiting for new tasks"
	end
	return "waiting for task " .. table.concat(names, ", ")
end

---@param listener fun()
---@return fun() unsubscribe
function M.subscribe_auto(listener)
	auto_listeners[listener] = true
	return function()
		auto_listeners[listener] = nil
	end
end

require("neoplane.terms.artifacts.active").subscribe(reconsider)

return M
