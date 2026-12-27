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
			new_job = true, new_buffer = true, running = true, failures = {}, events = {},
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
	assert.same({ failures = { 7 }, statuses = {
		{ type = "status", value = "failure", ended = false },
		{ type = "status", value = "failure", ended = true },
	} }, child.lua_get("result"))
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
		assert.same({ running = true, same_job = true, same_window = true, same_buffer = true }, child.lua_get("result"))
	end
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
