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

T["toggle_step_approval edits the current Markdown buffer without prompting"] = MiniTest.new_set({
	parametrize = {
		{ "", true },
		{ "approved: true", false },
		{ "approved: false", true },
		{ 'approved: "true"', true },
	},
}, {
	test = function(field, expected)
		child.lua(
			[[
			local field, expected = ...
			local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
			local task = write(vim.fs.joinpath(dir, "task.md"), { "task" })
			local original = { "---", "status: ready", "---", "", "plan" }
			if field ~= "" then
				table.insert(original, 3, field)
			end
			local source = write(vim.fs.joinpath(dir, "plan.md"), original)
			vim.cmd.edit(source)
			require("neoplane.config").steps = { { source = { "task.md", "plan.md" } } }
			vim.ui.select = function() error("Unexpected prompt") end
			frontmatter.toggle_step_approval()
			local data = require("neoplane.yaml").read(0)
			assert(data.approved == expected and data.status == "ready", vim.inspect(data))
			assert(vim.deep_equal(lines(source), original))
			assert(vim.deep_equal(lines(task), { "task" }))
		]],
			{ field, expected }
		)
	end,
})

T["toggle_step_approval refuses files that do not match an explicit step source"] = function()
	child.lua([[
		local source = write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "notes.md"), { "notes" })
		vim.cmd.edit(source)
		require("neoplane.config").steps = { {}, { source = "plan.md" } }
		frontmatter.toggle_step_approval()
		assert(not vim.bo.modified)
		assert(vim.deep_equal(notifications, {
			{ "Current file does not match a configured step source", vim.log.levels.ERROR },
		}))
	]])
end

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

T["update_status ignores loaded buffers whose name merely contains the task path"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		vim.cmd.edit(write(vim.fs.joinpath(dir, "task.md.orig"), { "decoy" }))
		decoy = vim.api.nvim_get_current_buf()
		vim.cmd.edit(write(vim.fs.joinpath(dir, "plan.md"), { "plan" }))
		frontmatter.update_status(task)
		result = { task = lines(task), decoy = vim.api.nvim_buf_get_lines(decoy, 0, -1, false) }
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ task = { "---", "status: done", "---", "", "body" }, decoy = { "decoy" } }
	)
end

T["update_status from a nested former flat artifact reloads the nearest task buffer"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		vim.cmd.edit(task)
		task_buffer = vim.api.nvim_get_current_buf()
		local plan = write(vim.fs.joinpath(dir, "notes", "old.task.md"), { "plan" })
		write(vim.fs.joinpath(vim.fs.dirname(dir), "task.md"), { "outer" })
		vim.cmd.edit(plan)
		frontmatter.update_status()
		assert(vim.deep_equal(lines(vim.fs.joinpath(vim.fs.dirname(dir), "task.md")), { "outer" }))
		assert(vim.deep_equal(lines(plan), { "plan" }))
		assert(not vim.bo.modified)
		result = vim.api.nvim_buf_get_lines(task_buffer, 0, -1, false)
	]])
	MiniTest.expect.equality(child.lua_get("result"), { "---", "status: done", "---", "", "body" })
end

T["update_status finds the nearest task and its loaded buffer under a symlinked artifacts root"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		local task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		local notes = write(vim.fs.joinpath(dir, "notes", "notes.md"), { "notes" })
		local alias = vim.fs.joinpath(root, "alias")
		assert(vim.uv.fs_symlink(artifacts, alias))
		require("neoplane.config").dirs.artifacts = alias
		local alias_dir = vim.fs.joinpath(alias, "proj", "misc", "a")
		vim.cmd.edit(vim.fs.joinpath(alias_dir, "task.md"))
		assert(vim.api.nvim_buf_get_name(0) == task)
		vim.o.hidden = true
		local task_buffer = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(task_buffer, 0, -1, false, { "draft" })
		vim.cmd.edit(vim.fs.joinpath(alias_dir, "notes", "notes.md"))
		frontmatter.update_status()
		assert(#notifications == 0, vim.inspect(notifications))
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(task_buffer, 0, -1, false), {
			"---", "status: done", "---", "", "draft",
		}))
		assert(vim.deep_equal(lines(task), { "body" }))
		assert(vim.deep_equal(lines(notes), { "notes" }))
	]])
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

T["task helpers refuse standalone former flat artifacts without prompting"] = MiniTest.new_set({
	parametrize = { { "update_status" }, { "add_dependency" } },
}, {
	test = function(helper)
		child.lua(
			[[
			local action = frontmatter[...]
			local plan = write(vim.fs.joinpath(artifacts, "proj", "misc", "a", "old.task.md"), { "plan" })
			vim.ui.select = function() error("Unexpected prompt") end
			vim.cmd.edit(plan)
			action()
			assert(vim.deep_equal(notifications, {
				{ "No task file found for " .. plan, vim.log.levels.ERROR },
			}))
			assert(not vim.bo.modified)
			assert(vim.deep_equal(lines(plan), { "plan" }))
		]],
			{ helper }
		)
	end,
})

T["add_dependency adds a dependency to the current task file"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		local dependency = write(vim.fs.joinpath(artifacts, "proj", "misc", "b", "task.md"), { "dep" })
		vim.cmd.edit(task)
		package.loaded["neoplane.task_panel"] = {
			list_tasks = function() return { { parts = { "b" }, path = dependency } } end,
		}
		frontmatter.add_dependency()
		result = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	]])
	MiniTest.expect.equality(
		child.lua_get("result"),
		{ "---", "dependencies:", "  - proj/misc/b/task.md", "---", "", "body" }
	)
end

T["add_dependency from an artifact updates only the sibling task file"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(artifacts, "proj", "misc", "a")
		local task = write(vim.fs.joinpath(dir, "task.md"), { "body" })
		local plan = write(vim.fs.joinpath(dir, "plan.md"), { "plan" })
		local dependency = write(vim.fs.joinpath(artifacts, "proj", "misc", "b", "task.md"), { "dep" })
		vim.cmd.edit(plan)
		package.loaded["neoplane.task_panel"] = {
			list_tasks = function() return { { parts = { "b" }, path = dependency } } end,
		}
		frontmatter.add_dependency()
		assert(not vim.bo.modified)
		result = { task = lines(task), plan = lines(plan) }
	]])
	MiniTest.expect.equality(child.lua_get("result"), {
		task = { "---", "dependencies:", "  - proj/misc/b/task.md", "---", "", "body" },
		plan = { "plan" },
	})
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

return T
