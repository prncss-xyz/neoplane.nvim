local M = {}
local text_lock = require("neoplane.helpers.text_lock")

---Open a panel window on the left, focused, with a new scratch buffer it keeps: `winfixbuf` makes `:edit` and
---`:buffer` raise E1513 there, so code that may run from a panel shows buffers with `file_windows.show`. The window
---options are local to the window and its buffer, so windows split from the panel do not inherit them. A window that
---outlives the panel buffer, being the last one, can show other buffers again.
---@param width integer
---@param filetype string
---@return integer win
---@return integer buf
function M.open_window(width, filetype)
	vim.cmd(string.format("topleft %dvsplit", width))
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(win, buf)
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].filetype = filetype
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	vim.wo[win][0].cursorline = true
	vim.wo[win][0].number = false
	vim.wo[win][0].relativenumber = false
	vim.wo[win][0].signcolumn = "no"
	vim.wo[win][0].winfixwidth = true
	vim.wo[win][0].winfixbuf = true
	vim.wo[win][0].wrap = false
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if vim.api.nvim_win_is_valid(win) then
				vim.wo[win][0].winfixbuf = false
			end
		end,
	})
	return win, buf
end

---Close a panel window. The last non-floating window of the only tabpage cannot be closed, so it is kept and made
---ordinary with `file_windows.blank`, which wipes the panel buffer.
---@param win integer
function M.close_window(win)
	if require("neoplane.helpers.last_window").is_of_editor(win) then
		require("neoplane.helpers.file_windows").blank(win)
	else
		vim.api.nvim_win_close(win, false)
	end
end

-- Case-insensitive literal words must all occur in the row's filter_text, else its displayed text.
function M.filter_rows(rows, query)
	if query and query ~= "" then
		local words = vim.split(vim.fn.tolower(query), "%s+", { trimempty = true })
		return vim.tbl_filter(function(row)
			local text = vim.fn.tolower(row.filter_text or row.text)
			for _, word in ipairs(words) do
				if not text:find(word, 1, true) then
					return false
				end
			end
			return true
		end, rows)
	end
	return rows
end

---@return integer? line of the row of `panel` showing the same thing as `row`
local function line_of(panel, row, same)
	for line, candidate in ipairs(panel.rows) do
		if same(candidate, row) then
			return line
		end
	end
end

---Replace the rows of a panel and its text. The cursor and the selected match of the filter stay on the same row, or at the
---same line once that row is gone. While the filter popup is the current window, the cursor only follows the selected
---match, so its row does not count. A filter that matches nothing selects the footer, which then counts as no match.
---@param panel table
---@param rows table[] at least one row
---@param same fun(row: table, previous: table): boolean
function M.replace_rows(panel, rows, same)
	local follows_match = panel.filter ~= nil and vim.api.nvim_get_current_win() == panel.filter_popup
	local has_cursor = not follows_match and vim.api.nvim_win_is_valid(panel.win)
	local previous = has_cursor and panel.rows[vim.api.nvim_win_get_cursor(panel.win)[1]]
	local drawn = panel.drawn
	if drawn and drawn.filter ~= panel.filter then
		drawn = nil
	end
	local moved = drawn and panel.filter_index ~= drawn.index
	local selected = drawn and not moved and drawn.row
	panel.rows = rows
	vim.bo[panel.buf].modifiable = true
	vim.api.nvim_buf_set_lines(
		panel.buf,
		0,
		-1,
		false,
		vim.tbl_map(function(row)
			return row.text
		end, rows)
	)
	vim.bo[panel.buf].modifiable = false
	local line = previous and line_of(panel, previous, same)
	if line then
		vim.api.nvim_win_set_cursor(panel.win, { line, vim.api.nvim_win_get_cursor(panel.win)[2] })
	end
	panel.drawn = nil
	if panel.filter then
		local index = selected and line_of(panel, selected, same) or panel.filter_index
		panel.filter_index = math.min(index, #rows)
		local row = rows[panel.filter_index]
		local chosen = panel.filter_index > 1 and (moved or selected and selected.footer)
		panel.drawn = {
			filter = panel.filter,
			index = panel.filter_index,
			row = (not row.footer or chosen) and row or nil,
		}
	end
end

---Text lines of a panel left above its filter popup, which takes three with its border.
local function lines_above_popup(win)
	return vim.fn.getwininfo(win)[1].height - 3
end

---Scroll the panel, only as far as needed, so that the selected row shows above the filter popup, and move its cursor
---there so that Neovim keeps it in view. A panel with no line above the popup is left alone, and so is any panel while
---the popup is not the current window, since the cursor may then be the user's.
local function reveal_selected(panel)
	if vim.api.nvim_get_current_win() ~= panel.filter_popup or not vim.api.nvim_win_is_valid(panel.win) then
		return
	end
	local above = lines_above_popup(panel.win)
	if above < 1 then
		return
	end
	local line = panel.filter_index
	vim.api.nvim_win_call(panel.win, function()
		local topline = math.max(math.min(vim.fn.winsaveview().topline, line), line - above + 1)
		vim.fn.winrestview({ lnum = line, col = 0, topline = topline })
	end)
end

function M.highlight_filter(panel, namespace)
	if panel.filter == nil then
		return false
	end
	if #panel.rows > 0 then
		panel.filter_index = math.min(panel.filter_index or 1, #panel.rows)
		vim.api.nvim_buf_set_extmark(panel.buf, namespace, panel.filter_index - 1, 0, { line_hl_group = "Visual" })
		reveal_selected(panel)
	end
	return true
end

---Coalesce calls of the returned `refresh` into one deferred call of `render`. It is also called every minute, after
---`tick`, to update status ages, until `stop` is called.
---@param render fun()
---@param tick? fun()
---@return fun() refresh
---@return fun() stop
function M.refresher(render, tick)
	local pending = false
	local function refresh()
		if pending then
			return
		end
		pending = true
		text_lock.schedule(function()
			pending = false
			render()
		end)
	end
	local timer = assert(vim.uv.new_timer())
	timer:start(
		60000,
		60000,
		vim.schedule_wrap(function()
			if tick then
				tick()
			end
			refresh()
		end)
	)
	return refresh, function()
		timer:stop()
		timer:close()
	end
end

-- panel owns win, buf, rows and transient filter/filter_index fields; replace_rows adds drawn.
-- options supplies render(), valid(), same(row, selected), and accept().
-- Cancelling returns to the row the cursor was on, or to its line when that row is gone.
function M.open_filter(panel, options)
	if panel.filter_popup and vim.api.nvim_win_is_valid(panel.filter_popup) then
		vim.api.nvim_set_current_win(panel.filter_popup)
		vim.cmd.startinsert()
		return
	end
	local render = options.render
	local original_view = vim.api.nvim_win_call(panel.win, vim.fn.winsaveview)
	local original_row = panel.rows[original_view.lnum]
	local scrolloff = vim.wo[panel.win][0].scrolloff
	vim.wo[panel.win][0].scrolloff = 0
	local function restore_panel()
		vim.wo[panel.win][0].scrolloff = scrolloff
		local view = vim.deepcopy(original_view)
		if original_row then
			local line = line_of(panel, original_row, options.same)
			if line then
				view.topline = math.max(1, view.topline + line - view.lnum)
				view.lnum = line
			end
		end
		vim.api.nvim_win_call(panel.win, function()
			vim.fn.winrestview(view)
		end)
	end
	local input = vim.api.nvim_create_buf(false, true)
	local function popup_geometry()
		return {
			relative = "win",
			win = panel.win,
			row = lines_above_popup(panel.win),
			col = 0,
			width = math.max(vim.api.nvim_win_get_width(panel.win) - 2, 1),
			height = 1,
		}
	end
	local popup = vim.api.nvim_open_win(
		input,
		true,
		vim.tbl_extend("error", popup_geometry(), { style = "minimal", border = "single" })
	)
	panel.filter_popup = popup
	vim.bo[input].bufhidden = "wipe"
	vim.wo[popup].winblend = 0
	vim.wo[popup][0].winfixbuf = true
	vim.bo[input].buftype = "prompt"
	vim.fn.prompt_setprompt(input, "")
	local timer = assert(vim.uv.new_timer())
	local pending = false
	local finished = false
	local function apply_filter()
		pending = false
		local query = vim.api.nvim_buf_get_lines(input, -2, -1, false)[1]
		if query == panel.filter then
			return
		end
		panel.filter = query
		panel.filter_index = 1
		render()
	end
	local function finish(accept)
		if finished then
			return
		end
		finished = true
		panel.filter_popup = nil
		timer:stop()
		timer:close()
		if accept and pending and options.valid() then
			apply_filter()
		end
		local selected = panel.rows[panel.filter_index or 1]
		panel.filter = nil
		panel.filter_index = nil
		vim.cmd.stopinsert()
		if vim.api.nvim_win_is_valid(popup) then
			vim.api.nvim_win_close(popup, true)
		end
		if not options.valid() or not vim.api.nvim_win_is_valid(panel.win) then
			return
		end
		vim.api.nvim_set_current_win(panel.win)
		render()
		restore_panel()
		if accept and selected and not selected.footer then
			local line = line_of(panel, selected, options.same)
			if line then
				vim.api.nvim_win_set_cursor(panel.win, { line, #(panel.rows[line].text:match("^%s*") or "") })
				options.accept()
			end
		end
	end
	local lifecycle = vim.api.nvim_create_augroup("neoplane_filter_" .. input, {})
	local function update_popup()
		if vim.api.nvim_win_is_valid(popup) and vim.api.nvim_win_is_valid(panel.win) then
			vim.api.nvim_win_set_config(popup, popup_geometry())
			reveal_selected(panel)
		end
	end
	vim.api.nvim_create_autocmd("WinResized", {
		group = lifecycle,
		callback = update_popup,
	})
	vim.api.nvim_create_autocmd("OptionSet", {
		group = lifecycle,
		pattern = "winbar",
		callback = function()
			vim.schedule(update_popup)
		end,
	})
	vim.api.nvim_create_autocmd("WinEnter", {
		group = lifecycle,
		buffer = input,
		callback = function()
			reveal_selected(panel)
		end,
	})
	local function close_popup()
		text_lock.schedule(function()
			if vim.api.nvim_win_is_valid(popup) then
				vim.api.nvim_win_close(popup, true)
			end
		end)
	end
	vim.api.nvim_create_autocmd("WinClosed", {
		group = lifecycle,
		pattern = tostring(panel.win),
		once = true,
		callback = close_popup,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = lifecycle,
		buffer = panel.buf,
		once = true,
		callback = close_popup,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = input,
		once = true,
		callback = function()
			panel.filter_popup = nil
			vim.api.nvim_del_augroup_by_id(lifecycle)
			if not finished then
				finished = true
				timer:stop()
				timer:close()
				panel.filter = nil
				panel.filter_index = nil
				text_lock.schedule(function()
					if options.valid() and vim.api.nvim_win_is_valid(panel.win) then
						render()
						restore_panel()
					end
				end)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		buffer = input,
		callback = function()
			if finished or not options.valid() then
				return
			end
			pending = true
			timer:stop()
			timer:start(100, 0, function()
				text_lock.schedule(function()
					if not finished and options.valid() and vim.api.nvim_buf_is_valid(input) then
						apply_filter()
					end
				end)
			end)
		end,
	})
	vim.keymap.set({ "n", "i" }, "<Esc>", function()
		finish(false)
	end, { buffer = input })
	local function move(delta)
		if #panel.rows == 0 then
			return
		end
		panel.filter_index = ((panel.filter_index or 1) - 1 + delta) % #panel.rows + 1
		render()
	end
	local operations = {
		next = function()
			move(1)
		end,
		previous = function()
			move(-1)
		end,
		accept = function()
			finish(true)
		end,
	}
	for binding, operation in pairs(require("neoplane.config").filter.keybindings) do
		vim.keymap.set(
			{ "n", "i" },
			binding,
			assert(operations[operation], "Unknown filter operation: " .. operation),
			{
				buffer = input,
			}
		)
	end
	panel.filter = ""
	panel.filter_index = 1
	render()
	vim.cmd.startinsert()
end

function M.show_help(bindings)
	local keys = vim.tbl_keys(bindings)
	table.sort(keys)
	local width = 0
	for _, key in ipairs(keys) do
		width = math.max(width, vim.fn.strdisplaywidth(key))
	end
	local lines = {}
	for _, key in ipairs(keys) do
		table.insert(lines, key .. string.rep(" ", width - vim.fn.strdisplaywidth(key) + 2) .. bindings[key])
	end
	local content_width = 0
	for _, line in ipairs(lines) do
		content_width = math.max(content_width, vim.fn.strdisplaywidth(line))
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = math.max(0, math.floor((vim.o.lines - #lines) / 2) - 1),
		col = math.max(0, math.floor((vim.o.columns - content_width) / 2)),
		width = content_width,
		height = #lines,
		style = "minimal",
		border = "single",
	})
	for _, key in ipairs({ "q", "<Esc>", "h" }) do
		vim.keymap.set("n", key, function()
			vim.api.nvim_win_close(win, true)
		end, { buffer = buf, silent = true, nowait = true })
	end
end

-- Operations receive the panel state; help always describes its configured bindings.
function M.bind(panel, bindings, operations)
	local handlers = vim.tbl_extend("force", operations, {
		help = function()
			M.show_help(bindings)
		end,
	})
	for binding, operation in pairs(bindings) do
		local handler = assert(handlers[operation], "Unknown panel operation: " .. operation)
		vim.keymap.set("n", binding, function()
			handler(panel)
		end, { buffer = panel.buf, silent = true, nowait = true })
	end
end

return M
