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

T["agent command and alias settings resolve with caller overrides"] = function()
	child.lua([[
		package.loaded["neoplane.config"] = {
			agents = {
				{ name = "pi", command = { sandbox = "bwrap", varlock = "schema" }, alias = { deep = { model = "deep-model" } } },
			},
		}
		local middleware = require("neoplane.middlewares.agents")
		local default = middleware({ tag = "agent", alias = "deep" })
		local override = middleware({ tag = "agent", alias = "deep", model = "custom", sandbox = false })
		result = {
			{ agent = default.agent, model = default.model, sandbox = default.sandbox, varlock = default.varlock },
			{ agent = override.agent, model = override.model, sandbox = override.sandbox, varlock = override.varlock },
		}
	]])
	assert.same({
		{ agent = "pi", model = "deep-model", sandbox = "bwrap", varlock = "schema" },
		{ agent = "pi", model = "custom", sandbox = false, varlock = "schema" },
	}, child.lua_get("result"))
end

T["an alias can replace the command line of a command that resumes"] = function()
	child.lua([[
		package.loaded["neoplane.config"] = {
			agents = { { name = "claude", alias = { work = { cmd = { "claude", "--profile", "x" } } } } },
		}
		result = require("neoplane.middlewares.agents")({ tag = "agent", alias = "work", resume = true }).cmd
	]])
	assert.same({ "claude", "--profile", "x" }, child.lua_get("result"))
end

T["fx takes its prompt as the first message of an interactive session"] = function()
	child.lua([[
		package.loaded["neoplane.config"] = { agents = { { name = "fx" } } }
		local middleware = require("neoplane.middlewares.agents")
		result = {}
		for _, opts in ipairs({
			{},
			{ prompt = "fix it" },
			{ prompt = "- dash" },
			{ prompt = "resume" },
			{ skill = "review", prompt = "now", provider = "p", model = "m", effort = "low" },
			{ resume = true },
			{ resume = true, prompt = "go on" },
		}) do
			opts.tag = "agent"
			table.insert(result, middleware(opts).cmd)
		end
	]])
	MiniTest.expect.equality(child.lua_get("result"), {
		{ "fx" },
		{ "fx", "--", "fix it" },
		{ "fx", "--", "- dash" },
		{ "fx", "--", "resume" },
		{ "fx", "--provider", "p", "--model", "m", "--effort", "low", "--", "use the skill review now" },
		{ "fx", "--resume", "last" },
		{ "fx", "--resume", "last", "--", "go on" },
	})
end

T["claude enables OSC status without screen heuristics"] = function()
	child.lua([[
		package.loaded["neoplane.config"] = { agents = { { name = "claude" } } }
		local opts = require("neoplane.middlewares.agents")({ tag = "agent" })
		result = { opts.osc_status, opts.screen_manifest == nil, opts.cmd }
	]])
	assert.same({ true, true, { "claude" } }, child.lua_get("result"))
end

T["agents keep their terminal open on error"] = function()
	child.lua([[
		package.loaded["neoplane.config"] = { agents = { { name = "claude" } } }
		result = require("neoplane.middlewares.agents")({ tag = "agent" }).exit_policy
	]])
	assert.same("keep_on_error", child.lua_get("result"))
end

return T
