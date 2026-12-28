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

---Wrap `callback`, a step of the start holding `reservation`: an error it raises frees the reserved instance number,
---then is raised again. A number that the start's term or another item owns by then stays taken.
---@param reservation table
---@param callback function
---@return function
local function release_on_error(reservation, callback)
	return function(...)
		local ok, result = pcall(callback, ...)
		if ok then
			return result
		end
		release_instance(reservation)
		error(result, 0)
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
	if event.type == "create" then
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
	elseif event.type == "title" then
		item.title = event.value ~= "" and event.value or nil
	elseif event.type == "cwd" then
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

---Keep the task of `item` active from its creation until it detaches, or until the restart that a `detach` with
---`restarting` announces fails, and busy while its job has not ended.
local function track_task(event, item)
	if not item.task_path then
		return
	end
	local active = require("neoplane.terms.artifacts.active")
	if event.type == "create" then
		active.add(item.task_path, item.task_project, item, item.status ~= "preparing")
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

local function announce(item, dispose)
	local ok, err = pcall(notify, { type = "create" }, item)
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

function M.fork(definition)
	local existing = history.find(function(item)
		return item.status == "preparing"
			and item.key == definition.name
			and item.task_path == definition.task_path
			and item.checkout_project == definition.checkout_project
			and item.checkout_branch == definition.checkout_branch
	end)
	if existing then
		return
	end
	local noop = function() end
	local item = vim.tbl_extend("force", definition, {
		key = definition.name,
		display_name = definition.name,
		status = "preparing",
		term = {
			status_changed_at = os.time(),
			focus = noop,
			toggle = noop,
			restart = noop,
			kill = noop,
			put = noop,
			read = noop,
			is_in_view = function()
				return false
			end,
		},
	})
	reserve_instance(item)
	announce(item)
	return item
end

---Remove a forking item, once.
---@param item? table
---@param failure? string why its start ended without a term
function M.finish_fork(item, failure)
	if item and not item.finished then
		item.finished = true
		notify({ type = "detach", failure = failure }, item)
		release_instance(item)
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

---@return string? reason why no term was created: its job, started at once for `prepare`, could not start
local function create_and_notify(item, cb, forking, preparing)
	if item.workflow then
		local term, run = require("neoplane.terms.workflow_term").create(item, function(event)
			notify(event, item)
		end)
		item.term = term
		instance_owners[item.instance_count] = item
		announce(item, function()
			term:dispose()
		end)
		M.finish_fork(forking)
		local previous = require("neoplane.terms.host").current()
		local shown, err = pcall(cb, item)
		if not shown then
			term:undo_start(previous)
			pcall(notify, { type = "detach" }, item)
			error(err, 0)
		end
		run()
		return
	end
	local ctx = require("neoplane.terms.window").get_ctx() or {}
	ctx =
		vim.tbl_extend("force", ctx, { cwd = item.cwd, path = ctx.path or item.cwd, artifact_dir = item.artifact_dir })
	local expand = require("neoplane.put.init").expand_values
	item.cmd = normalize_cmd(item.cmd_expanded and item.cmd or expand(item.cmd, ctx))
	local env = expand(item.env, ctx)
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
		on_failure = item.on_failure,
	}, function(event)
		if event.type == "cwd" then
			item.cwd = event.value
		end
		notify(event, item)
	end, preparing, config.min_runtime, config.notify)
	if start_failure then
		return start_failure
	end
	item.term = term
	instance_owners[item.instance_count] = item
	notify({ type = "create" }, item)
	M.finish_fork(forking)
	cb(item)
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

local function make_item(item, cb, requested_instance, query_on_failure, forking, preparing)
	local function refusal_handler()
		return query_on_failure or item.on_failure
	end
	local report_failure = refusal_handler()
	local reservation = {}
	local function failure(code, reason)
		if not item.term then
			release_instance(reservation)
		end
		report_failure(code, reason)
	end
	local on_failure = report_failure and failure or nil
	if item.confirm == true and not item.auto_launch then
		return require("neoplane.helpers.confirm")(
			"Run " .. (item.name or item.key) .. "?",
			start_guard.wrap(forking, function(confirmed)
				if not confirmed then
					abandon(forking, refusal_handler(), "the run was not confirmed")
					return
				end
				local confirmed_item = vim.tbl_extend("force", item, { confirm = false })
				make_item(confirmed_item, cb, requested_instance, query_on_failure, forking, preparing)
			end, on_failure)
		)
	end
	item.status = item.status or "idle"
	item.changed = nil
	if forking then
		reservation.instance_count = forking.instance_count
	elseif requested_instance and instance_owners[requested_instance] then
		return abandon_taken_instance(nil, refusal_handler(), requested_instance)
	else
		reserve_instance(reservation, requested_instance)
	end
	item.instance_count = reservation.instance_count
	local function continuation(callback)
		return start_guard.wrap(forking, release_on_error(reservation, callback), on_failure)
	end
	local function start_reserved()
		assert(type(item.key) == "string" and item.key ~= "", "Cannot spawn an ad-hoc terminal without a key")
		item.cwd = type(item.cwd) == "string" and item.cwd or vim.fn.getcwd()
		local function spawn()
			local function apply(index)
				local name = config.middlewares[index]
				if not name then
					if not forking then
						local owner = instance_owners[reservation.instance_count]
						if not owner then
							reserve_instance(reservation, reservation.instance_count)
						elseif owner ~= reservation then
							return abandon_taken_instance(nil, refusal_handler(), reservation.instance_count)
						end
					end
					local start_failure = create_and_notify(item, cb, forking, preparing)
					if start_failure then
						release_instance(reservation)
						abandon(forking, item.on_failure, start_failure)
					end
					return
				end
				local continue = continuation(function(next_item, err)
					if err then
						release_instance(reservation)
						abandon(forking, refusal_handler(), err, true)
						return
					end
					item = next_item
					apply(index + 1)
				end)
				local next_item = require("neoplane.middlewares." .. name)(item, continue)
				if next_item then
					continue(next_item)
				end
			end
			apply(1)
		end
		local function create()
			if type(item.cmd) == "function" then
				return item.cmd(continuation(function(cmd)
					item.cmd = cmd
					spawn()
				end))
			end
			spawn()
		end
		require("neoplane.git").ensure_worktree(
			item.cwd,
			continuation(function(ok)
				if ok then
					if item.artifact_dir then
						require("neoplane.terms.artifacts.cwd").link(item.cwd, item.artifact_dir, item.artifact_source)
					elseif
						config.dirs
						and vim.fs.relpath(config.dirs.projects, item.cwd) ~= nil
						and require("neoplane.terms.artifacts.paths").project(item.cwd)
					then
						return require("neoplane.terms.artifacts.cwd").select_artifacts(item.cwd, function(folder)
							item.artifact_dir = folder
							create()
						end)
					end
					create()
				else
					release_instance(reservation)
					abandon(forking, refusal_handler(), "no worktree at " .. item.cwd)
				end
			end)
		)
	end
	release_on_error(reservation, start_reserved)()
end

local lt_item =
	utils.compose_gt(utils.lt_field("cwd", ""), utils.lt_field("key", ""), utils.lt_field("instance_count", 0))

local function any_command(commands)
	local _, item = next(commands)
	return item
end

local function normalize_query(query)
	query = vim.tbl_extend("keep", query or {}, {})
	query.instance_count = vim.v.count > 0 and vim.v.count or query.instance_count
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

local function get_query_commands(query, filter, callback, prefer_direct, forking, on_failure)
	local cwd = type(query.cwd) == "table" and query.cwd[1] or nil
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
			return callback({ [agent] = item })
		end
	end
	get_commands(filter, cwd, callback, prefer_direct, forking, on_failure)
end

local function with_query(query, cb, preparing)
	query = normalize_query(query)
	if query.instance_count then
		local instance = history.find(get_filter({ instance_count = query.instance_count }))
		if instance then
			return cb(instance)
		end
	end
	local filter = get_filter(query)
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
		return get_query_commands(query, filter, function(commands)
			items = utils.all_of(commands)
			table.sort(items, lt_item)
			vim.ui.select(items, {
				prompt = query.prompt,
				format_item = format_item(query.cwd == vim.env.HOME),
			}, function(item)
				if item then
					make_item(item, function(instance)
						cb(instance, true)
					end, query.instance_count, query.on_failure, nil, preparing)
				end
			end)
		end)
	end
	local item = history.find(filter)
	if item then
		return cb(item)
	end
	get_query_commands(query, filter, function(commands)
		item = any_command(commands)
		local function created(instance)
			cb(instance, true)
		end
		if item then
			make_item(item, created, query.instance_count, query.on_failure, nil, preparing)
		else
			make_item(
				vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] }),
				created,
				query.instance_count,
				query.on_failure,
				nil,
				preparing
			)
		end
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
		local instance = history.find(get_filter({ instance_count = query.instance_count }))
		if instance then
			return instance.term:focus()
		end
	end
	local filter = get_filter(query)
	local selected = history.find(filter)
	if raise and selected and selected.artifact then
		return selected.term:focus()
	end
	get_query_commands(query, filter, function(items)
		local running = history.filter(filter)
		local choices = raise and running or {}
		local requested_instance = query.instance_count
		if requested_instance and instance_owners[requested_instance] then
			if raise then
				return abandon_taken_instance(nil, query.on_failure, requested_instance)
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
		vim.ui.select(choices, {
			prompt = "Select Command: ",
			format_item = local_format_item,
		}, function(item)
			if not item then
				return
			end
			if item.term then
				return item.term:focus()
			end
			make_item(item, function(instance)
				instance.term:focus()
			end, requested_instance, query.on_failure)
		end)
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
		return item.key == "input" and item.term:is_open()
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

function M.prepare(query)
	with_query(query, prepare, true)
end

local function prepare_put(arg)
	local invocation, source
	if type(arg) == "string" then
		local put = require("neoplane.put.init")
		invocation = put.capture(arg)
		source = require("neoplane.terms.window").get_ctx()
		arg = put.template(arg, source)
	end
	return invocation, arg, source
end

local function put(instance, invocation, arg, source)
	if instance.status == "preparing" then
		return
	end
	local ctx = instance.term.get_ctx and instance.term.get_ctx(invocation)
		or require("neoplane.terms.window").get_ctx(invocation)
	if not ctx and source and not instance.term.get_ctx then
		ctx = vim.tbl_extend("error", source, invocation)
	end
	if ctx then
		arg = arg(ctx, instance)
	else
		return
	end
	instance.term:put(arg, true)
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
	if opts and opts.new then
		query = normalize_query(query)
		return get_query_commands(query, get_filter(query), function(commands)
			local item = any_command(commands)
				or vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] })
			make_item(item, function(instance)
				put(instance, invocation, arg, source)
			end, query.instance_count, query.on_failure)
		end, true)
	end
	with_query(query, function(instance)
		put(instance, invocation, arg, source)
	end)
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
	local function start_item(item)
		make_item(item, query.hidden and prepare or function(instance)
			instance.term:focus()
		end, query.instance_count, query.on_failure, forking, not not query.hidden)
	end
	if query.workflow then
		return start_item(vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] }))
	end
	local function start_command()
		get_query_commands(
			query,
			get_filter(query),
			start_guard.wrap(forking, function(commands)
				local item = any_command(commands)
					or vim.tbl_extend("force", without_query_options(query), { cwd = query.cwd[1] })
				start_item(item)
			end, query.on_failure),
			true,
			forking,
			query.on_failure
		)
	end
	if query.cwd[1] then
		require("neoplane.git").ensure_worktree(
			query.cwd[1],
			start_guard.wrap(forking, function(ok)
				if ok then
					start_command()
				else
					abandon(forking, query.on_failure, "no worktree at " .. query.cwd[1])
				end
			end, query.on_failure)
		)
	else
		start_command()
	end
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
