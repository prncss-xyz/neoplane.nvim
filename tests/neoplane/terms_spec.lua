local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

T["screen status events"] = MiniTest.new_set()

T["screen status events"]["marks unseen changes as seen when focus is regained in view"] = function()
	child.lua([[local notifications = {}
		local send
		local term_window = vim.api.nvim_open_win(
			vim.api.nvim_create_buf(false, true),
			true,
			{ width = 10, height = 5, relative = "editor", row = 0, col = 0 }
		)
		local item = {
			key = "agent",
			display_name = "agent",
			dir = "/tmp",
		}

		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, _, handler)
				send = handler
				return {
					focus = function() end,
					is_in_view = function()
						return require("neoplane.terms.window").is_in_view(term_window)
					end,
				}
			end,
		}
		package.loaded["neoplane.config"] = {
			on_status = function(instance)
				table.insert(notifications, instance.status)
			end,
			middlewares = {},
		}
		package.loaded["neoplane.terms.get_query_fn"] = {
			get_query_fn = function() return function() return true end end,
		}
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({ item }) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return nil end,
		}
		package.loaded["neoplane.put.path"] = {
			display = function(path) return path end,
		}
		package.loaded["neoplane.git"] = {
			ensure_worktree = function(_, callback) callback(true) end,
		}
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path

		local terms = require("neoplane.terms")
		terms.focus({})

		-- a status change that arrives while neovim lacks focus is unseen,
		-- even though the terminal window stays displayed
		vim.api.nvim_exec_autocmds("FocusLost", {})
		send({ type = "status", value = "success", visible = false })
		local unseen = item.changed
		local changed_terminals = terms.has_changed()

		-- regaining focus with the terminal in view marks the change as seen
		vim.api.nvim_exec_autocmds("FocusGained", {})
		local seen_after_regain = item.changed
		local has_changed_after_regain = terms.has_changed()

		-- a change that arrives while the terminal window is closed stays unseen on focus regained
		vim.api.nvim_exec_autocmds("FocusLost", {})
		send({ type = "status", value = "failure", visible = false })
		vim.api.nvim_win_close(term_window, false)
		term_window = nil
		vim.api.nvim_exec_autocmds("FocusGained", {})
		local still_changed = item.changed

		-- once the terminal window is displayed again, the next focus regain marks it seen
		term_window = vim.api.nvim_open_win(
			vim.api.nvim_create_buf(false, true),
			true,
			{ width = 10, height = 5, relative = "editor", row = 0, col = 0 }
		)
		vim.api.nvim_exec_autocmds("FocusGained", {})

		result = {
			unseen = unseen,
			changed_terminals = changed_terminals,
			seen_after_regain = seen_after_regain,
			has_changed_after_regain = has_changed_after_regain,
			still_changed = still_changed,
			resolved = item.changed,
			notifications = notifications,
		}
	]])

	assert.same({
		unseen = true,
		changed_terminals = true,
		seen_after_regain = nil,
		has_changed_after_regain = false,
		still_changed = true,
		resolved = nil,
		notifications = { "success", "failure" },
	}, child.lua_get("result"))
end

T["directory queries"] = MiniTest.new_set()

T["directory queries"]["matches HOME and its ancestors only"] = function()
	local get_query_fn = require("neoplane.terms.get_query_fn").get_query_fn
	local filter = get_query_fn({ cwd = vim.env.HOME })

	assert(filter({ cwd = vim.env.HOME }))
	assert(filter({ cwd = vim.fs.dirname(vim.env.HOME) }))
	assert(not filter({ cwd = vim.fs.joinpath(vim.env.HOME, "unrelated") }))
end

T["directory queries"]["matches descendants and ancestors of the queried directory"] = function()
	local get_query_fn = require("neoplane.terms.get_query_fn").get_query_fn
	local filter = get_query_fn({ cwd = "/tmp/project/sub" })

	assert(filter({ cwd = "/tmp/project/sub" }))
	assert(filter({ cwd = "/tmp/project/sub/deeper" }))
	assert(filter({ cwd = "/tmp/project" }))
	assert(filter({ cwd = "/tmp/project/" }))
	assert(not filter({ cwd = "/tmp/project/other" }))
	assert(not filter({ cwd = "/tmp/proj" }))
end

T["directory queries"]["does not call on_success or on_failure as a filter"] = function()
	local get_query_fn = require("neoplane.terms.get_query_fn").get_query_fn
	local filter = get_query_fn({
		key = "merge",
		on_success = function()
			error("on_success must not be called")
		end,
		on_failure = function()
			error("on_failure must not be called")
		end,
	})

	assert(filter({ key = "merge" }))
end

T["url events"] = MiniTest.new_set()

T["url events"]["keeps URLs that are prefixes of known ones and drops exact duplicates"] = function()
	child.lua([[local send
		local term = { url = {}, focus = function() end, is_in_view = function() return false end }
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, _, handler)
				send = handler
				return term
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = {} }
		package.loaded["neoplane.terms.get_query_fn"] = {
			get_query_fn = function() return function() return true end end,
		}
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({ { key = "dev", display_name = "dev", dir = "/tmp" } }) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path

		require("neoplane.terms").focus({})
		send({ type = "url", value = "https://github.com/a/b" })
		send({ type = "url", value = "https://github.com/" })
		send({ type = "url", value = "https://github.com/a/b" })
		result = term.url
	]])

	assert.same({ "https://github.com/a/b", "https://github.com/" }, child.lua_get("result"))
end

T["task tracking"] = MiniTest.new_set()

T["task tracking"]["marks a task active from terminal creation until it exits or detaches"] = function()
	child.lua([[
		local send
		local item = { key = "plan", display_name = "plan", dir = "/tmp", task_path = "/a/task.md", task_project = "alpha" }
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, _, handler)
				send = handler
				return { focus = function() end, is_in_view = function() return false end }
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = {} }
		package.loaded["neoplane.terms.get_query_fn"] = {
			get_query_fn = function() return function() return true end end,
		}
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({ item }) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local active = require("neoplane.terms.artifacts.active")
		require("neoplane.terms").focus({})
		assert(active.has("/a/task.md") and active.projects().alpha == 1)
		send({ type = "status", value = "working" })
		assert(active.has("/a/task.md"))
		item.auto_step = true
		send({ type = "create" })
		assert(active.auto_step_count() == 1)
		send({ type = "status", value = "failure" })
		assert(active.has("/a/task.md") and active.auto_step_count() == 0)
		send({ type = "status", value = "success", ended = true })
		assert(not active.has("/a/task.md"))
		send({ type = "create" })
		assert(active.has("/a/task.md"))
		send({ type = "detach" })
		assert(not active.has("/a/task.md"))
	]])
end

T["start"] = MiniTest.new_set()

T["start"]["spawns a hidden query in the background and focuses any other"] = function()
	child.lua([[
		local spawned, focused = {}, {}
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts, _, prepare)
				spawned[opts.cmd] = prepare
				return {
					focus = function() table.insert(focused, opts.cmd) end,
					is_in_view = function() return false end,
				}
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = {} }
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({}) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local terms = require("neoplane.terms")
		terms.start({ key = "auto", name = "auto", cmd = "auto", cmd_expanded = true, cwd = "/tmp", hidden = true })
		terms.start({ key = "manual", name = "manual", cmd = "manual", cmd_expanded = true, cwd = "/tmp" })
		assert(vim.deep_equal(spawned, { auto = true, manual = false }), vim.inspect(spawned))
		assert(vim.deep_equal(focused, { "manual" }), vim.inspect(focused))
	]])
end

T["start"]["starts a fork under its reserved number when the count names it or a free number"] = function()
	local result = child.lua([[
		local started, resolutions, failures = {}, {}, {}
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts)
				started[opts.cmd] = opts.instance_count
				return { focus = function() end, is_in_view = function() return false end }
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = {} }
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback)
				table.insert(resolutions, function() callback({}) end)
			end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local terms = require("neoplane.terms")
		local reserved = {}
		local function start(name, offset, matches_fork)
			local definition = {
				name = name,
				cmd = name,
				cwd = "/tmp",
				hidden = true,
				on_failure = function(_, reason) table.insert(failures, reason) end,
			}
			if matches_fork then
				definition.key, definition.cmd_expanded = name, true
			end
			local forking = terms.fork(definition)
			reserved[name] = forking.instance_count
			definition.key, definition.cmd_expanded = name, true
			definition.instance_count = forking.instance_count + offset
			terms.start(definition, forking)
		end
		start("own", 0, false)
		start("own-matching", 0, true)
		start("free", 10, false)
		for _, resolve in ipairs(resolutions) do
			resolve()
		end
		return { started = started, reserved = reserved, failures = failures }
	]])
	MiniTest.expect.equality(result.failures, {})
	MiniTest.expect.equality(result.reserved, { own = 2, ["own-matching"] = 3, free = 4 })
	MiniTest.expect.equality(result.started, result.reserved)
end

T["start"]["frees the number when a middleware errors after another replaced the item"] = function()
	local started = child.lua([[
		local started, middleware_err = {}, "middleware refused"
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts)
				started[opts.cmd] = opts.instance_count
				return { focus = function() end, is_in_view = function() return false end }
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = { "replace", "fail" } }
		package.loaded["neoplane.middlewares.replace"] = function(item)
			return vim.tbl_extend("force", {}, item)
		end
		package.loaded["neoplane.middlewares.fail"] = function(item, continue)
			if middleware_err then
				return continue(nil, middleware_err)
			end
			return item
		end
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({}) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local terms = require("neoplane.terms")
		local function start(key)
			terms.start({
				key = key,
				cmd = key,
				cmd_expanded = true,
				cwd = "/tmp",
				hidden = true,
				on_failure = function() end,
			})
		end
		start("refused")
		middleware_err = nil
		start("next")
		return started
	]])
	MiniTest.expect.equality(started, { next = 2 })
end

T["start"]["reports through on_failure every start that ends before a term exists"] = function()
	local failures = child.lua([[
		local worktree_results, middleware_err = {}, nil
		package.loaded["neoplane.terms.create_term"] = {
			new = function()
				return { focus = function() end, is_in_view = function() return false end }
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = { "fail" } }
		package.loaded["neoplane.helpers.confirm"] = function(_, callback) callback(false) end
		package.loaded["neoplane.middlewares.fail"] = function(item, continue)
			if middleware_err then
				return continue(nil, middleware_err)
			end
			return item
		end
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({}) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(table.remove(worktree_results, 1) ~= false) end }
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local notified = {}
		vim.notify = function(message) table.insert(notified, message) end
		local terms = require("neoplane.terms")
		local failures = {}
		local function start(key, extra, forking)
			terms.start(vim.tbl_extend("force", {
				key = key,
				name = key,
				cmd = key,
				cmd_expanded = true,
				cwd = "/tmp",
				hidden = true,
				on_failure = function(code, reason)
					table.insert(failures, { key = key, code = code or vim.NIL, reason = reason })
				end,
			}, extra or {}), forking)
		end
		start("started", { instance_count = 7 })
		start("taken", { instance_count = 7 })
		worktree_results = { false }
		start("no-worktree")
		middleware_err = "middleware refused"
		start("refused")
		middleware_err = nil
		start("declined", { confirm = true })
		terms.fork({ name = "forked", cmd = "forked", cmd_expanded = true, cwd = "/tmp", hidden = true })
		start("forked")
		local active = require("neoplane.terms.artifacts.active")
		terms.fork({ name = "shared", cmd = "shared", cmd_expanded = true, cwd = "/tmp", hidden = true, task_path = "/a", task_project = "p" })
		local second = terms.fork({ name = "shared", cmd = "shared", cmd_expanded = true, cwd = "/tmp", hidden = true, task_path = "/b", task_project = "p", auto_step = true })
		assert(active.auto_step_count() == 1, active.auto_step_count())
		start("shared", { task_path = "/a" }, second)
		assert(active.auto_step_count() == 0, active.auto_step_count())
		local counted = terms.fork({ name = "counted", cmd = "counted", cmd_expanded = true, cwd = "/tmp", hidden = true, task_path = "/c", task_project = "p", auto_step = true })
		assert(active.auto_step_count() == 1, active.auto_step_count())
		start("counted", { instance_count = 7 }, counted)
		assert(active.auto_step_count() == 0, active.auto_step_count())
		local function abandon_fork(key)
			local forking = terms.fork({ name = key, cmd = key, cmd_expanded = true, cwd = "/tmp", hidden = true, task_path = "/" .. key, task_project = "p", auto_step = true })
			start(key, nil, forking)
			assert(active.auto_step_count() == 0, key .. " kept its auto-step slot")
		end
		worktree_results = { false }
		abandon_fork("fork-no-worktree")
		worktree_results = { true, false }
		abandon_fork("command-no-worktree")
		assert(#notified == 0, vim.inspect(notified))
		return failures
	]])
	MiniTest.expect.equality(failures, {
		{ key = "taken", code = vim.NIL, reason = "Terminal instance 7 already exists" },
		{ key = "no-worktree", code = vim.NIL, reason = "no worktree at /tmp" },
		{ key = "refused", code = vim.NIL, reason = "middleware refused" },
		{ key = "declined", code = vim.NIL, reason = "the run was not confirmed" },
		{ key = "forked", code = vim.NIL, reason = "a matching terminal is already preparing" },
		{ key = "shared", code = vim.NIL, reason = "a matching terminal is already preparing" },
		{ key = "counted", code = vim.NIL, reason = "Terminal instance 7 already exists" },
		{ key = "fork-no-worktree", code = vim.NIL, reason = "no worktree at /tmp" },
		{ key = "command-no-worktree", code = vim.NIL, reason = "no worktree at /tmp" },
	})
end

return T
