local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

T["agents template adds installed agents in order"] = function()
	child.lua([[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.loaded["neoplane.helpers.term_templates"] = {
			executable = function(name, callback)
				vim.schedule(function() callback(name == "first" or name == "third") end)
			end,
		}
		local definitions
		require("neoplane.templates.agents")({
			agents = { { name = "first" }, { name = "missing" }, { name = "third" } },
			default_agent = "first",
		}, function(result) definitions = result end)
		vim.wait(1000, function() return definitions ~= nil end)
		assert(#definitions == 4, "expected installed agents and resume commands")
		assert(definitions[1].name == "first", "expected first agent")
		assert(definitions[1].tag == "agent", "expected agent tag")
		assert(definitions[3].name == "third", "expected third agent")
	]])
end

T["templates add asynchronous agent definitions"] = function()
	child.lua([[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.loaded["neoplane.helpers.term_templates"] = {
			executable = function(_, callback) vim.schedule(function() callback(true) end) end,
		}
		local commands
		require("neoplane.term_templates").add_commands({}, { "agents" }, {
			agents = { { name = "p" } },
		}, function(result) commands = result end)
		vim.wait(1000, function() return commands ~= nil end)
		assert(commands.p.tag == "agent", "expected task tag to be preserved")
	]])
end

T["agent templates can use the default agent"] = function()
	child.lua([[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.preload["neoplane.templates.default_agent_test"] = function()
			return function()
				return {
					{ name = "default agent", tag = "agent" },
				}
			end
		end
		local commands
		require("neoplane.term_templates").add_commands({}, { "default_agent_test" }, {}, function(result)
			commands = result
		end)
		assert(commands["default agent"].tag == "agent", "expected task without explicit agent")
	]])
end

T["a deferred template continuation error reaches the start failure callback"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.preload["neoplane.templates.deferred_test"] = function()
			return function(_, done) vim.schedule(function() done({ { name = "test", cmd = "test" } }) end) end
		end
		local failures = {}
		vim.v.errmsg = ""
		require("neoplane.term_templates").add_commands({}, { "deferred_test" }, {}, function() error("continuation failed") end, nil, function(code, reason)
			assert(code == nil)
			table.insert(failures, reason)
		end)
		assert(vim.wait(1000, function() return #failures == 1 end))
		assert(failures[1]:find("continuation failed", 1, true), vim.inspect(failures))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

return T
