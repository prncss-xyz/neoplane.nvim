local M = {}

local function path()
	return vim.fn.stdpath("state") .. "/neoplane/default-agent"
end

function M.default()
	local agents = require("neoplane.config").agents or {}
	if vim.fn.filereadable(path()) == 1 then
		local saved = vim.fn.readfile(path())[1]
		for _, agent in ipairs(agents) do
			if agent.name == saved then
				return saved
			end
		end
	end
	return agents[1] and agents[1].name
end

---Call `listener` whenever the saved choice changes, including from another Neovim instance.
---Best effort: `listener` is never called when the state directory cannot be created or watched.
---@param listener fun()
---@return fun() unsubscribe
function M.subscribe(listener)
	local dir = vim.fs.dirname(path())
	pcall(vim.fn.mkdir, dir, "p")
	local watcher = assert(vim.uv.new_fs_event())
	local notify = vim.schedule_wrap(listener)
	local ok = watcher:start(dir, {}, function(_, name)
		if name == vim.fs.basename(path()) then
			notify()
		end
	end)
	if not ok then
		watcher:close()
	end
	return function()
		if not watcher:is_closing() then
			watcher:close()
		end
	end
end

function M.select()
	local names = {}
	for _, agent in ipairs(require("neoplane.config").agents or {}) do
		table.insert(names, agent.name)
	end
	vim.ui.select(names, { prompt = "Default agent:" }, function(name)
		if name == nil then
			return
		end
		vim.fn.mkdir(vim.fs.dirname(path()), "p")
		assert(vim.fn.writefile({ name }, path()) == 0, "Failed to save default agent")
	end)
end

return M
