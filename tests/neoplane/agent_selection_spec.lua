local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
			vim.opt.rtp:prepend(vim.fn.getcwd())
			state = vim.fn.tempname()
			vim.fn.stdpath = function() return state end
			package.loaded["neoplane.config"] = { agents = { { name = "claude" }, { name = "codex" } } }
		]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(state, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["selection persists and overrides defaults while explicit agents win"] = function()
	child.lua([[
		local selection = require("neoplane.agent_selection")
		assert(selection.default() == "claude")
		vim.ui.select = function(items, opts, callback)
			assert(vim.deep_equal(items, { "claude", "codex" }))
			callback(items[2])
		end
		require("neoplane").select_agent()
		package.loaded["neoplane.agent_selection"] = nil
		assert(require("neoplane.agent_selection").default() == "codex")
		local middleware = require("neoplane.middlewares.agents")
		assert(middleware({ tag = "agent" }).agent == "codex")
		assert(middleware({ tag = "agent", agent = "claude" }).agent == "claude")
		vim.ui.select = function(_, _, callback) callback(nil) end
		require("neoplane").select_agent()
		assert(require("neoplane.agent_selection").default() == "codex")
		package.loaded["neoplane.config"].agents = { { name = "claude" } }
		assert(require("neoplane.agent_selection").default() == "claude")
	]])
end

return T
