local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				package.loaded["neoplane.config"] = {
					dirs = { projects = "/projects", artifacts = "/artifacts" },
					default_branches = { "main" },
				}
				paths = require("neoplane.terms.artifacts.paths")
			]])
		end,
		post_once = child.stop,
	},
})

T["is_task_file accepts task files"] = function()
	MiniTest.expect.equality(
		child.lua_get([[{
			paths.is_task_file("/a/task.md"),
			paths.is_task_file("/a/branch.task.md"),
			paths.is_task_file("/a/plan.md"),
			paths.is_task_file("/a/.task.md"),
			paths.is_task_file("/a/task.md.bak"),
		}]]),
		{ true, true, false, false, false }
	)
end

return T
