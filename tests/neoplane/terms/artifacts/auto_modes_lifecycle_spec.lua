local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

T["a term keeps its task active while its job lives, whatever the agent reports, and through restarts"] = function()
	child.lua([[
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=error\\033\\\\'; read -r code; exit $code # {source}",
			osc_status = true,
			exit_policy = "restart",
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local function channel()
			local term = term_buffers()[1]
			return term and vim.bo[term.bufnr].channel
		end
		for _, restart in ipairs({
			function() answer("alpha/one/a/task.md", 1) end,
			function() terms.restart({ cwd = checkout("alpha") }) end,
		}) do
			local previous = channel()
			restart()
			assert(vim.wait(2000, function() return channel() and channel() ~= previous end), "The job did not restart")
			expect_running("alpha/one/a/task.md")
			expect_launched("alpha/one/a/task.md")
			assert(#term_buffers() == 1)
		end
		set_status("alpha/one/a/task.md", "review")
		select_stalled_term("kill")
		expect_running("alpha/one/b/task.md")
	]])
end

T["a deferred start keeps its task active across mode changes and timeouts, and the stalled term policy ends a paused one once it starts"] = function()
	child.lua([[
		local timeouts = {}
		local defer_fn = vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then
				return defer_fn(callback, delay)
			end
			table.insert(timeouts, callback)
		end
		local git = require("neoplane.git")
		local ensure_project = git.ensure_project
		local resume
		git.ensure_project = function(project, callback)
			resume = function() ensure_project(project, callback) end
		end
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		assert(
			vim.wait(3000, function() return resume ~= nil end, 10),
			vim.inspect({ launched = launched, mode = auto.mode(), notifications = notifications })
		)
		expect_launched("alpha/one/a/task.md")
		for _, mode in ipairs({ "off", "merge", "project", "max" }) do
			select_mode(mode)
			for _, timeout in ipairs(timeouts) do timeout() end
			expect_running()
			expect_launched("alpha/one/a/task.md")
		end
		set_status("alpha/one/a/task.md", "review")
		refresh()
		expect_launched("alpha/one/a/task.md")
		select_stalled_term("kill")
		git.ensure_project = ensure_project
		resume()
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		assert(#notifications == 0, vim.inspect(notifications))
	]])
end

T["a step without a terminal keeps its task active until the timeout"] = function()
	child.lua([[
		local timeouts = {}
		local defer_fn = vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then
				return defer_fn(callback, delay)
			end
			table.insert(timeouts, callback)
		end
		config.steps[1].command = nil
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("max")
		assert(vim.wait(1000, function() return #launched == 1 end))
		refresh()
		vim.wait(60)
		expect_launched("alpha/one/a/task.md")
		assert(#succeeded == 1 and #timeouts == 1 and auto.mode() == "max", vim.inspect({ succeeded, #timeouts }))
		write("alpha/one/a/plan.md")
		refresh()
		expect_launched("alpha/one/a/task.md")
		timeouts[1]()
		assert(vim.wait(1000, function() return #launched == 2 end))
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]])
end

each("a failed launch turns auto mode off and frees its place", { "raised", "deferred" }, function(kind)
	child.lua(
		[[
		local kind = ...
		add("alpha/one/a/task.md")
		local git = require("neoplane.git")
		local ensure_worktree = git.ensure_worktree
		git.ensure_worktree = function(_, callback)
			if kind == "raised" then
				error("boom")
			end
			vim.schedule(function() callback(false) end)
		end
		select_stalled_term("kill")
		select_mode("scope")
		assert(vim.wait(1000, function() return not auto.is_enabled() end), "Auto mode stayed on")
		assert(auto.stalled_term() == "kill")
		vim.wait(200)
		expect_launched("alpha/one/a/task.md")
		assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
		assert(notifications[1].message:find(kind == "raised" and "Auto mode stopped: .*boom" or "Auto mode stopped: step plan of .*: no worktree at "), notifications[1].message)
		assert(auto.auto_status() == nil)
		git.ensure_worktree = ensure_worktree
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
	]],
		{ kind }
	)
end)

T["an automatic restart that cannot start keeps its place until its term is closed, which dismisses nothing"] = function()
	child.lua([[
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "done")
		refresh()
		assert(vim.fn.delete(checkout("alpha"), "rf") == 0)
		vim.v.errmsg = ""
		answer("alpha/one/a/task.md", 1)
		assert(vim.wait(3000, function() return vim.v.errmsg:find("expected valid directory", 1, true) ~= nil end), vim.v.errmsg)
		expect_running()
		assert(auto.is_enabled() and is_active("alpha/one/a/task.md") and not is_busy("alpha/one/a/task.md"))
		local closed = 0
		for _, term in ipairs(term_buffers()) do
			if term.path == "alpha/one/a/task.md" then
				vim.api.nvim_buf_delete(term.bufnr, { force = true })
				closed = closed + 1
			end
		end
		assert(closed == 1, "The buffer of the ended term is gone")
		expect_running("beta/one/b/task.md")
		assert(vim.fn.mkdir(checkout("alpha"), "p") == 1)
		set_status("alpha/one/a/task.md", "ready")
		refresh()
		assert(#auto.upcoming() == 2, "The task was dismissed by closing its ended term")
	]])
end

T["an automatic launch whose job cannot start reports why, calls on_failure and frees its place"] = function()
	child.lua([[
		local failures, broken = {}, true
		middleware("report", function(item)
			item.on_failure = function(code, reason) table.insert(failures, { code = code, reason = reason }) end
			item.cwd = broken and vim.fs.joinpath(root, "missing") or item.cwd
			return item
		end)
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_stopped("expected valid directory")
		assert(#notifications == 1, vim.inspect(notifications))
		assert(#failures == 1 and failures[1].code == nil, vim.inspect(failures))
		assert(failures[1].reason:find("expected valid directory", 1, true), failures[1].reason)
		assert(#term_buffers() == 0 and not is_active("alpha/one/a/task.md") and auto.auto_status() == nil)
		broken = false
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local reused = false
		terms.read(2, { len = 1 }, function() reused = true end)
		assert(reused, "The instance number leaked")
	]])
end

each("a manual term stays active while its job lives", { "error", "restart" }, function(kind)
	child.lua(
		[[
		local report = ... == "error" and "printf '\\033]7501;state=error\\033\\\\'; " or ""
		config.steps[1].command = {
			cmd = report .. "read -r code; exit $code # {source}",
			osc_status = true,
			exit_policy = "restart",
		}
		add("alpha/one/a/task.md")
		start_manually("alpha/one/a/task.md")
		expect_running("alpha/one/a/task.md")
		if ... == "restart" then
			local channel = vim.bo[term_buffers()[1].bufnr].channel
			answer("alpha/one/a/task.md", 1)
			assert(vim.wait(2000, function() return vim.bo[term_buffers()[1].bufnr].channel ~= channel end))
		end
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		expect_launched()
		finish("alpha/one/a/task.md")
		expect_running()
		assert(is_active("alpha/one/a/task.md") and not is_busy("alpha/one/a/task.md"))
	]],
		{ kind }
	)
end)

T["closing from on_status before the automatic restart runs releases the task"] = function()
	child.lua([[
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md")
		start_manually("alpha/one/a/task.md")
		expect_running("alpha/one/a/task.md")
		local closed = false
		config.on_status = function()
			if not closed then
				closed = true
				vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
			end
		end
		answer("alpha/one/a/task.md", 1)
		assert(vim.wait(2000, function() return closed end), "The job did not fail")
		expect_running()
		assert(#term_buffers() == 0 and not is_active("alpha/one/a/task.md"))
	]])
end

each("closing from on_working_change keeps the working count", { "working", "idle", "restart" }, function(kind)
	child.lua(
		[[
		local kind = ...
		local Term = require("neoplane.terms.create_term")
		local new, instance = Term.new, nil
		Term.new = function(...)
			instance = new(...)
			return instance
		end
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=working\\033\\\\'; read -r code; printf '\\033]7501;state=idle\\033\\\\'; cat # {source}",
			osc_status = true,
		}
		local observed
		config.on_working_change = function(working)
			if working == (kind ~= "idle") and observed == nil then
				vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
				observed = terms.has_working()
				if kind == "restart" then
					instance:restart()
				end
			end
		end
		add("alpha/one/a/task.md")
		vim.v.errmsg = ""
		start_manually("alpha/one/a/task.md")
		if kind == "idle" then
			assert(vim.wait(1000, terms.has_working), "The agent did not report working")
			answer("alpha/one/a/task.md", 1)
		end
		local restarted = kind == "restart"
		assert(
			vim.wait(2000, function()
				return observed ~= nil and #term_buffers() == (restarted and 1 or 0) and terms.has_working() == restarted
			end),
			vim.inspect({ observed, terms.has_working(), vim.v.errmsg })
		)
		vim.wait(100)
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(observed == false and terms.has_working() == restarted)
		assert(is_active("alpha/one/a/task.md") == restarted)
	]],
		{ kind }
	)
end)

local broken_starts = {
	project = [[
		replace("neoplane.git", "ensure_project", function(project, callback)
			vim.schedule(function() callback(checkout(project)) end)
		end)
		replace("neoplane.git", "ensure_worktree", function() error("boom") end)
		reason = "boom"
	]],
	["recorded step"] = [[
		replace("neoplane.git", "ensure_worktree", function(_, callback)
			vim.schedule(function() callback(true) end)
		end)
		replace("neoplane.helpers.frontmatter", "update", function() error("boom") end)
		reason = "boom"
	]],
	worktree = [[
		vim.fn.system({ "git", "init", "-q", "-b", "main", checkout("alpha") })
		vim.fn.system({ "git", "-C", checkout("alpha"), "-c", "user.name=x", "-c", "user.email=x@x", "commit", "-q", "--allow-empty", "-m", "x" })
		config.agents = { { name = "claude" } }
		config.middlewares = { "agents" }
		config.steps[1].fork = "fork"
		config.steps[1].command = { tag = "agent", agent = "typo", prompt = "x" }
		reason = "Unknown agent: typo"
	]],
	job = [[
		middleware("vanish", function(item, continue)
			vim.schedule(function()
				vim.fn.delete(checkout("alpha"), "rf")
				continue(item)
			end)
		end)
		reason = "valid directory"
	]],
	middleware = [[
		middleware("slow", function(item, continue)
			vim.schedule(function() continue(item) end)
		end)
		middleware("broken", function() error("boom") end)
		reason = "boom"
	]],
}
local repair = [[
	for _, restore in ipairs(replaced) do restore() end
	config.templates, config.middlewares = {}, {}
	vim.fn.mkdir(checkout("alpha"), "p")
	config.steps[1].fork = nil
	config.steps[1].command = { cmd = "read -r code; exit $code # {source}" }
]]

each("an error raised in a deferred start ends it and turns auto mode off", vim.tbl_keys(broken_starts), function(kind)
	child.lua([[add("alpha/one/a/task.md")]])
	child.lua(broken_starts[kind])
	child.lua([[
		vim.v.errmsg = ""
		select_mode("scope")
		expect_stopped(reason)
		assert(#notifications == 1 and vim.v.errmsg == "", vim.inspect({ notifications, vim.v.errmsg }))
		assert(not is_active("alpha/one/a/task.md"))
	]])
	child.lua(repair)
	child.lua([[
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local reused = false
		terms.read(2, { len = 1 }, function() reused = true end)
		assert(reused, "The failed start kept its instance number")
	]])
end)

each(
	"an error raised in a deferred start outside auto mode is raised once and releases its item",
	{ "manual", "confirmed", "presence", "off" },
	function(kind)
		child.lua(
			[[
		kind = ...
		add("alpha/one/a/task.md")
		if kind == "confirmed" then
			config.steps[1].command.confirm = true
			vim.ui.input = function(_, callback)
				resume = function() callback("y") end
			end
		else
			middleware("slow", function(item, continue)
				resume = function() continue(item) end
			end)
		end
		middleware("broken", function() error("boom") end)
		if kind == "manual" or kind == "confirmed" then
			start_manually("alpha/one/a/task.md")
		elseif kind == "presence" then
			config.steps[1].auto = { "task.md" }
			auto.check(tasks.get())
		else
			select_mode("scope")
			assert(vim.wait(1000, function() return resume ~= nil end))
			select_mode("off")
		end
		assert(is_active("alpha/one/a/task.md") == (kind ~= "confirmed"))
		local ok, err = pcall(resume)
		assert(not ok and err:find("boom", 1, true), tostring(err))
		assert(#notifications == 0, vim.inspect(notifications))
		assert(not is_active("alpha/one/a/task.md"))
		assert(require("neoplane.terms.artifacts.active").auto_step_count() == 0)
	]],
			{ kind }
		)
		child.lua(repair)
		child.lua([[
		config.steps[1].auto = nil
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
	]])
	end
)

each(
	"a step without a terminal that cannot be prepared turns auto mode off",
	{ "missing worktree", "missing project", "worktree lost" },
	function(problem)
		child.lua(
			[[
		local problem = ...
		config.steps[1].fork = "fork"
		config.steps[1].command = nil
		if problem == "missing project" then
			replace("neoplane.git", "ensure_project", function(_, callback) callback(nil) end)
		elseif problem == "worktree lost" then
			local results = { true, false }
			replace("neoplane.git", "ensure_worktree", function(_, callback) callback(table.remove(results, 1)) end)
		end
		add("alpha/one/a/task.md")
		select_mode("scope")
		expect_stopped(problem == "missing project" and "no checkout of alpha" or "no worktree at ")
		assert(#launched == 1 and #succeeded == 0 and not is_active("alpha/one/a/task.md"))
	]],
			{ problem }
		)
	end
)

each("a start goes on when a template's program is not installed", { "mise", "make" }, function(template)
	child.lua(
		[[
		local template = ...
		add("alpha/one/a/task.md")
		vim.fn.writefile({}, vim.fs.joinpath(checkout("alpha"), template == "mise" and "mise.toml" or "Makefile"))
		local system = vim.system
		local missing = false
		vim.system = function(command, ...)
			if command[1] == template then
				missing = true
				command = { root .. "/not-installed" }
			end
			return system(command, ...)
		end
		config.templates = { template }
		vim.v.errmsg = ""
		terms.start({ key = "fallback", cwd = checkout("alpha"), hidden = true })
		assert(vim.wait(3000, function()
			return missing and #terms.panel_history.filter(function(item)
				return item.key == "fallback" and item.status == "idle"
			end) == 1
		end, 10), vim.v.errmsg)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]],
		{ template }
	)
end)

T["a project directory that cannot be created turns auto mode off"] = function()
	child.lua([[
		add("alpha/one/a/task.md")
		write("alpha/index.md", { "---", "remote: someone/alpha", "---" })
		refresh()
		vim.fn.delete(vim.fs.joinpath(projects, "alpha"), "rf")
		vim.fn.delete(projects, "d")
		vim.fn.writefile({}, projects)
		config.steps[1].fork = "fork"
		local system = vim.system
		vim.system = function(command, ...)
			return system(command[1] == "gh" and { "echo", "main" } or command, ...)
		end
		vim.v.errmsg = ""
		select_mode("scope")
		expect_stopped("no checkout of alpha")
		assert(vim.v.errmsg == "" and not is_active("alpha/one/a/task.md"), vim.v.errmsg)
	]])
end

T["a committed artifact start that cannot start its job relinquishes its claim and can be retried"] = function()
	child.lua([[
		local failures = {}
		local task = "alpha/one/a/task.md"
		middleware("vanish", function(item)
			item.on_failure = function(code, reason)
				assert(code == nil)
				table.insert(failures, reason)
			end
			vim.fn.delete(checkout("alpha"), "rf")
			return item
		end)
		add(task)
		start_manually(task, false)
		assert(#failures == 1 and failures[1]:find("valid directory", 1, true))
		assert(not is_active(task))
		assert(#terms.panel_history.filter(function(item) return item.task_path == artifacts .. "/" .. task end) == 0)
		vim.fn.mkdir(checkout("alpha"), "p")
		config.middlewares = {}
		start_manually(task, false)
		expect_running(task)
		assert(is_busy(task) and #failures == 1)
		local item = terms.panel_history.filter(function(candidate) return candidate.task_path == artifacts .. "/" .. task end)[1]
		assert(item and item.instance_count == 2)
	]])
end

T["a selected artifact launch does not wait for unrelated template discovery"] = function()
	child.lua([[
		add("alpha/one/a/task.md")
		config.templates = { "unrelated" }
		package.loaded["neoplane.templates.unrelated"] = function() error("unexpected command discovery") end
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		assert(auto.is_enabled())
	]])
end

T["a step without a terminal counts for its project while it keeps its task active"] = function()
	child.lua([[
		config.max_parallel_flows = 2
		config.steps[1].command = nil
		add("alpha/one/a/task.md", "alpha/two/b/task.md", "beta/one/c/task.md")
		select_mode("scope")
		assert(vim.wait(1000, function() return #launched == 2 end))
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md")
	]])
end

T["only retirement skips on_failure"] = function()
	child.lua([[
		local failures, statuses = {}, {}
		config.on_status = function(item) table.insert(statuses, item.status) end
		middleware("report", function(item)
			item.on_failure = function(code) table.insert(failures, code) end
			return item
		end)
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_stalled_term("kill")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "review")
		expect_running("alpha/one/b/task.md")
		assert(#failures == 0 and vim.deep_equal(statuses, { "killed" }), vim.inspect({ failures, statuses }))
		assert(auto.mode() == "scope" and #notifications == 0, vim.inspect(notifications))
		write("alpha/one/b/plan.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running()
		assert(#failures == 1 and vim.deep_equal(statuses, { "killed", "killed" }), vim.inspect({ failures, statuses }))
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(auto.mode() == "scope" and #notifications == 0, vim.inspect(notifications))
	]])
end

T["terms of every origin keep their task active, counted once, until they are removed, ended or not"] = function()
	child.lua([[
		config.max_parallel_flows = 4
		config.steps[1].command.exit_policy = "keep"
		config.task_commands = {
			{ name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } },
		}
		init("gamma")
		add(
			"alpha/one/manual/task.md", "alpha/two/x/task.md", "beta/one/presence/task.md", "beta/two/y/task.md",
			"gamma/one/merge/task.md", "gamma/two/z/task.md", "zeta/one/a/task.md", "zeta/two/b/task.md"
		)
		start_manually("alpha/one/manual/task.md", false)
		for _, task in ipairs({ "alpha/one/manual", "beta/one/presence" }) do
			write(task .. "/plan.md")
			write(task .. "/go.txt")
		end
		mergeable("gamma/one/merge/task.md")
		auto.start()
		select_mode("merge")
		refresh()
		expect_running("alpha/one/manual/task.md", "alpha/one/manual/task.md", "beta/one/presence/task.md")
		expect_merge("gamma/one/merge/task.md", "running")
		end_merge("gamma/one/merge/task.md", 1)
		expect_merge("gamma/one/merge/task.md", "skipped")
		assert(occupied() == 3, occupied())

		launched = {}
		select_mode("project")
		expect_running("alpha/one/manual/task.md", "alpha/one/manual/task.md", "beta/one/presence/task.md", "zeta/one/a/task.md")
		select_mode("max")
		answer("alpha/one/manual/task.md", 0)
		expect_running("beta/one/presence/task.md", "zeta/one/a/task.md")
		local terms_of_manual = vim.tbl_filter(function(term) return term.path == "alpha/one/manual/task.md" end, term_buffers())
		assert(#terms_of_manual == 2, vim.inspect(term_buffers()))
		local hidden = 0
		for _, term in ipairs(terms_of_manual) do
			for _, win in ipairs(vim.fn.win_findbuf(term.bufnr)) do
				vim.api.nvim_win_close(win, true)
				hidden = hidden + 1
			end
		end
		assert(hidden == 1)
		expect_running("beta/one/presence/task.md", "zeta/one/a/task.md")
		vim.api.nvim_buf_delete(terms_of_manual[1].bufnr, { force = true })
		expect_running("beta/one/presence/task.md", "zeta/one/a/task.md")
		expect_launched("zeta/one/a/task.md")
		vim.api.nvim_buf_delete(terms_of_manual[2].bufnr, { force = true })
		expect_running("alpha/two/x/task.md", "beta/one/presence/task.md", "zeta/one/a/task.md")
		kill("beta/one/presence/task.md")
		expect_running("alpha/two/x/task.md", "beta/two/y/task.md", "zeta/one/a/task.md")
		vim.api.nvim_buf_delete(merge_term("gamma/one/merge/task.md"), { force = true })
		expect_running("alpha/two/x/task.md", "beta/two/y/task.md", "gamma/two/z/task.md", "zeta/one/a/task.md")
		expect_launched("zeta/one/a/task.md", "alpha/two/x/task.md", "beta/two/y/task.md", "gamma/two/z/task.md")
	]])
end

each(
	"a term closed while its restart is pending keeps its task active",
	{ "restarted", "raised", "reported" },
	function(outcome)
		child.lua(
			[[
		local outcome = ...
		config.steps[1].command.cmd = "trap 'sleep 0.3; exit 5' HUP; while :; do sleep 0.02; done # {source}"
		if outcome == "reported" then
			middleware("report", function(item)
				item.on_failure = function() end
				return item
			end)
		end
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		vim.wait(100)
		local bufnr = term_buffers()[1].bufnr
		terms.restart({ cwd = checkout("alpha") })
		vim.cmd("bdelete! " .. bufnr)
		assert(#term_buffers() == 0)
		refresh()
		vim.wait(60)
		assert(#term_buffers() == 0 and is_busy("alpha/one/a/task.md"))
		expect_launched("alpha/one/a/task.md")
		if outcome == "restarted" then
			expect_running("alpha/one/a/task.md")
			expect_launched("alpha/one/a/task.md")
			return
		end
		write("alpha/one/a/plan.md")
		assert(vim.fn.delete(checkout("alpha"), "rf") == 0)
		expect_running("beta/one/b/task.md")
		assert(not is_active("alpha/one/a/task.md"))
	]],
			{ outcome }
		)
	end
)

T["an automatic terminal launch consumes its approved source for both automatic and manual starts"] = function()
	child.lua([[
		local path = "alpha/one/a/task.md"
		local source = vim.fs.joinpath(artifacts, path)
		config.steps[1].source = "task.md"
		add(path)
		select_mode("max")
		expect_running()
		write(path, { "---", "approved: true", "---" })
		refresh()
		expect_running(path)
		local marker = require("neoplane.yaml").read_file(source)
		assert(marker.approved == true and marker.step == "plan" and marker.time)
		answer(path, 0)
		expect_running()
		expect_launched(path)
		assert(#auto.upcoming() == 0)
		assert(#commands.for_file({ cwd = checkout("alpha"), file = source, steps = config.steps }) == 0)
		write(path, { "---", "approved: true", "---" })
		refresh()
		expect_running(path)
		expect_launched(path, path)
	]])
end

return T
