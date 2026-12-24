local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

T["direct prompts run with input"] = function()
	child.lua([[local scheduled
		local input_callback
		local captured

		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.loaded["neoplane.config"] = { prompts = {} }
		vim.schedule = function(callback) scheduled = callback end
		vim.ui.input = function(_, callback) input_callback = callback end

		require("neoplane.prompts").run(function(input, prompt)
			input(prompt, function(contents) captured = { contents, prompt } end)
		end, "task")
		assert(scheduled)
		scheduled()
		assert(input_callback)
		input_callback("new task")
		result = captured
	]])

	assert.same({ "new task", "task" }, child.lua_get("result"))
end

T["typed input preserves the nil selection argument and forwards completion"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		package.loaded["neoplane.config"] = { prompts = {} }
		local scheduled
		vim.schedule = function(callback) scheduled = callback end
		local finish = function() end
		require("neoplane.prompts").run(function(input)
			input("task", function(contents, selection, completion)
				assert(contents == "draft" and selection == nil and completion == finish)
				called = true
			end, function(_, callback) callback("draft", finish) end)
		end)
		scheduled()
		assert(called)
	]])
end

return T
