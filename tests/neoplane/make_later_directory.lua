---Create the directory `path` once the clock of the filesystem gives it a later creation time than every directory that
---exists, since creation times cannot be set.
---@param path string
return function(path)
	local function now()
		local probe = vim.fn.tempname()
		vim.fn.mkdir(probe, "p")
		local created = assert(vim.uv.fs_stat(probe)).birthtime
		vim.fn.delete(probe, "d")
		return created.sec + created.nsec / 1e9
	end
	local latest = now()
	assert(vim.wait(1000, function()
		return now() > latest
	end, 1))
	vim.fn.mkdir(path, "p")
end
