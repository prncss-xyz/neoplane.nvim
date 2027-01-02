local M = {}

local create_history = require("neoplane.terms.history").create_history
local Term = require("neoplane.terms.create_term")
local config = require("neoplane.config")
local get_query_fn = require("neoplane.terms.get_query_fn").get_query_fn
local utils = require("neoplane.terms.sort_utils")
local commands = require("neoplane.terms.get_commands")
local get_commands = commands.get_commands
local format_item = require("neoplane.terms.format_item").format_item
local create_pseudo_terminal = require("neoplane.terms.pseudo_terminal").create
local create_input_term = require("neoplane.terms.input_term").create
local start_guard = require("neoplane.terms.start_guard")
local text_lock = require("neoplane.helpers.text_lock")

local history = create_history("instance_count")
local instance_owners = {}
local listeners = {}
local next_listener_id = 0
local working_count = 0
local reported_working = false

local function set_working(item, working)
	if (item.working_counted == true) ~= working then
		item.working_counted = working
		working_count = working_count + (working and 1 or -1)
		assert(working_count >= 0, "Working terminal count cannot be negative")
	end
end

local function available_instance(requested_instance)
	if requested_instance then
		assert(not instance_owners[requested_instance], "Terminal instance number is already in use")
	end
	local instance_count = requested_instance or 1
	while instance_owners[instance_count] do
		instance_count = instance_count + 1
	end
	return instance_count
end

local function reserve_instance(item, requested_instance)
	local instance_count = available_instance(requested_instance)
	instance_owners[instance_count] = item
	item.instance_count = instance_count
end

local function release_instance(item)
	if instance_owners[item.instance_count] == item then
		instance_owners[item.instance_count] = nil
	end
end

---Give a term that starts again after its number was freed the same number, or another one when that is taken.
local function reclaim_instance(item)
	local owner = instance_owners[item.instance_count]
	if owner ~= item then
		reserve_instance(item, not owner and item.instance_count or nil)
	end
end

local function subscribe(listener)
	next_listener_id = next_listener_id + 1
	local id = next_listener_id
	listeners[id] = listener
	return function()
		listeners[id] = nil
	end
end

---Call `listener` on every term event.
---@type fun(listener: fun(event: table, item: table)): fun()
M.subscribe = subscribe

local artifact
artifact = create_pseudo_terminal(function()
	artifact.changed = nil
	history.insert(artifact)
end)
artifact.artifact = true
artifact.instance_count = 1
artifact.status = "idle"
instance_owners[1] = artifact
history.insert(artifact)

---@class neoplane.StatusToken
---@field detached? boolean whether the term detached since

---Set the status of `item` with a new `neoplane.StatusToken`, which cancels an `on_status` still to come for the last one.
local function set_status(item, status)
	item.status = status
	item.term.status_changed_at = os.time()
	item.status_token = {}
end

---@return boolean? unseen whether `config.on_status` must be called for a new status
local function apply_event(event, item)
	if event.type == "preparing" or event.type == "create" then
		if item.status == "killed" then
			set_status(item, "idle")
		end
		reclaim_instance(item)
		history.insert(item)
	elseif event.type == "focus" then
		item.changed = nil
		history.insert(item)
	elseif event.type == "status" then
		set_working(item, event.value == "working")
		if event.value ~= item.status then
			set_status(item, event.value)
			if event.visible == true or item.term:is_in_view() then
				item.changed = nil
			elseif not event.closing then
				item.changed = true
				return true
			end
		end
	elseif event.type == "url" then
		for _, url in ipairs(item.term.url) do
			if url == event.value then
				return
			end
		end
		table.insert(item.term.url, event.value)
	elseif event.type == "processing" then
		item.processing = event.value or nil
	elseif event.type == "title" then
		item.title = event.value ~= "" and event.value or nil
	elseif event.type == "cwd" and item.status ~= "preparing" then
		history.insert(item)
	elseif event.type == "detach" then
		set_working(item, false)
		if item.status_token then
			item.status_token.detached = true
		end
		local current = history.find(function(candidate)
			return candidate.instance_count == item.instance_count
		end)
		if current == item then
			history.purge(item.instance_count)
		end
		if event.pending then
			release_instance(item)
		else
			vim.schedule(function()
				local replacement = history.find(function(candidate)
					return candidate.instance_count == item.instance_count
				end)
				if replacement ~= item then
					release_instance(item)
				end
			end)
		end
	end
end

---Keep the task of `item` active from its creation until it detaches, or until the restart that a `detach` with
---`restarting` announces fails, and busy while its job has not ended.
local function track_task(event, item)
	if not item.task_path then
		return
	end
	local active = require("neoplane.terms.artifacts.active")
	if event.type == "preparing" or event.type == "create" then
		if event.prepared then
			active.retain(item.task_path, item)
		else
			active.add(item.task_path, item.task_project, item, event.type == "create")
		end
	elseif event.type == "detach" and not event.restarting or event.type == "restart_failed" then
		active.remove(item.task_path, item)
	elseif event.type == "status" then
		active.set_busy(item.task_path, item, not event.ended)
		if event.ended or event.value == "success" or event.value == "failure" then
			active.release_auto_step(item)
		end
	end
	if item.auto_launch then
		require("neoplane.terms.artifacts.auto").track(event, item)
	end
end

---Apply `event` everywhere before calling the user's callbacks, which can close or restart the term: what they cause is
---then reported after `event`, and a status they replaced is not notified.
local function notify(event, item)
	local unseen = apply_event(event, item)
	local token = item.status_token
	track_task(event, item)
	for _, listener in pairs(listeners) do
		pcall(listener, event, item)
	end
	local working = M.has_working()
	if working ~= reported_working then
		reported_working = working
		if config.on_working_change then
			config.on_working_change(working)
		end
	end
	if not unseen then
		return
	end
	local function report()
		if item.status_token == token then
			config.on_status(item)
		end
	end
	if event.notify_later then
		text_lock.schedule(report)
	elseif not token.detached then
		text_lock.run(report)
	end
end

local function announce(item, dispose, event, show)
	local ok, err = pcall(function()
		notify(event or { type = "create" }, item)
		if show then
			show()
		end
	end)
	if ok then
		return
	end
	local function report(cleanup_error)
		pcall(function()
			vim.notify("Failed to clean up terminal creation: " .. tostring(cleanup_error), vim.log.levels.ERROR)
		end)
	end
	local function attempt(callback, ...)
		local success, cleanup_error = pcall(callback, ...)
		if not success then
			report(cleanup_error)
		end
	end
	item.finished = true
	if dispose then
		attempt(dispose)
	end
	local event = { type = "detach" }
	attempt(apply_event, event, item)
	if item.task_path then
		attempt(function()
			require("neoplane.terms.artifacts.active").remove(item.task_path, item, report)
		end)
		if item.auto_launch then
			attempt(function()
				require("neoplane.terms.artifacts.auto").rollback(item, report)
			end)
		end
	end
	release_instance(item)
	for _, listener in pairs(listeners) do
		attempt(listener, event, item)
	end
	error(err, 0)
end

local function find_preparing(definition, except)
	for _, item in pairs(instance_owners) do
		if
			item ~= except
			and item.status == "preparing"
			and item.key == definition.key
			and item.task_path == definition.task_path
			and item.checkout_project == definition.checkout_project
			and item.checkout_branch == definition.checkout_branch
			and (item.checkout_project or item.cwd == definition.cwd)
		then
			return item
		end
	end
end

local function reserve_launch(definition, requested_instance, controllable)
	local item = vim.tbl_extend("force", {}, definition)
	item.status = "preparing"
	item.changed = nil
	item.processing = true
	item.controllable = controllable
	local noop = function() end
	local function preview()
		if not item.preview then
			local terminal = require("neoplane.terms.terminal").preview()
			item.preview = terminal
			local function cancel()
				if item.preview == terminal and not item.handing_off then
					M.finish_fork(item, nil, { dismissed = true, deleting = true })
				end
			end
			assert(vim.api.nvim_buf_attach(terminal.bufnr, false, { on_detach = cancel }))
			vim.api.nvim_create_autocmd({ "BufUnload", "BufDelete", "BufWipeout" }, {
				buffer = terminal.bufnr,
				once = true,
				callback = cancel,
			})
		end
		return item.preview
	end
	local function show_preview()
		if item.finished or not item.controllable then
			return
		end
		local host = require("neoplane.terms.host")
		local ok, err = pcall(function()
			if host.show(preview(), true) and not item.finished then
				notify({ type = "focus" }, item)
			end
		end)
		if not ok and not item.cancelled then
			error(err, 0)
		end
	end
	local function focus()
		start_guard.wrap(item, show_preview, item.report_start_failure or item.on_failure)()
	end
	item.term = {
		status_changed_at = os.time(),
		focus = focus,
		toggle = function()
			if item.preview and item.preview:is_open() then
				item.preview:close()
			else
				focus()
			end
		end,
		restart = noop,
		kill = function(_, retired, merging)
			if item.handing_off then
				item.held_kill = item.held_kill or { retired = retired, merging = merging }
			elseif item.controllable then
				M.finish_fork(item, nil, { dismissed = not retired and not merging })
			end
		end,
		put = noop,
		read = noop,
		is_in_view = function()
			return require("neoplane.terms.window").is_in_view(item.preview and item.preview.window)
		end,
	}
	reserve_instance(item, requested_instance)
	item.reveal = function(show)
		if item.finished then
			return
		end
		if not item.announced then
			item.announced = true
			announce(item, function()
				if item.preview then
					item.preview:shutdown()
				end
			end, { type = "preparing" })
		end
		if show and not item.preview then
			show_preview()
		end
	end
	return item
end

function M.fork(definition, controllable, release_preparation)
	definition = vim.tbl_extend("keep", { key = definition.name, display_name = definition.name }, definition)
	if find_preparing(definition) then
		return
	end
	local launch = reserve_launch(definition, nil, controllable)
	launch.release_preparation = release_preparation
	start_guard.wrap(launch, function()
		local show = controllable and not definition.hidden
		if show and not definition.workflow then
			launch.origin = require("neoplane.terms.window").get_ctx()
		end
		launch.reveal(show)
	end, definition.on_failure)()
	return launch
end

---Report that the directory of a forking item now exists, so that panels read it again.
---@param item table item from `fork`
---@param cwd string
function M.set_fork_cwd(item, cwd)
	item.cwd = cwd
	notify({ type = "cwd" }, item)
end

function M.finish_fork(item, failure, cancellation)
	if not item or item.finished then
		return
	end
	item.finished = true
	item.cancelled = cancellation ~= nil or nil
	if item.release_preparation then
		item.release_preparation()
		item.release_preparation = nil
	end
	local preview = item.preview
	item.preview = nil
	local ok, err = true, nil
	if item.announced then
		ok, err = pcall(notify, {
			type = "detach",
			pending = true,
			failure = failure,
			cancelled = item.cancelled,
			dismissed = cancellation and cancellation.dismissed or nil,
		}, item)
	else
		release_instance(item)
	end
	if preview and not (cancellation and cancellation.deleting) then
		text_lock.run(function()
			preview:shutdown()
		end)
	end
	if not ok then
		error(err, 0)
	end
end

vim.api.nvim_create_autocmd("FocusGained", {
	callback = function()
		for _, item in
			ipairs(history.filter(function(candidate)
				return candidate.changed
					and candidate.term
					and candidate.term.is_in_view
					and candidate.term:is_in_view()
			end))
		do
			notify({ type = "focus" }, item)
		end
	end,
})

local function prepare() end

local function normalize_cmd(cmd)
	if vim.islist(cmd) then
		return table.concat(
			vim.tbl_map(function(value)
				return vim.fn.shellescape(value)
			end, cmd),
			" "
		)
	end
	return cmd
end

local launch_identity =
	{ "task_path", "task_project", "checkout_project", "checkout_branch", "auto_launch", "auto_step" }

---@return string? reason why no term was created: its job, started at once for `prepare`, could not start
local function create_and_notify(item, cb, launch, preparing, paste, report_failure)
	local preview = launch.preview
	local function handoff(term, publish)
		local prepared, held_kill = launch.announced and launch.task_path ~= nil, launch.held_kill
		item.term = term
		item.instance_count = launch.instance_count
		for _, field in ipairs(launch_identity) do
			if launch[field] ~= nil then
				item[field] = launch[field]
			end
		end
		for key in pairs(launch) do
			launch[key] = nil
		end
		for key, value in pairs(item) do
			launch[key] = value
		end
		launch.status = item.status or "idle"
		launch.finished = true
		local event = { type = "create", prepared = prepared }
		local function apply_held_kill()
			if held_kill then
				term:kill(held_kill.retired, held_kill.merging)
			end
		end
		if publish then
			publish(event, apply_held_kill)
		else
			notify(event, launch)
			apply_held_kill()
		end
	end
	if item.workflow then
		launch.handing_off = true
		local term, run = require("neoplane.terms.workflow_term").create(item, function(event)
			notify(event, launch)
		end, preview)
		local previous
		local ok, err = pcall(handoff, term, function(event, apply_held_kill)
			announce(
				launch,
				function()
					term:undo_start(previous)
				end,
				event,
				function()
					if not preview then
						previous = require("neoplane.terms.host").current()
						cb(launch)
					end
					apply_held_kill()
				end
			)
		end)
		if not ok then
			if report_failure then
				report_failure(nil, tostring(err))
			else
				error(err, 0)
			end
			return
		end
		run()
		return
	end
	local ctx = preview and (launch.origin or {}) or require("neoplane.terms.window").get_ctx() or {}
	ctx =
		vim.tbl_extend("force", ctx, { cwd = item.cwd, path = ctx.path or item.cwd, artifact_dir = item.artifact_dir })
	local expand = require("neoplane.put.init").expand_values
	item.cmd = normalize_cmd(item.cmd_expanded and item.cmd or expand(item.cmd, ctx))
	local env = expand(item.env, ctx)
	if launch.finished then
		return
	end
	if preview and not vim.api.nvim_buf_is_loaded(preview.bufnr) then
		return M.finish_fork(launch, nil, { dismissed = true, deleting = true })
	end
	launch.handing_off = true
	local reported_failure = false
	local term, start_failure = Term:new({
		cmd = item.cmd,
		env = env,
		cwd = item.cwd,
		instance_count = item.instance_count,
		exit_policy = item.exit_policy,
		screen_manifest = item.screen_manifest,
		osc_status = item.osc_status,
		detect_urls = config.detect_urls,
		auto_scroll = item.auto_scroll,
		on_success = item.on_success,
		on_failure = item.on_failure and function(...)
			reported_failure = true
			return item.on_failure(...)
		end,
	}, function(event)
		if event.type == "cwd" then
			launch.cwd = event.value
		end
		notify(event, launch)
	end, preparing or preview ~= nil, config.min_runtime, config.notify, preview)
	if start_failure then
		if preview and not preparing then
			notify({ type = "status", value = "failure", ended = true }, launch)
		end
		return start_failure
	end
	handoff(term)
	if preview then
		if paste then
			paste(launch, true)
		end
	else
		local ok, err = pcall(cb, launch)
		if not ok then
			if report_failure and not reported_failure then
				report_failure(nil, tostring(err))
			else
				error(err, 0)
			end
		end
	end
end

---End a start before its job exists: release the forking item, if any, then report through `on_failure(nil, reason)`
---when given, otherwise by notifying `reason` as an error when `loud` and auto mode did not, or not at all.
---@param forking? table
---@param on_failure? fun(exit_code: integer|nil, reason: string|nil)
---@param reason string
---@param loud? boolean
local function abandon(forking, on_failure, reason, loud)
	local reported = start_guard.fail(forking, reason)
	if on_failure then
		on_failure(nil, reason)
	elseif loud and not reported then
		vim.notify(reason, vim.log.levels.ERROR)
	end
end

local function abandon_taken_instance(forking, on_failure, instance_count)
	abandon(forking, on_failure, string.format("Terminal instance %d already exists", instance_count), true)
end

local function make_item(item, cb, requested_instance, query_on_failure, forking, preparing, paste)
	local report_failure = query_on_failure or item.on_failure
	if item.confirm == true and not item.auto_launch then
		return require("neoplane.helpers.confirm")(
			"Run " .. (item.name or item.key) .. "?",
			start_guard.wrap(forking, function(confirmed)
				if not confirmed then
					return abandon(forking, report_failure, "the run was not confirmed")
				end
				local confirmed_item = vim.tbl_extend("force", item, { confirm = false })
				make_item(confirmed_item, cb, requested_instance, query_on_failure, forking, preparing, paste)
			end, report_failure)
		)
	end
	assert(type(item.key) == "string" and item.key ~= "", "Cannot spawn an ad-hoc terminal without a key")
	item.cwd = type(item.cwd) == "string" and item.cwd or vim.fn.getcwd()
	if find_preparing(item, forking) then
		return abandon(forking, report_failure, "a matching terminal is already preparing")
	end
	if
		requested_instance
		and instance_owners[requested_instance]
		and instance_owners[requested_instance] ~= forking
	then
		return abandon_taken_instance(forking, report_failure, requested_instance)
	end
	local launch = forking or reserve_launch(item, requested_instance, true)
	if launch.finished then
		return
	end
	launch.controllable = true
	launch.report_start_failure = report_failure
	item.instance_count = launch.instance_count
	local function guard(callback)
		local used = false
		return function(...)
			if used or launch.finished then
				return
			end
			if launch.preview and not vim.api.nvim_buf_is_loaded(launch.preview.bufnr) then
				return M.finish_fork(launch, nil, { dismissed = true, deleting = true })
			end
			used = true
			local ok, err = pcall(callback, ...)
			if not ok and not launch.cancelled then
				if not launch.finished then
					local reported = start_guard.fail(launch, tostring(err))
					if report_failure then
						return report_failure(nil, tostring(err))
					elseif reported then
						return
					end
				end
				error(err, 0)
			end
		end
	end
	local function apply(index)
		if launch.finished then
			return
		end
		local name = config.middlewares[index]
		if not name then
			item.instance_count = launch.instance_count
			item.cwd = item.cwd or launch.cwd
			local start_failure = create_and_notify(item, cb, launch, preparing, paste, report_failure)
			if start_failure then
				abandon(launch, item.on_failure, start_failure)
			end
			return
		end
		local continue = guard(function(next_item, err)
			if err then
				return abandon(launch, report_failure, err, true)
			end
			item = next_item
			apply(index + 1)
		end)
		local next_item = require("neoplane.middlewares." .. name)(item, continue)
		if next_item then
			continue(next_item)
		end
	end
	local function create()
		if type(item.cmd) == "function" then
			return item.cmd(guard(function(cmd)
				item.cmd = cmd
				apply(1)
			end))
		end
		apply(1)
	end
	local function expose()
		if not launch.finished and not launch.handing_off then
			launch.reveal(not preparing)
		end
	end
	local ready = guard(function(ok)
		if not ok then
			return abandon(launch, report_failure, "no worktree at " .. item.cwd)
		end
		if item.artifact_dir then
			require("neoplane.terms.artifacts.cwd").link(item.cwd, item.artifact_dir, item.artifact_source)
		elseif
			config.dirs
			and vim.fs.relpath(config.dirs.projects, item.cwd) ~= nil
			and require("neoplane.terms.artifacts.paths").project(item.cwd)
		then
			return require("neoplane.terms.artifacts.cwd").select_artifacts(
				item.cwd,
				guard(function(folder)
					item.artifact_dir = folder
					create()
				end)
			)
		end
		create()
	end)
	guard(function()
		if not item.workflow then
			launch.origin = launch.origin or require("neoplane.terms.window").get_ctx()
		end
		local reveal = guard(expose)
		text_lock.schedule(reveal)
		if item.auto_launch or item.auto_step then
			reveal()
		end
		if launch.finished then
			return
		end
		if not vim.uv.fs_stat(item.cwd) and config.dirs and vim.fs.relpath(config.dirs.projects, item.cwd) then
			reveal()
		end
		if not launch.finished then
			require("neoplane.git").ensure_worktree(item.cwd, ready)
		end
		reveal()
	end)()
end

local lt_item =
	utils.compose_gt(utils.lt_field("cwd", ""), utils.lt_field("key", ""), utils.lt_field("instance_count", 0))

local function any_command(commands)
	local _, item = next(commands)
	return item
end

local function normalize_query(query, ignore_count)
	query = vim.tbl_extend("keep", query or {}, {})
	if not ignore_count and vim.v.count > 0 then
		query.instance_count = vim.v.count
	end
	if query.cwd == nil then
		query.cwd = { vim.fn.getcwd(), vim.env.HOME }
		local context_dir = require("neoplane.terms.artifacts.cwd").context_dir()
		if context_dir then
			table.insert(query.cwd, 1, context_dir)
		end
	elseif type(query.cwd) == "string" then
		query.cwd = { query.cwd }
	end
	return query
end

local function get_filter(query)
	local include_artifact = query.artifact == true or query.key == "artifact" or query.instance_count == 1
	local regular_query = vim.tbl_extend("force", {}, query)
	regular_query.artifact = nil
	local regular_filter = get_query_fn(regular_query)
	if not include_artifact then
		return function(item)
			return not item.artifact and regular_filter(item)
		end
	end
	local artifact_query = vim.tbl_extend("force", {}, regular_query)
	artifact_query.cwd = nil
	local artifact_filter = get_query_fn(artifact_query)
	return function(item)
		if item.artifact then
			return artifact_filter(item)
		end
		return regular_filter(item)
	end
end

local function without_query_options(query)
	local item = vim.tbl_extend("force", {}, query)
	item.artifact = nil
	return item
end

local function get_query_commands(query, filter, callback, prefer_direct, forking)
	local cwd = type(query.cwd) == "table" and query.cwd[1] or nil
	local on_failure
	if query.on_failure then
		local reported = false
		on_failure = function(code, reason)
			if reported then
				error(reason, 0)
			end
			reported = true
			query.on_failure(code, reason)
		end
	end
	local function guard(action)
		return start_guard.wrap(forking, action, on_failure)
	end
	local function resolved(commands)
		return callback(commands, on_failure, guard)
	end
	local function before_discovery(discover)
		if prefer_direct and query.cmd ~= nil then
			return resolved({})
		end
		if not cwd then
			return discover()
		end
		return require("neoplane.git").ensure_worktree(
			cwd,
			guard(function(ok)
				if not ok then
					return abandon(forking, on_failure, "no worktree at " .. cwd)
				end
				discover()
			end)
		)
	end
	return guard(function()
		if prefer_direct and (query.workflow or forking and forking.definition_ready) then
			return resolved({})
		end
		if prefer_direct and query.tag == "agent" and not query.key then
			local agent = require("neoplane.agent_selection").default()
			assert(agent, "No agents configured")
			local item = {
				agent = agent,
				key = agent,
				name = agent,
				display_name = agent,
				tag = "agent",
				cwd = cwd or vim.fn.getcwd(),
			}
			if filter(item) then
				return resolved({ [agent] = item })
			end
		end
		get_commands(filter, cwd, resolved, prefer_direct, forking, on_failure, before_discovery)
	end)()
end

local function counted_term(query, ignore_count)
	local instance = history.find(get_filter({ instance_count = query.instance_count }))
	if
		instance
		and (
			(not ignore_count and vim.v.count > 0)
			or instance.status ~= "preparing"
			or not query.key
			or query.key == instance.key
		)
	then
		return instance
	end
end

local function with_query(query, cb, preparing, paste, ignore_count)
	query = normalize_query(query, ignore_count)
	if query.instance_count then
		local instance = counted_term(query, ignore_count)
		if instance then
			return cb(instance)
		end
	end
	local filter = get_filter(query)
	local command_filter = filter
	if ignore_count and query.instance_count then
		-- The explicit number reserves a term, not a command tagged with Neovim's last keyboard count.
		local command_query = vim.tbl_extend("force", {}, query)
		command_query.instance_count = nil
		command_filter = get_filter(command_query)
	end
	if query.prompt then
		local items = history.filter(filter)
		table.sort(items, lt_item)
		if #items > 0 then
			return vim.ui.select(items, {
				prompt = query.prompt,
				format_item = format_item(query.cwd == require("neoplane.terms.get_query_fn").any),
			}, function(item)
				if item then
					cb(item)
				end
			end)
		end
		return get_query_commands(query, command_filter, function(commands, on_failure, guard)
			items = utils.all_of(commands)
			table.sort(items, lt_item)
			vim.ui.select(
				items,
				{
					prompt = query.prompt,
					format_item = format_item(query.cwd == vim.env.HOME),
				},
				guard(function(item)
					if item then
						make_item(item, function(instance)
							cb(instance, true)
						end, query.instance_count, on_failure, nil, preparing, paste)
					end
				end)
			)
		end)
	end
	local item = history.find(filter)
	if item then
		return cb(item)
	end
	get_query_commands(query, command_filter, function(commands, on_failure)
		local command = any_command(commands)
			or vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] })
		make_item(command, function(instance)
			cb(instance, true)
		end, query.instance_count, on_failure, nil, preparing, paste)
	end, true)
end

local local_format_item = format_item(false)

function M.run_or_raise(raise, query)
	if type(raise) ~= "boolean" then
		query = raise
		raise = true
	end
	query = normalize_query(query)
	if raise and query.instance_count then
		local instance = counted_term(query)
		if instance then
			return instance.term:focus()
		end
	end
	local filter = get_filter(query)
	local selected = history.find(filter)
	if raise and selected and selected.artifact then
		return selected.term:focus()
	end
	get_query_commands(query, filter, function(items, on_failure, guard)
		local running = history.filter(filter)
		local choices = raise and running or {}
		local requested_instance = query.instance_count
		if requested_instance and instance_owners[requested_instance] then
			if raise then
				return abandon_taken_instance(nil, on_failure, requested_instance)
			end
			requested_instance = nil
		end
		local instance_count = available_instance(requested_instance)
		for _, item in pairs(items) do
			item.instance_count = instance_count
			local already_running = false
			for _, instance in ipairs(running) do
				if instance.key == item.key and instance.cwd == item.cwd then
					already_running = true
					break
				end
			end
			if not raise or not already_running then
				table.insert(choices, item)
			end
		end
		table.sort(choices, lt_item)
		vim.ui.select(
			choices,
			{
				prompt = "Select Command: ",
				format_item = local_format_item,
			},
			guard(function(item)
				if not item then
					return
				end
				if item.term then
					return item.term:focus()
				end
				make_item(item, function(instance)
					instance.term:focus()
				end, requested_instance, on_failure)
			end)
		)
	end)
end

---Focus the terminal matching `query`, starting it when there is none.
function M.focus(query)
	with_query(query, function(instance)
		instance.term:focus()
	end)
end

function M.toggle(query)
	with_query(query, function(instance)
		instance.term:toggle()
	end)
end

function M.toggle_or_default()
	local input = history.find(function(item)
		return item.type == "input" and item.term:is_open()
	end)
	if input then
		return input.term:toggle()
	end
	local query = normalize_query()
	local instance = history.find(get_filter(query))
	if instance then
		return instance.term:toggle()
	end
	return M.start({ key = config.default_command, instance_count = query.instance_count })
end

function M.has_changed()
	return history.find(function(item)
		return item.changed ~= nil
	end) ~= nil
end

function M.has_working()
	return working_count > 0
end

function M.toggle_unseen_or_latest(query)
	query = normalize_query(query)
	if query.instance_count then
		return M.toggle(query)
	end
	local filter = get_filter(query)
	local oldest_changed
	for _, instance in
		ipairs(history.filter(function(candidate)
			return filter(candidate) and candidate.changed
		end))
	do
		if not oldest_changed or instance.term.status_changed_at < oldest_changed.term.status_changed_at then
			oldest_changed = instance
		end
	end
	if oldest_changed then
		return oldest_changed.term:focus()
	end
	M.toggle(query)
end

---Terms a panel lists: those with a directory.
M.panel_history = {
	filter = function(filter)
		return history.filter(function(item)
			return item.cwd ~= nil and filter(item)
		end)
	end,
}

---Kill every terminal whose directory is `dir` or inside it, except the artifact one.
---@param dir string
---@param merging? boolean the merge queue ends them
---@param contains_path? fun(path: string): boolean Overrides the directory match for safe worktree removal.
function M.kill_in_dir(dir, merging, contains_path)
	dir = vim.fs.normalize(dir)
	local function inside(path)
		if contains_path then
			return contains_path(path)
		end
		local cwd = vim.fs.normalize(path)
		return cwd == dir or vim.startswith(cwd, dir .. "/")
	end
	for _, item in
		ipairs(history.filter(function(candidate)
			return not candidate.artifact and candidate.cwd and inside(candidate.cwd)
		end))
	do
		item.term:kill(false, merging)
	end
end

function M.toggle_panel(query)
	query = normalize_query(query)
	local selected = history.find(get_filter(query))
	if selected and selected.toggle_panel then
		return selected.toggle_panel()
	end
	require("neoplane.terms.term_panel").toggle(query, M.panel_history, subscribe, function(dir)
		M.focus({ cwd = dir, prompt = "Select Command: " })
	end)
end

function M.raise_panel()
	require("neoplane.terms.term_panel").open(M.panel_history, subscribe, function(dir)
		M.focus({ cwd = dir, prompt = "Select Command: " })
	end)
end

---Reuse a matching term without showing it, or start it in the background.
---@param opts? { ignore_count?: boolean } Ignore the keyboard count, but honor `query.instance_count`.
function M.prepare(query, opts)
	with_query(query, prepare, true, nil, opts and opts.ignore_count)
end

local function prepare_put(arg)
	local invocation
	local source = require("neoplane.terms.window").get_ctx()
	if type(arg) == "string" then
		local put = require("neoplane.put.init")
		invocation = put.capture(arg)
		arg = put.template(arg, source)
	end
	return invocation, arg, source
end

local function put(instance, invocation, arg, source, quiet)
	if instance.status == "preparing" then
		return
	end
	local ctx = instance.term.get_ctx and instance.term.get_ctx(invocation)
		or not quiet and require("neoplane.terms.window").get_ctx(invocation)
	if not ctx and source and not instance.term.get_ctx and (quiet or invocation) then
		ctx = vim.tbl_extend("error", source, invocation or {})
	end
	if ctx then
		arg = arg(ctx, instance)
	else
		return
	end
	if quiet then
		instance.term:send_input(arg)
	else
		instance.term:put(arg, true)
	end
end

---Resolve the query of a put from the typed count, if any, and the current buffer. In an input term, a query without a
---count or a selection prompt is addressed to that input term when it would match it as an agent, unless `opts.new` asks
---for a new terminal. The default directories do not apply to it: its directory is the one its text is for.
---@param query? table
---@param opts? { new?: boolean } the options of the put
---@return table query
function M.resolve_put_query(query, opts)
	query = vim.tbl_extend("force", {}, query or {})
	query.instance_count = vim.v.count > 0 and vim.v.count or query.instance_count
	if opts and opts.new or query.instance_count or query.prompt then
		return query
	end
	local filter = get_filter(query)
	local input = history.find(function(item)
		return item.term.is_current
			and item.term:is_current()
			and filter(vim.tbl_extend("force", item, { tag = "agent" }))
	end)
	query.instance_count = input and input.instance_count
	return query
end

---Send `arg` to the term matching `query`, as resolved by `resolve_put_query`, starting it when there is none. With
---`opts.new`, send it to a new one.
function M.put(query, arg, opts)
	local invocation, source
	invocation, arg, source = prepare_put(arg)
	query = M.resolve_put_query(query, opts)
	local function paste(instance, quiet)
		put(instance, invocation, arg, source, quiet)
	end
	if opts and opts.new then
		query = normalize_query(query)
		return get_query_commands(query, get_filter(query), function(commands, on_failure)
			local item = any_command(commands)
				or vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] })
			make_item(item, paste, query.instance_count, on_failure, nil, false, paste)
		end, true)
	end
	with_query(query, function(instance)
		paste(instance)
	end, false, paste)
end

function M.read(instance_count, opts, cb)
	local item = history.find(function(candidate)
		return candidate.instance_count == instance_count
	end)
	if not item then
		return
	end
	return item.term:read(opts, cb)
end

function M.browse()
	local choices = {}
	for _, item in
		ipairs(history.filter(function(candidate)
			return candidate.term and type(candidate.term.url) == "table"
		end))
	do
		for position, url in ipairs(item.term.url) do
			table.insert(choices, { item = item, url = url, position = position })
		end
	end
	if #choices == 0 then
		vim.notify("No terminal URLs found", vim.log.levels.INFO)
		return
	end
	table.sort(choices, function(a, b)
		if a.item == b.item then
			return a.position < b.position
		end
		return lt_item(a.item, b.item)
	end)
	vim.ui.select(choices, {
		prompt = "Select Terminal URL",
		format_item = function(choice)
			return string.format("%s  —  %s", format_item(true)(choice.item), choice.url)
		end,
	}, function(choice)
		if choice then
			config.browser(choice.url)
		end
	end)
end

---Start the terminal matching `query` and focus it; with `query.hidden`, start its job in the background without showing it.
function M.start(query, forking)
	query = normalize_query(query)
	local existing = history.find(get_filter(query))
	if existing and existing.status == "preparing" and existing ~= forking then
		return abandon(forking, query.on_failure, "a matching terminal is already preparing")
	end
	if existing and existing.start then
		return existing.start()
	end
	local holder = query.instance_count and history.find(get_filter({ instance_count = query.instance_count }))
	if holder and holder ~= forking then
		return abandon_taken_instance(forking, query.on_failure, query.instance_count)
	end
	return get_query_commands(query, get_filter(query), function(commands, on_failure)
		local item = any_command(commands)
			or vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] })
		make_item(item, query.hidden and prepare or function(instance)
			instance.term:focus()
		end, query.instance_count, on_failure, forking, not not query.hidden)
	end, true, forking)
end

---Open an input term, focused in insert mode, holding a draft handed to `opts.on_submit` on Submit.
---It remains listed and count-addressable until submission succeeds or Cancel ends it. A deferred submission may fail
---and leave its draft available to retry.
---@param opts neoplane.InputTermOpts
---@return table item
function M.input(opts)
	local item
	local disposing = false
	item = create_input_term(opts, function(event)
		if not disposing then
			notify(event, item)
		end
	end)
	reserve_instance(item)
	announce(item, function()
		disposing = true
		item.term:kill()
	end)
	item.term:focus(true)
	return item
end

function M.restart(query)
	with_query(query, function(instance, created)
		if created then
			instance.term:focus()
		else
			instance.term:restart()
		end
	end)
end

return M
