local M = {}

function M.all()
	local config = require("neoplane.config")
	local result, names = {}, {}
	for _, entries in ipairs({ config.steps or {}, config.step_commands or {} }) do
		for _, step in ipairs(entries) do
			assert(not names[step.name], "Duplicate step name: " .. step.name)
			names[step.name] = true
			table.insert(result, step)
		end
	end
	return result
end

return M
