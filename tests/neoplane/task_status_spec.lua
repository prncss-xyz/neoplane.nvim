local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				root = vim.fn.tempname()
				vim.fn.mkdir(root, "p")
				tasks_config = {
					default_status = "inbox",
					status = {
						{ name = "inbox", modes = { "focus" } },
						{ name = "hidden", modes = { "standup" }, enabled = false },
						{ name = "ready", modes = { "focus", "standup" } },
						{ name = "review", files = { "implementation.md" } },
						{ name = "done", files = { "merge.txt" } },
						{ name = "aborted" },
					},
				}
				package.loaded["neoplane.config"] = {
					dirs = { artifacts = root },
					tasks = tasks_config,
				}
				statuses = require("neoplane.terms.artifacts.statuses")
				function write(path, lines)
					vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
					vim.fn.writefile(lines, root .. "/" .. path)
				end
				function task_statuses()
					local result = {}
					for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
						result[table.concat(task.parts, "/")] = task.logical_status
					end
					return result
				end
				function wait_for(path, status)
					return vim.wait(3000, function()
						return task_statuses()[path] == status
					end, 20)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["modes derive from status entries and all holds every enabled status"] = function()
	MiniTest.expect.equality(child.lua_get("statuses.modes()"), {
		all = { "inbox", "ready", "review", "done", "aborted" },
		focus = { "inbox", "ready" },
		standup = { "ready" },
	})
end

T["all can be disabled without affecting status order"] = function()
	child.lua([[tasks_config.modes = { { name = "all", enabled = false } }]])
	MiniTest.expect.equality(child.lua_get("statuses.modes().all"), vim.NIL)
	MiniTest.expect.equality(child.lua_get("statuses.order().done"), 4)
end

T["all is reserved as a status name"] = function()
	child.lua([[tasks_config.status = { { name = "all", enabled = true } }]])
	MiniTest.expect.error(function()
		child.lua("statuses.list()")
	end, "reserved")
end

T["the latest listed status wins between files and the given status"] = function()
	child.lua([[
		results = {
			statuses.resolve("ready", {}),
			statuses.resolve("ready", { ["implementation.md"] = true }),
			statuses.resolve("ready", { ["implementation.md"] = true, ["merge.txt"] = true }),
			statuses.resolve("aborted", { ["merge.txt"] = true }),
			statuses.resolve("draft", { ["merge.txt"] = true }),
		}
	]])
	MiniTest.expect.equality(child.lua_get("results"), { "ready", "review", "done", "aborted", "draft" })
end

T["only directory tasks and exact status files count at startup and after watched changes"] = function()
	child.lua([[
		local tasks = require("neoplane.terms.artifacts.tasks")
		write("project/live/task.md", { "---", "status: ready", "---" })
		write("project/live.task.md", { "---", "status: aborted", "---" })
		write("project/live.merge.txt", { "abc" })
		write("project/live/other.implementation.md", {})
		assert(wait_for("project/live", "ready"))
		assert(#tasks.get() == 1 and tasks.status(root .. "/project/live.task.md") == nil)
		write("project/live/merge.txt", { "abc" })
		assert(wait_for("project/live", "done"))
		vim.fn.delete(root .. "/project/live/merge.txt")
		assert(wait_for("project/live", "ready"))
		write("project/new.task.md", { "---", "status: ready", "---" })
		write("project/new/task.md", {})
		assert(wait_for("project/new", "inbox") and #tasks.get() == 2)
		vim.fn.delete(root .. "/project/live/task.md")
		assert(wait_for("project/live", nil))
		assert(vim.deep_equal(tasks.files(root .. "/project"), {
			root .. "/project/live.merge.txt", root .. "/project/live.task.md", root .. "/project/live/other.implementation.md",
			root .. "/project/new.task.md", root .. "/project/new/task.md",
		}))
	]])
end

T["branch directories promote tasks and follow project entries"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.dirs.projects = root .. "/checkouts"
		config.default_branches = { "main" }
		tasks_config.forked = "ready"
		vim.fn.mkdir(config.dirs.projects, "p")
		write("project/nested/live/task.md", {})
		write("project/nested/live.task.md", { "---", "status: review", "---" })
		assert(wait_for("project/nested/live", "inbox"))
		local paths = require("neoplane.terms.artifacts.paths")
		local checkout = paths.checkout("project", paths.source(root .. "/project/nested/live/task.md").branch)
		vim.fn.mkdir(checkout, "p")
		assert(wait_for("project/nested/live", "ready"))
		write("project/nested/live/implementation.md", {})
		assert(wait_for("project/nested/live", "review"))
		vim.fn.delete(root .. "/project/nested/live/implementation.md")
		assert(wait_for("project/nested/live", "ready"))
		vim.fn.delete(checkout, "rf")
		assert(wait_for("project/nested/live", "inbox"))
	]])
end

T["default branch checkouts do not promote tasks to the forked status"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.dirs.projects = root .. "/checkouts"
		config.default_branches = { "main", "master" }
		tasks_config.forked = "ready"
		vim.fn.mkdir(config.dirs.projects .. "/project/master", "p")
		write("project/task.md", {})
		write("project/scope/task.md", {})
		write("project/scope/implementation.md", {})
		write("project/scope/feature/task.md", {})
		local paths = require("neoplane.terms.artifacts.paths")
		local branch = paths.source(root .. "/project/scope/feature/task.md").branch
		vim.fn.mkdir(paths.checkout("project", branch), "p")
		settled = wait_for("project/scope/feature", "ready")
			and wait_for("project", "inbox")
			and wait_for("project/scope", "review")
	]])
	MiniTest.expect.equality(child.lua_get("settled"), true)
end

T["dependency blocking competes with task statuses by configuration order"] = function()
	child.lua([[
		table.insert(tasks_config.status, 2, { name = "blocked" })
		tasks_config.blocking = { status = "blocked", unblock = { "done" } }
		write("project/dependency/task.md", {})
		for name, status in pairs({ early = "inbox", later = "ready", files = "inbox", unknown = "custom" }) do
			write("project/" .. name .. "/task.md", {
				"---", "status: " .. status,
				"dependencies: project/dependency/task.md", "---",
			})
		end
		write("project/files/implementation.md", {})
		local function dependency_blocked()
			local names = {}
			for _, task in ipairs(require("neoplane.terms.artifacts.tasks").get()) do
				if task.dependency_blocked then
					table.insert(names, task.parts[#task.parts])
				end
			end
			table.sort(names)
			return table.concat(names, " ")
		end
		blocked = wait_for("project/early", "blocked")
			and wait_for("project/later", "ready")
			and wait_for("project/files", "review")
			and wait_for("project/unknown", "custom")
			and dependency_blocked() == "early files later unknown"
		write("project/dependency/task.md", { "---", "status: done", "---" })
		unblocked = wait_for("project/early", "inbox")
			and wait_for("project/dependency", "done")
			and dependency_blocked() == ""
		write("project/dependency/task.md", {})
		reblocked = wait_for("project/early", "blocked") and wait_for("project/later", "ready")
	]])
	MiniTest.expect.equality(child.lua_get("{ blocked, unblocked, reblocked }"), { true, true, true })
end

T["auto tasks are sorted and can be filtered"] = function()
	child.lua([[
		write("b/task.md", {})
		write("a/z/task.md", {})
		write("a/task.md", {})
		write("a/m/task.md", {})
		write("a/m/n/task.md", {})
		tasks = require("neoplane.terms.artifacts.tasks")
		vim.wait(3000, function() return #tasks.auto_tasks() == 5 end, 20)
	]])
	MiniTest.expect.equality(
		child.lua_get("vim.tbl_map(function(task) return table.concat(task.parts, '/') end, tasks.auto_tasks())"),
		{ "a/m/n", "a/m", "a/z", "a", "b" }
	)
	MiniTest.expect.equality(
		child.lua_get("tasks.auto_tasks(function(task) return task.parts[2] ~= 'm' end)[1].parts"),
		{ "a", "z" }
	)
end

T["next auto task puts unnumbered parts before numbered ones, ordered by number"] = function()
	child.lua([[
		write("10-b/task.md", {})
		write("2-a/task.md", {})
		write("z/task.md", {})
		write("a/2-y/task.md", {})
		write("a/x/task.md", {})
		tasks = require("neoplane.terms.artifacts.tasks")
		vim.wait(3000, function() return #tasks.auto_tasks() == 5 end, 20)
	]])
	MiniTest.expect.equality(
		child.lua_get("vim.tbl_map(function(task) return table.concat(task.parts, '/') end, tasks.auto_tasks())"),
		{ "a/x", "a/2-y", "z", "2-a", "10-b" }
	)
end

return T
