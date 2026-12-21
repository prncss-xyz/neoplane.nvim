local M = {}

local started = false
local fired = {}
local enabled = false
local pending = {}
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

local function alive(pid)
	local ok, err = vim.uv.kill(pid, 0)
	return ok ~= nil or not tostring(err):find("ESRCH", 1, true)
end

local function acquire()
	local path = lock_path()
	local pid = vim.uv.os_getpid()
	local current = holder(path)
	if current == pid then
		return true
	end
	if current and current > 0 and alive(current) then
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
	assert(type(value) == "number" and value >= 1 and value % 1 == 0, name .. " must be a positive integer")
	return value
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
	return blocking ~= nil
		and (task.logical_status == blocking.status or vim.tbl_contains(blocking.unblock, task.logical_status))
end

---Auto steps `trigger_next` would run, in execution order. `checkouts` lists every checkout
---matching `file`; `cwd` is the one the step runs in, nil when that is ambiguous.
---@return { task: table, step: table, variant?: string, file: string, checkouts: string[], cwd?: string }[]
function M.upcoming()
	local paths = require("neoplane.terms.artifacts.paths")
	local commands = require("neoplane.terms.artifacts.commands")
	local resolve = paths.checkout_resolver()
	local branches = {}
	local function current_branch(checkout)
		branches[checkout] = branches[checkout] or { paths.current_branch(checkout) }
		return branches[checkout][1]
	end
	local validated = false
	local function auto_step(task)
		if task.blocked or settled(task) then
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
			})
		end)
	end
	local selected = {}
	return vim.tbl_map(
		function(task)
			local step = assert(selected[task])
			local file = auto_file(task, step)
			local checkouts = resolve(file)
			return {
				task = task,
				step = step,
				variant = (step.variants or {})[1],
				file = file,
				checkouts = checkouts,
				cwd = #checkouts <= 1 and (checkouts[1] or default_checkout(task)) or nil,
			}
		end,
		require("neoplane.terms.artifacts.tasks").auto_tasks(function(task)
			selected[task] = auto_step(task)
			return selected[task] ~= nil
		end)
	)
end

---Run the first upcoming auto step whose task satisfies `predicate`, starting its terminal in the background when
---`hidden`.
---@param predicate? fun(task: table): boolean
---@param hidden? boolean
---@return table? task
function M.trigger_next(predicate, hidden)
	local item = vim.iter(M.upcoming()):find(function(candidate)
		return predicate == nil or predicate(candidate.task)
	end)
	if not item then
		if predicate == nil then
			vim.notify("No auto task")
		end
		return
	end
	assert(
		item.cwd,
		"Expected at most one checkout for " .. item.file .. ", found " .. table.concat(item.checkouts, ", ")
	)
	local step = vim.deepcopy(item.step)
	step.variants = item.variant and { item.variant } or nil
	local commands = require("neoplane.terms.artifacts.commands")
	local definitions = commands.for_file({ cwd = item.cwd, file = item.file, steps = { step }, executables = false })
	assert(#definitions == 1, "Expected one definition for " .. step.name .. " on " .. item.file)
	definitions[1].hidden = hidden
	commands.run(definitions[1])
	return item.task
end

local function notify_auto()
	for listener in pairs(auto_listeners) do
		listener()
	end
end

local function advance(force)
	if not enabled then
		return
	end
	local limit = positive_integer_option("max_parallel_flows")
	local occupied = vim.deepcopy(require("neoplane.terms.artifacts.active").projects())
	for _, project in pairs(pending) do
		occupied[project] = true
	end
	local busy = vim.tbl_count(occupied)
	local launched = false
	while busy < limit do
		local ok, result = pcall(M.trigger_next, function(task)
			return not occupied[task.project]
		end, true)
		if not ok then
			vim.notify("Auto mode stopped: " .. tostring(result), vim.log.levels.ERROR)
			enabled = false
			break
		end
		if result == nil then
			break
		end
		launched = true
		busy = busy + 1
		occupied[result.project] = true
		pending[result.path] = result.project
		vim.defer_fn(function()
			if pending[result.path] then
				pending[result.path] = nil
				advance()
			end
		end, 30000)
	end
	if launched or not enabled or force then
		notify_auto()
	end
end

function M.auto_trigger_next()
	enabled = not enabled
	if not watching then
		watching = true
		require("neoplane.terms.artifacts.tasks").subscribe(advance)
	end
	if enabled then
		advance(true)
	else
		pending = {}
		notify_auto()
	end
end

function M.is_enabled()
	return enabled
end

function M.auto_status()
	if enabled then
		local active = require("neoplane.terms.artifacts.active")
		local names = {}
		for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
			if active.has(task.path) or pending[task.path] then
				table.insert(names, table.concat(task.parts, "/"))
			end
		end
		if #names == 0 then
			return "waiting for new tasks"
		end
		return "waiting for task " .. table.concat(names, ", ")
	end
end

---@param listener fun()
---@return fun() unsubscribe
function M.subscribe_auto(listener)
	auto_listeners[listener] = true
	return function()
		auto_listeners[listener] = nil
	end
end

require("neoplane.terms.artifacts.active").subscribe(function()
	for _, path in ipairs(vim.tbl_keys(pending)) do
		if require("neoplane.terms.artifacts.active").has(path) then
			pending[path] = nil
		end
	end
	notify_auto()
	vim.schedule(advance)
end)

return M
