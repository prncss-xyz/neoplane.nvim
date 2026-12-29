local M = {}

local poll_ms = 10
local cleanup_ms = 5000

---@class RunnerOutcome
---@field ending "exit"|"timeout"|"interruption" What happened first
---@field result? vim.SystemCompleted Set for an exit. Has exit code 1 and the error when the process did not start
---@field survivors? integer ID of the process group when it could not be cleaned up in time

---@class RunnerJob
---@field cmd string[]
---@field env? table<string, string>
---@field timeout_ms? integer Measured from the launch
---@field on_settled fun(outcome: RunnerOutcome) Called once, after the process group is gone or was given up on

---@return number
local function now_ms()
	return vim.uv.hrtime() / 1e6
end

--- Processes events until a condition holds. The interval of `vim.wait` is not used, because it has no effect in a
--- callback such as that of `VimLeavePre`.
---@param condition fun(): boolean
local function wait_until(condition)
	while not condition() do
		vim.wait(poll_ms)
	end
end

---@class RunnerProcess
---@field stop fun(ending: "timeout"|"interruption") Does nothing once the process has ended
---@field poll fun(): RunnerOutcome? Nil until the process has settled

--- Starts a job as the leader of its own process group. The leader's process ID stays reserved until its exit is
--- noticed, so only a group whose leader is still running is ever killed.
---@param job RunnerJob
---@return RunnerProcess
local function launch(job)
	local ending, result, give_up_at
	local function record_ending(how)
		if ending then
			return false
		end
		ending, give_up_at = how, now_ms() + cleanup_ms
		return true
	end

	local spawned, process = pcall(
		vim.system,
		job.cmd,
		{ detach = true, env = job.env, stdout = false, text = true },
		function(completed)
			result = completed
			record_ending("exit")
		end
	)
	if not spawned then
		return {
			stop = function() end,
			poll = function()
				return { ending = "exit", result = { code = 1, signal = 0, stderr = process } }
			end,
		}
	end
	local timeout_at = now_ms() + (job.timeout_ms or math.huge)

	local function stop(how)
		if record_ending(how) then
			vim.uv.kill(-process.pid, "sigkill")
		end
	end
	return {
		stop = stop,
		poll = function()
			if now_ms() >= timeout_at then
				stop("timeout")
			end
			if not ending then
				return
			end
			local gone = result and vim.uv.kill(-process.pid, 0) ~= 0
			if gone or now_ms() >= give_up_at then
				return {
					ending = ending,
					result = ending == "exit" and result or nil,
					survivors = not gone and process.pid or nil,
				}
			end
		end,
	}
end

--- Runs jobs in order, at most `limit` at a time. When Neovim exits meanwhile, which includes exits caused by a signal,
--- the running jobs are killed and settled, and no other job is started.
---@param jobs RunnerJob[]
---@param limit integer
---@param on_interrupt fun(not_started: integer) Called when Neovim exits early, after the running jobs have settled
function M.run_all(jobs, limit, on_interrupt)
	local started = 0
	local active = {} ---@type { job: RunnerJob, process: RunnerProcess }[]

	local function settle()
		local before, index = #active, 1
		while active[index] do
			local outcome = active[index].process.poll()
			if outcome then
				table.remove(active, index).job.on_settled(outcome)
			else
				index = index + 1
			end
		end
		return #active < before
	end

	local leaving = vim.api.nvim_create_autocmd("VimLeavePre", {
		callback = function()
			for _, entry in ipairs(active) do
				entry.process.stop("interruption")
			end
			wait_until(function()
				settle()
				return #active == 0
			end)
			on_interrupt(#jobs - started)
		end,
	})
	while started < #jobs or #active > 0 do
		while started < #jobs and #active < limit do
			started = started + 1
			table.insert(active, { job = jobs[started], process = launch(jobs[started]) })
		end
		wait_until(settle)
	end
	vim.api.nvim_del_autocmd(leaving)
end

--- Runs one command. See `RunnerJob` and `run_all` for the options.
---@param cmd string[]
---@param opts { timeout_ms?: integer, on_interrupt: fun() }
---@return vim.SystemCompleted? result Nil when the process timed out
function M.run(cmd, opts)
	local result
	M.run_all({
		{
			cmd = cmd,
			timeout_ms = opts.timeout_ms,
			on_settled = function(outcome)
				result = outcome.result
			end,
		},
	}, 1, opts.on_interrupt)
	return result
end

return M
