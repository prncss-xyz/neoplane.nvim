local M = {}

local group = vim.api.nvim_create_augroup("neoplane-terminal-host", { clear = true })

---An object the host can display: a terminal, or a pseudo-term's view.
---@class neoplane.Hosted
---@field bufnr integer
---@field window? integer set by the host only while the buffer is displayed in the host window
---@field winbar? string window-local winbar applied while displayed
---@field close fun(self: neoplane.Hosted)

---@type neoplane.Hosted?
local shown

local hosted_strategy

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

local strategies = {
	float = {
		open = function(bufnr, enter)
			return vim.api.nvim_open_win(bufnr, enter, float_config())
		end,
		refresh = function(window)
			vim.api.nvim_win_set_config(window, float_config())
		end,
	},
	split = {
		open = function(bufnr, enter)
			local config, axis = split_config()
			local window = vim.api.nvim_open_win(bufnr, enter, config)
			set_winfix(window, axis)
			return window
		end,
		refresh = function() end,
	},
}

local function forget_shown()
	shown.window = nil
	shown = nil
	hosted_strategy = nil
end

---The layout used when the host opens: the one set at runtime, else the configured one.
---@return neoplane.TerminalLayout
function M.layout()
	return selected_layout or terminal_config().layout
end

---@param bufnr integer
---@param enter boolean
---@return integer window
local function open_host(bufnr, enter)
	hosted_strategy = assert(strategies[M.layout()], "Invalid terminal layout")
	local window = hosted_strategy.open(bufnr, enter)
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		pattern = tostring(window),
		once = true,
		callback = function()
			if shown and shown.window == window then
				forget_shown()
			end
		end,
	})
	return window
end

---@param window integer
---@param hosted neoplane.Hosted
local function set_hosted_options(window, hosted)
	set_local(window, "number", false)
	set_local(window, "relativenumber", false)
	set_local(window, "sidescrolloff", 0)
	set_local(window, "winbar", hosted.winbar or "")
end

---Display a hosted buffer in the host window, opening the host when it is closed.
---The item previously shown in the host loses its `window`.
---@param hosted neoplane.Hosted
---@return integer window
function M.show(hosted)
	local window
	if shown then
		window = shown.window
		shown.window = nil
		vim.api.nvim_win_set_buf(window, hosted.bufnr)
		hosted_strategy.refresh(window)
		vim.api.nvim_set_current_win(window)
	else
		window = open_host(hosted.bufnr, true)
	end
	shown = hosted
	hosted.window = window
	set_hosted_options(window, hosted)
	return window
end

---The item currently displayed in the host window.
---@return neoplane.Hosted?
function M.current()
	return shown
end

---Forget `hosted` when the host shows it, leaving its window as it is; for an item whose buffer is gone.
---@param hosted neoplane.Hosted
function M.release(hosted)
	if shown == hosted then
		forget_shown()
	end
end

---Close the item shown in the host when it is another one than `hosted`.
---@param hosted neoplane.Hosted
---@return boolean yielded true when another item was shown and has been closed
function M.yield_to(hosted)
	if shown == nil or shown == hosted then
		return false
	end
	shown:close()
	return true
end

local function is_last_window_of_tabpage(window)
	if vim.api.nvim_win_get_config(window).relative ~= "" then
		return false
	end
	return #vim.tbl_filter(function(win)
		return vim.api.nvim_win_get_config(win).relative == ""
	end, vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(window))) == 1
end

local function is_last_window_of_editor(window)
	return #vim.api.nvim_list_tabpages() == 1 and is_last_window_of_tabpage(window)
end

---@param window integer
local function blank(window)
	vim.api.nvim_win_set_buf(window, vim.api.nvim_create_buf(false, true))
	set_winfix(window)
end

---@param window integer
---@return boolean kept true when the window was kept with a scratch buffer instead of closed
local function vacate(window)
	if is_last_window_of_editor(window) then
		blank(window)
		return true
	end
	vim.api.nvim_win_close(window, true)
	return false
end

---Close the host window, or replace its buffer with a scratch buffer when it is the last
---non-floating window of the only tabpage, where closing it would exit the editor.
function M.hide()
	if vacate(assert(shown, "No terminal is shown").window) then
		forget_shown()
	end
end

---Set the layout for every terminal until Neovim exits, without changing the config.
---A shown terminal is moved to a host in the new layout, keeping its buffer and job;
---the host opens in the tabpage of the previous one and takes focus only when the previous one had it.
---@param layout neoplane.TerminalLayout
function M.set_layout(layout)
	assert(layout == "float" or layout == "split", "Invalid terminal layout")
	selected_layout = layout
	if not shown or hosted_strategy == strategies[layout] then
		return
	end
	local previous = shown.window
	local previous_focused = vim.api.nvim_get_current_win() == previous
	shown.window = vim.api.nvim_win_call(previous, function()
		return open_host(shown.bufnr, false)
	end)
	if previous_focused then
		vim.api.nvim_set_current_win(shown.window)
	end
	set_hosted_options(shown.window, shown)
	if is_last_window_of_tabpage(previous) then
		blank(previous)
	else
		vim.api.nvim_win_close(previous, true)
	end
end

---Switch between the float and split layouts, as `set_layout` does, away from the layout of
---the shown host if any.
function M.toggle_layout()
	local from = shown and hosted_strategy or strategies[M.layout()]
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
		if
			not autohide_suspended
			and shown
			and hosted_strategy == strategies.float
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
		if shown then
			hosted_strategy.refresh(shown.window)
		end
	end,
})

return M
