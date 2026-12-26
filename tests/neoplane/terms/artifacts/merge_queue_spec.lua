local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua(
				[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path]]
			)
		end,
		post_once = child.stop,
	},
})

T["scheduler"] = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([[
				package.loaded["neoplane.config"] = {}
				queue = require("neoplane.terms.artifacts.merge_queue")
				function entry(path, project, branch, target, sec, extra)
					return vim.tbl_extend("force", {
						path = path,
						project = project,
						branch = branch,
						target = target,
						mtime = { sec = sec, nsec = 0 },
					}, extra or {})
				end
				function started(entries, max_parallel, hold)
					local result = queue.schedule(entries, max_parallel or 4, hold or function() end)
					return vim.tbl_map(function(item)
						return item.path
					end, result.start), result.held
				end
			]])
		end,
	},
})

T["scheduler"]["runs one merge per target, oldest mergeable first, path order breaking ties"] = function()
	child.lua([[
		local paths, held = started({
			entry("b", "alpha", "b", "main", 2),
			entry("c", "alpha", "c", "main", 1),
			entry("a", "beta", "a", "main", 3),
			entry("d", "beta", "d", "main", 3),
			entry("e", "beta", "e", "develop", 9),
		})
		assert(vim.deep_equal(paths, { "c", "a", "e" }), vim.inspect(paths))
		assert(vim.tbl_isempty(held))
		paths = started({ entry("b", "alpha", "b", "main", 2), entry("c", "alpha", "c", "main", 1, { status = "running" }) })
		assert(vim.deep_equal(paths, {}), vim.inspect(paths))
	]])
end

T["scheduler"]["caps running merges across targets"] = function()
	child.lua([[
		local entries = {}
		for index = 1, 6 do
			table.insert(entries, entry("t" .. index, "p" .. index, "b", "main", index))
		end
		local paths = started(entries, 4)
		assert(vim.deep_equal(paths, { "t1", "t2", "t3", "t4" }), vim.inspect(paths))
		entries[1].status = "running"
		entries[2].status = "running"
		paths = started(entries, 3)
		assert(vim.deep_equal(paths, { "t3" }), vim.inspect(paths))
	]])
end

T["scheduler"]["held entries take no slot and a dirty target holds only its own entries"] = function()
	child.lua([[
		local entries = {
			entry("a1", "alpha", "a1", "main", 1),
			entry("a2", "alpha", "a2", "main", 2),
			entry("b1", "beta", "b1", "main", 3),
			entry("c1", "gamma", "c1", "main", 4),
			entry("d1", "delta", "d1", "main", 5),
		}
		local asked = {}
		local paths, held = started(entries, 2, function(item)
			table.insert(asked, item.path)
			if item.project == "alpha" then
				return "dirty /alpha/main"
			end
		end)
		assert(vim.deep_equal(paths, { "b1", "c1" }), vim.inspect(paths))
		assert(vim.deep_equal(held, { a1 = "dirty /alpha/main", a2 = "dirty /alpha/main" }), vim.inspect(held))
		assert(vim.deep_equal(asked, { "a1", "a2", "b1", "c1" }), vim.inspect(asked))
		paths, held = started(entries, 4, function(item)
			if item.path == "a1" then
				return "dirty /alpha/a1"
			end
		end)
		assert(vim.deep_equal(paths, { "a2", "b1", "c1", "d1" }), vim.inspect(paths))
		assert(vim.deep_equal(held, { a1 = "dirty /alpha/a1" }), vim.inspect(held))
	]])
end

T["scheduler"]["a task waits while its branch is the target of another entry, skipped or not"] = function()
	child.lua([[
		local child_entry = entry("child", "alpha", "a", "parent", 5)
		local parent = entry("parent", "alpha", "parent", "main", 1)
		local other = entry("other", "beta", "parent", "main", 1)
		local paths = started({ parent, child_entry, other })
		assert(vim.deep_equal(paths, { "other", "child" }), vim.inspect(paths))
		child_entry.status = "running"
		paths = started({ parent, child_entry })
		assert(vim.deep_equal(paths, {}), vim.inspect(paths))
		child_entry.status = "skipped"
		paths = started({ parent, child_entry })
		assert(vim.deep_equal(paths, {}), vim.inspect(paths))
		paths = started({ parent })
		assert(vim.deep_equal(paths, { "parent" }), vim.inspect(paths))
	]])
end

T["scheduler"]["skipped entries and entries without a target never run"] = function()
	child.lua([[
		local paths = started({
			entry("skipped", "alpha", "s", "main", 1, { status = "skipped" }),
			entry("unresolved", "beta", "u", nil, 1),
			entry("next", "alpha", "n", "main", 2),
		})
		assert(vim.deep_equal(paths, { "next" }), vim.inspect(paths))
	]])
end

T["settings default to 4 parallel merges and a 30 s poll, and take configured values"] = function()
	child.lua([[
		local config = {}
		package.loaded["neoplane.config"] = config
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local settings = queue.settings()
		assert(settings.max_parallel == 4 and settings.poll_interval == 30000, vim.inspect(settings))
		assert(settings.cmd == nil and not queue.enabled())
		config.merge = { cmd = "merge", max_parallel = 2, poll_interval = 1000 }
		settings = queue.settings()
		assert(settings.max_parallel == 2 and settings.poll_interval == 1000 and queue.enabled(), vim.inspect(settings))
	]])
end

T["queue"] = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([[
				local root = vim.fn.tempname()
				vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
				lock = vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				notifications = {}
				vim.notify = function(message, level)
					table.insert(notifications, { message = message, level = level })
				end
				started = {}
				package.loaded["neoplane.terms"] = {
					start = function(definition)
						table.insert(started, definition)
					end,
					panel_history = { filter = function() return {} end },
					subscribe = function()
						return function() end
					end,
				}
				dirty = {}
				heads = {}
				vacated = {}
				package.loaded["neoplane.git"] = {
					unsaved_buffers = function()
						return {}
					end,
					vacate_worktree = function(path)
						table.insert(vacated, { path = path, started = #started })
					end,
					head = function(path)
						return heads[path] or hash
					end,
					default_branch_ref = function()
						return "main"
					end,
					worktree = function(cwd, branch)
						local path = vim.fs.joinpath(vim.fs.dirname(cwd), branch)
						return vim.uv.fs_stat(path) and path or nil
					end,
					dirty = function(path)
						return dirty[path] == true
					end,
				}
				successes = {}
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
					tasks = {},
					steps = {},
					merge = {
						cmd = { "merge", "{target_branch}", "{branch}", "{message}", "{cwd}", "{unknown}" },
						poll_interval = 500,
						on_success = function(vars, output)
							table.insert(successes, { vars = vars, output = output })
						end,
					},
				}
				timers = {}
				local original_new_timer = vim.uv.new_timer
				vim.uv.new_timer = function()
					local caller = debug.getinfo(2, "S").source
					if not caller:find("/lua/neoplane/terms/artifacts/merge_queue.lua", 1, true) then
						return original_new_timer()
					end
					local timer = { running = false }
					function timer:start(timeout, interval, callback)
						self.running, self.timeout, self.interval, self.callback = true, timeout, interval, callback
					end
					function timer:stop()
						self.running = false
					end
					function timer:close()
						self.closed = true
					end
					table.insert(timers, timer)
					return timer
				end
				local paths = require("neoplane.terms.artifacts.paths")
				function folder_task(project, name, opts)
					opts = opts or {}
					local cwd = vim.fs.joinpath(artifacts, project, "scope", name)
					vim.fn.mkdir(cwd, "p")
					vim.fn.writefile(opts.task or { "task" }, vim.fs.joinpath(cwd, "task.md"))
					local path = vim.fs.joinpath(cwd, "task.md")
					local branch = paths.source(path).branch
					vim.fn.mkdir(vim.fs.joinpath(projects, project, "main"), "p")
					if opts.worktree ~= false then
						vim.fn.mkdir(vim.fs.joinpath(projects, project, branch), "p")
					end
					return { project = project, cwd = cwd, path = path, branch = branch, parts = { project, "scope", name }, flat = false }
				end
				function indexed(task)
					local present = {}
					for name in vim.fs.dir(task.cwd) do
						present[name] = true
					end
					return vim.tbl_extend("force", task, { present = present })
				end
				function mark(task, name, sec)
					local path = vim.fs.joinpath(task.cwd, name or "mergeable.txt")
					vim.fn.writefile({ hash }, path)
					if sec then
						assert(vim.uv.fs_utime(path, sec, sec))
					end
				end
				index = {}
				local tasks = require("neoplane.terms.artifacts.tasks")
				tasks.get = function()
					return vim.tbl_map(indexed, index)
				end
				auto = require("neoplane.terms.artifacts.auto")
				queue = require("neoplane.terms.artifacts.merge_queue")
				tasks.refresh = function() end
				function select_mode(mode)
					local select = vim.ui.select
					vim.ui.select = function(_, _, callback) callback(mode) end
					auto.auto_trigger_next()
					vim.ui.select = select
				end
				select_mode("merge")
				function check()
					auto.check(tasks.get())
				end
				function output(line)
					return { last_line = function() return line end }
				end
				hash = string.rep("a", 40)
				function errors()
					return vim.tbl_filter(function(item)
						return item.level == vim.log.levels.ERROR
					end, notifications)
				end
			]])
		end,
	},
})

T["queue"]["mergeable starts the merge command without a prompt, and success records the hash"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		vim.fn.writefile({ "Did it." }, vim.fs.joinpath(feature.cwd, "implementation.md"))
		index = { feature }
		check()
		assert(#started == 0 and vim.uv.fs_stat(lock) ~= nil)
		mark(feature)
		check()
		assert(#started == 1, vim.inspect(started))
		local definition = started[1]
		local worktree = vim.fs.joinpath(projects, "sample", feature.branch)
		assert(definition.confirm == nil and definition.hidden and definition.exit_policy == "keep_on_error", vim.inspect(definition))
		assert(definition.cwd == worktree, definition.cwd)
		assert(vim.deep_equal(vacated, { { path = worktree, started = 0 } }), vim.inspect(vacated))
		assert(vim.deep_equal(definition.cmd, {
			"merge", "main", feature.branch, "feat(scope): feature\n\nDid it.", worktree, "{unknown}",
		}), vim.inspect(definition.cmd))
		assert(queue.state(indexed(feature)).state == "running")
		check()
		assert(#started == 1, vim.inspect(started))
		local result = output(hash)
		definition.on_success(result)
		assert(vim.deep_equal(vim.fn.readfile(vim.fs.joinpath(feature.cwd, "merged.txt")), { hash }))
		assert(#successes == 1 and successes[1].output == result, vim.inspect(successes))
		assert(vim.deep_equal(successes[1].vars, {
			target_branch = "main", branch = feature.branch, message = "feat(scope): feature\n\nDid it.", cwd = worktree,
		}), vim.inspect(successes[1].vars))
		assert(queue.state(indexed(feature)) == nil)
		local stale = vim.tbl_extend("force", indexed(feature), { present = { ["task.md"] = true, ["mergeable.txt"] = true } })
		auto.check({ stale })
		assert(#started == 1 and queue.state(stale) == nil, vim.inspect(started))
		vim.wait(50)
		check()
		assert(#started == 1, vim.inspect(started))
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["a merge that ends while a buffer detaches calls on_success and refreshes the queue with the task panel open"] = function()
	child.lua([[
		local config = package.loaded["neoplane.config"]
		config.open_files_do_not_replace_types = {}
		config.task_panel = { width = 30, keybindings = {} }
		config.tasks = { default_mode = "all", status = { { name = "ready" } } }
		local first, second = folder_task("sample", "first"), folder_task("sample", "second")
		for _, task in ipairs({ first, second }) do
			task.status, task.logical_status = "ready", "ready"
		end
		index = { first, second }
		mark(first, nil, 1)
		mark(second, nil, 2)
		require("neoplane.task_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		check()
		assert(#started == 1)
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, {
			on_detach = function()
				started[1].on_success(output(hash))
				assert(#successes == 1)
				vim.wait(50)
			end,
		})
		vim.api.nvim_buf_delete(detaching, { force = true })
		assert(vim.wait(1000, function() return #started == 2 end, 5), vim.inspect(started))
		vim.wait(50)
		local text = table.concat(vim.api.nvim_buf_get_lines(panel, 0, -1, false), "\n")
		assert(not text:find("first  [merge", 1, true) and text:find("second  [merge running]", 1, true), text)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["queue"]["while a buffer detaches"] = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([[
				local stub = package.loaded["neoplane.git"]
				package.loaded["neoplane.git"] = nil
				stub.vacate_worktree = require("neoplane.git").vacate_worktree
				package.loaded["neoplane.git"] = stub
				package.loaded["neoplane.terms"].kill_in_dir = function() end
				function open_file(task)
					local bufnr = vim.fn.bufadd(vim.fs.joinpath(projects, task.project, task.branch, "file.txt"))
					vim.fn.bufload(bufnr)
					return bufnr
				end
				function while_detaching(action)
					local result
					local detaching = vim.api.nvim_create_buf(false, true)
					vim.api.nvim_buf_attach(detaching, false, { on_detach = function() result = action() end })
					vim.api.nvim_buf_delete(detaching, { force = true })
					return result
				end
				function started_paths()
					return vim.tbl_map(function(definition) return definition.task_path end, started)
				end
			]])
		end,
	},
})

T["queue"]["while a buffer detaches"]["a merge waits until that is over and starts once"] = MiniTest.new_set({
	parametrize = { { "auto.wake" }, { "a poll" }, { "the end of another merge" }, { "all of them" } },
})
T["queue"]["while a buffer detaches"]["a merge waits until that is over and starts once"]["after"] = function(source)
	child.lua(
		[[
		local source = ...
		local first, feature, held = folder_task("sample", "first"), folder_task("sample", "feature"), folder_task("other", "held")
		local held_main = vim.fs.joinpath(projects, "other", "main")
		local file, held_file = open_file(feature), open_file(held)
		index = { first, feature, held }
		mark(first, nil, 1)
		mark(held, nil, 3)
		dirty[held_main] = true
		check()
		assert(#started == 1 and timers[1].running)
		mark(feature, nil, 2)
		local triggers = {
			["auto.wake"] = function()
				dirty[held_main] = nil
				auto.wake()
			end,
			["a poll"] = function()
				dirty[held_main] = nil
				timers[1].callback()
			end,
			["the end of another merge"] = function() started[1].on_success(output(hash)) end,
		}
		local due = source == "the end of another merge" and { feature.path } or { held.path }
		if source == "all of them" then due = { feature.path, held.path } end
		local seen = while_detaching(function()
			for _ = 1, 2 do
				for name, trigger in pairs(triggers) do
					if name == source or source == "all of them" then trigger() end
				end
				vim.wait(50)
			end
			local states = vim.tbl_map(function(path)
				return { queue.state({ path = path }).state, require("neoplane.terms.artifacts.active").occupies(path) }
			end, due)
			return { started = #started, states = states, errors = errors() }
		end)
		assert(vim.deep_equal(seen, {
			started = 1,
			states = vim.tbl_map(function() return { "waiting", false } end, due),
			errors = {},
		}), vim.inspect(seen))
		assert(vim.wait(1000, function() return #started > #due end, 5), vim.inspect({ started_paths(), notifications }))
		vim.wait(50)
		assert(vim.deep_equal(started_paths(), vim.list_extend({ first.path }, due)), vim.inspect(started_paths()))
		for _, path in ipairs(due) do
			assert(queue.state({ path = path }).state == "running")
			assert(not vim.api.nvim_buf_is_valid(path == held.path and held_file or file))
		end
		assert(#errors() == 0 and vim.v.errmsg == "", vim.inspect({ notifications, vim.v.errmsg }))
	]],
		{ source }
	)
end

T["queue"]["while a buffer detaches"]["the merge to start is chosen once that is over"] =
	MiniTest.new_set({ parametrize = { { "off" }, { "unmarked" }, { "older" } } })
T["queue"]["while a buffer detaches"]["the merge to start is chosen once that is over"]["with"] = function(change)
	child.lua(
		[[
		local change = ...
		local feature, older = folder_task("sample", "feature"), folder_task("sample", "older")
		local file = open_file(feature)
		index = { feature, older }
		mark(feature, nil, 2)
		local changes = {
			off = function() select_mode("off") end,
			unmarked = function() vim.fn.delete(vim.fs.joinpath(feature.cwd, "mergeable.txt")) end,
			older = function() mark(older, nil, 1) end,
		}
		while_detaching(function()
			auto.wake()
			vim.wait(50)
			changes[change]()
		end)
		vim.wait(100)
		assert(vim.deep_equal(started_paths(), change == "older" and { older.path } or {}), vim.inspect(started_paths()))
		local state = queue.state(indexed(feature))
		assert(change == "unmarked" and state == nil or state.state == "waiting", vim.inspect(state))
		assert(vim.api.nvim_buf_is_valid(file) and #errors() == 0, vim.inspect(notifications))
	]],
		{ change }
	)
end

T["queue"]["a non-hash last line or a failed exit skips until mergeable is touched"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		mark(feature, nil, 1000)
		check()
		started[1].on_success(output("No changes to merge."))
		assert(queue.state(indexed(feature)).state == "skipped")
		assert(vim.uv.fs_stat(vim.fs.joinpath(feature.cwd, "merged.txt")) == nil)
		assert(#errors() == 1 and errors()[1].message:find("not a commit hash", 1, true), vim.inspect(notifications))
		vim.wait(50)
		check()
		assert(#started == 1, vim.inspect(started))
		assert(vim.uv.fs_utime(vim.fs.joinpath(feature.cwd, "mergeable.txt"), 2000, 2000))
		check()
		assert(#started == 2, vim.inspect(started))
		started[2].on_failure(1)
		assert(queue.state(indexed(feature)).state == "skipped")
		assert(#errors() == 2 and errors()[2].message:find("code 1", 1, true), vim.inspect(notifications))
		vim.wait(50)
		check()
		assert(#started == 2 and #successes == 0, vim.inspect(started))
		mark(feature, nil, 3000)
		check()
		assert(#started == 3, vim.inspect(started))
	]])
end

T["queue"]["tasks that cannot merge notify once and are skipped"] = function()
	child.lua([[
		local unforked = folder_task("sample", "unforked", { task = { "---", "fork: false", "---", "task" } })
		local unhashed = folder_task("sample", "unhashed")
		local orphan = folder_task("orphan", "feature")
		vim.fn.delete(vim.fs.joinpath(projects, "orphan", "main"), "d")
		index = { unforked, unhashed, orphan }
		for _, task in ipairs(index) do
			mark(task)
		end
		vim.fn.writefile({ "abc" }, vim.fs.joinpath(unhashed.cwd, "mergeable.txt"))
		check()
		check()
		assert(#started == 0, vim.inspect(started))
		local messages = vim.tbl_map(function(item) return item.message end, errors())
		assert(#messages == 3, vim.inspect(messages))
		assert(messages[1]:find("does not fork", 1, true), messages[1])
		assert(messages[2]:find("does not hold a commit hash: abc", 1, true), messages[2])
		assert(messages[3]:find("no worktree has main checked out", 1, true), messages[3])
		for _, task in ipairs(index) do
			assert(queue.state(indexed(task)).state == "skipped")
		end
	]])
end

T["queue"]["a task whose worktree is missing or at another commit waits quietly for this machine to match"] = function()
	child.lua([[
		local missing = folder_task("sample", "missing", { worktree = false })
		local moved = folder_task("sample", "moved")
		local worktree = vim.fs.joinpath(projects, "sample", moved.branch)
		heads[worktree] = string.rep("b", 40)
		index = { missing, moved }
		mark(missing)
		mark(moved)
		local calls = 0
		queue.subscribe(function() calls = calls + 1 end)
		check()
		check()
		assert(#started == 0 and #notifications == 0, vim.inspect({ started, notifications }))
		assert(calls == 1, calls)
		local state = queue.state(indexed(moved))
		assert(state.state == "waiting" and state.reason:find("is not at " .. hash, 1, true), vim.inspect(state))
		state = queue.state(indexed(missing))
		assert(state.state == "waiting" and state.reason:find("no worktree", 1, true), vim.inspect(state))
		heads[worktree] = nil
		check()
		assert(#started == 1 and started[1].artifact_source == moved.path, vim.inspect(started))
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", missing.branch), "p")
		check()
		assert(#started == 1 and queue.state(indexed(missing)).reason == nil, vim.inspect(started))
	]])
end

T["queue"]["flat tasks are never queued"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		local flat = vim.fs.joinpath(feature.cwd, "flat.task.md")
		vim.fn.writefile({ "flat" }, flat)
		vim.fn.writefile({ "" }, vim.fs.joinpath(feature.cwd, "flat.mergeable.txt"))
		local entry = { project = "sample", cwd = feature.cwd, path = flat, parts = { "sample", "scope", "flat" }, present = { ["task.md"] = true, ["mergeable.txt"] = true }, flat = true }
		auto.check({ entry })
		assert(#started == 0 and #notifications == 0, vim.inspect({ started, notifications }))
		assert(queue.state(entry) == nil)
		mark(feature)
		auto.check({ entry, indexed(feature) })
		assert(#started == 1 and started[1].artifact_source == feature.path, vim.inspect(started))
		assert(queue.state(entry) == nil and #notifications == 0, vim.inspect(notifications))
	]])
end

T["queue"]["merges run only with merge.cmd and only in the lock holder"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		mark(feature)
		local config = package.loaded["neoplane.config"]
		local merge = config.merge
		config.merge = nil
		check()
		assert(#started == 0 and vim.uv.fs_stat(lock) == nil)
		config.merge = merge
		vim.fn.mkdir(vim.fs.dirname(lock), "p")
		vim.fn.writefile({ tostring(vim.uv.os_getppid()) }, lock)
		check()
		assert(#started == 0, vim.inspect(started))
		vim.fn.delete(lock)
		check()
		assert(#started == 1, vim.inspect(started))
	]])
end

T["queue"]["subscribers hear about merges starting and ending"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		local calls = 0
		local unsubscribe = queue.subscribe(function() calls = calls + 1 end)
		check()
		assert(calls == 0, calls)
		mark(feature)
		check()
		assert(calls == 1, calls)
		started[1].on_failure(2)
		assert(calls == 2, calls)
		mark(feature, nil, 5000)
		check()
		assert(calls == 3, calls)
		started[2].on_success(output(hash))
		assert(calls == 4, calls)
		unsubscribe()
		mark(feature, nil, 6000)
		vim.fn.delete(vim.fs.joinpath(feature.cwd, "merged.txt"))
		check()
		assert(calls == 4 and #started == 3, calls)
	]])
end

T["queue"]["a dirty worktree holds its task and polling starts it once clean"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		local other = folder_task("other", "feature")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local worktree = vim.fs.joinpath(projects, "sample", feature.branch)
		index = { feature, other }
		mark(feature)
		mark(other)
		dirty[main] = true
		check()
		assert(#started == 1 and started[1].cwd == vim.fs.joinpath(projects, "other", other.branch), vim.inspect(started))
		local state = queue.state(indexed(feature))
		assert(state.state == "waiting" and state.reason == "held: dirty " .. main, vim.inspect(state))
		local listed = queue.entries({ indexed(feature) })
		assert(#listed == 1 and listed[1].state == "waiting", vim.inspect(listed))
		assert(#timers == 1 and timers[1].running and timers[1].interval == 500, vim.inspect(timers))
		dirty[main] = nil
		dirty[worktree] = true
		timers[1].callback()
		vim.wait(50)
		assert(#started == 1, vim.inspect(started))
		assert(queue.state(indexed(feature)).reason == "held: dirty " .. worktree)
		assert(#timers == 1 and timers[1].running)
		dirty[worktree] = nil
		timers[1].callback()
		assert(vim.wait(200, function() return #started == 2 end), vim.inspect(started))
		assert(started[2].cwd == worktree, started[2].cwd)
		assert(not timers[1].running and timers[1].closed, vim.inspect(timers))
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["off starts no merge from a check, a poll or the end of another merge, and keeps the queue up to date"] = function()
	child.lua([[
		local one = folder_task("sample", "one")
		local two = folder_task("sample", "two")
		local other = folder_task("other", "feature")
		local other_main = vim.fs.joinpath(projects, "other", "main")
		index = { one, two, other }
		mark(one, nil, 100)
		mark(two, nil, 200)
		mark(other, nil, 300)
		select_mode("off")
		check()
		assert(#started == 0 and #vacated == 0 and vim.uv.fs_stat(lock) == nil, vim.inspect(started))
		assert(queue.state(indexed(one)).state == "waiting" and queue.blocks_writable("sample"))

		dirty[other_main] = true
		select_mode("merge")
		check()
		assert(#started == 1 and started[1].task_path == one.path, vim.inspect(started))
		assert(queue.state(indexed(other)).reason == "held: dirty " .. other_main)
		select_mode("off")
		assert(queue.state(indexed(one)).state == "running")
		dirty[other_main] = nil
		assert(timers[1].running)
		timers[1].callback()
		assert(vim.wait(200, function() return queue.state(indexed(other)).reason == nil end))
		assert(#started == 1 and queue.state(indexed(other)).state == "waiting", vim.inspect(started))
		started[1].on_success(output(hash))
		assert(vim.deep_equal(vim.fn.readfile(vim.fs.joinpath(one.cwd, "merged.txt")), { hash }))
		vim.wait(50)
		check()
		assert(#started == 1 and queue.state(indexed(two)).state == "waiting", vim.inspect(started))
		assert(queue.blocks_writable("sample") and #errors() == 0, vim.inspect(notifications))
		select_mode("max")
		check()
		assert(#started == 3 and started[2].task_path == two.path, vim.inspect(started))
	]])
end

T["queue"]["listing resolves targets asynchronously with Git, skipping a missing branch"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		mark(feature)
		local cwd = vim.fs.joinpath(projects, "sample", feature.branch)
		local function git(...)
			local args = { "git", "-C", cwd }
			vim.list_extend(args, { ... })
			local result = vim.fn.system(args)
			assert(vim.v.shell_error == 0, result)
		end
		git("init", "-b", "main")
		git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial")
		local config = package.loaded["neoplane.config"]
		config.default_branches = { "missing", "main" }
		local sync_system, sync_systemlist = vim.fn.system, vim.fn.systemlist
		vim.fn.system = function() error("synchronous system call while listing") end
		vim.fn.systemlist = function() error("synchronous system call while listing") end
		local tasks = { indexed(feature) }
		local updates = 0
		local unsubscribe = queue.subscribe(function() updates = updates + 1 end)
		assert(queue.entries(tasks)[1].target == nil)
		for _ = 1, 3 do assert(queue.entries(tasks)[1].target == nil) end
		assert(vim.wait(3000, function() return queue.entries(tasks)[1].target == "main" end))
		assert(updates == 1)
		for _ = 1, 3 do assert(queue.entries(tasks)[1].target == "main") end
		unsubscribe()
		vim.fn.system, vim.fn.systemlist = sync_system, sync_systemlist
	]])
end

local function stub_lookups()
	child.lua([[
		lookups = {}
		vim.system = function(command, _, callback)
			table.insert(lookups, { branch = command[#command]:match("^refs/heads/(.*)$"), callback = callback })
		end
		local answered = 0
		function answer(existing)
			while answered < #lookups do
				answered = answered + 1
				local lookup = lookups[answered]
				lookup.callback({ code = lookup.branch == existing and 0 or 1 })
				vim.wait(20)
			end
		end
		updates = 0
		queue.subscribe(function() updates = updates + 1 end)
		function targets(tasks)
			return vim.tbl_map(function(entry) return entry.target or "?" end, queue.entries(tasks))
		end
	]])
end

T["queue"]["rebuilds that keep every merge target notify no subscriber"] = function()
	stub_lookups()
	child.lua([[
		local queued = { folder_task("sample", "one"), folder_task("sample", "two"), folder_task("other", "three") }
		for _, task in ipairs(queued) do
			mark(task)
		end
		targets(vim.tbl_map(indexed, queued))
		answer("main")
		assert(updates == 3, updates)
		local shown = {}
		for _ = 1, 5 do
			local tasks = vim.tbl_map(indexed, queued)
			table.insert(shown, targets(tasks))
			answer("main")
			table.insert(shown, targets(tasks))
		end
		assert(updates == 3, updates)
		assert(#lookups == 18, #lookups)
		for _, listed in ipairs(shown) do
			assert(vim.deep_equal(listed, { "main", "main", "main" }), vim.inspect(shown))
		end
	]])
end

T["queue"]["a merge target that changes or stops resolving after a rebuild is shown"] = function()
	stub_lookups()
	child.lua([[
		package.loaded["neoplane.config"].default_branches = { "main", "develop" }
		local feature = folder_task("sample", "feature")
		mark(feature)
		local function rebuild(existing, immediate, settled, notified)
			local tasks = { indexed(feature) }
			local before = targets(tasks)[1]
			answer(existing)
			local after = targets(tasks)[1]
			assert(before == immediate and after == settled and updates == notified, vim.inspect({ before, after, updates }))
		end
		rebuild("main", "?", "main", 1)
		rebuild("develop", "main", "develop", 2)
		rebuild(nil, "develop", "?", 3)
		rebuild(nil, "?", "?", 3)
		rebuild("main", "?", "main", 4)
		vim.fn.delete(vim.fs.joinpath(projects, "sample", feature.branch), "d")
		local count = #lookups
		rebuild("main", "?", "?", 4)
		assert(#lookups == count, #lookups)
	]])
end

T["queue"]["a rebuild during a lookup keeps the shown target and applies only the newest result"] = function()
	stub_lookups()
	child.lua([[
		package.loaded["neoplane.config"].default_branches = { "main", "develop" }
		local feature = folder_task("sample", "feature")
		mark(feature)
		targets({ indexed(feature) })
		answer("main")
		assert(targets({ indexed(feature) })[1] == "main")
		local newest = { indexed(feature) }
		assert(targets(newest)[1] == "main")
		assert(#lookups == 3, #lookups)
		lookups[2].callback({ code = 1 })
		vim.wait(20)
		assert(#lookups == 3 and updates == 1, vim.inspect({ #lookups, updates }))
		lookups[3].callback({ code = 1 })
		vim.wait(20)
		assert(#lookups == 4 and targets(newest)[1] == "main" and updates == 1, vim.inspect({ #lookups, updates }))
		lookups[4].callback({ code = 0 })
		vim.wait(20)
		assert(targets(newest)[1] == "develop" and updates == 2, updates)
		targets({ indexed(feature) })
		local latest = { indexed(feature) }
		assert(targets(latest)[1] == "develop")
		assert(#lookups == 6, #lookups)
		lookups[5].callback({ code = 0 })
		vim.wait(20)
		assert(targets(latest)[1] == "develop" and updates == 2, vim.inspect({ targets(latest), updates }))
		lookups[6].callback({ code = 0 })
		vim.wait(20)
		assert(targets(latest)[1] == "main" and updates == 3, updates)
	]])
end

T["queue"]["a rebuild while a merge is running keeps its target for the lookup after a failure"] = function()
	stub_lookups()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		mark(feature)
		targets({ indexed(feature) })
		answer("main")
		check()
		assert(#started == 1, vim.inspect(started))
		local tasks
		for _ = 1, 2 do
			tasks = { indexed(feature) }
			assert(targets(tasks)[1] == "main")
		end
		started[1].on_failure(1)
		local notified = updates
		assert(targets(tasks)[1] == "main", targets(tasks)[1])
		answer("main")
		assert(targets(tasks)[1] == "main" and updates == notified, vim.inspect({ updates, notified }))
	]])
end

T["queue"]["a task that leaves the list is forgotten"] = function()
	stub_lookups()
	child.lua([[
		local feature = folder_task("sample", "feature")
		mark(feature)
		targets({ indexed(feature) })
		answer("main")
		assert(#queue.entries({}) == 0)
		assert(targets({ indexed(feature) })[1] == "?")
		answer("main")
		assert(updates == 2, updates)
	]])
end

T["queue"]["tasks of one project merge in turn while other projects merge in parallel"] = function()
	child.lua([[
		local one = folder_task("sample", "one")
		local two = folder_task("sample", "two")
		local three = folder_task("other", "three")
		local four = folder_task("third", "four")
		index = { one, two, three, four }
		mark(one, nil, 100)
		mark(two, nil, 200)
		mark(three, nil, 300)
		mark(four, nil, 400)
		package.loaded["neoplane.config"].merge.max_parallel = 2
		check()
		local function cwds()
			return vim.tbl_map(function(definition) return vim.fs.basename(vim.fs.dirname(definition.cwd)) end, started)
		end
		assert(vim.deep_equal(cwds(), { "sample", "other" }), vim.inspect(cwds()))
		started[2].on_success(output(hash))
		assert(vim.wait(200, function() return #started == 3 end), vim.inspect(cwds()))
		assert(vim.deep_equal(cwds(), { "sample", "other", "third" }), vim.inspect(cwds()))
		started[1].on_success(output("CONFLICT"))
		assert(vim.wait(200, function() return #started == 4 end), vim.inspect(cwds()))
		assert(started[4].cwd == vim.fs.joinpath(projects, "sample", two.branch), started[4].cwd)
	]])
end

T["queue"]["a task waits quietly while a running merge has its target or its own worktree in flux"] = function()
	child.lua([[
		local first = folder_task("sample", "first")
		local second = folder_task("sample", "second")
		index = { first, second }
		mark(first, nil, 1000)
		mark(second, nil, 2000)
		check()
		assert(#started == 1, vim.inspect(started))
		local git = require("neoplane.git")
		local worktree, head = git.worktree, git.head
		git.worktree = function() end
		git.head = function(path)
			assert(path ~= vim.fs.joinpath(projects, "sample", first.branch), "read the HEAD of a merging worktree")
			return head(path)
		end
		check()
		assert(#started == 1 and #notifications == 0, vim.inspect({ started, notifications }))
		assert(queue.state(indexed(second)).state == "waiting")
		git.worktree, git.head = worktree, head
		started[1].on_success(output(hash))
		vim.wait(1000, function() return #started == 2 end)
		assert(#started == 2 and started[2].cwd == vim.fs.joinpath(projects, "sample", second.branch), vim.inspect(started))
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

local function real_git()
	child.lua([[
		package.loaded["neoplane.git"] = nil
		local real = require("neoplane.git")
		real.unsaved_buffers = function() return {} end
		real.vacate_worktree = function() end
		function git(cwd, ...)
			local result = vim.fn.system({ "git", "-C", cwd, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... })
			assert(vim.v.shell_error == 0, result)
			return vim.trim(result)
		end
		function main_of(project)
			return vim.fs.joinpath(projects, project, "main")
		end
		function commit(cwd, message)
			vim.fn.writefile({ message }, vim.fs.joinpath(cwd, message))
			git(cwd, "add", message)
			git(cwd, "commit", "-m", message)
		end
		function marked(project, name, sec)
			local main = main_of(project)
			if not vim.uv.fs_stat(vim.fs.joinpath(main, ".git")) then
				vim.fn.mkdir(main, "p")
				git(main, "init", "-b", "main")
				commit(main, "root")
				commit(main, "tip")
			end
			local task = folder_task(project, name, { worktree = false })
			local worktree = vim.fs.joinpath(projects, project, task.branch)
			git(main, "worktree", "add", "-b", task.branch, worktree)
			commit(worktree, name)
			hash = git(worktree, "rev-parse", "HEAD")
			mark(task, nil, sec)
			return task, worktree
		end
		function pause_rebase(cwd, onto)
			vim.fn.system({ "git", "-C", cwd, "rebase", "--exec", "false", onto or "HEAD~1" })
			assert(vim.v.shell_error ~= 0)
			assert(require("neoplane.terms.artifacts.paths").rebase_head(cwd))
		end
		function run_until_blocked(cwd, hook, ...)
			local control = vim.fn.tempname()
			vim.fn.mkdir(control, "p")
			local blocker = vim.fs.joinpath(control, hook)
			local running, status = vim.fs.joinpath(control, "running"), vim.fs.joinpath(control, "status")
			vim.fn.writefile({
				"#!/bin/sh",
				"touch '" .. running .. "'",
				"for _ in $(seq 200); do [ -e '" .. status .. "' ] && exit $(cat '" .. status .. "'); sleep 0.05; done",
				"exit 1",
			}, blocker)
			vim.fn.setfperm(blocker, "rwx------")
			git(cwd, "config", "core.hooksPath", control)
			local job = vim.system(
				{ "git", "-C", cwd, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... },
				{ env = { GIT_SEQUENCE_EDITOR = blocker } }
			)
			assert(vim.wait(5000, function() return vim.uv.fs_stat(running) ~= nil end), "the command did not block")
			local function finish(code)
				vim.fn.writefile({ tostring(code) }, status .. ".new")
				assert(vim.uv.fs_rename(status .. ".new", status))
				local result = job:wait(5000)
				assert((result.code == 0 and result.signal == 0) == (code == 0), vim.inspect(result))
				return result
			end
			return finish, job
		end
		function held(task, cwd)
			local state = queue.state(indexed(task))
			assert(state.state == "waiting" and state.reason == "held: rebasing " .. cwd, vim.inspect({ state, notifications }))
			assert(timers[#timers].running, vim.inspect(timers))
		end
		function poll_until(count)
			timers[#timers].callback()
			assert(vim.wait(1000, function() return #started == count end), vim.inspect({ started, notifications }))
		end
	]])
end

T["queue"]["a rebase of the target in its checkout holds its tasks until the rebase ends"] = function()
	real_git()
	child.lua([[
		local feature, worktree = marked("sample", "feature", 100)
		local other = marked("other", "feature", 200)
		local main = vim.uv.fs_realpath(main_of("sample"))
		index = { feature, other }
		pause_rebase(main)
		check()
		assert(#started == 1 and started[1].task_path == other.path, vim.inspect({ started, notifications }))
		held(feature, main)
		git(main, "rebase", "--continue")
		poll_until(2)
		assert(started[2].cwd == worktree, started[2].cwd)
		assert(not timers[#timers].running and #errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["a target that no checkout has or is rebasing skips its task, after any rebase of its worktree"] = function()
	real_git()
	child.lua([[
		local feature, worktree = marked("sample", "feature")
		local main = main_of("sample")
		git(main, "switch", "--detach")
		local other = vim.fs.joinpath(projects, "sample", "unrelated")
		git(main, "worktree", "add", "-b", "unrelated", other, "main")
		pause_rebase(other)
		pause_rebase(worktree)
		index = { feature }
		check()
		held(feature, worktree)
		git(worktree, "rebase", "--continue")
		timers[#timers].callback()
		assert(vim.wait(1000, function() return queue.state(indexed(feature)).state == "skipped" end))
		assert(#started == 0, vim.inspect(started))
		assert(#errors() == 1 and errors()[1].message:find("no worktree has main checked out", 1, true), vim.inspect(notifications))
	]])
end

T["queue"]["a rebase of a task worktree holds only that task, then merges it at the marked commit"] = function()
	real_git()
	child.lua([[
		local feature, worktree = marked("sample", "feature", 100)
		local wanted = hash
		local other = marked("sample", "other", 200)
		index = { feature, other }
		pause_rebase(worktree)
		assert(git(worktree, "rev-parse", "HEAD") == wanted and git(worktree, "status", "--porcelain") == "")
		check()
		assert(#started == 1 and started[1].task_path == other.path, vim.inspect({ started, notifications }))
		started[1].on_success(output(hash))
		vim.wait(50)
		assert(#started == 1, vim.inspect(started))
		held(feature, worktree)
		git(worktree, "rebase", "--continue")
		poll_until(2)
		assert(started[2].task_path == feature.path and #errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["a rebase that moved a task worktree holds it until the rebase ends"] = MiniTest.new_set({
	parametrize = { { "--continue" }, { "--abort" } },
})

T["queue"]["a rebase that moved a task worktree holds it until the rebase ends"]["then applies the commit rule"] = function(
	ending
)
	real_git()
	child.lua(
		[[
			local ending = ...
			local feature, worktree = marked("sample", "feature")
			local wanted = hash
			commit(main_of("sample"), "ahead")
			index = { feature }
			pause_rebase(worktree, "main")
			assert(git(worktree, "rev-parse", "HEAD") ~= wanted)
			check()
			assert(#started == 0, vim.inspect(started))
			held(feature, worktree)
			git(worktree, "rebase", ending)
			if ending == "--abort" then
				poll_until(1)
			else
				timers[#timers].callback()
				assert(vim.wait(1000, function() return not timers[#timers].running end), vim.inspect(timers))
				local state = queue.state(indexed(feature))
				assert(state.reason == "elsewhere: " .. worktree .. " is not at " .. wanted, vim.inspect(state))
				assert(#started == 0, vim.inspect(started))
			end
			assert(#errors() == 0, vim.inspect(notifications))
		]],
		{ ending }
	)
end

T["queue"]["a running merge is not held by its own rebases, and stays skipped when it fails mid-rebase"] = function()
	real_git()
	child.lua([[
		local first, worktree = marked("sample", "first", 100)
		local second = marked("sample", "second", 200)
		local main = main_of("sample")
		index = { first, second }
		check()
		assert(#started == 1 and started[1].task_path == first.path, vim.inspect({ started, notifications }))
		pause_rebase(worktree)
		pause_rebase(main)
		check()
		assert(queue.state(indexed(first)).state == "running")
		local state = queue.state(indexed(second))
		assert(state.state == "waiting" and state.reason == nil and #started == 1, vim.inspect(state))
		assert(#timers == 0 and #notifications == 0, vim.inspect({ timers, notifications }))
		git(main, "rebase", "--continue")
		started[1].on_failure(1)
		assert(vim.wait(1000, function() return #started == 2 end), vim.inspect({ started, notifications }))
		assert(started[2].task_path == second.path)
		check()
		assert(queue.state(indexed(first)).state == "skipped" and #started == 2, vim.inspect(started))
		assert(#timers == 0 and #errors() == 1, vim.inspect({ timers, notifications }))
	]])
end

T["queue"]["a rebase of the target whose todo list is being edited holds its tasks until it ends"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = vim.uv.fs_realpath(main_of("sample"))
		local finish = run_until_blocked(main, "editor", "rebase", "-i", "HEAD~1")
		assert(git(main, "symbolic-ref", "HEAD") == "refs/heads/main")
		index = { feature }
		check()
		assert(#started == 0, vim.inspect(started))
		held(feature, main)
		finish(0)
		poll_until(1)
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["an apply rebase of the target holds its tasks before Git records rebase state"] = MiniTest.new_set({
	parametrize = { { "finish", false }, { "interrupt", false }, { "finish", true } },
})

T["queue"]["an apply rebase of the target holds its tasks before Git records rebase state"]["uses the latest HEAD reflog"] = function(ending, signature)
	real_git()
	child.lua([[
		local ending, signature = ...
		local feature = marked("sample", "feature")
		local main = main_of("sample")
		local target = vim.fs.joinpath(vim.uv.fs_realpath(projects), "sample", "target")
		git(main, "switch", "--detach")
		git(main, "worktree", "add", target, "main")
		git(target, "config", "core.logAllRefUpdates", "true")
		local onto = "HEAD~1"
		if signature then
			local commit_file = vim.fn.tempname()
			local commit = git(target, "cat-file", "commit", onto):gsub("\n\n", "\ngpgsig invalid\n\n", 1)
			vim.fn.writefile(vim.split(commit, "\n"), commit_file)
			onto = git(target, "hash-object", "-t", "commit", "-w", commit_file)
			git(target, "config", "log.showSignature", "true")
		end
		vim.env.GIT_REFLOG_ACTION = nil
		local finish, job = run_until_blocked(target, "post-checkout", "rebase", "--apply", "--force-rebase", "--onto", onto, "HEAD~1")
		local paths = require("neoplane.terms.artifacts.paths")
		assert(paths.current_branch(target) == nil and not paths.in_apply_rebase(target))
		if ending == "interrupt" then
			job:kill(9)
			assert(finish(1).signal == 9)
		end
		index = { feature }
		check()
		if ending == "finish" then
			finish(0)
		end
		held(feature, target)
		assert(#started == 0 and #errors() == 0, vim.inspect({ started, notifications }))
		if ending == "finish" then
			poll_until(1)
			assert(#errors() == 0, vim.inspect(notifications))
		else
			git(target, "reset", "--hard", "main")
			timers[#timers].callback()
			assert(vim.wait(1000, function() return queue.state(indexed(feature)).state == "skipped" end))
			assert(#started == 0 and #errors() == 1, vim.inspect({ started, notifications }))
		end
	]], { ending, signature })
end

T["queue"]["a running apply rebase of the target holds its tasks until it ends"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = vim.uv.fs_realpath(main_of("sample"))
		local finish = run_until_blocked(main, "pre-applypatch", "rebase", "--apply", "--force-rebase", "HEAD~1")
		index = { feature }
		check()
		assert(#started == 0, vim.inspect(started))
		held(feature, main)
		finish(0)
		poll_until(1)
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["a running apply rebase of a task worktree holds its task, which merges once it is aborted"] = function()
	real_git()
	child.lua([[
		local feature, worktree = marked("sample", "feature")
		local finish = run_until_blocked(worktree, "pre-applypatch", "rebase", "--apply", "--force-rebase", "HEAD~1")
		assert(git(worktree, "rev-parse", "HEAD") ~= hash)
		index = { feature }
		check()
		assert(#started == 0, vim.inspect(started))
		held(feature, worktree)
		finish(1)
		git(worktree, "rebase", "--abort")
		poll_until(1)
		assert(#errors() == 0, vim.inspect(notifications))
	]])
end

T["queue"]["a running apply rebase stands in for an absent target until it names another branch"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = main_of("sample")
		git(main, "switch", "--detach")
		local other = vim.fs.joinpath(vim.uv.fs_realpath(projects), "sample", "unrelated")
		git(main, "worktree", "add", "-b", "unrelated", other, "main")
		local finish = run_until_blocked(other, "pre-applypatch", "rebase", "--apply", "--force-rebase", "HEAD~1")
		index = { feature }
		check()
		held(feature, other)
		finish(1)
		assert(require("neoplane.terms.artifacts.paths").rebase_head(other) == "refs/heads/unrelated")
		timers[#timers].callback()
		assert(vim.wait(1000, function() return queue.state(indexed(feature)).state == "skipped" end))
		assert(#started == 0, vim.inspect(started))
	]])
end

T["queue"]["an unrelated apply rebase that ends during the lookup does not start a merge without its target"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = main_of("sample")
		git(main, "switch", "--detach")
		local other = vim.fs.joinpath(vim.uv.fs_realpath(projects), "sample", "unrelated")
		git(main, "worktree", "add", "-b", "unrelated", other, "main")
		local finish = run_until_blocked(other, "pre-applypatch", "rebase", "--apply", "--force-rebase", "HEAD~1")
		local paths = require("neoplane.terms.artifacts.paths")
		local in_apply_rebase = paths.in_apply_rebase
		paths.in_apply_rebase = function(checkout)
			local result = in_apply_rebase(checkout)
			if result then
				paths.in_apply_rebase = in_apply_rebase
				finish(0)
			end
			return result
		end
		index = { feature }
		check()
		assert(paths.in_apply_rebase == in_apply_rebase and #started == 0, vim.inspect(started))
		held(feature, other)
		timers[#timers].callback()
		assert(vim.wait(1000, function() return queue.state(indexed(feature)).state == "skipped" end))
		assert(#started == 0, vim.inspect(started))
	]])
end

T["queue"]["a running git am does not stand in for an absent target"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = main_of("sample")
		local patch = git(main, "format-patch", "-1", "-o", vim.fn.tempname())
		git(main, "switch", "--detach")
		local other = vim.fs.joinpath(projects, "sample", "unrelated")
		git(main, "worktree", "add", "--detach", other, "main~1")
		local finish = run_until_blocked(other, "pre-applypatch", "am", patch)
		index = { feature }
		check()
		assert(#started == 0 and queue.state(indexed(feature)).state == "skipped", vim.inspect(started))
		finish(0)
	]])
end

T["queue"]["a rebase of the target that ends during the lookup does not skip its task"] = function()
	real_git()
	child.lua([[
		local feature = marked("sample", "feature")
		local main = vim.uv.fs_realpath(main_of("sample"))
		pause_rebase(main)
		local paths = require("neoplane.terms.artifacts.paths")
		local rebase_head = paths.rebase_head
		paths.rebase_head = function(checkout)
			if checkout == main then
				paths.rebase_head = rebase_head
				git(main, "rebase", "--continue")
			end
			return rebase_head(checkout)
		end
		index = { feature }
		check()
		assert(paths.rebase_head == rebase_head)
		assert(#started == 1 and #errors() == 0, vim.inspect({ started, notifications }))
	]])
end

T["queue"]["a rebase of a task worktree that starts before its HEAD is read holds the task"] = function()
	real_git()
	child.lua([[
		local feature, worktree = marked("sample", "feature")
		commit(main_of("sample"), "ahead")
		local real = require("neoplane.git")
		local head = real.head
		real.head = function(path)
			real.head = head
			pause_rebase(worktree, "main")
			return head(path)
		end
		index = { feature }
		check()
		assert(real.head == head and #started == 0, vim.inspect(started))
		held(feature, worktree)
	]])
end

T["queue"]["a merge that cannot start is skipped and frees its target"] = function()
	child.lua([[
		local one = folder_task("sample", "one")
		local two = folder_task("sample", "two")
		local three = folder_task("sample", "three")
		index = { one, two, three }
		mark(one, nil, 100)
		mark(two, nil, 200)
		mark(three, nil, 300)
		local start = package.loaded["neoplane.terms"].start
		package.loaded["neoplane.terms"].start = function(definition)
			start(definition)
			error("detached HEAD")
		end
		check()
		assert(#started == 1 and queue.state(indexed(one)).state == "skipped", vim.inspect(started))
		assert(#errors() == 1 and errors()[1].message:find("could not start: .*detached HEAD"), vim.inspect(notifications))
		package.loaded["neoplane.terms"].start = start
		assert(vim.wait(200, function() return #started == 2 end), vim.inspect(started))
		started[2].on_failure(nil, "jobstart returned -1")
		assert(queue.state(indexed(two)).state == "skipped")
		assert(#errors() == 2 and errors()[2].message:find("could not start: jobstart returned -1", 1, true), vim.inspect(notifications))
		assert(vim.wait(200, function() return #started == 3 end), vim.inspect(started))
		assert(started[3].cwd == vim.fs.joinpath(projects, "sample", three.branch), started[3].cwd)
	]])
end

T["queue"]["a hidden merge terminal whose job cannot start is skipped with the reason and frees its number"] = function()
	child.lua([[
		local one = folder_task("sample", "one")
		local two = folder_task("sample", "two")
		index = { one, two }
		mark(one, nil, 100)
		mark(two, nil, 200)
		package.loaded["neoplane.terms"] = nil
		local config = package.loaded["neoplane.config"]
		config.commands, config.templates, config.middlewares = {}, {}, {}
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			link = function() end,
			contains = function() return false end,
		}
		package.loaded["neoplane.git"].ensure_worktree = function(path, callback)
			vim.fn.delete(path, "rf")
			callback(true)
		end
		vim.v.errmsg = ""
		check()
		assert(vim.wait(500, function() return queue.state(indexed(two)).state == "skipped" end), vim.inspect(notifications))
		vim.wait(50)
		assert(queue.state(indexed(one)).state == "skipped")
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(#errors() == 2, vim.inspect(notifications))
		for _, error in ipairs(errors()) do
			assert(error.message:find("the command could not start: .*expected valid directory"), error.message)
		end
		package.loaded["neoplane.git"].ensure_worktree = function(_, callback) callback(true) end
		local terms = require("neoplane.terms")
		terms.start({ key = "next", cmd = "cat", cmd_expanded = true, cwd = artifacts, hidden = true, instance_count = 2 })
		local reused = false
		terms.read(2, { len = 1 }, function() reused = true end)
		assert(reused and #errors() == 2, vim.inspect(notifications))
	]])
end

T["queue"]["a job that fails to start after start returned is skipped once without an uncaught error"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		mark(feature)
		package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
		local start = package.loaded["neoplane.terms"].start
		package.loaded["neoplane.terms"].start = function(definition)
			start(definition)
			vim.schedule(function()
				local term = require("neoplane.terms.create_term"):new({
					cmd = { vim.fs.joinpath(projects, "missing-command") },
					cwd = definition.cwd,
					exit_policy = definition.exit_policy,
					on_failure = definition.on_failure,
				}, function() end)
				term.terminal:spawn()
			end)
		end
		vim.v.errmsg = ""
		check()
		assert(#started == 1 and queue.state(indexed(feature)).state == "running", vim.inspect(started))
		assert(vim.wait(200, function() return queue.state(indexed(feature)).state == "skipped" end))
		vim.wait(50)
	]])
	child.lua([[
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(#errors() == 1 and errors()[1].message:find("could not start: .*not executable"), vim.inspect(notifications))
		assert(#started == 1, vim.inspect(started))
	]])
end

T["queue"]["a deferred start error skips the merge and frees its target"] = function()
	child.lua([[
		local one = folder_task("sample", "one")
		local two = folder_task("sample", "two")
		index = { one, two }
		mark(one, nil, 100)
		mark(two, nil, 200)
		local stub = package.loaded["neoplane.terms"]
		package.loaded["neoplane.terms"] = nil
		local config = package.loaded["neoplane.config"]
		config.middlewares = {}
		config.on_status = function() end
		package.loaded["neoplane.git"].ensure_worktree = function(_, callback) callback(true) end
		package.loaded["neoplane.terms.artifacts.cwd"] = { link = function() end, context_dir = function() end }
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) vim.schedule(function() callback({}) end) end,
		}
		package.loaded["neoplane.terms.window"] = { get_ctx = function() return {} end }
		package.loaded["neoplane.put.init"] = { expand_values = function(value) return value end }
		package.loaded["neoplane.terms.create_term"] = { new = function() error("deferred creation failed") end }
		local terms = require("neoplane.terms")
		stub.finish_fork = terms.finish_fork
		package.loaded["neoplane.terms"] = terms
		vim.v.errmsg = ""
		check()
		assert(queue.state(indexed(one)).state == "running")
		package.loaded["neoplane.terms"] = stub
		assert(vim.wait(1000, function() return #started == 1 end), vim.inspect(notifications))
		assert(queue.state(indexed(one)).state == "skipped")
		assert(queue.state(indexed(two)).state == "running")
		assert(started[1].artifact_source == two.path)
		assert(#errors() == 1 and errors()[1].message:find("could not start: .*deferred creation failed"), vim.inspect(notifications))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["queue"]["an unsaved worktree buffer skips the merge and leaves the worktree as it was"] = MiniTest.new_set({
	parametrize = { { true }, { false } },
})

T["queue"]["an unsaved worktree buffer skips the merge and leaves the worktree as it was"]["test"] = function(
	configured
)
	child.lua(
		[[
		local configured = ...
		local stub = package.loaded["neoplane.git"]
		package.loaded["neoplane.git"] = nil
		local real = require("neoplane.git")
		stub.unsaved_buffers, stub.vacate_worktree = real.unsaved_buffers, real.vacate_worktree
		package.loaded["neoplane.git"] = stub
		local killed = {}
		package.loaded["neoplane.terms"].kill_in_dir = function(dir)
			table.insert(killed, dir)
		end
		local closed = {}
		if configured then
			package.loaded["neoplane.config"].bdelete = function(bufnr)
				table.insert(closed, bufnr)
				vim.api.nvim_buf_delete(bufnr, { force = true })
			end
		end
		local feature = folder_task("sample", "feature")
		local worktree = vim.fs.joinpath(projects, "sample", feature.branch)
		local function load(path, lines, buftype)
			local bufnr = vim.fn.bufadd(path)
			vim.fn.bufload(bufnr)
			vim.bo[bufnr].buftype = buftype or ""
			if lines then
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
			end
			return bufnr
		end
		local clean = load(vim.fs.joinpath(worktree, "clean.txt"))
		local file = load(vim.fs.joinpath(worktree, "file.txt"), { "unsaved file" })
		local written_by_plugin = load(vim.fs.joinpath(worktree, "plugin"), { "unsaved plugin" }, "acwrite")
		local scratch = load(vim.fs.joinpath(worktree, "scratch"), { "scratch" }, "nofile")
		local sibling = load(vim.fs.joinpath(projects, "sample", "main", "file.txt"), { "elsewhere" })
		vim.cmd.lcd(vim.fn.fnameescape(worktree))
		local cwd = vim.fn.getcwd()
		local bufs = vim.api.nvim_list_bufs()

		index = { feature }
		mark(feature, nil, 1000)
		check()
		assert(#started == 0, vim.inspect(started))
		assert(queue.state(indexed(feature)).state == "skipped")
		local expected = string.format(
			"Merge of %s skipped: unsaved changes in %s, %s",
			feature.path,
			vim.api.nvim_buf_get_name(file),
			vim.api.nvim_buf_get_name(written_by_plugin)
		)
		assert(#errors() == 1 and errors()[1].message == expected, vim.inspect(notifications))
		assert(#killed == 0 and #closed == 0, vim.inspect({ killed, closed }))
		assert(vim.fn.getcwd() == cwd, vim.fn.getcwd())
		assert(vim.deep_equal(vim.api.nvim_list_bufs(), bufs), vim.inspect(vim.api.nvim_list_bufs()))
		assert(vim.bo[file].modified and vim.api.nvim_buf_get_lines(file, 0, -1, false)[1] == "unsaved file")
		assert(vim.bo[written_by_plugin].modified)

		vim.bo[file].modified = false
		vim.bo[written_by_plugin].modified = false
		mark(feature, nil, 2000)
		check()
		assert(#started == 1, vim.inspect(notifications))
		assert(vim.deep_equal(killed, { worktree }), vim.inspect(killed))
		for _, bufnr in ipairs({ clean, file, written_by_plugin, scratch }) do
			assert(not vim.api.nvim_buf_is_valid(bufnr), vim.api.nvim_list_bufs())
		end
		assert(vim.bo[sibling].modified)
	]],
		{ configured }
	)
end

T["queue"]["a worktree that cannot be vacated skips its merge without starting it"] = function()
	child.lua([[
		local feature = folder_task("sample", "feature")
		index = { feature }
		mark(feature)
		package.loaded["neoplane.git"].vacate_worktree = function()
			error("unsaved changes")
		end
		check()
		assert(#started == 0, vim.inspect(started))
		assert(queue.state(indexed(feature)).state == "skipped")
		assert(#errors() == 1 and errors()[1].message:find("could not vacate .*unsaved changes"), vim.inspect(notifications))
	]])
end

return T
