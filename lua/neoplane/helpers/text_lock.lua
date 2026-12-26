local M = {}

local poll_ms = 10

---Whether Neovim refuses, with `E565`, to delete a buffer, change text, open or close a window or start a terminal, as it
---does while it evaluates an expression mapping or runs the `on_detach` callbacks of a deleted buffer. Work that was
---scheduled runs then when such a callback runs the event loop. Neovim checks the lock before the buffer number, so this
---deletes nothing.
---@return boolean
function M.is_locked()
	local _, err = pcall(vim.api.nvim_buf_delete, -1, {})
	return vim.startswith(err, "E565:")
end

---Run `action` on the next tick, or as soon as `is_blocked` returns false after that.
---@param action fun()
---@param is_blocked? fun(): boolean defaults to `is_locked`
function M.schedule(action, is_blocked)
	is_blocked = is_blocked or M.is_locked
	local function run()
		if is_blocked() then
			vim.defer_fn(run, poll_ms)
		else
			action()
		end
	end
	vim.schedule(run)
end

---Run `action` at once, or as soon as Neovim accepts changes again.
---@param action fun()
function M.run(action)
	if M.is_locked() then
		M.schedule(action)
	else
		action()
	end
end

return M
