local M = {}
local panel_utils = require("neoplane.helpers.panel")
local task_actions = require("neoplane.helpers.task_actions")
local term_rows = require("neoplane.terms.term_rows")
local text_lock = require("neoplane.helpers.text_lock")

local format_term = require("neoplane.terms.format_item").format_item(false, false)
local get_last_file_win = require("neoplane.helpers.win_history").get_last_file_win

local state
local last_mode
local last_root
local namespace = vim.api.nvim_create_namespace("neoplane-task-panel")
local eligible_namespace = vim.api.nvim_create_namespace("neoplane-task-panel-eligible")
local eligible_group = "NeoplaneEligibleTask"
local eligible_priority = 4097
local events = vim.api.nvim_create_augroup("neoplane-task-panel-focus", { clear = true })

local function default_root(artifacts)
	local artifact_cwd = require("neoplane.terms.artifacts.cwd")
	local dir = artifact_cwd.context_dir()
	if not dir and artifact_cwd.contains(vim.api.nvim_buf_get_name(0)) then
		return artifacts
	end
	dir = dir or vim.fn.getcwd()

	local projects = require("neoplane.config").dirs.projects
	local relative = vim.fs.relpath(projects, vim.fs.abspath(dir))
	if relative == nil or relative == "." then
		return artifacts
	end
	return artifact_cwd.for_project(dir)
end

local function clear()
	vim.api.nvim_clear_autocmds({ group = events })
	if state then
		last_mode, last_root = state.mode, state.root
		if state.unsubscribe then
			state.unsubscribe()
		end
	end
	state = nil
end

local function close()
	local panel = state
	clear()
	if panel and vim.api.nvim_win_is_valid(panel.win) then
		panel_utils.close_window(panel.win)
	end
	if panel and vim.api.nvim_buf_is_valid(panel.buf) then
		vim.api.nvim_buf_delete(panel.buf, { force = true })
	end
end

local function has_prefix(parts, prefix)
	for index, part in ipairs(prefix) do
		if parts[index] ~= part then
			return false
		end
	end
	return true
end

local function unknown_status(status, status_names)
	return not status_names[status] and not vim.startswith(status, "ERROR:")
end

local function logical_status(task, status_names)
	return vim.startswith(task.logical_status, "ERROR:") and task.logical_status
		or unknown_status(task.status, status_names) and "ERROR:UNKNOWN TAG"
		or task.logical_status
end

local function merge_marker(task)
	local merge = task and require("neoplane.terms.artifacts.merge_queue").state(task)
	if not merge then
		return ""
	end
	return "  [merge " .. merge.state .. (merge.reason and ", " .. merge.reason or "") .. "]"
end

local function add_owner(directories, directory, owner)
	directories[directory] = directories[directory] or {}
	table.insert(directories[directory], owner)
end

---Terms listed under each non-flat task, ended ones included, by the task path joined with `/`. A task owns its
---artifact folder and its worktree, and a term goes to every owner of the deepest artifact folder or checkout holding
---it, so a checkout with no owner lists its terms nowhere. An unlinked checkout belongs to the tasks whose branch names
---it. A linked one belongs to the tasks its links select: for a linked file the nearest task folder at or above it, for a
---linked folder every task folder inside it. A checkout that is also a task's artifact folder is owned by both the tasks
---of that folder and those of the checkout, each listing a term once.
---@param tasks table[] indexed tasks
---@param links { get: fun(checkout: string): string[], string[] }
local function terms_by_task(tasks, links)
	local items = require("neoplane.terms").panel_history.filter(function()
		return true
	end)
	if #items == 0 then
		return {}
	end
	local paths = require("neoplane.terms.artifacts.paths")
	local task_owners, branches = {}, {}
	for _, task in ipairs(tasks) do
		if not task.flat then
			local owner = table.concat(task.parts, "/")
			add_owner(task_owners, vim.fs.normalize(task.cwd), owner)
			local identity = paths.source(task.path, "task.md")
			if not identity.default then
				add_owner(branches, vim.fs.normalize(paths.checkout(identity.project, identity.branch)), owner)
			end
		end
	end
	local directories = vim.tbl_extend("force", {}, task_owners)

	local function checkout_owners(checkout)
		local sources, linked = links.get(checkout)
		if #sources == 0 and #linked == 0 then
			return branches[checkout] or {}
		end
		local owners = {}
		for _, folder in ipairs(paths.linked_tasks(sources, linked, task_owners)) do
			vim.list_extend(owners, task_owners[folder])
		end
		return owners
	end

	local function holding(directory)
		if directories[directory] then
			return directories[directory]
		end
		for parent in vim.fs.parents(directory) do
			if directories[parent] then
				return directories[parent]
			end
		end
		return {}
	end

	local locate = paths.checkout_locator()
	local resolved, result = {}, {}
	for _, item in ipairs(items) do
		local directory = vim.fs.normalize(item.term.shell_dir or item.cwd)
		local checkout = locate(directory)
		if checkout and not resolved[checkout] then
			resolved[checkout] = true
			local owners = vim.list_extend({}, task_owners[checkout] or {})
			for _, owner in ipairs(checkout_owners(checkout)) do
				if not vim.list_contains(owners, owner) then
					table.insert(owners, owner)
				end
			end
			directories[checkout] = owners
		end
		for _, owner in ipairs(holding(directory)) do
			add_owner(result, owner, item)
		end
	end
	for _, owned in pairs(result) do
		term_rows.sort(owned)
	end
	return result
end

local function create_rows(tasks, statuses, status_names, root_parts, terms)
	local result = {}
	local listed_terms = {}
	local function append_terms(owner, group)
		for _, item in ipairs(terms[owner] or {}) do
			local row = term_rows.row(item, format_term)
			row.owner, row.group = owner, group
			table.insert(listed_terms, row)
			table.insert(result, row)
		end
	end
	append_terms(table.concat(root_parts, "/"))
	local mode_statuses = {}
	for _, status in ipairs(statuses) do
		mode_statuses[status] = true
	end
	local error_groups = { { name = "ERROR:UNKNOWN TAG", broken = true } }
	local seen_errors = { ["ERROR:UNKNOWN TAG"] = true }
	for _, task in ipairs(tasks) do
		local status = logical_status(task, status_names)
		if vim.startswith(status, "ERROR:") and not seen_errors[status] and not mode_statuses[status] then
			seen_errors[status] = true
			table.insert(error_groups, { name = status })
		end
	end
	table.sort(error_groups, function(left, right)
		return left.name < right.name
	end)
	local groups = error_groups
	for _, status in ipairs(statuses) do
		table.insert(groups, { name = status })
	end
	for _, group in ipairs(groups) do
		local root = { children = {} }
		for _, task in ipairs(tasks) do
			local matches = logical_status(task, status_names) == group.name
			if matches and #task.parts > #root_parts and has_prefix(task.parts, root_parts) then
				local node = root
				for index = #root_parts + 1, #task.parts do
					local name = task.parts[index]
					node.children[name] = node.children[name] or { name = name, children = {} }
					node = node.children[name]
				end
				node.task = task
			end
		end

		if not vim.tbl_isempty(root.children) then
			local heading_index = #result + 1
			local function append(node, depth, parts)
				local names = vim.tbl_keys(node.children)
				table.sort(names, function(left, right)
					return require("neoplane.terms.artifacts.tasks").precedes({ left }, { right })
				end)
				for _, name in ipairs(names) do
					local child = node.children[name]
					local child_parts = vim.deepcopy(parts)
					table.insert(child_parts, name)
					local has_children = not vim.tbl_isempty(child.children)
					local function append_row(task)
						local icon = task and task.flat and "󰈙" or "󰉋"
						local decoration = string.rep("  ", depth) .. icon .. " "
						table.insert(result, {
							text = decoration .. name .. merge_marker(task),
							title = { start_col = #decoration, end_col = #decoration + #name },
							status = group.name,
							broken = group.broken,
							parts = child_parts,
							has_children = has_children,
							cwd = task and task.cwd or nil,
							task = task,
						})
					end
					append_row(child.task)
					append_terms(table.concat(child_parts, "/"), group.name)
					if has_children then
						append(child, depth + 1, child_parts)
					end
				end
			end
			append(root, 0, vim.deepcopy(root_parts))
			local count = #vim.tbl_filter(function(row)
				return row.task ~= nil
			end, vim.list_slice(result, heading_index))
			local label = group.name .. ":"
			table.insert(result, heading_index, {
				text = string.format("%s (%d):", group.name, count),
				filter_text = label,
				status = group.name,
				broken = group.broken,
				parts = {},
				folder = state.root,
				status_heading = true,
			})
		end
	end
	term_rows.append_statuses(listed_terms)
	return result
end

---Whether two rows show the same thing, whatever their current text.
local function same_row(row, selected)
	return row.item == selected.item
		and row.owner == selected.owner
		and row.group == selected.group
		and row.status == selected.status
		and row.root == selected.root
		and row.footer == selected.footer
		and vim.deep_equal(row.parts, selected.parts)
end

---@return integer?
local function line_of(previous)
	for index, row in ipairs(state.rows) do
		if same_row(row, previous) then
			return index
		end
	end
end

local function keep_cursor(previous)
	local line = line_of(previous)
	if line then
		vim.api.nvim_win_set_cursor(state.win, { line, vim.api.nvim_win_get_cursor(state.win)[2] })
	end
end

local function active_task_line()
	local path = state.active_file
	if not path or path == "" then
		return nil
	end
	local selected, depth
	for index, row in ipairs(state.rows) do
		local task = row.task
		if task and (task.flat and task.files[path] or (not task.flat and vim.startswith(path, task.cwd .. "/"))) then
			if not depth or #task.parts > depth then
				selected, depth = index, #task.parts
			end
		end
	end
	return selected
end

---Tasks without subtasks: a task with subtasks shows only as an ancestor of its subtasks.
local function leaf_tasks(tasks)
	local parents = {}
	for _, task in ipairs(tasks) do
		for length = 1, #task.parts - 1 do
			parents[table.concat(task.parts, "/", 1, length)] = true
		end
	end
	return vim.tbl_filter(function(task)
		return not parents[table.concat(task.parts, "/")]
	end, tasks)
end

local function is_open(panel)
	return panel ~= nil and state == panel and vim.api.nvim_buf_is_valid(panel.buf)
end

---Color the titles of the listed tasks found eligible by the last finished check, above the highlight of their row.
---The default color is set each time because a new color scheme can clear the group.
local function highlight_eligible(panel)
	vim.api.nvim_set_hl(0, eligible_group, { default = true, link = "DiagnosticOk" })
	vim.api.nvim_buf_clear_namespace(panel.buf, eligible_namespace, 0, -1)
	for index, row in ipairs(panel.rows) do
		if row.task and panel.eligible[row.task.path] then
			vim.api.nvim_buf_set_extmark(panel.buf, eligible_namespace, index - 1, row.title.start_col, {
				end_col = row.title.end_col,
				hl_group = eligible_group,
				priority = eligible_priority,
			})
		end
	end
end

---Notify the failures that the previous finished check did not have, so that refreshes do not repeat them.
local function report_failures(panel, failures)
	local added = vim.tbl_filter(function(failure)
		return not vim.list_contains(panel.failures, failure)
	end, failures)
	panel.failures = failures
	if #added > 0 then
		text_lock.run(function()
			vim.notify("Cannot check eligible lifecycle steps:\n" .. table.concat(added, "\n"), vim.log.levels.WARN)
		end)
	end
end

---Find in the background which listed tasks have an eligible lifecycle step, then update their titles. The panel keeps the
---colors of the last finished check meanwhile. Only one check runs at a time, and it always finishes, so that frequent
---requests cannot hold the colors back: those made during it lead to one more check.
local function check_eligible(panel)
	if panel.checking then
		panel.outdated = true
		return
	end
	panel.checking, panel.outdated = true, false
	local listed = panel.listed
	local eligible, failures = {}, {}
	require("neoplane.helpers.discovery").run(function()
		local is_eligible = require("neoplane.terms.artifacts.commands").eligibility()
		for _, task in ipairs(listed) do
			local result, problems = is_eligible(task)
			if result then
				eligible[task.path] = true
			end
			for _, problem in ipairs(problems) do
				table.insert(failures, table.concat(task.parts, "/") .. ": " .. problem)
			end
		end
	end, function()
		return is_open(panel)
	end, function(ok, problem)
		panel.checking = false
		if not is_open(panel) then
			return
		end
		panel.eligible = eligible
		highlight_eligible(panel)
		report_failures(panel, ok and failures or { tostring(problem) })
		if panel.outdated and is_open(panel) then
			check_eligible(panel)
		end
	end)
end

local function draw()
	if not is_open(state) then
		return
	end
	local previous = state.filter == nil
		and vim.api.nvim_win_is_valid(state.win)
		and state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
	local drawn = state.drawn
	if drawn and drawn.filter ~= state.filter then
		drawn = nil
	end
	local moved = drawn and state.filter_index ~= drawn.index
	local selected = drawn and not moved and drawn.row
	local tasks = require("neoplane.terms.artifacts.tasks").get()
	state.tasks = leaf_tasks(tasks)
	local relative_root = assert(vim.fs.relpath(state.artifacts, state.root))
	local root_parts = relative_root == "." and {} or vim.split(relative_root, "/", { plain = true })
	local statuses = assert(state.mode_statuses[state.mode], "Unknown task panel mode: " .. state.mode)
	state.status_names = require("neoplane.terms.artifacts.statuses").order()
	state.rows = create_rows(state.tasks, statuses, state.status_names, root_parts, terms_by_task(tasks, state.links))
	table.insert(state.rows, 1, {
		text = string.format("%s [%s]", relative_root, state.mode),
		root = true,
		folder = state.root,
	})
	local has_tasks = vim.iter(state.rows):any(function(row)
		return row.status_heading
	end)
	if not has_tasks then
		table.insert(state.rows, { text = "No artifact tasks" })
	end
	state.listed = vim.iter(state.rows)
		:map(function(row)
			return row.task
		end)
		:totable()
	state.rows = panel_utils.filter_rows(state.rows, state.filter)
	local count = #vim.tbl_filter(function(row)
		return row.task ~= nil
	end, state.rows)
	table.insert(state.rows, { text = "count: " .. count, footer = true })
	local lines = vim.tbl_map(function(row)
		return row.text
	end, state.rows)
	vim.bo[state.buf].modifiable = true
	vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
	vim.bo[state.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(state.buf, namespace, 0, -1)
	for index, row in ipairs(state.rows) do
		vim.api.nvim_buf_set_extmark(state.buf, namespace, index - 1, 0, {
			end_col = #row.text,
			hl_group = row.highlight
				or (row.root or row.footer) and "Comment"
				or (row.status_heading and "DiagnosticWarn")
				or (row.task and "DiagnosticInfo")
				or "NeoTreeDirectoryName",
		})
	end
	highlight_eligible(state)
	if previous then
		keep_cursor(previous)
	end
	if selected then
		state.filter_index = line_of(selected) or state.filter_index
	end
	if not panel_utils.highlight_filter(state, namespace) then
		local line = active_task_line()
		if line then
			vim.api.nvim_buf_set_extmark(state.buf, namespace, line - 1, 0, {
				line_hl_group = "Visual",
			})
		end
	end
	state.drawn = nil
	if state.filter then
		local row = state.rows[state.filter_index]
		local chosen = state.filter_index > 1 and (moved or selected and selected.footer)
		if row.footer and not chosen then
			row = nil
		end
		state.drawn = { filter = state.filter, index = state.filter_index, row = row }
	end
end

---Draw the panel from the last finished eligibility check.
local function redraw()
	text_lock.run(draw)
end

local function render()
	text_lock.run(function()
		draw()
		if is_open(state) then
			check_eligible(state)
		end
	end)
end

function M.list_tasks()
	local tasks = vim.list_extend({}, require("neoplane.terms.artifacts.tasks").get())
	table.sort(tasks, function(left, right)
		return require("neoplane.terms.artifacts.tasks").precedes(left.parts, right.parts)
	end)
	return tasks
end

local function cursor_row()
	return state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
end

local function open_selected()
	local selected = cursor_row()
	if not selected then
		return
	end
	if selected.item then
		return selected.item.term:focus()
	end
	task_actions.open(state.tasks, function(task)
		if logical_status(task, state.status_names) ~= selected.status then
			return false
		end
		for index, part in ipairs(selected.parts) do
			if task.parts[index] ~= part then
				return false
			end
		end
		return true
	end, selected.task)
end

local function set_root()
	local selected = cursor_row()
	if not selected or not selected.has_children then
		return
	end
	state.root = vim.fs.joinpath(state.artifacts, unpack(selected.parts))
	render()
end

local function project_root()
	local path = state.active_file
	if not path or path == "" then
		return
	end
	if vim.fs.relpath(state.artifacts, path) == "." then
		state.root = state.artifacts
		return render()
	end
	local paths = require("neoplane.terms.artifacts.paths")
	local project = paths.artifact_project(path)
	if not project then
		local relative = vim.fs.relpath(require("neoplane.config").dirs.projects, path)
		if relative == nil or relative == "." then
			return
		end
		project = paths.project(path)
	end
	state.root = paths.project_artifacts(project)
	render()
end

local function up_root()
	if state.root == state.artifacts then
		project_root()
		return
	end
	state.root = vim.fs.dirname(state.root)
	render()
end

local function change_mode(delta)
	local index = vim.fn.index(state.modes, state.mode)
	assert(index >= 0, "Unknown task panel mode: " .. state.mode)
	state.mode = state.modes[(index + delta) % #state.modes + 1]
	render()
end

local function filter_panel()
	local panel = state
	panel_utils.open_filter(panel, {
		render = redraw,
		valid = function()
			return state == panel
		end,
		same = same_row,
		accept = open_selected,
	})
end

function M.toggle()
	if state and vim.api.nvim_win_is_valid(state.win) then
		close()
		return
	end
	clear()
	local config = require("neoplane.config")
	local width = config.task_panel.width
	local artifacts = config.dirs.artifacts
	local root = last_root and vim.fs.relpath(artifacts, last_root) and last_root or default_root(artifacts)
	local mode_statuses = require("neoplane.terms.artifacts.statuses").modes()
	local modes = vim.tbl_keys(mode_statuses)
	table.sort(modes)
	local win, buf = panel_utils.open_window(width, "neoplane-task-panel")
	state = {
		win = win,
		buf = buf,
		rows = {},
		tasks = {},
		listed = {},
		eligible = {},
		failures = {},
		mode = (last_mode and mode_statuses[last_mode] and last_mode) or config.tasks.default_mode or modes[1],
		modes = modes,
		mode_statuses = mode_statuses,
		artifacts = artifacts,
		root = root,
		links = require("neoplane.terms.artifacts.paths").link_cache(),
	}
	local panel = state
	local file_win = get_last_file_win()
	state.active_file = file_win and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(file_win)) or nil
	local function refresh()
		if state == panel and vim.api.nvim_win_is_valid(panel.win) then
			render()
		end
	end
	local unsubscribe_tasks = require("neoplane.terms.artifacts.tasks").subscribe(function()
		panel.links.forget()
		refresh()
	end)
	local unsubscribe_merges = require("neoplane.terms.artifacts.merge_queue").subscribe(refresh)
	local schedule_refresh, stop_refresh = panel_utils.refresher(refresh, function()
		panel.links.forget()
	end)
	local term_events = { create = true, focus = true, status = true, cwd = true, detach = true }
	local unsubscribe_terms = require("neoplane.terms").subscribe(function(event, item)
		if event.type == "preparing" or event.type == "processing" then
			schedule_refresh()
		elseif term_events[event.type] then
			if event.type ~= "status" and item.cwd then
				local checkout =
					require("neoplane.terms.artifacts.paths").checkout_locator()(item.term.shell_dir or item.cwd)
				if checkout then
					panel.links.forget(checkout)
				end
			end
			schedule_refresh()
		end
	end)
	state.unsubscribe = function()
		unsubscribe_tasks()
		unsubscribe_merges()
		unsubscribe_terms()
		stop_refresh()
	end
	local operations = vim.tbl_extend("error", task_actions.operations(cursor_row, render), {
		mergeable = function()
			task_actions.on_task(cursor_row(), require("neoplane.helpers.prompt").mark_mergeable)
		end,
		filter = filter_panel,
		next_mode = function()
			change_mode(1)
		end,
		previous_mode = function()
			change_mode(-1)
		end,
		set_root = set_root,
		project_root = project_root,
		up_root = up_root,
		open = open_selected,
		close = close,
	})
	panel_utils.bind(panel, config.task_panel.keybindings, operations)
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = events,
		buffer = buf,
		callback = function()
			if state == panel then
				clear()
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = events,
		buffer = buf,
		callback = function()
			if state ~= panel then
				return
			end
			local line = active_task_line()
			if line then
				vim.api.nvim_win_set_cursor(win, { line, #(state.rows[line].text:match("^%s*") or "") })
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = events,
		callback = function(args)
			if state ~= panel or args.buf == buf then
				return
			end
			local path = vim.api.nvim_buf_get_name(args.buf)
			if vim.bo[args.buf].buftype == "" and path ~= "" then
				panel.active_file = path
				render()
			end
		end,
	})
	vim.api.nvim_create_autocmd("DirChanged", {
		group = events,
		callback = function(args)
			local artifact_cwd = require("neoplane.terms.artifacts.cwd")
			if
				state ~= panel
				or require("neoplane.git").vacating
				or artifact_cwd.contains(vim.api.nvim_buf_get_name(0))
			then
				return
			end
			local dir = vim.fs.abspath(args.file)
			local relative = vim.fs.relpath(config.dirs.projects, dir)
			if relative == nil or relative == "." then
				return
			end
			local project_artifacts = artifact_cwd.for_project(dir)
			if vim.fs.relpath(panel.root, project_artifacts) == nil then
				panel.root = project_artifacts
				render()
			end
		end,
	})
	render()
	local line = active_task_line()
	if line then
		vim.api.nvim_win_set_cursor(win, { line, #(state.rows[line].text:match("^%s*") or "") })
	end
end

return M
