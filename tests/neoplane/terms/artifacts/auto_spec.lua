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
					vim.fn.writefile(name == "task.md" and { "---", "approved: true", "---" } or { name }, vim.fs.joinpath(folder, name))
				end
				function task()
					local present = {}
					for name in vim.fs.dir(folder) do
						present[name] = true
					end
					return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), parts = { "sample", "feature" }, present = present }
				end
				function make_task(name)
					local cwd = vim.fs.joinpath(artifacts, "sample", name)
					vim.fn.mkdir(cwd, "p")
					local path = vim.fs.joinpath(cwd, "task.md")
					vim.fn.writefile({ "---", "approved: true", "---" }, path)
					return { project = "sample", cwd = cwd, path = path, parts = { "sample", name }, present = { ["task.md"] = true } }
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
					set_fork_cwd = function() end,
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
					tasks = { blocking = { status = "blocked", unblock = { "done" } } },
					task_commands = { { name = "merge", source = "implementation.md", target = "merge.txt", auto = { "small-change.txt" }, command = { confirm = true, cmd = "merge" } } },
					steps = {
						{ name = "always", auto = { "task.md" }, target = "done.txt", command = { cmd = "always" } },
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
				function start_indexed_tasks(indexed)
					local tasks = require("neoplane.terms.artifacts.tasks")
					local publish
					tasks.subscribe = function(callback) publish = callback end
					tasks.start = function() end
					tasks.get = function() return indexed end
					local auto = require("neoplane.terms.artifacts.auto")
					auto.start()
					publish()
					return auto, function(snapshot)
						indexed = snapshot
						publish()
					end
				end
				function wait_for_startup(phase, predicate)
					-- Full startup can run several Git and YAML subprocesses before advancing.
					assert(vim.wait(15000, predicate), "Timed out waiting for startup " .. phase .. ": " .. vim.inspect(notifications))
				end
				function watch_startup_advance()
					local merge_queue = require("neoplane.terms.artifacts.merge_queue")
					local is_waiting_for_lock = merge_queue.is_waiting_for_lock
					local advanced = false
					merge_queue.is_waiting_for_lock = function(...)
						advanced = true
						return is_waiting_for_lock(...)
					end
					return function()
						wait_for_startup("advance", function() return advanced end)
					end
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
		local config = package.loaded["neoplane.config"]
		table.insert(config.steps, { name = "read", source = "input.txt", auto = {}, command = "read" })
		write("input.txt")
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
		package.loaded["neoplane.terms.artifacts.tasks"].get = function()
			return { task() }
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

T["auto mode picks the variant named after the default agent, else the first"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.agents = { { name = "other" }, { name = "second" } }
		config.steps = {
			{ name = "a", source = "task.md", variants = { "first", "second" }, command = { cmd = "a {variant}" } },
		}
		config.task_commands = {}
		package.loaded["neoplane.terms.artifacts.tasks"].get = function()
			return { task() }
		end
		write("task.md")
		local auto = require("neoplane.terms.artifacts.auto")
		local function choose(agent)
			vim.ui.select = function(_, _, callback)
				callback(agent)
			end
			require("neoplane.agent_selection").select()
		end
		for _, case in ipairs({ { agent = "second", variant = "second" }, { agent = "other", variant = "first" } }) do
			write("task.md")
			choose(case.agent)
			assert(auto.upcoming()[1].variant == case.variant, case.agent)
			auto.trigger_next()
			assert(last_definition.cmd == "a " .. case.variant, last_definition.cmd)
			require("neoplane.terms.artifacts.active").remove(last_definition.task_path, terminals[last_definition.name])
		end
	]])
end

T["upcoming shares writable checks per project and refreshes them on the next pass"] = function()
	child.lua([[
		package.loaded["neoplane.config"].steps = {
			{ name = "write", fork = "fork", source = "task.md", command = { cmd = "write" } },
		}
		local first, second = task(), make_task("scope/other")
		package.loaded["neoplane.terms.artifacts.tasks"].get = function()
			return { first, second }
		end
		local main = vim.fs.joinpath(projects, "sample", "main")
		vim.fn.system({ "git", "init", "-b", "main", main })
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local original = queue.blocks_writable
		local calls = 0
		queue.blocks_writable = function(project)
			calls = calls + 1
			return original(project)
		end
		local auto = require("neoplane.terms.artifacts.auto")
		assert(#auto.upcoming() == 2)
		assert(calls == 1, calls)
		vim.fn.writefile({ "hash" }, vim.fs.joinpath(second.cwd, "mergeable.txt"))
		assert(#auto.upcoming() == 0)
		assert(calls == 2, calls)
		vim.fn.delete(vim.fs.joinpath(second.cwd, "mergeable.txt"))
		assert(#auto.upcoming() == 2)
		assert(calls == 3, calls)
	]])
end

T["upcoming searches each task once, ranks only those with a step, reads Git once per checkout and sees later changes"] = function()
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
		package.loaded["neoplane.terms.artifacts.tasks"].get = function()
			return { task() }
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
		local function upcoming(expected)
			searched, calls = {}, {}
			vim.fn.system, vim.fn.systemlist = counted(system), counted(systemlist)
			local result = require("neoplane.terms.artifacts.auto").upcoming()
			vim.fn.system, vim.fn.systemlist = system, systemlist
			assert(vim.deep_equal(searched, expected), vim.inspect(searched))
			return vim.tbl_map(function(item)
				return { step = item.step.name, checkouts = item.checkouts, cwd = item.cwd or false }
			end, result)
		end
		local reads = { ["branch main"] = 1, ["config main"] = 1, ["branch other"] = 1, ["config other"] = 1 }
		local result = upcoming({ "a", "b", "c" })
		assert(vim.deep_equal(result, {}), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		system({ "git", "-C", main, "symbolic-ref", "HEAD", "refs/heads/main" })
		result = upcoming({ "a", "b", "c", "c" })
		assert(vim.deep_equal(result, { { step = "c", checkouts = { other }, cwd = other } }), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		system({ "git", "-C", main, "symbolic-ref", "HEAD", "refs/heads/topic" })
		paths.link(main, folder, source)
		result = upcoming({ "a", "b", "c", "c" })
		assert(vim.deep_equal(result, { { step = "c", checkouts = { main, other }, cwd = false } }), vim.inspect(result))
		assert(vim.deep_equal(calls, reads), vim.inspect(calls))
		vim.fn.delete(vim.fs.joinpath(projects, "sample"), "rf")
		result = upcoming({ "a", "b", "c", "c" })
		assert(vim.deep_equal(result, { { step = "c", checkouts = {}, cwd = main } }), vim.inspect(result))
		assert(vim.deep_equal(calls, { ["branch main"] = 1 }), vim.inspect(calls))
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

T["the initial presence check reads the merge queue only for ready writable steps"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {
			{ name = "write", fork = "fork", source = "task.md", auto = { "go.txt" }, command = { cmd = "write" } },
			{ name = "read", source = "task.md", auto = {}, command = { cmd = "read" } },
		}
		local indexed = { task(), make_task("scope/second"), make_task("scope/third") }
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local blocks_writable = queue.blocks_writable
		local checks = 0
		queue.blocks_writable = function(project)
			checks = checks + 1
			return blocks_writable(project)
		end
		start_indexed_tasks(indexed)
		wait_for_startup("to dispatch all indexed steps", function() return #started == #indexed end)
		assert(checks == 0, "unexpected project merge scans: " .. checks)
	]])
end

for _, guard in ipairs({ "auto lock", "merge queue" }) do
	T["startup handles editor events during a Git read and rechecks the " .. guard .. " before dispatch"] = function()
		child.lua(
			[[
			local guard = ...
			local config = package.loaded["neoplane.config"]
			config.steps = {}
			config.task_commands = {
				{ name = "read", fork = guard == "merge queue" and "fork" or nil, source = "task.md", auto = {}, command = { cmd = "read" } },
			}
			local main = vim.fs.joinpath(projects, "sample", "main")
			vim.fn.system({ "git", "init", "-b", "main", main })
			local indexed = { task() }
			local system = vim.system
			local release
			local wait_for_advance = watch_startup_advance()
			vim.system = function(command, options, done)
				assert(type(done) == "function")
				return system(command, options, function(result)
					if not release and command[4] == "branch" then
						release = function() done(result) end
					else
						done(result)
					end
				end)
			end
			local auto = start_indexed_tasks(indexed)
			assert(vim.wait(3000, function() return release ~= nil end), vim.inspect(notifications))
			local edited
			vim.schedule(function()
				vim.api.nvim_set_current_line("editor responded")
				edited = vim.api.nvim_get_current_line()
			end)
			assert(vim.wait(3000, function() return edited ~= nil end))
			assert(edited == "editor responded" and #started == 0)
			local new_marker
			if guard == "merge queue" then
				-- Publish no new index: the launch guard must see this marker on disk.
				new_marker = vim.fs.joinpath(make_task("queued").cwd, "mergeable.txt")
				vim.fn.writefile({ "hash" }, new_marker)
			else
				vim.fn.writefile({ tostring(vim.uv.os_getppid()) }, lock)
			end
			release()
			wait_for_advance()
			assert(#started == 0 and #notifications == 0, vim.inspect({ started, notifications }))
			vim.fn.delete(new_marker or lock)
			vim.system = system
			auto.check(indexed)
			assert(#started == 1, vim.inspect({ started, notifications }))
		]],
			{ guard }
		)
	end
end

T["startup probes the auto lock asynchronously and rechecks it before acquisition"] = function()
	child.lua([[
		local open = vim.uv.fs_open
		local probe
		vim.uv.fs_open = function(path, flags, mode, callback)
			if path == lock and not probe then
				assert(type(callback) == "function", "initial lease read was synchronous")
				probe = function() callback("ENOENT", nil) end
				return
			end
			return open(path, flags, mode, callback)
		end
		local wait_for_advance = watch_startup_advance()
		start_indexed_tasks({ task() })
		assert(vim.wait(3000, function() return probe ~= nil end), vim.inspect(notifications))
		local other = tostring(vim.uv.os_getppid())
		vim.fn.mkdir(vim.fs.dirname(lock), "p")
		vim.fn.writefile({ other }, lock)
		probe()
		wait_for_advance()
		assert(#started == 0 and #notifications == 0, vim.inspect({ started, notifications }))
		assert(vim.fn.readfile(lock)[1] == other)
	]])
end

for _, when in ipairs({ "definition build", "first dispatch" }) do
	T["startup defers writable variants when a merge marker appears during " .. when] = function()
		child.lua(
			[[
			local when = ...
			local marker = vim.fs.joinpath(make_task("queued").cwd, "mergeable.txt")
			local config = package.loaded["neoplane.config"]
			config.steps = {}
			config.task_commands = {{
				name = "write", fork = "fork", source = "task.md", auto = {}, variants = { "first", "second" },
				command = function(vars)
					if when == "definition build" and vars.variant == "second" then
						vim.fn.writefile({ "hash" }, marker)
					end
					return "write " .. vars.variant
				end,
			}}
			local commands = require("neoplane.terms.artifacts.commands")
			local run = commands.run
			commands.run = function(definition)
				if when == "first dispatch" and definition.cmd == "write first" then
					vim.fn.writefile({ "hash" }, marker)
				end
				return run(definition)
			end
			local wait_for_advance = watch_startup_advance()
			local indexed = { task() } -- the queued task is intentionally not in this snapshot
			local auto = start_indexed_tasks(indexed)
			wait_for_advance()
			assert(#started == (when == "definition build" and 0 or 1), vim.inspect({ started, notifications }))
			assert(vim.fn.delete(marker) == 0)
			when = nil
			auto.check(indexed)
			assert(vim.deep_equal(started, { name("write:first"), name("write:second") }), vim.inspect(started))
		]],
			{ when }
		)
	end
end

T["startup rechecks a merge marker published after the worker scan but before dispatch"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {{ name = "write", fork = "fork", source = "task.md", auto = {}, command = "write" }}
		local queued = make_task("scope/queued")
		local paths = require("neoplane.terms.artifacts.paths")
		local worktree = paths.checkout(queued.project, paths.source(queued.path).branch)
		vim.fn.mkdir(worktree, "p")
		local hash = string.rep("a", 40)
		require("neoplane.git").head = function(cwd)
			assert(cwd == worktree)
			return hash
		end
		vim.ui.input = function(_, callback) callback("y") end
		local prompt = require("neoplane.helpers.prompt")
		local commands = require("neoplane.terms.artifacts.commands")
		local for_file = commands.for_file
		local built, published
		commands.for_file = function(opts)
			local definitions = for_file(opts)
			built = #definitions > 0
			return definitions
		end
		local discovery = require("neoplane.helpers.discovery")
		local walk = discovery.walk
		local final_scans = 0
		discovery.walk = function(scan, root, recursive)
			local blocked = walk(scan, root, recursive)
			if built and recursive then
				final_scans = final_scans + 1
				if not published then
					assert(not blocked)
					discovery.on_main(prompt.mark_mergeable, queued)
					published = true -- no new task snapshot or index refresh has been delivered
				end
			end
			return blocked
		end
		local wait_for_advance = watch_startup_advance()
		local indexed = { task() }
		local auto = start_indexed_tasks(indexed)
		wait_for_advance()
		local marker = vim.fs.joinpath(queued.cwd, "mergeable.txt")
		assert(published and vim.fn.readfile(marker)[1] == hash)
		assert(#started == 0, vim.inspect(started))
		assert(final_scans == 2, "expected an invalidated scan and a recheck, got " .. final_scans)
		assert(vim.fn.delete(marker) == 0)
		auto.check(indexed)
		assert(vim.deep_equal(started, { name("write") }), vim.inspect(started))
	]])
end

T["a superseded not-ready startup snapshot still rearms a presence trigger"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {{ name = "read", source = "task.md", target = "done.txt", auto = {}, command = "read" }}
		local commands = require("neoplane.terms.artifacts.commands")
		local run = commands.run
		local wait_for_advance = watch_startup_advance()
		local auto, publish = start_indexed_tasks({ task() })
		commands.run = function(definition)
			run(definition)
			if #started == 1 then
				write("done.txt")
				publish({ task() })
				assert(vim.fn.delete(vim.fs.joinpath(folder, "done.txt")) == 0)
				publish({ task() })
			end
		end
		wait_for_advance()
		assert(vim.deep_equal(started, { name("read"), name("read") }), vim.inspect(started))
		auto.check({ task() })
		assert(#started == 2, vim.inspect(started))
	]])
end

T["a superseded missing lifecycle source at startup still rearms its presence trigger"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {{ name = "read", source = "input.txt", auto = {}, command = "read" }}
		config.task_commands = {}
		write("input.txt")
		local commands = require("neoplane.terms.artifacts.commands")
		local run = commands.run
		local wait_for_advance = watch_startup_advance()
		local auto, publish = start_indexed_tasks({ task() })
		commands.run = function(definition)
			run(definition)
			if #started == 1 then
				assert(vim.fn.delete(vim.fs.joinpath(folder, "input.txt")) == 0)
				publish({ task() })
				write("input.txt")
				publish({ task() })
			end
		end
		wait_for_advance()
		assert(vim.deep_equal(started, { name("read"), name("read") }), vim.inspect(started))
		auto.check({ task() })
		assert(#started == 2, vim.inspect(started))
	]])
end

for _, pass in ipairs({ "startup", "ordinary" }) do
	T[pass .. " presence cannot dispatch or overwrite tracking after a newer check during Markdown approval"] = function()
		child.lua(
			[[
		local pass = ...
		local config = package.loaded["neoplane.config"]
		config.steps = {{ name = "read", source = { "input.txt", "later.md" }, auto = {}, command = "read" }}
		config.task_commands = {}
		local auto = require("neoplane.terms.artifacts.auto")
		write("input.txt")
		auto.check({ task() })
		assert(#started == 1, vim.inspect(started))
		local other = make_task("scope/other")
		vim.fn.writefile({ "other input" }, vim.fs.joinpath(other.cwd, "input.txt"))
		vim.fn.writefile({ "---", "approved: true", "---" }, vim.fs.joinpath(folder, "later.md"))
		-- Isolate the two checks under test from slot-release subscriptions.
		require("neoplane.terms.artifacts.active").subscribe_auto_steps = function() end
		local yaml = require("neoplane.yaml")
		local read_lines = yaml.read_lines
		local parsed
		yaml.read_lines = function(lines)
			yaml.read_lines = read_lines
			local checked = false
			vim.schedule(function()
				auto.check({ other })
				checked = true
			end)
			assert(vim.wait(3000, function() return checked end))
			parsed = true
			return read_lines(lines)
		end
		if pass == "startup" then
			start_indexed_tasks({ task() })
			wait_for_startup("reentrant approval", function() return parsed end)
		else
			auto.check({ task() })
			assert(parsed)
		end
		local stale_dispatches = #started - 2
		auto.check({ other })
		assert(stale_dispatches == 0 and #started == 2 and last_definition.step_source == vim.fs.joinpath(other.cwd, "input.txt"),
			vim.inspect({ stale_dispatches = stale_dispatches, started = started }))
	]],
			{ pass }
		)
	end
end

T["a new startup snapshot continues pending variants without replaying a dispatched variant"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.max_parallel_auto_steps = 1
		local built = {}
		config.task_commands = {{
			name = "read", source = "task.md", auto = {}, variants = { "first", "second" },
			command = function(vars)
				table.insert(built, vars.variant)
				return "read " .. vars.variant
			end,
		}}
		local commands = require("neoplane.terms.artifacts.commands")
		local run = commands.run
		local wait_for_advance = watch_startup_advance()
		local _, publish = start_indexed_tasks({ task() })
		commands.run = function(definition)
			run(definition)
			if definition.cmd == "read first" then
				publish({ task() })
			end
		end
		wait_for_advance()
		assert(vim.deep_equal(started, { name("read:first"), name("read:second") }), vim.inspect(started))
		assert(vim.deep_equal(built, { "first", "second", "second" }), vim.inspect(built))
	]])
end

for _, branch in ipairs({ "present", "unused", "missing" }) do
	T["startup resolves function template source_branch asynchronously: " .. branch] = function()
		child.lua(
			[[
			local branch_case = ...
			local config = package.loaded["neoplane.config"]
			local main = vim.fs.joinpath(projects, "sample", "main")
			local other = vim.fs.joinpath(projects, "sample", "other")
			local function git(...)
				local output = vim.fn.system({ "git", ... })
				assert(vim.v.shell_error == 0, output)
			end
			git("init", "-b", "main", main)
			git("-C", main, "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "base")
			git("init", "-b", "other", other)
			if branch_case == "present" then
				git("-C", other, "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "base")
				git("-C", other, "branch", "stable")
			end
			local item = task()
			require("neoplane.terms.artifacts.paths").link(other, item.cwd, item.path)
			local fake_git = package.loaded["neoplane.git"]
			package.loaded["neoplane.git"] = nil
			fake_git.default_branch_ref = require("neoplane.git").default_branch_ref
			package.loaded["neoplane.git"] = fake_git
			config.default_branches = { "main", "stable" }
			config.steps = {}
			local applied = false
			config.task_commands = {{
				name = "read", source = "task.md", auto = {},
				command = function(vars)
					assert(not require("neoplane.helpers.discovery").is_async() and not vim.in_fast_event())
					vim.api.nvim_set_current_line("template ran")
					applied = true
					return branch_case == "unused" and "unused" or "read " .. vars.source_branch
				end,
			}}
			local system = vim.system
			local release, probe_cwd
			vim.system = function(command, options, done)
				if command[4] == "show-ref" then
					assert(type(done) == "function", "source_branch lookup was synchronous")
					probe_cwd = command[3]
				else
					return system(command, options, done)
				end
				return system(command, options, function(result)
					if not release and command[4] == "show-ref" then
						release = function() done(result) end
					else
						done(result)
					end
				end)
			end
			local wait_for_advance = watch_startup_advance()
			start_indexed_tasks({ item })
			assert(vim.wait(3000, function() return release ~= nil end), vim.inspect(notifications))
			local responsive
			vim.schedule(function() responsive = true end)
			assert(vim.wait(3000, function() return responsive end) and not applied)
			release()
			wait_for_advance()
			assert(applied and probe_cwd == other, vim.inspect({ applied, probe_cwd, notifications }))
			if branch_case == "missing" then
				assert(#started == 0 and #notifications == 1, vim.inspect({ started, notifications }))
				assert(notifications[1].message:find("Cannot determine default branch", 1, true), vim.inspect(notifications))
			else
				assert(#started == 1 and #notifications == 0, vim.inspect({ started, notifications }))
				assert(last_definition.cmd == (branch_case == "present" and "read stable" or "unused"), last_definition.cmd)
			end
		]],
			{ branch }
		)
	end
end

for _, later in ipairs({ "expansion", "on_success", "read in template", "read in template then on_success", "manual" }) do
	local test_name = later == "manual" and "explicit checks read source_branch live inside a command function"
		or "startup scopes the speculative source_branch read to the template: " .. later
	T[test_name] = function()
		child.lua(
			[[
			local later = ...
			local read_in_template = vim.startswith(later, "read in template") or later == "manual"
			local expands = later == "expansion" or later == "read in template" or later == "manual"
			local config = package.loaded["neoplane.config"]
			config.steps = {}
			local branch, used, finished = "before-template"
			local reads = {}
			require("neoplane.git").default_branch_ref = function(cwd)
				assert(cwd == vim.fs.joinpath(projects, "sample", "main"))
				table.insert(reads, { branch, require("neoplane.helpers.discovery").is_async() })
				return branch
			end
			config.task_commands = {{
				name = "read", source = "task.md", auto = {},
				command = function(vars)
					branch = "after-template"
					if read_in_template then used = vars.source_branch end
					return expands and "read {source_branch}" or "read"
				end,
				on_success = function(vars) finished = vars.source_branch end,
			}}
			if later == "manual" then
				require("neoplane.terms.artifacts.auto").check({ task() })
			else
				local wait_for_advance = watch_startup_advance()
				start_indexed_tasks({ task() })
				wait_for_advance()
			end
			assert(last_definition, vim.inspect(notifications))
			branch = "at-success"
			last_definition.on_success()
			local expected = {
				expansion = { "read after-template", "after-template", { { "before-template", true }, { "after-template", true } } },
				on_success = { "read", "at-success", { { "before-template", true }, { "at-success", false } } },
				["read in template"] = { "read after-template", "after-template", { { "before-template", true }, { "after-template", true } } },
				["read in template then on_success"] = { "read", "before-template", { { "before-template", true } } },
				manual = { "read after-template", "after-template", { { "after-template", false }, { "after-template", false } } },
			}
			local actual = { last_definition.cmd, finished, reads }
			assert(vim.deep_equal(actual, expected[later]), vim.inspect(actual))
			assert(not read_in_template or used == (later == "manual" and "after-template" or "before-template"))
		]],
			{ later }
		)
	end
end

T["a local link written by a pending callback rebuilds only undispatched startup variants"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		local built = {}
		config.task_commands = {{
			name = "write", fork = "fork", source = "task.md", auto = {}, variants = { "first", "second" },
			command = function(vars)
				table.insert(built, vars.variant)
				return "write " .. vars.variant .. " {branch}"
			end,
		}}
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local item = task()
		local dispatched = {}
		require("neoplane.terms.artifacts.commands").run = function(definition)
			table.insert(dispatched, definition.cmd)
		end
		local new_work = vim.uv.new_work
		local release
		vim.uv.new_work = function(work, after)
			return new_work(work, function(...)
				if #dispatched == 1 and not release then
					local values = table.pack(...)
					release = function() after(unpack(values, 1, values.n)) end
				else
					after(...)
				end
			end)
		end
		local wait_for_advance = watch_startup_advance()
		start_indexed_tasks({ item })
		assert(vim.wait(3000, function() return release ~= nil end), vim.inspect(notifications))
		assert(vim.deep_equal(built, { "first", "second" }), vim.inspect(built))
		local linked
		vim.schedule(function()
			require("neoplane.terms.artifacts.paths").link(other, item.cwd, item.path)
			linked = true
		end)
		assert(vim.wait(3000, function() return linked end))
		release()
		wait_for_advance()
		assert(vim.deep_equal(dispatched, { "write first main", "write second other" }), vim.inspect(dispatched))
		assert(vim.deep_equal(built, { "first", "second", "second" }), vim.inspect(built))
	]])
end

for _, case in ipairs({
	{ "valid preparation" },
	{ "failed preparation" },
	{ "between variants" },
	{ "between variants", " through a subdirectory" },
	{ "between variants", " through a symlink" },
	{ "between variants", " after relocating the Git directory" },
}) do
	local scenario, modifier = unpack(case)
	T["startup revalidates a branch switch followed by a link during " .. scenario .. (modifier or "")] = function()
		child.lua(
			[[
			local scenario, modifier = ...
			local config = package.loaded["neoplane.config"]
			config.steps = {}
			local paths = require("neoplane.terms.artifacts.paths")
			local item = task()
			local function git(checkout, ...)
				local output = vim.fn.system({ "git", "-C", checkout, ... })
				assert(vim.v.shell_error == 0, output)
			end
			local main = vim.fs.joinpath(projects, "sample", "main")
			local other = vim.fs.joinpath(projects, "sample", "other")
			vim.fn.mkdir(other, "p")
			git(main, "init", "-b", "main")
			git(other, "init", "-b", "other")
			local checkout = scenario == "valid preparation" and other or main
			local link_cwd = checkout
			local relocate = modifier == " after relocating the Git directory"
			local git_dir = vim.fs.joinpath(vim.fs.dirname(projects), "relocated.git")
			if modifier == " through a subdirectory" then
				link_cwd = vim.fs.joinpath(checkout, "src")
				vim.fn.mkdir(link_cwd, "p")
			elseif modifier == " through a symlink" then
				link_cwd = vim.fs.joinpath(projects, "sample", "alias")
				assert(vim.uv.fs_symlink(checkout, link_cwd))
			elseif relocate then
				-- The former identity cache needed a prior write to record the original Git directory.
				local unrelated = make_task("scope/unrelated")
				paths.link(other, unrelated.cwd, unrelated.path)
			end
			local function switch_and_link()
				if relocate then
					git(checkout, "init", "--separate-git-dir", git_dir)
				end
				git(checkout, "symbolic-ref", "HEAD", "refs/heads/switched")
				paths.link(link_cwd, item.cwd, item.path)
			end
			local discovery = require("neoplane.helpers.discovery")
			local system = vim.fn.system
			vim.fn.system = function(...)
				assert(not discovery.is_async(), "startup Git read must not block discovery")
				return system(...)
			end
			local realpath = vim.uv.fs_realpath
			vim.uv.fs_realpath = function(path, done)
				assert(not discovery.is_async() or type(done) == "function", "startup realpath must not block discovery")
				return realpath(path, done)
			end
			local built, dispatched = {}, {}
			config.task_commands = {{
				name = "read", source = "task.md", auto = {}, variants = { "first", "second" },
				command = function(vars)
					table.insert(built, vars.variant)
					if #built == 1 and scenario ~= "between variants" then
						switch_and_link()
						if scenario == "failed preparation" then error("stale branch") end
					end
					return "read " .. vars.variant .. " {branch}"
				end,
			}}
			require("neoplane.terms.artifacts.commands").run = function(definition)
				table.insert(dispatched, definition.cmd)
				if #dispatched == 1 and scenario == "between variants" then switch_and_link() end
			end
			local wait_for_advance = watch_startup_advance()
			start_indexed_tasks({ item })
			wait_for_advance()
			local expected = {
				["valid preparation"] = { { "first", "second", "first", "second" }, { "read first switched", "read second switched" } },
				["failed preparation"] = { { "first", "first", "second" }, { "read first switched", "read second switched" } },
				["between variants"] = { { "first", "second", "second" }, { "read first main", "read second switched" } },
			}
			assert(vim.deep_equal({ built, dispatched }, expected[scenario]) and #notifications == 0,
				vim.inspect({ built, dispatched, notifications }))
		]],
			{ scenario, modifier }
		)
	end
end

T["startup starts a forked terminal and writes its link without resolving a worktree identity"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.commands = {}
		config.middlewares = {}
		config.on_status = function() end
		config.task_commands = {{ name = "write", fork = "fork", source = "task.md", auto = {}, command = "echo write" }}
		local item = task()
		local paths = require("neoplane.terms.artifacts.paths")
		local checkout = paths.checkout(item.project, branch)
		vim.fn.mkdir(checkout, "p")
		local output = vim.fn.system({ "git", "-C", checkout, "init", "-b", branch })
		assert(vim.v.shell_error == 0, output)
		package.loaded["neoplane.terms"] = nil
		local spawned
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts)
				spawned = opts
				return { focus = function() error("unexpected focus of hidden startup term") end }
			end,
		}
		local system, realpath = vim.fn.system, vim.uv.fs_realpath
		local identity_reads, writes = {}, 0
		vim.fn.system = function(command, ...)
			if type(command) == "table" then
				if vim.tbl_contains(command, "--absolute-git-dir") then
					table.insert(identity_reads, command)
				elseif vim.tbl_contains(command, "--add") then
					writes = writes + 1
				end
			end
			return system(command, ...)
		end
		vim.uv.fs_realpath = function(path, done)
			if not done and path == vim.fs.joinpath(checkout, ".git") then
				table.insert(identity_reads, path)
			end
			return realpath(path, done)
		end
		local wait_for_advance = watch_startup_advance()
		start_indexed_tasks({ item })
		wait_for_advance()
		assert(spawned and spawned.cwd == checkout and spawned.cmd == "echo write", vim.inspect({ spawned, notifications }))
		assert(writes == 1 and #notifications == 0, vim.inspect({ writes, notifications }))
		assert(vim.deep_equal(paths.link_values(checkout, branch), { item.path }))
		assert(#identity_reads == 0, vim.inspect(identity_reads))
	]])
end

T["startup revalidates only changed checkout links and does not rebuild for unrelated writes"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		local built = 0
		local item, unrelated = task(), make_task("scope/unrelated")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		local function git(...)
			local output = vim.fn.system({ "git", "-C", main, ... })
			assert(vim.v.shell_error == 0, output)
		end
		git("init", "-b", "main")
		git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial")
		git("worktree", "add", "-b", "other", other)
		local paths = require("neoplane.terms.artifacts.paths")
		config.task_commands = {{ name = "read", source = "task.md", auto = {}, command = function()
			built = built + 1
			local output = vim.fn.system({ "git", "-C", other, "symbolic-ref", "HEAD", "refs/heads/switched" })
			assert(vim.v.shell_error == 0, output)
			paths.link(other, unrelated.cwd, unrelated.path)
			return "read {branch}"
		end }}
		local system = vim.system
		local reads = { config = {}, branch = {} }
		vim.system = function(command, options, done)
			local subcommand = command[4]
			local counts = reads[subcommand]
			if counts then
				local checkout = vim.fs.basename(command[3])
				counts[checkout] = (counts[checkout] or 0) + 1
			end
			return system(command, options, done)
		end
		local wait_for_advance = watch_startup_advance()
		start_indexed_tasks({ item })
		wait_for_advance()
		assert(built == 1 and last_definition.cmd == "read main", vim.inspect({ built, started, notifications }))
		assert(vim.deep_equal(reads.config, { main = 1, other = 2 }), vim.inspect(reads))
		assert(vim.deep_equal(reads.branch, { main = 3, other = 2 }), vim.inspect(reads))
	]])
end

for _, related in ipairs({ true, false }) do
	T[related and "startup retries a stale build error without consuming the trigger" or "startup reports a build error after an unrelated link write"] = function()
		child.lua(
			[[
			local related = ...
			local config = package.loaded["neoplane.config"]
			config.steps = {}
			local item = task()
			local linked = related and item or make_task("scope/unrelated")
			local main = vim.fs.joinpath(projects, "sample", "main")
			local other = vim.fs.joinpath(projects, "sample", "other")
			vim.fn.system({ "git", "init", "-b", "main", main })
			vim.fn.system({ "git", "init", "-b", "other", other })
			local paths = require("neoplane.terms.artifacts.paths")
			local built = 0
			config.task_commands = {{ name = "read", source = "task.md", auto = {}, command = function()
				built = built + 1
				if built == 1 then
					paths.link(other, linked.cwd, linked.path)
					error("checkout build error")
				end
				return "read {branch}"
			end }}
			local wait_for_advance = watch_startup_advance()
			start_indexed_tasks({ item })
			wait_for_advance()
			if related then
				assert(built == 2 and #started == 1 and #notifications == 0, vim.inspect({ built, started, notifications }))
				assert(last_definition.cmd == "read other", last_definition.cmd)
			else
				assert(built == 1 and #started == 0 and #notifications == 1, vim.inspect({ built, started, notifications }))
				assert(notifications[1].message:find("checkout build error", 1, true), vim.inspect(notifications))
			end
		]],
			{ related }
		)
	end
end

T["startup bounds checkout rebuilds and leaves pending variants for a later check"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		local item, unrelated = task(), make_task("scope/unrelated")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local feature = vim.fs.joinpath(projects, "sample", branch)
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", branch, feature })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local paths = require("neoplane.terms.artifacts.paths")
		local built, dispatched = {}, {}
		config.task_commands = {{ name = "read", source = "task.md", auto = {}, variants = { "first", "second" }, command = function(vars)
			table.insert(built, vars.variant)
			if #built == 3 then paths.link(other, item.cwd, item.path) end
			return "read " .. vars.variant .. " {branch}"
		end }}
		require("neoplane.terms.artifacts.commands").run = function(definition)
			table.insert(dispatched, definition.cmd)
			if #dispatched == 1 then paths.link(feature, unrelated.cwd, unrelated.path) end
		end
		local wait_for_advance = watch_startup_advance()
		local auto = start_indexed_tasks({ item })
		wait_for_advance()
		assert(vim.deep_equal(built, { "first", "second", "second" }), vim.inspect(built))
		assert(vim.deep_equal(dispatched, { "read first " .. branch }), vim.inspect(dispatched))
		assert(#notifications == 0, vim.inspect(notifications))
		auto.check({ item })
		assert(vim.deep_equal(dispatched, { "read first " .. branch, "read second other" }), vim.inspect(dispatched))
	]])
end

T["explicit presence checks dispatch already built variants without replaying their templates"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		local item = task()
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local paths = require("neoplane.terms.artifacts.paths")
		local built, dispatched = {}, {}
		config.task_commands = {{ name = "read", source = "task.md", auto = {}, variants = { "first", "second" }, command = function(vars)
			table.insert(built, vars.variant)
			return "read " .. vars.variant .. " {branch}"
		end }}
		require("neoplane.terms.artifacts.commands").run = function(definition)
			table.insert(dispatched, definition.cmd)
			if #dispatched == 1 then paths.link(other, item.cwd, item.path) end
		end
		require("neoplane.terms.artifacts.auto").check({ item })
		assert(vim.deep_equal(built, { "first", "second" }), vim.inspect(built))
		assert(vim.deep_equal(dispatched, { "read first main", "read second main" }), vim.inspect(dispatched))
	]])
end

T["a deferred writable template cannot leave stale checkout links for a read-only trigger"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		local first, second = make_task("scope/first"), make_task("scope/second")
		local marker = vim.fs.joinpath(make_task("scope/queued").cwd, "mergeable.txt")
		local function ready(item, trigger)
			vim.fn.writefile({}, vim.fs.joinpath(item.cwd, trigger))
			item.present[trigger] = true
		end
		ready(first, "write.txt")
		ready(second, "read.txt")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local paths = require("neoplane.terms.artifacts.paths")
		config.task_commands = {
			{ name = "write", fork = "fork", source = "task.md", auto = { "write.txt" }, command = function()
				paths.link(other, second.cwd, second.path)
				vim.fn.writefile({ "hash" }, marker)
				return "write"
			end },
			{ name = "read", source = "task.md", auto = { "read.txt" }, command = "read {branch}" },
		}
		local wait_for_advance = watch_startup_advance()
		start_indexed_tasks({ first, second })
		wait_for_advance()
		assert(#started == 1 and last_definition.task_path == second.path, vim.inspect({ started, notifications }))
		assert(last_definition.cmd == "read other", last_definition.cmd)
	]])
end

T["startup inspects dirty merge worktrees without waiting on the editor or starting a merge"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.task_commands, config.steps = {}, {}
		package.loaded["neoplane.git"] = nil
		local main = vim.fs.joinpath(projects, "sample", "main")
		local topic = vim.fs.joinpath(projects, "sample", branch)
		local function git(...)
			local output = vim.fn.system({ "git", "-C", main, ... })
			assert(vim.v.shell_error == 0, output)
			return vim.trim(output)
		end
		git("init", "-b", "main")
		git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial")
		git("worktree", "add", "-b", branch, topic)
		vim.fn.writefile({ git("rev-parse", "HEAD") }, vim.fs.joinpath(folder, "mergeable.txt"))
		vim.fn.writefile({ "dirty" }, vim.fs.joinpath(main, "untracked.txt"))
		vim.fn.mkdir(vim.fs.dirname(lock), "p")
		vim.fn.writefile({ tostring(vim.uv.os_getpid()) }, lock)
		local item = task()
		local indexed = { item }
		local system = vim.system
		local release
		vim.system = function(command, options, done)
			return system(command, options, function(result)
				if not release and command[4] == "status" then
					release = function() done(result) end
				else
					done(result)
				end
			end)
		end
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local auto = start_indexed_tasks(indexed)
		assert(vim.wait(3000, function() return release ~= nil end), vim.inspect(notifications))
		local ran
		vim.schedule(function() ran = true end)
		assert(vim.wait(3000, function() return ran end))
		assert(queue.state(item).reason == nil)
		release()
		assert(vim.wait(3000, function() return queue.state(item).reason ~= nil end), vim.inspect(notifications))
		local state = queue.state(item)
		assert(state.state == "waiting" and state.reason == "held: dirty " .. main, vim.inspect(state))
		assert(auto.mode() == "off" and #started == 0 and #notifications == 0, vim.inspect(notifications))
	]])
end

T["presence checks share checkout reads until a command is dispatched"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {
			{ name = "read", source = "task.md", auto = {}, status = "ready", command = { cmd = "read" } },
		}
		config.tasks.status = { { name = "ready" } }
		local first, second = make_task("scope/first"), make_task("scope/second")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local paths = require("neoplane.terms.artifacts.paths")
		paths.link(other, first.cwd, first.path)
		paths.link(other, second.cwd, second.path)
		require("neoplane.terms.artifacts.tasks").status = function() return "pending" end
		local system = vim.fn.system
		local calls = {}
		vim.fn.system = function(command, ...)
			local key = command[4] .. " " .. vim.fs.basename(command[3])
			calls[key] = (calls[key] or 0) + 1
			return system(command, ...)
		end
		local scandir = vim.uv.fs_scandir
		local scans = 0
		vim.uv.fs_scandir = function(path, ...)
			if path == vim.fs.dirname(main) then scans = scans + 1 end
			return scandir(path, ...)
		end
		require("neoplane.terms.artifacts.auto").check({ first, second })
		assert(#started == 0 and #notifications == 0, vim.inspect({ started, notifications }))
		local expected = { ["branch main"] = 1, ["config main"] = 1, ["branch other"] = 1, ["config other"] = 1 }
		assert(vim.deep_equal(calls, expected), vim.inspect(calls))
		assert(scans == 2, "expected one checkout lookup per source, got " .. scans)
	]])
end

T["a still-ready fired writable trigger does not rescan the merge queue"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {{ name = "write", fork = "fork", source = "task.md", target = "done.txt", auto = {}, command = "write" }}
		local auto = require("neoplane.terms.artifacts.auto")
		auto.check({ task() })
		assert(#started == 1, vim.inspect({ started, notifications }))
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local blocks_writable = queue.blocks_writable
		local checks = 0
		queue.blocks_writable = function(project)
			checks = checks + 1
			return blocks_writable(project)
		end
		auto.check({ task() })
		assert(#started == 1 and checks == 0, vim.inspect({ started, checks }))
		write("done.txt")
		auto.check({ task() })
		assert(vim.fn.delete(vim.fs.joinpath(folder, "done.txt")) == 0)
		vim.fn.writefile({ "hash" }, vim.fs.joinpath(make_task("scope/queued").cwd, "mergeable.txt"))
		auto.check({ task() })
		assert(#started == 1 and checks == 1, vim.inspect({ started, checks }))
	]])
end

T["presence checks see checkout links written by a preceding command"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.steps = {}
		config.task_commands = {
			{ name = "read", source = "task.md", auto = {}, command = { cmd = "read {branch}" } },
		}
		local first, second = make_task("scope/first"), make_task("scope/second")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		vim.fn.system({ "git", "init", "-b", "main", main })
		vim.fn.system({ "git", "init", "-b", "other", other })
		local commands = require("neoplane.terms.artifacts.commands")
		local dispatched = {}
		commands.run = function(definition)
			table.insert(dispatched, { definition.task_path, definition.cmd })
			if definition.task_path == first.path then
				require("neoplane.terms.artifacts.paths").link(other, second.cwd, second.path)
			end
		end
		require("neoplane.terms.artifacts.auto").check({ second, first })
		assert(vim.deep_equal(dispatched, { { first.path, "read main" }, { second.path, "read other" } }), vim.inspect(dispatched))
	]])
end

T["queued merges block writable auto steps across the project until cleared"] = function()
	child.lua([[
		local auto = require("neoplane.terms.artifacts.auto")
		package.loaded["neoplane.config"].steps = {
			{ name = "write", fork = "fork", auto = { "task.md" }, command = { cmd = "write" } },
		}
		local queued = make_task("other")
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
			{ name = "plan", auto = { "task.md" }, command = { cmd = "plan" } },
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
			{ name = "plan", auto = { "task.md" }, command = { cmd = "plan" } },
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
			{ name = "plan", auto = { "task.md" }, command = { cmd = "plan" } },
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
