local MiniTest = require("mini.test")
local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua(
				[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path]]
			)
		end,
		post_once = child.stop,
	},
})

T["sandboxed claude skips permissions and disables its own sandbox"] = function()
	child.lua([[
		local builder = require("neoplane.agents.claude").builder
		result = { sandboxed = builder({ sandbox = "bwrap" }), plain = builder({}) }
	]])
	assert.same({
		sandboxed = { "claude", "--dangerously-skip-permissions", "--settings", '{"sandbox":{"enabled":false}}' },
		plain = { "claude" },
	}, child.lua_get("result"))
end

return T
