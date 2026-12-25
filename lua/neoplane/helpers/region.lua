local M = {}

---@param mode string
---@return boolean
function M.is_blockwise_dollar(mode)
	return mode == "\22" and vim.fn.getcurpos()[5] == vim.v.maxcol
end

---Type of the active visual region, for `getregion()`. A blockwise `$` selection gets the width that reaches the end of
---its longest line, measured with 'linebreak' off as the visual operators do.
---@param mode string
---@param anchor integer[]
---@param cursor integer[]
---@return string type
---@return integer[]? start only for a blockwise `$` selection: `getpos()` position, on its first line, of the character
---at the block's left column, or of the last character of a shorter line, or of column 1 on an empty one
---@return integer[]? end_ only for a blockwise `$` selection: `getpos()` position of the last character of its last line,
---or of column 1 on an empty one
function M.type(mode, anchor, cursor)
	if not M.is_blockwise_dollar(mode) then
		return mode
	end
	local linebreak = vim.wo.linebreak
	vim.wo[0][0].linebreak = false
	local left = math.huge
	for _, position in ipairs({ anchor, cursor }) do
		left = math.min(left, vim.fn.virtcol({ position[2], position[3], position[4] }, true)[1])
	end
	local first, last = math.min(anchor[2], cursor[2]), math.max(anchor[2], cursor[2])
	local right = 0
	for lnum = first, last do
		right = math.max(right, vim.fn.virtcol({ lnum, "$" }))
	end
	local start_col = math.max(1, vim.fn.virtcol2col(0, first, left))
	local end_col = math.max(1, vim.fn.virtcol2col(0, last, vim.v.maxcol))
	vim.wo[0][0].linebreak = linebreak
	return mode .. (right - left + 1), { 0, first, start_col, 0 }, { 0, last, end_col, 0 }
end

return M
