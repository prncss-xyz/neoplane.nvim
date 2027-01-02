local discovery = require("neoplane.helpers.discovery")
local lifecycle_source = require("neoplane.terms.artifacts.lifecycle_source")
local step_config = require("neoplane.terms.artifacts.steps")
local task_order = require("neoplane.terms.artifacts.task_order")
local text_lock = require("neoplane.helpers.text_lock")
local M = {}

local started = false
local startup_check
local startup_checked = false
local latest_presence_check
---@class neoplane.PresenceBatch
---@field variants table<integer, true|table> dispatch claims retained through handoff, or consumed variants without a claim
---@field observed_ready_as_follower? boolean survives refusal of the last pending variant

---Exempt triggers keep their dispatch progress and ready follower observations.
---@type table<string, true|integer|neoplane.PresenceBatch>
local fired = {}

---Task files auto mode no longer selects in this session.
---@type table<string, true>
local dismissed = {}

---@alias neoplane.AutoMode "off"|"merge"|"project"|"scope"|"max"|"isolate"

---@type neoplane.AutoMode
local mode = "off"

---@type table<neoplane.AutoMode, integer>
local admitted_tiers = { project = 1, scope = 2, max = 3 }

---@alias neoplane.StalledTerm "keep"|"discount"|"kill"

---@type neoplane.StalledTerm
local stalled_term = "keep"

---The task limit entered in this session, which replaces the configured `max_parallel_flows`.
---@type integer?
local max_parallel_flows

---One automatic launch, shared by every term it goes through.
---@class neoplane.AutoLaunch
---@field path string task file
---@field project string
---@field step string
---@field terminal? boolean whether the step runs a terminal
---@field started? boolean whether a term other than the preparing one was created
---@field held? boolean whether it keeps its task active for a while without ever having run a terminal
---@field failed? boolean
---@field unavailable? boolean a selected lifecycle step became unavailable before handoff
---@field presence? boolean whether this is a presence trigger
---@field starting? boolean whether its definitions are still being launched
---@field admitted_status? string status of the task when auto mode started the step, until the task stalls or leaves it

---Terms of each launch, with true for preparing or running and false for ended.
---@type table<neoplane.AutoLaunch, table<table, boolean>>
local launches = {}
local refreshing = 0
local refresh_scheduled = false
local fresh_barrier = false
local auto_listeners = {}
local isolation
local reconsider
local settle

---The latest pass of `advance` that may still start tasks. Ranking tasks can run the event loop, so a pass stops once a
---choice, the end of auto mode, a newer wake or a newer pass has replaced it.
---@type table?
local advance_pass

local function isolated(task)
	return require("neoplane.terms.artifacts.tasks").field(task.path, "isolate") == "true"
end

local function eligible(task)
	return isolated(task) == (mode == "isolate")
end

local function release_isolation(launch)
	if isolation == launch then
		isolation = nil
		reconsider(nil, true)
	end
end

---An immediate refusal without a pending or started term does not need a fresh index before trying another task.
local function release_unstarted_isolation(launch)
	if isolation == launch and not launch.started and next(launches[launch]) == nil then
		isolation = nil
	end
end

local function lock_path()
	return vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
end

local lock_pid_bytes = 32

local function decode_lock_pid(data)
	return tonumber(data) or 0
end

local function live_holder(path)
	local fd = vim.uv.fs_open(path, "r", 420)
	if not fd then
		return nil
	end
	local data = vim.uv.fs_read(fd, lock_pid_bytes, 0)
	vim.uv.fs_close(fd)
	return decode_lock_pid(data)
end

local function owns_lock()
	return live_holder(lock_path()) == vim.uv.os_getpid()
end

---Whether Neovim exits. Its wait for a merge still runs the event loop, where nothing new must start.
local function exiting()
	return vim.v.exiting ~= vim.NIL
end

local pending_lock_notification

local function schedule_on_lock()
	local callback = require("neoplane.config").on_lock
	-- This callback belongs to this acquisition, not the discovery pass or later ownership by the same PID.
	local acquisition = callback and {} or nil
	pending_lock_notification = acquisition
	if not acquisition then
		return
	end
	text_lock.schedule(function()
		if pending_lock_notification ~= acquisition then
			return
		end
		pending_lock_notification = nil
		if not exiting() and owns_lock() then
			local ok, err = pcall(callback)
			if not ok then
				vim.notify("on_lock failed: " .. tostring(err), vim.log.levels.ERROR)
			end
		end
	end)
end

local function read_holder(path)
	local data, opened = discovery.read(path, lock_pid_bytes)
	if opened then
		return decode_lock_pid(data)
	end
end

local function owned_by_other(current, pid)
	return current and current > 0 and current ~= pid and require("neoplane.helpers.process_alive")(current)
end

local function acquire()
	local path = lock_path()
	local pid = vim.uv.os_getpid()
	if discovery.is_async() and owned_by_other(read_holder(path), pid) then
		return false
	end
	-- Never acquire or remove a lock based on the asynchronous observation.
	local current = live_holder(path)
	if current == pid then
		return true
	end
	if owned_by_other(current, pid) then
		return false
	end
	if current then
		vim.uv.fs_unlink(path)
	end
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	local temporary = path .. "." .. pid
	assert(vim.fn.writefile({ tostring(pid) }, temporary) == 0, "Could not write auto lock: " .. temporary)
	local linked = vim.uv.fs_link(temporary, path)
	vim.uv.fs_unlink(temporary)
	local leading = live_holder(path) == pid
	if linked and leading then
		schedule_on_lock()
	end
	return leading
end

function M.release()
	local path = lock_path()
	if live_holder(path) ~= vim.uv.os_getpid() or vim.uv.fs_unlink(path) then
		pending_lock_notification = nil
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
	for _, step in ipairs(step_config.all()) do
		if step.auto ~= nil and not unconditional(step) then
			table.insert(result, step)
		end
	end
	return result
end

local function presence_source(step, task)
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
	if step.source ~= nil and step_config.is_lifecycle(step) then
		local selection = lifecycle_source.resolve(step, task.path)
		return selection and selection.path, selection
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

local function presence_key(task, step)
	return task.path .. "\0" .. step.name
end

local function check_presence(task)
	return not task.blocked
end

---Record lost readiness before yielding, even if this snapshot never finishes discovery.
local function reconcile_fired(tasks, steps)
	if next(fired) == nil then
		return
	end
	local retained = {}
	for _, task in ipairs(tasks) do
		if check_presence(task) then
			for _, step in ipairs(steps) do
				local key = presence_key(task, step)
				if fired[key] then
					local source, selection = presence_source(step, task)
					if source and not (selection and selection.markdown) then
						retained[key] = fired[key]
					end
				end
			end
		end
	end
	fired = retained
end

local function writable(step)
	return step.fork == "fork" or step.fork == "required"
end

---@return "handled"|"skipped"|"unavailable"|"refused"|"deferred"|"retry_links", integer? undispatched_variant, string? warning
local function trigger(step, task, source, selection, lookup, first_variant, dispatched_variants, dispatch)
	local paths = require("neoplane.terms.artifacts.paths")
	local async = discovery.is_async()
	local function link_revision()
		return async and paths.link_revision(task.project) or nil
	end
	local function checkout_context(revision)
		local checkouts = lookup.checkouts(source, revision)
		local branch = async and #checkouts == 1 and lookup.current_branch(checkouts[1]) or nil
		return checkouts, branch
	end
	local function source_refused()
		return selection and discovery.on_main(lifecycle_source.check, selection, owns_lock) ~= nil
	end
	local revision = link_revision()
	local checkouts, branch = checkout_context(revision)
	if revision ~= link_revision() then
		return "retry_links", first_variant
	end
	local function revalidate_checkouts()
		for _ = 1, 2 do
			local latest = link_revision()
			if revision == latest then
				return nil
			end
			local current, current_branch = checkout_context(latest)
			if latest == link_revision() then
				if branch ~= current_branch or not vim.deep_equal(checkouts, current) then
					return "retry_links"
				end
				revision = latest
				return nil
			end
		end
		return "deferred"
	end
	if #checkouts ~= 1 then
		if source_refused() then
			return "refused"
		end
		return "skipped",
			nil,
			string.format(
				"Auto step %s skipped for %s: expected one checkout, found %d%s",
				step.name,
				task.cwd,
				#checkouts,
				#checkouts > 0 and " (" .. table.concat(checkouts, ", ") .. ")" or ""
			)
	end
	local cwd = checkouts[1]
	local commands = require("neoplane.terms.artifacts.commands")
	local merge_queue = require("neoplane.terms.artifacts.merge_queue")
	local blocked_by_merge
	local ok, definitions = pcall(commands.for_file, {
		cwd = cwd,
		file = source,
		steps = { step },
		executables = false,
		first_variant = first_variant,
		dispatched_variants = dispatched_variants,
		presence = true,
		selection = selection,
		current_branch = async and function()
			return branch
		end or lookup.current_branch,
		checkouts = function()
			return checkouts
		end,
		blocks_writable = function(project)
			blocked_by_merge = merge_queue.blocks_writable(project)
			return blocked_by_merge
		end,
	})
	if async and blocked_by_merge then
		return "deferred"
	end
	-- A build error from a superseded checkout does not consume the trigger.
	local link_outcome = revalidate_checkouts()
	if link_outcome then
		return link_outcome, first_variant
	end
	if not ok then
		error(definitions, 0)
	end
	if #definitions == 0 then
		return source_refused() and "refused" or "unavailable"
	end
	for _, definition in ipairs(definitions) do
		local variant = definition.presence_variant
		definition.confirm = false
		definition.hidden = true
		definition.auto_step = true
		definition.presence_lock = selection and owns_lock or nil
		local outcome
		for _ = 1, 2 do
			link_outcome = revalidate_checkouts()
			if link_outcome then
				return link_outcome, variant
			end
			local marker_revision
			if async and writable(step) then
				marker_revision = merge_queue.marker_revision()
				if merge_queue.blocks_writable(task.project) then
					return "deferred"
				end
			end
			outcome = discovery.on_main(dispatch, commands, definition, variant, marker_revision, revision)
			if outcome ~= "recheck" then
				break
			end
		end
		if outcome ~= "dispatched" then
			return outcome == "refused" and "refused" or "deferred"
		end
	end
	return "handled"
end

local function positive_integer_option(name, default)
	local value = require("neoplane.config")[name]
	if value == nil then
		value = default
	end
	return require("neoplane.helpers.positive_integer")(value, name)
end

local advance
local apply_discount

---Update the merge queue in the instance holding the auto lock, and start its merges unless the mode is `off`. In `off`,
---an instance that does not hold the lock already leaves it to others.
local function process_merges(tasks)
	if exiting() then
		return
	end
	local merge_queue = require("neoplane.terms.artifacts.merge_queue")
	local processing = mode ~= "off"
	local leading
	if processing then
		leading = acquire()
	elseif discovery.is_async() then
		leading = read_holder(lock_path()) == vim.uv.os_getpid()
	else
		leading = owns_lock()
	end
	if leading then
		merge_queue.evaluate(tasks, processing and not isolation, discovery.is_async() and owns_lock or nil)
	end
end

---Fire presence-based auto steps for `tasks` in the instance holding the auto lock, in every mode, then process the
---merge queue and start the tasks the mode admits, in that order.
---At most `max_parallel_auto_steps` auto-step terminals run at once; a ready step beyond that keeps its unfired mark
---and starts in the order of the task paths once a slot frees.
---A writable step refused because its project has a queued or running merge keeps its fired mark as it was.
---@param tasks table[] indexed tasks
local function check(tasks)
	if fresh_barrier or exiting() then
		return
	end
	local pass = {}
	latest_presence_check = pass
	local function current()
		return latest_presence_check == pass
	end
	local steps = auto_steps()
	local async = discovery.is_async()
	reconcile_fired(tasks, steps)
	local merge_queue = require("neoplane.terms.artifacts.merge_queue")
	local leading = #steps > 0 and acquire()
	local limit = positive_integer_option("max_parallel_auto_steps", 4)
	local active = require("neoplane.terms.artifacts.active")
	local function deferred(task)
		return fresh_barrier
			or not eligible(task)
			or isolation
			or (
				mode == "isolate"
				and (active.any_busy() or active.is_busy(task.path) or merge_queue.is_waiting_for_lock())
			)
	end
	local ordered = vim.list_slice(tasks)
	table.sort(ordered, task_order.by_path)
	local next_fired = {}
	local attempted = {}
	local lookup
	for _, task in ipairs(ordered) do
		if check_presence(task) then
			for _, step in ipairs(steps) do
				local source, selection = presence_source(step, task)
				local key = presence_key(task, step)
				local tracked = not (selection and selection.markdown)
				if not tracked and discovery.on_main(lifecycle_source.check, selection) then
					source = nil
				end
				if not current() then
					return
				end
				local entry = tracked and fired[key] or nil
				local batch = type(entry) == "table" and entry or nil
				local variants = batch and batch.variants
				local variant_count = #(step.variants or { false })
				local first_variant = type(entry) == "number" and entry + 1 or 1
				while variants and variants[first_variant] do
					first_variant = first_variant + 1
				end
				local partial = type(entry) == "number" or (variants and next(variants) ~= nil)
				local completed = entry == true
					or (batch and (first_variant > variant_count or (not partial and batch.observed_ready_as_follower)))
				if source and deferred(task) then
					next_fired[key] = entry
				elseif source and not completed and writable(step) and merge_queue.blocks_writable(task.project) then
					next_fired[key] = entry
				elseif source then
					if not leading or completed then
						if not leading and batch and partial then
							batch.observed_ready_as_follower = true
						end
						next_fired[key] = (not batch or partial) and entry or (tracked and true or nil)
					elseif partial or active.auto_step_count() < limit then
						batch = selection and tracked and (batch or { variants = {} }) or nil
						variants = batch and batch.variants
						if batch then
							fired[key] = batch
						end
						local launch
						local function dispatch(commands, definition, index, marker_revision, link_revision)
							if not current() or (not launch and deferred(task)) then
								return "deferred"
							end
							if
								async
								and (
									not owns_lock()
									or (writable(step) and merge_queue.has_running_merge(task.project))
									or (index == 1 and active.auto_step_count() >= limit)
								)
							then
								return "deferred"
							end
							if
								link_revision
								and link_revision
									~= require("neoplane.terms.artifacts.paths").link_revision(task.project)
							then
								return "recheck"
							end
							if marker_revision and marker_revision ~= merge_queue.marker_revision() then
								return "recheck"
							end
							if definition.task_path ~= task.path then
								return "refused"
							end
							-- Publish pending variants before a callback can start a new check.
							if variants and variants[index] then
								return "dispatched"
							end
							local reserve = mode == "isolate" and not launch
							if reserve then
								launch = {
									path = task.path,
									project = task.project,
									step = step.name,
									presence = true,
									starting = true,
								}
								isolation = launch
								launches[launch] = {}
							end
							if launch then
								definition.auto_launch = launch
								launch.terminal = commands.has_terminal(definition)
							end
							local claim = variants and {} or nil
							local refused
							if selection then
								definition.on_source_refused = function()
									refused, attempted[key] = true, true
									if variants and variants[index] == claim then
										variants[index] = nil
									end
								end
							end
							if variants then
								variants[index] = claim
							elseif tracked then
								fired[key] = index
							end
							if commands.run(definition) == false or refused then
								if reserve then
									release_unstarted_isolation(launch)
								end
								return "refused"
							end
							return "dispatched"
						end
						lookup = lookup or require("neoplane.terms.artifacts.paths").checkout_lookup(async)
						local ok, result, retried_variant, warning
						while current() do
							local undispatched_variant
							ok, result, undispatched_variant, warning =
								pcall(trigger, step, task, source, selection, lookup, first_variant, variants, dispatch)
							if not ok or result ~= "retry_links" then
								break
							end
							-- Retry once at this offset; a later check can continue after the last dispatch.
							if retried_variant == undispatched_variant then
								result = "deferred"
								break
							end
							retried_variant = undispatched_variant
							first_variant = undispatched_variant
						end
						if result == "refused" then
							attempted[key] = true
						end
						if not ok or result ~= "unavailable" then
							-- Templates and dispatch can change checkout state for later triggers.
							lookup = nil
						end
						if launch then
							launch.starting = false
							settle(launch)
						end
						if not current() then
							return
						end
						if not ok then
							discovery.on_main(
								vim.notify,
								string.format("Auto step %s failed for %s: %s", step.name, task.cwd, result),
								vim.log.levels.ERROR
							)
						elseif warning then
							discovery.on_main(vim.notify, warning, vim.log.levels.WARN)
						end
						if not current() then
							return
						end
						if batch then
							-- Non-source failures and ordinary skips still consume the ready trigger.
							if not ok or result == "unavailable" or result == "skipped" then
								for index = 1, variant_count do
									variants[index] = variants[index] or true
								end
							end
							next_fired[key] = batch
						elseif tracked then
							if ok and result == "deferred" then
								next_fired[key] = fired[key]
							else
								next_fired[key] = true
							end
						end
					end
				end
			end
		end
	end
	if not current() then
		return
	end
	fired = next_fired
	if fresh_barrier then
		return
	end
	process_merges(tasks)
	discovery.on_main(advance, attempted, current)
end

---Check a supplied task snapshot now, independently of the startup scan.
function M.check(tasks)
	startup_check = nil
	startup_checked = started
	return check(tasks)
end

local function check_at_startup(tasks)
	if startup_check and startup_check.tasks == tasks then
		startup_check.again = true
		return
	end
	local scan = { tasks = tasks }
	startup_check = scan
	discovery.run(function()
		check(tasks)
	end, function()
		return startup_check == scan and not fresh_barrier and not exiting() and mode == "off"
	end, function(ok, err)
		if startup_check ~= scan then
			return
		end
		startup_check = nil
		if ok == nil then
			return
		end
		startup_checked = not (ok and scan.again)
		if not ok then
			vim.notify("Startup task discovery failed: " .. tostring(err), vim.log.levels.ERROR)
		elseif scan.again then
			M.wake()
		end
	end)
end

---Reconsider everything `M.check` does for the indexed tasks, without the presence-based steps before `M.start`.
function M.wake()
	if fresh_barrier or exiting() then
		return
	end
	advance_pass = nil
	apply_discount()
	local tasks = require("neoplane.terms.artifacts.tasks").get()
	if started then
		if not startup_checked and mode == "off" then
			return check_at_startup(tasks)
		end
		return M.check(tasks)
	end
	process_merges(tasks)
	advance()
end

---Follow the task index. Every subscription uses `M.wake`, so merges always precede the tasks they compete with.
---The lock is released on `VimLeave`, once every `VimLeavePre` callback has returned, including the wait for a merge.
local function watch()
	require("neoplane.terms.artifacts.tasks").subscribe(M.wake)
	vim.api.nvim_create_autocmd("VimLeave", {
		group = vim.api.nvim_create_augroup("neoterm-auto-lock", { clear = true }),
		callback = M.release,
	})
end

function M.start()
	if started then
		return
	end
	started = true
	for _, step in ipairs(step_config.all()) do
		if step.auto ~= nil and unconditional(step) then
			vim.notify(
				string.format("Step %s has an empty auto and no source; it will not auto-trigger", step.name),
				vim.log.levels.WARN
			)
		end
	end
	watch()
	require("neoplane.terms.artifacts.active").subscribe_auto_steps(vim.schedule_wrap(M.wake))
	require("neoplane.terms.artifacts.tasks").start()
end

local function default_checkout(task)
	local config = require("neoplane.config")
	return require("neoplane.terms.artifacts.paths").checkout(task.project, config.default_branches[1])
end

local function unblocks(status)
	local blocking = require("neoplane.config").tasks.blocking
	return blocking ~= nil and vim.tbl_contains(blocking.unblock, status)
end

local function settled(task)
	return unblocks(task.logical_status)
end

---Whether `task` waits for a human or for another task: in review, or blocked by a reason or a dependency.
local function paused(task)
	local blocking = require("neoplane.config").tasks.blocking
	return task.status == "review"
		or task.blocked
		or task.dependency_blocked
		or (blocking ~= nil and task.logical_status == blocking.status)
end

local function step_selector(attempted)
	local commands = require("neoplane.terms.artifacts.commands")
	local lookup = commands.lookup()
	local validated = false
	local function auto_step(task)
		if dismissed[task.path] or paused(task) or settled(task) then
			return nil
		end
		if not validated then
			step_config.all()
			validated = true
		end
		local cwd = default_checkout(task)
		for _, step in ipairs(require("neoplane.config").steps or {}) do
			if not (attempted and attempted[presence_key(task, step)]) then
				local selection = step.source ~= nil and lifecycle_source.select(step, task.path) or nil
				local file = selection and selection.path or step.source == nil and task.path
				if
					file
					and commands.is_enabled({
						cwd = cwd,
						file = file,
						step = step,
						variant = (step.variants or {})[1],
						selection = selection,
						current_branch = lookup.current_branch,
						checkouts = lookup.checkouts,
						blocks_writable = lookup.blocks_writable,
					})
				then
					return { step = step, file = file, selection = selection }
				end
			end
		end
	end
	return { select = auto_step, resolve = lookup.checkouts, rank = commands.eligibility(lookup) }
end

---Steps auto mode would run, in task order. Only the tasks that have one are ranked, and a step that cannot be checked
---does not count in the rank of its task.
---@param accepts? fun(task: table): boolean leaves a task out before its step is looked up, which reads Git
local function select_upcoming(accepts, attempted)
	local selector = step_selector(attempted)
	local selected, latest_steps = {}, {}
	local tasks = vim.tbl_filter(function(task)
		selected[task] = (accepts == nil or accepts(task)) and selector.select(task) or nil
		return selected[task] ~= nil
	end, require("neoplane.terms.artifacts.tasks").get())
	for _, task in ipairs(tasks) do
		latest_steps[task.path] = selector.rank(task)
	end
	task_order.sort(tasks, latest_steps)
	local agent = require("neoplane.agent_selection").default()
	return vim.tbl_map(function(task)
		local entry = selected[task]
		local step, file = entry.step, entry.file
		local checkouts = selector.resolve(file)
		local variants = step.variants or {}
		return {
			task = task,
			step = step,
			variant = vim.tbl_contains(variants, agent) and agent or variants[1],
			file = file,
			selection = entry.selection,
			checkouts = checkouts,
			cwd = #checkouts <= 1 and (checkouts[1] or default_checkout(task)) or nil,
		}
	end, tasks)
end

---Steps auto mode would run, in task order with each parent after its subtasks, before its limits apply; dismissed tasks
---have none. `checkouts` lists every checkout matching `file`; `cwd` is the one the step runs in, nil when that is
---ambiguous.
---@return { task: table, step: table, variant?: string, file: string, checkouts: string[], cwd?: string }[]
function M.upcoming()
	return task_order.subtasks_first(select_upcoming())
end

local function run(item, launch)
	local commands = require("neoplane.terms.artifacts.commands")
	local reason = item.selection and lifecycle_source.check(item.selection)
	if reason then
		return commands.refuse({ name = item.step.name, auto_launch = launch }, reason)
	end
	if not item.cwd then
		local ambiguity = "Expected at most one checkout for "
			.. item.file
			.. ", found "
			.. table.concat(item.checkouts, ", ")
		if item.selection then
			return commands.refuse({ name = item.step.name, auto_launch = launch }, ambiguity)
		end
		error(ambiguity)
	end
	local step = vim.deepcopy(item.step)
	step.variants = item.variant and { item.variant } or nil
	local definitions = commands.for_file({
		cwd = item.cwd,
		file = item.file,
		steps = { step },
		selection = item.selection,
		executables = false,
	})
	local definition = definitions[1]
	if not definition or definition.task_path ~= item.task.path then
		local reason = item.selection and lifecycle_source.check(item.selection)
		return commands.refuse({ name = step.name, auto_launch = launch }, reason or "the step is no longer available")
	end
	if launch then
		definition.hidden = true
		definition.auto_launch = launch
		launch.terminal = commands.has_terminal(definition)
	end
	return commands.run(definition)
end

---@param item? { task: table, step: table, variant?: string, file: string, checkouts: string[], cwd?: string } an entry of `M.upcoming()`
local function run_once(item)
	if not item then
		vim.notify("No auto task")
		return
	end
	if run(item) ~= false then
		return item.task
	end
end

---Run the first upcoming auto step once, in any mode and whatever is active. Its terminal counts as a manual one.
---@return table? task
function M.trigger_next()
	return run_once(M.upcoming()[1])
end

---Run the upcoming auto step of the task file `path` once, as `trigger_next` does for the first one.
---@param path string
---@return table? task
function M.trigger_task(path)
	return run_once(select_upcoming(function(task)
		return task.path == path
	end)[1])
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
	advance_pass = nil
	vim.notify("Auto mode stopped: " .. reason, vim.log.levels.ERROR)
	notify_auto(report)
end

---Forget the status a task had when auto mode started its step, once the task stalls or leaves that status.
local function expire_admissions()
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		for launch in pairs(launches) do
			if launch.path == task.path and (paused(task) or task.status ~= launch.admitted_status) then
				launch.admitted_status = nil
			end
		end
	end
end

---Tasks whose retained terms are discounted: under that policy, those that cannot be worked on, because they are stalled
---or their status is `review`, a later one or one that unblocks dependents. A task auto mode started in such a status
---counts until it stalls or its status changes.
---@return table<string, boolean>
local function discounted_paths()
	if stalled_term ~= "discount" then
		return {}
	end
	local admitted = {}
	for launch in pairs(launches) do
		if launch.admitted_status then
			admitted[launch.path] = true
		end
	end
	local order = require("neoplane.terms.artifacts.statuses").order()
	local review = order.review or math.huge
	local result = {}
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		result[task.path] = not admitted[task.path]
			and (paused(task) or (order[task.status] or 0) >= review or unblocks(task.status))
	end
	return result
end

---Whether the isolation reservation is that of a lifecycle step with only discounted terms left. A launch still starting
---and a step started by a presence trigger keep theirs.
local function isolation_is_discounted()
	return isolation ~= nil
		and not isolation.presence
		and not isolation.starting
		and not require("neoplane.terms.artifacts.active").occupies(isolation.path)
end

---Bring the discounted terms up to date with the task index, and drop an isolation reservation that only discounted
---terms are left to keep, unless its launch is still starting. `M.wake` then reconsiders presence triggers, merges and
---tasks in that order; `start` calls this only to count the task it starts.
apply_discount = function()
	expire_admissions()
	local changed = require("neoplane.terms.artifacts.active").set_discounted(discounted_paths())
	if isolation_is_discounted() then
		isolation = nil
	end
	if changed then
		notify_auto()
	end
end

---Preference of a new task: 1 in a project without any active task, 2 in such a scope, 3 elsewhere.
---@param occupancy { projects: table<string, true>, scopes: table<string, true> }
local function tier(task, occupancy)
	local scope = require("neoplane.terms.artifacts.paths").scope(task.path, task.project)
	return not occupancy.projects[task.project] and 1 or not occupancy.scopes[scope] and 2 or 3
end

---The step to start next: the first in task order among the most preferred tasks. A parent waits while the mode could
---start one of its subtasks, except one that is already active outside `isolate`.
local function next_item(limit, attempted)
	local active = require("neoplane.terms.artifacts.active")
	local function available(task)
		for launch in pairs(launches) do
			if launch.path == task.path and launch.held then
				return false
			end
		end
		return eligible(task) and not active.is_busy(task.path)
	end
	local isolate = mode == "isolate"
	local occupancy = active.occupancy()
	local last_tier = occupancy.count < limit and admitted_tiers[mode] or 0
	local tiers = {}
	local items = select_upcoming(function(task)
		if not available(task) then
			return false
		end
		tiers[task] = (isolate or active.occupies(task.path)) and 0 or tier(task, occupancy)
		return tiers[task] <= last_tier
	end, attempted)
	local subtasks = task_order.subtask_counts(items)
	local best
	for _, item in ipairs(items) do
		local task = item.task
		local waits = subtasks[task.cwd] and (isolate or tiers[task] > 0)
		if not waits and (best == nil or tiers[task] < tiers[best.task]) then
			best = item
		end
	end
	return best
end

local function fail(launch, reason, report)
	launch.failed = true
	stop(string.format("step %s of %s: %s", launch.step, launch.path, reason), report)
end

---Forget `launch`, which stops occupying its task apart from its terms.
local function release(launch, report)
	release_isolation(launch)
	launches[launch] = nil
	require("neoplane.terms.artifacts.active").remove(launch.path, launch, report)
end

---Release a launch left without any term. A launch that never had one is a failure when its step runs a terminal;
---otherwise it keeps its task active for a while, so that a step that changed nothing does not run again at once.
settle = function(launch, report)
	local items = launches[launch]
	if items == nil or launch.starting then
		return
	end
	if not vim.tbl_contains(vim.tbl_values(items), true) then
		release_isolation(launch)
	end
	if next(items) ~= nil then
		return
	end
	if launch.presence then
		launches[launch] = nil
		return
	end
	if
		launch.terminal
		and not launch.started
		and not launch.failed
		and not launch.cancelled
		and not launch.unavailable
	then
		fail(launch, "no terminal started", report)
	end
	if launch.started or launch.failed or launch.cancelled or launch.unavailable then
		release(launch, report)
	elseif not launch.held then
		launch.held = true
		require("neoplane.terms.artifacts.active").set_busy(launch.path, launch, false)
		vim.defer_fn(function()
			release(launch)
			reconsider()
		end, 30000)
	end
end

---Run the step of `item`, whose task is active from now on: by the launch until a term of it starts a job, then by
---that term.
local function start(item)
	local active = require("neoplane.terms.artifacts.active")
	local launch = {
		path = item.task.path,
		project = item.task.project,
		step = item.step.name,
		starting = true,
		admitted_status = item.task.status,
	}
	-- Reserving and releasing a known ambiguous source would wake another scheduling pass without changing its eligibility.
	local can_prepare = item.cwd ~= nil or not item.selection
	launches[launch] = {}
	if mode == "isolate" and can_prepare then
		isolation = launch
	end
	local ok, err = pcall(function()
		if can_prepare then
			active.add(launch.path, launch.project, launch)
			apply_discount()
		end
		run(item, launch)
	end)
	if not ok then
		fail(launch, tostring(err))
	end
	launch.starting = false
	if launch.unavailable then
		release_unstarted_isolation(launch)
	end
	settle(launch)
	if isolation == launch and isolation_is_discounted() then
		reconsider()
	end
	return launch.unavailable
end

---End the terms auto mode started for tasks waiting for a human or another task.
local function retire_paused()
	local paused_tasks = {}
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		paused_tasks[task.path] = paused(task)
	end
	for launch, items in pairs(launches) do
		if not launch.presence and paused_tasks[launch.path] then
			for item in pairs(items) do
				item.term:kill(true)
			end
		end
	end
end

advance = function(attempted, current)
	if
		(current and not current())
		or refreshing > 0
		or exiting()
		or require("neoplane.terms.artifacts.merge_queue").is_waiting_for_lock()
	then
		return
	end
	local active = require("neoplane.terms.artifacts.active")
	if stalled_term == "kill" then
		retire_paused()
	end
	if
		fresh_barrier
		or isolation
		or (mode == "isolate" and active.any_busy())
		or (mode ~= "isolate" and not admitted_tiers[mode])
	then
		return
	end
	local limit = mode ~= "isolate"
			and require("neoplane.helpers.positive_integer")(M.max_parallel_flows(), "max_parallel_flows")
		or 0
	local launched = false
	local pass = {}
	advance_pass = pass
	attempted = attempted or {}
	while advance_pass == pass and not fresh_barrier and (admitted_tiers[mode] or mode == "isolate") do
		local ok, result, refused = pcall(function()
			local item = next_item(limit, attempted)
			if
				item
				and advance_pass == pass
				and (not current or current())
				and not fresh_barrier
				and not isolation
				and (mode ~= "isolate" or not active.any_busy())
			then
				local unavailable = start(item)
				if item.selection or unavailable then
					attempted[presence_key(item.task, item.step)] = true
				end
				return item, unavailable
			end
		end)
		if not ok then
			return stop(tostring(result))
		end
		if result == nil then
			break
		end
		launched = launched or not refused
		if mode == "isolate" and not refused then
			break
		end
	end
	if launched then
		notify_auto()
	end
end

reconsider = function(report, force)
	if force then
		fresh_barrier = true
	end
	notify_auto(report)
	if mode == "off" and stalled_term == "keep" and not force or refresh_scheduled then
		return
	end
	refresh_scheduled = true
	refreshing = refreshing + 1
	vim.schedule(function()
		refresh_scheduled = false
		require("neoplane.terms.artifacts.tasks").refresh(function()
			refreshing = refreshing - 1
			if refreshing == 0 then
				local wake = fresh_barrier
				fresh_barrier = false
				if wake then
					M.wake()
				else
					advance()
				end
			end
		end)
	end)
end

---Follow a term of an automatic launch, identified by `item.auto_launch`, in every mode including off. A `detach` or
---`restart_failed` with `dismissed` set, because the user ended a term that had not ended, dismisses the task.
---@param event table term event
---@param item table
function M.track(event, item)
	local launch = item.auto_launch
	if event.type == "preparing" or event.type == "create" then
		launches[launch] = launches[launch] or {}
		launches[launch][item] = true
		if item.status ~= "preparing" then
			launch.started = true
			require("neoplane.terms.artifacts.active").remove(launch.path, launch)
		end
	elseif event.type == "detach" and launches[launch] then
		launch.cancelled = launch.cancelled or event.cancelled
		if event.dismissed and not launch.presence then
			dismissed[launch.path] = true
		end
		if event.restarting then
			launches[launch][item] = true
			return
		end
		launches[launch][item] = nil
		if event.failure and not launch.presence then
			fail(launch, event.failure)
		end
		settle(launch)
	elseif event.type == "status" and launches[launch] then
		launches[launch][item] = not event.ended
		settle(launch)
	elseif event.type == "restart_failed" and launches[launch] then
		if event.dismissed and not launch.presence then
			dismissed[launch.path] = true
		end
		launches[launch][item] = nil
		settle(launch)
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
	ok, err = pcall(reconsider, report)
	if not ok then
		report(err)
	end
end

---Follow the task index and reconsider what runs, after a choice changed what auto mode may do.
---@param force? boolean
local function apply_choice(force)
	advance_pass = nil
	watch()
	reconsider(nil, force)
end

---Select one of `values` with `vim.ui.select`, then apply it at once; cancelling changes nothing.
local function pick(prompt, values, apply)
	vim.ui.select(values, { prompt = prompt }, function(choice)
		if choice then
			apply_choice(apply(choice))
		end
	end)
end

---Select the auto mode with `vim.ui.select`; cancelling keeps the current one.
function M.auto_trigger_next()
	pick("Auto mode: ", { "off", "merge", "project", "scope", "max", "isolate" }, function(choice)
		local leaving_isolate = mode == "isolate" and choice == "off"
		if choice ~= mode then
			startup_check = nil
		end
		mode = choice
		return leaving_isolate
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

function M.select_stalled_term()
	pick("Stalled term: ", { "keep", "discount", "kill" }, function(choice)
		stalled_term = choice
		if choice ~= "discount" then
			require("neoplane.terms.artifacts.active").set_discounted({})
		end
	end)
end

---@return neoplane.StalledTerm
function M.stalled_term()
	return stalled_term
end

---The task limit in effect: the one entered in this session, else the configured `max_parallel_flows`, which is
---returned unchecked and is nil when unset.
---@return any
function M.max_parallel_flows()
	if max_parallel_flows == nil then
		return require("neoplane.config").max_parallel_flows
	end
	return max_parallel_flows
end

---Enter the task limit of this session with `vim.ui.input`, then apply it at once; cancelling or entering nothing
---keeps the current one, and so does anything but a positive integer, which is reported.
function M.input_max_parallel_flows()
	local current = M.max_parallel_flows()
	vim.ui.input({ prompt = "Max parallel flows: ", default = current and tostring(current) }, function(input)
		local text = vim.trim(input or "")
		if text == "" then
			return
		end
		local value = text:match("^%d+$") and tonumber(text)
		if not value or value < 1 then
			vim.notify("max_parallel_flows must be a positive integer, got " .. text, vim.log.levels.ERROR)
			return
		end
		max_parallel_flows = value
		apply_choice()
	end)
end

function M.auto_status()
	if mode == "off" then
		return
	end
	local active = require("neoplane.terms.artifacts.active")
	local names = {}
	for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
		if active.occupies(task.path) then
			table.insert(names, table.concat(task.parts, "/"))
		end
	end
	if #names == 0 then
		return mode == "merge" and "waiting for new merges" or "waiting for new tasks"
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
