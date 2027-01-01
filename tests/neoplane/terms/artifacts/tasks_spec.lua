local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				artifacts = vim.fs.joinpath(vim.fn.tempname(), "artifacts")
				folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
				vim.fn.mkdir(folder, "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = vim.fs.joinpath(vim.fs.dirname(artifacts), "projects"), artifacts = artifacts },
					default_branches = { "main" },
					tasks = { default_status = "ready", status = { { name = "ready" } } },
				}
				tasks = require("neoplane.terms.artifacts.tasks")
				function write(name, lines)
					local path = vim.fs.joinpath(folder, name)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					vim.fn.writefile(lines, path)
					return path
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["tasks fork unless their task.md sets fork: false"] = function()
	child.lua([[
		local plan = write("plan.md", { "plan" })
		local prefixed = write("notes/review.plan.md", { "plan" })
		assert(tasks.fork(vim.fs.joinpath(folder, "task.md")) == true)
		assert(tasks.fork(plan) == true)
		for _, case in ipairs({
			{ { "task" }, true },
			{ { "---", "status: ready", "---", "task" }, true },
			{ { "---", "fork: true", "---", "task" }, true },
			{ { "---", "status: ready", "fork: false # local", "---", "task" }, false },
			{ { "---", "fork: false", "---" }, false },
		}) do
			local task = write("task.md", case[1])
			assert(tasks.fork(task) == case[2], vim.inspect(case))
			assert(tasks.fork(plan) == case[2], vim.inspect(case))
			assert(tasks.fork(prefixed) == case[2], vim.inspect(case))
		end
		write("task.md", { "---", "fork: no", "---", "task" })
		assert(not pcall(tasks.fork, plan))
	]])
end

T["tasks hold the whole number in their priority field, 0 for anything else"] = function()
	child.lua([[
		local expected = {
			["-3"] = -3, ["0"] = 0, ["7"] = 7, ['"7"'] = 7, ["+2 # soon"] = 2,
			["1.5"] = 0, ["0x10"] = 0, ["nan"] = 0, ["inf"] = 0, ["high"] = 0, [""] = 0,
		}
		for value in pairs(expected) do
			write("value " .. value:gsub("%W", string.byte) .. "/task.md", { "---", "priority: " .. value, "---", "body" })
		end
		write("value absent/task.md", { "---", "status: ready", "---", "body" })
		vim.fn.writefile({ "---", "priority: 4", "---" }, write("value last line/task.md", {}), "b")
		local indexed = false
		tasks.refresh(function() indexed = true end)
		assert(vim.wait(3000, function() return indexed end, 5))
		local found = {}
		for _, task in ipairs(tasks.get()) do found[vim.fs.basename(task.cwd)] = task.priority end
		local by_folder = { ["value absent"] = 0, ["value last line"] = 4 }
		for value, priority in pairs(expected) do by_folder["value " .. value:gsub("%W", string.byte)] = priority end
		assert(vim.deep_equal(found, by_folder), vim.inspect(found))
	]])
end

T["the age of a task is that of its directory, whatever happens to its task.md"] = function()
	child.lua([[
		local make_later_directory = dofile("tests/neoplane/make_later_directory.lua")
		make_later_directory(vim.fs.joinpath(folder, "b"))
		make_later_directory(vim.fs.joinpath(folder, "a"))
		local file = write("b/task.md", { "task" })
		write("a/task.md", { "task" })
		local function ages()
			local indexed, result = false, {}
			tasks.refresh(function() indexed = true end)
			assert(vim.wait(3000, function() return indexed end, 5))
			for _, task in ipairs(tasks.get()) do result[vim.fs.basename(task.cwd)] = task.created end
			return result
		end
		local before = ages()
		assert(before.b > 0 and before.b < before.a, vim.inspect(before))
		vim.fn.writefile({ "rewritten" }, file)
		assert(vim.deep_equal(ages(), before))
		make_later_directory(vim.fs.joinpath(folder, "later"))
		assert(vim.uv.fs_rename(write("b/replacement", { "replaced" }), file))
		assert(vim.deep_equal(ages(), before))
	]])
end

T["project index yields while the projects directory is being read"] = function()
	child.lua([[
		local root = package.loaded["neoplane.config"].dirs.projects
		local main = root .. "/sample/main"
		vim.fn.mkdir(main .. "/.git", "p")
		local scandir = vim.uv.fs_scandir
		local release
		vim.uv.fs_scandir = function(path, callback)
			if path == root then
				assert(type(callback) == "function", "projects directory was read synchronously")
				release = function() scandir(path, callback) end
				return
			end
			return scandir(path, callback)
		end
		assert(tasks.projects() == nil)
		assert(vim.wait(3000, function() return release ~= nil end))
		local ran
		vim.schedule(function() ran = true end)
		assert(vim.wait(3000, function() return ran end))
		assert(tasks.projects() == nil)
		release()
		assert(vim.wait(3000, function() return tasks.projects() ~= nil end))
		assert(tasks.projects().checkouts[1].path == main)
	]])
end

T["project index retains scanned branches and identifies linked checkouts"] = function()
	child.lua([[
		local root = package.loaded["neoplane.config"].dirs.projects
		local main = root .. "/sample/main"
		local linked = root .. "/sample/feature space"
		local relative = root .. "/sample/relative"
		vim.fn.mkdir(main .. "/.git/worktrees/feature", "p")
		vim.fn.mkdir(main .. "/.git/worktrees/relative", "p")
		vim.fn.mkdir(linked, "p")
		vim.fn.mkdir(relative, "p")
		vim.fn.mkdir(root .. "/plain/.git", "p")
		vim.fn.mkdir(root .. "/sample/non-git", "p")
		vim.fn.writefile({ "gitdir: " .. main .. "/.git/worktrees/feature" }, linked .. "/.git")
		vim.fn.writefile({ "gitdir: ../main/.git/worktrees/relative" }, relative .. "/.git")
		vim.fn.writefile({ "../.." }, main .. "/.git/worktrees/feature/commondir")
		vim.fn.writefile({ "../.." }, main .. "/.git/worktrees/relative/commondir")
		assert(tasks.projects() == nil)
		assert(vim.wait(3000, function() return tasks.projects() ~= nil end, 20))
		assert(tasks.projects().branches.sample["non-git"])
		local expected = {
			{ path = root .. "/plain", git_dir = root .. "/plain/.git" },
			{ path = linked, git_dir = main .. "/.git" },
			{ path = main, git_dir = main .. "/.git" },
			{ path = relative, git_dir = main .. "/.git" },
		}
		assert(vim.deep_equal(tasks.projects().checkouts, expected), vim.inspect(tasks.projects()))
	]])
end

T["project index follows checkout and git marker creation and deletion"] = function()
	child.lua([[
		local root = package.loaded["neoplane.config"].dirs.projects
		local checkout = root .. "/sample/main"
		vim.fn.mkdir(checkout, "p")
		assert(vim.wait(3000, function() return tasks.projects() ~= nil end, 20))
		assert(#tasks.projects().checkouts == 0)
		vim.fn.mkdir(checkout .. "/.git", "p")
		assert(vim.wait(3000, function() return #tasks.projects().checkouts == 1 end, 20))
		vim.fn.delete(checkout .. "/.git", "rf")
		assert(vim.wait(3000, function() return #tasks.projects().checkouts == 0 end, 20))
		vim.fn.mkdir(root .. "/new/main/.git", "p")
		assert(vim.wait(3000, function()
			return tasks.projects().checkouts[1] and tasks.projects().checkouts[1].path == root .. "/new/main"
		end, 20))
		vim.fn.delete(root .. "/new", "rf")
		assert(vim.wait(3000, function() return #tasks.projects().checkouts == 0 end, 20))
	]])
end

T["refresh calls back with everything written before the call, also during a rebuild"] = function()
	child.lua([[
		local seen = {}
		local function observe(name)
			tasks.refresh(function()
				seen[name] = tasks.status(vim.fs.joinpath(folder, "task.md"))
			end)
		end
		write("task.md", { "---", "status: initial", "---" })
		observe("initial")
		assert(vim.wait(3000, function() return seen.initial end))
		local statuses = require("neoplane.terms.artifacts.statuses")
		local resolve = statuses.resolve
		statuses.resolve = function(...)
			statuses.resolve = resolve
			write("task.md", { "---", "status: second", "---" })
			observe("second")
			return resolve(...)
		end
		write("task.md", { "---", "status: first", "---" })
		observe("first")
		assert(vim.wait(3000, function() return seen.second end), vim.inspect(seen))
		assert(vim.deep_equal(seen, { initial = "initial", first = "first", second = "second" }), vim.inspect(seen))
	]])
end

T["overlapping refreshes converge after a task becomes an ordinary artifact"] = function()
	child.lua([[
		local task = write("task.md", { "---", "status: ready", "---" })
		local discovery = require("neoplane.helpers.discovery")
		local read = discovery.read_file
		local release
		discovery.read_file = function(path, callback)
			return read(path, function(...)
				local args = table.pack(...)
				if path == task and not release then
					release = function() callback(unpack(args, 1, args.n)) end
				else
					callback(...)
				end
			end)
		end
		tasks.start()
		assert(vim.wait(3000, function() return release ~= nil end))
		local old = folder .. "/../feature.task.md"
		assert(vim.uv.fs_rename(task, old))
		local replacement = write("../replacement/task.md", { "---", "status: ready", "---" })
		local refreshed = false
		tasks.refresh(function() refreshed = true end)
		release()
		assert(vim.wait(3000, function() return refreshed end))
		assert(#tasks.get() == 1 and tasks.get()[1].path == vim.fs.normalize(replacement), vim.inspect(tasks.get()))
		assert(not tasks.status(task) and not tasks.status(old))
		assert(vim.tbl_contains(tasks.files(folder .. "/.."), vim.fs.normalize(old)))
	]])
end

T["task files directly in the artifacts root are not indexed"] = function()
	child.lua([[
		for _, name in ipairs({ "task.md", "stray.task.md", "loose.task.md" }) do
			vim.fn.writefile({ "task" }, vim.fs.joinpath(artifacts, name))
		end
		vim.fn.mkdir(vim.fs.joinpath(package.loaded["neoplane.config"].dirs.projects, "stray"), "p")
		local expected = {
			write("task.md", { "task" }),
			write("../../task.md", { "task" }),
		}
		local done = false
		tasks.refresh(function() done = true end)
		assert(vim.wait(3000, function() return done end), vim.v.errmsg)
		local indexed = vim.tbl_map(function(task) return task.path end, tasks.get())
		table.sort(indexed)
		assert(vim.deep_equal(indexed, vim.tbl_map(vim.fs.normalize, expected)), vim.inspect(indexed))
	]])
end

T["listener errors are reported without preventing other listeners"] = function()
	child.lua([[
		local notifications = {}
		vim.notify = function(message, level)
			table.insert(notifications, { message = message, level = level })
		end
		local calls = 0
		local unsubscribe = tasks.subscribe(function() error("listener failure") end)
		tasks.subscribe(function() calls = calls + 1 end)
		tasks.start()
		assert(vim.wait(3000, function() return calls == 1 and #notifications == 1 end, 20))
		assert(notifications[1].message:find("listener failure", 1, true))
		assert(notifications[1].level == vim.log.levels.ERROR)
		unsubscribe()
		write("task.md", { "task" })
		assert(vim.wait(3000, function() return calls >= 2 end, 20))
		assert(#notifications == 1)
	]])
end

T["block markers use their entire reason in the task directory"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"].tasks
		config.status = { { name = "ready" }, { name = "blocked" }, { name = "done" } }
		config.blocking = { status = "blocked", unblock = { "done" } }
		write("task.md", { "task" })
		local artifact = write("x.task.md", { "ordinary artifact" })
		local marker = write("x.need-access.blocked.md", { "record" })
		local function task() return tasks.get()[1] end
		assert(vim.wait(3000, function() return task() and task().logical_status == "blocked" end))
		assert(#tasks.get() == 1 and vim.deep_equal(task().block_reasons, { "x.need-access" }))
		local blocks = require("neoplane.terms.artifacts.blocks")
		blocks.block(task(), "Other reason\nDetails")
		assert(vim.wait(3000, function() return #task().block_reasons == 2 end))
		local lines = vim.fn.readfile(folder .. "/other-reason.blocked.md")
		assert(lines[2]:match("^created: %d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
		assert(lines[3] == lines[2]:gsub("created:", "checked:"))
		assert(lines[6] == "Other reason" and lines[7] == "Details")
		blocks.unblock(task(), "x.need-access", "Granted")
		local unblocked = vim.fn.readfile(folder .. "/x.need-access.unblocked.md")
		assert(unblocked[2]:match("^created: %d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
		assert(unblocked[3] == "---" and unblocked[5] == "Granted")
		assert(vim.wait(3000, function() return vim.deep_equal(task().block_reasons, { "other-reason" }) end))
		blocks.unblock(task(), "other-reason", "Resolved")
		assert(vim.wait(3000, function() return task().logical_status == "ready" end))
		blocks.block(task(), "Other reason")
		assert(vim.wait(3000, function() return task().logical_status == "blocked" end))
		assert(not vim.uv.fs_stat(folder .. "/other-reason.unblocked.md"))
		assert(vim.deep_equal(vim.fn.readfile(artifact), { "ordinary artifact" }))
		assert(vim.deep_equal(vim.fn.readfile(marker), { "record" }))
	]])
end

return T
