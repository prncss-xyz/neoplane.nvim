local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				root = vim.fn.tempname()
				artifacts = root .. "/artifacts"
				target = artifacts .. "/orphan"
				vim.fn.mkdir(target, "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = root .. "/projects", artifacts = artifacts },
					default_branches = { "main" },
					llm_query = "name-task",
					tasks = { create_task_name = "{input}" },
				}
				harness = require("neoplane.harness")
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["picker includes directories without checkouts"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, target .. "/misc"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers a current project without artifacts as its misc scope"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/current/misc"))
			assert(not vim.tbl_contains(items, artifacts .. "/current"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker hides dot-prefixed directories"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/.hidden/inner", "p")
		vim.fn.mkdir(artifacts .. "/other/v1.2", "p")
		vim.fn.mkdir(artifacts .. "/other/scope/.git", "p")
		vim.fn.mkdir(artifacts .. "/.config", "p")
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/other/scope"))
			assert(vim.tbl_contains(items, artifacts .. "/other/v1.2"))
			for _, item in ipairs(items) do
				assert(not ("/" .. vim.fs.relpath(artifacts, item)):find("/%."), item)
			end
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers nothing deeper than a scope"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/scope/task/sub", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(root .. "/projects", function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same({ artifacts .. "/orphan/misc", artifacts .. "/other/misc", artifacts .. "/other/scope" }, child.lua_get("offered"))
end

T["picker offers the scopes of the checkout's task folders first"] = function()
	child.lua([[
		local checkout = root .. "/projects/current/work"
		vim.fn.mkdir(checkout, "p")
		assert(vim.system({ "git", "init", "-b", "work", checkout }):wait().code == 0)
		local paths = require("neoplane.terms.artifacts.paths")
		for _, folder in ipairs({ "zeta/one", "zeta/two/deeper" }) do
			vim.fn.mkdir(artifacts .. "/current/" .. folder, "p")
			paths.link(checkout, artifacts .. "/current/" .. folder)
		end
		vim.fn.mkdir(artifacts .. "/current/alpha/task", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(checkout, function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same({
		artifacts .. "/current/zeta",
		artifacts .. "/current/misc",
		artifacts .. "/current/alpha",
		artifacts .. "/orphan/misc",
	}, child.lua_get("offered"))
end

T["orphan task naming uses its directory and preserves existing tasks"] = function()
	child.lua([[
		vim.fn.mkdir(target .. "/Todo example", "p")
		vim.fn.writefile({ "original" }, target .. "/Todo example/task.md")
		vim.fn.mkdir(target .. "/Todo example-000", "p")
		vim.system = function(command, opts, callback)
			assert(opts.cwd == target)
			assert(command[1] == "name-task")
			callback({ code = 0, stdout = " Todo example\n", stderr = "" })
		end
		harness.create_artifact("new task", "task.md", root .. "/projects/unrelated/main", target)
		assert(vim.wait(1000, function()
			return vim.fn.filereadable(target .. "/Todo example-001/task.md") == 1
		end))
		assert(vim.fn.readfile(target .. "/Todo example/task.md")[1] == "original")
		assert(vim.fn.readfile(target .. "/Todo example-001/task.md")[1] == "new task")
	]])
end

T["task names preserve spaces and punctuation until branch derivation"] = function()
	child.lua([[
		target = artifacts .. "/project/scope"
		vim.system = function(command, opts, callback)
			assert(command[1] == "name-task")
			callback({ code = 0, stdout = " Fix provider store!\n", stderr = "" })
		end
		harness.create_artifact("Fix the provider store", "task.md", nil, target)
		local path = target .. "/Fix provider store!/task.md"
		assert(vim.wait(1000, function()
			return vim.fn.filereadable(path) == 1
		end))
		assert(vim.fn.readfile(path)[1] == "Fix the provider store")
		local identity = require("neoplane.terms.artifacts.paths").source(path)
		assert(identity.branch == require("neoplane.helpers.hash")("scope") .. "-Fix-provider-store")
	]])
end

T["direct worktree creation slugs names and avoids existing branches"] = function()
	child.lua([[
		vim.system = function(command, opts, callback)
			if command[1] == "name-task" then
				callback({ code = 0, stdout = " Fix provider store!\n", stderr = "" })
			else
				assert(command[1] == "git")
				callback({ code = 0, stdout = "  fix-provider-store\n  remotes/origin/fix-provider-store-000\n" })
			end
		end
		package.loaded["neoplane.git"] = {
			create_worktree = function(branch, callback)
				assert(branch == "fix-provider-store-001")
				callback(true, root .. "/worktree")
			end,
		}
		package.loaded["neoplane.terms"] = {
			focus = function(opts)
				assert(opts.cwd == root .. "/worktree")
				assert(opts.cmd == "agent implement")
				focused = true
			end,
		}
		harness.input_to_worktree("Fix the provider store", "implement", { cmd = "agent " })
		assert(vim.wait(1000, function() return focused end))
	]])
end

T["worktree picker leaves out artifacts of a repository directly under projects"] = function()
	child.lua([[
		vim.fn.mkdir(root .. "/projects/direct/.git", "p")
		vim.fn.mkdir(root .. "/projects/layout/main", "p")
		for _, project in ipairs({ "direct", "layout" }) do
			vim.fn.mkdir(artifacts .. "/" .. project .. "/misc/feature", "p")
			vim.fn.writefile({ "plan" }, artifacts .. "/" .. project .. "/misc/feature/plan.md")
		end
		vim.ui.select = function(items) offered = items end
		harness.pick_with_worktree(true)
		assert(vim.wait(1000, function() return offered ~= nil end))
	]])
	assert.same({ child.lua_get("artifacts") .. "/layout/misc/feature/plan.md" }, child.lua_get("offered"))
end

T["with_worktree refuses a repository directly under projects"] = function()
	child.lua([[
		vim.fn.mkdir(root .. "/projects/direct/.git", "p")
		local path = artifacts .. "/direct/misc/feature/plan.md"
		vim.fn.mkdir(vim.fs.dirname(path), "p")
		vim.fn.writefile({ "plan" }, path)
		local system = vim.system
		vim.system = function(command, opts, callback)
			assert(command[1] ~= "git" and command[1] ~= "gh", table.concat(command, " "))
			return system(command, opts, callback)
		end
		package.loaded["neoplane.terms"] = { focus = function() error("Unexpected term") end }
		notified = {}
		vim.notify = function(message) table.insert(notified, message) end
		vim.cmd.edit(vim.fn.fnameescape(path))
		harness.with_worktree()
	]])
	assert.same(
		{ "Project direct is a repository directly under the projects directory; forking needs a branch directory" },
		child.lua_get("notified")
	)
end

return T
