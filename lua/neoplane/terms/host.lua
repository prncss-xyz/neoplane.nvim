local M = {}
local last_window = require("neoplane.helpers.last_window")
local text_lock = require("neoplane.helpers.text_lock")

local group = vim.api.nvim_create_augroup("neoplane-terminal-host", { clear = true })

---An object the host can display: a terminal, or a pseudo-term's view.
---@class neoplane.Hosted
---@field bufnr integer
---@field window? integer computed by `index`: the host window, only while it displays the buffer
---@field winbar? string window-local winbar applied while displayed
---@field close fun(self: neoplane.Hosted)

---@class neoplane.HostStrategy
---@field open fun(bufnr: integer, allow_hidden?: boolean): integer?
---@field swap fun(window: integer, bufnr: integer) replaces the buffer of the shown item with the one of another item
---@field refresh fun(window: integer)
---@field settle fun(window: integer, displayed: boolean) adapts the window once it stops or resumes displaying the item

---@class neoplane.Host
---@field item neoplane.Hosted
---@field window integer
---@field strategy neoplane.HostStrategy
---@field settled_displayed boolean whether the window displayed the item when last settled
---@field settle_suspended? boolean a show is under way or no longer owns the window

---The item last shown, its window and that window's strategy. The window may have closed or display another buffer
---since; `current` tells.
---@type neoplane.Host?
local host

---@type neoplane.TerminalLayout?
local selected_layout

local autohide_suspended = false

local function resolve(value, ...)
	if type(value) == "function" then
		return value(...)
	end
	return value
end

local function terminal_config()
	return assert(require("neoplane.config").terminal, "Missing terminal config")
end

local function float_config()
	local float = terminal_config().float
	local size = { width = resolve(float.width), height = resolve(float.height) }
	return {
		relative = "editor",
		style = "minimal",
		border = resolve(float.border),
		width = size.width,
		height = size.height,
		row = resolve(float.row, size),
		col = resolve(float.col, size),
	}
end

local split_sides = {
	bottom = { direction = "below", axis = "height" },
	top = { direction = "above", axis = "height" },
	left = { direction = "left", axis = "width" },
	right = { direction = "right", axis = "width" },
}

---@return vim.api.keyset.win_config config
---@return neoplane.TerminalSplitAxis axis
local function split_config()
	local split = terminal_config().split
	local side = assert(split_sides[split.side], "Invalid terminal split side")
	return {
		split = side.direction,
		win = -1,
		[side.axis] = resolve(split.size, side.axis),
	}, side.axis
end

---@param window integer
---@param name string
---@param value any
local function set_local(window, name, value)
	vim.api.nvim_set_option_value(name, value, { scope = "local", win = window })
end

---@param window integer
---@param axis neoplane.TerminalSplitAxis?
local function set_winfix(window, axis)
	set_local(window, "winfixheight", axis == "height")
	set_local(window, "winfixwidth", axis == "width")
end

---Set the style of the host float, which is `minimal` only while its look is applied and once it closes. Neovim would
---otherwise force the `minimal` options on any buffer that replaces the item's; but it discards the options of a float
---freed as `minimal`, instead of giving them to the next window of its buffers.
---@param float integer
---@param style ""|"minimal"
local function set_style(float, style)
	vim.api.nvim_win_set_config(float, { style = style })
end

---Undo what `style = "minimal"` set in a float, keeping its other options, which Neovim saves for the buffer that leaves.
---@param float integer
local function clear_minimal_options(float)
	vim.api.nvim_win_call(float, function()
		vim.cmd.set("number< relativenumber< cursorline< cursorcolumn< foldcolumn< spell< list<")
		vim.cmd.set("signcolumn< statuscolumn< colorcolumn<")
	end)
	for name, added in pairs({ fillchars = "eob: ", winhighlight = "EndOfBuffer:" }) do
		local items = vim.split(vim.api.nvim_get_option_value(name, { scope = "local", win = float }), ",")
		local kept = vim.tbl_filter(function(item)
			return item ~= added
		end, items)
		set_local(float, name, table.concat(kept, ","))
	end
end

---Close a host window. A close from a non-nested autocommand fires no `WinClosed`, so a float is made `minimal` here.
---@param window integer
local function close_window(window)
	if vim.api.nvim_win_get_config(window).relative ~= "" then
		set_style(window, "minimal")
	end
	vim.api.nvim_win_close(window, true)
end

---Move the buffer of a float to an ordinary split placed and sized as the split layout, which takes focus only when
---the float had it.
---@param float integer
local function move_to_split(float)
	local focused = vim.api.nvim_get_current_win() == float
	local split = vim.api.nvim_win_call(float, function()
		return vim.api.nvim_open_win(vim.api.nvim_win_get_buf(float), false, (split_config()))
	end)
	if focused then
		vim.api.nvim_set_current_win(split)
	end
	close_window(float)
end

---@param float integer
local function refresh_float(float)
	vim.api.nvim_win_set_config(float, vim.tbl_extend("force", float_config(), { style = "" }))
end

local function open_window(bufnr, config, allow_hidden)
	if not allow_hidden then
		return vim.api.nvim_open_win(bufnr, false, config)
	end
	local ok, result = pcall(vim.api.nvim_open_win, bufnr, false, config)
	if ok then
		return result
	end
	if result ~= "Window was closed immediately" or not vim.api.nvim_buf_is_loaded(bufnr) then
		error(result, 0)
	end
end

---@type table<neoplane.TerminalLayout, neoplane.HostStrategy>
local strategies = {
	float = {
		open = function(bufnr, allow_hidden)
			local window = open_window(bufnr, float_config(), allow_hidden)
			if not window then
				return
			end
			set_style(window, "")
			vim.api.nvim_create_autocmd("WinClosed", {
				group = group,
				pattern = tostring(window),
				once = true,
				callback = function()
					set_style(window, "minimal")
				end,
			})
			return window
		end,
		swap = function(window, bufnr)
			set_style(window, "minimal")
			clear_minimal_options(window)
			vim.api.nvim_win_set_buf(window, bufnr)
		end,
		refresh = refresh_float,
		settle = function(window, displayed)
			if not displayed then
				move_to_split(window)
			end
		end,
	},
	split = {
		open = function(bufnr, allow_hidden)
			local config, axis = split_config()
			local window = open_window(bufnr, config, allow_hidden)
			if window then
				set_winfix(window, axis)
			end
			return window
		end,
		swap = vim.api.nvim_win_set_buf,
		refresh = function() end,
		settle = function(window, displayed)
			set_winfix(window, displayed and split_sides[terminal_config().split.side].axis or nil)
		end,
	},
}

---@param window integer
---@param hosted neoplane.Hosted
local function displays(window, hosted)
	return vim.api.nvim_win_is_valid(window) and vim.api.nvim_win_get_buf(window) == hosted.bufnr
end

---The host while its window displays its item.
---@return neoplane.Host?
local function displayed_host()
	return host and displays(host.window, host.item) and host or nil
end

---Get the `__index` metamethod of a hosted object: `window` is computed from what the host window displays at that
---moment, so replacing its buffer by any means hides the object, and any other key is looked up in `methods`.
---@param methods table
---@return fun(hosted: neoplane.Hosted, key: any): any
function M.index(methods)
	return function(hosted, key)
		if key ~= "window" then
			return methods[key]
		end
		local displayed = displayed_host()
		if displayed and displayed.item == hosted then
			return displayed.window
		end
	end
end

---The item currently displayed in the host window.
---@return neoplane.Hosted?
function M.current()
	local displayed = displayed_host()
	return displayed and displayed.item
end

---The layout used when the host opens: the one set at runtime, else the configured one.
---@return neoplane.TerminalLayout
function M.layout()
	return selected_layout or terminal_config().layout
end

---@param hosted neoplane.Hosted
---@param allow_hidden? boolean
---@return neoplane.Host?
local function open_host(hosted, allow_hidden)
	local strategy = assert(strategies[M.layout()], "Invalid terminal layout")
	local window = strategy.open(hosted.bufnr, allow_hidden)
	if window then
		return { item = hosted, window = window, strategy = strategy, settled_displayed = true }
	end
end

---@param window integer
---@param hosted neoplane.Hosted
local function set_hosted_options(window, hosted)
	set_local(window, "number", false)
	set_local(window, "relativenumber", false)
	set_local(window, "sidescrolloff", 0)
	set_local(window, "winbar", hosted.winbar or "")
end

local function partial_window(existing)
	local window
	for _, candidate in ipairs(vim.api.nvim_list_wins()) do
		if not existing[candidate] then
			if window then
				return
			end
			window = candidate
		end
	end
	return window
end

local function close_partial(window, hosted)
	if window and (not host or host.window ~= window) and displays(window, hosted) then
		close_window(window)
	end
end

local function restore_swap(previous, shown, focused)
	if host ~= shown then
		return
	end
	local window = previous.window
	if not displays(window, previous.item) and not displays(window, shown.item) then
		previous.settle_suspended = true
		host = nil
		return
	end
	host = previous
	local was_suspended = previous.settle_suspended
	previous.settle_suspended = true
	if not displays(window, previous.item) then
		pcall(previous.strategy.swap, window, previous.item.bufnr)
	end
	if host ~= previous then
		return
	end
	if not displays(window, previous.item) then
		host = nil
		return
	end
	pcall(previous.strategy.refresh, window)
	pcall(set_hosted_options, window, previous.item)
	if vim.api.nvim_get_current_win() == window and vim.api.nvim_win_is_valid(focused) then
		pcall(vim.api.nvim_set_current_win, focused)
	end
	previous.settle_suspended = was_suspended
end

---Display a hosted buffer, keeping the previous host in its window if the show fails and still owns that window.
---@param hosted neoplane.Hosted
---@param allow_hidden? boolean keep a loaded preview when an autocmd successfully hides it
---@return integer? window
function M.show(hosted, allow_hidden)
	local previous = displayed_host()
	local original = host
	local focused = vim.api.nvim_get_current_win()
	local shown, existing
	local function owns_view(owns, reason)
		if owns then
			return true
		end
		if not allow_hidden or not vim.api.nvim_buf_is_loaded(hosted.bufnr) then
			error(reason, 0)
		end
		if host == shown then
			if previous then
				previous.settle_suspended = true
			end
			host = nil
		elseif not previous then
			close_partial(shown.window, hosted)
		end
		return false
	end
	local ok, result = pcall(function()
		if previous then
			shown = vim.tbl_extend("force", previous, { item = hosted, settle_suspended = true })
			host = shown
			if previous.item ~= hosted then
				shown.strategy.swap(shown.window, hosted.bufnr)
			end
		else
			existing = {}
			for _, window in ipairs(vim.api.nvim_list_wins()) do
				existing[window] = true
			end
			shown = open_host(hosted, allow_hidden)
			if not shown or not owns_view(host == original, "Terminal host changed while opening") then
				return
			end
			shown.settle_suspended = true
			host = shown
		end
		if not owns_view(host == shown and displays(shown.window, hosted), "Terminal host changed while showing") then
			return
		end
		if previous then
			shown.strategy.refresh(shown.window)
		end
		vim.api.nvim_set_current_win(shown.window)
		if not owns_view(host == shown and displays(shown.window, hosted), "Terminal host changed while entering") then
			return
		end
		set_hosted_options(shown.window, hosted)
		shown.settle_suspended = nil
		return shown.window
	end)
	if ok then
		return result
	end
	if previous then
		restore_swap(previous, shown, focused)
	else
		if host == shown then
			host = original
		end
		local window = shown and shown.window or existing and partial_window(existing)
		pcall(close_partial, window, hosted)
	end
	error(result, 0)
end

function M.restore(previous, failed)
	local shown = M.current()
	if
		previous
		and previous ~= failed
		and previous.bufnr
		and vim.api.nvim_buf_is_valid(previous.bufnr)
		and (not shown or shown == failed)
	then
		M.show(previous)
	end
end

---@param window integer
local function blank(window)
	vim.api.nvim_win_set_buf(window, vim.api.nvim_create_buf(false, true))
	set_winfix(window)
end

---@param window integer
local function vacate(window)
	if last_window.is_of_editor(window) then
		blank(window)
	else
		close_window(window)
	end
end

---Close the host window, or replace its buffer with a scratch buffer when it is the last
---non-floating window of the only tabpage, where closing it would exit the editor.
function M.hide()
	local window = assert(displayed_host(), "No terminal is shown").window
	host = nil
	vacate(window)
end

---Set the layout for every terminal until Neovim exits, without changing the config.
---A shown terminal is moved to a host in the new layout, keeping its buffer and job;
---the host opens in the tabpage of the previous one and takes focus only when the previous one had it.
---@param layout neoplane.TerminalLayout
function M.set_layout(layout)
	assert(layout == "float" or layout == "split", "Invalid terminal layout")
	selected_layout = layout
	local shown = displayed_host()
	if not shown or shown.strategy == strategies[layout] then
		return
	end
	local previous = shown.window
	local previous_focused = vim.api.nvim_get_current_win() == previous
	local moved
	vim.api.nvim_win_call(previous, function()
		moved = assert(open_host(shown.item))
	end)
	host = moved
	if previous_focused then
		vim.api.nvim_set_current_win(moved.window)
	end
	set_hosted_options(moved.window, moved.item)
	if last_window.is_of_tabpage(previous) then
		blank(previous)
	else
		close_window(previous)
	end
end

---Switch between the float and split layouts, as `set_layout` does, away from the layout of
---the shown host if any.
function M.toggle_layout()
	local shown = displayed_host()
	local from = shown and shown.strategy or strategies[M.layout()]
	M.set_layout(from == strategies.float and "split" or "float")
end

---Run `fn` without the float host hiding when `fn` moves focus to a non-floating window.
---@param fn fun()
function M.without_autohide(fn)
	assert(not autohide_suspended, "Autohide is already suspended")
	autohide_suspended = true
	local ok, err = pcall(fn)
	autohide_suspended = false
	if not ok then
		error(err, 0)
	end
end

vim.api.nvim_create_autocmd("WinEnter", {
	group = group,
	nested = true,
	callback = function()
		local window = vim.api.nvim_get_current_win()
		local shown = displayed_host()
		if
			not autohide_suspended
			and shown
			and shown.strategy == strategies.float
			and shown.window ~= window
			and vim.api.nvim_win_get_config(window).relative == ""
		then
			M.hide()
		end
	end,
})

vim.api.nvim_create_autocmd("VimResized", {
	group = group,
	callback = function()
		local shown = displayed_host()
		if shown then
			shown.strategy.refresh(shown.window)
		end
	end,
})

vim.api.nvim_create_autocmd("BufWinEnter", {
	group = group,
	callback = function()
		local entered = host
		if not entered then
			return
		end
		text_lock.schedule(function()
			local displayed = displays(entered.window, entered.item)
			if
				not entered.settle_suspended
				and (not host or host == entered or host.window ~= entered.window)
				and vim.api.nvim_win_is_valid(entered.window)
				and displayed ~= entered.settled_displayed
			then
				entered.settled_displayed = displayed
				entered.strategy.settle(entered.window, displayed)
			end
		end)
	end,
})

return M
