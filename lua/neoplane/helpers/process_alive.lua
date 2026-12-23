---@param pid integer
---@return boolean alive whether a process with that id exists, including one owned by another user
return function(pid)
	local ok, err = vim.uv.kill(pid, 0)
	return ok ~= nil or not tostring(err):find("ESRCH", 1, true)
end
