local setup = dofile("tests/neoplane/terms_end_setup.lua")
local child, T = setup.child, setup.T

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

return T
