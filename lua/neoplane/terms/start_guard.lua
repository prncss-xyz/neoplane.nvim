local M = {}

---End the start of the forking item, if any, before it created a term.
---@param forking? table
---@param reason string
---@return boolean reported whether auto mode reported `reason` and turned itself off
function M.fail(forking, reason)
	if not forking or forking.finished then
		return false
	end
	local auto = require("neoplane.terms.artifacts.auto")
	local was_enabled = auto.is_enabled()
	require("neoplane.terms").finish_fork(forking, reason)
	return was_enabled and not auto.is_enabled()
end

---Wrap `callback`, a continuation of the start of `forking`: an error it raises ends that start unless it cancelled
---while the callback ran. Otherwise the error is reported through `on_failure` if given, or raised again unless auto mode reported it.
---@param forking? table
---@param callback function
---@param on_failure? fun(exit_code: integer|nil, reason: string|nil)
---@return function
function M.wrap(forking, callback, on_failure)
	if forking == nil and on_failure == nil then
		return callback
	end
	return function(...)
		if forking and forking.finished then
			return
		end
		local ok, result = pcall(callback, ...)
		if ok then
			return result
		elseif forking and forking.cancelled then
			return
		end
		local reported = M.fail(forking, tostring(result))
		if on_failure then
			on_failure(nil, tostring(result))
		elseif not reported then
			error(result, 0)
		end
	end
end

return M
