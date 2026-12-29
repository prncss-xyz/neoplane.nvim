local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

local dismissals = {}
for _, mode in ipairs({ "project", "scope", "max" }) do
	for _, policy in ipairs({ "close", "keep", "keep_on_error", "restart" }) do
		table.insert(dismissals, { mode, policy })
	end
end

T["closing the buffer of a running automatic term dismisses its task for the session"] =
	MiniTest.new_set({ parametrize = dismissals })

T["closing the buffer of a running automatic term dismisses its task for the session"]["test"] = function(mode, policy)
	child.lua(
		[[
		local mode, policy = ...
		config.steps[1].command.exit_policy = policy
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode(mode)
		expect_running("alpha/one/a/task.md")
		vim.v.errmsg = ""
		vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
		expect_running("alpha/one/b/task.md")
		assert(not is_active("alpha/one/a/task.md"))
		set_status("alpha/one/a/task.md", "review")
		refresh()
		set_status("alpha/one/a/task.md", "ready")
		select_mode("off")
		select_mode(mode)
		finish("alpha/one/b/task.md")
		expect_running()
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(auto.mode() == mode and #auto.upcoming() == 0, vim.inspect(auto.upcoming()))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]],
		{ mode, policy }
	)
end

each(
	"ending a running automatic term dismisses its task",
	{ "bwipeout", "bunload", "noautocmd bwipeout", "kill_in_dir", "off" },
	function(action)
		child.lua(
			[[
		local action = ...
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		vim.v.errmsg = ""
		if action == "kill_in_dir" then
			terms.kill_in_dir(checkout("alpha"))
		elseif action == "off" then
			select_mode("off")
			vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
			expect_running()
			select_mode("scope")
		else
			vim.cmd(action .. "! " .. term_buffers()[1].bufnr)
		end
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		assert(auto.is_enabled() and vim.v.errmsg == "", vim.v.errmsg)
		assert(#notifications == 0, vim.inspect(notifications))
	]],
			{ action }
		)
	end
)

local reconsidered = {}
for _, mode in ipairs({ "project", "scope", "max" }) do
	for _, action in ipairs({ "kill", "bdelete" }) do
		table.insert(reconsidered, { mode, action })
	end
end

T["a task whose term reports killed before it detaches is not selected in between"] =
	MiniTest.new_set({ parametrize = reconsidered })

T["a task whose term reports killed before it detaches is not selected in between"]["test"] = function(mode, action)
	child.lua(
		[[
		local mode, action = ...
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode(mode)
		expect_running("alpha/one/a/task.md")
		local reported = {}
		local track = auto.track
		replace("neoplane.terms.artifacts.auto", "track", function(event, item)
			track(event, item)
			if vim.fs.relpath(artifacts, item.task_path) == "alpha/one/a/task.md" and (event.ended or event.type == "detach") then
				table.insert(reported, { event.type, item.status, event.dismissed == true })
				tasks.refresh(function() end)
				select_mode(mode)
			end
		end)
		tasks.refresh(function() end)
		if action == "kill" then
			terms.kill_in_dir(checkout("alpha"))
		else
			vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
		end
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		local expected = { { "status", "killed", false }, { "detach", "killed", true } }
		assert(vim.deep_equal(reported, expected), vim.inspect(reported))
	]],
		{ mode, action }
	)
end

each("a kill keeps its dismissal whatever kill follows it", { "user", "merge" }, function(second)
	child.lua(
		[[
		local merging = ... == "merge"
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		local killed = false
		config.on_status = function()
			if not killed then
				killed = true
				terms.kill_in_dir(checkout("alpha"))
				terms.kill_in_dir(checkout("alpha"), merging)
			end
		end
		answer("alpha/one/a/task.md", 1)
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]],
		{ second }
	)
end)

each("a restart that loses to a kill keeps its dismissal", { "open", "closed" }, function(buffer)
	child.lua(
		[[
		local buffer = ...
		middleware("report", function(item)
			if item.auto_launch then
				item.on_failure = function()
					terms.restart({ cwd = checkout("alpha") })
					if buffer == "closed" then
						kill("alpha/one/a/task.md")
					end
				end
			end
			return item
		end)
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]],
		{ buffer }
	)
end)

each("a restart after a kill starts the term again and dismisses nothing", { "open", "closed" }, function(buffer)
	child.lua(
		[[
		local buffer = ...
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local channel = vim.bo[term_buffers()[1].bufnr].channel
		local killed = false
		config.on_status = function()
			if not killed then
				killed = true
				terms.kill_in_dir(checkout("alpha"))
				terms.restart({ cwd = checkout("alpha") })
				if buffer == "closed" then
					kill("alpha/one/a/task.md")
				end
			end
		end
		answer("alpha/one/a/task.md", 1)
		assert(vim.wait(2000, function()
			local term = term_buffers()[1]
			return term and vim.bo[term.bufnr].channel ~= channel
		end), "The term did not start again")
		expect_running("alpha/one/a/task.md")
		assert(#auto.upcoming() == 1, "The task was dismissed")
		expect_launched("alpha/one/a/task.md")
	]],
		{ buffer }
	)
end)

each("a restart after a kill that cannot start keeps the dismissal", { "open", "closed" }, function(buffer)
	child.lua(
		[[
		local buffer = ...
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local killed = false
		config.on_status = function(item)
			if not killed then
				killed = true
				item.term:kill()
				item.term:restart()
				if buffer == "closed" then
					kill("alpha/one/a/task.md")
				end
				item.term.terminal.dir = vim.fs.joinpath(root, "missing")
			end
		end
		answer("alpha/one/a/task.md", 1)
		assert(vim.wait(3000, function() return vim.v.errmsg:find("expected valid directory", 1, true) ~= nil end), vim.v.errmsg)
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]],
		{ buffer }
	)
end)

T["a kill that replaces a restart whose buffer closed keeps the dismissal of an earlier kill"] = function()
	child.lua([[
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local killed = false
		config.on_status = function(item)
			if not killed then
				killed = true
				item.term:kill()
				item.term:restart()
				kill("alpha/one/a/task.md")
				item.term:kill()
			end
		end
		answer("alpha/one/a/task.md", 1)
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]])
end

each(
	"closing while a requested restart replaces the job dismisses nothing, nor does the end of the new job",
	{ "stopping", "stopped" },
	function(stage)
		child.lua(
			[[
			local stage = ...
			add("alpha/one/a/task.md")
			select_mode("scope")
			expect_running("alpha/one/a/task.md")
			select_mode("off")
			local bufnr = term_buffers()[1].bufnr
			local function close_replacement_on_exit(event)
				if vim.v.event.status >= 0 and event.buf ~= bufnr then
					vim.api.nvim_buf_delete(event.buf, { force = true })
				end
			end
			vim.api.nvim_create_autocmd("TermClose", { callback = close_replacement_on_exit })
			terms.restart({ cwd = checkout("alpha") })
			if stage == "stopped" then
				assert(vim.fn.jobwait({ vim.bo[bufnr].channel }, 3000)[1] ~= -1)
			end
			vim.cmd("bdelete! " .. bufnr)
			expect_running("alpha/one/a/task.md")
			assert(#auto.upcoming() == 1, "The task was dismissed by the close")
			answer("alpha/one/a/task.md", 0)
			assert(vim.wait(3000, function() return #term_buffers() == 0 and not is_active("alpha/one/a/task.md") end, 10))
			assert(#auto.upcoming() == 1, "The task was dismissed by the end of the restarted job")
	]],
			{ stage }
		)
	end
)

local closing_restarts = {}
for _, outcome in ipairs({ "restarted", "broken", "killed" }) do
	for _, requested in ipairs({
		"at detach",
		"at exit",
		"from TermClose",
		"from an event nested in TermClose",
		"without TermClose",
		"after a retirement",
		"after a merge",
	}) do
		table.insert(closing_restarts, { outcome, requested })
	end
end

T["a restart requested while the buffer closes dismisses only when no job follows"] =
	MiniTest.new_set({ parametrize = closing_restarts })

T["a restart requested while the buffer closes dismisses only when no job follows"]["test"] = function(
	outcome,
	requested
)
	child.lua(
		[[
		local outcome, requested = ...
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=working\\033\\\\'; read -r code; exit $code # {source}",
			exit_policy = "close",
			osc_status = true,
		}
		local item
		middleware("capture", function(definition)
			item = item or definition
			return definition
		end)
		local restarted = false
		local restart
		if requested == "without TermClose" then
			vim.api.nvim_create_autocmd("TermOpen", {
				once = true,
				callback = function(event)
					vim.api.nvim_buf_attach(event.buf, false, { on_detach = function() restart() end })
				end,
			})
		elseif requested == "from an event nested in TermClose" then
			vim.api.nvim_create_autocmd("User", { pattern = "Restart", callback = function() restart() end })
			vim.api.nvim_create_autocmd("TermClose", {
				once = true,
				callback = function() vim.api.nvim_exec_autocmds("User", { pattern = "Restart" }) end,
			})
		end
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		assert(vim.wait(3000, terms.has_working), "The agent did not report working")
		local channel = item.term.terminal.job_id
		local function wait_for_exit()
			assert(vim.wait(3000, function() return item.term.jobs[channel] == false end, 5), "The job did not exit")
		end
		function restart()
			restarted = true
			item.term:restart()
			if outcome == "broken" then
				item.term.terminal.dir = vim.fs.joinpath(root, "missing")
			elseif outcome == "killed" then
				wait_for_exit()
			end
		end
		if requested == "at detach" or requested == "at exit" then
			config.on_working_change = function()
				config.on_working_change = nil
				restart()
			end
		end
		local waits = requested == "at exit" or vim.startswith(requested, "after")
		if waits or requested == "from TermClose" then
			vim.api.nvim_create_autocmd("TermClose", {
				once = true,
				callback = function()
					if waits then
						wait_for_exit()
					end
					if requested ~= "at exit" then
						restart()
					end
				end,
			})
		end
		if requested == "after a retirement" or requested == "after a merge" then
			item.term:kill(requested == "after a retirement", requested == "after a merge")
		end
		if requested == "without TermClose" then
			vim.cmd("noautocmd bwipeout! " .. item.term.terminal.bufnr)
		else
			kill("alpha/one/a/task.md")
		end
		assert(restarted, "The restart was not requested")
		if outcome == "killed" then
			item.term:kill()
		end
		if outcome == "restarted" then
			expect_running("alpha/one/a/task.md")
			assert(item.term.terminal.job_id ~= channel, "The job did not restart")
			assert(#auto.upcoming() == 2, "The task was dismissed")
			expect_launched("alpha/one/a/task.md")
		else
			expect_running("beta/one/b/task.md")
			expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		end
	]],
		{ outcome, requested }
	)
end

each(
	"a restart that cannot start dismisses nothing when the user did not close the running term first",
	{ "restarted before the closing", "ended by itself", "ended by itself, then closed" },
	function(case)
		child.lua(
			[[
			local case = ...
			local item
			middleware("capture", function(definition)
				item = definition
				return definition
			end)
			add("alpha/one/a/task.md")
			select_mode("scope")
			expect_running("alpha/one/a/task.md")
			select_mode("off")
			local channel = item.term.terminal.job_id
			local function restart()
				item.term:restart()
				item.term.terminal.dir = vim.fs.joinpath(root, "missing")
			end
			vim.api.nvim_create_autocmd("TermClose", {
				once = true,
				callback = function()
					if case == "restarted before the closing" then
						assert(vim.wait(3000, function() return item.term.jobs[channel] == false end, 5), "The job did not exit")
						return
					end
					restart()
					if case == "ended by itself, then closed" then
						kill("alpha/one/a/task.md")
					end
				end,
			})
			if case == "restarted before the closing" then
				restart()
				kill("alpha/one/a/task.md")
			else
				answer("alpha/one/a/task.md", 1)
			end
			assert(vim.wait(3000, function() return not is_active("alpha/one/a/task.md") end, 5), "The restart did not fail")
			assert(vim.v.errmsg:find("expected valid directory", 1, true), vim.v.errmsg)
			assert(#auto.upcoming() == 1, "The task was dismissed")
	]],
			{ case }
		)
	end
)

each("only a user removing a worktree dismisses the task of a term in it", { "merge", "removal" }, function(action)
	child.lua(
		[[
		local action = ...
		init("alpha")
		config.steps[1].fork = "fork"
		merge_exit_code = 1
		local failures = 0
		middleware("report", function(item)
			if item.auto_launch then
				item.on_failure = function() failures = failures + 1 end
			end
			return item
		end)
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local worktree = worktree("alpha/one/a/task.md")
		if action == "merge" then
			write("alpha/one/a/mergeable.txt", { git(worktree, "rev-parse", "HEAD") })
			refresh()
			assert(vim.wait(3000, function()
				return #notifications == 1 and notifications[1].message:find("Test merge failed with code 1", 1, true) ~= nil
			end, 10), vim.inspect(notifications))
			expect_running()
			delete("alpha/one/a/mergeable.txt")
			refresh()
			expect_running("alpha/one/a/task.md")
			expect_launched("alpha/one/a/task.md", "alpha/one/a/task.md")
		else
			local removed = false
			vim.v.errmsg = ""
			require("neoplane.git").remove_worktree(worktree, function() removed = true end)
			assert(vim.wait(3000, function() return removed end, 10), vim.inspect(notifications))
			expect_running()
			expect_launched("alpha/one/a/task.md")
			assert(vim.v.errmsg == "", vim.v.errmsg)
			assert(#notifications == 0, vim.inspect(notifications))
		end
		assert(auto.is_enabled() and failures == 1, failures)
	]],
		{ action }
	)
end)

each("ending a term that waits for its automatic restart dismisses its task", { "closed", "killed" }, function(action)
	child.lua(
		[[
		local action = ...
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local ended = false
		config.on_status = function()
			if ended then
				return
			end
			ended = true
			if action == "killed" then
				terms.kill_in_dir(checkout("alpha"))
			else
				vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
			end
		end
		answer("alpha/one/a/task.md", 1)
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]],
		{ action }
	)
end)

each("a buffer closed once its job ended by itself dismisses nothing", { "TermClose", "on_status" }, function(event)
	child.lua(
		[[
		local event = ...
		config.steps[1].command.exit_policy = "keep"
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local bufnr = term_buffers()[1].bufnr
		local closed = false
		local function close()
			if not closed then
				closed = true
				vim.api.nvim_buf_delete(bufnr, { force = true })
			end
		end
		if event == "TermClose" then
			vim.api.nvim_create_autocmd("TermClose", { callback = close })
		else
			config.on_status = close
		end
		answer("alpha/one/a/task.md", 0)
		assert(vim.wait(3000, function() return #launched == 2 end, 10), vim.inspect(launched))
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/a/task.md")
	]],
		{ event }
	)
end)

T["a requested restart of an automatic term dismisses nothing"] = function()
	child.lua([[
		config.steps[1].command.exit_policy = "restart"
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local channel = vim.bo[term_buffers()[1].bufnr].channel
		terms.restart({ cwd = checkout("alpha") })
		assert(vim.wait(2000, function()
			local term = term_buffers()[1]
			return term and vim.bo[term.bufnr].channel ~= channel
		end), "The job did not restart")
		expect_running("alpha/one/a/task.md")
		answer("alpha/one/a/task.md", 0)
		assert(vim.wait(3000, function() return #launched == 2 end, 10), vim.inspect(launched))
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/a/task.md")
	]])
end

T["a dismissed task can be started manually, but neither auto mode nor trigger_next picks it"] = function()
	child.lua([[
		add("alpha/one/a/task.md")
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		vim.cmd.wincmd("p")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
		expect_running()
		assert(vim.wait(1000, function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(panel, 0, -1, false), "No upcoming auto steps")
		end), vim.inspect(vim.api.nvim_buf_get_lines(panel, 0, -1, false)))
		assert(auto.auto_status() == "waiting for new tasks", auto.auto_status())
		assert(auto.trigger_next() == nil and notifications[1].message == "No auto task", vim.inspect(notifications))
		start_manually("alpha/one/a/task.md")
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md")
	]])
end

T["a cancelled pending automatic term releases its claim and stays dismissed while another starts"] = function()
	child.lua([[
		local active = require("neoplane.terms.artifacts.active")
		local first = "alpha/one/a/task.md"
		local second = "beta/one/b/task.md"
		local callbacks = {}
		local function pending(relative)
			return terms.panel_history.filter(function(item) return item.task_path == artifacts .. "/" .. relative end)[1]
		end
		middleware("defer", function(item, continue)
			callbacks[vim.fs.relpath(artifacts, item.task_path)] = function()
				continue({ key = item.key, cmd = item.cmd, cmd_expanded = true, cwd = item.cwd, exit_policy = item.exit_policy })
			end
		end)
		add(first, second)
		select_mode("max")
		assert(vim.wait(3000, function() return callbacks[first] ~= nil end))
		assert(active.occupancy().count == 1 and pending(first) and not callbacks[second])
		terms.kill_in_dir(pending(first).cwd)
		callbacks[first]()
		assert(auto.mode() == "max" and not pending(first) and not active.has(artifacts .. "/" .. first))
		assert(vim.wait(3000, function() return callbacks[second] ~= nil end))
		local item = pending(second)
		assert(item and active.occupancy().count == 1 and #running() == 0)
		callbacks[second]()
		expect_running(second)
		expect_launched(first, second)
		assert(pending(second) == item and active.occupancy().count == 1 and active.is_busy(item.task_path))
		assert(auto.mode() == "max" and #notifications == 0, vim.inspect(notifications))
		write("beta/one/b/plan.md")
		answer(second, 0)
		expect_running()
		expect_launched(first, second)
	]])
end

return T
