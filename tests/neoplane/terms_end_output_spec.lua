local setup = dofile("tests/neoplane/terms_end_setup.lua")
local child, T = setup.child, setup.T

local function wait_for_mode(mode)
	assert(
		vim.wait(1000, function()
			return child.lua_get("vim.api.nvim_get_mode().mode") == mode
		end, 20),
		"Timed out waiting for mode " .. mode
	)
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

return T
