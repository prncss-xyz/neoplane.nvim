local M = {}

---The indicator of `:ls` for the terminal of a buffer: "R" until its `TermClose`, even once its process was stopped or has
---exited, then "F" when the program ended by itself; nil when the buffer closed. The listing starts without a line break when
---a UI handles the messages (`ext_messages`).
---@param bufnr integer
---@return "R"|"F"|nil
function M.indicator(bufnr)
	return ("\n" .. vim.fn.execute("ls!")):match("\n *" .. bufnr .. "...([RF])")
end

---Enter terminal or insert mode only if the terminal buffer is current and accepts it: a buffer without its terminal does
---so only while it is `modifiable`. When terminal mode is ending, call it from `vim.schedule`: `startinsert` has no
---effect then.
---@param bufnr? integer
function M.start_insert(bufnr)
	if vim.api.nvim_get_current_buf() == bufnr and (vim.bo.modifiable or M.indicator(bufnr)) then
		vim.cmd.startinsert()
	end
end

return M
