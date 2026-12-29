local M = {}

local max_wait_ms = 2 ^ 31 - 1
local cleanup_ms = 5000

---@class RunnerProcessOpts
---@field env? table<string, string>
---@field timeout_ms? integer Measured from the launch
---@field on_interrupt fun(survivors?: integer) Called when Neovim exits before the process has settled

--- Runs `cmd` as the leader of its own process group. The group is killed on timeout and when Neovim exits, which
--- includes exits caused by a signal. The leader's process ID stays reserved until its exit is noticed, so only a
--- group whose leader is still running is ever killed.
---@param cmd string[]
---@param opts RunnerProcessOpts
---@return vim.SystemCompleted? result Nil when the process timed out. Has exit code 1 and the error when it did not start
---@return integer? survivors ID of the process group when it could not be cleaned up in time
function M.run(cmd, opts)
	local result ---@type vim.SystemCompleted?
	local spawned, process = pcall(
		vim.system,
		cmd,
		{ detach = true, env = opts.env, stdout = false, text = true },
		function(completed)
			result = completed
		end
	)
	if not spawned then
		return { code = 1, signal = 0, stderr = process }
	end

	local function clean_up()
		if not result then
			vim.uv.kill(-process.pid, "sigkill")
		end
		local deadline = vim.uv.hrtime() + cleanup_ms * 1e6
		vim.wait(cleanup_ms, function()
			return result ~= nil
		end, 10)
		while vim.uv.kill(-process.pid, 0) == 0 do
			if vim.uv.hrtime() > deadline then
				return process.pid
			end
			vim.uv.sleep(5)
		end
	end

	local leaving = vim.api.nvim_create_autocmd("VimLeavePre", {
		callback = function()
			opts.on_interrupt(clean_up())
		end,
	})
	vim.wait(opts.timeout_ms or max_wait_ms, function()
		return result ~= nil
	end, 10)
	local settled = result
	local survivors = clean_up()
	vim.api.nvim_del_autocmd(leaving)
	return settled, survivors
end

return M
