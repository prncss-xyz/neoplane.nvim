local M = {}

local group = vim.api.nvim_create_augroup("neoplane-terminal-host", { clear = true })

---@type neoplane.Terminal?
local shown

local function resolve(value, ...)
	if type(value) == "function" then
		return value(...)
	end
	return value
end

local function float_config()
	local float = assert(require("neoplane.config").terminal, "Missing terminal config").float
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

local function release()
	shown.window = nil
	shown = nil
end

---Display a terminal buffer in the host window, opening the host when it is closed.
---The terminal previously shown in the host loses its `window`.
---@param terminal neoplane.Terminal
---@return integer window
function M.show(terminal)
	local window
	if shown then
		window = shown.window
		shown.window = nil
		vim.api.nvim_win_set_buf(window, terminal.bufnr)
		vim.api.nvim_win_set_config(window, float_config())
		vim.api.nvim_set_current_win(window)
	else
		window = vim.api.nvim_open_win(terminal.bufnr, true, float_config())
		vim.api.nvim_create_autocmd("WinClosed", {
			group = group,
			pattern = tostring(window),
			once = true,
			callback = function()
				if shown and shown.window == window then
					release()
				end
			end,
		})
	end
	shown = terminal
	terminal.window = window
	vim.wo[window].number = false
	vim.wo[window].relativenumber = false
	vim.wo[window].sidescrolloff = 0
	return window
end

---The terminal currently displayed in the host window.
---@return neoplane.Terminal?
function M.current()
	return shown
end

---Close the host window.
function M.hide()
	local window = assert(shown, "No terminal is shown").window
	release()
	vim.api.nvim_win_close(window, true)
end

vim.api.nvim_create_autocmd("VimResized", {
	group = group,
	callback = function()
		if shown then
			vim.api.nvim_win_set_config(shown.window, float_config())
		end
	end,
})

return M
