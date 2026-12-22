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

T["select_scope hides dot-prefixed directories"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		package.loaded["neoplane.config"].dirs.artifacts = root
		vim.fn.mkdir(root .. "/proj/visible", "p")
		vim.fn.mkdir(root .. "/proj/.hidden", "p")
		vim.ui.select = function(items)
			result = items
		end
		paths.select_scope("proj", function() end)
	]])
	MiniTest.expect.equality(child.lua_get("result"), { "visible", "New scope…" })
end

T["the artifacts root has no project and no checkout"] = function()
	MiniTest.expect.equality(
		child.lua_get([[{ paths.artifact_project("/artifacts") == nil, paths.checkouts("/artifacts") }]]),
		{ true, {} }
	)
end

T["is_direct_repo needs a git root and no default branch directory"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		package.loaded["neoplane.config"].dirs.projects = root
		vim.fn.mkdir(root .. "/direct/.git", "p")
		vim.fn.mkdir(root .. "/layout/main", "p")
		vim.fn.mkdir(root .. "/bare/.git", "p")
		vim.fn.mkdir(root .. "/bare/main", "p")
		vim.fn.mkdir(root .. "/uncloned", "p")
		vim.fn.mkdir(root .. "/.git", "p")
		result = {
			direct = paths.is_direct_repo("direct"),
			layout = paths.is_direct_repo("layout"),
			bare = paths.is_direct_repo("bare"),
			uncloned = paths.is_direct_repo("uncloned"),
			missing = paths.is_direct_repo("missing"),
			root = paths.direct_project(root .. "/direct"),
			worktree = paths.direct_project(root .. "/layout/main"),
			inside = paths.direct_project(root .. "/direct/lua"),
			outside = paths.direct_project("/elsewhere/direct"),
			projects = paths.direct_project(root),
		}
	]])
	MiniTest.expect.equality(child.lua_get("result"), {
		direct = true,
		layout = false,
		bare = false,
		uncloned = false,
		missing = false,
		root = "direct",
		projects = ".",
	})
end

return T
