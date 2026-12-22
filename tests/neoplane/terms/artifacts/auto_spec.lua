local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua(
				[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path]]
			)
			child.lua([[
				local root = vim.fn.tempname()
				vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
				lock = vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
				vim.fn.mkdir(vim.fs.joinpath(projects, "sample", "main"), "p")
				vim.fn.mkdir(folder, "p")
				function write(name)
					vim.fn.writefile({ name }, vim.fs.joinpath(folder, name))
				end
				function task()
					local present = {}
					for name in vim.fs.dir(folder) do
						present[name] = true
					end
					return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), parts = { "sample", "feature" }, present = present, flat = false }
				end
				function make_task(name)
					local cwd = vim.fs.joinpath(artifacts, "sample", name)
					vim.fn.mkdir(cwd, "p")
					local path = vim.fs.joinpath(cwd, "task.md")
					vim.fn.writefile({ "task" }, path)
					return { project = "sample", cwd = cwd, path = path, parts = { "sample", name }, present = { ["task.md"] = true }, flat = false }
				end
				notifications = {}
				vim.notify = function(message, level)
					table.insert(notifications, { message = message, level = level })
				end
				started = {}
				terminals = {}
				local active = require("neoplane.terms.artifacts.active")
				package.loaded["neoplane.terms"] = {
					fork = function(definition)
						local item = vim.tbl_extend("force", {}, definition)
						active.add(item.task_path, item.task_project, item)
						return item
					end,
					finish_fork = function(item)
						active.remove(item.task_path, item)
					end,
					start = function(definition, forking)
						assert(definition.confirm ~= true, "Auto-triggered steps must not confirm")
						local terminal = vim.tbl_extend("force", {}, definition)
						active.add(terminal.task_path, terminal.task_project, terminal)
						terminals[definition.name] = terminal
						package.loaded["neoplane.terms"].finish_fork(forking)
						table.insert(started, definition.name)
						last_cwd = definition.cwd
						last_definition = definition
					end,
				}
				require("neoplane.terms.artifacts.tasks").executables = function()
					return {}
				end
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
					max_parallel_flows = 1,
					tasks = { blocking = { status = "blocked", unblock = { "done" } } },
					task_commands = { { name = "merge", source = "implementation.md", target = "merge.txt", auto = { "small-change.txt" }, command = { confirm = true, cmd = "merge" } } },
					steps = {
						{ name = "always", source = "task.md", auto = {}, target = "done.txt", command = { cmd = "always" } },
						{ name = "manual", source = "implementation.md", command = { cmd = "manual" } },
					},
				}
				write("task.md")
				package.loaded["neoplane.git"] = {
					ensure_project = function(project, callback)
						callback(vim.fs.joinpath(projects, project, "main"))
					end,
					ensure_worktree = function(_, callback) callback(true) end,
				}
				branch = require("neoplane.terms.artifacts.paths").source(vim.fs.joinpath(folder, "task.md")).branch
				function name(step)
					return step .. ":" .. branch .. ":feature"
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["fires once when auto and source files are present and targets are absent"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		auto.check({ task() })
		assert(vim.deep_equal(started, { name("always") }), vim.inspect(started))
		write("implementation.md")
		auto.check({ task() })
		assert(#started == 1, vim.inspect(started))
		write("small-change.txt")
		auto.check({ task() })
		auto.check({ task() })
		assert(vim.deep_equal(started, { name("always"), name("merge") }), vim.inspect(started))
		write("merge.txt")
		write("done.txt")
		auto.check({ task() })
		assert(#started == 2, vim.inspect(started))
		vim.fn.delete(vim.fs.joinpath(folder, "merge.txt"))
		auto.check({ task() })
		assert(vim.deep_equal(started, { name("always"), name("merge"), name("merge") }), vim.inspect(started))
	]])
end

T["warns once at start for an empty auto without source and never fires it"] = function()
	child.lua([[
		table.insert(package.loaded["neoplane.config"].steps, { name = "noisy", auto = {}, command = { cmd = "noisy" } })
		local listener
		package.loaded["neoplane.terms.artifacts.tasks"].subscribe = function(callback)
			listener = callback
		end
		package.loaded["neoplane.terms.artifacts.tasks"].start = function() end
		package.loaded["neoplane.terms.artifacts.tasks"].get = function()
			return { task() }
		end
		local auto = require("neoplane.terms.artifacts.auto")
		auto.start()
		auto.start()
		listener()
		assert(#notifications == 1 and notifications[1].level == vim.log.levels.WARN, vim.inspect(notifications))
		assert(notifications[1].message:find("noisy", 1, true))
		assert(not vim.tbl_contains(started, "noisy:feature"), vim.inspect(started))
	]])
end

T["only the lock holder fires, and a stale lock is taken over without refiring"] = function()
	child.lua([[
		vim.fn.mkdir(vim.fs.dirname(lock), "p")
		vim.fn.writefile({ tostring(vim.uv.os_getppid()) }, lock)
		local auto = require("neoplane.terms.artifacts.auto")
		auto.check({ task() })
		assert(#started == 0, vim.inspect(started))
		vim.fn.writefile({ "99999999" }, lock)
		auto.check({ task() })
		assert(#started == 0, vim.inspect(started))
		assert(vim.fn.readfile(lock)[1] == tostring(vim.uv.os_getpid()))
		write("implementation.md")
		write("small-change.txt")
		auto.check({ task() })
		assert(vim.deep_equal(started, { name("merge") }), vim.inspect(started))
		auto.release()
		assert(vim.uv.fs_stat(lock) == nil)
	]])
end

T["runs nonfork steps in the default checkout and skips ambiguous checkouts"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		local feature = vim.fs.joinpath(projects, "sample", branch)
		auto.check({ task() })
		assert(last_cwd == vim.fs.joinpath(projects, "sample", "main"), last_cwd)
		vim.fn.mkdir(feature, "p")
		write("implementation.md")
		write("small-change.txt")
		auto.check({ task() })
		assert(started[#started] == name("merge") and last_cwd == vim.fs.joinpath(projects, "sample", "main"), vim.inspect({ started, last_cwd }))
		vim.fn.writefile({ "1" }, vim.fs.joinpath(folder, "merge.txt"))
		auto.check({ task() })
		vim.fn.delete(vim.fs.joinpath(folder, "merge.txt"))
		local paths = require("neoplane.terms.artifacts.paths")
		for _, path in ipairs({ feature, vim.fs.joinpath(projects, "sample", "other") }) do
			vim.fn.system({ "git", "init", "-b", vim.fs.basename(path), path })
			paths.link(path, folder, vim.fs.joinpath(folder, "implementation.md"))
		end
		local count = #started
		auto.check({ task() })
		assert(#started == count, vim.inspect(started))
		local warning = notifications[#notifications]
		assert(warning.level == vim.log.levels.WARN and warning.message:find("found 2", 1, true), vim.inspect(notifications))
	]])
end

T["runs fork steps in the forked checkout like a manual trigger"] = function()
	child.lua([[
		package.loaded["neoplane.config"].steps = {
			{ name = "plan", fork = "fork", source = "task.md", target = "plan.md", auto = { "go.txt" }, command = { cmd = "plan" } },
		}
		write("go.txt")
		require("neoplane.terms.artifacts.auto").check({ task() })
		assert(last_definition.name == name("plan"), vim.inspect(started))
		assert(last_cwd == vim.fs.joinpath(projects, "sample", branch), last_cwd)
		assert(last_definition.artifact_dir == folder, last_definition.artifact_dir)
		assert(last_definition.artifact_source == vim.fs.joinpath(folder, "task.md"))
	]])
end

T["upcoming selects the first enabled step and excludes commands"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {
			{ name = "a", source = "task.md", target = "a.md", variants = { "first", "second" }, command = { cmd = "a" } },
			{ name = "b", source = "task.md", target = "b.md", command = { cmd = "b" } },
		}
		config.task_commands = { { name = "command", source = "task.md", command = { cmd = "command" } } }
		package.loaded["neoplane.terms.artifacts.tasks"].auto_tasks = function(predicate)
			return vim.tbl_filter(predicate, { task() })
		end
		local auto = require("neoplane.terms.artifacts.auto")
		local upcoming = auto.upcoming()
		assert(#upcoming == 1 and upcoming[1].step.name == "a" and upcoming[1].variant == "first")
		write("a.md")
		upcoming = auto.upcoming()
		assert(#upcoming == 1 and upcoming[1].step.name == "b")
		write("b.md")
		assert(#auto.upcoming() == 0)
	]])
end

T["upcoming searches each task once, reads Git once per checkout and sees later changes"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {
			{ name = "a", source = "task.md", target = "a.md", command = { cmd = "a" } },
			{ name = "b", source = "task.md", target = "b.md", command = { cmd = "b" } },
			{ name = "c", source = "task.md", target = "c.md", command = { cmd = "c" } },
		}
		config.task_commands = {}
		write("a.md")
		write("b.md")
		package.loaded["neoplane.terms.artifacts.tasks"].auto_tasks = function(predicate)
			return vim.tbl_filter(predicate, { task() })
		end
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		local source = vim.fs.joinpath(folder, "task.md")
		vim.fn.system({ "git", "init", "-b", "topic", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local paths = require("neoplane.terms.artifacts.paths")
		paths.link(other, folder, source)
		local commands = require("neoplane.terms.artifacts.commands")
		local is_enabled = commands.is_enabled
		local searched, calls = {}, {}
		commands.is_enabled = function(opts)
			table.insert(searched, opts.step.name)
			return is_enabled(opts)
		end
		local system, systemlist = vim.fn.system, vim.fn.systemlist
		local function counted(run)
			return function(command, ...)
				local key = command[4] .. " " .. vim.fs.basename(command[3])
				calls[key] = (calls[key] or 0) + 1
				return run(command, ...)
			end
		end
		local function upcoming()
			searched, calls = {}, {}
			vim.fn.system, vim.fn.systemlist = counted(system), counted(systemlist)
			local result = require("neoplane.terms.artifacts.auto").upcoming()
			vim.fn.system, vim.fn.systemlist = system, systemlist
			assert(vim.deep_equal(searched, { "a", "b", "c" }), vim.inspect(searched))
			return vim.tbl_map(function(item)
				return { step = item.step.name, checkouts = item.checkouts, cwd = item.cwd or false }
			end, result)
		end
		local reads = { ["branch main"] = 2, ["config main"] = 2, ["branch other"] = 1, ["config other"] = 2 }
		local result = upcoming()
		assert(vim.deep_equal(result, {}), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		system({ "git", "-C", main, "symbolic-ref", "HEAD", "refs/heads/main" })
		result = upcoming()
		assert(vim.deep_equal(result, { { step = "c", checkouts = { other }, cwd = other } }), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		system({ "git", "-C", main, "symbolic-ref", "HEAD", "refs/heads/topic" })
		paths.link(main, folder, source)
		result = upcoming()
		assert(vim.deep_equal(result, { { step = "c", checkouts = { main, other }, cwd = false } }), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		vim.fn.delete(vim.fs.joinpath(projects, "sample"), "rf")
		result = upcoming()
		assert(vim.deep_equal(result, { { step = "c", checkouts = {}, cwd = main } }), vim.inspect(result))
		assert(vim.deep_equal(calls, { ["branch main"] = 1 }), vim.inspect(calls))
	]])
end

T["auto mode launches a project's next task as soon as its active task terminates"] = function()
	child.lua([[
		local tasks = package.loaded["neoplane.terms.artifacts.tasks"]
		local listener
		tasks.subscribe = function(callback)
			listener = callback
		end
		local all = {
			{ project = "sample", path = "/one/task.md", parts = { "sample", "one" } },
			{ project = "sample", path = "/two/task.md", parts = { "sample", "two" } },
		}
		tasks.get = function()
			return all
		end
		local finished = {}
		local auto = require("neoplane.terms.artifacts.auto")
		local active = require("neoplane.terms.artifacts.active")
		local triggered = {}
		auto.trigger_next = function(predicate, hidden)
			assert(hidden, "Auto mode starts terminals hidden")
			for _, task in ipairs(all) do
				if not finished[task.path] and predicate(task) then
					table.insert(triggered, task.path)
					return task
				end
			end
		end
		local refreshed = 0
		auto.subscribe_auto(function()
			refreshed = refreshed + 1
		end)
		assert(auto.auto_status() == nil and not auto.is_enabled())
		auto.auto_trigger_next()
		assert(vim.deep_equal(triggered, { "/one/task.md" }), vim.inspect(triggered))
		assert(auto.auto_status() == "waiting for task sample/one", auto.auto_status())
		listener()
		assert(#triggered == 1, vim.inspect(triggered))
		local owner = {}
		active.add("/one/task.md", "sample", owner)
		listener()
		assert(#triggered == 1 and auto.auto_status() == "waiting for task sample/one", vim.inspect(triggered))
		finished["/one/task.md"] = true
		active.remove("/one/task.md", owner)
		assert(vim.wait(100, function() return #triggered == 2 end), vim.inspect(triggered))
		assert(vim.deep_equal(triggered, { "/one/task.md", "/two/task.md" }), vim.inspect(triggered))
		auto.auto_trigger_next()
		assert(auto.auto_status() == nil and not auto.is_enabled())
		listener()
		assert(#triggered == 2, vim.inspect(triggered))
		assert(refreshed >= 4, refreshed)
	]])
end

T["auto mode fills parallel slots across projects, resumes each project independently and stays on when idle"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.max_parallel_flows = 4
		config.steps = { { name = "plan", source = "task.md", command = { cmd = "{source}" } } }
		local tasks = package.loaded["neoplane.terms.artifacts.tasks"]
		local active = require("neoplane.terms.artifacts.active")
		local listener
		tasks.subscribe = function(callback) listener = callback end
		local entries, statuses, runs, owners = {}, {}, {}, {}
		local function entry(project, name)
			local cwd = vim.fs.joinpath(artifacts, project, name)
			local path = vim.fs.joinpath(cwd, "task.md")
			vim.fn.mkdir(cwd, "p")
			vim.fn.mkdir(vim.fs.joinpath(projects, project, "main"), "p")
			vim.fn.writefile({ "task" }, path)
			local task = {
				project = project, cwd = cwd, path = path, parts = { project, name },
				present = { ["task.md"] = true }, flat = false,
			}
			table.insert(entries, task)
			statuses[path] = "ready"
			return task
		end
		local a1 = entry("alpha", "one")
		local a2 = entry("alpha", "two")
		local b1 = entry("beta", "one")
		local c1 = entry("gamma", "one")
		local d1 = entry("delta", "one")
		local e1 = entry("epsilon", "one")
		tasks.get = function() return entries end
		tasks.auto_tasks = function(predicate)
			for _, task in ipairs(entries) do task.logical_status = statuses[task.path] end
			return vim.tbl_filter(function(task)
				return statuses[task.path] ~= nil and predicate(task)
			end, entries)
		end
		package.loaded["neoplane.terms"].start = function(definition, forking)
			table.insert(runs, definition.cmd)
			owners[definition.task_path] = definition
			active.add(definition.task_path, definition.task_project, definition)
			package.loaded["neoplane.terms"].finish_fork(forking)
		end
		local function finish(task)
			statuses[task.path] = "done"
			active.remove(task.path, owners[task.path])
		end
		local function expected(list)
			return vim.tbl_map(function(task) return '"' .. task.path .. '"' end, list)
		end
		local auto = require("neoplane.terms.artifacts.auto")
		local refreshes = 0
		auto.subscribe_auto(function() refreshes = refreshes + 1 end)
		auto.auto_trigger_next()
		assert(vim.deep_equal(runs, expected({ a1, b1, c1, d1 })), vim.inspect(runs))
		assert(active.has(a1.path) and not active.has(a2.path) and not active.has(e1.path))
		listener()
		assert(#runs == 4)
		auto.auto_trigger_next()
		assert(auto.auto_status() == nil and not auto.is_enabled())
		local before = refreshes
		auto.auto_trigger_next()
		assert(auto.is_enabled() and refreshes == before + 1 and #runs == 4)
		finish(b1)
		listener()
		assert(vim.deep_equal(runs, expected({ a1, b1, c1, d1, e1 })), vim.inspect(runs))
		finish(a1)
		listener()
		assert(vim.deep_equal(runs, expected({ a1, b1, c1, d1, e1, a2 })), vim.inspect(runs))
		for _, task in ipairs({ c1, d1, e1, a2 }) do
			finish(task)
		end
		listener()
		assert(auto.is_enabled() and #runs == 6)
		assert(auto.auto_status() == "waiting for new tasks", auto.auto_status())
		local z1 = entry("zeta", "one")
		listener()
		assert(vim.deep_equal(runs, expected({ a1, b1, c1, d1, e1, a2, z1 })), vim.inspect(runs))
	]])
end

T["auto mode reports a failed trigger and stops until re-enabled"] = function()
	child.lua([[
		package.loaded["neoplane.config"].max_parallel_flows = 2
		local tasks = package.loaded["neoplane.terms.artifacts.tasks"]
		local listener
		tasks.subscribe = function(callback)
			listener = callback
		end
		local one = { project = "sample", path = "/one/task.md", parts = { "sample", "one" } }
		tasks.get = function()
			return { one }
		end
		local auto = require("neoplane.terms.artifacts.auto")
		local failing = false
		local calls = 0
		auto.trigger_next = function(predicate)
			calls = calls + 1
			assert(not failing, "boom")
			return predicate(one) and one or nil
		end
		auto.auto_trigger_next()
		failing = true
		listener()
		local last = notifications[#notifications]
		assert(last.level == vim.log.levels.ERROR and last.message:find("boom", 1, true), vim.inspect(notifications))
		assert(auto.auto_status() == nil)
		local before = calls
		listener()
		assert(calls == before, calls)
		failing = false
		auto.auto_trigger_next()
		assert(calls > before, calls)
		assert(auto.auto_status() == "waiting for task sample/one", auto.auto_status())
	]])
end

T["marker blocked tasks do not start automatically without blocking configuration"] = function()
	child.lua([[
		package.loaded["neoplane.config"].tasks.blocking = nil
		local item = task()
		item.blocked = true
		require("neoplane.terms.artifacts.auto").check({ item })
		assert(#started == 0)
	]])
end

T["queued merges block writable auto steps across the project until cleared"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		package.loaded["neoplane.config"].steps = {
			{ name = "write", fork = "fork", source = "task.md", auto = {}, command = { cmd = "write" } },
		}
		local queued = make_task("other")
		queued.flat = true
		local other = queued.cwd
		vim.fn.writefile({ "hash" }, vim.fs.joinpath(other, "mergeable.txt"))
		auto.check({ task(), queued })
		assert(#started == 0)
		vim.fn.delete(vim.fs.joinpath(other, "mergeable.txt"))
		auto.check({ task(), queued })
		assert(#started == 1, vim.inspect(started))
	]])
end

T["caps concurrent auto steps and launches the deferred one once a terminal ends"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		local active = require("neoplane.terms.artifacts.active")
		package.loaded["neoplane.config"].max_parallel_auto_steps = 1
		package.loaded["neoplane.config"].steps = {
			{ name = "plan", source = "task.md", auto = {}, command = { cmd = "plan" } },
		}
		local first, second = make_task("a-first"), make_task("b-second")
		local list = { second, first }
		local tasks = package.loaded["neoplane.terms.artifacts.tasks"]
		tasks.subscribe = function() end
		tasks.start = function() end
		tasks.get = function() return list end
		auto.start()
		auto.check(list)
		assert(#started == 1 and started[1]:find("plan:", 1, true), vim.inspect(started))
		local first_name = started[1]
		local first_terminal = terminals[first_name]
		assert(first_terminal.task_path == first.path, first_terminal.task_path)
		auto.check(list)
		auto.check(list)
		vim.wait(50, function() return false end)
		assert(#started == 1, vim.inspect(started))
		active.remove(first_terminal.task_path, first_terminal)
		vim.wait(200, function() return #started == 2 end)
		local second_name = started[2]
		assert(#started == 2 and terminals[second_name].task_path == second.path, vim.inspect(started))
		vim.wait(50, function() return false end)
		assert(#started == 2, vim.inspect(started))
	]])
end

T["defaults to four concurrent auto steps"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		package.loaded["neoplane.config"].max_parallel_auto_steps = nil
		package.loaded["neoplane.config"].steps = {
			{ name = "plan", source = "task.md", auto = {}, command = { cmd = "plan" } },
		}
		local list = {}
		for index = 1, 5 do
			list[index] = make_task("task" .. index)
		end
		auto.check(list)
		assert(#started == 4, vim.inspect(started))
	]])
end

T["a synchronously prepared start launches once through the real subscription"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		package.loaded["neoplane.config"].steps = {
			{ name = "plan", source = "task.md", auto = {}, command = { cmd = "plan" } },
		}
		local list = { make_task("only") }
		local tasks = package.loaded["neoplane.terms.artifacts.tasks"]
		tasks.subscribe = function() end
		tasks.start = function() end
		tasks.get = function() return list end
		auto.start()
		auto.check(list)
		vim.wait(100, function() return false end)
		assert(#started == 1, vim.inspect(started))
	]])
end

return T
