local setup = dofile("tests/neoplane/terms_end_setup.lua")
local child, T = setup.child, setup.T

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

return T
