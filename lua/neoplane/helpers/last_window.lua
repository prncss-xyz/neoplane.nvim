local M = {}

---Whether `window` is the only non-floating window of its tabpage; false for a floating window.
---@param window integer
function M.is_of_tabpage(window)
	if vim.api.nvim_win_get_config(window).relative ~= "" then
		return false
	end
	return #vim.tbl_filter(function(win)
		return vim.api.nvim_win_get_config(win).relative == ""
	end, vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(window))) == 1
end

---Whether closing `window` would leave the editor without a non-floating window.
---@param window integer
function M.is_of_editor(window)
	return #vim.api.nvim_list_tabpages() == 1 and M.is_of_tabpage(window)
end

return M
