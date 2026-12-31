local setup = dofile("tests/neoplane/terms_setup.lua")
local child, T = setup.child, setup.T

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
		item = terms.panel_history.filter(function(candidate) return candidate.key == "agent" end)[1]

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

T["task tracking"]["keeps a task active from terminal creation until it detaches, busy until its job ends"] = function()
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
		local terms = require("neoplane.terms")
		terms.focus({})
		item = terms.panel_history.filter(function(candidate) return candidate.key == "plan" end)[1]
		assert(active.is_busy("/a/task.md"))
		send({ type = "status", value = "working" })
		assert(active.is_busy("/a/task.md"))
		item.auto_step = true
		send({ type = "create" })
		assert(active.auto_step_count() == 1)
		send({ type = "status", value = "failure" })
		assert(active.is_busy("/a/task.md") and active.auto_step_count() == 0)
		send({ type = "status", value = "success", ended = true })
		assert(active.has("/a/task.md") and not active.is_busy("/a/task.md"))
		send({ type = "create" })
		assert(active.is_busy("/a/task.md"))
		send({ type = "detach" })
		assert(not active.has("/a/task.md"))
	]])
end

T["browse"] = MiniTest.new_set()

for _, scenario in ipairs({ "no terminals", "no URLs", "detection disabled" }) do
	T["browse"]["notifies when there are no URLs: " .. scenario] = function()
		child.lua("scenario = " .. vim.inspect(scenario))
		child.lua(
			[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
			package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
			local root = vim.fn.tempname()
			vim.fn.mkdir(root, "p")
			require("neoplane").setup({
				dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
				commands = {},
				middlewares = {},
				detect_urls = scenario ~= "detection disabled",
			})
			local terms = require("neoplane.terms")
			if scenario ~= "no terminals" then
				local line = scenario == "no URLs" and "ready" or "http://localhost:3000/output"
				terms.start({ key = "test", cmd = "echo " .. line .. "; cat", cwd = root, hidden = true })
				assert(vim.wait(60000, function()
					for _, buf in ipairs(vim.api.nvim_list_bufs()) do
						if vim.bo[buf].buftype == "terminal" and vim.tbl_contains(vim.api.nvim_buf_get_lines(buf, 0, -1, false), line) then
							return true
						end
					end
				end, 10), "Timed out waiting for terminal output")
			end
			local notices, selections = {}, 0
			vim.notify = function(message, level) table.insert(notices, { message, level }) end
			vim.ui.select = function() selections = selections + 1 end
			terms.browse()
			result = { notices = notices, selections = selections }
			vim.fn.delete(root, "rf")
		]]
		)
		assert.same(
			{ notices = { { "No terminal URLs found", vim.log.levels.INFO } }, selections = 0 },
			child.lua_get("result")
		)
	end
end

T["browse"]["lists the URLs of terminals in every directory and opens the chosen one"] = function()
	child.lua([[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
		root = vim.fn.tempname()
		vim.fn.mkdir(root, "p")
		root = vim.uv.fs_realpath(root)
		local opened = {}
		require("neoplane").setup({
			dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
			rooter_patterns = { ".git" },
			commands = {},
			middlewares = {},
			detect_urls = true,
			browser = function(url)
				table.insert(opened, url)
			end,
		})
		-- Force the terminal to print its URLs before startup attaches the detector.
		vim.api.nvim_create_autocmd("TermOpen", {
			callback = function(event)
				assert(vim.wait(5000, function()
					local lines = vim.api.nvim_buf_get_lines(event.buf, 0, -1, false)
					return vim.tbl_contains(lines, "http://localhost:3000/one-d")
						or vim.tbl_contains(lines, "http://localhost:3000/two")
				end, 10), "Timed out waiting for URLs during TermOpen")
			end,
		})
		local terms = require("neoplane.terms")
		for _, key in ipairs({ "one", "two" }) do
			local cwd = vim.fs.joinpath(root, key)
			vim.fn.mkdir(cwd, "p")
			local cmd = key == "one" and "printf 'http://localhost:3000/one-a\nhttp://localhost:3000/one-b\nhttp://localhost:3000/one-c\nhttp://localhost:3000/one-d\n'; cat"
				or "echo http://localhost:3000/two; cat"
			terms.start({ key = key, display_name = key, cmd = cmd, cwd = cwd, hidden = true })
		end

		local entries = {}
		vim.ui.select = function(choices, opts, on_choice)
			entries = vim.tbl_map(opts.format_item, choices)
			on_choice(choices[#choices])
		end
		assert(vim.wait(60000, function()
			terms.browse()
			return #entries == 5
		end, 100), "Timed out")

		result = { entries = entries, opened = opened[#opened], root = root }
		vim.fn.delete(root, "rf")
	]])

	local result = child.lua_get("result")
	assert.same({
		"○ one:2" .. string.rep(" ", 15) .. " (" .. result.root .. "/one)  —  http://localhost:3000/one-a",
		"○ one:2" .. string.rep(" ", 15) .. " (" .. result.root .. "/one)  —  http://localhost:3000/one-b",
		"○ one:2" .. string.rep(" ", 15) .. " (" .. result.root .. "/one)  —  http://localhost:3000/one-c",
		"○ one:2" .. string.rep(" ", 15) .. " (" .. result.root .. "/one)  —  http://localhost:3000/one-d",
		"○ two:3" .. string.rep(" ", 15) .. " (" .. result.root .. "/two)  —  http://localhost:3000/two",
	}, result.entries)
	assert.same("http://localhost:3000/two", result.opened)
end

return T
