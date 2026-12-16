local M = {}

local function prefix(task)
	return task.flat and task.branch .. "." or ""
end

function M.reasons(present)
	local reasons = {}
	for name in pairs(present) do
		local reason = name:match("^(.+)%.blocked%.md$")
		if reason and not present[reason .. ".unblocked.md"] then
			table.insert(reasons, reason)
		end
	end
	table.sort(reasons)
	return reasons
end

function M.block(task, text)
	local reason = require("neoplane.helpers.slug")(vim.trim(text):match("[^\n]+") or ""):lower()
	assert(reason ~= "", "Block reason must contain a name")
	local base = vim.fs.joinpath(task.cwd, prefix(task) .. reason)
	local timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
	local lines = { "---", "created: " .. timestamp, "checked: " .. timestamp, "---", "" }
	vim.list_extend(lines, vim.split(text, "\n", { plain = true }))
	assert(vim.fn.writefile(lines, base .. ".blocked.md") == 0)
	if vim.uv.fs_stat(base .. ".unblocked.md") then
		assert(vim.fn.delete(base .. ".unblocked.md") == 0)
	end
end

function M.unblock(task, reason, text)
	local base = vim.fs.joinpath(task.cwd, prefix(task) .. reason)
	assert(vim.uv.fs_stat(base .. ".blocked.md"), "Block reason does not exist")
	local lines = { "---", "created: " .. os.date("!%Y-%m-%dT%H:%M:%SZ"), "---", "" }
	vim.list_extend(lines, vim.split(text, "\n", { plain = true }))
	assert(vim.fn.writefile(lines, base .. ".unblocked.md") == 0)
end

return M
