local M = {}

---@param path string
---@return string
function M.home_relative(path)
	local home = vim.fs.normalize(vim.env.HOME)
	path = vim.fs.normalize(path, { expand_env = false })
	if path == home or vim.startswith(path, home .. "/") then
		return "~" .. path:sub(#home + 1)
	end
	return path
end

---Path of the source `file` for a term in `cwd`: relative to the checkout root when both are in the same checkout,
---else absolute, with HOME spelled `~`.
---@param file string absolute path, of a file that need not exist yet
---@param cwd string
---@return string
function M.location(file, cwd)
	local paths = require("neoplane.terms.artifacts.paths")
	local directory = assert(vim.iter(vim.fs.parents(file)):find(vim.uv.fs_stat))
	local root, prefix = paths.checkout_root(directory)
	if root and root == paths.checkout_root(cwd) then
		return prefix .. file:sub(#directory + 1):gsub("^/", "")
	end
	return M.home_relative(file)
end

---@param path string
---@return string
function M.format(path)
	if path:find("[^%w%._/%-~]") then
		return string.format("%q", path)
	end
	return path
end

---@param filename string
---@return string
function M.display(filename)
	local absolute = vim.fs.abspath(filename)
	if not require("neoplane.terms.artifacts.cwd").contains(absolute) then
		return vim.fn.fnamemodify(absolute, ":.")
	end

	return M.home_relative(absolute)
end

return M
