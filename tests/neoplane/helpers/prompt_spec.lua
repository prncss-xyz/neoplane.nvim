local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

T["writes prompted text to the current artifact directory"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local dir = vim.fn.tempname()
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return "/checkout" end,
			for_checkout = function(checkout)
				assert(checkout == "/checkout")
				return dir
			end,
		}
		vim.schedule = function(callback) callback() end
		package.loaded["neoplane.helpers.scratch_input"] = function(_, callback) callback("first\nsecond") end
		vim.notify = function() end

		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
		result = { dir = dir, lines = vim.fn.readfile(dir .. "/notes.md") }
	]])

	assert.same({ "first", "second" }, child.lua_get("result.lines"))
end

T["falls back to the working directory outside an artifact context"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local dir = vim.fn.tempname()
		local work = vim.fn.tempname()
		vim.fn.mkdir(work, "p")
		vim.cmd.cd(work)
		local expected = vim.uv.cwd()
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return nil end,
			for_checkout = function(checkout)
				assert(checkout == expected)
				return dir
			end,
		}
		vim.schedule = function(callback) callback() end
		package.loaded["neoplane.helpers.scratch_input"] = function(_, callback) callback("text") end
		vim.notify = function() end

		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
		result = vim.fn.readfile(dir .. "/notes.md")
	]])

	assert.same({ "text" }, child.lua_get("result"))
end

T["writes nothing when the prompt is cancelled"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local dir = vim.fn.tempname()
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return "/checkout" end,
			for_checkout = function() return dir end,
		}
		vim.schedule = function(callback) callback() end
		package.loaded["neoplane.helpers.scratch_input"] = function(_, callback) callback(nil) end

		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
		result = vim.uv.fs_stat(dir .. "/notes.md") == nil
	]])

	assert(child.lua_get("result") == true)
end

return T
