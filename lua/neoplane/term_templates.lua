local M = {}

local function validate_task(task)
	assert(type(task) == "table", "Template task must be a table")
	assert(task.cmd ~= nil or task.agent ~= nil or task.tag == "agent", "Template task must define cmd or agent")

	assert(
		task.cmd == nil or type(task.cmd) == "string" or type(task.cmd) == "function" or vim.islist(task.cmd),
		"Template task cmd must be a string, function, or list"
	)

	return task
end

---@param forking? table forking item of the start that needs the commands
function M.add_commands(commands, module_names, opts, callback, forking, on_failure)
	local pending = #module_names
	if pending == 0 then
		return callback(commands)
	end
	local function complete(definitions)
		if type(definitions) == "table" then
			for _, definition in ipairs(definitions) do
				assert(type(definition.name) == "string", "Template definition must have a name")
				commands[definition.name] = validate_task(definition)
			end
		end
		pending = pending - 1
		if pending == 0 then
			callback(commands)
		end
	end
	for _, module_name in ipairs(module_names) do
		local generator = require("neoplane.templates." .. module_name)
		assert(type(generator) == "function", "Template provider must be a function")
		local called = false
		local done = require("neoplane.terms.start_guard").wrap(forking, function(definitions)
			assert(not called, "Template generator completed twice")
			called = true
			complete(definitions)
		end, on_failure)
		local definitions = generator(opts, done)
		if definitions ~= nil then
			done(definitions)
		end
	end
end

return M
