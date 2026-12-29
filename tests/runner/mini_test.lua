local M = {}

---@param path string
---@return boolean
local function usable(path)
	return vim.uv.fs_stat(vim.fs.joinpath(path, "lua", "mini", "test.lua")) ~= nil
end

--- Returns the `mini.test` clone of a checkout, creating it if needed. A new clone appears at its final path only once
--- it is complete, so overlapping runs never see a partial one.
---@param root string
---@return string
function M.ensure(root)
	local path = vim.fs.joinpath(root, ".tests", "mini.test")
	if usable(path) then
		return path
	end
	if vim.uv.fs_stat(path) then
		error(path .. " is not a usable mini.test clone. Remove it and run the tests again.", 0)
	end

	vim.fn.mkdir(vim.fs.dirname(path), "p")
	local staging = assert(vim.uv.fs_mkdtemp(path .. ".XXXXXX"))
	local function discard()
		vim.fs.rm(staging, { recursive = true, force = true })
	end

	local clone = vim.fs.joinpath(staging, "clone")
	local result = assert(dofile(vim.fs.joinpath(root, "tests", "runner", "process.lua")).run({
		"git",
		"clone",
		"--depth=1",
		"--branch=stable",
		"https://github.com/nvim-mini/mini.test.git",
		clone,
	}, {
		on_interrupt = function()
			discard()
			io.stderr:write("\nInterrupted while cloning mini.test. No specs were run.\n")
		end,
	}))
	if result.code ~= 0 or result.signal ~= 0 then
		discard()
		error(
			"Could not clone mini.test, so no specs were run. Check the network and run the tests again.\n"
				.. result.stderr,
			0
		)
	end

	local published, err = vim.uv.fs_rename(clone, path)
	discard()
	assert(published or usable(path), err)
	return path
end

return M
