local M = {}
local panel_utils = require("neoplane.helpers.panel")
local task_actions = require("neoplane.helpers.task_actions")
local text_lock = require("neoplane.helpers.text_lock")

local state
local namespace = vim.api.nvim_create_namespace("neoplane-auto-panel")

local function close()
	local panel = state
	state = nil
	if panel then
		panel.unsubscribe()
		if vim.api.nvim_win_is_valid(panel.win) then
			panel_utils.close_window(panel.win)
		end
		if vim.api.nvim_buf_is_valid(panel.buf) then
			vim.api.nvim_buf_delete(panel.buf, { force = true })
		end
	end
end

local function create_rows(upcoming, filter, active)
	local tasks = panel_utils.filter_rows(
		vim.tbl_map(function(item)
			local step = item.step.name .. (item.variant and ":" .. item.variant or "")
			local checkout = item.cwd and vim.fs.basename(item.cwd)
				or "ambiguous: " .. table.concat(vim.tbl_map(vim.fs.basename, item.checkouts), ", ")
			return {
				kind = "upcoming",
				key = item.task.path,
				text = table.concat(item.task.parts, "/") .. "  " .. step .. "  → " .. checkout,
				parts = item.task.parts,
				details = "  " .. step .. "  → " .. checkout,
				task = item.task,
				status = item.task.logical_status,
				ambiguous = item.cwd == nil,
				working = active.is_busy(item.task.path),
			}
		end, upcoming),
		filter
	)
	local rows = {}
	local previous = {}
	for _, task in ipairs(tasks) do
		local shared = true
		for depth = 1, #task.parts - 1 do
			local part = task.parts[depth]
			shared = shared and previous[depth] == part
			if not shared then
				table.insert(rows, {
					kind = "directory",
					key = table.concat(task.parts, "/", 1, depth),
					text = string.rep("  ", depth - 1) .. part .. "/",
					parts = vim.list_slice(task.parts, 1, depth),
					directory = true,
				})
			end
		end
		local indent = string.rep("  ", #task.parts - 1)
		if task.working then
			indent = "● " .. indent:sub(3)
		end
		task.text = indent .. task.parts[#task.parts] .. task.details
		table.insert(rows, task)
		previous = task.parts
	end
	return rows, #tasks
end

local function merge_group(entry)
	return entry.task.project .. " → " .. (entry.target or "?")
end

local function merge_entries()
	local tasks = require("neoplane.terms.artifacts.tasks")
	local entries = vim.tbl_filter(function(entry)
		return entry.state ~= "skipped"
	end, require("neoplane.terms.artifacts.merge_queue").entries(tasks.get()))
	table.sort(entries, function(left, right)
		if merge_group(left) ~= merge_group(right) then
			return merge_group(left) < merge_group(right)
		end
		if left.state ~= right.state then
			return left.state == "running"
		end
		return tasks.precedes(left.task.parts, right.task.parts)
	end)
	return entries
end

local function create_merge_rows(entries, filter)
	local items = panel_utils.filter_rows(
		vim.tbl_map(function(entry)
			local details = "  " .. entry.state .. (entry.reason and "  " .. entry.reason or "")
			return {
				kind = "merge",
				key = entry.task.path,
				text = table.concat(entry.task.parts, "/") .. details,
				name = table.concat(entry.task.parts, "/", 2),
				details = details,
				group = merge_group(entry),
				task = entry.task,
				status = entry.task.logical_status,
				working = entry.state == "running",
			}
		end, entries),
		filter
	)
	local rows = {}
	local previous
	for _, item in ipairs(items) do
		if previous == nil then
			table.insert(rows, { kind = "merge_header", text = "merge queue:", header = true })
		end
		if item.group ~= previous then
			table.insert(rows, { kind = "merge_group", key = item.group, text = "  " .. item.group, directory = true })
			previous = item.group
		end
		item.text = (item.working and "●   " or "    ") .. item.name .. item.details
		table.insert(rows, item)
	end
	return rows, #items
end

---Draw the steps and merges of the last `render` through the current filter.
local function draw()
	if not state or not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	local rows, count = create_rows(state.upcoming, state.filter, require("neoplane.terms.artifacts.active"))
	local merge_rows, merge_count = create_merge_rows(state.merges, state.filter)
	local auto = require("neoplane.terms.artifacts.auto")
	local header = "auto mode: " .. auto.mode()
	local agent = require("neoplane.agent_selection").default()
	if agent then
		header = header .. " (" .. agent .. ")"
	end
	table.insert(rows, 1, { kind = "mode", text = header, header = true, select = auto.auto_trigger_next })
	table.insert(rows, 2, {
		kind = "stalled_term",
		text = "stalled term: " .. auto.stalled_term(),
		header = true,
		select = auto.select_stalled_term,
	})
	local limit_label = "max tasks: "
	local limit = tostring(auto.max_parallel_flows() or "unset")
	table.insert(rows, 3, {
		kind = "max_parallel_flows",
		text = limit_label .. limit,
		header = true,
		select = auto.input_max_parallel_flows,
		click = { after = #limit_label, last = #limit_label + #limit },
	})
	if count == 0 and merge_count == 0 then
		table.insert(rows, { kind = "empty", text = "No upcoming auto steps" })
	end
	vim.list_extend(rows, merge_rows)
	table.insert(rows, { kind = "count", text = "count: " .. count + merge_count })
	state.rows = rows
	vim.bo[state.buf].modifiable = true
	vim.api.nvim_buf_set_lines(
		state.buf,
		0,
		-1,
		false,
		vim.tbl_map(function(row)
			return row.text
		end, rows)
	)
	vim.bo[state.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(state.buf, namespace, 0, -1)
	for index, row in ipairs(rows) do
		vim.api.nvim_buf_set_extmark(state.buf, namespace, index - 1, 0, {
			end_col = #row.text,
			hl_group = row.ambiguous and "DiagnosticWarn"
				or row.task and "DiagnosticInfo"
				or row.directory and "NeoTreeDirectoryName"
				or "Comment",
		})
	end
	panel_utils.highlight_filter(state, namespace)
end

---Compute the upcoming steps and the merges, which reads Git, then draw them.
local function render()
	if not state or not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end
	state.upcoming = require("neoplane.terms.artifacts.auto").upcoming()
	state.merges = merge_entries()
	draw()
end

local function cursor_row()
	return state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
end

local function open_selected()
	local selected = cursor_row()
	if selected and selected.select then
		vim.schedule(selected.select)
	elseif selected and selected.task then
		task_actions.open({ selected.task }, function()
			return true
		end, selected.task)
	end
end

---Leave Insert mode, which a click from another window keeps, and select the row whose clickable text is under the
---mouse.
local function click_selected()
	vim.cmd.stopinsert()
	local mouse = vim.fn.getmousepos()
	if mouse.winid ~= state.win then
		return
	end
	local row = state.rows[mouse.line]
	if row and row.click and mouse.column > row.click.after and mouse.column <= row.click.last then
		vim.schedule(row.select)
	end
end

---Whether two rows show the same thing, whatever their current text.
local function same_row(row, selected)
	return row.kind == selected.kind and row.key == selected.key
end

local function filter_panel()
	local panel = state
	panel_utils.open_filter(panel, {
		render = function()
			if panel.merges then
				draw()
			else
				render()
			end
		end,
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
	local config = require("neoplane.config")
	local win, buf = panel_utils.open_window(config.auto_panel.width, "neoplane-auto-panel")
	local function refresh()
		text_lock.run(function()
			if state and state.buf == buf then
				render()
			end
		end)
	end
	local unsubscribers = {
		require("neoplane.terms.artifacts.tasks").subscribe(refresh),
		require("neoplane.terms.artifacts.auto").subscribe_auto(vim.schedule_wrap(refresh)),
		require("neoplane.terms.artifacts.merge_queue").subscribe(refresh),
		require("neoplane.agent_selection").subscribe(refresh),
	}
	state = {
		win = win,
		buf = buf,
		rows = {},
		unsubscribe = function()
			for _, unsubscribe in ipairs(unsubscribers) do
				unsubscribe()
			end
		end,
	}
	local panel = state
	local operations = vim.tbl_extend("error", task_actions.operations(cursor_row, render), {
		trigger = function()
			task_actions.on_task(cursor_row(), function(task)
				require("neoplane.terms.artifacts.auto").trigger_task(task.path)
			end)
		end,
		auto_mode = function()
			require("neoplane.terms.artifacts.auto").auto_trigger_next()
		end,
		stalled_term = function()
			require("neoplane.terms.artifacts.auto").select_stalled_term()
		end,
		max_parallel_flows = function()
			require("neoplane.terms.artifacts.auto").input_max_parallel_flows()
		end,
		filter = filter_panel,
		open = open_selected,
		close = close,
	})
	panel_utils.bind(panel, config.auto_panel.keybindings, operations)
	if vim.fn.maparg("<LeftRelease>", "n", false, true).buffer ~= 1 then
		vim.keymap.set({ "n", "i" }, "<LeftRelease>", click_selected, { buffer = buf, silent = true })
	end
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if state == panel then
				panel.unsubscribe()
				state = nil
			end
		end,
	})
	render()
	for line, row in ipairs(state.rows) do
		if row.task then
			vim.api.nvim_win_set_cursor(win, { line, #(row.text:match("^%s*") or "") })
			break
		end
	end
end

return M
