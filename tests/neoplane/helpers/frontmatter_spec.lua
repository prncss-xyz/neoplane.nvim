local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				root = vim.fn.tempname()
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
				}
				frontmatter = require("neoplane.helpers.frontmatter")
				paths = require("neoplane.terms.artifacts.paths")
				function write(path, lines)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					vim.fn.writefile(lines, path)
					return path
				end
				notifications = {}
				vim.notify = function(message, level)
					table.insert(notifications, { message, level })
				end
				vim.ui.select = function(items, _, callback)
					callback(vim.tbl_contains(items, "done") and "done" or items[1])
				end
				package.loaded["neoplane.terms.artifacts.statuses"] = { names = function() return { "done" } end }
				function checkout(branch)
					local path = vim.fs.joinpath(projects, "proj", branch)
					vim.fn.mkdir(path, "p")
					vim.fn.system({ "git", "init", "-b", branch, path })
					assert(vim.v.shell_error == 0)
					return path
				end
				function lines(path)
					return vim.fn.readfile(path)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["update_status updates the current task file"] = function()
	child.lua([[
		local task = write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "task.md"), { "body" })
		vim.cmd.edit(task)
		frontmatter.update_status()
		result = { buffer = vim.api.nvim_buf_get_lines(0, 0, -1, false), disk = lines(task) }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ buffer = { "---", "status: done", "---", "", "body" }, disk = { "body" } }
	)
end

T["update_status resolves task.md beside an artifact"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		vim.cmd.edit(write(vim.fs.joinpath(dir, "plan.md"), { "plan" }))
		frontmatter.update_status()
		result = { task = lines(task), plan = vim.api.nvim_buf_get_lines(0, 0, -1, false), notifications = notifications }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ task = { "---", "status: done", "---", "", "body" }, plan = { "plan" }, notifications = {} }
	)
end

T["update_status resolves the task of a repo branch"] = function()
	child.lua([[
		local name = "fix thing"
		local branch = paths.source(vim.fs.joinpath(artifacts, "proj", "misc", name, "task.md")).branch
		task = write(vim.fs.joinpath(artifacts, "proj", "misc", name, "task.md"), { "body" })
		write(vim.fs.joinpath(artifacts, "proj", "misc", "other", "task.md"), { "other" })
		local file = write(vim.fs.joinpath(checkout(branch), "src.lua"), { "code" })
		vim.cmd.edit(file)
		frontmatter.update_status()
		result = { task = lines(task), notifications = notifications }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ task = { "---", "status: done", "---", "", "body" }, notifications = {} }
	)
end

T["update_status ignores loaded buffers whose name merely contains the task path"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		vim.cmd.edit(write(vim.fs.joinpath(dir, "task.md.orig"), { "decoy" }))
		decoy = vim.api.nvim_get_current_buf()
		vim.cmd.edit(write(vim.fs.joinpath(dir, "plan.md"), { "plan" }))
		frontmatter.update_status()
		result = { task = lines(task), decoy = vim.api.nvim_buf_get_lines(decoy, 0, -1, false) }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ task = { "---", "status: done", "---", "", "body" }, decoy = { "decoy" } }
	)
end

T["update_status reloads a loaded task buffer that is not current"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		vim.cmd.edit(task)
		task_buffer = vim.api.nvim_get_current_buf()
		vim.cmd.edit(write(vim.fs.joinpath(dir, "plan.md"), { "plan" }))
		frontmatter.update_status()
		result = vim.api.nvim_buf_get_lines(task_buffer, 0, -1, false)
	]])
	MiniTest.expect.equality(child.lua_get("result"), { "---", "status: done", "---", "", "body" })
end

T["update_status resolves the task of a plain checkout and a flat task file"] = function()
	child.lua([[
		local name = "fix thing"
		local branch = paths.source(vim.fs.joinpath(artifacts, "proj", "misc", name, "task.md")).branch
		task = write(vim.fs.joinpath(artifacts, "proj", "misc", "flat." .. branch .. ".task.md"), { "body" })
		local plain = vim.fs.joinpath(projects, "proj")
		vim.fn.mkdir(plain, "p")
		vim.fn.system({ "git", "init", "-b", branch, plain })
		vim.fn.system({ "git", "-C", plain, "config", "--local", "--add", "branch." .. branch .. ".neoterm-artifact-source", task })
		vim.cmd.edit(write(vim.fs.joinpath(plain, "src.lua"), { "code" }))
		frontmatter.update_status()
		result = { task = lines(task), notifications = notifications }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ task = { "---", "status: done", "---", "", "body" }, notifications = {} }
	)
end

T["update_status updates the given task file, not the current buffer's task"] = function()
	child.lua([[
		local current = write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "task.md"), { "current" })
		given = write(vim.fs.joinpath(artifacts, "proj", "misc", "b", "task.md"), { "given" })
		vim.cmd.edit(current)
		frontmatter.update_status(given)
		result = { given = lines(given), current = lines(current) }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ given = { "---", "status: done", "---", "", "given" }, current = { "current" } }
	)
end

T["update_status notifies when no task is found"] = function()
	child.lua([[
		vim.cmd.edit(write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "plan.md"), { "plan" }))
		frontmatter.update_status()
		artifact_result = notifications
		notifications = {}
		vim.cmd.edit(write(vim.fs.joinpath(checkout("main"), "src.lua"), { "code" }))
		frontmatter.update_status()
		repo_result = notifications
		notifications = {}
		vim.cmd.enew()
		frontmatter.update_status()
		unnamed_result = notifications
	]])
	MiniTest.expect.equality(child.lua_get("#artifact_result"), 1)
	MiniTest.expect.equality(child.lua_get("artifact_result[1][2]"), child.lua_get("vim.log.levels.ERROR"))
	MiniTest.expect.equality(child.lua_get("#repo_result"), 1)
	MiniTest.expect.equality(child.lua_get("repo_result[1][2]"), child.lua_get("vim.log.levels.ERROR"))
	MiniTest.expect.equality(child.lua_get("#unnamed_result"), 1)
end

T["add_dependency adds a dependency to the associated task"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		local dependency = write(vim.fs.joinpath(artifacts, "proj", "misc", "b", "task.md"), { "dep" })
		vim.cmd.edit(write(vim.fs.joinpath(dir, "plan.md"), { "plan" }))
		package.loaded["neoplane.task_panel"] = {
			list_tasks = function() return { { parts = { "b" }, path = dependency } } end,
		}
		frontmatter.add_dependency()
		result = lines(task)
	]])
	MiniTest.expect.equality(child.lua_get("result"), { "---", "dependencies:", "  - proj/misc/b/task.md", "---", "", "body" })
end

T["add_dependency adds the dependency to the given task, not the current buffer's task"] = function()
	child.lua([[
		local current = write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "task.md"), { "current" })
		given = write(vim.fs.joinpath(artifacts, "proj", "misc", "b", "task.md"), { "given" })
		local dependency = write(vim.fs.joinpath(artifacts, "proj", "misc", "c", "task.md"), { "dep" })
		vim.cmd.edit(current)
		package.loaded["neoplane.task_panel"] = {
			list_tasks = function() return { { parts = { "c" }, path = dependency } } end,
		}
		frontmatter.add_dependency(given)
		result = { given = lines(given), current = lines(current) }
	]])
	MiniTest.expect.equality(child.lua_get("result"), {
		given = { "---", "dependencies:", "  - proj/misc/c/task.md", "---", "", "given" },
		current = { "current" },
	})
end

T["add_dependency notifies when no task is found"] = function()
	child.lua([[
		vim.cmd.edit(write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "plan.md"), { "plan" }))
		frontmatter.add_dependency()
		result = notifications
	]])
	MiniTest.expect.equality(child.lua_get("#result"), 1)
end

return T
