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

---Set the entries of `frontmatter` that identify the run of `definition` and let it be resumed: `step`, `time` and, for
---an agent, its name as `agent` and the title the step has now as `session`, whether or not the agent uses it. An entry
---of a previous run that this one has no value for is removed.
---@param frontmatter table
---@param definition table
function M.record(frontmatter, definition)
	local is_agent = definition.tag == "agent"
	frontmatter.step = definition.step_label
	frontmatter.time = os.date("!%Y-%m-%dT%H:%M:%SZ")
	frontmatter.agent = is_agent and definition.agent or nil
	frontmatter.session = is_agent and definition.title or nil
end

return M
