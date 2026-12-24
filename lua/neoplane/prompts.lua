local M = {}
local config = require("neoplane.config")

local function ui_input(prompt, callback)
	vim.ui.input({ prompt = prompt }, callback)
end

local function input_for_current_mode()
	local mode = vim.fn.mode()
	local selection
	if mode:match("[vV\22]") then
		selection = table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode }), "\n")
		if vim.trim(selection) == "" then
			selection = nil
		end
	end

	return function(prompt, continuation, read)
		if selection then
			continuation(selection, true)
			return
		end
		(read or ui_input)(prompt, function(input, finish)
			if input ~= nil and vim.trim(input) ~= "" then
				continuation(input, nil, finish)
			elseif finish then
				finish(false)
			end
		end)
	end
end

function M.run(contents, prompt, new_agent)
	local input = input_for_current_mode()
	vim.schedule(function()
		contents(input, prompt, new_agent)
	end)
end

function M.prompt(new_agent)
	local input = input_for_current_mode()
	local query = {
		tag = "agent",
		instance_count = vim.v.count > 0 and vim.v.count or nil,
	}
	local choices = vim.tbl_keys(config.prompts)
	vim.ui.select(choices, {
		prompt = "Select prompt: ",
	}, function(choice)
		if not choice then
			return
		end
		local contents = config.prompts[choice]
		if not contents then
			return
		end
		vim.schedule(function()
			if type(contents) == "string" then
				return require("neoplane.terms").put(query, contents, { new = new_agent })
			end
			contents(input, choice, new_agent, query)
		end)
	end)
end

return M
