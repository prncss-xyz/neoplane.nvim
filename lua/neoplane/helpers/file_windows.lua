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

---Give `win` a new empty buffer and reset every window option with
---`:set {option}<`: a local option takes its global value instead of the value `win` sets locally, and a global-local
---option loses its local value, so it keeps following the global.
---@param win integer
function M.blank(win)
	vim.api.nvim_win_call(win, function()
		for name, info in pairs(vim.api.nvim_get_all_options_info()) do
			if info.scope == "win" then
				vim.cmd.set(name .. "<")
			end
		end
		vim.cmd.enew()
	end)
end

---Wipe `buf` when it is hidden, unless it has a name by then or `bufhidden` has been set on it since.
---Autocommands may not see it being named, under `:noautocmd` or in an autocommand without `nested`, so its name is also
---checked at `SafeState`, and at `BufLeave` and `WinClosed`, which come before Neovim reads `bufhidden` to wipe it.
---When it is named unseen and hidden before the next `SafeState`, it is still wiped if hiding it is unseen too.
---Otherwise it is kept, but commands such as `:edit` and `:close` unload it, which loses its undo history.
---It is also still wiped when it is named from a `BufWinLeave` autocommand, or from a `BufLeave` or `WinClosed` one
---without `nested` that runs after this check, unless, for `BufLeave`, `WinClosed` follows.
---@param buf integer
local function wipe_while_unnamed(buf)
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_create_autocmd({ "BufNew", "BufFilePost", "BufLeave", "WinClosed", "SafeState", "OptionSet" }, {
		callback = function(args)
			local set_since = args.event == "OptionSet"
				and args.match == "bufhidden"
				and vim.v.option_command ~= "setglobal"
				and vim.api.nvim_get_current_buf() == buf
			if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].bufhidden == "wipe" and not set_since then
				if vim.api.nvim_buf_get_name(buf) == "" then
					return
				end
				vim.bo[buf].bufhidden = ""
			end
			vim.api.nvim_del_autocmd(args.id)
		end,
	})
end

---Get a window that can show another buffer in place of `win`: `win` itself, unless it has `winfixbuf`, such as a
---panel or its filter popup. Then it is the last file window, or, when there is none, a new split made ordinary with
---`blank`, whose empty buffer is wiped once another one replaces it, unless it was named. The split is beside `win`.
---For a float, it is beside the window the float is positioned on when it has `relative = "win"` and that window is
---open, and otherwise beside the last non-floating window of the tabpage.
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
	local config = vim.api.nvim_win_get_config(win)
	local beside = config.relative == "win" and vim.api.nvim_win_is_valid(config.win) and config.win or win
	return vim.api.nvim_win_call(beside, function()
		vim.cmd.vsplit({ mods = { split = "belowright" } })
		local new = vim.api.nvim_get_current_win()
		M.blank(new)
		local buf = vim.api.nvim_win_get_buf(new)
		wipe_while_unnamed(buf)
		return new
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
