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

local taken = "Terminal instance 7 already exists"

local function stub_pending_starts()
	child.lua([[
		Started, Pending, Failures, Notified, Resolved = {}, {}, {}, {}, {}
		Gap, HeldKey = nil, nil
		Exits = {}
		function Step(gap, key, continue)
			if Gap == gap or (key and HeldKey == key) then
				table.insert(Pending, continue)
			else
				continue()
			end
		end
		function Drain()
			while #Pending > 0 do
				table.remove(Pending, 1)()
			end
		end
		function Definition(key, extra)
			return vim.tbl_extend("force", { key = key, cmd = key, cmd_expanded = true, cwd = "/tmp" }, extra or {})
		end
		function OnFailure(key)
			return function(_, reason)
				table.insert(Failures, { key = key, reason = reason })
			end
		end
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts)
				Started[opts.cmd] = opts.instance_count
				Exits[opts.cmd] = opts.on_failure
				return { focus = function() end, toggle = function() end, is_in_view = function() return false end }
			end,
		}
		package.loaded["neoplane.config"] = { on_status = function() end, middlewares = { "wait" } }
		package.loaded["neoplane.middlewares.wait"] = function(item, continue)
			if MiddlewareError then
				return continue(nil, MiddlewareError)
			end
			Step("middleware", item.key, function() continue(item) end)
		end
		package.loaded["neoplane.helpers.confirm"] = function(_, callback)
			Step("confirm", nil, function() callback(not Declined) end)
		end
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback)
				local commands = vim.deepcopy(Resolved)
				Step("commands", nil, function() callback(commands) end)
			end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end }
		package.loaded["neoplane.put.path"] = { display = function(path) return path end }
		package.loaded["neoplane.git"] = {
			ensure_worktree = function(cwd, callback)
				Step("worktree", nil, function() callback(cwd ~= "/nowhere") end)
			end,
		}
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		vim.notify = function(message) table.insert(Notified, message) end
		Terms = require("neoplane.terms")
	]])
end

T["start"]["refuses a count another pending start reserved first"] = MiniTest.new_set({
	parametrize = { { "middleware" }, { "confirm" }, { "commands" }, { "worktree" } },
})

T["start"]["refuses a count another pending start reserved first"]["across an async step"] = function(gap)
	stub_pending_starts()
	local result = child.lua(
		[[
		Gap = ...
		local function start(key, extra)
			Terms.start(Definition(key, vim.tbl_extend("force", { hidden = true, confirm = Gap == "confirm" }, extra or {})))
		end
		start("first", { instance_count = 7, on_failure = OnFailure("first") })
		start("reported", { instance_count = 7, on_failure = OnFailure("reported") })
		start("notified", { instance_count = 7 })
		Drain()
		Gap = nil
		start("again", { instance_count = 7, on_failure = OnFailure("again") })
		start("next")
		return { started = Started, failures = Failures, notified = Notified }
	]],
		{ gap }
	)
	MiniTest.expect.equality(result.started, { first = 7, next = 2 })
	MiniTest.expect.equality(
		result.failures,
		{ { key = "reported", reason = taken }, { key = "again", reason = taken } }
	)
	MiniTest.expect.equality(result.notified, { taken })
end

T["start"]["reports a reserved count from every caller that creates a term"] = function()
	stub_pending_starts()
	local result = child.lua([[
		HeldKey = "holder"
		Terms.start(Definition("holder", { instance_count = 7, hidden = true }))
		local picked = 0
		vim.ui.select = function(items, _, on_choice)
			picked = picked + 1
			on_choice(items[1])
		end
		local function query(key, extra)
			return Definition(key, vim.tbl_extend("force", { instance_count = 7, on_failure = OnFailure(key) }, extra or {}))
		end
		local function arg()
			error("a refused put must not run")
		end
		Terms.focus(query("focus"))
		Terms.toggle(query("toggle"))
		Terms.prepare(query("prepare"))
		Terms.restart(query("restart"))
		Terms.put(query("put"), arg)
		Terms.put(query("put-new"), arg, { new = true })
		Terms.focus({ key = "unhandled", cmd = "unhandled", cmd_expanded = true, instance_count = 7 })
		local function command(label, extra)
			return vim.tbl_extend("force", { key = "command", instance_count = 7, on_failure = OnFailure(label) }, extra or {})
		end
		Resolved = { command = Definition("command", { on_failure = OnFailure("item") }) }
		Terms.focus({ key = "command", instance_count = 7 })
		Resolved = { command = Definition("command") }
		Terms.focus(command("focus-command"))
		Terms.put(command("put-new-command"), arg, { new = true })
		Terms.focus(command("prompt-command", { prompt = "Select Command: " }))
		local before = picked
		Terms.run_or_raise(command("raise"))
		Terms.run_or_raise({ key = "command", instance_count = 7 })
		local after = picked
		vim.ui.select = function(items, _, on_choice)
			Resolved = {}
			Terms.start(Definition("late", { instance_count = 8, hidden = true }))
			on_choice(items[1])
		end
		Terms.run_or_raise(false, command("during-picker", { instance_count = 8 }))
		HeldKey = nil
		Drain()
		Terms.put(query("put-running"), arg, { new = true })
		return { started = Started, failures = Failures, notified = Notified, opened = after - before }
	]])
	MiniTest.expect.equality(result.started, { holder = 7, late = 8 })
	local failures = {}
	for _, key in ipairs({
		"focus",
		"toggle",
		"prepare",
		"restart",
		"put",
		"put-new",
		"item",
		"focus-command",
		"put-new-command",
		"prompt-command",
		"raise",
	}) do
		table.insert(failures, { key = key, reason = taken })
	end
	table.insert(failures, { key = "during-picker", reason = "Terminal instance 8 already exists" })
	table.insert(failures, { key = "put-running", reason = taken })
	MiniTest.expect.equality(result.failures, failures)
	MiniTest.expect.equality(result.notified, { taken, taken })
	MiniTest.expect.equality(result.opened, 0)
end

T["start"]["falls back to a free number when run_or_raise does not raise"] = function()
	stub_pending_starts()
	local started = child.lua([[
		HeldKey = "holder"
		Terms.start(Definition("holder", { instance_count = 7, hidden = true }))
		vim.ui.select = function(items, _, on_choice)
			on_choice(items[1])
		end
		Resolved = { command = Definition("command") }
		Terms.run_or_raise(false, { key = "command", instance_count = 7 })
		return Started
	]])
	MiniTest.expect.equality(started, { command = 2 })
end

T["start"]["starts a fork under its own number when the count names a reserved one"] = function()
	stub_pending_starts()
	local started = child.lua([[
		HeldKey = "holder"
		Terms.start(Definition("holder", { instance_count = 7, hidden = true }))
		local forking = Terms.fork(Definition("forked", { name = "forked" }))
		Terms.start(Definition("forked", { instance_count = 7, hidden = true }), forking)
		HeldKey = nil
		Drain()
		return Started
	]])
	MiniTest.expect.equality(started, { holder = 7, forked = 2 })
end

T["start"]["frees the number of a start that raises"] = MiniTest.new_set({
	parametrize = {
		{ "middleware after a replaced item" },
		{ "asynchronous middleware continuation" },
		{ "Term:new" },
		{ "cmd function" },
		{ "asynchronous cmd continuation" },
		{ "worktree continuation" },
	},
})

local function start_raising(source, reporting)
	stub_pending_starts()
	return child.lua(
		[[
		local source, reporting = ...
		local boom = { "boom" }
		local function raise()
			error(boom)
		end
		local Term = package.loaded["neoplane.terms.create_term"]
		local new = Term.new
		local extra = { hidden = true, on_failure = reporting and OnFailure("raising") or nil }
		local middlewares = package.loaded["neoplane.config"].middlewares
		if source == "middleware after a replaced item" then
			vim.list_extend(middlewares, { "replace", "raise" })
			package.loaded["neoplane.middlewares.replace"] = function(item)
				return vim.tbl_extend("force", {}, item)
			end
			package.loaded["neoplane.middlewares.raise"] = raise
		elseif source == "asynchronous middleware continuation" then
			Gap = "middleware"
			table.insert(middlewares, "raise")
			package.loaded["neoplane.middlewares.raise"] = raise
		elseif source == "Term:new" then
			Term.new = raise
		elseif source == "cmd function" then
			extra.cmd = raise
		elseif source == "asynchronous cmd continuation" then
			Term.new = raise
			extra.cmd = function(callback)
				table.insert(Pending, function()
					callback("raising")
				end)
			end
		elseif source == "worktree continuation" then
			Gap = "worktree"
			extra.artifact_dir = "/artifacts"
			package.loaded["neoplane.terms.artifacts.cwd"].link = raise
		end
		local ok, err = pcall(function()
			Terms.start(Definition("raising", extra))
			Drain()
		end)
		Gap, Pending = nil, {}
		Term.new = new
		package.loaded["neoplane.config"].middlewares = {}
		Terms.start(Definition("next", { hidden = true }))
		return {
			ok = ok,
			same_error = err == boom,
			boom = tostring(boom),
			started = Started,
			failures = Failures,
			notified = Notified,
		}
	]],
		{ source, reporting }
	)
end

T["start"]["frees the number of a start that raises"]["and raises the same error"] = function(source)
	local result = start_raising(source, false)
	MiniTest.expect.equality(result.ok, false)
	MiniTest.expect.equality(result.same_error, true)
	MiniTest.expect.equality(result.started, { next = 2 })
	MiniTest.expect.equality(result.failures, {})
	MiniTest.expect.equality(result.notified, {})
end

T["start"]["frees the number of a start that raises"]["and reports the error through on_failure"] = function(source)
	local result = start_raising(source, true)
	MiniTest.expect.equality(result.ok, true)
	MiniTest.expect.equality(result.started, { next = 2 })
	MiniTest.expect.equality(result.failures, { { key = "raising", reason = result.boom } })
	MiniTest.expect.equality(result.notified, {})
end

T["start"]["keeps the number of a term when an error follows its creation"] = function()
	stub_pending_starts()
	local result = child.lua([[
		package.loaded["neoplane.terms.create_term"].new = function(_, opts)
			Started[opts.cmd] = opts.instance_count
			return {
				focus = function()
					if opts.cmd == "raising" then
						error("boom", 0)
					end
				end,
				is_in_view = function() return false end,
			}
		end
		local ok = pcall(Terms.start, Definition("raising"))
		Terms.start(Definition("next", { hidden = true }))
		return { ok = ok, started = Started }
	]])
	MiniTest.expect.equality(result, { ok = false, started = { raising = 2, next = 3 } })
end

T["start"]["keeps a retaken number when a start that raised is resumed"] = MiniTest.new_set({
	parametrize = { { false }, { true } },
})

T["start"]["keeps a retaken number when a start that raised is resumed"]["with or without on_failure"] = function(
	reporting
)
	stub_pending_starts()
	local result = child.lua(
		[[
		local reporting = ...
		local again, broken = nil, true
		local middlewares = package.loaded["neoplane.config"].middlewares
		table.insert(middlewares, "raise")
		package.loaded["neoplane.middlewares.wait"] = function(item, continue)
			if item.key == "raising" then
				again = function()
					continue(item)
				end
				return
			end
			return item
		end
		package.loaded["neoplane.middlewares.raise"] = function(item)
			if broken and item.key == "raising" then
				error("boom", 0)
			end
			return item
		end
		local on_failure = reporting and OnFailure("raising") or nil
		Terms.start(Definition("raising", { hidden = true, on_failure = on_failure }))
		assert(pcall(again) == reporting)
		Terms.start(Definition("retaking", { hidden = true }))
		assert(pcall(again) == reporting)
		Terms.start(Definition("next", { hidden = true }))
		broken = false
		again()
		return { started = Started, failures = Failures, notified = Notified }
	]],
		{ reporting }
	)
	MiniTest.expect.equality(result.started, { retaking = 2, next = 3 })
	local taken = "Terminal instance 2 already exists"
	if reporting then
		local raised = { key = "raising", reason = "boom" }
		MiniTest.expect.equality(result.failures, { raised, raised, { key = "raising", reason = taken } })
		MiniTest.expect.equality(result.notified, {})
	else
		MiniTest.expect.equality(result.failures, {})
		MiniTest.expect.equality(result.notified, { taken })
	end
end

T["start"]["takes its freed number again when a raising step is retried"] = function()
	stub_pending_starts()
	local started = child.lua([[
		package.loaded["neoplane.middlewares.wait"] = function(item, continue)
			if not pcall(continue, item) then
				continue(item)
			end
		end
		local Term = package.loaded["neoplane.terms.create_term"]
		local new, broken = Term.new, true
		Term.new = function(term, opts)
			if broken then
				broken = false
				error("boom", 0)
			end
			return new(term, opts)
		end
		Terms.start(Definition("raising", { hidden = true }))
		Terms.start(Definition("next", { hidden = true }))
		return Started
	]])
	MiniTest.expect.equality(started, { raising = 2, next = 3 })
end

T["start"]["reports a refused command through the query's on_failure"] = MiniTest.new_set({
	parametrize = {
		{ "taken", taken },
		{ "taken after confirm", taken },
		{ "confirm", "the run was not confirmed" },
		{ "middleware", "middleware refused" },
		{ "worktree", "no worktree at /nowhere" },
	},
})

T["start"]["reports a refused command through the query's on_failure"]["when the command has its own or none"] = function(
	refusal,
	reason
)
	stub_pending_starts()
	local result = child.lua(
		[[
		local refusal = ...
		HeldKey = "holder"
		Terms.start(Definition("holder", { instance_count = 7, hidden = true }))
		Declined = refusal == "confirm"
		MiddlewareError = refusal == "middleware" and "middleware refused" or nil
		local count = vim.startswith(refusal, "taken") and 7 or nil
		for _, own in ipairs({ false, true }) do
			Resolved = {
				command = Definition("command", {
					cwd = refusal == "worktree" and "/nowhere" or "/tmp",
					confirm = refusal == "confirm" or refusal == "taken after confirm",
					on_failure = own and OnFailure("item") or nil,
				}),
			}
			Terms.start({ key = "command", instance_count = count, hidden = true, on_failure = OnFailure("query") })
		end
		return { started = Started, failures = Failures, notified = Notified }
	]],
		{ refusal }
	)
	MiniTest.expect.equality(result.started, {})
	MiniTest.expect.equality(
		result.failures,
		{ { key = "query", reason = reason }, { key = "query", reason = reason } }
	)
	MiniTest.expect.equality(result.notified, {})
end

T["start"]["does not call the query's on_failure when a command's job exits"] = function()
	stub_pending_starts()
	local result = child.lua([[
		Resolved = { command = Definition("command", { on_failure = OnFailure("item") }) }
		Terms.start({ key = "command", hidden = true, on_failure = OnFailure("query") })
		Exits.command(1, "exited")
		return { started = Started, failures = Failures }
	]])
	MiniTest.expect.equality(result.started, { command = 2 })
	MiniTest.expect.equality(result.failures, { { key = "item", reason = "exited" } })
end

T["failed create notification"] = MiniTest.new_set()

T["failed create notification"]["continues cleanup when formatting a cleanup error raises"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local events = {}
		package.loaded["neoplane.terms.term_panel"] = {
			open = function(_, subscribe) subscribe(function(event) table.insert(events, event.type) end) end,
		}
		local terms = require("neoplane.terms")
		terms.raise_panel()
		local active = require("neoplane.terms.artifacts.active")
		local detached = false
		active.subscribe(function()
			if active.has("/task") then error("create failed", 0) end
			detached = true
		end)
		active.subscribe_auto_steps(function()
			error(setmetatable({}, { __tostring = function() error("format failed", 0) end }), 0)
		end)
		local ok, err = pcall(terms.fork, {
			name = "failed", task_path = "/task", task_project = "project", auto_step = true,
		})
		assert(not ok and err == "create failed")
		assert(detached and vim.deep_equal(events, { "detach" }))
		assert(not active.has("/task") and active.auto_step_count() == 0)
		assert(terms.fork({ name = "next" }).instance_count == 2)
	]])
end

T["failed create notification"]["rolls back a fork even when cleanup listeners raise"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local notices, events, history = {}, {}, nil
		vim.notify = function(message) table.insert(notices, message) end
		package.loaded["neoplane.terms.term_panel"] = {
			open = function(h, subscribe)
				history = h
				subscribe(function(event) table.insert(events, event.type) end)
			end,
		}
		local terms = require("neoplane.terms")
		terms.raise_panel()
		local active = require("neoplane.terms.artifacts.active")
		local changes = 0
		active.subscribe(function()
			if active.has("/task") then error("create failed", 0) end
			changes = changes + 1
			error("detach failed", 0)
		end)
		active.subscribe_auto_steps(function() error("auto detach failed", 0) end)
		local ok, err = pcall(terms.fork, {
			name = "failed", cwd = "/tmp", task_path = "/task", task_project = "project", auto_step = true,
		})
		assert(not ok and err == "create failed")
		assert(not active.has("/task") and active.projects().project == nil and active.auto_step_count() == 0)
		assert(changes == 1 and #notices == 2)
		assert(#history.filter(function(item) return item.key == "failed" end) == 0)
		assert(vim.deep_equal(events, { "detach" }))
		local next_item = terms.fork({ name = "next", cwd = "/tmp" })
		assert(next_item.instance_count == 2)
	]])
end

T["failed create notification"]["removes auto registration and continues detach after its tracker raises"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local registered, notices, events = {}, {}, {}
		vim.notify = function(message) table.insert(notices, message) end
		package.loaded["neoplane.terms.artifacts.auto"] = {
			track = function(_, item)
				registered[item] = true
				error("create tracker", 0)
			end,
			rollback = function(item)
				registered[item] = nil
				error("detach tracker", 0)
			end,
		}
		package.loaded["neoplane.terms.term_panel"] = {
			open = function(_, subscribe) subscribe(function(event) table.insert(events, event.type) end) end,
		}
		local terms = require("neoplane.terms")
		terms.raise_panel()
		local ok, err = pcall(terms.fork, {
			name = "failed", task_path = "/task", task_project = "project", auto_launch = {},
		})
		assert(not ok and err == "create tracker" and next(registered) == nil)
		assert(not require("neoplane.terms.artifacts.active").has("/task"))
		assert(#notices == 1 and notices[1]:find("detach tracker", 1, true))
		assert(vim.deep_equal(events, { "detach" }))
		assert(terms.fork({ name = "next" }).instance_count == 2)
	]])
end

T["failed create notification"]["settles a real auto launch after a listener raises"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local notices = {}
		vim.notify = function(message) table.insert(notices, message) end
		local terms = require("neoplane.terms")
		local auto = require("neoplane.terms.artifacts.auto")
		local launch = { terminal = true, step = "plan", path = "/task" }
		local active = require("neoplane.terms.artifacts.active")
		active.add("/task", "project", {})
		local calls = 0
		auto.subscribe_auto(function() calls = calls + 1; error("auto listener", 0) end)
		local ok, err = pcall(terms.fork, {
			name = "failed", task_path = "/task", task_project = "project", auto_launch = launch,
		})
		assert(not ok and err == "auto listener")
		assert(launch.failed and active.has("/task"))
		assert(calls >= 2 and #notices >= 1)
		assert(terms.fork({ name = "next" }).instance_count == 2)
	]])
end

T["failed create notification"]["wipes an input buffer and frees its number"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		local history_module = require("neoplane.terms.history")
		local create_history = history_module.create_history
		local fail = false
		history_module.create_history = function(...)
			local history = create_history(...)
			local insert = history.insert
			history.insert = function(item)
				insert(item)
				if fail then error("input create", 0) end
			end
			return history
		end
		local events, history = {}, nil
		package.loaded["neoplane.terms.term_panel"] = {
			open = function(h, subscribe) history = h; subscribe(function(event) table.insert(events, event.type) end) end,
		}
		local terms = require("neoplane.terms")
		terms.raise_panel()
		local before = vim.api.nvim_get_current_win()
		fail = true
		local ok, err = pcall(terms.input, { prompt = "draft", on_submit = function() error("submitted") end })
		fail = false
		assert(not ok and err == "input create")
		assert(vim.api.nvim_get_current_win() == before)
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			assert(not vim.api.nvim_buf_get_name(buf):find("neoplane://input/", 1, true))
		end
		assert(#history.filter(function(item) return item.key == "input" end) == 0)
		assert(vim.deep_equal(events, { "detach" }))
		assert(terms.fork({ name = "next" }).instance_count == 2)
	]])
end

return T
