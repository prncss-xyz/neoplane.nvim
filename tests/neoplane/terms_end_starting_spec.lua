local setup = dofile("tests/neoplane/terms_end_setup.lua")
local child, T = setup.child, setup.T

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
			local first = path == "focus"
			assert(logged("create") == (first and 1 or 0), label)
			assert(#vim.api.nvim_list_wins() == windows - (visible and 1 or 0), label)
			if path == "hidden" or path == "deferred focus" then
				if path == "deferred focus" then
					assert(item and not is_listed(item) and logged("detach") == 1, label)
					assert(logged("status failure ended") == (reporting and 1 or 0), label)
				else
					assert(item == nil, label)
					expect(log, reporting and { "on_failure nil" } or {})
				end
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

return T
