local M = {}

local function has_tabline()
	return vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)
end

local function has_statusline()
	if vim.o.laststatus ~= 1 then
		return vim.o.laststatus == 2 or vim.o.laststatus == 3
	end
	local normal_windows = vim.tbl_filter(function(win)
		return vim.api.nvim_win_get_config(win).relative == ""
	end, vim.api.nvim_tabpage_list_wins(0))
	return #normal_windows > 1
end

---Each field is either a value or a function evaluated every time the window opens.
---`row` and `col` functions receive the resolved `{ width, height }`.
---@class neoplane.TerminalFloatConfig
---@field border string|string[]|fun(): string|string[]
---@field width integer|fun(): integer
---@field height integer|fun(): integer
---@field row number|fun(size: { width: integer, height: integer }): number
---@field col number|fun(size: { width: integer, height: integer }): number

M.terminal = {
	---@type neoplane.TerminalFloatConfig
	float = {
		border = { "", "", "", "", "", "", "", "│" },
		width = function()
			return math.max(1, math.min(80, vim.o.columns - 4))
		end,
		height = function()
			return vim.o.lines - (has_tabline() and 1 or 0) - (has_statusline() and 1 or 0) - vim.o.cmdheight
		end,
		row = function()
			return has_tabline() and 1 or 0
		end,
		col = function(size)
			return vim.o.columns - size.width
		end,
	},
}

return M
