local M = {}

---End the start of the forking item, if any, before it created a term.
---@param forking? table
---@param reason string
---@return boolean reported whether auto mode reported `reason` and turned itself off
function M.fail(forking, reason)
	local auto = require("neoplane.terms.artifacts.auto")
	local was_enabled = auto.is_enabled()
	require("neoplane.terms").finish_fork(forking, reason)
	return was_enabled and not auto.is_enabled()
end

---Wrap `callback`, a continuation of the start of `forking`: an error it raises ends that start. The error is then
---raised again, unless auto mode reported it. Without a forking item, `callback` is returned as is.
---@param forking? table
---@param callback function
---@return function
function M.wrap(forking, callback)
	if forking == nil then
		return callback
	end
	return function(...)
		local ok, result = pcall(callback, ...)
		if ok then
			return result
		end
		if not M.fail(forking, tostring(result)) then
			error(result, 0)
		end
	end
end

return M
