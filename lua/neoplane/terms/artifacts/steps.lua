local M = {}

function M.all()
	local config = require("neoplane.config")
	local result, names = {}, {}
	for _, entries in ipairs({ config.steps or {}, config.task_commands or {} }) do
		for _, step in ipairs(entries) do
			assert(not names[step.name], "Duplicate step name: " .. step.name)
			names[step.name] = true
			table.insert(result, step)
		end
	end
	return result
end

function M.is_lifecycle(step)
	return not vim.iter(require("neoplane.config").task_commands or {}):find(function(command)
		return command.name == step.name
	end)
end

return M
