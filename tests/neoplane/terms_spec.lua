local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

local function wait_for_mode(mode)
	assert(
		vim.wait(1000, function()
			return child.lua_get("vim.api.nvim_get_mode().mode") == mode
		end, 20),
		"Timed out waiting for mode " .. mode
	)
end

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
		require("neoplane.terms").focus({})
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

T["ending a term"] = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([==[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
				dir = vim.fn.tempname()
				vim.fn.mkdir(dir, "p")
				log, notified = {}, {}
				on_status, on_working_change, on_failure, on_event = nil, nil, nil, nil
				require("neoplane").setup({
					dirs = { projects = dir .. "/projects", artifacts = dir .. "/artifacts" },
					rooter_patterns = { ".git" },
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					on_status = function(item)
						table.insert(log, "on_status " .. item.status)
						if on_status then on_status(item) end
					end,
					on_working_change = function(working)
						table.insert(log, "on_working_change " .. tostring(working))
						if on_working_change then on_working_change(working) end
					end,
				})
				terms = require("neoplane.terms")
				active = require("neoplane.terms.artifacts.active")
				package.loaded["neoplane.terms.term_panel"] = {
					open = function(items, subscribe)
						history = items
						subscribe(function(event, item)
							last = item
							if vim.tbl_contains({ "create", "status", "detach" }, event.type) then
								local value = event.type == "status" and " " .. event.value .. (event.ended and " ended" or "") or ""
								table.insert(log, event.type .. value)
								assert(item.status == event.value or event.type ~= "status")
								if on_event then on_event(event, item) end
							end
						end)
					end,
				}
				terms.raise_panel()
				function start(opts)
					local definition = vim.tbl_extend("force", {
						key = "job",
						cmd = "cat; sleep 1",
						cmd_expanded = true,
						cwd = dir,
						hidden = true,
						on_success = function() table.insert(log, "on_success") end,
						on_failure = function(code)
							table.insert(log, "on_failure " .. tostring(code))
							if on_failure then on_failure() end
						end,
					}, opts or {})
					definition.on_failure = definition.on_failure or nil
					terms.start(definition)
					vim.wait(20)
					return last
				end
				function report(item, state)
					item.term:handle_osc(item.term.attachment_generation, "\27]7501;state=" .. state .. "\7")
				end
				function close(item, command)
					vim.cmd((command or "bdelete!") .. " " .. item.term.terminal.bufnr)
				end
				function close_stopped(item, before_raise)
					vim.api.nvim_create_autocmd("BufUnload", {
						buffer = item.term.terminal.bufnr,
						once = true,
						callback = function()
							if before_raise then before_raise() end
							error("autocmd failed")
						end,
					})
					local ok, err = pcall(close, item)
					assert(not ok and err:find("autocmd failed"), err)
				end
				delete_with = {
					delete = function(bufnr) vim.api.nvim_buf_delete(bufnr, { force = true }) end,
					unload = function(bufnr) vim.api.nvim_buf_delete(bufnr, { force = true, unload = true }) end,
					["bdelete!"] = function(bufnr) vim.cmd("bdelete! " .. bufnr) end,
				}
				pause_with = {
					wait = function() vim.wait(10) end,
					sleep = function() vim.cmd("sleep 10m") end,
				}
				function hide(item)
					vim.api.nvim_win_close(item.term.terminal.window, true)
				end
				function finish(item, code)
					vim.api.nvim_chan_send(item.term.terminal.job_id, code .. "\n")
				end
				function logged(entry)
					return vim.tbl_count(vim.tbl_filter(function(value) return value == entry end, log))
				end
				function wait_for(entry)
					assert(vim.wait(3000, function() return logged(entry) > 0 end, 5), entry .. " missing: " .. vim.inspect(log))
				end
				function is_listed(item)
					return #history.filter(function(candidate) return candidate == item end) == 1
				end
				function is_running(item)
					local job_id = item.term.terminal.job_id
					return vim.fn.jobwait({ job_id }, 0)[1] == -1
				end
				function expect(actual, expected)
					assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
				end
				reads = {}
				function read_output(output)
					table.insert(log, "on_success")
					table.insert(reads, { output.lines(10), output.last_line() })
				end
				function wait_for_line(bufnr, line)
					assert(vim.wait(3000, function()
						return vim.tbl_contains(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), line)
					end, 5), line .. " missing")
				end
				print_lines = "echo one; echo two; "
				exit_on_hangup = "trap 'exit 0' HUP; " .. print_lines .. "while :; do sleep 0.02; done"
				function wait_for_exit(item, pause)
					local job_id = item.term.terminal.job_id
					for _ = 1, 500 do
						pause()
						if item.term.jobs[job_id] == false then return pause() end
					end
					error("The job did not exit")
				end
				function quit_after(file, code)
					return "trap 'while ! test -e " .. file .. "; do sleep 0.02; done; exit " .. code .. "' HUP; echo ready; "
						.. "while :; do sleep 0.02; done"
				end
				function allow_exit(file) vim.fn.writefile({}, dir .. "/" .. file) end
				function wait_until_ready(item)
					assert(vim.wait(3000, function()
						return vim.api.nvim_buf_get_lines(item.term.terminal.bufnr, 0, 1, false)[1] == "ready"
					end, 5))
				end
				function hold_next_exit()
					local jobstart, deliver = vim.fn.jobstart, nil
					vim.fn.jobstart = function(cmd, opts)
						vim.fn.jobstart = jobstart
						local on_exit = opts.on_exit
						opts.on_exit = function(job_id, code)
							deliver = function() on_exit(job_id, code) end
						end
						return jobstart(cmd, opts)
					end
					return function()
						assert(vim.wait(60000, function() return deliver end, 5), "The held job did not exit")
						deliver()
					end
				end
				function wait_until_launched()
					while not vim.uv.fs_stat(dir .. "/launched") do vim.uv.sleep(5) end
				end
				launch_cat = "touch launched; exec cat"
				fail_on_hangup = "trap 'exit 5' HUP; echo ready; while :; do sleep 0.02; done"
				exit_with = "read -r code || sleep 1; exit $code"
				vim.v.errmsg = ""
			]==])
		end,
		post_case = function()
			child.lua([[
				vim.fn.delete(dir, "rf")
				assert(vim.v.errmsg == "", vim.v.errmsg)
			]])
		end,
	},
})

local endings = {}
for _, status in ipairs({ "working", "idle", "blocked", "success", "failure" }) do
	table.insert(endings, { { status = status, how = "kill" } })
	table.insert(endings, { { status = status, how = "bdelete!" } })
end
vim.list_extend(endings, {
	{ { status = "working", how = "retire" } },
	{ { status = "working", how = "kill", exit_policy = "restart" } },
	{ { status = "working", how = "kill", shown = true } },
	{ { status = "working", how = "retire", shown = true } },
	{ { status = "working", how = "bdelete!", exit_policy = "restart" } },
	{ { status = "working", how = "bdelete!", exit_policy = "keep_on_error" } },
	{ { status = "working", how = "bwipeout!", shown = true } },
	{ { status = "working", how = "bunload!", exit_policy = "restart", shown = true } },
	{ { status = "working", how = "noautocmd bdelete!", shown = true } },
})

T["ending a term"]["a running job that is stopped ends as killed"] = MiniTest.new_set({ parametrize = endings })
T["ending a term"]["a running job that is stopped ends as killed"]["whatever it reported"] = function(case)
	child.lua(
		[==[
		local case = ...
		local item = start({
			hidden = not case.shown,
			exit_policy = case.exit_policy,
			screen_manifest = { default_status = case.status, debounce_ms = 0 },
			task_path = "/a/task.md",
			task_project = "alpha",
			auto_step = true,
		})
		assert(vim.wait(1000, function() return item.status == case.status end, 5), item.status)
		local bufnr = item.term.terminal.bufnr
		local holds = (case.status == "success" or case.status == "failure") and 0 or 1
		assert(active.has("/a/task.md") and active.auto_step_count() == holds)
		local released, inactive = 0, 0
		active.subscribe_auto_steps(function() released = released + 1 end)
		active.subscribe(function() inactive = inactive + (active.has("/a/task.md") and 0 or 1) end)
		item.term.status_changed_at = 0
		local windows = case.shown and 1 or #vim.api.nvim_list_wins()
		local instance_count, at_detach = item.instance_count, nil
		on_event = function(event)
			if event.type == "detach" then
				at_detach = { item.status, terms.has_working(), is_listed(item) }
			end
		end
		log = {}
		if case.how == "kill" then
			terms.kill_in_dir(dir)
		elseif case.how == "retire" then
			item.term:kill(true)
		else
			close(item, case.how)
			expect(at_detach, { "killed", false, false })
		end
		wait_for("detach")
		if case.how ~= "retire" then
			wait_for("on_failure 129")
		end
		vim.wait(50)
		local expected = { "status killed ended" }
		if case.status == "working" then
			table.insert(expected, "on_working_change false")
		end
		if case.how == "kill" or case.how == "retire" then
			if not case.shown then
				table.insert(expected, "on_status killed")
			end
			if case.how == "kill" then
				table.insert(expected, "on_failure 129")
			end
			table.insert(expected, "detach")
		else
			vim.list_extend(expected, { "detach", "on_failure 129" })
		end
		expect(log, expected)
		expect(at_detach, { "killed", false, false })
		expect({ item.status, item.term.status_changed_at > 0 }, { "killed", true })
		expect({ active.has("/a/task.md"), released, inactive, #vim.api.nvim_list_wins() }, { false, holds, 1, windows })
		assert(not is_running(item) and not vim.api.nvim_buf_is_valid(bufnr))
		on_event = nil
		expect(start({ instance_count = instance_count }).instance_count, instance_count)
	]==],
		{ case }
	)
end

local preserved = {}
for _, code in ipairs({ 0, 3 }) do
	for _, how in ipairs({ "kill", "close", "close from TermClose", "kill from TermClose" }) do
		table.insert(preserved, { code, how })
	end
end
T["ending a term"]["a job that ended by itself keeps its outcome"] = MiniTest.new_set({ parametrize = preserved })
T["ending a term"]["a job that ended by itself keeps its outcome"]["when its term then ends"] = function(code, how)
	child.lua(
		[==[
		local code, how = ...
		local item
		if vim.endswith(how, "TermClose") then
			vim.api.nvim_create_autocmd("TermClose", {
				once = true,
				callback = function()
					if how == "kill from TermClose" then item.term:kill() else close(item) end
				end,
			})
		end
		item = start({ cmd = exit_with })
		log = {}
		finish(item, code)
		local outcome = code == 0 and "success" or "failure"
		local callback = code == 0 and "on_success" or "on_failure 3"
		local status = "status " .. outcome .. " ended"
		local expected
		if how == "close from TermClose" then
			expected = { status, "detach", "on_status " .. outcome, callback }
		elseif how == "kill from TermClose" then
			expected = { status, "on_status " .. outcome, "on_failure " .. code, "detach" }
		else
			wait_for(callback)
			expected = { status, "on_status " .. outcome, callback }
			expect(log, expected)
			if how == "kill" then
				item.term:kill()
			else
				close(item)
			end
			table.insert(expected, "detach")
		end
		wait_for("detach")
		vim.wait(50)
		expect(log, expected)
		expect({ item.status, is_listed(item) }, { outcome, false })
	]==],
		{ code, how }
	)
end

T["ending a term"]["a kill after waiting for the exit of a closing job calls nothing more"] =
	MiniTest.new_set({ parametrize = { { 0, "on_success" }, { 3, "on_failure 3" } } })
T["ending a term"]["a kill after waiting for the exit of a closing job calls nothing more"]["from TermClose"] = function(
	code,
	callback
)
	child.lua(
		[==[
		local code, callback = ...
		local item
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function()
				wait_for(callback)
				item.term:kill()
			end,
		})
		item = start({ cmd = "trap 'exit " .. code .. "' HUP; while :; do sleep 0.02; done" })
		log = {}
		close(item)
		wait_for("detach")
		vim.wait(50)
		expect(log, { "status killed ended", callback, "detach" })
	]==],
		{ code, callback }
	)
end

T["ending a term"]["a closed job that exits late leaves the term that took its number alone"] = function()
	child.lua([==[
		local deliver_exit = hold_next_exit()
		local closed = start({ cmd = fail_on_hangup })
		wait_until_ready(closed)
		close(closed)
		vim.wait(20)
		local replacement = start({ instance_count = closed.instance_count, osc_status = true })
		report(replacement, "working")
		log = {}
		deliver_exit()
		wait_for("on_failure 5")
		vim.wait(50)
		expect(log, { "on_failure 5" })
		expect({ closed.status, replacement.status }, { "killed", "working" })
		assert(terms.has_working() and is_listed(replacement) and is_running(replacement))

		log = {}
		closed.term:restart()
		wait_for("create")
		vim.wait(50)
		expect(log, { "status idle", "create" })
		assert(closed.instance_count ~= replacement.instance_count)
		assert(is_listed(closed) and is_listed(replacement) and is_running(closed) and is_running(replacement))
		close(closed)
		vim.wait(50)
		assert(is_listed(replacement) and not is_listed(closed))
		expect(start({ instance_count = closed.instance_count }).instance_count, closed.instance_count)
	]==])
end

T["ending a term"]["a closed job that exits late leaves the job of the reopened term alone"] = MiniTest.new_set({
	parametrize = {
		{ "keep", nil },
		{ "restart", nil },
		{ "keep", "kill" },
		{ "keep", "retire" },
		{ "restart", "restart" },
	},
})
T["ending a term"]["a closed job that exits late leaves the job of the reopened term alone"]["with or without a request"] = function(
	exit_policy,
	request
)
	child.lua(
		[==[
		local exit_policy, request = ...
		local deliver_exit = hold_next_exit()
		local item = start({ cmd = fail_on_hangup, exit_policy = exit_policy, osc_status = true })
		report(item, "working")
		log = {}
		if request == "restart" then
			item.term:restart()
		elseif request then
			item.term:kill(request == "retire")
		end
		close(item)
		item.term.terminal.cmd = exit_with
		item.term:focus()
		local job_id = item.term.terminal.job_id
		local killed = { "status killed ended", "on_working_change false", "detach", "create" }
		local restarted = { "status idle", "on_working_change false", "on_status idle", "detach", "create" }
		local expected = request == "restart" and restarted or killed
		expect(log, expected)
		expect(item.status, "idle")
		deliver_exit()
		vim.wait(50)
		expect(log, expected)
		assert(item.term.terminal.job_id == job_id and is_running(item) and is_listed(item))
		report(item, "working")
		assert(item.status == "working" and terms.has_working())
		item.term.exit_policy = "keep"
		log = {}
		finish(item, 0)
		wait_for("on_success")
		expect(item.status, "success")
	]==],
		{ exit_policy, request }
	)
end

local reentrant = {
	["kill from the status of a final failure"] = [[
		on_status = function(item) on_status = nil; item.term:kill() end
		finish(item, 3)
		expected = { "status failure ended", "on_status failure", "on_failure 3", "detach" }
		status = "failure"
	]],
	["kill then raise from the status of a final failure"] = [[
		on_status = function() on_status = nil; item.term:kill(); error("callback failed") end
		finish(item, 3)
		vim.wait(200)
		assert(vim.v.errmsg:find("callback failed", 1, true))
		vim.v.errmsg = ""
		item.term:kill()
		expected = { "status failure ended", "on_status failure", "on_failure 3", "detach" }
		status = "failure"
	]],
	["kill from the status of a success"] = [[
		on_status = function() on_status = nil; item.term:kill() end
		finish(item, 0)
		expected = { "status success ended", "on_status success", "on_failure 0", "detach" }
		status = "success"
	]],
	["kill then raise from the status of a success"] = [[
		on_status = function() on_status = nil; item.term:kill(); error("callback failed") end
		finish(item, 0)
		vim.wait(200)
		vim.v.errmsg = ""
		expected = { "status success ended", "on_status success", "on_failure 0", "detach" }
		status = "success"
	]],
	["kill then wait from the status of a success"] = [[
		on_status = function() on_status = nil; item.term:kill(); vim.wait(100) end
		finish(item, 0)
		expected = { "status success ended", "on_status success", "on_failure 0", "detach" }
		status = "success"
	]],
	["kill after the status of a final failure raised"] = [[
		on_status = function() on_status = nil; error("callback failed") end
		finish(item, 3)
		vim.wait(200)
		vim.v.errmsg = ""
		item.term:kill()
		expected = { "status failure ended", "on_status failure", "on_failure 0", "detach" }
		status = "failure"
	]],
	["kill after the status of a success raised"] = [[
		on_status = function() on_status = nil; error("callback failed") end
		finish(item, 0)
		vim.wait(200)
		vim.v.errmsg = ""
		item.term:kill()
		expected = { "status success ended", "on_status success", "on_failure 0", "detach" }
		status = "success"
	]],
	["kill after a cancelled automatic restart reported its failure"] = [[
		item.term.exit_policy = "restart"
		on_status = function() on_status = nil; close(item) end
		finish(item, 3)
		wait_for("on_failure 3")
		item.term:kill()
		expected = { "status failure", "on_status failure", "detach", "status failure ended", "on_failure 3" }
		status = "failure"
	]],
	["kill again once a kill has ended the job"] = [[
		item.term:kill()
		wait_for("detach")
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach" }
	]],
	["kill from the callback of a final failure"] = [[
		on_failure = function() item.term:kill() end
		finish(item, 3)
		expected = { "status failure ended", "on_status failure", "on_failure 3", "detach" }
		status = "failure"
	]],
	["kill from the callback of a closed job"] = [[
		on_failure = function() item.term:kill() end
		close(item)
		expected = { "status killed ended", "detach", "on_failure 129" }
	]],
	["kill from the callback of a kill"] = [[
		on_failure = function() item.term:kill() end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach" }
	]],
	["restart from the status of a kill"] = [[
		on_status = function() item.term:restart() end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach" }
	]],
	["restart from the callback of a kill"] = [[
		on_failure = function() item.term:restart() end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach" }
	]],
	["close from the status of a kill"] = [[
		on_status = function() close(item) end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "detach", "on_failure 129" }
	]],
	["close and reopen from the callback of a kill"] = [[
		on_failure = function() on_failure = nil; close(item); item.term:focus() end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach", "create" }
		status, shown = "idle", true
	]],
	["kill from the start of the work"] = [[
		on_working_change = function() on_working_change = nil; item.term:kill() end
		report(item, "working")
		expected = {
			"status working", "on_working_change true", "on_status working", "status killed ended",
			"on_working_change false", "on_status killed", "on_failure 129", "detach",
		}
	]],
	["kill from the end of the work of a failed job"] = [[
		report(item, "working")
		log = {}
		on_working_change = function() on_working_change = nil; item.term:kill() end
		finish(item, 3)
		expected = {
			"status failure ended", "on_working_change false", "on_status failure", "on_failure 3", "detach",
		}
		status = "failure"
	]],
	["kill from the end of the work of a restarted job"] = [[
		report(item, "working")
		log = {}
		on_working_change = function() on_working_change = nil; item.term:kill() end
		item.term:restart()
		expected = { "status idle", "on_working_change false", "on_status idle", "detach", "create" }
		status = "idle"
	]],
	["close from a listener told that the work starts"] = [[
		on_event = function() on_event = nil; close(item) end
		report(item, "working")
		expected = { "status working", "status killed ended", "detach", "on_failure 129" }
	]],
	["report working from the callback of a kill"] = [[
		on_failure = function() report(item, "working") end
		item.term:kill()
		expected = { "status killed ended", "on_status killed", "on_failure 129", "detach" }
	]],
	["report working while an automatic restart is pending"] = [[
		item.term.exit_policy = "restart"
		on_status = function() on_status = nil; report(item, "working"); close(item) end
		finish(item, 3)
		expected = { "status failure", "on_status failure", "detach", "status failure ended", "on_failure 3" }
		status = "failure"
	]],
	["report working while a restart stops the job"] = [[
		item.term:restart()
		report(item, "working")
		expected = { "status idle", "detach", "create" }
		status = "idle"
	]],
	["restart whose idle status waits until the next job runs"] = [[
		report(item, "blocked")
		log = {}
		on_status = function() on_status = nil; finish(item, 0); vim.wait(100) end
		item.term:restart()
		expected = { "status idle", "on_status idle", "detach", "create" }
		status = "idle"
	]],
	["restart whose idle status shows the term after its job exited, then waits until the next job runs"] = [[
		report(item, "blocked")
		log = {}
		on_status = function() on_status = nil; exit_and_wait(); item.term:focus(); vim.wait(100) end
		item.term:restart()
		expected = { "status idle", "on_status idle", "detach", "create" }
		status, shown = "idle", true
	]],
	["restart whose listener hides the term after its job exited, then waits until the next job runs"] = [[
		report(item, "blocked")
		item.term:focus()
		log = {}
		on_event = function() on_event = nil; exit_and_wait(); item.term:toggle(); vim.wait(100) end
		item.term:restart()
		expected = { "status idle", "detach", "create" }
		status = "idle"
	]],
	["restart whose idle status shows a term that closes when its job exits"] = [[
		item = start({ key = "closing", cmd = exit_with, osc_status = true, exit_policy = "close" })
		report(item, "blocked")
		log = {}
		on_status = function() on_status = nil; item.term:focus(); exit_and_wait() end
		item.term:restart()
		expected = { "status idle", "on_status idle", "detach", "create" }
		status, shown = "idle", true
	]],
	["restart whose idle status waits while an automatic restart is pending"] = [[
		item.term.exit_policy = "restart"
		on_status = function()
			on_status = function() on_status = nil; vim.wait(100) end
			item.term:restart()
		end
		finish(item, 3)
		expected = { "status failure", "on_status failure", "status idle", "on_status idle", "detach", "create" }
		status = "idle"
	]],
	["close and reopen from the idle status of a restart"] = [[
		report(item, "blocked")
		log = {}
		on_status = function() on_status = nil; close(item); item.term:focus() end
		item.term:restart()
		expected = { "status idle", "on_status idle", "detach", "create" }
		status, shown = "idle", true
	]],
	["report working and restart while the buffer closes"] = [[
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function() report(item, "working"); item.term:restart() end,
		})
		close(item)
		expected = { "status idle", "detach", "create" }
		status = "idle"
	]],
	["kill after closing"] = [[
		close(item)
		item.term:kill()
		expected = { "status killed ended", "detach", "on_failure 129" }
	]],
	["retire after closing"] = [[
		close(item)
		item.term:kill(true)
		expected = { "status killed ended", "detach" }
	]],
	["close while a kill stops the job"] = [[
		item.term:kill()
		close(item)
		expected = { "status killed ended", "detach", "on_failure 129" }
	]],
	["restart after closing"] = [[
		close(item)
		item.term:restart()
		expected = { "status killed ended", "detach", "status idle", "create" }
		status = "idle"
	]],
	["close while a restart stops the job"] = [[
		item.term:restart()
		close(item)
		expected = { "status idle", "detach", "create" }
		status = "idle"
	]],
	["kill once a restart has stopped the job"] = [[
		local on_exit = item.term.terminal.on_exit
		item.term.terminal.on_exit = function(...) on_exit(...); item.term:kill() end
		item.term:restart()
		expected = { "status idle", "status killed ended", "on_status killed", "on_failure 0", "detach" }
	]],
	["restart from the end of the work of a closed job"] = [[
		report(item, "working")
		log = {}
		on_working_change = function() on_working_change = nil; item.term:restart() end
		close(item)
		expected = { "status killed ended", "on_working_change false", "status idle", "detach", "create" }
		status = "idle"
	]],
	["close from the start of the work"] = [[
		on_working_change = function() on_working_change = nil; close(item) end
		report(item, "working")
		expected = {
			"status working", "on_working_change true", "status killed ended", "on_working_change false", "detach",
			"on_failure 129",
		}
	]],
	["close from the end of the work of a failed job"] = [[
		report(item, "working")
		log = {}
		on_working_change = function() on_working_change = nil; close(item) end
		finish(item, 3)
		expected = { "status failure ended", "on_working_change false", "detach", "on_failure 3" }
		status = "failure"
	]],
}
T["ending a term"]["requests made around an end report it once"] = MiniTest.new_set({
	parametrize = vim.tbl_map(function(name)
		return { name }
	end, vim.fn.sort(vim.tbl_keys(reentrant))),
})
T["ending a term"]["requests made around an end report it once"]["in order"] = function(name)
	child.lua([==[
		item = start({ cmd = exit_with, osc_status = true })
		log, status, shown = {}, "killed", false
		function exit_and_wait()
			finish(item, 0)
			vim.fn.jobwait({ item.term.terminal.job_id }, 1000)
		end
	]==] .. reentrant[name] .. [==[
		wait_for(expected[#expected])
		vim.wait(150)
		expect(log, expected)
		expect({ item.status, terms.has_working() }, { status, false })
		local starts_again = status == "idle"
		expect({ is_listed(item), is_running(item) }, { starts_again, starts_again })
		expect({ item.term.terminal:has_buffer(), item.term.terminal:is_open() }, { starts_again, shown })
	]==])
end

T["ending a term"]["a status shown after the program exited keeps its outcome"] =
	MiniTest.new_set({ parametrize = { { 0, "success" }, { 3, "failure" } } })
T["ending a term"]["a status shown after the program exited keeps its outcome"]["and is not counted as working"] = function(
	code,
	outcome
)
	child.lua(
		[==[
		local code, outcome = ...
		local item = start({
			cmd = exit_with,
			screen_manifest = { default_status = "blocked", debounce_ms = 0 },
		})
		assert(vim.wait(1000, function() return item.status == "blocked" end, 5), item.status)
		log = {}
		finish(item, code)
		wait_for("status " .. outcome .. " ended")
		item.term.screen_manifest.default_status = "working"
		item.term.schedule_status_detection()
		vim.wait(100)
		expect(log, {
			"status " .. outcome .. " ended", "on_status " .. outcome,
			code == 0 and "on_success" or "on_failure " .. code,
		})
		expect({ item.status, terms.has_working() }, { outcome, false })
		item.term:restart()
		assert(vim.wait(1000, function() return item.status == "working" and terms.has_working() end, 5), item.status)
	]==],
		{ code, outcome }
	)
end

T["ending a term"]["a job restarted in the same buffer can report the status of the job before it"] = function()
	child.lua([==[
		local item = start({
			cmd = "echo ready; " .. exit_with,
			exit_policy = "restart",
			screen_manifest = { default_status = "working", debounce_ms = 0 },
		})
		assert(vim.wait(1000, function() return item.status == "working" end, 5), item.status)
		log = {}
		finish(item, 3)
		wait_for("on_status working")
		expect(log, {
			"status failure", "on_working_change false", "on_status failure",
			"status working", "on_working_change true", "on_status working",
		})
		assert(is_running(item))
	]==])
end

T["ending a term"]["a job restarted in the same buffer does not inherit the title of the job before it"] = function()
	child.lua([==[
		local item = start({
			cmd = "test -e again && echo ready && exec cat; touch again; printf '\\033]2;busy\\007'; " .. exit_with,
			exit_policy = "restart",
			screen_manifest = {
				default_status = "blocked",
				debounce_ms = 0,
				rules = { { region = "osc_title", contains = { "busy" }, status = "working", priority = 1 } },
			},
		})
		assert(vim.wait(1000, function() return item.status == "working" end, 5), item.status)
		log = {}
		finish(item, 3)
		wait_for("on_status blocked")
		vim.wait(50)
		expect(log, {
			"status failure", "on_working_change false", "on_status failure", "status blocked", "on_status blocked",
		})
	]==])
end

T["ending a term"]["a status callback that raises stops neither the end of a term"] = MiniTest.new_set({
	parametrize = {
		{ "on_status", "kill", { "status killed ended", "on_status killed", "on_failure 129", "detach" } },
		{
			"on_working_change",
			"kill",
			{ "status killed ended", "on_working_change false", "on_failure 129", "detach" },
		},
		{
			"on_working_change",
			"close",
			{ "status killed ended", "on_working_change false", "detach", "on_failure 129" },
		},
		{ "on_status", "restart", { "status idle", "on_status idle", "detach", "create" } },
	},
})
T["ending a term"]["a status callback that raises stops neither the end of a term"]["nor its restart"] = function(
	callback,
	action,
	expected
)
	child.lua(
		[==[
		local callback, action, expected = ...
		local item = start({ osc_status = true })
		report(item, callback == "on_status" and "blocked" or "working")
		log = {}
		_G[callback] = function() error("callback failed") end
		pcall(action == "close" and close or item.term[action], action == "close" and item or item.term)
		vim.wait(200)
		expect(log, expected)
		expect({ is_listed(item), is_running(item) }, { action == "restart", action == "restart" })
		vim.v.errmsg = ""
	]==],
		{ callback, action, expected }
	)
end

T["ending a term"]["on_status runs once the buffer closed by TermClose is gone"] =
	MiniTest.new_set({ parametrize = { { false }, { true } } })
T["ending a term"]["on_status runs once the buffer closed by TermClose is gone"]["and can open a window"] = function(
	shown
)
	child.lua(
		[==[
		local shown = ...
		local item, buffer_at_status
		vim.api.nvim_create_autocmd("TermClose", { once = true, callback = function() close(item) end })
		item = start({ cmd = exit_with, hidden = not shown })
		log = {}
		on_status = function()
			buffer_at_status = item.term.terminal:has_buffer()
			vim.cmd("new")
		end
		local windows = #vim.api.nvim_list_wins() - (shown and 1 or 0)
		finish(item, 0)
		wait_for("on_success")
		vim.wait(50)
		expect({ logged("on_status success"), buffer_at_status, #vim.api.nvim_list_wins() }, { 1, false, windows + 1 })
	]==],
		{ shown }
	)
end

T["ending a term"]["a status replaced right after TermClose closed the buffer is not notified"] = function()
	child.lua([==[
		local item
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function()
				close(item)
				item.term:restart()
			end,
		})
		item = start({ cmd = exit_with })
		log = {}
		finish(item, 0)
		wait_for("create")
		vim.wait(50)
		expect(log, { "status success ended", "detach", "status idle", "on_status idle", "create" })
		expect({ item.status, is_running(item) }, { "idle", true })
	]==])
end

T["ending a term"]["a restart from an autocmd older than the term is not notified while its buffer closes"] = function()
	child.lua([==[
		local item
		vim.api.nvim_create_autocmd("TermClose", { once = true, callback = function() item.term:restart() end })
		item = start({ osc_status = true })
		report(item, "blocked")
		log = {}
		close(item)
		wait_for("create")
		vim.wait(50)
		expect(log, { "status idle", "detach", "create" })
	]==])
end

local closings = {
	{ "TermClose", "delete", "kill", "keep", { "killed", "on_failure 129" } },
	{ "TermClose", "delete", "retire", "keep", { "killed" } },
	{ "TermClose", "delete", "restart wait kill", "keep", { "idle", "killed", "on_failure 0" } },
	{ "TermClose", "delete", "kill wait restart", "keep", { "killed", "on_failure 129", "idle" } },
	{ "TermClose", "delete", "wait", "keep_on_error", { "killed", "on_success" }, 0 },
	{ "BufWinLeave", "delete", "kill wait restart", "keep", { "killed", "on_failure 129", "idle" } },
}
for _, exit_policy in ipairs({ "close", "keep", "restart" }) do
	for _, wait in ipairs({ "wait", "sleep" }) do
		vim.list_extend(closings, {
			{ "TermClose", "delete", wait, exit_policy, { "killed", "on_failure 129" } },
			{ "TermClose", "delete", "kill " .. wait, exit_policy, { "killed", "on_failure 129" } },
			{ "TermClose", "delete", "restart " .. wait, exit_policy, { "idle" } },
		})
		for _, event in ipairs({ "BufWinLeave", "BufHidden" }) do
			for _, how in ipairs({ "delete", "hide" }) do
				vim.list_extend(closings, {
					{ event, how, "kill " .. wait, exit_policy, { "killed", "on_failure 129" } },
					{ event, how, "restart " .. wait, exit_policy, { "idle" } },
				})
			end
		end
	end
end
T["ending a term"]["a running job whose exit is handled while its buffer closes or is hidden"] =
	MiniTest.new_set({ parametrize = closings })
T["ending a term"]["a running job whose exit is handled while its buffer closes or is hidden"]["ends as killed or restarts"] = function(
	event,
	how,
	actions,
	exit_policy,
	expected,
	code
)
	child.lua(
		[==[
		local event, how, actions, exit_policy, expected, code = ...
		local item, dismissed
		local run = {
			kill = function() item.term:kill() end,
			retire = function() item.term:kill(true) end,
			restart = function() item.term:restart() end,
			wait = function() wait_for_exit(item, pause_with.wait) end,
			sleep = function() wait_for_exit(item, pause_with.sleep) end,
		}
		local quit_with = code and "trap 'exit " .. code .. "' HUP; while :; do sleep 0.02; done"
		local function run_actions()
			for action in vim.gsplit(actions, " ") do run[action]() end
		end
		if event == "TermClose" then
			vim.api.nvim_create_autocmd(event, { once = true, callback = run_actions })
		end
		item = start({ exit_policy = exit_policy, cmd = quit_with, hidden = event == "TermClose" })
		if event ~= "TermClose" then
			vim.api.nvim_create_autocmd(event, { once = true, callback = run_actions })
		end
		log = {}
		on_event = function(event)
			if event.type == "detach" then dismissed = event.dismissed == true end
		end
		local job_id = item.term.terminal.job_id
		if how == "hide" then hide(item) else close(item) end
		local restarts = expected[#expected] == "idle"
		expected = vim.tbl_map(function(entry)
			return ({ killed = "status killed ended", idle = "status idle" })[entry] or entry
		end, expected)
		vim.list_extend(expected, restarts and { "detach", "create" } or { "detach" })
		wait_for(expected[#expected])
		vim.wait(50)
		expect(log, expected)
		expect({ item.status, dismissed }, { restarts and "idle" or "killed", not restarts })
		expect({ is_listed(item), is_running(item), item.term.terminal.job_id ~= job_id }, { restarts, restarts, restarts })
	]==],
		{ event, how, actions, exit_policy, expected, code }
	)
end

T["ending a term"]["a program that ends while its buffer leaves its window"] =
	MiniTest.new_set({ parametrize = { { "delete", "close" }, { "hide", "close" }, { "hide", "keep_on_error" } } })
T["ending a term"]["a program that ends while its buffer leaves its window"]["closes the term"] = function(
	how,
	exit_policy
)
	child.lua(
		[==[
		local how, exit_policy = ...
		local item = start({ exit_policy = exit_policy, cmd = exit_with, hidden = false })
		local bufnr = item.term.terminal.bufnr
		vim.api.nvim_create_autocmd("BufWinLeave", {
			once = true,
			callback = function()
				finish(item, 0)
				wait_for("on_success")
				vim.wait(50)
			end,
		})
		log = {}
		if how == "hide" then hide(item) else close(item) end
		wait_for("detach")
		vim.wait(50)
		expect(log, { "status success ended", "on_success", "detach" })
		expect({ vim.api.nvim_buf_is_valid(bufnr), item.term.terminal:has_buffer() }, { false, false })
	]==],
		{ how, exit_policy }
	)
end

T["ending a term"]["an automatic restart does not wait for the autocmds of the buffer it reuses"] = function()
	child.lua([==[
		local item = start({ exit_policy = "restart", cmd = exit_with, hidden = false })
		local job_id, bufnr = item.term.terminal.job_id, item.term.terminal.bufnr
		local restarted
		vim.api.nvim_create_autocmd("BufWinLeave", {
			once = true,
			callback = function()
				finish(item, 3)
				restarted = vim.wait(1000, function() return item.term.terminal.job_id ~= job_id end, 5)
			end,
		})
		hide(item)
		expect({ restarted, is_running(item), item.term.terminal.bufnr }, { true, true, bufnr })
	]==])
end

T["ending a term"]["a kill does not wait for the autocmds of another buffer"] = MiniTest.new_set({
	parametrize = {
		{ "*", "lua kill_and_wait()" },
		{ "*/user/*", "lua kill_and_wait()" },
		{ '*/user/a"..BufHidden b', "lua kill_and_wait()" },
		{ "*", "call On_BufWinLeave()" },
		{ "*", "source user/leave.vim" },
	},
})
T["ending a term"]["a kill does not wait for the autocmds of another buffer"]["that leaves its window"] = function(
	pattern,
	command
)
	child.lua(
		[==[
		local pattern, command = ...
		vim.fn.mkdir(dir .. "/user")
		vim.fn.writefile({ "lua kill_and_wait()" }, dir .. "/user/leave.vim")
		vim.cmd("function On_BufWinLeave()\nlua kill_and_wait()\nendfunction")
		vim.cmd("new")
		vim.api.nvim_buf_set_name(0, dir .. '/user/a"..BufHidden b')
		local other = vim.api.nvim_get_current_win()
		local item = start({ hidden = false })
		log = {}
		function kill_and_wait()
			item.term:kill()
			wait_for("detach")
		end
		command = command:gsub("user/", dir .. "/%0")
		vim.api.nvim_create_autocmd("BufWinLeave", { once = true, pattern = pattern, command = command })
		vim.api.nvim_win_close(other, true)
		expect(logged("detach"), 1)
	]==],
		{ pattern, command }
	)
end

T["ending a term"]["a restart is kept when Neovim translates the names of autocmds"] = function()
	child.cmd("silent! language messages fr_FR.UTF-8")
	if child.fn.gettext('%s Autocommands for "%s"') == '%s Autocommands for "%s"' then
		MiniTest.skip("Neovim has no French messages here")
	end
	child.lua([==[
		local item = start({ hidden = false })
		vim.api.nvim_create_autocmd("BufWinLeave", {
			once = true,
			callback = function()
				item.term:restart()
				wait_for_exit(item, function() vim.wait(10) end)
			end,
		})
		log = {}
		close(item)
		wait_for("create")
		assert(is_running(item))
	]==])
end

T["ending a term"]["a request made while the buffer leaves its window"] =
	MiniTest.new_set({ parametrize = { { "kill", "detach" }, { "restart", "create" } } })
T["ending a term"]["a request made while the buffer leaves its window"]["waits while another terminal exits meanwhile"] = function(
	action,
	outcome
)
	child.lua(
		[==[
		local action, outcome = ...
		local other = start({ key = "other", cmd = exit_with })
		local item = start({ hidden = false })
		local handled
		vim.api.nvim_create_autocmd("BufWinLeave", {
			once = true,
			nested = true,
			callback = function()
				item.term[action](item.term)
				finish(other, 0)
				vim.wait(1000, function() return handled end, 5)
			end,
		})
		vim.api.nvim_create_autocmd("TermClose", {
			buffer = other.term.terminal.bufnr,
			callback = function()
				wait_for_exit(item, function() vim.wait(10) end)
				handled = true
			end,
		})
		log = {}
		close(item)
		assert(handled)
		wait_for(outcome)
		vim.wait(50)
		expect({ is_listed(item), is_running(item) }, { action == "restart", action == "restart" })
	]==],
		{ action, outcome }
	)
end

T["ending a term"]["a restart is kept"] = MiniTest.new_set({ parametrize = { { "delete" }, { "hide" }, { "kill" } } })
T["ending a term"]["a restart is kept"]["when the BufWinLeave autocmd that requested it waits and raises"] = function(
	how
)
	child.lua(
		[==[
		local how = ...
		local item = start({ hidden = false })
		local bufnr = item.term.terminal.bufnr
		vim.api.nvim_create_autocmd("BufWinLeave", {
			once = true,
			callback = function()
				item.term:restart()
				vim.wait(50)
				error("autocmd failed")
			end,
		})
		log = {}
		if how == "kill" then
			item.term:kill()
		else
			pcall(how == "hide" and hide or close, item)
		end
		wait_for("create")
		assert(not vim.v.errmsg:find("E937"), vim.v.errmsg)
		vim.v.errmsg = ""
		local terminals = vim.tbl_filter(function(buffer)
			return vim.bo[buffer].buftype == "terminal"
		end, vim.api.nvim_list_bufs())
		expect({ #terminals, vim.api.nvim_buf_is_valid(bufnr), is_running(item) }, { 1, false, true })
	]==],
		{ how }
	)
end

T["ending a term"]["a running job whose exit comes while its buffer closes and another terminal exits"] =
	MiniTest.new_set({ parametrize = { { "close" }, { "keep" }, { "restart" } } })
T["ending a term"]["a running job whose exit comes while its buffer closes and another terminal exits"]["ends as killed"] = function(
	exit_policy
)
	child.lua(
		[==[
		local item, other, closing, nested
		local reported = {}
		on_event = function(event, source)
			if source == item then table.insert(reported, event.value or event.type) end
		end
		vim.api.nvim_create_autocmd("TermClose", {
			callback = function(event)
				if event.buf == item.term.terminal.bufnr then
					closing = true
					finish(other, 0)
					wait_for("on_failure 5")
					closing = false
				else
					nested = closing and logged("on_failure 5") == 0
					allow_exit("closing")
					wait_for("on_failure 5")
				end
			end,
		})
		other = start({ key = "other", cmd = exit_with })
		item = start({ exit_policy = ..., cmd = quit_after("closing", 5) })
		wait_until_ready(item)
		close(item)
		expect(reported, { "killed", "detach" })
		expect({ nested, logged("on_failure 5"), logged("on_status killed") }, { true, 1, 0 })
	]==],
		{ exit_policy }
	)
end

T["ending a term"]["the exit of an earlier job while the buffer of the current one closes"] =
	MiniTest.new_set({ parametrize = { { "close", 5, "on_failure 5" }, { "keep_on_error", 0, "on_success" } } })
T["ending a term"]["the exit of an earlier job while the buffer of the current one closes"]["is ignored"] = function(
	exit_policy,
	code,
	callback
)
	child.lua(
		[==[
		local exit_policy, code, callback = ...
		local dismissed
		local item = start({
			exit_policy = exit_policy,
			cmd = quit_after("first", code),
			task_path = "/a/task.md",
			task_project = "alpha",
		})
		wait_until_ready(item)
		local first_job = item.term.terminal.job_id
		close(item)
		item.term.terminal.cmd = quit_after("second", code)
		item.term:focus()
		wait_until_ready(item)
		on_event = function(event)
			if event.type == "detach" then dismissed = event.dismissed end
		end
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function()
				allow_exit("first")
				assert(vim.wait(1500, function() return item.term.jobs[first_job] == false end, 5))
				vim.wait(50)
			end,
		})
		log = {}
		close(item)
		allow_exit("second")
		wait_for(callback)
		vim.wait(50)
		expect(log, { "status killed ended", "detach", callback })
		expect({ dismissed, item.term.awaiting_restart, active.has("/a/task.md") }, { true, false, false })
	]==],
		{ exit_policy, code, callback }
	)
end

local detach_restarts = { { "close", "sleep", "delete" }, { "close", "wait", "bdelete!" } }
for _, exit_policy in ipairs({ "close", "keep", "keep_on_error", "restart" }) do
	for _, deletion in ipairs({ "delete", "unload" }) do
		table.insert(detach_restarts, { exit_policy, "wait", deletion })
	end
end
T["ending a term"]["a restart from on_working_change that waits while the buffer detaches"] =
	MiniTest.new_set({ parametrize = detach_restarts })
T["ending a term"]["a restart from on_working_change that waits while the buffer detaches"]["starts the next job"] = function(
	exit_policy,
	wait,
	deletion
)
	child.lua(
		[==[
		local exit_policy, wait, deletion = ...
		local item = start({ exit_policy = exit_policy, osc_status = true })
		local bufnr, job_id = item.term.terminal.bufnr, item.term.terminal.job_id
		report(item, "working")
		log = {}
		local detach
		on_event = function(event)
			if event.type == "detach" then detach = event end
		end
		on_working_change = function()
			on_working_change = nil
			item.term:restart()
			wait_for_exit(item, pause_with[wait])
		end
		delete_with[deletion](bufnr)
		wait_for("create")
		vim.wait(50)
		expect(log, { "status killed ended", "on_working_change false", "status idle", "detach", "create" })
		expect(detach, { type = "detach", restarting = true })
		expect({ item.status, is_listed(item), is_running(item) }, { "idle", true, true })
		expect({ item.term.terminal.job_id ~= job_id, vim.api.nvim_buf_is_valid(bufnr) }, { true, false })
	]==],
		{ exit_policy, wait, deletion }
	)
end

T["ending a term"]["a running job whose exit comes while another on_detach callback waits"] = MiniTest.new_set({
	parametrize = {
		{ "wait", "before", { "status killed ended", "on_failure 129", "detach" } },
		{ "wait", "after", { "status killed ended", "detach", "on_failure 129" } },
		{ "sleep", "after", { "status killed ended", "detach", "on_failure 129" } },
	},
})
T["ending a term"]["a running job whose exit comes while another on_detach callback waits"]["ends as killed"] = function(
	wait,
	attached,
	expected
)
	child.lua(
		[==[
		local wait, attached, expected = ...
		local item
		local function attach(bufnr)
			vim.api.nvim_buf_attach(bufnr, false, { on_detach = function() wait_for_exit(item, pause_with[wait]) end })
		end
		if attached == "before" then
			vim.api.nvim_create_autocmd("TermOpen", { once = true, callback = function(event) attach(event.buf) end })
		end
		item = start({ exit_policy = "close" })
		local bufnr = item.term.terminal.bufnr
		if attached == "after" then attach(bufnr) end
		log = {}
		delete_with.delete(bufnr)
		vim.wait(50)
		expect(log, expected)
		expect({ item.status, is_listed(item), is_running(item) }, { "killed", false, false })
		expect({ vim.api.nvim_buf_is_valid(bufnr), item.term.follow_up }, { false, nil })
	]==],
		{ wait, attached, expected }
	)
end

T["ending a term"]["a term that ends while the buffer of another one detaches"] = MiniTest.new_set({
	parametrize = {
		{ "exit", "close", { "status success ended", "on_success", "detach" } },
		{ "exit", "keep_on_error", { "status success ended", "on_success", "detach" } },
		{ "kill", "keep", { "status killed ended", "on_failure 129", "detach" } },
		{ "restart", "keep", { "status idle", "detach", "create" } },
	},
})
T["ending a term"]["a term that ends while the buffer of another one detaches"]["closes once that is over"] = function(
	action,
	exit_policy,
	expected
)
	child.lua(
		[==[
		local action, exit_policy, expected = ...
		local other = start({ key = "other", on_failure = false, cmd = exit_with })
		local item = start({ exit_policy = exit_policy, cmd = action == "exit" and exit_with or nil, hidden = false })
		local bufnr = item.term.terminal.bufnr
		local run = {
			exit = function() finish(item, 0) end,
			kill = function() item.term:kill() end,
			restart = function() item.term:restart() end,
		}
		vim.api.nvim_buf_attach(other.term.terminal.bufnr, false, {
			on_detach = function()
				log = {}
				run[action]()
				wait_for_exit(item, pause_with.wait)
				assert(vim.api.nvim_buf_is_valid(bufnr))
			end,
		})
		delete_with.delete(other.term.terminal.bufnr)
		wait_for(expected[#expected])
		vim.wait(50)
		expect(log, expected)
		local restarted = action == "restart"
		expect({ vim.api.nvim_buf_is_valid(bufnr), item.term.follow_up }, { false, nil })
		expect({ item.term.terminal:is_open(), is_running(item) }, { restarted, restarted })
	]==],
		{ action, exit_policy, expected }
	)
end

T["ending a term"]["on_status can open a window for a job that ends while the buffer of another one detaches"] =
	MiniTest.new_set({
		parametrize = {
			{ "exit", { "status success ended", "on_success", "detach" }, "success", "on_success" },
			{
				"restart",
				{ "status success ended", "on_success", "status idle", "detach", "create" },
				"idle",
				"status idle",
			},
		},
	})
T["ending a term"]["on_status can open a window for a job that ends while the buffer of another one detaches"]["and reports only the last status"] = function(
	action,
	expected,
	status,
	reported_after
)
	child.lua(
		[==[
		local action, expected, status, reported_after = ...
		local other = start({ key = "other", on_failure = false })
		local item = start({ exit_policy = "close", cmd = exit_with })
		local bufnr = item.term.terminal.bufnr
		vim.api.nvim_buf_attach(other.term.terminal.bufnr, false, {
			on_detach = function()
				log = {}
				finish(item, 0)
				wait_for_exit(item, pause_with.wait)
				if action == "restart" then item.term:restart() end
				vim.wait(50)
			end,
		})
		on_status = function() vim.cmd("new") end
		local windows = #vim.api.nvim_list_wins()
		delete_with.delete(other.term.terminal.bufnr)
		wait_for(expected[#expected])
		wait_for("on_status " .. status)
		vim.wait(50)
		local position = {}
		for index, entry in ipairs(log) do position[entry] = index end
		assert(position["on_status " .. status] > position[reported_after], vim.inspect(log))
		table.remove(log, position["on_status " .. status])
		expect(log, expected)
		expect({ #vim.api.nvim_list_wins(), vim.api.nvim_buf_is_valid(bufnr) }, { windows + 1, false })
	]==],
		{ action, expected, status, reported_after }
	)
end

T["ending a term"]["on_status of a job that ended by itself can open a window after a callback waited while the buffer detached"] = function()
	child.lua([==[
		local item
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function() delete_with.delete(item.term.terminal.bufnr) end,
		})
		item = start({ cmd = exit_with })
		vim.api.nvim_buf_attach(item.term.terminal.bufnr, false, { on_detach = function() vim.wait(50) end })
		on_status = function() vim.cmd("new") end
		log = {}
		local windows = #vim.api.nvim_list_wins()
		finish(item, 0)
		wait_for("on_status success")
		expect(#vim.api.nvim_list_wins(), windows + 1)
	]==])
end

T["ending a term"]["with 'verbose' set and an empty call stack"] = MiniTest.new_set({
	parametrize = {
		{ "restart", { "status idle", "detach", "create" } },
		{ "kill", { "status killed ended", "on_failure 129", "detach" } },
		{ "exit", { "status success ended", "on_success", "detach" } },
	},
	hooks = {
		pre_case = function()
			child.o.verbose = 1
		end,
		post_case = function()
			child.o.verbose = 0
		end,
	},
})
T["ending a term"]["with 'verbose' set and an empty call stack"]["still goes ahead with a"] = function(action, expected)
	child.lua(
		[==[
		local action, expected = ...
		local item = start({ exit_policy = "close", cmd = exit_with, hidden = false })
		local bufnr = item.term.terminal.bufnr
		local ok, err = pcall(vim.fn.expand, "<stack>")
		assert(not ok and err:find("E489", 1, true), err)
		log = {}
		if action == "exit" then
			finish(item, 0)
		else
			item.term[action](item.term)
		end
		wait_for(expected[#expected])
		vim.wait(50)
		expect(log, expected)
		expect({ vim.api.nvim_buf_is_valid(bufnr), item.term.follow_up }, { false, nil })
		expect(is_running(item), action == "restart")
	]==],
		{ action, expected }
	)
end

T["ending a term"]["the terminal panel is redrawn after a callback waited while the buffer detached"] = function()
	child.lua([==[
		package.loaded["neoplane.terms.term_panel"] = nil
		require("neoplane.config").term_panel = { width = 24, keybindings = {} }
		terms.raise_panel()
		local panel = vim.api.nvim_get_current_buf()
		local function shows_job()
			return vim.iter(vim.api.nvim_buf_get_lines(panel, 0, -1, false)):any(function(line) return line:find("job") end)
		end
		local item = start({ display_name = "job" })
		assert(vim.wait(1000, shows_job, 5))
		vim.api.nvim_buf_attach(item.term.terminal.bufnr, false, { on_detach = function() vim.wait(50) end })
		delete_with.delete(item.term.terminal.bufnr)
		assert(vim.wait(1000, function() return not shows_job() end, 5))
	]==])
end

T["ending a term"]["a restart starts when BufWipeout waits after TermClose waited"] = function()
	child.lua([==[
		local item
		vim.api.nvim_create_autocmd("TermClose", {
			once = true,
			callback = function()
				item.term:restart()
				wait_for_exit(item, pause_with.wait)
			end,
		})
		vim.api.nvim_create_autocmd("BufWipeout", { once = true, callback = function() vim.wait(50) end })
		item = start()
		log = {}
		close(item)
		wait_for("create")
		expect(log, { "status idle", "detach", "create" })
		assert(is_running(item))
	]==])
end

T["ending a term"]["a buffer that stays because an autocmd raised while it was deleted"] = MiniTest.new_set({
	parametrize = {
		{ "restart close", "keep", false, 1 },
		{ "close restart", "keep", false, 1 },
		{ "close focus kill", "keep", false, 0 },
		{ "close focus restart", "keep", true, 1 },
		{ "close", "close", false, 0 },
	},
})
T["ending a term"]["a buffer that stays because an autocmd raised while it was deleted"]["is deleted by the end of the term"] = function(
	actions,
	exit_policy,
	shown,
	terminal_count
)
	child.lua(
		[==[
		local actions, exit_policy, shown, terminal_count = ...
		local item = start({ exit_policy = exit_policy, cmd = print_lines .. "cat; sleep 1" })
		local bufnr, windows = item.term.terminal.bufnr, #vim.api.nvim_list_wins()
		wait_for_line(bufnr, "two")
		local run = {
			close = function()
				close_stopped(item, function()
					if exit_policy == "close" then wait_for_exit(item, pause_with.wait) end
				end)
				assert(vim.api.nvim_buf_is_valid(bufnr))
			end,
			focus = function()
				wait_for("on_failure 129")
				local job_id = item.term.terminal.job_id
				local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)
				item.term:focus()
				vim.wait(50)
				expect(vim.v.errmsg, "")
				expect({ item.term.terminal.bufnr, vim.api.nvim_get_current_buf() }, { bufnr, bufnr })
				expect({ item.term.terminal.job_id, is_running(item), logged("create") }, { job_id, false, 1 })
				expect(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), lines)
				assert(vim.tbl_contains(lines, "two"), vim.inspect(lines))
			end,
			restart = function() item.term:restart() end,
			kill = function() item.term:kill() end,
		}
		for action in vim.gsplit(actions, " ") do run[action]() end
		vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(bufnr) end, 5)
		vim.wait(50)
		local terminals = vim.tbl_filter(function(buffer)
			return vim.bo[buffer].buftype == "terminal"
		end, vim.api.nvim_list_bufs())
		expect({ #terminals, vim.api.nvim_buf_is_valid(bufnr) }, { terminal_count, false })
		expect({ item.term.terminal:is_open(), #vim.api.nvim_list_wins() - windows }, { shown, shown and 1 or 0 })
	]==],
		{ actions, exit_policy, shown, terminal_count }
	)
end

T["ending a term"]["focusing a buffer without its terminal that is modifiable enters insert mode"] = function()
	child.lua([==[
		local item = start()
		local bufnr = item.term.terminal.bufnr
		close_stopped(item)
		wait_for("on_failure 129")
		vim.bo[bufnr].modifiable = true
		item.term:focus()
	]==])
	wait_for_mode("i")
end

T["ending a term"]["a put whose buffer loses its terminal before the delayed insert stays in normal mode"] = function()
	child.lua([==[
		item = start()
		item.term:focus()
	]==])
	wait_for_mode("t")
	child.lua([==[
		bufnr = item.term.terminal.bufnr
		local chan_send, stopped = vim.api.nvim_chan_send, false
		vim.api.nvim_chan_send = function(...)
			chan_send(...)
			vim.api.nvim_chan_send = chan_send
			close_stopped(item)
			stopped = true
			vim.api.nvim_set_current_buf(bufnr)
		end
		item.term:put("hello", true)
		vim.wait(100)
		assert(stopped, vim.v.errmsg)
	]==])
	child.lua(
		[==[expect({ vim.v.errmsg, vim.api.nvim_get_mode().mode, vim.api.nvim_get_current_buf() }, { "", "n", bufnr })]==]
	)
end

T["ending a term"]["a term whose buffer was deleted while its first job started"] =
	MiniTest.new_set({ parametrize = { { "during" }, { "between" }, { "after" } } })
T["ending a term"]["a term whose buffer was deleted while its first job started"]["can restart during or after the deletion"] = function(
	requested
)
	child.lua(
		[==[
		local requested = ...
		local item, job_id
		on_event = function(_, source) item = source end
		vim.api.nvim_create_autocmd("BufWipeout", {
			once = true,
			callback = function()
				assert(vim.wait(3000, function() return vim.fn.jobwait({ job_id }, 0)[1] ~= -1 end, 5))
				vim.wait(20)
				if requested == "during" then item.term:restart() end
				vim.wait(50)
			end,
		})
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			nested = true,
			callback = function(event)
				job_id = vim.bo[event.buf].channel
				wait_until_launched()
				vim.cmd("bdelete! " .. event.buf)
				if requested == "between" then item.term:restart() end
				vim.wait(50)
			end,
		})
		start({ hidden = false, cmd = launch_cat })
		if requested == "after" then item.term:restart() end
		assert(vim.wait(3000, function() return logged("create") == 2 end, 5), vim.inspect(log))
		vim.wait(50)
		expect({ is_running(item), is_listed(item) }, { true, true })
		expect({ logged("status failure ended"), logged("on_failure nil"), logged("on_failure 129") }, { 1, 1, 0 })
	]==],
		{ requested }
	)
end

T["ending a term"]["on_success reads the output of a buffer deleted before it runs"] = MiniTest.new_set({
	parametrize = {
		{ "kill", false },
		{ "retire", false },
		{ "retire", true },
		{ "delete", false },
		{ "delete", true },
		{ "restart", false },
		{ "restart", true },
		{ "kill and refocus", false },
	},
})
T["ending a term"]["on_success reads the output of a buffer deleted before it runs"]["from a status callback"] = function(
	action,
	with_failure
)
	child.lua(
		[==[
		local action, with_failure = ...
		local opts = { cmd = print_lines .. exit_with, on_success = read_output }
		if not with_failure then opts.on_failure = false end
		local item = start(opts)
		local bufnr = item.term.terminal.bufnr
		local function wait_for_next_job()
			wait_for("create")
			wait_for_line(item.term.terminal.bufnr, "other")
		end
		on_status = function()
			on_status = nil
			item.term.terminal.cmd = "echo other; exec cat"
			if action == "delete" then
				close(item)
			elseif action == "restart" then
				item.term:restart()
				wait_for_next_job()
			else
				item.term:kill(action == "retire")
				vim.wait(100)
				if action == "kill and refocus" then
					item.term:focus()
					wait_for_next_job()
				end
			end
			assert(not vim.api.nvim_buf_is_valid(bufnr))
		end
		log = {}
		finish(item, 0)
		wait_for("on_success")
		vim.wait(50)
		expect({ logged("on_success"), logged("on_failure 0") }, { 1, 0 })
		expect(reads, { { { "one", "two", "0" }, "0" } })
	]==],
		{ action, with_failure }
	)
end

T["ending a term"]["on_success reads the output of a running job whose buffer closed"] = MiniTest.new_set({
	parametrize = {
		{ "bdelete!", "keep" },
		{ "bwipeout!", "keep" },
		{ "bunload!", "keep" },
		{ "noautocmd bdelete!", "keep" },
		{ "bdelete!", "restart" },
		{ "noautocmd bdelete!", "restart" },
	},
})
T["ending a term"]["on_success reads the output of a running job whose buffer closed"]["when it exits with code 0"] = function(
	how,
	exit_policy
)
	child.lua(
		[==[
		local how, exit_policy = ...
		local cmd = exit_on_hangup
		if exit_policy == "restart" then
			cmd = "if test -e again; then " .. cmd .. "; fi; touch again; echo first; exit 3"
		end
		local item = start({ cmd = cmd, exit_policy = exit_policy, on_success = read_output })
		assert(vim.wait(3000, function() return item.term.terminal:has_buffer() end, 5))
		wait_for_line(item.term.terminal.bufnr, "two")
		log = {}
		close(item, how)
		wait_for("on_success")
		vim.wait(50)
		expect(log, { "status killed ended", "detach", "on_success" })
		expect(reads, { { { "one", "two" }, "two" } })
	]==],
		{ how, exit_policy }
	)
end

T["ending a term"]["on_success reads the output of a buffer closed by TermClose"] = function()
	child.lua([==[
		local item
		vim.api.nvim_create_autocmd("TermClose", { once = true, callback = function() close(item) end })
		item = start({ cmd = print_lines .. exit_with, on_success = read_output })
		wait_for_line(item.term.terminal.bufnr, "two")
		finish(item, 0)
		wait_for("on_success")
		expect(reads, { { { "one", "two", "0" }, "0" } })
	]==])
end

T["ending a term"]["a stopped job whose on_success is not called keeps no output"] = MiniTest.new_set({
	parametrize = {
		{ "kill", false },
		{ "retire", false },
		{ "retire", true },
		{ "restart", false },
		{ "restart", true },
		{ "kill", false, "bwipeout!" },
		{ "retire", true, "noautocmd bwipeout!" },
		{ "restart", true, "bwipeout!" },
	},
})
T["ending a term"]["a stopped job whose on_success is not called keeps no output"]["when its buffer is deleted"] = function(
	action,
	with_failure,
	closed_before_exit
)
	child.lua(
		[==[
		local action, with_failure, closed_before_exit = ...
		local opts = { cmd = exit_on_hangup, on_success = read_output }
		if not with_failure then opts.on_failure = false end
		local item = start(opts)
		local bufnr = item.term.terminal.bufnr
		wait_for_line(bufnr, "two")
		local job = item.term.job
		if action == "restart" then
			item.term:restart()
		else
			item.term:kill(action == "retire")
		end
		if closed_before_exit ~= vim.NIL then close(item, closed_before_exit) end
		assert(vim.wait(3000, function()
			return job.exit_status == 0 and not vim.api.nvim_buf_is_valid(bufnr)
		end, 5))
		vim.wait(50)
		expect({ logged("on_success"), (pcall(job.output.last_line)) }, { 0, false })
	]==],
		{ action, with_failure, closed_before_exit or vim.NIL }
	)
end

local idle_reports = { "status idle", "on_working_change false", "on_status idle" }
T["ending a term"]["a job that ends before a kill or restart stops it keeps no output"] = MiniTest.new_set({
	parametrize = {
		{ "restart, wiped by on_status", vim.list_extend(vim.list_slice(idle_reports), { "detach", "create" }) },
		{ "restart, exit during on_status", vim.list_extend(vim.list_slice(idle_reports), { "detach", "create" }) },
		{ "kill from TermClose", { "status success ended", "on_status success", "detach" } },
		{
			"kill from TermClose, then restart",
			{ "status success ended", "status idle", "on_status idle", "detach", "create" },
		},
	},
})
T["ending a term"]["a job that ends before a kill or restart stops it keeps no output"]["when its buffer is deleted"] = function(
	ordering,
	expected
)
	child.lua(
		[==[
		local ordering, expected = ...
		local killed_from_term_close = vim.startswith(ordering, "kill from TermClose")
		local item
		if killed_from_term_close then
			vim.api.nvim_create_autocmd("TermClose", {
				callback = function(event)
					if item and event.buf == item.term.terminal.bufnr then
						item.term:kill(true)
						return true
					end
				end,
			})
		end
		local cmd = "trap 'exit 0' HUP; " .. print_lines .. exit_with
		item = start({ cmd = cmd, on_success = read_output, osc_status = true })
		local bufnr, job_id = item.term.terminal.bufnr, item.term.terminal.job_id
		wait_for_line(bufnr, "two")
		local job = item.term.job
		if ordering == "kill from TermClose" then
			log = {}
			finish(item, 0)
		elseif killed_from_term_close then
			local other = start({ key = "other", on_failure = false })
			vim.api.nvim_buf_attach(other.term.terminal.bufnr, false, {
				on_detach = function()
					log = {}
					finish(item, 0)
					wait_for_exit(item, pause_with.wait)
					item.term:restart()
				end,
			})
			delete_with.delete(other.term.terminal.bufnr)
		else
			local during_report = {
				["restart, wiped by on_status"] = function() close(item, "bwipeout!") end,
				["restart, exit during on_status"] = function()
					finish(item, 0)
					assert(vim.wait(3000, function() return item.term.jobs[job_id] == false end, 5))
				end,
			}
			report(item, "working")
			log = {}
			on_status = function()
				on_status = nil
				during_report[ordering]()
			end
			item.term:restart()
		end
		wait_for(expected[#expected])
		assert(vim.wait(3000, function()
			return job.exit_status == 0 and not vim.api.nvim_buf_is_valid(bufnr)
		end, 5))
		vim.wait(50)
		expect(log, expected)
		assert(not pcall(job.output.last_line), "the output was kept")
	]==],
		{ ordering, expected }
	)
end

local reports = { "working", "on_status working", "blocked", "on_status blocked" }
local function after_reports(...)
	return vim.list_extend(vim.list_slice(reports), { ... })
end
T["ending a term"]["events of a term while the TermClose of another one waits"] = MiniTest.new_set({
	parametrize = {
		{ "exits", "finish", after_reports("success", "on_status success") },
		{ "exits", "exit", after_reports("success", "on_status success") },
		{ "exits", "exit alike and close", after_reports("failure", "dismissed nil", "on_status failure") },
		{ "exits", "kill", after_reports("killed", "on_status killed", "dismissed true") },
		{ "exits", "close", { "working", "on_status working", "killed", "dismissed true" } },
		{ "exits", "close from TermRequest", { "killed", "dismissed true" } },
		{ "exits", "kill from BufEnter", { "killed", "on_status killed", "dismissed true" } },
		{ "closes", "finish", after_reports("success", "on_status success") },
		{ "closes", "exit", after_reports("success", "on_status success") },
	},
})
T["ending a term"]["events of a term while the TermClose of another one waits"]["are unaffected"] = function(
	other,
	action,
	expected
)
	child.lua(
		[==[
		local other, action, expected = ...
		local item, closing
		local function is_from(event, source) return source and event.buf == source.term.terminal.bufnr end
		vim.api.nvim_create_autocmd("TermClose", {
			nested = true,
			callback = function(event)
				if is_from(event, closing) then
					if action == "kill from BufEnter" then
						vim.cmd("sbuffer " .. item.term.terminal.bufnr)
					else
						finish(item, 0)
						vim.uv.sleep(50)
					end
					vim.wait(200)
				elseif is_from(event, item) and action == "exit alike and close" then
					close(item)
				end
			end,
		})
		vim.api.nvim_create_autocmd({ "TermRequest", "BufEnter" }, {
			callback = function(event)
				if is_from(event, item) and action == "close from " .. event.event then close(item) end
				if is_from(event, item) and action == "kill from " .. event.event then item.term:kill() end
			end,
		})
		local report_twice = "printf '\\033]7501;state=working\\007\\033]7501;state=blocked\\007'; "
		item = start({
			key = "reporting",
			cmd = "read -r _; " .. report_twice .. (action == "exit" and "exit 0" or exit_with),
			osc_status = true,
		})
		closing = start({ cmd = exit_with })
		log = {}
		local reported = {}
		on_event = function(event, source)
			if source == item then
				table.insert(reported, event.type == "status" and item.status or "dismissed " .. tostring(event.dismissed))
			end
		end
		on_status = function(source)
			if source ~= item then return end
			table.insert(reported, "on_status " .. item.status)
			if item.status == "working" and action == "kill" then item.term:kill() end
			if item.status == "working" and action == "close" then close(item) end
			if item.status == "blocked" and action == "exit alike and close" then
				finish(item, 3)
				vim.wait(100)
			end
		end
		if other == "exits" then finish(closing, 3) else close(closing) end
		wait_for(other == "exits" and "on_failure 3" or "detach")
		if action == "finish" then finish(item, 0) end
		vim.wait(200)
		expect(reported, expected)
	]==],
		{ other, action, expected }
	)
end

T["ending a term"]["a job that exits while it starts keeps its outcome"] = MiniTest.new_set({
	parametrize = { { "kill", "open" }, { "kill", "spawn" }, { "restart", "open" }, { "restart", "spawn" } },
})
T["ending a term"]["a job that exits while it starts keeps its outcome"]["and its term can end or restart"] = function(
	action,
	started_by
)
	child.lua(
		[==[
		local action, started_by = ...
		local item = started_by == "spawn" and start()
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			callback = function(event) assert(vim.fn.jobwait({ vim.bo[event.buf].channel }, 60000)[1] ~= -1) end,
		})
		if item then
			item.term.terminal.cmd = "exit 3"
			item.term:restart()
			wait_for("create")
		else
			item = start({ cmd = "exit 3", hidden = false, task_path = "/a/task.md", task_project = "alpha" })
			assert(active.has("/a/task.md") and not active.is_busy("/a/task.md"))
		end
		wait_for("on_failure 3")
		vim.wait(20)
		expect({ logged("status failure ended"), logged("on_failure 3") }, { 1, 1 })
		expect({ item.status, is_listed(item) }, { "failure", true })
		item.term.terminal.cmd = "cat"
		log = {}
		item.term[action](item.term)
		wait_for(action == "kill" and "detach" or "create")
		vim.wait(50)
		if action == "kill" then
			expect(log, { "detach" })
			expect({ item.status, is_listed(item) }, { "failure", false })
		else
			expect({ item.status, is_listed(item), is_running(item) }, { "idle", true, true })
		end
	]==],
		{ action, started_by }
	)
end

T["ending a term"]["a job that exits while it starts closes its term"] =
	MiniTest.new_set({ parametrize = { { true }, { false } } })
T["ending a term"]["a job that exits while it starts closes its term"]["once the start is over"] = function(hidden)
	child.lua(
		[==[
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			callback = function(event)
				assert(vim.fn.jobwait({ vim.bo[event.buf].channel }, 60000)[1] ~= -1)
				vim.wait(20)
			end,
		})
		local item = start({ cmd = print_lines .. "exit 0", exit_policy = "close", hidden = ..., on_success = read_output })
		wait_for("detach")
		expect(log, { "create", "status success ended", unpack(... and { "on_status success", "on_success", "detach" } or { "on_success", "detach" }) })
		expect(reads, { { { "one", "two" }, "two" } })
		expect({ is_listed(item), #vim.api.nvim_list_wins() }, { false, 1 })
	]==],
		{ hidden }
	)
end

T["ending a term"]["a job that exited while it started keeps its outcome when its buffer closes at once"] = function()
	child.lua([==[
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			callback = function(event) assert(vim.fn.jobwait({ vim.bo[event.buf].channel }, 60000)[1] ~= -1) end,
		})
		on_event = function(event, item)
			if event.type == "create" then
				close(item)
			else
				assert(not event.dismissed)
			end
		end
		start({ cmd = print_lines .. "exit 0", on_success = read_output })
		wait_for("on_status success")
		expect(log, { "create", "status success ended", "detach", "on_success", "on_status success" })
		expect(reads, { { { "one", "two" }, "two" } })
	]==])
end

local start_paths = [==[
		local path, reporting = ...
		local visible = path:find("visible") ~= nil
		local exits, reasons = {}, {}
		local jobstart = vim.fn.jobstart
		vim.fn.jobstart = function(cmd, opts)
			local on_exit = opts.on_exit
			opts.on_exit = function(job_id, code)
				exits[job_id] = code
				on_exit(job_id, code)
			end
			return jobstart(cmd, opts)
		end
		local schedule = vim.schedule
		vim.schedule = function(callback)
			schedule(function()
				local ok, err = pcall(callback)
				if not ok then vim.v.errmsg = tostring(err) end
			end)
		end

		local function start_term(opts)
			return start(vim.tbl_extend("force", {
				cmd = "cat",
				on_success = reporting and function() table.insert(log, "on_success") end or nil,
				on_failure = reporting and function(code, failure)
					table.insert(log, "on_failure " .. tostring(code))
					table.insert(reasons, failure)
				end,
			}, opts))
		end

		local function prepare(cmd)
			if path == "focus" or path == "deferred focus" or path == "hidden" then
				return function()
					return start_term({
						cmd = path == "deferred focus" and function(callback)
							vim.schedule(function() callback(cmd) end)
						end or cmd,
						hidden = path == "hidden",
					})
				end
			end
			local automatic = path:find("automatic") ~= nil
			local item = start_term({ exit_policy = automatic and "restart" or "keep", cmd = automatic and exit_with or "cat" })
			if visible then item.term:focus() end
			if path == "refocus" or path == "put" then
				close(item)
				vim.wait(1000, function() return exits[item.term.terminal.job_id] end, 5)
				vim.wait(20)
			end
			item.term.terminal.cmd = cmd
			return function()
				if automatic then
					finish(item, 3)
				elseif path == "refocus" then
					item.term:focus()
				elseif path == "put" then
					item.term:put("text")
				else
					item.term:restart()
				end
			end, item
		end

		local function observe(item)
			local seen = { item = item, events = {} }
			local function record()
				local send = seen.item.term.send
				seen.item.term.send = function(event)
					table.insert(seen.events, event)
					send(event)
				end
			end
			if item then
				record()
			else
				on_event = function(event, source)
					on_event = nil
					assert(event.type == "create")
					seen.item = source
					record()
				end
			end
			function seen.sent(kind, value)
				return vim.tbl_filter(function(event)
					return event.type == kind and (not value or event.value == value and event.ended)
				end, seen.events)
			end
			return seen
		end

		local function logged_failures()
			return vim.tbl_filter(function(entry) return entry:find("^on_failure") end, log)
		end
	]==]

local deleted_starts = {}
for _, path in ipairs({
	"focus",
	"deferred focus",
	"hidden",
	"refocus",
	"put",
	"automatic restart",
	"visible automatic restart",
	"restart",
	"visible restart",
}) do
	for _, event in ipairs({ "TermOpen", "FileType" }) do
		for _, reporting in ipairs({ true, false }) do
			table.insert(deleted_starts, { path, reporting, event })
		end
	end
end

T["ending a term"]["a start whose buffer is deleted by an autocmd fails once"] =
	MiniTest.new_set({ parametrize = deleted_starts })
T["ending a term"]["a start whose buffer is deleted by an autocmd fails once"]["and can be retried"] = function(
	path,
	reporting,
	event
)
	child.lua(start_paths .. [==[
		local event = select(3, ...)
		local reason = "Terminal buffer deleted during startup"
		local function check(order, code)
			vim.fn.delete(dir .. "/launched")
			local cmd = order == "wait, delete" and "exit " .. code
				or "trap 'exit " .. code .. "' HUP; touch launched; while :; do sleep 0.02; done"
			local act, item = prepare(cmd)
			local windows, terminals = #vim.api.nvim_list_wins(), 0
			local failed_job, failed_bufnr
			local buffers = #vim.api.nvim_list_bufs()
			local function wait_for_exit_code()
				assert(vim.wait(3000, function() return exits[failed_job] ~= nil end, 5))
			end
			vim.api.nvim_create_autocmd(event, {
				once = true,
				pattern = event == "FileType" and "neoplane-terminal" or "*",
				callback = function(args)
					terminals = terminals + 1
					failed_bufnr = args.buf
					failed_job = vim.bo[args.buf].channel
					if order == "wait, delete" then
						wait_for_exit_code()
					else
						wait_until_launched()
					end
					local ok, err = pcall(vim.api.nvim_buf_delete, args.buf, { force = true })
					if not ok and event == "TermOpen" then error(err, 0) end
				end,
			})
			local dismissed
			on_event = function(received)
				if received.type == "detach" then dismissed = received.dismissed end
			end
			log, reasons, last = {}, {}, nil
			vim.v.errmsg = ""
			local ok, err = pcall(act)
			item = item or last
			assert(vim.wait(3000, function() return failed_job and exits[failed_job] end, 5), "no exit")
			vim.wait(50)

			local label = vim.inspect({ order = order, code = code, log = log, reasons = reasons, errmsg = vim.v.errmsg })
			assert(exits[failed_job] == code, label)
			assert(terminals == 1 and not vim.api.nvim_buf_is_valid(failed_bufnr), label)
			assert(logged("on_success") == 0 and logged("status success ended") == 0 and logged("status killed ended") == 0, label)
			assert(logged("on_failure " .. code) == 0, label)
			if reporting then
				assert(ok, tostring(err) .. label)
				assert(vim.deep_equal(reasons, { reason }), label)
				assert(vim.v.errmsg == "" or vim.v.errmsg == "E813: Cannot close autocmd window", label)
			else
				assert((ok and vim.v.errmsg or err):find(reason, 1, true), tostring(err) .. label)
			end
			vim.v.errmsg = ""
			assert(dismissed == (path:find("automatic") and true or nil), label)
			local first = path == "focus" or path == "deferred focus"
			assert(logged("create") == (first and 1 or 0), label)
			assert(#vim.api.nvim_list_wins() == windows - (visible and 1 or 0), label)
			if path == "hidden" then
				assert(item == nil, label)
				expect(log, reporting and { "on_failure nil" } or {})
				expect(#vim.api.nvim_list_bufs(), buffers)
				log = {}
				item = start_term({})
			else
				local terminal = item.term.terminal
				expect({ terminal.bufnr, terminal.job_id, terminal:is_open() }, { nil, nil, false })
				expect({ logged("status failure ended") }, { (reporting or path:find("automatic")) and 1 or 0 })
				if first then
					assert(is_listed(item) and logged("detach") == 0, label)
				end
				terminal.cmd = "cat"
				log = {}
				assert(item.term:focus())
				expect({ terminal:is_open(), is_listed(item) }, { true, true })
			end
			vim.wait(50)
			assert(is_running(item))
			assert(logged("on_failure nil") == 0 and logged("on_failure " .. code) == 0, vim.inspect(log))
			item.term:kill()
			wait_for("detach")
			vim.wait(20)
		end

		check("delete", 5)
		check("wait, delete", 0)
	]==], { path, reporting, event })
end

local killed_starts = {}
for _, path in ipairs({ "focus", "refocus", "put", "automatic restart", "restart", "visible restart" }) do
	for _, reporting in ipairs({ true, false }) do
		for _, retired in ipairs({ false, true }) do
			table.insert(killed_starts, { path, reporting, retired })
		end
	end
end

T["ending a term"]["a kill made while a job starts"] = MiniTest.new_set({ parametrize = killed_starts })
T["ending a term"]["a kill made while a job starts"]["applies once the start is over"] = function(
	path,
	reporting,
	retired
)
	child.lua(start_paths .. [==[
		local retired = select(3, ...)

		local function check(actions, code)
			vim.fn.delete(dir .. "/launched")
			local act, item = prepare(code and "exit " .. code or launch_cat)
			local seen = observe(item)
			local failed_job, bufnr
			vim.api.nvim_create_autocmd("TermOpen", {
				once = true,
				callback = function(args)
					item = seen.item
					bufnr = args.buf
					failed_job = vim.bo[bufnr].channel
					if not code then wait_until_launched() end
					local err
					for action in vim.gsplit(actions, " ") do
						if action == "kill" then
							item.term:kill(retired)
						elseif action == "restart" then
							item.term:restart()
						elseif action == "delete" then
							local ok, delete_error = pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
							err = not ok and delete_error or err
						elseif action == "exit" then
							assert(vim.wait(3000, function() return exits[failed_job] end, 5))
						elseif action == "wait" then
							vim.wait(40)
						else
							err = "autocmd failed"
						end
					end
					if err then error(err, 0) end
				end,
			})
			log, reasons = {}, {}
			vim.v.errmsg = ""
			local ok, err = pcall(act)
			assert(vim.wait(3000, function() return failed_job and exits[failed_job] end, 5), "no exit")
			vim.wait(40)

			local label = vim.inspect({ actions, code, log = log, reasons = reasons, events = seen.events, err = err, errmsg = vim.v.errmsg })
			local failed = actions:find("delete") or actions:find("raise")
			local expected = {}
			if reporting and failed then
				expected = { "on_failure nil" }
			elseif reporting and not retired then
				expected = { "on_failure " .. (code or 0) }
			end
			assert(vim.deep_equal(logged_failures(), expected), label)
			assert(logged("on_success") == 0, label)
			local outcome = failed and "failure" or not code and "killed" or code == 0 and "success" or "failure"
			for _, value in ipairs({ "killed", "success", "failure" }) do
				local silent = failed and not reporting and path ~= "automatic restart"
				assert(#seen.sent("status", value) == (value == outcome and not silent and 1 or 0), value .. label)
			end
			if failed and not reporting then
				local reason = actions:find("delete") and "Terminal buffer deleted during startup" or "autocmd failed"
				assert((ok and vim.v.errmsg or err):find(reason, 1, true), label)
			else
				assert(ok and vim.v.errmsg == "", label)
			end
			vim.v.errmsg = ""

			local detaches, restart_failures = seen.sent("detach"), seen.sent("restart_failed")
			local detached_before = path == "refocus" or path == "put"
			local restarting = path:find("restart") and path ~= "automatic restart"
			local ends = restarting and failed and restart_failures or detaches
			assert(#detaches == (detached_before and failed and 0 or restarting and not failed and 2 or 1), label)
			assert(#restart_failures == (restarting and failed and 1 or 0), label)
			if #ends > 0 and not (path == "automatic restart" and actions:find("delete")) then
				assert((ends[#ends].dismissed == true) == not retired, label)
			end
			assert(not is_listed(item) and not vim.api.nvim_buf_is_valid(bufnr) and not item.term.terminal.bufnr, label)

			item.term.terminal.cmd = "cat"
			log = {}
			assert(item.term:focus())
			vim.wait(40)
			assert(is_running(item) and is_listed(item), label)
			item.term:kill()
			wait_for("detach")
			vim.wait(20)
		end

		check("kill")
		check("kill wait")
		check("kill exit", 0)
		check("exit kill", 5)
		check("kill delete")
		if not retired then
			check("kill restart")
			check("restart kill")
			check("delete kill")
			check("kill raise")
		end
	]==], { path, reporting, retired })
end

T["ending a term"]["a kill held by an attached first start"] = MiniTest.new_set({
	parametrize = {
		{ true, "plain" },
		{ true, "retired" },
		{ true, "merging" },
		{ false, "plain" },
		{ false, "merging" },
	},
})
T["ending a term"]["a kill held by an attached first start"]["dismisses unless retired or merging when the start raises"] = function(
	reporting,
	kind
)
	child.lua(start_paths .. [==[
		local kind = select(3, ...)
		for _, order in ipairs({ "wait kill", "kill wait" }) do
			local act = prepare("cat")
			local seen = observe()
			vim.api.nvim_create_autocmd("TermOpen", {
				once = true,
				callback = function()
					for action in vim.gsplit(order, " ") do
						if action == "kill" then
							seen.item.term:kill(kind == "retired", kind == "merging")
						else
							vim.wait(40)
						end
					end
					error("autocmd failed", 0)
				end,
			})
			log = {}
			local ok, err = pcall(act)
			vim.wait(40)
			local label = vim.inspect({ order, log, seen.events, err })
			assert(ok == reporting and (ok or err:find("autocmd failed", 1, true)), label)
			assert(vim.deep_equal(logged_failures(), reporting and { "on_failure nil" } or {}), label)
			local detaches = seen.sent("detach")
			assert(#detaches == 1 and (detaches[1].dismissed == true) == (kind == "plain"), label)
			assert(not is_listed(seen.item), label)
		end
	]==], { "focus", reporting, kind })
end

local cleaned_starts = {
	{ "focus", true, "delete" },
	{ "focus", true, "raise" },
	{ "focus", false, "delete" },
	{ "restart", true, "raise" },
	{ "restart", false, "raise" },
	{ "visible restart", true, "raise" },
}

T["ending a term"]["a request made while a failed start is cleaned up"] =
	MiniTest.new_set({ parametrize = cleaned_starts })
T["ending a term"]["a request made while a failed start is cleaned up"]["waits for the failure"] = function(
	path,
	reporting,
	cause
)
	child.lua(start_paths .. [==[
		local cause = select(3, ...)
		local other = require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)

		local function check(request)
			if path == "focus" then other:focus() end
			vim.fn.delete(dir .. "/launched")
			local act, item = prepare(launch_cat)
			local seen = observe(item)
			local result, launches = nil, 0
			local function make_request()
				if request == "focus" then
					result = seen.item.term:focus()
				else
					seen.item.term:kill(request == "retire")
				end
			end
			local opened = vim.api.nvim_create_autocmd("TermOpen", {
				callback = function(args)
					launches = launches + 1
					if launches > 1 then return end
					wait_until_launched()
					vim.api.nvim_create_autocmd(cause == "delete" and "BufEnter" or "BufWipeout", {
						buffer = cause == "delete" and other.terminal.bufnr or args.buf,
						once = true,
						callback = make_request,
					})
					if cause == "delete" then
						vim.api.nvim_buf_delete(args.buf, { force = true })
					else
						error("autocmd failed", 0)
					end
				end,
			})
			log, reasons = {}, {}
			vim.v.errmsg = ""
			local ok, err = pcall(act)
			if path ~= "focus" then
				assert(vim.wait(3000, function() return #seen.sent("restart_failed") > 0 end, 5), "no restart_failed: " .. vim.inspect(seen.events))
			end
			vim.wait(60)
			vim.api.nvim_del_autocmd(opened)
			item = seen.item

			local label = vim.inspect({ cause, request, log = log, events = seen.events, err = err, errmsg = vim.v.errmsg })
			local reason = cause == "delete" and "Terminal buffer deleted during startup" or "autocmd failed"
			if reporting then
				assert(ok and vim.v.errmsg == "", label)
			else
				assert((ok and vim.v.errmsg or err):find(reason, 1, true), label)
			end
			vim.v.errmsg = ""
			assert(vim.deep_equal(logged_failures(), reporting and { "on_failure nil" } or {}), label)
			assert(#seen.sent("status", "failure") == (reporting and 1 or 0), label)
			assert(launches == 1 and not item.term.terminal.bufnr, label)
			local killed = request ~= "focus"
			if path == "focus" then
				local detaches = seen.sent("detach")
				assert(#detaches == (killed and 1 or 0), label)
				assert(not killed or (detaches[1].dismissed == true) == (request == "kill"), label)
				assert(is_listed(item) == not killed, label)
			else
				local failed = seen.sent("restart_failed")
				assert(#failed == 1 and (failed[1].dismissed == true) == (request == "kill"), label)
			end
			assert(killed or result == false, label)

			assert(item.term:focus())
			vim.wait(40)
			assert(is_running(item) and is_listed(item), label)
			log = {}
			item.term:kill()
			wait_for("detach")
			vim.wait(20)
		end

		for _, request in ipairs({ "kill", "retire", "focus" }) do
			check(request)
		end
	]==], { path, reporting, cause })
end

T["ending a term"]["an autocmd that runs when a terminal is first shown"] =
	MiniTest.new_set({ parametrize = { { "kill" }, { "kill wait" }, { "delete" }, { "raise" } } })
T["ending a term"]["an autocmd that runs when a terminal is first shown"]["ends its term once"] = function(actions)
	child.lua(start_paths .. [==[
		local actions = select(3, ...)
		local other = require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)
		other:focus()
		local act = prepare(launch_cat)
		local launches = 0
		vim.api.nvim_create_autocmd("TermOpen", {
			callback = function()
				launches = launches + 1
				wait_until_launched()
			end,
		})
		local seen = observe()
		vim.api.nvim_create_autocmd("BufEnter", {
			once = true,
			callback = function(args)
				for action in vim.gsplit(actions, " ") do
					if action == "kill" then
						seen.item.term:kill()
					elseif action == "delete" then
						vim.api.nvim_buf_delete(args.buf, { force = true })
					elseif action == "raise" then
						error("autocmd failed", 0)
					else
						vim.wait(40)
					end
				end
			end,
		})
		act()
		vim.wait(60)
		local label = vim.inspect({ log, reasons, seen.events })
		local term = seen.item.term
		local reason = ({ delete = "Terminal buffer deleted during startup", raise = "autocmd failed" })[actions]
		assert(vim.deep_equal(logged_failures(), { reason and "on_failure nil" or "on_failure 0" }), label)
		assert(#seen.sent("detach") == (reason and 0 or 1) and not term.terminal.bufnr, label)
		assert(#seen.sent("status", "failure") == (reason and 1 or 0) and launches == (reason and 0 or 1), label)
		if reason then
			assert(#reasons == 1 and vim.endswith(reasons[1], reason) and not term.terminal.job_id, label)
			assert(require("neoplane.terms.host").current() == other.terminal, label)
		end

		log = {}
		assert(term:focus())
		vim.wait(40)
		assert(is_running(seen.item) and is_listed(seen.item) and logged("create") == 1, vim.inspect(log))
		term:kill()
		wait_for("detach")
	]==], { "focus", true, actions })
end

T["ending a term"]["a restart that cannot start is still notified after its buffer was closed"] = function()
	child.lua([==[
		local item = start()
		close(item)
		vim.fn.delete(dir, "rf")
		log = {}
		item.term:restart()
		wait_for("on_failure nil")
		expect(log, { "status idle", "status failure ended", "on_status failure", "on_failure nil" })
		expect(item.status, "failure")
	]==])
end

T["ending a term"]["a first start whose failure status kills then raises reports once"] = function()
	child.lua([==[
		local first_dir = vim.fn.tempname()
		vim.fn.mkdir(first_dir, "p")
		local failures = {}
		package.loaded["neoplane.git"].ensure_worktree = function(_, callback)
			vim.fn.delete(first_dir, "rf")
			callback(true)
		end
		on_status = function(item)
			if item.status == "failure" then
				on_status = nil
				item.term:kill()
				error("callback failed")
			end
		end
		terms.focus({ key = "first", cmd = "cat", cmd_expanded = true, cwd = first_dir,
			on_failure = function(code, reason) table.insert(failures, { code = code, reason = reason }) end })
		vim.wait(100)
		assert(#failures == 1 and failures[1].code == nil and failures[1].reason:find("callback failed", 1, true))
		last.term:kill()
		vim.wait(50)
		assert(#failures == 1)
	]==])
end

T["ending a term"]["a failed restart keeps its failure when the status callback kills then raises"] = function()
	child.lua([==[
		local failures = {}
		local item = start({ on_failure = function(code, reason)
			table.insert(failures, { code = code, reason = reason })
			table.insert(log, "on_failure")
		end })
		vim.fn.delete(dir, "rf")
		log = {}
		on_status = function(source)
			if source.status == "failure" then
				on_status = nil
				source.term:kill()
				error("callback failed")
			end
		end
		item.term:restart()
		vim.wait(300)
		assert(vim.v.errmsg:find("callback failed", 1, true))
		vim.v.errmsg = ""
		expect(log, { "status idle", "detach", "status failure ended", "on_status failure", "on_failure" })
		assert(#failures == 1 and failures[1].code == nil and failures[1].reason:find("expected valid directory", 1, true))
		item.term:kill()
		vim.wait(50)
		assert(#failures == 1)
		expect({ item.status, is_listed(item) }, { "failure", false })
	]==])
end

T["ending a term"]["a term that cannot start again ends as a failure once"] = MiniTest.new_set({
	parametrize = {
		{ "closed", "later" },
		{ "running", "later" },
		{ "exited", "later" },
		{ "running", "on_failure" },
		{ "exited", "on_failure" },
	},
})
T["ending a term"]["a term that cannot start again ends as a failure once"]["whenever its term is killed"] = function(
	job,
	kill_from
)
	child.lua(
		[==[
		local job, kill_from = ...
		local item = start({ cmd = exit_with })
		if job == "exited" then
			finish(item, 0)
			wait_for("on_success")
		elseif job == "closed" then
			close(item)
			wait_for("on_failure 129")
		end
		vim.fn.delete(dir, "rf")
		if kill_from == "on_failure" then
			on_failure = function() item.term:kill() end
		end
		if job == "closed" then item.term:focus() else item.term:restart() end
		wait_for("on_failure nil")
		vim.wait(50)
		log = {}
		item.term:kill()
		vim.wait(50)
		expect(log, {})
		expect({ item.status, is_listed(item) }, { "failure", false })

		item.term:restart()
		item.term:kill()
		vim.wait(50)
		expect(log, { "status idle", "on_status idle", "status failure ended", "on_status failure" })
	]==],
		{ job, kill_from }
	)
end

T["ending a term"]["a restart that raises because it cannot start reports no other end"] =
	MiniTest.new_set({ parametrize = { { "running" }, { "exited" } } })
T["ending a term"]["a restart that raises because it cannot start reports no other end"]["when its term is killed"] = function(
	job
)
	child.lua(
		[==[
		terms.start({ key = "job", cmd = exit_with, cmd_expanded = true, cwd = dir, hidden = true })
		vim.wait(20)
		local item = last
		if ... == "exited" then
			finish(item, 0)
			wait_for("on_status success")
		end
		vim.fn.delete(dir, "rf")
		log = {}
		item.term:restart()
		vim.wait(200)
		assert(vim.v.errmsg:find("expected valid directory", 1, true), vim.v.errmsg)
		vim.v.errmsg = ""
		local reported = vim.deepcopy(log)
		item.term:kill()
		vim.wait(100)
		expect(log, reported)
		expect({ item.status, is_listed(item) }, { "idle", false })
	]==],
		{ job }
	)
end

T["ending a term"]["a restart that matches no term starts the job of the one it adds once and shows it"] = function()
	child.lua([==[
		local query = { key = "job", cmd = "echo run >> runs; cat", cmd_expanded = true, cwd = dir }
		local function runs()
			local file = dir .. "/runs"
			return vim.fn.filereadable(file) == 1 and #vim.fn.readfile(file) or 0
		end
		terms.restart(query)
		assert(vim.wait(3000, function() return runs() > 0 end, 5), "The job did not start")
		vim.wait(100)
		local item = last
		expect({ runs(), is_running(item), item.term.terminal:is_open() }, { 1, true, true })
		expect(vim.api.nvim_get_current_buf(), item.term.terminal.bufnr)
		terms.restart(query)
		assert(vim.wait(3000, function() return runs() > 1 end, 5), "The job did not restart")
		vim.wait(100)
		expect({ runs(), last == item, logged("create"), item.term.terminal:is_open() }, { 2, true, 2, true })
		item.term:kill()
		wait_for("detach")
	]==])
end

T["ending a term"]["a restart starts the term it adds after its command is resolved"] = function()
	child.lua([==[
		local resolve
		package.loaded["neoplane.templates.slow"] = function(_, done) resolve = done end
		require("neoplane.config").templates = { "slow" }
		terms.restart({ key = "job", cwd = dir })
		vim.wait(50)
		expect({ last == nil, log }, { true, {} })
		resolve({ { name = "job", cmd = "echo run >> runs; cat" } })
		assert(vim.wait(3000, function() return vim.fn.filereadable(dir .. "/runs") == 1 end, 5), "The job did not start")
		vim.wait(100)
		expect({ #vim.fn.readfile(dir .. "/runs"), is_running(last), last.term.terminal:is_open() }, { 1, true, true })
		last.term:kill()
		wait_for("detach")
	]==])
end

T["ending a term"]["a restart reports once that the term it adds cannot start"] = function()
	child.lua([==[
		local reasons = {}
		terms.restart({
			key = "job",
			cmd = "cat",
			cmd_expanded = true,
			cwd = dir .. "/missing",
			on_failure = function(code, reason)
				table.insert(reasons, { code = code, reason = reason })
			end,
		})
		vim.wait(100)
		assert(#reasons == 1 and reasons[1].code == nil, vim.inspect(reasons))
		assert(reasons[1].reason:find("expected valid directory", 1, true), reasons[1].reason)
		expect({ logged("status failure ended"), logged("on_status failure") }, { 1, 1 })
		expect({ last.term.terminal:has_buffer(), require("neoplane.terms.host").current() == nil }, { false, true })
		expect(#vim.api.nvim_list_wins(), 1)
	]==])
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
		assert(not active.has("/task") and active.auto_step_count() == 0)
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

T["browse"] = MiniTest.new_set()

for _, scenario in ipairs({ "no terminals", "no URLs", "detection disabled" }) do
	T["browse"]["notifies when there are no URLs: " .. scenario] = function()
		child.lua("scenario = " .. vim.inspect(scenario))
		child.lua([[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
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
		]])
		assert.same({ notices = { { "No terminal URLs found", vim.log.levels.INFO } }, selections = 0 }, child.lua_get("result"))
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
