local M = {}

---A reader of the output in a buffer. When the buffer is deleted while `is_needed` returns true, the reader keeps the
---lines the buffer held then and reads those.
---@param bufnr integer? reading raises when the buffer was already deleted
---@param is_needed fun(): boolean asked when the buffer is deleted
function M.reader(bufnr, is_needed)
	local kept
	if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
		vim.api.nvim_buf_attach(bufnr, false, {
			on_detach = function()
				if is_needed() then
					kept = vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)
				end
			end,
		})
	end

	local function get_lines(first, last)
		return kept and vim.list_slice(kept, first + 1, last) or vim.api.nvim_buf_get_lines(bufnr, first, last, true)
	end

	local function last_row()
		local row = kept and #kept or vim.api.nvim_buf_line_count(bufnr)
		while row > 0 do
			if get_lines(row - 1, row)[1] ~= "" then
				break
			end
			row = row - 1
		end
		return row
	end

	return {
		lines = function(count)
			assert(
				type(count) == "number" and count >= 0 and count % 1 == 0,
				"Line count must be a nonnegative integer"
			)
			local row = last_row()
			return get_lines(math.max(0, row - count), row)
		end,
		last_line = function()
			local row = last_row()
			if row == 0 then
				return nil
			end
			return get_lines(row - 1, row)[1]
		end,
	}
end

return M
