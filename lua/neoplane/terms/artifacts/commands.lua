local discovery = require("neoplane.helpers.discovery")
local config = require("neoplane.config")
local dirs = config.dirs
local paths = require("neoplane.terms.artifacts.paths")
local lifecycle_source = require("neoplane.terms.artifacts.lifecycle_source")
local steps = require("neoplane.terms.artifacts.steps")
local start_guard = require("neoplane.terms.start_guard")
local text_lock = require("neoplane.helpers.text_lock")

local M = {}

---Expand a step template: a function receives `vars`; in a string, each `{key}` becomes `vars[key]`, and keys
---without a value are left as they are.
---@param t string|fun(vars: table): any
---@param vars table
---@return any
function M.apply_template(t, vars)
	if type(t) == "function" then
		return t(vars)
	end
	return (string.gsub(t, "{(.-)}", function(key)
		return vars[key] or "{" .. key .. "}"
	end))
end

local function quoted_path(path)
	local home = vim.fs.normalize(vim.env.HOME)
	path = vim.fs.normalize(path)
	if path == home then
		path = "~"
	elseif vim.startswith(path, home .. "/") then
		path = "~" .. path:sub(#home + 1)
	end
	return '"' .. path .. '"'
end

local function resolve_command(command, source, target, step, name, variant, cwd)
	local vars = {
		source = quoted_path(source),
		target = target and quoted_path(target) or nil,
		step = step,
		name = name,
		variant = variant,
		message = not paths.source(source).default and paths.commit_message(source) or nil,
	}
	local async = discovery.is_async()
	local callback_ref
	local function read_source_branch()
		return require("neoplane.git").default_branch_ref(cwd)
	end
	local function resolve_source_branch()
		local branch
		if callback_ref then
			if not callback_ref[1] then
				error(callback_ref[2], 0)
			end
			branch = callback_ref[2]
		else
			branch = read_source_branch()
		end
		vars.source_branch = assert(branch, "Cannot determine default branch")
		return vars.source_branch
	end
	local function apply_function(template)
		if not async or rawget(vars, "source_branch") ~= nil then
			return discovery.on_main(M.apply_template, template, vars)
		end
		local ref = table.pack(pcall(read_source_branch))
		return discovery.on_main(function()
			-- Only a callback that reads this ref adds it to vars. Unused probes cannot escape the callback.
			callback_ref = ref
			local ok, result = pcall(M.apply_template, template, vars)
			callback_ref = nil
			if not ok then
				error(result, 0)
			end
			return result
		end)
	end
	local function resolve(value)
		if type(value) == "function" then
			return resolve(apply_function(value))
		end
		if type(value) == "table" then
			local result = {}
			for key, item in pairs(value) do
				result[key] = resolve(item)
			end
			return result
		end
		if type(value) ~= "string" then
			return value
		end
		if target == nil then
			assert(not value:find("{target}", 1, true), "Step command references {target} without defining target")
		end
		if value:find("{branch}", 1, true) then
			vars.branch = assert(paths.current_branch(cwd), "Cannot determine current branch")
		end
		if value:find("{source_branch}", 1, true) then
			resolve_source_branch()
		end
		return M.apply_template(value, vars)
	end
	setmetatable(vars, {
		__index = function(_, key)
			if key == "source_branch" then
				return resolve_source_branch()
			end
		end,
	})
	return resolve(command), vars
end

---Whether `step` runs in the forked checkout of the task owning `source`.
---@param step table
---@param source string
---@return boolean
function M.forks(step, source)
	local task_forks = require("neoplane.terms.artifacts.tasks").fork(source)
	return (step.fork == "fork" or step.fork == "required") and task_forks
end

local function build_step(step, identity, target, current_cwd, name, variant)
	local source = identity.file
	target = target and vim.fs.abspath(target) or nil
	local fork = identity.task ~= nil and M.forks(step, source)
	local branch = fork and identity.branch or paths.default_branch(identity.project)
	local cwd
	if not fork and paths.is_direct_repo(identity.project) then
		cwd = assert(paths.default_checkout(identity.project))
	else
		cwd = paths.checkout(identity.project, branch)
	end
	local result, vars = resolve_command(step.command, source, target, step.name, name, variant, current_cwd)
	vars.cwd = cwd
	if step.command == nil then
		result = {}
	end
	if type(result) == "string" then
		result = { cmd = result }
	end
	assert(result.open == nil, "Use tag = 'open' instead of open")
	assert(
		result.tag == nil or result.tag == "open" or result.tag == "agent" or result.tag == "rebase",
		"Unknown step command tag"
	)
	assert(result.tag == nil or result.cmd == nil, "Tagged step commands cannot define cmd")
	if result.tag == "rebase" then
		assert(step.fork == "required", "Rebase commands require a task worktree")
		assert(type(result.onto) == "string" and result.onto ~= "", "Rebase commands require a source branch")
		result.workflow = function(console)
			require("neoplane.terms.artifacts.rebase_workflow").rebase(result, console)
		end
	elseif result.tag == "open" then
		assert(
			result.agent == nil and result.prompt == nil and result.skill == nil,
			"Open steps cannot define agent options"
		)
	end
	result.cwd = result.cwd or cwd
	result.checkout_project = identity.project
	result.task_path = identity.task
	result.task_project = identity.task and identity.project or nil
	result.checkout_branch = fork and identity.branch or nil
	if step.on_success then
		result.on_success = function(output)
			vars.cwd = result.cwd
			step.on_success(vars, output)
		end
	end
	if fork then
		result.artifact_dir = vim.fs.dirname(source)
		result.artifact_source = source
	end
	if step.fork == "required" and paths.is_default(branch) then
		result.refusal = string.format("Step %s cannot run on default branch %s", step.name, branch)
	end
	return result
end

local function validate_step(step)
	assert(type(step.name) == "string", "Step name must be a string")
	assert(
		step.fork == nil or step.fork == "default" or step.fork == "required" or step.fork == "fork",
		string.format("Step %s fork must be default, required, or fork", step.name)
	)
	assert(step.on_success == nil or type(step.on_success) == "function", "Step on_success must be a function")
	assert(step.auto == nil or vim.islist(step.auto), string.format("Step %s auto must be an array", step.name))
	for _, name in ipairs(step.auto or {}) do
		assert(type(name) == "string", string.format("Step %s auto values must be strings", step.name))
	end
	if step.status ~= nil then
		assert(type(step.status) == "string" or vim.islist(step.status), "Step status must be a string or array")
		local statuses = type(step.status) == "table" and step.status or { step.status }
		local enabled = require("neoplane.terms.artifacts.statuses").order()
		for _, status in ipairs(statuses) do
			assert(enabled[status], string.format("Step %s status must be an enabled task status", step.name))
		end
	end
	for _, key in ipairs({ "source", "target" }) do
		local value = step[key]
		if value ~= nil then
			assert(type(value) == "string" or type(value) == "table", "Step " .. key .. " must be a string or array")
			if type(value) == "table" then
				assert(vim.islist(value) and #value > 0, "Step " .. key .. " must be a nonempty array")
				for _, name in ipairs(value) do
					assert(type(name) == "string", "Step " .. key .. " values must be strings")
				end
			end
		end
	end
	assert(
		step.command == nil
			or type(step.command) == "string"
			or type(step.command) == "table"
			or type(step.command) == "function",
		string.format("Step %s command must be a string, table, function, or nil", step.name)
	)
	assert(
		type(step.command) ~= "table" or step.command.on_failure == nil,
		string.format("Step %s command cannot define on_failure", step.name)
	)
	assert(
		step.variants == nil or type(step.variants) == "table",
		string.format("Step %s variants must be a table", step.name)
	)
	for _, variant in ipairs(step.variants or {}) do
		assert(type(variant) == "string", string.format("Step %s variants must be strings", step.name))
	end
end

local function definition(step, source, cwd, variant)
	local identity = paths.source(source)
	local target = step.target and vim.fs.joinpath(identity.folder, step.target) or nil
	local name = paths.step_name(identity, step, variant)
	local task = build_step(step, identity, target, cwd, name, variant)
	task.name = name
	task.step_source = source
	steps.all()
	if steps.is_lifecycle(step) then
		task.step_label = variant and step.name .. ":" .. variant or step.name
	end
	return task
end

local function executable_definition(path, cwd)
	local relative = assert(vim.fs.relpath(dirs.artifacts, path), "Executable must be inside the artifact directory")
	local name = "script:" .. vim.fs.dirname(relative) .. " " .. vim.fs.basename(relative)
	return { name = name, cmd = { path }, cwd = cwd }
end

local function add_task_executables(definitions, task_source, cwd, checkout_branch, related, executables)
	if not paths.is_task_file(task_source) or paths.task_owner(task_source) ~= task_source then
		return
	end
	if
		not related
		and not paths.is_default(checkout_branch)
		and not vim.tbl_contains(paths.branches(paths.source(task_source)), checkout_branch)
	then
		return
	end
	local task_dir = vim.fs.dirname(task_source)
	for _, path in ipairs(executables) do
		if vim.fs.dirname(path) == task_dir then
			table.insert(definitions, executable_definition(path, cwd))
		end
	end
end

local function step_matches_source(step, source)
	local filename = vim.fs.basename(source)
	return filename == step.source or (step.target == nil and vim.endswith(filename, "." .. step.source))
end

function M.has_step_source(path)
	for _, step in ipairs(config.steps or {}) do
		local sources = type(step.source) == "table" and step.source or { step.source }
		for _, name in ipairs(sources) do
			if vim.fs.basename(path) == name then
				return true
			end
		end
	end
	return false
end

local function status_matches(step, identity)
	if step.status == nil then
		return true
	end
	local statuses = type(step.status) == "table" and step.status or { step.status }
	local status = identity.task and require("neoplane.terms.artifacts.tasks").status(identity.task)
	return vim.tbl_contains(statuses, status)
end

local function has_target(step, source)
	for _, name in ipairs(type(step.target) == "table" and step.target or { step.target }) do
		if discovery.readable(vim.fs.joinpath(vim.fs.dirname(source), name)) then
			return true
		end
	end
	return false
end

local function is_available(step, source, checkout_branch, related, blocks_writable, resume)
	local identity = paths.source(source)
	if not resume and not status_matches(step, identity) then
		return false
	end
	local writable = step.fork == "fork" or step.fork == "required"
	if writable and (identity.default or paths.is_direct_repo(identity.project)) then
		return false
	end
	if writable and blocks_writable(identity.project) then
		return false
	end
	if
		step.fork == "required"
		and require("neoplane.terms.artifacts.tasks").fork(source)
		and not paths.is_directory(paths.checkout(identity.project, identity.branch))
	then
		return false
	end
	return paths.is_default(checkout_branch) or vim.tbl_contains(paths.branches(identity), checkout_branch) or related
end

local function context(opts)
	local current_branch = opts.current_branch or paths.current_branch
	local checkouts = opts.checkouts or paths.checkouts
	local cwd = opts.cwd or vim.fn.getcwd()
	local relative = vim.fs.relpath(dirs.projects, vim.fs.abspath(cwd))
	local project = relative and paths.project(cwd) or nil
	local source = vim.fs.normalize(vim.fs.abspath(opts.file))
	local artifact_dir = project and vim.fs.joinpath(dirs.artifacts, project) or nil
	if artifact_dir == nil or vim.fs.relpath(artifact_dir, source) == nil or artifact_dir == source then
		return nil
	end
	local branch = current_branch(cwd)
	return {
		cwd = cwd,
		source = source,
		readable = discovery.readable(source),
		checkout_branch = branch,
		related = not paths.is_default(branch) and vim.tbl_contains(checkouts(source), cwd),
		blocks_writable = opts.blocks_writable or require("neoplane.terms.artifacts.merge_queue").blocks_writable,
	}
end

local function exempt_source(step, source)
	local sources = type(step.source) == "table" and step.source or { step.source }
	local matches = step.source == nil
	for _, name in ipairs(sources) do
		matches = matches or step_matches_source({ source = name, target = step.target }, source)
	end
	if not matches then
		return nil
	end
	local selected_source = step.source == nil and source or nil
	for _, name in ipairs(sources) do
		local candidate = vim.fs.joinpath(vim.fs.dirname(source), name)
		if step_matches_source({ source = name, target = step.target }, source) then
			candidate = source
		end
		if discovery.readable(candidate) then
			step.source = name
			selected_source = candidate
		end
	end
	return selected_source
end

local function available_step(configured_step, ctx, selected, resume)
	validate_step(configured_step)
	local step = vim.deepcopy(configured_step)
	local source, task, selection
	if resume or not steps.is_lifecycle(step) then
		source = ctx.readable and exempt_source(step, ctx.source)
	else
		task = selected and selected.task or paths.task_owner(ctx.source)
		if not task then
			return nil
		end
		if step.source == nil then
			source = ctx.readable and ctx.source
		else
			selection = selected or lifecycle_source.select(step, task)
			if not selection or selection.path ~= ctx.source or (selected and lifecycle_source.check(selection)) then
				return nil
			end
			source, step.source = selection.path, vim.fs.basename(selection.path)
		end
	end
	local blocked = not resume and has_target(step, ctx.source)
	step.target = type(step.target) == "table" and step.target[1] or step.target
	if
		source
		and not blocked
		and is_available(step, source, ctx.checkout_branch, ctx.related, ctx.blocks_writable, resume)
	then
		return step, source, task, selection
	end
end

---Build definitions for a file. Presence callers can skip a dispatched prefix and individually tracked variants.
function M.for_file(opts)
	local definitions = {}
	local ctx = context(opts)
	if ctx == nil then
		return definitions
	end
	for _, configured_step in ipairs(opts.steps or {}) do
		local step, source, task, selection = available_step(configured_step, ctx, opts.selection)
		if step then
			for index, variant in ipairs(step.variants or { false }) do
				if
					index >= (opts.first_variant or 1)
					and not (opts.dispatched_variants and opts.dispatched_variants[index])
				then
					local item
					if selection then
						local ok, built = pcall(definition, step, source, ctx.cwd, variant or nil)
						if lifecycle_source.check(selection) then
							break
						end
						if not ok then
							error(built, 0)
						end
						item = built
					else
						item = definition(step, source, ctx.cwd, variant or nil)
					end
					item.lifecycle_task, item.source_selection = task, selection
					item.presence_variant = opts.presence and index or nil
					table.insert(definitions, item)
					if opts.presence and selection and selection.markdown then
						break
					end
				end
			end
		end
	end

	if opts.executables == false or not ctx.readable then
		return definitions
	end
	add_task_executables(
		definitions,
		ctx.source,
		ctx.cwd,
		ctx.checkout_branch,
		ctx.related,
		require("neoplane.terms.artifacts.tasks").executables(vim.fs.dirname(ctx.source))
	)
	return definitions
end

local function has_variant(step, variant)
	if variant == nil then
		return step.variants == nil
	end
	return vim.tbl_contains(step.variants or {}, variant)
end

---Whether `step` with `variant` would be offered for `opts.file` from `opts.cwd`, without building it.
---`opts.current_branch` and `opts.checkouts` replace `paths.current_branch` and `paths.checkouts`, so a caller
---checking many steps can share cached Git lookups. `opts.blocks_writable` can share merge queue checks.
---@param opts { cwd?: string, file: string, step: table, variant?: string, selection?: neoplane.LifecycleSource, current_branch?: fun(checkout: string): string?, checkouts?: fun(path: string): string[], blocks_writable?: fun(project: string): boolean }
---@return boolean
function M.is_enabled(opts)
	local ctx = context(opts)
	return ctx ~= nil and available_step(opts.step, ctx, opts.selection) ~= nil and has_variant(opts.step, opts.variant)
end

---Lookups for checking many steps in one go: Git, the merge queue and approvals are read once per checkout, source or
---project.
function M.lookup()
	local lookup = paths.checkout_lookup()
	local blocked, checks = {}, {}
	function lookup.check(selection)
		checks[selection.path] = checks[selection.path] or { lifecycle_source.check(selection) }
		return unpack(checks[selection.path], 1, 2)
	end
	function lookup.blocks_writable(project)
		if blocked[project] == nil then
			blocked[project] = require("neoplane.terms.artifacts.merge_queue").blocks_writable(project)
		end
		return blocked[project]
	end
	return lookup
end

---Whether the step menu would offer `step` for `task` if its winning source were the current buffer. `is_enabled` decides,
---after the rules that need neither YAML nor Git, then the approval, have ruled out most tasks.
---@return boolean eligible
---@return string? failure what went wrong when the source could not be inspected, read or parsed
local function is_eligible(step, task, lookup)
	if step.source == nil then
		return false
	end
	local selection, failure = lifecycle_source.resolve(step, task.path)
	if not selection then
		return false, failure
	end
	local file = selection.path
	if has_target(step, file) or not status_matches(step, paths.source(file)) then
		return false
	end
	local refusal, check_failure = lookup.check(selection)
	if refusal then
		return false, check_failure
	end
	return M.is_enabled({
		cwd = require("neoplane.terms.artifacts.cwd").artifact_checkout(file, lookup.checkouts(file)),
		file = file,
		step = step,
		variant = (step.variants or {})[1],
		current_branch = lookup.current_branch,
		checkouts = lookup.checkouts,
		blocks_writable = lookup.blocks_writable,
	})
end

---Raise on an invalid step, as the step menu does.
function M.validate()
	for _, step in ipairs(steps.all()) do
		validate_step(step)
	end
end

---A function giving the position in `steps` of the latest eligible step of a task, nil without one. An eligible step has a
---`source` and the step menu would offer it from its winning source, whatever the working directory is. It builds no step
---definition, so it calls no step function. Its lookups are shared between the tasks it is given and never refreshed, so
---each pass over the tasks takes a new one. The function never raises: a step that cannot be checked does not count. With
---a list of `failures`, it checks every step and adds to the list what went wrong: a source that cannot be inspected, read
---or parsed, which the step menu treats as a refusal, or an unexpected error.
---@param lookup? table from `M.lookup`, to share with other checks of the same pass
---@return fun(task: table, failures?: string[]): integer?
function M.eligibility(lookup)
	lookup = lookup or M.lookup()
	return function(task, failures)
		local configured, latest = config.steps or {}, nil
		for position = #configured, 1, -1 do
			if latest and not failures then
				break
			end
			local ok, result, failure = pcall(is_eligible, configured[position], task, lookup)
			if not ok then
				failure = tostring(result)
			elseif result then
				latest = latest or position
			end
			if failures and failure and not vim.list_contains(failures, failure) then
				table.insert(failures, 1, failure)
			end
		end
		return latest
	end
end

local function link(definition)
	if definition.artifact_dir then
		require("neoplane.terms.artifacts.cwd").link(
			definition.cwd,
			definition.artifact_dir,
			definition.artifact_source
		)
	end
end

---Whether running `definition` starts a terminal, rather than opening a file or only calling `on_success`.
---@param definition table
---@return boolean
function M.has_terminal(definition)
	return definition.tag == "agent" or definition.workflow ~= nil or definition.cmd ~= nil
end

function M.refuse(definition, reason, forking)
	if forking and forking.finished then
		return false
	end
	local launch = definition.auto_launch
	if definition.on_source_refused then
		definition.on_source_refused()
	end
	if launch then
		launch.unavailable = true
	end
	if forking then
		require("neoplane.terms").finish_fork(forking, nil, {})
	end
	if not launch and not definition.auto_step then
		vim.notify("Cannot run " .. definition.name .. ": " .. reason, vim.log.levels.WARN)
	end
	return false
end

local function source_refusal(definition, claim)
	if definition.source_selection then
		return lifecycle_source.check(definition.source_selection, definition.presence_lock, claim)
	end
	if definition.lifecycle_task and not paths.task_exists(definition.lifecycle_task) then
		return "new lifecycle runs require a directory task"
	end
	if
		definition.task_path
		and definition.step_source
		and paths.task_owner(definition.step_source) ~= definition.task_path
	then
		return "the owning task changed"
	end
end

local function run_ready(definition, forking, confirmed, preparation, on_handoff)
	local function cancelled()
		return forking and forking.finished
	end
	if definition.refusal then
		return vim.notify(definition.refusal, vim.log.levels.ERROR)
	end
	if cancelled() then
		return
	end
	if definition.tag == "agent" then
		definition.agent = definition.agent or require("neoplane.agent_selection").default()
	end
	if preparation then
		local selection = definition.source_selection
		local reason, committed =
			lifecycle_source.record(selection, preparation.claim, definition, definition.presence_lock, cancelled)
		if reason then
			return M.refuse(definition, reason, forking)
		end
		if cancelled() then
			return
		end
		lifecycle_source.refresh(selection, cancelled)
		if cancelled() then
			return
		end
		reason = lifecycle_source.check_recorded(selection, preparation.claim, definition.presence_lock, committed)
		if reason then
			return M.refuse(definition, reason, forking)
		end
		preparation.release()
	else
		local reason = source_refusal(definition)
		if reason then
			return M.refuse(definition, reason, forking)
		end
		if definition.step_label and definition.step_source and vim.endswith(definition.step_source, ".md") then
			require("neoplane.helpers.frontmatter").update(definition.step_source, function(frontmatter)
				steps.record(frontmatter, definition)
			end)
		end
	end
	if on_handoff then
		on_handoff()
	end
	if not M.has_terminal(definition) then
		if definition.tag == nil and definition.on_success == nil then
			return
		end
		local function execute(ok)
			if not ok then
				return start_guard.fail(forking, "no worktree at " .. definition.cwd)
			end
			link(definition)
			if definition.tag == "open" then
				local path = require("neoplane.helpers.project_file").get_project_file(definition.cwd)
					or vim.fs.joinpath(definition.cwd, "README.md")
				require("neoplane.helpers.file_windows").show(path)
			else
				definition.on_success()
			end
			require("neoplane.terms").finish_fork(forking)
		end
		if definition.source_selection and forking and forking.definition_ready then
			return execute(true)
		end
		return require("neoplane.git").ensure_worktree(definition.cwd, start_guard.wrap(forking, execute))
	end
	definition.key = definition.name
	definition.display_name = definition.name
	definition.cmd_expanded = true
	local query = confirmed and vim.tbl_extend("force", {}, definition, { confirm = false }) or definition
	require("neoplane.terms").start(query, forking)
end

local function run(definition, terminal, confirmed)
	if definition.source_selection and text_lock.is_locked() then
		if definition.auto_launch or definition.auto_step then
			text_lock.schedule(require("neoplane.terms.artifacts.auto").wake)
			return M.refuse(definition, "waiting for text lock")
		end
		return text_lock.schedule(function()
			run(definition, terminal, confirmed)
		end)
	end
	local reason = source_refusal(definition)
	if reason then
		return M.refuse(definition, reason)
	end
	local preparation
	local selection = definition.source_selection
	if selection and selection.markdown and not definition.refusal then
		local claim, release = lifecycle_source.reserve(selection)
		if not claim then
			return M.refuse(definition, "the source already has a pending run")
		end
		preparation = { claim = claim, release = release }
	end
	if
		definition.refusal
		or not definition.checkout_project
		or not terminal and definition.tag == nil and definition.on_success == nil
	then
		if not preparation then
			return run_ready(definition, nil, confirmed)
		end
		local ok, result = pcall(run_ready, definition, nil, confirmed, preparation)
		preparation.release()
		if not ok then
			error(result, 0)
		end
		return result
	end
	local terms = require("neoplane.terms")
	local preparing = selection and vim.tbl_extend("force", definition, { hidden = true }) or definition
	local ok, forking = pcall(terms.fork, preparing, terminal, preparation and preparation.release)
	if not ok or not forking or forking.finished then
		if preparation then
			preparation.release()
		end
		if not ok then
			error(forking, 0)
		end
		if forking then
			return
		end
		if selection then
			return M.refuse(definition, "a matching run is already preparing")
		end
		return
	end
	local checking = true
	local on_failure = definition.on_failure
			and function(code, reason)
				if not checking then
					error(reason, 0)
				end
				checking = false
				definition.on_failure(code, reason)
			end
		or nil
	local function refuse_stale_source()
		local stale = source_refusal(definition, preparation and preparation.claim)
		if stale then
			M.refuse(definition, stale, forking)
			return true
		end
		return forking.finished
	end
	local function fail_checkout(reason)
		if refuse_stale_source() then
			return
		end
		start_guard.fail(forking, reason)
		if on_failure then
			on_failure(nil, reason)
		end
	end
	local finish_preparation = start_guard.wrap(forking, function(ok)
		if not ok then
			return fail_checkout("no worktree at " .. definition.cwd)
		end
		terms.set_fork_cwd(forking, definition.cwd)
		forking.definition_ready = true
		run_ready(definition, forking, confirmed, preparation, function()
			checking = false
		end)
	end, on_failure)
	local prepare_worktree = start_guard.wrap(forking, function(checkout)
		if not checkout then
			return fail_checkout("no checkout of " .. definition.checkout_project)
		end
		if selection and refuse_stale_source() then
			return
		end
		definition.cwd = definition.checkout_branch
				and paths.checkout(definition.checkout_project, definition.checkout_branch)
			or checkout
		require("neoplane.git").ensure_worktree(definition.cwd, function(ok)
			if selection then
				return text_lock.run(function()
					finish_preparation(ok)
				end)
			end
			return finish_preparation(ok)
		end)
	end, on_failure)
	start_guard.wrap(forking, function()
		if not forking.finished then
			require("neoplane.git").ensure_project(definition.checkout_project, prepare_worktree)
		end
	end, on_failure)()
end

function M.run(definition)
	local terminal = M.has_terminal(definition)
	if terminal and definition.confirm == true and not definition.auto_launch and not definition.refusal then
		if definition.source_selection and text_lock.is_locked() then
			return text_lock.schedule(function()
				M.run(definition)
			end)
		end
		local reason = source_refusal(definition)
		if reason then
			return M.refuse(definition, reason)
		end
		return require("neoplane.helpers.confirm")("Run " .. definition.name .. "?", function(confirmed)
			if confirmed then
				run(definition, terminal, confirmed)
			elseif definition.on_failure then
				definition.on_failure(nil, "the run was not confirmed")
			end
		end)
	end
	return run(definition, terminal)
end

local function current_cwd(file)
	local cwd = require("neoplane.terms.artifacts.cwd").context_dir()
	if cwd == nil then
		local project = paths.artifact_project(file)
		cwd = project and paths.expected_checkout(project) or vim.fn.getcwd()
	end
	return cwd
end

function M.select_for_current_file()
	local file = vim.api.nvim_buf_get_name(0)
	local cwd = current_cwd(file)
	local definitions = vim.tbl_filter(function(item)
		return not source_refusal(item)
	end, M.for_file({ cwd = cwd, file = file, steps = steps.all() }))
	if vim.fn.filereadable(file) == 1 and vim.fn.executable(file) == 1 then
		table.insert(definitions, { name = "exec", cmd = { vim.fs.abspath(file) }, cwd = cwd })
	end
	vim.ui.select(definitions, {
		prompt = "Start Buffer Step: ",
		format_item = function(definition_)
			return definition_.name
		end,
	}, function(definition_)
		if definition_ == nil then
			return
		end
		M.run(definition_)
	end)
end

---Copy of `configured` whose source is the one name matching `file`, or nil when the step does not take `file`.
local function step_for_file(configured, file)
	local step = vim.deepcopy(configured)
	if step.source == nil then
		return step
	end
	for _, name in ipairs(type(step.source) == "table" and step.source or { step.source }) do
		if vim.fs.basename(file) == name then
			step.source = name
			return step
		end
	end
end

---Resume the agent session of the step recorded in the frontmatter of the current buffer (see `steps.record`). A record
---without an `agent` entry gets the agent and title its step has now. An agent that gives its sessions no
---title at launch (`untitled_sessions`) resumes the last one of the checkout. A launch field set to `false` is one that the
---options of the agent and its alias must not fill in.
function M.resume_current_file()
	local file = vim.fs.abspath(vim.api.nvim_buf_get_name(0))
	local record = require("neoplane.yaml").read(0)
	local label = record.step
	if label == nil then
		return vim.notify("No step recorded in " .. file, vim.log.levels.WARN)
	end
	assert(type(label) == "string", "Frontmatter step must be a string")
	local name, variant = label:match("^([^:]+):(.+)$")
	name = name or label
	local configured = vim.iter(config.steps or {}):find(function(step)
		return step.name == name
	end)
	if configured == nil then
		return vim.notify("Unknown step " .. name, vim.log.levels.ERROR)
	end
	local ctx = context({ cwd = current_cwd(file), file = file })
	local step = step_for_file(configured, file)
	local task = paths.task_owner(file)
	local available = ctx and task and step and has_variant(step, variant) and available_step(step, ctx, nil, true)
	if not available then
		return vim.notify("Step " .. label .. " is not available for " .. file, vim.log.levels.ERROR)
	end
	local item = definition(available, ctx.source, ctx.cwd, variant)
	if item.tag ~= "agent" then
		return vim.notify("Step " .. label .. " is not an agent step", vim.log.levels.ERROR)
	end
	if record.agent ~= nil then
		assert(type(record.agent) == "string", "Frontmatter agent must be a string")
		if item.agent ~= nil and item.agent ~= record.agent then
			item.alias = nil
		end
		item.agent, item.title = record.agent, record.session
	end
	item.agent = item.agent or require("neoplane.agent_selection").default()
	if require("neoplane.agents." .. item.agent).untitled_sessions then
		item.title = false
	end
	item.prompt, item.skill = false, false
	item.confirm, item.step_label, item.on_success = nil, nil, nil
	item.resume, item.ignore_alias_cmd = true, true
	M.run(item)
end

return M
