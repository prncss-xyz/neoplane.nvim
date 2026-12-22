local M = {}

M.open_files_do_not_replace_types = require("neoplane.config").open_files_do_not_replace_types

function M.can_focus(win)
	if
		not vim.api.nvim_win_is_valid(win)
		or vim.api.nvim_win_get_tabpage(win) ~= vim.api.nvim_get_current_tabpage()
	then
		return false
	end
	local config = vim.api.nvim_win_get_config(win)
	if config.relative ~= "" or config.external then
		return false
	end
	local buf = vim.api.nvim_win_get_buf(win)
	local ft = vim.bo[buf].filetype
	return vim.bo[buf].buftype == ""
		and ft ~= "neo-tree"
		and not vim.tbl_contains(M.open_files_do_not_replace_types, ft)
end

function M.can_replace(win)
	return M.can_focus(win) and not vim.wo[win].winfixbuf
end

function M.open(path, bufnr)
	local win = require("neoplane.helpers.win_history").get_last_file_win()
	if not win then
		return false
	end
	if bufnr then
		vim.api.nvim_win_set_buf(win, bufnr)
	else
		vim.api.nvim_win_call(win, function()
			require("neoplane.config").create(path)
		end)
	end
	vim.api.nvim_set_current_win(win)
	return true
end

---Get a window that can show another buffer in place of `win`: `win` itself, unless it has `winfixbuf`, such as a
---panel. Then it is the last file window, or, when there is none, a new split beside `win` with an empty buffer that is
---wiped once another one replaces it. The split resets every window option with `:set {option}<`: a local option
---takes its global value instead of the value `win` sets locally, and a global-local option loses its local value, so it
---keeps following the global.
---@param win integer
---@return integer
function M.ensure_replaceable_window(win)
	if not vim.wo[win].winfixbuf then
		return win
	end
	local file_win = require("neoplane.helpers.win_history").get_last_file_win()
	if file_win then
		return file_win
	end
	return vim.api.nvim_win_call(win, function()
		vim.cmd.vsplit({ mods = { split = "belowright" } })
		for name, info in pairs(vim.api.nvim_get_all_options_info()) do
			if info.scope == "win" then
				vim.cmd.set(name .. "<")
			end
		end
		vim.cmd.enew()
		vim.bo.bufhidden = "wipe"
		return vim.api.nvim_get_current_win()
	end)
end

---Focus the window `ensure_replaceable_window` gets for the current one, so that `:edit` and `:buffer` work.
function M.focus_replaceable_window()
	vim.api.nvim_set_current_win(M.ensure_replaceable_window(vim.api.nvim_get_current_win()))
end

---Show `bufnr`, or else open `path` with `config.create`, after `focus_replaceable_window`.
---@param path string|nil
---@param bufnr integer|nil
function M.show(path, bufnr)
	M.focus_replaceable_window()
	if bufnr then
		vim.cmd.buffer(bufnr)
	else
		require("neoplane.config").create(path)
	end
end

return M
