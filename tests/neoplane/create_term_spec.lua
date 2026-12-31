local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				root = vim.fn.tempname()
				require("neoplane").setup({
					dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
					rooter_patterns = { ".git" },
				})
				function wait_for(predicate, timeout)
					assert(vim.wait(timeout or 5000, predicate, 10), "Timed out")
				end
				--- Returns a command that shows text on a line of its own, even when the terminal has echoed input before it.
				function show_line(text)
					return "printf '\\033[2K\\033[G" .. text .. "\\033[E'; cat"
				end
				function of_types(events, types)
					return vim.tbl_filter(function(event)
						return vim.tbl_contains(types, event.type)
					end, events)
				end
				function is_running(job_id)
					return vim.fn.jobwait({ job_id }, 0)[1] == -1
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["create_term"] = MiniTest.new_set()

T["create_term"]["hands off a delayed launch without changing its visibility, focus or mode"] = MiniTest.new_set({
	parametrize = { { "foreground hidden" }, { "unfocused split" }, { "background" }, { "background shown" } },
})

T["create_term"]["hands off a delayed launch without changing its visibility, focus or mode"]["with a real job"] = function(
	layout
)
	child.lua(
		[[
		local layout = ...
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		local background = vim.startswith(layout, "background")
		if layout == "unfocused split" or layout == "background shown" then
			require("neoplane").set_layout("split")
		end
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(vim.tbl_extend("force", {}, item)) end
		end
		local terms = require("neoplane.terms")
		editor = vim.api.nvim_get_current_win()
		vim.fn.mkdir(root, "p")
		terms.start({ key = "held", cmd = "pwd; cat", cwd = root, instance_count = 7, hidden = background })
		assert(release)
		function listed()
			return terms.panel_history.filter(function(item) return item.key == "held" end)
		end
		pending = listed()[1]
		assert(pending and pending.instance_count == 7 and pending.cwd == root)
		if background then
			assert(#vim.api.nvim_list_wins() == 1 and vim.api.nvim_get_current_win() == editor)
		end
		if layout == "background shown" then
			terms.focus({ instance_count = 7 })
		end
		if layout ~= "background" then
			blank = vim.api.nvim_get_current_buf()
			view = vim.api.nvim_get_current_win()
			assert(view ~= editor)
			assert(vim.deep_equal({ "" }, vim.api.nvim_buf_get_lines(blank, 0, -1, false)))
			assert(vim.bo[blank].buftype ~= "terminal")
		end
		if layout == "foreground hidden" then
			terms.toggle({ instance_count = 7 })
			assert(vim.api.nvim_get_current_win() == editor and #vim.fn.win_findbuf(blank) == 0)
			view = nil
		elseif view then
			vim.api.nvim_set_current_win(editor)
		end
	]],
		{ layout }
	)
	child.type_keys("i")
	child.lua([[
		assert(vim.api.nvim_get_mode().mode == "i")
		release()
		assert(vim.api.nvim_get_current_win() == editor and vim.api.nvim_get_mode().mode == "i")
		assert(listed()[1] == pending and #listed() == 1 and pending.instance_count == 7 and pending.cwd == root)
		local buffer = blank or vim.iter(vim.api.nvim_list_bufs()):find(function(buf)
			return vim.bo[buf].buftype == "terminal"
		end)
		assert(buffer and vim.bo[buffer].buftype == "terminal" and is_running(vim.b[buffer].terminal_job_id))
		assert(vim.deep_equal(vim.fn.win_findbuf(buffer), view and { view } or {}))
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), root)
		end)
		assert(vim.api.nvim_get_current_win() == editor and vim.api.nvim_get_mode().mode == "i")
	]])
	child.type_keys("<Esc>")
end

T["create_term"]["opens the blank term even when middleware runs the event loop before returning"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local saw_blank
		package.loaded["neoplane.middlewares.hold"] = function(item)
			wait_for(function() return host.current() ~= nil end)
			saw_blank = vim.bo[host.current().bufnr].buftype ~= "terminal"
			terms.toggle({ instance_count = 7 })
			return item
		end
		vim.fn.mkdir(root, "p")
		terms.start({ key = "held", cmd = "cat", cwd = root, instance_count = 7 })
		assert(saw_blank and not host.current())
		terms.read(7, { len = 1 }, function() vim.g.listed = true end)
		assert(vim.g.listed)
	]])
end

T["create_term"]["publishes a committed launch before checkout preparation but not before confirmation"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		local target = vim.fs.joinpath(root, "projects", "sample", "target")
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local confirm, checkout, failures
		local function listed()
			return terms.panel_history.filter(function(item) return item.key == "held" end)
		end
		package.loaded["neoplane.helpers.confirm"] = function(_, answer) confirm = answer end
		require("neoplane.helpers.ensure_dir").ensure_dir = function() error("unexpected cwd-dependent file open") end
		require("neoplane.git").ensure_worktree = function(cwd, continue)
			assert(cwd == target and not vim.uv.fs_stat(cwd))
			assert(#listed() == 1 and listed()[1].cwd == target and host.current())
			assert(not checkout)
			checkout = continue
		end
		local function start(confirmed)
			terms.start({ key = "held", cmd = "pwd; cat", cmd_expanded = true, cwd = target, confirm = confirmed,
				on_failure = function(_, reason) failures = reason end })
		end
		start(true)
		assert(#listed() == 0 and not host.current() and not checkout)
		confirm(false)
		assert(#listed() == 0 and not host.current() and not checkout and failures == "the run was not confirmed")
		start(true)
		confirm(true)
		local item = listed()[1]
		local blank = host.current().bufnr
		assert(item and item.cwd == target and vim.bo[blank].buftype ~= "terminal")
		start(false)
		assert(#listed() == 1 and failures == "a matching terminal is already preparing")
		vim.fn.mkdir(target, "p")
		checkout(true)
		wait_for(function() return vim.tbl_contains(vim.api.nvim_buf_get_lines(blank, 0, -1, false), target) end)
		assert(listed()[1] == item and host.current().bufnr == blank)
	]])
end

T["create_term"]["resolves a checkout-dependent command factory before committing a term"] = MiniTest.new_set({
	parametrize = { { "start" }, { "focus" }, { "prompt" }, { "raise" }, { "run" }, { "put" }, { "put new" } },
})

T["create_term"]["resolves a checkout-dependent command factory before committing a term"]["through query actions"] = function(
	action
)
	child.lua(
		[[
		local action = ...
		local config = require("neoplane.config")
		config.templates, config.middlewares = {}, {}
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local target = config.dirs.projects .. "/sample/feature"
		local release, factory_calls, checkout_preparations = nil, 0, 0
		config.commands = { chosen = function()
			factory_calls = factory_calls + 1
			if vim.uv.fs_stat(target) then
				return { cmd = show_line("factory-selected") }
			end
		end }
		require("neoplane.git").ensure_worktree = function(cwd, continue)
			assert(cwd == target)
			if vim.uv.fs_stat(cwd) then return continue(true) end
			checkout_preparations = checkout_preparations + 1
			release = continue
		end
		local query = { key = "chosen", cwd = target }
		vim.ui.select = function(items, _, choose)
			assert(#items == 1)
			choose(items[1])
		end
		if action == "prompt" then
			query.prompt = "Pick command"
			terms.focus(query)
		elseif action == "raise" or action == "run" then
			terms.run_or_raise(action == "raise", query)
		elseif action == "put" or action == "put new" then
			terms.put(query, "input", { new = action == "put new" })
		else
			terms[action](query)
		end
		assert(factory_calls == 0, "the factory ran before checkout discovery")
		assert(release and not host.current() and #terms.panel_history.filter(function() return true end) == 0)
		vim.fn.mkdir(target, "p")
		release(true)
		assert(factory_calls == 1 and checkout_preparations == 1 and host.current())
		local buffer = host.current().bufnr
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "factory-selected")
		end)
	]],
		{ action }
	)
end

T["create_term"]["keeps the typed count and template source through deferred discovery"] = function()
	child.lua([[
		local config = require("neoplane.config")
		terms = require("neoplane.terms")
		local target = config.dirs.projects .. "/sample/feature"
		local source = root .. "/source.lua"
		vim.api.nvim_buf_set_name(0, source)
		vim.bo.filetype = "lua"
		config.commands, config.middlewares, config.templates = {}, {}, { "counted" }
		package.loaded["neoplane.templates.counted"] = function(opts)
			assert(opts.cwd == target and opts.file == source and opts.filetype == "lua")
			return { { name = "counted", cmd = "echo counted-template; cat" } }
		end
		require("neoplane.git").ensure_worktree = function(cwd, continue)
			assert(cwd == target)
			if vim.uv.fs_stat(cwd) then return continue(true) end
			assert(not release)
			release = function()
				vim.fn.mkdir(cwd, "p")
				continue(true)
			end
		end
		vim.keymap.set("n", "<F8>", function() terms.focus({ key = "counted", cwd = target }) end)
	]])
	child.type_keys("7", "<F8>")
	child.lua([[
		local host = require("neoplane.terms.host")
		assert(release and not host.current())
		vim.cmd.enew()
		vim.api.nvim_buf_set_name(0, root .. "/other.txt")
		vim.bo.filetype = "text"
		release()
		local listed = terms.panel_history.filter(function(item) return item.instance_count == 7 end)
		assert(#listed == 1 and listed[1].key == "counted")
		local buffer = assert(host.current()).bufnr
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "counted-template")
		end)
	]])
end

T["create_term"]["commits a known configured command without evaluating unrelated factories"] = MiniTest.new_set({
	parametrize = { { "start" }, { "focus" }, { "put new" } },
})

T["create_term"]["commits a known configured command without evaluating unrelated factories"]["before checkout"] = function(
	action
)
	child.lua(
		[[
		local action = ...
		local config = require("neoplane.config")
		config.templates, config.middlewares = {}, {}
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local target = config.dirs.projects .. "/sample/feature"
		config.commands = {
			chosen = show_line("configured-command"),
			unrelated = function() error("an unrelated factory ran", 0) end,
		}
		local release
		require("neoplane.git").ensure_worktree = function(cwd, continue)
			assert(cwd == target and not vim.uv.fs_stat(cwd))
			assert(host.current())
			release = continue
		end
		local query = { key = "chosen", cwd = target }
		if action == "put new" then
			terms.put(query, "input", { new = true })
		else
			terms[action](query)
		end
		assert(release)
		local buffer = host.current().bufnr
		assert(vim.bo[buffer].buftype ~= "terminal")
		vim.fn.mkdir(target, "p")
		release(true)
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "configured-command")
		end)
		assert(host.current().bufnr == buffer)
	]],
		{ action }
	)
end

T["create_term"]["reports a command factory error before exposing a term"] = MiniTest.new_set({
	parametrize = { { "start" }, { "focus" }, { "prompt" }, { "raise" }, { "put new" }, { "deferred focus" } },
})

T["create_term"]["reports a command factory error before exposing a term"]["through query actions"] = function(action)
	child.lua(
		[[
		local action = ...
		local config = require("neoplane.config")
		config.commands = { chosen = function() error("factory exploded", 0) end }
		config.templates, config.middlewares = {}, {}
		vim.fn.mkdir(root, "p")
		local terms = require("neoplane.terms")
		local failures, release = {}
		if action == "deferred focus" then
			require("neoplane.git").ensure_worktree = function(_, continue) release = continue end
		end
		local function invoke(query)
			if action == "prompt" then
				query.prompt = "Pick command"
				terms.focus(query)
			elseif action == "raise" then
				terms.run_or_raise(true, query)
			elseif action == "put new" then
				terms.put(query, "input", { new = true })
			elseif action == "deferred focus" then
				terms.focus(query)
			else
				terms[action](query)
			end
		end
		invoke({ key = "chosen", cwd = root, on_failure = function(code, reason)
			assert(code == nil)
			table.insert(failures, reason)
		end })
		if action == "deferred focus" then
			assert(release and #failures == 0)
			release(true)
		end
		assert(vim.deep_equal(failures, { "factory exploded" }), vim.inspect(failures))
		assert(not require("neoplane.terms.host").current())
		assert(#terms.panel_history.filter(function() return true end) == 0)
		local query = { key = "chosen", cwd = root }
		local ok, err
		if action == "deferred focus" then
			invoke(query)
			ok, err = pcall(release, true)
		else
			ok, err = pcall(invoke, query)
		end
		assert(not ok and tostring(err):find("factory exploded", 1, true), tostring(err))
	]],
		{ action }
	)
end

T["create_term"]["discards pending sends but delivers the launch-triggering paste without raising a hidden view"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		vim.fn.mkdir(root, "p")
		local editor = vim.api.nvim_get_current_win()
		local source = root .. "/source.txt"
		vim.api.nvim_buf_set_name(0, source)
		terms.put({ key = "held", cmd = "cat", cwd = root, instance_count = 7 }, function(ctx)
			assert(ctx.file == source)
			return "launch-triggering paste\n"
		end)
		local blank = host.current().bufnr
		terms.put({ instance_count = 7 }, function() error("pending send was not discarded") end)
		terms.toggle({ instance_count = 7 })
		vim.api.nvim_buf_set_name(0, root .. "/different.txt")
		release()
		wait_for(function()
			return table.concat(vim.api.nvim_buf_get_lines(blank, 0, -1, false), "\n"):find("launch-triggering paste", 1, true)
		end)
		assert(not host.current() and vim.api.nvim_get_current_win() == editor)
	]])
end

T["create_term"]["drops a pending continuation and frees the blank term once"] = MiniTest.new_set({
	parametrize = {
		{ "kill" },
		{ "delete" },
		{ "kill during expansion" },
		{ "failure" },
		{ "wipe without events", false },
		{ "wipe without events", true },
		{ "unload and reload without events", false },
		{ "unload and reload without events", true },
	},
})

T["create_term"]["drops a pending continuation and frees the blank term once"]["without starting a late job"] = function(
	action,
	hidden
)
	child.lua(
		[[
		local action, hidden = ...
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		local release, jobs, detachments = nil, 0, 0
		local failures = {}
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function(err) continue(item, err) end
		end
		vim.api.nvim_create_autocmd("TermOpen", { callback = function() jobs = jobs + 1 end })
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local put = require("neoplane.put.init")
		local expand = put.expand_values
		put.expand_values = function(value, ctx)
			if value == "trigger during expansion" then
				terms.kill_in_dir(root)
				return "no job"
			end
			return expand(value, ctx)
		end
		terms.subscribe(function(event, item)
			if item.key == "held" and event.type == "detach" then detachments = detachments + 1 end
		end)
		vim.fn.mkdir(root, "p")
		local function start(key)
			terms.start({ key = key, cmd = "cat", cwd = root, instance_count = 7,
				env = key == "held" and action == "kill during expansion" and { EARLY = "trigger during expansion" } or nil,
				on_failure = function(code, reason) assert(code == nil); table.insert(failures, reason) end })
		end
		start("held")
		local blank = host.current().bufnr
		local resume = release
		if hidden then
			terms.toggle({ instance_count = 7 })
			assert(not host.current() and vim.api.nvim_buf_is_loaded(blank))
		end
		if action == "kill" then
			terms.kill_in_dir(root)
		elseif action == "delete" then
			vim.api.nvim_buf_delete(blank, { force = true })
		elseif action == "wipe without events" then
			vim.cmd("noautocmd bwipeout! " .. blank)
		elseif action == "unload and reload without events" then
			vim.cmd("noautocmd bunload! " .. blank)
			assert(not vim.api.nvim_buf_is_loaded(blank))
			vim.fn.bufload(blank)
			assert(vim.api.nvim_buf_is_loaded(blank))
		elseif action == "kill during expansion" then
			resume()
		else
			resume("preparation failed")
		end
		assert(not host.current())
		if action ~= "unload and reload without events" then
			assert(not vim.api.nvim_buf_is_valid(blank))
		end
		assert(#terms.panel_history.filter(function(item) return item.key == "held" end) == 0,
			"cancellation retained the term before its continuation resumed")
		config.middlewares = {}
		start("replacement")
		resume()
		resume("late failure")
		assert(jobs == 1 and detachments == 1, vim.inspect({ jobs, detachments, failures }))
		assert(vim.deep_equal(failures, action == "failure" and { "preparation failed" } or {}), vim.inspect(failures))
	]],
		{ action, hidden }
	)
end

T["create_term"]["uses the typed count of a preparing term instead of a mapping’s command key"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local terms = require("neoplane.terms")
		host = require("neoplane.terms.host")
		vim.fn.mkdir(root, "p")
		terms.start({ key = "held", cmd = "cat", cwd = root, instance_count = 7 })
		blank = host.current().bufnr
		vim.keymap.set("n", "<F3>", function() terms.toggle({ key = "shell" }) end)
		vim.keymap.set("n", "<F4>", function() terms.run_or_raise(true, { key = "shell" }) end)
		vim.keymap.set("n", "<F5>", function()
			terms.start({ key = "shell", cwd = root, on_failure = function(_, reason) collision = reason end })
		end)
		vim.ui.select = function() error("a counted raise opened a picker") end
	]])
	child.type_keys("7", "<F3>")
	child.lua([[assert(not host.current())]])
	child.type_keys("7", "<F4>")
	child.lua([[assert(host.current().bufnr == blank)]])
	child.type_keys("7", "<F5>")
	child.lua([[assert(collision == "Terminal instance 7 already exists" and host.current().bufnr == blank)]])
end

T["create_term"]["distinguishes preview cancellation in BufEnter from a failure"] = MiniTest.new_set({
	parametrize = { { "cancel" }, { "float swap" }, { "split swap" }, { "reported failure" }, { "raised failure" } },
})

T["create_term"]["distinguishes preview cancellation in BufEnter from a failure"]["for a committed artifact step"] = function(
	action
)
	child.lua(
		[[
		local action = ...
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local checkout_calls, failure, detachments = 0, nil, 0
		require("neoplane.git").ensure_project = function() checkout_calls = checkout_calls + 1 end
		terms.subscribe(function(event, item)
			if event.type == "detach" and item.key == "held" then detachments = detachments + 1 end
		end)
		local editor = vim.api.nvim_get_current_win()
		local layout = action:match("^(%a+) swap$")
		if layout then
			require("neoplane").set_layout(layout)
			vim.fn.mkdir(root, "p")
			terms.start({ key = "earlier", cmd = "cat", cwd = root })
		end
		vim.api.nvim_create_autocmd("BufEnter", { once = true, callback = function(event)
			if action == "cancel" or layout then
				vim.api.nvim_buf_delete(event.buf, { force = true })
			else
				error("preview failed", 0)
			end
		end })
		local ok, err = pcall(require("neoplane.terms.artifacts.commands").run, {
			name = "held", cmd = "cat", cwd = config.dirs.projects .. "/sample/branch",
			checkout_project = "sample", checkout_branch = "branch",
			on_failure = action == "reported failure" and function(_, reason) failure = reason end or nil,
		})
		if action == "raised failure" then
			assert(not ok and tostring(err):find("preview failed", 1, true), tostring(err))
		elseif action == "reported failure" then
			assert(ok and failure and failure:find("preview failed", 1, true), tostring(err))
		else
			assert(ok and not failure and vim.api.nvim_get_current_win() == editor, tostring(err))
		end
		assert(checkout_calls == 0 and detachments == 1 and not host.current())
		assert(#terms.panel_history.filter(function(item) return item.key == "held" end) == 0)
	]],
		{ action }
	)
end

T["create_term"]["a cancellation on first WinEnter closes only the partial host window"] = MiniTest.new_set({
	parametrize = { { "split" }, { "float" } },
})

T["create_term"]["a cancellation on first WinEnter closes only the partial host window"]["during a pending launch"] = function(
	layout
)
	child.lua(
		[[
		local layout = ...
		require("neoplane").set_layout(layout)
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		local release, reports = nil, 0
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local terms = require("neoplane.terms")
		local windows = vim.api.nvim_list_wins()
		local editor = vim.api.nvim_get_current_win()
		vim.fn.mkdir(root, "p")
		vim.api.nvim_create_autocmd("WinEnter", { once = true, callback = function()
			terms.kill_in_dir(root)
		end })
		terms.start({ key = "held", cwd = root, cmd = "cat", on_failure = function() reports = reports + 1 end })
		release()
		assert(reports == 0 and #terms.panel_history.filter(function() return true end) == 0)
		assert(vim.deep_equal(vim.api.nvim_list_wins(), windows), vim.inspect(vim.api.nvim_list_wins()))
		assert(vim.api.nvim_get_current_win() == editor)
	]],
		{ layout }
	)
end

T["create_term"]["a failure during initial BufWinEnter does not keep a partial host"] = MiniTest.new_set({
	parametrize = { { "split", false }, { "float", false }, { "split", true }, { "float", true } },
})

T["create_term"]["a failure during initial BufWinEnter does not keep a partial host"]["unless the autocmd replaced its buffer"] = function(
	layout,
	replaces
)
	child.lua(
		[[
		local layout, replaces = ...
		require("neoplane").set_layout(layout)
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "hold" }
		local release, reports = nil, {}
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local editor = vim.api.nvim_get_current_win()
		local original = vim.api.nvim_win_get_buf(editor)
		local replacement = vim.api.nvim_create_buf(true, true)
		local partial
		vim.fn.mkdir(root, "p")
		vim.api.nvim_create_autocmd("BufWinEnter", { once = true, callback = function()
			partial = vim.api.nvim_get_current_win()
			assert(partial ~= editor)
			if replaces then
				vim.api.nvim_win_set_buf(partial, replacement)
			end
			error("Window was closed immediately", 0)
		end })
		terms.start({ key = "held", cwd = root, cmd = "cat",
			on_failure = function(_, reason) table.insert(reports, reason) end })
		release()
		assert(#reports == 1 and reports[1]:find("BufWinEnter Autocommands", 1, true)
			and reports[1]:find("Window was closed immediately", 1, true), vim.inspect(reports))
		assert(not host.current() and #terms.panel_history.filter(function() return true end) == 0)
		assert(vim.api.nvim_get_current_win() == editor and vim.api.nvim_win_get_buf(editor) == original)
		if replaces then
			assert(vim.api.nvim_win_get_buf(partial) == replacement)
			assert(#vim.api.nvim_list_wins() == 2)
		else
			assert(not vim.api.nvim_win_is_valid(partial) and #vim.api.nvim_list_wins() == 1)
		end
	]],
		{ layout, replaces }
	)
end

T["create_term"]["continues a launch hidden when an autocmd successfully takes away its preview"] = MiniTest.new_set({
	parametrize = {
		{ "split", "WinEnter", "close" },
		{ "float", "WinEnter", "close" },
		{ "split", "BufWinEnter", "close" },
		{ "float", "BufWinEnter", "close" },
		{ "split", "BufWinEnter", "delete" },
		{ "float", "BufWinEnter", "delete" },
		{ "split", "WinEnter", "replace" },
		{ "float", "WinEnter", "replace" },
		{ "split", "BufEnter", "close" },
		{ "float", "BufEnter", "close" },
		{ "split", "BufEnter", "replace" },
		{ "float", "BufEnter", "replace" },
	},
})

T["create_term"]["continues a launch hidden when an autocmd successfully takes away its preview"]["with a real job"] = function(
	layout,
	event,
	action
)
	child.lua(
		[[
		local layout, event, action = ...
		require("neoplane").set_layout(layout)
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local editor = vim.api.nvim_get_current_win()
		vim.fn.mkdir(root, "p")
		if event == "BufEnter" then
			terms.start({ key = "earlier", cwd = root, cmd = "cat" })
			vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = host.current().bufnr })
		end
		local release, reports, blank, taken = nil, {}, nil, nil
		config.middlewares = { "hold" }
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local replacement = vim.api.nvim_create_buf(true, true)
		vim.api.nvim_create_autocmd(event, { once = true, nested = true, callback = function()
			taken = vim.api.nvim_get_current_win()
			blank = vim.api.nvim_win_get_buf(taken)
			assert(taken ~= editor and vim.bo[blank].buftype ~= "terminal")
			if action == "close" then
				vim.api.nvim_win_close(taken, true)
			elseif action == "delete" then
				vim.api.nvim_buf_delete(blank, { force = true })
			else
				vim.api.nvim_win_set_buf(taken, replacement)
			end
		end })
		terms.start({ key = "held", cwd = root, cmd = "echo handoff-kept; cat", instance_count = 7,
			on_failure = function(_, reason) table.insert(reports, reason) end })
		vim.wait(25)
		local function listed()
			return terms.panel_history.filter(function(item) return item.key == "held" end)[1]
		end
		if action == "delete" then
			release()
			assert(not vim.api.nvim_buf_is_valid(blank) and not listed() and #reports == 0)
			assert(#vim.api.nvim_list_wins() == 1 and not host.current())
			return
		end
		local pending = listed()
		assert(pending and pending.status == "preparing" and release and #reports == 0, vim.inspect(reports))
		local focused = vim.api.nvim_get_current_win()
		local mode = vim.api.nvim_get_mode().mode
		release()
		assert(listed() == pending and pending.instance_count == 7 and #reports == 0)
		assert(vim.api.nvim_get_current_win() == focused and vim.api.nvim_get_mode().mode == mode and not host.current())
		if action == "close" then
			assert(not vim.api.nvim_win_is_valid(taken) and #vim.api.nvim_list_wins() == 1)
		else
			assert(vim.api.nvim_win_get_buf(taken) == replacement and #vim.api.nvim_list_wins() == 2)
		end
		assert(vim.bo[blank].buftype == "terminal" and #vim.fn.win_findbuf(blank) == 0)
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(blank, 0, -1, false), "handoff-kept")
		end)
	]],
		{ layout, event, action }
	)
end

T["create_term"]["a nested focus during first BufWinEnter keeps only its own host"] = MiniTest.new_set({
	parametrize = { { "split", false }, { "float", false }, { "split", true }, { "float", true } },
})

T["create_term"]["a nested focus during first BufWinEnter keeps only its own host"]["without closing a replacement"] = function(
	layout,
	replaces
)
	child.lua(
		[[
		local layout, replaces = ...
		require("neoplane").set_layout(layout)
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		local terms = require("neoplane.terms")
		local host = require("neoplane.terms.host")
		local editor = vim.api.nvim_get_current_win()
		vim.fn.mkdir(root, "p")
		terms.start({ key = "other", cwd = root, cmd = "cat", instance_count = 8, hidden = true })
		local release, reports = nil, {}
		config.middlewares = { "hold" }
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		local replacement = vim.api.nvim_create_buf(true, true)
		local partial, blank, winner
		vim.api.nvim_create_autocmd("BufWinEnter", { once = true, nested = true, callback = function()
			partial = vim.api.nvim_get_current_win()
			blank = vim.api.nvim_win_get_buf(partial)
			assert(partial ~= editor and vim.bo[blank].buftype ~= "terminal")
			if replaces then
				vim.api.nvim_win_set_buf(partial, replacement)
			end
			terms.focus({ instance_count = 8 })
			winner = assert(host.current())
		end })
		terms.start({ key = "held", cwd = root, cmd = "echo nested-handoff; cat", instance_count = 7,
			on_failure = function(_, reason) table.insert(reports, reason) end })
		assert(#reports == 0 and host.current() == winner and winner.window ~= partial and release, vim.inspect(reports))
		if replaces then
			assert(#vim.api.nvim_list_wins() == 3 and vim.api.nvim_win_get_buf(partial) == replacement)
		else
			assert(#vim.api.nvim_list_wins() == 2 and not vim.api.nvim_win_is_valid(partial), vim.inspect(vim.api.nvim_list_wins()))
		end
		local focused = vim.api.nvim_get_current_win()
		release()
		assert(host.current() == winner and vim.api.nvim_get_current_win() == focused and #reports == 0)
		assert(vim.bo[blank].buftype == "terminal" and #vim.fn.win_findbuf(blank) == 0)
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(blank, 0, -1, false), "nested-handoff")
		end)
	]],
		{ layout, replaces }
	)
end

T["create_term"]["a failed template provider cannot publish a command from its scheduled callback"] = MiniTest.new_set({
	parametrize = {
		{ "start", true },
		{ "prompt", true },
		{ "put", true },
		{ "start", false },
		{ "prompt", false },
		{ "put", false },
	},
})

T["create_term"]["a failed template provider cannot publish a command from its scheduled callback"]["after the failure is reported"] = function(
	action,
	handled
)
	child.lua(
		[[
		local action, handled = ...
		local terms = require("neoplane.terms")
		local config = require("neoplane.config")
		config.commands, config.middlewares, config.templates = {}, {}, { "failing" }
		local selected, reports, called = 0, {}, false
		vim.fn.mkdir(root, "p")
		package.loaded["neoplane.templates.failing"] = function(_, done)
			vim.schedule(function()
				done({ { name = "chosen", cmd = "cat" } })
				called = true
			end)
			error("provider failed after scheduling", 0)
		end
		vim.ui.select = function(items, _, choose)
			selected = selected + 1
			choose(items[1])
		end
		local function launch()
			local query = { key = "chosen", cwd = root, on_failure = handled and function(code, reason)
				assert(code == nil)
				table.insert(reports, reason)
				assert(vim.wait(1000, function() return called end, 5))
			end or nil }
			if action == "prompt" then
				query.prompt = "Select Command"
				terms.focus(query)
			elseif action == "put" then
				terms.put(query, "input", { new = true })
			else
				terms.start(query)
			end
		end
		local ok, err = pcall(launch)
		assert(ok == handled and (ok or tostring(err):find("provider failed after scheduling", 1, true)), tostring(err))
		wait_for(function() return called end)
		assert(vim.deep_equal(reports, handled and { "provider failed after scheduling" } or {}), vim.inspect(reports))
		assert(selected == 0 and not require("neoplane.terms.host").current())
		assert(#terms.panel_history.filter(function() return true end) == 0)
	]],
		{ action, handled }
	)
end

T["create_term"]["rechecks the checkout before a committed launch starts"] = MiniTest.new_set({
	parametrize = {
		{ "picker", "removed" },
		{ "picker", "ready" },
		{ "picker", "in flight" },
		{ "picker", "in flight fails" },
		{ "artifact", "in flight" },
		{ "artifact", "in flight fails" },
	},
})

T["create_term"]["rechecks the checkout before a committed launch starts"]["using real Git worktrees"] = function(
	entry,
	mode
)
	child.lua(
		[[
		local entry, mode = ...
		local inflight = vim.startswith(mode, "in flight")
		local fails = mode == "in flight fails"
		local config = require("neoplane.config")
		local terms = require("neoplane.terms")
		local repo = config.dirs.projects .. "/sample/main"
		local target = config.dirs.projects .. "/sample/feature"
		local function run(args)
			local result = vim.system(vim.list_extend({ "git", "-C", repo }, args), { text = true }):wait()
			assert(result.code == 0, result.stderr)
		end
		vim.fn.mkdir(repo, "p")
		run({ "init", "-b", "main" })
		run({ "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Test" })
		run({ "worktree", "add", "-b", "feature", target })
		config.default_branches, config.middlewares, config.templates = { "main" }, {}, {}
		config.commands = { chosen = function() return "pwd; cat" end }
		local release, attempted
		if inflight then
			local system = require("neoplane.helpers.system")
			package.loaded["neoplane.helpers.system"] = function(cmd, opts, done)
				return system(cmd, opts, function(result, err)
					if cmd[1] == "git" and cmd[4] == "worktree" and cmd[5] == "add" then
						assert(not release)
						release = function() done(result, err) end
					else
						done(result, err)
					end
				end)
			end
		end
		local ensure_worktree = require("neoplane.git").ensure_worktree
		local select, reports = nil, {}
		vim.ui.select = function(items, _, choose)
			assert(#items == 1)
			select = function() choose(items[1]) end
		end
		local function recreate()
			run({ "worktree", "remove", target })
			assert(not vim.uv.fs_stat(target))
			if inflight then
				if fails then
					local hook = repo .. "/.git/hooks/post-checkout"
					vim.fn.writefile({ "#!/bin/sh", "exit 1" }, hook)
					assert(vim.uv.fs_chmod(hook, 493))
				end
				ensure_worktree(target, function(ok) attempted = ok end)
				wait_for(function() return release ~= nil end)
				assert(vim.uv.fs_stat(target), "Git did not leave its new worktree on disk")
			end
		end
		local function report(_, reason) table.insert(reports, reason) end
		if entry == "picker" then
			terms.focus({ key = "chosen", cwd = target, prompt = "Select Command", on_failure = report })
			assert(select and #terms.panel_history.filter(function() return true end) == 0)
			if mode ~= "ready" then recreate() end
			select()
		else
			local source = root .. "/source.md"
			vim.fn.writefile({ "Task" }, source)
			local frontmatter = require("neoplane.helpers.frontmatter")
			local update = frontmatter.update
			frontmatter.update = function(...)
				update(...)
				recreate()
			end
			require("neoplane.terms.artifacts.commands").run({ name = "chosen", cwd = target, cmd = "pwd; cat",
				checkout_project = "sample", checkout_branch = "feature", step_source = source, step_label = "Choose",
				on_failure = report })
		end
		if inflight then
			local pending = terms.panel_history.filter(function() return true end)[1]
			assert(pending and pending.status == "preparing" and attempted == nil and #reports == 0, vim.inspect(reports))
			release()
			assert(attempted == not fails)
		end
		if fails then
			wait_for(function() return #reports > 0 end)
			assert(vim.deep_equal(reports, { "no worktree at " .. target }), vim.inspect(reports))
			assert(#terms.panel_history.filter(function() return true end) == 0)
			assert(not require("neoplane.terms.host").current())
			return
		end
		wait_for(function()
			local shown = require("neoplane.terms.host").current()
			return shown and vim.tbl_contains(vim.api.nvim_buf_get_lines(shown.bufnr, 0, -1, false), target)
		end)
		assert(#reports == 0)
	]],
		{ entry, mode }
	)
end

T["create_term"]["shows processing during ordinary completion without changing outcomes or working callbacks"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		local terms = require("neoplane.terms")
		local format = require("neoplane.terms.format_item").format_item(false)
		local calls = {}
		config.on_status = function(item) table.insert(calls, item.status) end
		config.on_working_change = function(working) table.insert(calls, working) end
		local function listed()
			return terms.panel_history.filter(function(item) return item.key == "held" end)[1]
		end
		vim.fn.mkdir(root, "p")
		terms.start({ key = "held", cmd = "read -r line; echo complete", cwd = root, hidden = true, osc_status = true,
			on_success = function(output)
				assert(listed().status == "success" and vim.startswith(format(listed()), "◌ "))
				assert(not terms.has_working())
				assert(vim.tbl_contains(output.lines(10), "complete"))
				table.insert(calls, "success callback")
			end })
		local buffer = vim.iter(vim.api.nvim_list_bufs()):find(function(buf) return vim.bo[buf].buftype == "terminal" end)
		vim.api.nvim_exec_autocmds("TermRequest", { buffer = buffer, data = { sequence = "\27]7501;state=working\7" } })
		assert(listed().status == "working" and vim.startswith(format(listed()), "● ") and terms.has_working())
		vim.api.nvim_chan_send(vim.b[buffer].terminal_job_id, "\n")
		wait_for(function() return #calls == 5 end)
		assert(vim.deep_equal(calls, { true, "working", false, "success", "success callback" }), vim.inspect(calls))
		assert(vim.startswith(format(listed()), "✔ "))
	]])
end

for _, mode in ipairs({ "default", false, true }) do
	T["create_term"]["URL detection: " .. tostring(mode)] = function()
		child.lua("detect_urls = " .. (mode == "default" and "nil" or tostring(mode)))
		child.lua([[
			local events = {}
			local work_started = false
			local timer_start = vim.fn.timer_start
			vim.fn.timer_start = function(...)
				work_started = true
				return timer_start(...)
			end
			local get_lines = vim.api.nvim_buf_get_lines
			vim.api.nvim_buf_get_lines = function(...)
				work_started = true
				return get_lines(...)
			end
			local instance = require("neoplane.terms.create_term"):new({
				cmd = [==[read line; printf '\033]8;;https://example.com/link\007link\033]8;;\007\nhttp://localhost:3000/output\n'; cat]==],
				detect_urls = detect_urls,
			}, function(event)
				table.insert(events, event)
			end, true)
			vim.api.nvim_chan_send(instance.terminal.job_id, "\n")
			wait_for(function()
				return vim.tbl_contains(get_lines(instance.terminal.bufnr, 0, -1, false), "http://localhost:3000/output")
			end, 60000)
			if detect_urls then
				wait_for(function() return #of_types(events, { "url" }) >= 2 end, 60000)
			else
				vim.wait(400)
			end
			result = {
				urls = of_types(events, { "url" }),
				work_started = work_started,
			}
		]])

		assert.same({
			urls = mode == true and {
				{ type = "url", value = "https://example.com/link" },
				{ type = "url", value = "http://localhost:3000/output" },
			} or {},
			work_started = mode == true,
		}, child.lua_get("result"))
	end
end

T["create_term"]["reports process exit status"] = function()
	child.lua([[local events = {}
		local Term = require("neoplane.terms.create_term")
		for _, cmd in ipairs({ "exit 0", "exit 1" }) do
			Term:new({ cmd = cmd }, function(event)
				table.insert(events, event)
			end, true)
			local count = #events
			wait_for(function() return #events > count end)
		end
		result = events
	]])

	assert.same({
		{ type = "status", value = "success", ended = true },
		{ type = "status", value = "failure", ended = true },
	}, child.lua_get("result"))
end

for _, case in ipairs({
	{ policy = nil, cmd = "exit 0", kept = true },
	{ policy = nil, cmd = "exit 1", kept = true },
	{ policy = "keep_on_error", cmd = "exit 0", kept = false },
	{ policy = "keep_on_error", cmd = "exit 1", kept = true },
	{ policy = "close", cmd = "exit 1", kept = false },
	{ policy = "keep", cmd = "exit 0", kept = true },
}) do
	T["create_term"]["exit policy " .. tostring(case.policy) .. " after " .. case.cmd] = function()
		child.lua(([[
			local status
			local instance = require("neoplane.terms.create_term"):new({ cmd = %q, exit_policy = %s }, function(event)
				if event.type == "status" then
					status = event.value
				end
			end)
			instance:focus()
			local bufnr = instance.terminal.bufnr
			wait_for(function() return status ~= nil end)
			vim.wait(50)
			result = { kept = vim.api.nvim_buf_is_valid(bufnr), open = instance.terminal:is_open() }
		]]):format(case.cmd, case.policy and string.format("%q", case.policy) or "nil"))

		assert.same({ kept = case.kept, open = case.kept }, child.lua_get("result"))
	end
end

T["create_term"]["reports whether its terminal is in view"] = function()
	child.lua([[local instance = require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)
		local function in_view()
			return instance:is_in_view() == true
		end
		result = { in_view() }
		instance:focus()
		table.insert(result, in_view())
		vim.api.nvim_exec_autocmds("FocusLost", {})
		table.insert(result, in_view())
		vim.api.nvim_exec_autocmds("FocusGained", {})
		table.insert(result, in_view())
		instance:toggle()
		table.insert(result, in_view())
	]])

	assert.same({ false, true, false, true, false }, child.lua_get("result"))
end

T["create_term"]["passes OSC notifications to the configured notifier"] = function()
	child.lua([[local notification
		require("neoplane.terms.create_term"):new(
			{ cmd = [==[printf '\033]777;notify;Build;Finished\007'; cat]==] },
			function() end,
			true,
			nil,
			function(title, message)
				notification = { title, message }
			end
		)
		wait_for(function() return notification ~= nil end)
		result = notification
	]])

	assert.same({ "Build", "Finished" }, child.lua_get("result"))
end

local closed_file_fixture = [[
	package.loaded["neoplane.helpers.ensure_dir"] = nil
	require("neoplane.config").default_branches = { "main" }
	require("neoplane.config").open_files_do_not_replace_types = {}
	vim.api.nvim_create_autocmd("BufEnter", {
		callback = function()
			require("neoplane.rooter").on_buf_enter()
		end,
	})
	dir = vim.fs.joinpath(root, "projects", "sample", "feature")
	elsewhere = vim.fs.joinpath(root, "projects", "sample", "main")
	for _, checkout in ipairs({ dir, elsewhere }) do
		vim.fn.mkdir(vim.fs.joinpath(checkout, ".git"), "p")
	end
	vim.fn.writefile({ "closed" }, vim.fs.joinpath(dir, "closed.txt"))
	vim.fn.writefile({ "shown" }, vim.fs.joinpath(elsewhere, "shown.txt"))
	vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
	closed = vim.api.nvim_get_current_buf()
	vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(elsewhere, "shown.txt")))
	shown = vim.api.nvim_get_current_buf()
	vim.cmd.bdelete(closed)
	vim.v.oldfiles = { vim.fs.joinpath(dir, "closed.txt") }
	vim.cmd.vsplit()
	file_win = vim.api.nvim_get_current_win()
	function report_dir(instance, path)
		vim.api.nvim_exec_autocmds("TermRequest", {
			buffer = instance.terminal.bufnr,
			data = { sequence = "\27]7;file://localhost" .. path .. "\7" },
		})
	end
	function wait_while_detaching(action)
		local bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(bufnr, false, {
			on_detach = function()
				action()
				vim.wait(50)
			end,
		})
		vim.api.nvim_buf_delete(bufnr, { force = true })
	end
	function layout()
		return {
			current = vim.api.nvim_get_current_win(),
			cwd = vim.fn.getcwd(),
			wins = vim.tbl_map(function(win)
				return { win = win, buf = vim.api.nvim_win_get_buf(win) }
			end, vim.api.nvim_tabpage_list_wins(0)),
		}
	end
]]

T["create_term"]["a prepared terminal leaves windows, focus and the working directory alone"] = function()
	child.lua(closed_file_fixture .. [[
		local before = layout()
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir }, function() end, true)
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		local after = layout()
		assert(vim.deep_equal(after, before), vim.inspect({ before = before, after = after }))
		assert(not vim.api.nvim_buf_is_loaded(closed))
	]])
end

T["create_term"]["a focused terminal opens a closed file of its directory as before"] = function()
	child.lua(closed_file_fixture .. [[
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir }, function() end)
		instance:focus()
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		assert(vim.api.nvim_win_get_buf(file_win) == closed)
		assert(vim.fn.getcwd() == dir, vim.fn.getcwd())
		assert(instance.terminal:is_open())
		assert(vim.api.nvim_get_current_win() == instance.terminal.window)
	]])
end

T["create_term"]["a terminal focused right before a callback waits while a buffer detaches opens a closed file afterwards"] = function()
	child.lua(closed_file_fixture .. [[
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir }, function() end)
		instance:focus()
		wait_while_detaching(function() end)
		wait_for(function() return vim.api.nvim_win_get_buf(file_win) == closed end)
		assert(vim.api.nvim_get_current_win() == instance.terminal.window)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["create_term"]["keeps a newly opened float terminal shown and focused while attaching"] = function()
	child.lua([[local ensured = false
		vim.cmd.vsplit()
		local file_win = vim.api.nvim_get_current_win()
		package.loaded["neoplane.helpers.ensure_dir"].ensure_dir = function()
			vim.api.nvim_set_current_win(file_win)
			ensured = true
		end

		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)
		instance:focus()
		wait_for(function() return ensured end)
		vim.wait(50)
		result = {
			open = instance.terminal:is_open(),
			focused = vim.api.nvim_get_current_win() == instance.terminal.window,
		}
	]])

	assert.same({ open = true, focused = true }, child.lua_get("result"))
end

T["create_term"]["an OSC 7 directory change of a visible terminal opens its file and keeps the focus"] = function()
	child.lua(closed_file_fixture .. [[
		vim.cmd.badd(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
		local cwd_events = {}
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = elsewhere }, function(event)
			if event.type == "cwd" then
				table.insert(cwd_events, event.value)
			end
		end)
		instance:focus()
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		report_dir(instance, dir)
		wait_for(function() return vim.api.nvim_win_get_buf(file_win) == closed end)
		assert(vim.deep_equal(cwd_events, { dir }), vim.inspect(cwd_events))
		assert(vim.fn.getcwd() == dir, vim.fn.getcwd())
		assert(vim.api.nvim_get_current_win() == instance.terminal.window)
	]])
end

T["create_term"]["an OSC 7 directory change opens its file after a callback waited while a buffer detached"] = function()
	child.lua(closed_file_fixture .. [[
		vim.cmd.badd(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = elsewhere }, function() end)
		instance:focus()
		vim.wait(50)
		wait_while_detaching(function() report_dir(instance, dir) end)
		wait_for(function() return vim.api.nvim_win_get_buf(file_win) == closed end)
		assert(vim.api.nvim_get_current_win() == instance.terminal.window)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["create_term"]["an OSC 7 directory change of a hidden terminal leaves windows, focus and the working directory alone"] = function()
	child.lua(closed_file_fixture .. [[
		vim.cmd.badd(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
		local cwd_events = {}
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = elsewhere }, function(event)
			if event.type == "cwd" then
				table.insert(cwd_events, event.value)
			end
		end, true)
		wait_for(function() return instance.attached_bufnr ~= nil end)
		local before = layout()
		report_dir(instance, dir)
		vim.wait(50)
		local after = layout()
		assert(vim.deep_equal(after, before), vim.inspect({ before = before, after = after }))
		assert(instance.cwd == dir, instance.cwd)
		assert(vim.deep_equal(cwd_events, { dir }), vim.inspect(cwd_events))
	]])
end

T["create_term"]["a terminal hidden right after an OSC 7 directory change leaves the file window alone"] = function()
	child.lua(closed_file_fixture .. [[
		vim.cmd.badd(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = elsewhere }, function() end)
		instance:focus()
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		local buf = vim.api.nvim_win_get_buf(file_win)
		report_dir(instance, dir)
		instance:toggle()
		vim.wait(50)
		assert(not instance.terminal:is_open())
		assert(vim.api.nvim_win_get_buf(file_win) == buf)
		assert(vim.fn.getcwd() == elsewhere, vim.fn.getcwd())
	]])
end

local replaced_fixture = closed_file_fixture
	.. [[
	function open_term(opts)
		local instance = require("neoplane.terms.create_term"):new(opts, function() end)
		instance:focus()
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		vim.api.nvim_set_current_win(instance.terminal.window)
		return instance
	end
	mine = vim.fs.joinpath(elsewhere, "mine.txt")
	vim.fn.writefile({ "mine" }, mine)
	function replace_buffer()
		vim.cmd.edit(vim.fn.fnameescape(mine))
		vim.wait(50)
		mine_win = vim.api.nvim_get_current_win()
	end
	function assert_unchanged(before)
		local after = layout()
		assert(vim.deep_equal(after, before), vim.inspect({ before = before, after = after }))
	end
	function assert_mine_kept()
		assert(vim.api.nvim_win_is_valid(mine_win))
		assert(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(mine_win)) == mine)
	end
]]

for _, host_layout in ipairs({ "float", "split" }) do
	local function replaced(name, code)
		T["create_term"]["a terminal whose buffer was replaced in the " .. host_layout .. " host " .. name] = function()
			child.lua(
				("require('neoplane.config').terminal.layout = %q\n"):format(host_layout) .. replaced_fixture .. code
			)
		end
	end

	replaced(
		"is not in view",
		[[
			local instance = open_term({ cmd = "cat", cwd = elsewhere })
			assert(instance:is_in_view())
			replace_buffer()
			assert(not instance:is_in_view())
		]]
	)

	replaced(
		"leaves windows, focus and the working directory alone on an OSC 7 directory change",
		[[
			vim.cmd.badd(vim.fn.fnameescape(vim.fs.joinpath(dir, "closed.txt")))
			local instance = open_term({ cmd = "cat", cwd = elsewhere })
			replace_buffer()
			local before = layout()
			report_dir(instance, dir)
			vim.wait(50)
			assert(instance.cwd == dir, instance.cwd)
			assert_unchanged(before)
		]]
	)

	for _, policy in ipairs({ "keep", "close" }) do
		replaced(
			"restarts hidden, exit policy " .. policy,
			([[
				local instance = open_term({ cmd = "cat", cwd = dir, exit_policy = %q })
				replace_buffer()
				local before = layout()
				local first_job = instance.terminal.job_id
				instance:restart()
				wait_for(function() return instance.terminal.job_id ~= first_job end)
				vim.wait(50)
				assert(is_running(instance.terminal.job_id))
				assert_unchanged(before)
			]]):format(policy)
		)
	end

	for _, action in ipairs({ "focus", "toggle", "put" }) do
		replaced(
			"opens in a new host on " .. action,
			([[
				local instance = open_term({ cmd = "cat", cwd = elsewhere })
				replace_buffer()
				instance[%q](instance, "hello")
				local window = instance.terminal.window
				assert(window ~= mine_win)
				assert(vim.api.nvim_win_get_buf(window) == instance.terminal.bufnr)
				assert(vim.api.nvim_get_current_win() == window)
				assert_mine_kept()
			]]):format(action)
		)
	end

	replaced(
		"leaves the file window open when it is killed",
		[[
			local instance = open_term({ cmd = "cat", cwd = elsewhere })
			local bufnr = instance.terminal.bufnr
			replace_buffer()
			local before = layout()
			instance:kill()
			wait_for(function() return not vim.api.nvim_buf_is_valid(bufnr) end)
			assert_unchanged(before)
		]]
	)
end

T["create_term"]["retains OSC title and progress for status detection"] = function()
	child.lua([[local osc
		local scheduled = 0
		package.loaded["neoplane.terms.attach_term"] = {
			attach_term = function(_, _, _, evidence)
				osc = evidence
				return function() end, function()
					scheduled = scheduled + 1
				end
			end,
		}

		require("neoplane.terms.create_term"):new({
			cmd = [==[printf '\033]2;◐ Working\007\033]9;4;0;0\033\\\033]133;D;exit=17\007'; cat]==],
		}, function() end, true)
		wait_for(function() return scheduled == 3 end)
		result = { osc = osc, scheduled = scheduled }
	]])

	assert.same({
		osc = {
			title = "◐ Working",
			progress = "4;0;0",
			shell_phase = "finished",
			shell_exit_code = "17",
		},
		scheduled = 3,
	}, child.lua_get("result"))
end

T["create_term"]["sends strings as bracketed paste"] = function()
	child.lua([[local sent
		local chan_send = vim.api.nvim_chan_send
		vim.api.nvim_chan_send = function(job_id, str)
			sent = { job_id, str }
			return chan_send(job_id, str)
		end

		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)
		instance:put("@lua/example.lua ")
		wait_for(function() return sent ~= nil end)
		result = { sent_to_job = sent[1] == instance.terminal.job_id, str = sent[2] }
	]])

	assert.same({ sent_to_job = true, str = "\27[200~@lua/example.lua \27[201~" }, child.lua_get("result"))
end

T["create_term"]["ignores process exits while Neovim is shutting down"] = function()
	child.lua([[local events = {}
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", exit_policy = "restart" }, function(event)
			table.insert(events, event)
		end, true, 0)
		local job_id = instance.terminal.job_id
		vim.api.nvim_exec_autocmds("ExitPre", {})
		vim.fn.jobstop(job_id)
		vim.fn.jobwait({ job_id }, 1000)
		vim.wait(50)
		result = { statuses = of_types(events, { "status" }), respawned = instance.terminal.job_id ~= job_id }
	]])

	assert.same({ statuses = {}, respawned = false }, child.lua_get("result"))
end

T["create_term"]["reattaches status and URL detection when the exited buffer is replaced"] = function()
	child.lua([[local events = {}
		local instance = require("neoplane.terms.create_term"):new({
			cmd = [==[read line; printf 'http://localhost:3000/output\n'; read line]==],
			detect_urls = true,
			exit_policy = "keep_on_error",
		}, function(event)
			table.insert(events, event)
		end, true)
		local first_bufnr = instance.terminal.bufnr
		vim.api.nvim_chan_send(instance.terminal.job_id, "\n")
		wait_for(function() return #of_types(events, { "url" }) >= 1 end, 60000)
		vim.api.nvim_chan_send(instance.terminal.job_id, "\n")
		wait_for(function() return not vim.api.nvim_buf_is_valid(first_bufnr) end, 60000)
		instance:focus()
		wait_for(function() return instance.attached_bufnr == instance.terminal.bufnr and instance.terminal.bufnr ~= first_bufnr end, 60000)
		vim.api.nvim_chan_send(instance.terminal.job_id, "\n")
		wait_for(function() return #of_types(events, { "url" }) >= 2 end, 60000)
		result = {
			buffer_replaced = instance.terminal.bufnr ~= first_bufnr,
			events = of_types(events, { "url", "status", "detach", "create" }),
		}
	]])

	assert.same({
		buffer_replaced = true,
		events = {
			{ type = "url", value = "http://localhost:3000/output" },
			{ type = "status", value = "success", ended = true },
			{ type = "detach" },
			{ type = "create" },
			{ type = "url", value = "http://localhost:3000/output" },
		},
	}, child.lua_get("result"))
end

T["create_term"]["resets status and screen detection when manually restarted"] = function()
	child.lua([[local events = {}
		local reset_count = 0
		package.loaded["neoplane.terms.attach_term"] = {
			attach_term = function()
				return function()
					reset_count = reset_count + 1
				end
			end,
		}

		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", screen_manifest = {} }, function(event)
			table.insert(events, event)
		end, true)
		local first = { bufnr = instance.terminal.bufnr, job_id = instance.terminal.job_id }
		instance:restart()
		wait_for(function() return instance.terminal.job_id ~= first.job_id end)
		result = {
			events = events,
			reset_count = reset_count,
			old_job_running = is_running(first.job_id),
			new_job_running = is_running(instance.terminal.job_id),
			buffer_replaced = instance.terminal.bufnr ~= first.bufnr,
			visible = instance.terminal.window ~= nil,
		}
	]])

	assert.same({
		events = { { type = "status", value = "idle" }, { type = "create" } },
		reset_count = 1,
		old_job_running = false,
		new_job_running = true,
		buffer_replaced = true,
		visible = false,
	}, child.lua_get("result"))
end

for _, policy in ipairs({ "keep", "close" }) do
	T["create_term"]["reopens a visible terminal in the host after a manual restart, exit policy " .. policy] = function()
		child.lua(closed_file_fixture .. ([[
			local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir, exit_policy = %q }, function() end)
			instance:focus()
			wait_for(function() return instance.attached_bufnr ~= nil end)
			vim.wait(50)
			vim.api.nvim_win_set_buf(file_win, shown)
			vim.api.nvim_set_current_dir(elsewhere)
			local first = { bufnr = instance.terminal.bufnr, job_id = instance.terminal.job_id }
			instance:restart()
			wait_for(function() return instance.terminal.job_id ~= first.job_id end)
			local window = instance.terminal.window
			assert(not vim.api.nvim_buf_is_valid(first.bufnr))
			assert(is_running(instance.terminal.job_id))
			assert(vim.api.nvim_win_get_buf(window) == instance.terminal.bufnr)
			assert(vim.api.nvim_win_get_config(window).relative == "editor")
			assert(vim.api.nvim_get_current_win() == window)
			assert(vim.api.nvim_win_get_buf(file_win) == closed)
			assert(vim.fn.getcwd() == dir, vim.fn.getcwd())
		]]):format(policy))
	end
end

T["create_term"]["a terminal hidden while its manual restart is pending restarts hidden"] = function()
	child.lua(closed_file_fixture .. [[
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir }, function() end)
		instance:focus()
		wait_for(function() return instance.attached_bufnr ~= nil end)
		vim.wait(50)
		vim.api.nvim_win_set_buf(file_win, shown)
		vim.api.nvim_set_current_dir(elsewhere)
		local first_job = instance.terminal.job_id
		local jobstop = vim.fn.jobstop
		vim.fn.jobstop = function() end
		instance:restart()
		instance:toggle()
		local before = layout()
		assert(is_running(first_job))
		jobstop(first_job)
		wait_for(function() return instance.terminal.job_id ~= first_job end)
		vim.wait(50)
		local after = layout()
		assert(vim.deep_equal(after, before), vim.inspect({ before = before, after = after }))
		assert(is_running(instance.terminal.job_id))
		assert(not instance.terminal:is_open())
	]])
end

T["create_term"]["a manual restart of a hidden terminal leaves windows, focus and the working directory alone"] = function()
	child.lua(closed_file_fixture .. [[
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", cwd = dir }, function() end, true)
		wait_for(function() return instance.attached_bufnr ~= nil end)
		local before = layout()
		local first_job = instance.terminal.job_id
		instance:restart()
		wait_for(function() return instance.terminal.job_id ~= first_job end)
		vim.wait(50)
		local after = layout()
		assert(vim.deep_equal(after, before), vim.inspect({ before = before, after = after }))
		assert(is_running(instance.terminal.job_id))
		assert(not instance.terminal:is_open())
	]])
end

T["create_term"]["kill stops the job and deletes the buffer without restarting"] = function()
	child.lua([[local events = {}
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", exit_policy = "restart" }, function(event)
			table.insert(events, event)
		end)
		instance:focus()
		local first = { bufnr = instance.terminal.bufnr, job_id = instance.terminal.job_id }
		instance:kill()
		wait_for(function() return not vim.api.nvim_buf_is_valid(first.bufnr) end)
		vim.wait(50)
		result = {
			job_running = is_running(first.job_id),
			respawned = instance.terminal.job_id ~= first.job_id,
			buffer_cleared = instance.terminal.bufnr == nil,
			visible = instance.terminal.window ~= nil,
			windows = #vim.api.nvim_list_wins(),
			statuses = of_types(events, { "status" }),
		}
	]])

	assert.same({
		job_running = false,
		respawned = false,
		buffer_cleared = true,
		visible = false,
		windows = 1,
		statuses = { { type = "status", value = "killed", ended = true } },
	}, child.lua_get("result"))
end

T["create_term"]["kill and restart handle an exit that is still queued once"] = function()
	child.lua([[
		result = {}
		for _, request in ipairs({ "kill", "restart" }) do
			local calls, spawned = {}, 0
			local instance = require("neoplane.terms.create_term"):new({
				cmd = "exit 0",
				on_success = function() table.insert(calls, "success") end,
				on_failure = function(code) table.insert(calls, "failure " .. code) end,
			}, function() end, true)
			local on_create = instance.terminal.on_create
			instance.terminal.on_create = function(...)
				spawned = spawned + 1
				instance.on_success = nil
				return on_create(...)
			end
			vim.uv.sleep(100)
			vim.fn.system({ "sleep", "0.1" })
			instance[request](instance)
			vim.wait(200)
			result[request] = { calls = calls, spawned = spawned }
		end
	]])
	assert.same({
		kill = { calls = { "failure 0" }, spawned = 0 },
		restart = { calls = {}, spawned = 1 },
	}, child.lua_get("result"))
end

local requests_after_exit = {
	{ requests = {}, spawned = 1, creates = 0 },
	{ requests = { "kill" }, spawned = 0, creates = 0, failures = { 0 } },
	{ requests = { "reopen" }, spawned = 1, creates = 1 },
	{ requests = { "retire" }, spawned = 0, creates = 0 },
	{ requests = { "restart" }, spawned = 1, creates = 1 },
	{ requests = { "restart", "kill" }, spawned = 0, creates = 0, failures = { 0 } },
	{ requests = { "restart", "retire" }, spawned = 0, creates = 0 },
	{ requests = { "restart", "restart" }, spawned = 1, creates = 1 },
	{ requests = { "kill", "restart" }, spawned = 1, creates = 1, failures = { 0 } },
	{ requests = { "retire", "restart" }, spawned = 1, creates = 1 },
	{ requests = { "close", "restart" }, spawned = 1, creates = 1 },
	{ on_status = "kill", requests = {}, spawned = 0, creates = 0, failures = { 0 } },
	{ on_status = "retire", requests = {}, spawned = 0, creates = 0 },
	{ on_status = "restart", requests = {}, spawned = 1, creates = 1 },
	{ on_status = "kill", requests = { "restart" }, spawned = 1, creates = 1, failures = { 0 } },
	{ before_exit = "restart", requests = { "kill" }, spawned = 0, creates = 0, failures = { 0 } },
	{ before_exit = "restart", requests = { "retire" }, spawned = 0, creates = 0 },
	{ before_exit = "restart", requests = { "restart" }, spawned = 1, creates = 1 },
	{ before_exit = "retire", requests = { "restart" }, spawned = 1, creates = 1 },
	{ before_exit = "retire", requests = { "retire" }, spawned = 0, creates = 0 },
}
for _, case in ipairs(requests_after_exit) do
	local name = (case.before_exit and case.before_exit .. ", " or "")
		.. (case.on_status and case.on_status .. " from the status of the " or "")
		.. table.concat({ "exit", unpack(case.requests) }, ", ")
	T["create_term"]["the last request before a scheduled restart decides: " .. name] = function()
		child.lua(
			[[
			local case = ...
			local request = {
				kill = function(term) term:kill() end,
				retire = function(term) term:kill(true) end,
				restart = function(term) term:restart() end,
				close = function(term) vim.api.nvim_buf_delete(term.terminal.bufnr, { force = true }) end,
				reopen = function(term)
					vim.api.nvim_buf_delete(term.terminal.bufnr, { force = true })
					term:focus()
				end,
			}
			local failures, creates, spawned, exits = {}, 0, 0, 0
			local instance
			instance = require("neoplane.terms.create_term"):new({
				cmd = "read -r line; exit 1",
				exit_policy = "restart",
				on_failure = function(code) table.insert(failures, code) end,
			}, function(event)
				creates = creates + (event.type == "create" and 1 or 0)
				if case.on_status and event.value == "failure" then
					request[case.on_status](instance)
				end
			end, true, 0)
			local terminal = instance.terminal
			local on_exit, on_create = terminal.on_exit, terminal.on_create
			terminal.on_create = function(...)
				spawned = spawned + 1
				on_create(...)
			end
			terminal.on_exit = function(...)
				exits = exits + 1
				on_exit(...)
				if exits == 1 then
					for _, name in ipairs(case.requests) do
						request[name](instance)
					end
				end
			end
			vim.wait(20)
			if case.before_exit then
				request[case.before_exit](instance)
			else
				vim.api.nvim_chan_send(terminal.job_id, "\n")
			end
			wait_for(function() return exits > 0 end)
			vim.wait(150)
			result = {
				spawned = spawned,
				running = is_running(terminal.job_id),
				exits = exits,
				failures = failures,
				creates = creates,
			}
		]],
			{ case }
		)
		assert.same({
			spawned = case.spawned,
			running = case.spawned == 1,
			exits = 1,
			failures = case.failures or {},
			creates = case.creates,
		}, child.lua_get("result"))
	end
end

T["create_term"]["restarts failed processes in the same buffer"] = function()
	child.lua([[local marker = vim.fn.tempname()
		local failures = {}
		local events = {}
		local instance = require("neoplane.terms.create_term"):new({
			cmd = "test -e " .. marker .. " && cat || { touch " .. marker .. "; exit 1; }",
			exit_policy = "restart",
			on_failure = function(code) table.insert(failures, code) end,
		}, function(event) table.insert(events, event) end, true, 0)
		local first = { bufnr = instance.terminal.bufnr, job_id = instance.terminal.job_id }
		wait_for(function() return instance.terminal.job_id ~= first.job_id end)
		result = {
			same_buffer = instance.terminal.bufnr == first.bufnr,
			new_job_running = is_running(instance.terminal.job_id),
			failures = failures,
			statuses = of_types(events, { "status" }),
		}
	]])

	assert.same({
		same_buffer = true,
		new_job_running = true,
		failures = {},
		statuses = { { type = "status", value = "failure", ended = false } },
	}, child.lua_get("result"))
end

T["create_term"]["drops what an old attachment reports after its buffer was closed"] = function()
	child.lua([[
		local events, attachments = {}, {}
		package.loaded["neoplane.terms.attach_term"] = {
			attach_term = function(_, send)
				table.insert(attachments, send)
			end,
		}
		local instance = require("neoplane.terms.create_term"):new({ cmd = "cat", osc_status = true }, function(event)
			table.insert(events, event)
		end, true)
		local generation = instance.attachment_generation
		local function report_all()
			attachments[1]({ type = "status", value = "working" })
			attachments[1]({ type = "focus" })
			attachments[1]({ type = "detach" })
			instance:handle_osc(generation, "\27]7501;state=working\7")
			instance:handle_osc(generation, "\27]7;file://localhost" .. root .. "\7")
		end
		attachments[1]({ type = "detach" })
		report_all()
		vim.api.nvim_buf_delete(instance.terminal.bufnr, { force = true })
		instance.terminal:spawn()
		report_all()
		attachments[2]({ type = "status", value = "working" })
		result = events
	]])

	assert.same({
		{ type = "status", value = "killed", ended = true, closing = true },
		{ type = "detach", dismissed = true },
		{ type = "create" },
		{ type = "status", value = "working" },
	}, child.lua_get("result"))
end

for _, policy in ipairs({ "close", "keep", "keep_on_error", "restart" }) do
	T["create_term"]["ignores the old exit after reopening a closed terminal, " .. policy] = function()
		child.lua(([=[
			local failures, events = {}, {}
			local instance = require("neoplane.terms.create_term"):new({
				cmd = "read line; exit 0",
				exit_policy = %q,
				on_failure = function(code) table.insert(failures, code) end,
			}, function(event) table.insert(events, event) end, true, 0)
			local terminal = instance.terminal
			local old_job, old_buffer = terminal.job_id, terminal.bufnr
			local on_exit, old_exit = terminal.on_exit
			terminal.on_exit = function(...)
				local args = { ... }
				if args[2] == old_job then
					old_exit = function() on_exit(unpack(args)) end
				else
					on_exit(...)
				end
			end
			vim.cmd("bdelete! " .. old_buffer)
			wait_for(function() return old_exit ~= nil end)
			assert(instance:focus())
			local new_job, new_buffer = terminal.job_id, terminal.bufnr
			events = {}
			old_exit()
			vim.wait(100)
			result = {
				new_job = new_job ~= old_job and terminal.job_id == new_job,
				new_buffer = new_buffer ~= old_buffer and terminal.bufnr == new_buffer and vim.api.nvim_buf_is_valid(new_buffer),
				running = is_running(new_job),
				failures = failures,
				events = of_types(events, { "status", "detach" }),
			}
			vim.api.nvim_chan_send(new_job, "\n")
			wait_for(function() return #of_types(events, { "status" }) > 0 end)
			result.new_exit = of_types(events, { "status" })
		]=]):format(policy))

		assert.same({
			new_job = true,
			new_buffer = true,
			running = true,
			failures = {},
			events = {},
			new_exit = { { type = "status", value = "success", ended = true } },
		}, child.lua_get("result"))
	end
end

T["create_term"]["closing before the automatic restart runs ends the terminal"] = function()
	child.lua([[
		local failures, events = {}, {}
		local instance
		instance = require("neoplane.terms.create_term"):new({
			cmd = "read line; exit 1",
			exit_policy = "restart",
			on_failure = function(code) table.insert(failures, code) end,
		}, function(event)
			table.insert(events, event)
			if event.ended == false then
				vim.cmd("bdelete! " .. instance.terminal.bufnr)
			end
		end, true)
		local job_id = instance.terminal.job_id
		vim.api.nvim_chan_send(job_id, "\n")
		wait_for(function() return #of_types(events, { "status" }) > 0 end)
		vim.wait(200)
		result = {
			restarted = instance.terminal.job_id ~= job_id,
			failures = failures,
			events = of_types(events, { "create", "status", "detach" }),
		}
	]])

	assert.same({
		restarted = false,
		failures = { 1 },
		events = {
			{ type = "status", value = "failure", ended = false },
			{ type = "detach", dismissed = true },
			{ type = "status", value = "failure", ended = true },
		},
	}, child.lua_get("result"))
end

T["create_term"]["a kill from the final status after a cancelled automatic restart reports the original failure once"] = function()
	child.lua([[
		local failures, events = {}, {}
		local instance
		instance = require("neoplane.terms.create_term"):new({
			cmd = "read line; exit 7", exit_policy = "restart",
			on_failure = function(code) table.insert(failures, code) end,
		}, function(event)
			table.insert(events, event)
			if event.type == "status" and event.ended == false then
				vim.cmd("bdelete! " .. instance.terminal.bufnr)
			elseif event.type == "status" and event.ended == true then
				instance:kill()
			end
		end, true)
		vim.api.nvim_chan_send(instance.terminal.job_id, "\n")
		wait_for(function() return #failures > 0 end)
		vim.wait(100)
		result = { failures = failures, statuses = of_types(events, { "status" }) }
	]])
	assert.same({
		failures = { 7 },
		statuses = {
			{ type = "status", value = "failure", ended = false },
			{ type = "status", value = "failure", ended = true },
		},
	}, child.lua_get("result"))
end

for _, case in ipairs({
	{
		name = "a restart that replaces a kill dismisses nothing when the buffer closes before it runs",
		on_status = { "kill", "restart", "close" },
		on_failure = {},
		restarted = true,
		events = { { type = "detach", restarting = true }, { type = "create" } },
	},
	{
		name = "a kill dismisses when its on_failure restarts the term, then closes the buffer",
		on_status = { "kill" },
		on_failure = { "restart", "close" },
		restarted = false,
		events = { { type = "detach", dismissed = true } },
	},
	{
		name = "a kill that replaces a restart whose buffer closed keeps the dismissal of an earlier kill",
		on_status = { "kill", "restart", "close", "kill" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed", dismissed = true } },
	},
	{
		name = "a restart that replaces a kill but cannot start keeps the dismissal",
		on_status = { "kill", "restart", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed", dismissed = true } },
	},
	{
		name = "a restart that replaces a kill but cannot start keeps the dismissal when the buffer closes before it runs",
		on_status = { "kill", "restart", "close", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed", dismissed = true } },
	},
	{
		name = "a restart that cannot start dismisses nothing",
		on_status = { "restart", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed" } },
	},
	{
		name = "a restart that cannot start dismisses nothing when the buffer closes before it runs",
		on_status = { "restart", "close", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed" } },
	},
	{
		name = "a restart that replaces a retirement but cannot start dismisses nothing",
		on_status = { "retire", "restart", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed" } },
	},
	{
		name = "a restart that replaces a kill by the merge queue but cannot start dismisses nothing",
		on_status = { "merge", "restart", "break" },
		on_failure = {},
		restarted = false,
		events = { { type = "detach", restarting = true }, { type = "restart_failed" } },
	},
}) do
	T["create_term"][case.name] = function()
		child.lua(
			[[
			local case = ...
			local events, instance = {}, nil
			local request = {
				kill = function() instance:kill() end,
				retire = function() instance:kill(true) end,
				merge = function() instance:kill(false, true) end,
				["break"] = function() instance.terminal.dir = vim.fs.joinpath(root, "missing") end,
				restart = function() instance:restart() end,
				close = function() vim.api.nvim_buf_delete(instance.terminal.bufnr, { force = true }) end,
			}
			local function run(names)
				for _, name in ipairs(names) do
					request[name]()
				end
			end
			instance = require("neoplane.terms.create_term"):new({
				cmd = "read -r line; exit 1",
				exit_policy = "restart",
				on_failure = function() run(case.on_failure) end,
			}, function(event)
				table.insert(events, event)
				if event.ended == false then
					run(case.on_status)
				end
			end, true)
			local job_id = instance.terminal.job_id
			vim.api.nvim_chan_send(job_id, "\n")
			wait_for(function() return #of_types(events, { "detach" }) > 0 end)
			vim.wait(150)
			local current = instance.terminal.job_id
			result = {
				restarted = current ~= nil and current ~= job_id and is_running(current),
				events = of_types(events, { "create", "detach", "restart_failed" }),
			}
		]],
			{ case }
		)
		assert.same({ restarted = case.restarted, events = case.events }, child.lua_get("result"))
	end
end

local ended = { type = "status", value = "failure", ended = true }
for _, case in ipairs({
	{
		name = "a buffer deleted once TermClose reported the exit dismisses nothing and starts no automatic restart",
		exit_policy = "restart",
		start = { "exit" },
		term_close = { "schedule close" },
		on_detach = { "wait" },
		events = { ended, { type = "detach" } },
	},
	{
		name = "a buffer deleted once TermClose reported the exit of a retired job dismisses nothing",
		start = { "retire" },
		term_close = { "schedule close" },
		on_detach = { "wait" },
		events = { { type = "status", value = "killed", ended = true }, { type = "detach" } },
	},
	{
		name = "a restart that cannot start dismisses nothing when TermClose reported the exit before the buffer was deleted",
		start = { "exit" },
		term_close = { "schedule close" },
		on_detach = { "wait" },
		on_failure = { "restart", "break" },
		events = {
			ended,
			{ type = "status", value = "idle" },
			{ type = "detach", restarting = true },
			ended,
			{ type = "restart_failed" },
		},
	},
	{
		name = "a restart that cannot start dismisses nothing when TermClose of an ended job deletes the buffer, even from a nested event",
		start = { "exit" },
		term_close = { "close" },
		on_detach = { "nested restart", "break" },
		events = {
			{ type = "status", value = "idle" },
			{ type = "detach", restarting = true },
			ended,
			{ type = "restart_failed" },
		},
	},
	{
		name = "a kill dismisses when it replaces, before the detach, a restart requested before the buffer closed",
		start = { "restart", "close" },
		term_close = { "wait", "kill" },
		on_detach = {},
		events = {
			{ type = "status", value = "idle" },
			{ type = "status", value = "killed", ended = true, closing = true },
			{ type = "detach", dismissed = true },
		},
	},
}) do
	T["create_term"][case.name] = function()
		child.lua(
			[[
			local case = ...
			local events, instance, job_id, bufnr = {}, nil, nil, nil
			local request = {
				exit = function() vim.api.nvim_chan_send(job_id, "\n") end,
				retire = function() instance:kill(true) end,
				kill = function() instance:kill() end,
				restart = function() instance:restart() end,
				["nested restart"] = function() vim.api.nvim_exec_autocmds("User", { pattern = "Restart" }) end,
				["break"] = function() instance.terminal.dir = vim.fs.joinpath(root, "missing") end,
				close = function() vim.api.nvim_buf_delete(bufnr, { force = true }) end,
				wait = function() wait_for(function() return instance.jobs[job_id] == false end) end,
			}
			request["schedule close"] = function() vim.schedule(request.close) end
			local function run(names)
				for _, name in ipairs(names or {}) do
					request[name]()
				end
			end
			vim.api.nvim_create_autocmd("User", { pattern = "Restart", callback = request.restart })
			vim.api.nvim_create_autocmd("TermClose", { once = true, callback = function() run(case.term_close) end })
			vim.api.nvim_create_autocmd("TermOpen", {
				once = true,
				callback = function(event)
					vim.api.nvim_buf_attach(event.buf, false, { on_detach = function() run(case.on_detach) end })
				end,
			})
			local requested = false
			instance = require("neoplane.terms.create_term"):new({
				cmd = "read -r line; exit 1",
				exit_policy = case.exit_policy,
				on_failure = function()
					if not requested then
						requested = true
						run(case.on_failure)
					end
				end,
			}, function(event) table.insert(events, event) end, true)
			job_id, bufnr = instance.terminal.job_id, instance.terminal.bufnr
			run(case.start)
			wait_for(function() return #of_types(events, { "detach" }) > 0 end)
			vim.wait(150)
			result = of_types(events, { "status", "detach", "restart_failed" })
		]],
			{ case }
		)
		assert.same(case.events, child.lua_get("result"))
	end
end

T["create_term"]["closing dismisses nothing when the exit of a job that ended by itself is handled during its report"] = function()
	child.lua([[
		local events, handled = {}, false
		local instance
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			callback = function(event) vim.fn.jobwait({ vim.bo[event.buf].channel }, 1000) end,
		})
		instance = require("neoplane.terms.create_term"):new({ cmd = "exit 0" }, function(event)
			table.insert(events, event)
			if event.type == "status" then
				handled = vim.wait(1000, function() return instance.jobs[instance.job.id] == false end, 5)
			end
		end, true)
		vim.api.nvim_buf_delete(instance.terminal.bufnr, { force = true })
		result = { handled = handled, detaches = of_types(events, { "detach" }) }
	]])
	assert.same({ handled = true, detaches = { { type = "detach" } } }, child.lua_get("result"))
end

T["create_term"]["kill removes a term whose first start failed without reporting another failure"] = function()
	child.lua([[
		local events, failures = {}, {}
		local instance = require("neoplane.terms.create_term"):new({
			cwd = vim.fn.tempname(),
			on_failure = function(code, reason)
				table.insert(failures, { code = code, reason = reason })
			end,
		}, function(event) table.insert(events, event) end)
		local shown = instance:focus()
		instance:kill()
		vim.wait(100)
		result = { shown = shown, failures = failures, events = of_types(events, { "status", "detach" }),
			bufnr = instance.terminal.bufnr, visible = instance.terminal:is_open() }
	]])
	local result = child.lua_get("result")
	assert.same(false, result.shown)
	assert.same(1, #result.failures)
	assert.same(nil, result.failures[1].code)
	assert(type(result.failures[1].reason) == "string")
	assert.same({ { type = "status", value = "failure", ended = true }, { type = "detach" } }, result.events)
	assert.same(nil, result.bufnr)
	assert.same(false, result.visible)
end

T["create_term"]["deleting the buffer of an ended job dismisses nothing"] = function()
	child.lua([[
		local events = {}
		local instance = require("neoplane.terms.create_term"):new(
			{ cwd = vim.fn.getcwd(), cmd = "true", exit_policy = "keep" },
			function(event) table.insert(events, event) end
		)
		instance.terminal:spawn()
		wait_for(function()
			return vim.iter(events):any(function(event) return event.ended end)
		end)
		vim.api.nvim_buf_delete(instance.terminal.bufnr, { force = true })
		result = of_types(events, { "detach" })
	]])
	assert.same({ { type = "detach" } }, child.lua_get("result"))
end

T["create_term"]["a late exit of a replaced job leaves the new job unfinished"] = function()
	child.lua([[
		local events = {}
		local instance = require("neoplane.terms.create_term"):new(
			{ cwd = vim.fn.getcwd(), cmd = "cat" },
			function(event) table.insert(events, event) end
		)
		instance.terminal:spawn()
		local old_job = instance.terminal.job_id
		vim.api.nvim_buf_delete(instance.terminal.bufnr, { force = true })
		instance.terminal:spawn()
		assert(vim.fn.jobwait({ old_job }, 5000)[1] ~= -1)
		vim.cmd("noautocmd bwipeout! " .. instance.terminal.bufnr)
		result = of_types(events, { "detach" })
	]])
	assert.same(
		{ { type = "detach", dismissed = true }, { type = "detach", dismissed = true } },
		child.lua_get("result")
	)
end

T["create_term"]["failed first start is removed from the public term list when killed"] = function()
	child.lua([[
		local failures, history = {}, nil
		require("neoplane.config").middlewares = {}
		require("neoplane.config").on_status = function() end
		require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
		package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback) callback({}) end }
		package.loaded["neoplane.terms.term_panel"] = { open = function(items) history = items end }
		local terms = require("neoplane.terms")
		local dir = vim.fn.tempname()
		terms.start({ key = "failed", cmd = "cat", cmd_expanded = true, cwd = dir,
			on_failure = function(code, reason) table.insert(failures, { code = code, reason = reason }) end })
		terms.raise_panel()
		local before = #history.filter(function() return true end)
		terms.kill_in_dir(dir)
		vim.wait(100)
		result = { before = before, after = #history.filter(function() return true end), failures = failures }
	]])
	local result = child.lua_get("result")
	assert.same(1, result.before)
	assert.same(0, result.after)
	assert.same(1, #result.failures)
	assert.same(nil, result.failures[1].code)
	assert(type(result.failures[1].reason) == "string")
end

for _, mode in ipairs({ "direct", "prompt" }) do
	T["create_term"]["prepare starts a new job without changing windows: " .. mode] = function()
		child.lua("mode = " .. vim.inspect(mode))
		child.lua([[
			local config = require("neoplane.config")
			config.commands, config.templates, config.middlewares = {}, {}, {}
			config.on_status = function() end
			require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
			local item = { key = "prepared", cmd = "cat", cmd_expanded = true, cwd = vim.fn.getcwd() }
			package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback)
				callback(mode == "prompt" and { prepared = item } or {})
			end }
			vim.ui.select = function(items, _, callback) callback(items[1]) end
			local history
			package.loaded["neoplane.terms.term_panel"] = { open = function(items) history = items end }
			local terms = require("neoplane.terms")
			local query = { key = "prepared", cmd = "cat", cmd_expanded = true, cwd = vim.fn.getcwd(),
				instance_count = 7, prompt = mode == "prompt" and "Select" or nil }
			local window, buffer = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
			terms.prepare(query)
			terms.raise_panel()
			local item = history.filter(function(candidate) return candidate.instance_count == 7 end)[1]
			local instance = item and item.term
			assert(instance and is_running(instance.terminal.job_id))
			local job = instance.terminal.job_id
			terms.prepare(query)
			result = { running = is_running(job), same_job = instance.terminal.job_id == job,
				same_window = window == vim.api.nvim_get_current_win(), same_buffer = buffer == vim.api.nvim_get_current_buf() }
		]])
		assert.same(
			{ running = true, same_job = true, same_window = true, same_buffer = true },
			child.lua_get("result")
		)
	end
end

T["create_term"]["prepare ignores the keyboard count only when requested, preserving an explicit number"] = function()
	child.lua([[
		local config = require("neoplane.config")
		vim.fn.mkdir(root, "p")
		config.middlewares = {}
		config.commands = { named = { cmd = show_line("named") }, numbered = { cmd = show_line("numbered") } }
		local terms = require("neoplane.terms")
		local function listed(key)
			return terms.panel_history.filter(function(item) return item.key == key end)
		end
		local function shows(item, marker)
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(item.term.terminal.bufnr, 0, -1, false), marker)
		end
		local window, buffer = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		terms.start({ key = "other", cmd = "cat", cwd = root, hidden = true, instance_count = 7 })
		local other_job = listed("other")[1].term.terminal.job_id
		vim.keymap.set("n", "gZ", function() end)
		vim.api.nvim_feedkeys("7gZ", "xt", false)
		assert(vim.v.count == 7)
		local named = { key = "named", cwd = root }
		terms.prepare(named)
		assert(#listed("named") == 0)
		terms.prepare(named, { ignore_count = true })
		local item = listed("named")[1]
		assert(item and item.instance_count ~= 7 and is_running(item.term.terminal.job_id))
		wait_for(function() return shows(item, "named") end)
		terms.prepare(named, { ignore_count = true })
		assert(#listed("named") == 1 and listed("named")[1] == item)

		terms.prepare({ key = "numbered", cwd = root, instance_count = 9 }, { ignore_count = true })
		local numbered = listed("numbered")[1]
		assert(numbered and numbered.instance_count == 9 and is_running(numbered.term.terminal.job_id))
		wait_for(function() return shows(numbered, "numbered") end)
		assert(vim.v.count == 7 and listed("other")[1].term.terminal.job_id == other_job)
		assert(#vim.api.nvim_list_wins() == 1 and vim.api.nvim_get_current_win() == window)
		assert(vim.api.nvim_get_current_buf() == buffer)
		for _, entry in ipairs({ item, numbered, listed("other")[1] }) do entry.term:kill(true) end
	]])
end

T["create_term"]["prepare abandons a failed configured job through the command callback"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		config.on_status = function() end
		require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
		local failures, notified = {}, {}
		vim.notify = function(message) table.insert(notified, message) end
		local cwd = vim.fs.joinpath(root, "missing")
		local item = { key = "prepared", cmd = "cat", cmd_expanded = true, cwd = cwd,
			on_failure = function(code, reason) table.insert(failures, { source = "command", code = code, reason = reason }) end }
		package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback) callback({ prepared = item }) end }
		local terms = require("neoplane.terms")
		local query = { key = "prepared", cwd = cwd, instance_count = 7,
			on_failure = function(code, reason) table.insert(failures, { source = "query", code = code, reason = reason }) end }
		local windows, buffers = vim.api.nvim_list_wins(), vim.api.nvim_list_bufs()
		local ok = pcall(terms.prepare, query)
		local listed = false
		terms.read(7, { len = 1 }, function() listed = true end)
		local unchanged = vim.deep_equal(windows, vim.api.nvim_list_wins()) and vim.deep_equal(buffers, vim.api.nvim_list_bufs())
		vim.fn.mkdir(cwd, "p")
		terms.prepare(query)
		local retried = false
		terms.read(7, { len = 1 }, function() retried = true end)
		result = { ok = ok, listed = listed, unchanged = unchanged, retried = retried, failures = failures, notified = notified }
	]])
	local result = child.lua_get("result")
	assert.same(true, result.ok)
	assert.same(false, result.listed)
	assert.same(true, result.unchanged)
	assert.same(true, result.retried)
	assert.same({}, result.notified)
	assert.same(1, #result.failures)
	assert.same("command", result.failures[1].source)
	assert.same(nil, result.failures[1].code)
	assert(result.failures[1].reason:find("expected valid directory", 1, true), result.failures[1].reason)
end

T["create_term"]["a hidden start whose job cannot start reports the reason and leaves no term"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, { "copy" }
		config.on_status = function() end
		package.loaded["neoplane.middlewares.copy"] = function(item) return vim.tbl_extend("force", {}, item) end
		require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
		local terms = require("neoplane.terms")
		local notified, failures = {}, {}
		vim.notify = function(message) table.insert(notified, message) end
		local cwd = vim.fs.joinpath(root, "missing")
		local function start()
			return pcall(terms.start, { key = "hidden", cmd = "cat", cmd_expanded = true, cwd = cwd,
				hidden = true, instance_count = 7,
				on_failure = function(code, reason) table.insert(failures, { code = code, reason = reason }) end })
		end
		local function listed()
			local found = false
			terms.read(7, { len = 1 }, function() found = true end)
			return found
		end
		local windows, buffers = vim.api.nvim_list_wins(), vim.api.nvim_list_bufs()
		vim.v.errmsg = ""
		local attempts = {}
		for _ = 1, 2 do
			local ok, err = start()
			vim.wait(50)
			table.insert(attempts, {
				ok = ok,
				err = err,
				listed = listed(),
				same_windows = vim.deep_equal(windows, vim.api.nvim_list_wins()),
				same_buffers = vim.deep_equal(buffers, vim.api.nvim_list_bufs()),
			})
		end
		vim.fn.mkdir(cwd, "p")
		start()
		result = { attempts = attempts, failures = failures, notified = notified, errmsg = vim.v.errmsg, retried = listed() }
	]])
	local result = child.lua_get("result")
	for _, attempt in ipairs(result.attempts) do
		assert.same({ ok = true, listed = false, same_windows = true, same_buffers = true }, attempt)
	end
	assert.same(2, #result.failures)
	for _, failure in ipairs(result.failures) do
		assert.same(nil, failure.code)
		assert(failure.reason:find("expected valid directory", 1, true), failure.reason)
		assert(not failure.reason:find("\nstack traceback:", 1, true), failure.reason)
	end
	assert.same({}, result.notified)
	assert.same("", result.errmsg)
	assert.same(true, result.retried)
end

T["create_term"]["a hidden start without on_failure releases its number and buffer when the job cannot start"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
		local terms = require("neoplane.terms")
		local cwd = vim.fs.joinpath(root, "missing")
		local windows, buffers = vim.api.nvim_list_wins(), vim.api.nvim_list_bufs()
		local attempts = {}
		for _ = 1, 2 do
			local ok, err = pcall(terms.start, { key = "hidden", cmd = "cat", cmd_expanded = true,
				cwd = cwd, hidden = true, instance_count = 7 })
			table.insert(attempts, { ok = ok, err = tostring(err),
				same_windows = vim.deep_equal(windows, vim.api.nvim_list_wins()),
				same_buffers = vim.deep_equal(buffers, vim.api.nvim_list_bufs()) })
		end
		vim.fn.mkdir(cwd, "p")
		local ok = pcall(terms.start, { key = "hidden", cmd = "cat", cmd_expanded = true,
			cwd = cwd, hidden = true, instance_count = 7 })
		local listed = false
		terms.read(7, { len = 1 }, function() listed = true end)
		result = { attempts = attempts, retried = ok and listed }
	]])
	local result = child.lua_get("result")
	for _, attempt in ipairs(result.attempts) do
		assert.same(false, attempt.ok)
		assert(attempt.err:find("expected valid directory", 1, true), attempt.err)
		assert.same(true, attempt.same_windows)
		assert.same(true, attempt.same_buffers)
	end
	assert.same(true, result.retried)
end

T["create_term"]["a failed hidden start releases its forking item and fresh buffer"] = function()
	child.lua([[
		local config = require("neoplane.config")
		config.commands, config.templates, config.middlewares = {}, {}, {}
		require("neoplane.git").ensure_worktree = function(_, callback) callback(true) end
		local terms = require("neoplane.terms")
		local cwd = vim.fs.joinpath(root, "missing")
		local windows, buffers = vim.api.nvim_list_wins(), vim.api.nvim_list_bufs()
		local forking = terms.fork({ name = "hidden" })
		local number = forking.instance_count
		local ok, err = pcall(terms.start, { key = "hidden", cmd = "cat", cmd_expanded = true,
			cwd = cwd, hidden = true }, forking)
		vim.wait(50)
		local next_fork = terms.fork({ name = "next" })
		result = { ok = ok, err = tostring(err), reused = next_fork.instance_count == number,
			same_windows = vim.deep_equal(windows, vim.api.nvim_list_wins()),
			same_buffers = vim.deep_equal(buffers, vim.api.nvim_list_bufs()) }
	]])
	local result = child.lua_get("result")
	assert.same(false, result.ok)
	assert(result.err:find("expected valid directory", 1, true), result.err)
	assert.same(true, result.reused)
	assert.same(true, result.same_windows)
	assert.same(true, result.same_buffers)
end

T["create_term"]["retains output and reports one failure when a restart cannot start"] = function()
	child.lua([[
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local failures = {}
		local instance = require("neoplane.terms.create_term"):new({
			cmd = "printf 'last output\\n'; cd /; rmdir " .. vim.fn.shellescape(dir) .. "; exit 7",
			cwd = dir,
			exit_policy = "restart",
			on_failure = function(code, reason)
				table.insert(failures, { code = code, reason = reason })
			end,
		}, function() end)
		instance:focus()
		local bufnr = instance.terminal.bufnr
		wait_for(function() return #failures > 0 end)
		vim.wait(100)
		local valid = vim.api.nvim_buf_is_valid(bufnr)
		result = {
			failures = failures,
			same_buffer = instance.terminal.bufnr == bufnr,
			output = valid and table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n") or "",
			visible = instance.terminal:is_open(),
		}
	]])
	local result = child.lua_get("result")
	assert.same(1, #result.failures)
	assert.same(nil, result.failures[1].code)
	assert(result.failures[1].reason:find("expected valid directory", 1, true), result.failures[1].reason)
	assert(not result.failures[1].reason:find("\nstack traceback:", 1, true), result.failures[1].reason)
	assert.same(true, result.same_buffer)
	assert(result.output:find("last output", 1, true))
	assert.same(true, result.visible)
end

T["create_term"]["put tolerates a retained buffer after a failed restart"] = function()
	child.lua([[
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local failures = 0
		local instance = require("neoplane.terms.create_term"):new({
			cmd = "printf 'last output\\n'; cd /; rmdir " .. vim.fn.shellescape(dir) .. "; exit 7",
			cwd = dir,
			exit_policy = "restart",
			on_failure = function() failures = failures + 1 end,
		}, function() end)
		instance:focus()
		local bufnr = instance.terminal.bufnr
		wait_for(function() return failures == 1 end)
		local sent = 0
		local chan_send = vim.api.nvim_chan_send
		vim.api.nvim_chan_send = function(...)
			sent = sent + 1
			return chan_send(...)
		end
		result = {}
		for _, hidden in ipairs({ false, true }) do
			if hidden then instance.terminal:close() end
			vim.v.errmsg = ""
			local ok = pcall(instance.put, instance, "hello", true)
			vim.wait(100)
			table.insert(result, {
				ok = ok,
				errmsg = vim.v.errmsg,
				sent = sent,
				visible = instance.terminal:is_open(),
				same_buffer = instance.terminal.bufnr == bufnr,
				output = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("last output", 1, true) ~= nil,
			})
		end
	]])
	local expected = { ok = true, errmsg = "", sent = 0, visible = true, same_buffer = true, output = true }
	assert.same({ expected, expected }, child.lua_get("result"))
end

T["create_term"]["does not restart successful or short-lived processes"] = function()
	child.lua([[local Term = require("neoplane.terms.create_term")
		result = {}
		for _, case in ipairs({ { cmd = "exit 0", min_runtime = 0 }, { cmd = "exit 1", min_runtime = 100000 } }) do
			local exited = false
			local failures = {}
			local instance = Term:new({ cmd = case.cmd, exit_policy = "restart", on_failure = function(code)
				table.insert(failures, code)
			end }, function(event)
				exited = exited or event.type == "status"
			end, true, case.min_runtime)
			local job_id = instance.terminal.job_id
			wait_for(function() return exited end)
			vim.wait(50)
			table.insert(result, { restarted = instance.terminal.job_id ~= job_id, failures = failures })
		end
	]])

	assert.same(
		{ { restarted = false, failures = {} }, { restarted = false, failures = { 1 } } },
		child.lua_get("result")
	)
end

T["create_term"]["handles OSC 7501 queries and root status reports"] = function()
	child.lua([[
		local events, replies = {}, {}
		local visible = false
		package.loaded["neoplane.terms.window"] = {
			is_in_view = function() return visible end,
		}
		vim.api.nvim_chan_send = function(channel, bytes)
			table.insert(replies, { channel, bytes })
		end
		local Term = require("neoplane.terms.create_term")
		local instance = Term:new({
			cmd = [==[printf '❯\nDo you want to proceed?\n'; cat]==],
			osc_status = true,
		}, function(event)
			table.insert(events, event)
		end, true)
		local terminal = instance.terminal
		wait_for(function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(terminal.bufnr, 0, -1, false), "Do you want to proceed?")
		end)
		local generation = instance.attachment_generation
		local function report(payload, terminator)
			vim.api.nvim_exec_autocmds("TermRequest", {
				buffer = terminal.bufnr,
				data = { sequence = "\27]7501;" .. payload .. (terminator or "\27\\") },
			})
		end
		report("?")
		report("app=claude-code:state=working:msg=V29ya2luZw==", "\7")
		-- Screen and title hints must not override a reported status.
		instance:handle_osc(generation, "\27]2;✳ Claude\7")
		instance:handle_osc(generation, "\27]9;4;0\7")
		vim.wait(200)
		visible = true
		report("state=blocked:kind=permission")
		report("state=done")
		report("state=error")
		report("state=idle")
		report("state=working:state=clear")
		local status_count = #of_types(events, { "status" })
		for _, payload in ipairs({
			"state=unknown", "app=claude-code", "state=working:id=child",
			"state=working:msg=A", "state=working:msg=Cg==",
			"state=working:title=" .. string.rep("A", 257),
			"state=working:" .. string.rep("x", 4096),
		}) do
			report(payload)
		end
		instance:handle_osc(generation - 1, "\27]7501;state=working\7")
		instance.osc_status = false
		report("?")
		report("state=working")
		result = {
			replies_to_job = #replies == 1 and replies[1][1] == terminal.job_id,
			reply = replies[1][2],
			statuses = of_types(events, { "status" }),
			status_count = status_count,
		}
	]])
	assert.same({
		replies_to_job = true,
		reply = "\27]7501;?\27\\",
		statuses = {
			{ type = "status", value = "working", visible = false },
			{ type = "status", value = "blocked", visible = true },
			{ type = "status", value = "idle", visible = true },
			{ type = "status", value = "failure", visible = true },
			{ type = "status", value = "idle", visible = true },
			{ type = "status", value = "idle", visible = true },
		},
		status_count = 6,
	}, child.lua_get("result"))
end

return T
