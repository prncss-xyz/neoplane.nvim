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

T["task files directly in the artifacts root are not indexed"] = function()
	child.lua([[
		for _, name in ipairs({ "task.md", "stray.task.md", "loose.task.md" }) do
			vim.fn.writefile({ "task" }, vim.fs.joinpath(artifacts, name))
		end
		vim.fn.mkdir(vim.fs.joinpath(package.loaded["neoplane.config"].dirs.projects, "stray"), "p")
		local expected = {
			write("../../flat.task.md", { "task" }),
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

T["block markers are owned by tasks and update their status"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"].tasks
		config.status = { { name = "ready" }, { name = "blocked" }, { name = "done" } }
		config.blocking = { status = "blocked", unblock = { "done" } }
		write("task.md", { "task" })
		write("flat.task.md", { "flat" })
		assert(vim.wait(3000, function() return #tasks.get() == 2 end, 20))
		local function find(flat)
			for _, task in ipairs(tasks.get()) do if task.flat == flat then return task end end
		end
		local blocks = require("neoplane.terms.artifacts.blocks")
		blocks.block(find(true), "Need access\nDetails")
		assert(vim.wait(3000, function() return find(true).blocked end, 20))
		assert(not find(false).blocked)
		assert(find(true).logical_status == "blocked")
		local lines = vim.fn.readfile(folder .. "/flat.need-access.blocked.md")
		assert(lines[2]:match("^created: %d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
		assert(lines[3] == lines[2]:gsub("created:", "checked:"))
		assert(lines[6] == "Need access" and lines[7] == "Details")
		blocks.block(find(true), "Other reason")
		assert(vim.wait(3000, function() return #find(true).block_reasons == 2 end, 20))
		blocks.unblock(find(true), "need-access", "Granted")
		local unblocked = vim.fn.readfile(folder .. "/flat.need-access.unblocked.md")
		assert(unblocked[2]:match("^created: %d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
		assert(unblocked[3] == "---" and unblocked[5] == "Granted")
		assert(vim.wait(3000, function() return #find(true).block_reasons == 1 end, 20))
		blocks.unblock(find(true), "other-reason", "Resolved")
		assert(vim.wait(3000, function() return not find(true).blocked end, 20))
		assert(find(true).logical_status == "ready")
		blocks.block(find(true), "Need access")
		assert(vim.wait(3000, function() return find(true).blocked end, 20))
		assert(vim.uv.fs_stat(folder .. "/flat.need-access.unblocked.md") == nil)
	]])
end

T["overlapping flat task prefixes own only their matching markers"] = function()
	child.lua([[
		write("task.md", { "directory" })
		write("a.task.md", { "first" })
		write("a.b.task.md", { "second" })
		assert(vim.wait(3000, function() return #tasks.get() == 3 end, 20))
		local function find(branch, flat)
			for _, task in ipairs(tasks.get()) do
				if task.flat == flat and (not flat or task.branch == branch) then return task end
			end
		end
		local blocks = require("neoplane.terms.artifacts.blocks")
		blocks.block(find("a.b", true), "Access")
		assert(vim.wait(3000, function() return find("a.b", true).blocked end, 20))
		assert(not find("a", true).blocked and not find(nil, false).blocked)
		blocks.block(find("a", true), "Other")
		assert(vim.wait(3000, function() return find("a", true).blocked end, 20))
		assert(vim.deep_equal(find("a", true).block_reasons, { "other" }))
		blocks.unblock(find("a.b", true), "access", "Granted")
		assert(vim.wait(3000, function() return not find("a.b", true).blocked end, 20))
		assert(find("a", true).blocked and not find(nil, false).blocked)
		blocks.block(find("a.b", true), "Access")
		assert(vim.wait(3000, function() return find("a.b", true).blocked end, 20))
		assert(vim.deep_equal(find("a", true).block_reasons, { "other" }))
		assert(not find(nil, false).blocked)
	]])
end

T["markers with a reason matching a task name keep their owner"] = function()
	child.lua([[
		write("task.md", { "directory" })
		write("access.task.md", { "access" })
		write("a.task.md", { "a" })
		write("a.b.task.md", { "a.b" })
		assert(vim.wait(3000, function() return #tasks.get() == 4 end, 20))
		local function find(branch, flat)
			for _, task in ipairs(tasks.get()) do
				if task.flat == flat and (not flat or task.branch == branch) then return task end
			end
		end
		local blocks = require("neoplane.terms.artifacts.blocks")
		blocks.block(find(nil, false), "Access")
		blocks.block(find("a", true), "B")
		assert(vim.wait(3000, function() return find(nil, false).blocked and find("a", true).blocked end, 20))
		assert(not find("access", true).blocked and not find("a.b", true).blocked)
		assert(vim.deep_equal(find(nil, false).block_reasons, { "access" }))
		assert(vim.deep_equal(find("a", true).block_reasons, { "b" }))
		blocks.unblock(find(nil, false), "access", "Resolved")
		blocks.unblock(find("a", true), "b", "Resolved")
		assert(vim.wait(3000, function() return not find(nil, false).blocked and not find("a", true).blocked end, 20))
		blocks.block(find(nil, false), "Access")
		blocks.block(find("a", true), "B")
		assert(vim.wait(3000, function() return find(nil, false).blocked and find("a", true).blocked end, 20))
		assert(not find("access", true).blocked and not find("a.b", true).blocked)
	]])
end

return T
