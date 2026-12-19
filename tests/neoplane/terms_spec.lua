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
		send({ type = "status", value = "success" })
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

return T
