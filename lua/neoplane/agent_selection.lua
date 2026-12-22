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
