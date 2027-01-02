local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

T["scope fills one place per scope of each project, idle projects first, within the cap"] = function()
	child.lua([[
		config.max_parallel_flows = 4
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/a/task.md", "gamma/one/a/task.md", "alpha/two/c/task.md")
		add("alpha/three/d/task.md")
		expect_running("alpha/one/a/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
	]])
end

each("starts a new task even when its new scope was already scanned", { "scope", "max" }, function(mode)
	child.lua(
		[[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		local scope = artifacts .. "/alpha/two"
		vim.fn.mkdir(scope, "p")
		local complete_scan
		local scandir = vim.uv.fs_scandir
		vim.uv.fs_scandir = function(path, callback)
			if path ~= scope or callback == nil then
				return scandir(path, callback)
			end
			vim.uv.fs_scandir = scandir
			return scandir(path, function(err, handle)
				complete_scan = function() callback(err, handle) end
			end)
		end
		config.agents = { { name = "pi" } }
		local complete_agent
		local system = vim.system
		vim.system = function(cmd, opts, callback)
			if cmd[1] == "pi" then
				complete_agent = callback
			else
				return system(cmd, opts, callback)
			end
		end
		local confirmed
		require("neoplane.harness").create_task("New task", scope, "ready", function(success) confirmed = success end)
		assert(vim.wait(3000, function() return complete_scan and complete_agent end, 10), "The new scope was not scanned")
		write("alpha/two/b/task.md", { "---", "status: ready", "---" })
		complete_agent({ code = 0, stdout = "Created b" })
		vim.system = system
		assert(vim.wait(3000, function() return confirmed ~= nil end, 10) and confirmed)
		complete_scan()
		expect_running("alpha/one/a/task.md", "alpha/two/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/two/b/task.md")
	]],
		{ mode }
	)
end)

T["leaves capacity free when every scope is taken, stays on when idle and resumes with new work"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		assert(auto.auto_status() == "waiting for task alpha/one/a", auto.auto_status())
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md")
		finish("alpha/one/b/task.md")
		expect_running()
		assert(auto.mode() == "scope" and auto.auto_status() == "waiting for new tasks", auto.auto_status())
		add("alpha/one/c/task.md")
		expect_running("alpha/one/c/task.md")
	]])
end

T["scope frees a completed task's place when its live terminal is killed with the auto panel open"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		local function shows(expected)
			local lines = vim.api.nvim_buf_get_lines(panel, 0, -1, false)
			return vim.tbl_contains(lines, expected)
		end
		assert(vim.wait(1000, function() return shows("● plan  alpha/one/a  → main") end))
		local bufnr = term_buffers()[1].bufnr
		vim.v.errmsg = ""
		write("alpha/one/a/plan.md")
		terms.kill_in_dir(checkout("alpha"))
		assert(vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(bufnr) end))
		assert(vim.v.errmsg == "", vim.v.errmsg)
		expect_running("alpha/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(not is_active("alpha/one/a/task.md") and auto.mode() == "scope")
		assert(vim.wait(1000, function() return shows("● plan  alpha/one/b  → main") end))
		assert(not shows("● plan  alpha/one/a  → main"))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["misc and tasks stored without a scope count as one scope of their project"] = function()
	child.lua([[
		config.steps[1].target = nil
		config.max_parallel_flows = 8
		local candidates = { "alpha/task.md", "alpha/misc/a/task.md", "alpha/one/c/task.md", "beta/misc/a/task.md" }
		add(unpack(candidates))
		local upcoming = vim.tbl_map(function(item) return vim.fs.relpath(artifacts, item.task.path) end, auto.upcoming())
		table.sort(candidates)
		table.sort(upcoming)
		assert(vim.deep_equal(upcoming, candidates), vim.inspect(upcoming))
		select_mode("scope")
		assert(vim.wait(3000, function() return #running() == 3 end, 10), vim.inspect(running()))
		refresh()
		vim.wait(60)
		local scopes = {}
		for _, path in ipairs(running()) do
			local scope = vim.startswith(path, "alpha/one/") and "alpha one"
				or vim.startswith(path, "alpha/") and "alpha unscoped"
				or "beta unscoped"
			scopes[scope] = (scopes[scope] or 0) + 1
		end
		assert(vim.deep_equal(scopes, { ["alpha one"] = 1, ["alpha unscoped"] = 1, ["beta unscoped"] = 1 }), vim.inspect(running()))
	]])
end

each("the stalled term policy ends the term of a paused task, which frees its place until the task clears", {
	"project",
	"max",
}, function(mode)
	child.lua(
		[[
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=working\\033\\\\'; read -r code; exit $code # {source}",
			osc_status = true,
			exit_policy = "close",
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_stalled_term("kill")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		assert(vim.wait(1000, terms.has_working), "The agent did not report working")
	]],
		{ mode }
	)
	child.lua([[
		set_status("alpha/one/a/task.md", "review")
		local before = contents("alpha/one/a")
		expect_running("alpha/one/b/task.md")
		assert(vim.deep_equal(contents("alpha/one/a"), before), vim.inspect(contents("alpha/one/a")))
		for _, task in ipairs(tasks.get()) do
			assert(require("neoplane.terms.artifacts.merge_queue").state(task) == nil)
		end
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(#term_buffers() == 1, vim.inspect(term_buffers()))
		assert(not is_active("alpha/one/a/task.md"))
		assert(#notifications == 0 and #succeeded == 0, vim.inspect({ notifications, succeeded }))
		finish("alpha/one/b/task.md")
		expect_running()
		assert(auto.is_enabled() and not terms.has_working())
	]])
	child.lua([[
		set_status("alpha/one/a/task.md", "ready")
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/a/task.md")
	]])
end)

each("the term panel follows discounted capacity without a new launch", { "merge", "project" }, function(mode)
	child.lua(
		[[
		local mode = ...
		local a = "alpha/one/a/task.md"
		add(a)
		start_manually(a)
		set_status(a, "review")
		refresh()
		select_mode(mode)
		terms.toggle_panel()
		local panel = vim.api.nvim_get_current_buf()
		local waiting = mode == "merge" and "waiting for new merges" or "waiting for new tasks"
		local function expect_status(expected)
			assert(vim.wait(1000, function()
				return vim.api.nvim_buf_get_lines(panel, 0, 1, false)[1] == expected
			end), vim.inspect({ expected = expected, lines = vim.api.nvim_buf_get_lines(panel, 0, 1, false) }))
		end
		expect_status("waiting for task alpha/one/a")
		select_stalled_term("discount")
		expect_status(waiting)
		set_status(a, "ready")
		refresh()
		expect_status("waiting for task alpha/one/a")
		set_status(a, "review")
		refresh()
		expect_status(waiting)
		local fork = terms.fork({ name = "reservation", cwd = checkout("alpha"),
			task_path = vim.fs.joinpath(artifacts, a), task_project = "alpha" })
		assert(fork)
		expect_status("waiting for task alpha/one/a")
		terms.finish_fork(fork)
		expect_status(waiting)
		select_stalled_term("keep")
		expect_status("waiting for task alpha/one/a")
		expect_launched()
	]],
		{ mode }
	)
end)

each("keep restores stalled retained terms and blocks excess admissions", { "off", "max" }, function(mode)
	child.lua(
		[[
		local mode = ...
		local a, b, c = "alpha/one/a/task.md", "beta/one/b/task.md", "beta/one/c/task.md"
		add(a, b, c)
		start_manually(a)
		local original = term_buffers()[1].bufnr
		set_status(a, "review")
		refresh()
		local seen = {}
		auto.subscribe_auto(function() table.insert(seen, occupied()) end)
		select_stalled_term("discount")
		assert(vim.wait(1000, function() return occupied() == 0 and vim.tbl_contains(seen, 0) end))
		select_mode("max")
		expect_running(a, b)
		if mode == "off" then select_mode("off") end
		select_stalled_term("keep")
		assert(occupied() == 2 and is_busy(a) and vim.api.nvim_buf_is_valid(original))
		expect_running(a, b)
		select_mode("max")
		expect_running(a, b)
		expect_launched(b)
		kill(b)
		expect_running(a)
		expect_launched(b)
	]],
		{ mode }
	)
end)

each("discount admits a new task without removing a busy stalled term", { "project", "scope", "max" }, function(mode)
	child.lua(
		[[
		local mode = ...
		local a, b, c = "alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md"
		add(a, b, c)
		select_mode(mode)
		expect_running(a)
		local original = term_buffers()[1].bufnr
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		expect_running(a, b)
		assert(vim.api.nvim_buf_is_valid(original) and is_active(a) and is_busy(a))
		assert(occupied() == 1)
		assert(auto.auto_status() == "waiting for task alpha/one/b", auto.auto_status())
		set_status(a, "ready")
		refresh()
		assert(occupied() == 2 and is_busy(a))
		expect_running(a, b)
		expect_launched(a, b)
		select_stalled_term("keep")
		expect_running(a, b)
		expect_launched(a, b)
		kill(b)
		expect_running(a)
		expect_launched(a, b)
	]],
		{ mode }
	)
end)

local past_review = {}
for _, policy in ipairs({ "kill", "discount" }) do
	for _, status in ipairs({ "mergeable", "done", "cancelled" }) do
		table.insert(past_review, { policy, "scope", status })
	end
	table.insert(past_review, { policy, "project", "mergeable" })
	table.insert(past_review, { policy, "max", "mergeable" })
end

each("a task that leaves review for a later status holds back no other task", past_review, function(case)
	child.lua(
		[[
		local policy, mode, status = unpack(...)
		local a, b, c = "alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md"
		local kept = policy == "discount" and { a } or {}
		config.max_parallel_flows = mode == "max" and 1 or 2
		add(a, b)
		select_stalled_term(policy)
		select_mode(mode)
		expect_running(a)
		write("alpha/one/a/plan.md")
		set_status(a, "review")
		expect_running(b, unpack(kept))
		set_status(a, status)
		finish(b)
		add(c)
		expect_running(c, unpack(kept))
		expect_launched(a, b, c)
		assert(occupied() == 1 and is_active(a) == (policy == "discount"))
	]],
		{ case }
	)
end)

each("selecting discount frees a task already past review until it is ready again", {
	"mergeable",
	"done",
	"cancelled",
}, function(status)
	child.lua(
		[[
		local status = ...
		local a, b = "alpha/one/a/task.md", "alpha/one/b/task.md"
		config.max_parallel_flows = 2
		add(a, b)
		select_mode("scope")
		expect_running(a)
		write("alpha/one/a/plan.md")
		set_status(a, status)
		expect_running(a)
		select_stalled_term("discount")
		expect_running(a, b)
		assert(occupied() == 1 and is_busy(a))
		select_stalled_term("keep")
		assert(occupied() == 2)
		select_stalled_term("discount")
		assert(vim.wait(3000, function() return occupied() == 1 end))
		delete("alpha/one/a/plan.md")
		set_status(a, "ready")
		refresh()
		assert(occupied() == 2)
		expect_running(a, b)
		kill(b)
		expect_running(a)
		expect_launched(a, b)
	]],
		{ status }
	)
end)

each(
	"steps started for tasks past review respect the limits under discount",
	{ "project", "scope", "max", "isolate" },
	function(mode)
		child.lua(
			[[
		local mode = ...
		local a, b, c, d = "alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/c/task.md", "beta/one/d/task.md"
		add(a, b, c, d)
		for _, path in ipairs({ a, b, c, d }) do
			if mode == "isolate" then set_isolated(path, "mergeable") else set_status(path, "mergeable") end
		end
		refresh()
		config.max_parallel_flows = mode == "max" and 2 or 4
		local expected = ({ project = { a, d }, scope = { a, c, d }, max = { a, d }, isolate = { a } })[mode]
		select_stalled_term("discount")
		select_mode(mode)
		expect_running(unpack(expected))
		assert(#launched == #expected, vim.inspect(launched))
	]],
			{ mode }
		)
	end
)

each(
	"a task started past review keeps its place until it stalls or its status changes",
	{ "stall", "status" },
	function(change)
		child.lua(
			[[
		local change = ...
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		add(a, b)
		set_status(a, "mergeable")
		refresh()
		select_stalled_term("discount")
		select_mode("max")
		expect_running(a)
		assert(occupied() == 1)
		if change == "stall" then
			write("alpha/one/a/question.blocked.md")
			expect_running(a, b)
			write("alpha/one/a/question.unblocked.md")
		else
			set_status(a, "done")
			expect_running(a, b)
			set_status(a, "mergeable")
		end
		refresh()
		expect_running(a, b)
		assert(occupied() == 1 and is_busy(a))
		expect_launched(a, b)
	]],
			{ change }
		)
	end
)

each(
	"without a review status only stalled and unblocking tasks are discounted",
	{ "done", "reason" },
	function(condition)
		child.lua(
			[[
		local condition = ...
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		config.tasks.status = { { name = "ready" }, { name = "blocked" }, { name = "mergeable" }, { name = "done" }, { name = "cancelled" } }
		config.tasks.blocking.unblock = { "done" }
		add(a, b)
		select_stalled_term("discount")
		select_mode("max")
		expect_running(a)
		write("alpha/one/a/plan.md")
		for _, status in ipairs({ "mergeable", "cancelled" }) do
			set_status(a, status)
			refresh()
			expect_running(a)
		end
		if condition == "done" then set_status(a, "done") else write("alpha/one/a/question.blocked.md") end
		expect_running(a, b)
		expect_launched(a, b)
	]],
			{ condition }
		)
	end
)

T["the auto panel still marks a discounted task as working while its job runs"] = function()
	child.lua([[
		local a = "alpha/one/a/task.md"
		add(a)
		start_manually(a)
		set_status(a, "mergeable")
		refresh()
		select_stalled_term("discount")
		assert(vim.wait(3000, function() return occupied() == 0 end))
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function lines() return vim.api.nvim_buf_get_lines(panel, 0, -1, false) end
		assert(vim.wait(1000, function() return vim.tbl_contains(lines(), "● plan  alpha/one/a  → main") end), vim.inspect(lines()))
		assert(occupied() == 0 and is_busy(a))
		expect_running(a)
	]])
end

T["kill keeps the term of a task that is past review without having stalled"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "alpha/one/b/task.md"
		add(a, b)
		select_stalled_term("kill")
		select_mode("scope")
		expect_running(a)
		write("alpha/one/a/plan.md")
		for _, status in ipairs({ "mergeable", "done", "cancelled" }) do
			set_status(a, status)
			refresh()
			expect_running(a)
		end
		expect_launched(a)
	]])
end

T["a pass that ranks tasks stops when a discounted task becomes ready meanwhile"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "alpha/one/b/task.md"
		local active = require("neoplane.terms.artifacts.active")
		add(a)
		start_manually(a)
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		select_mode("project")
		refresh()
		assert(vim.wait(3000, function() return occupied() == 0 end))
		local eligibility, refresh_index, resume = commands.eligibility, tasks.refresh, nil
		commands.eligibility = function(...)
			local rank = eligibility(...)
			return function(task)
				if not resume then
					tasks.refresh = function(callback) resume = function() refresh_index(callback) end end
					local owner = {}
					active.add("other", "beta", owner)
					active.remove("other", owner)
					assert(vim.wait(3000, function() return resume ~= nil end))
					set_status(a, "ready")
					local done = false
					refresh_index(function() done = true end)
					assert(vim.wait(3000, function() return done end))
					tasks.refresh = refresh_index
				end
				return rank(task)
			end
		end
		add(b)
		assert(vim.wait(3000, function() return resume ~= nil end))
		resume()
		expect_running(a)
		assert(occupied() == 1)
		expect_launched()
	]])
end

T["a discounted term stays discounted while it restarts"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		add(a, b)
		select_stalled_term("discount")
		select_mode("max")
		expect_running(a)
		write("alpha/one/a/plan.md")
		set_status(a, "mergeable")
		expect_running(a, b)
		local original, events, highest = term_buffers()[1].bufnr, {}, 0
		terms.subscribe(function(event)
			table.insert(events, event.type)
			highest = math.max(highest, occupied())
		end)
		terms.restart({ cwd = checkout("alpha") })
		assert(vim.wait(3000, function() return vim.tbl_contains(events, "create") end), vim.inspect(events))
		expect_running(a, b)
		assert(not vim.api.nvim_buf_is_valid(original) and highest == 1 and occupied() == 1)
		expect_launched(a, b)
	]])
end

each(
	"discount includes manual terms under every stall condition",
	{ "review", "reason", "dependency", "status" },
	function(condition)
		child.lua(
			[[
		local condition = ...
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		add(a, b, "alpha/zero/z/task.md")
		set_status("alpha/zero/z/task.md", "review")
		start_manually(a)
		local original = term_buffers()[1].bufnr
		if condition == "review" then
			set_status(a, "review")
		elseif condition == "reason" then
			write("alpha/one/a/question.blocked.md")
		elseif condition == "dependency" then
			write(a, { "---", "status: ongoing", "dependencies: alpha/zero/z/task.md", "---" })
		else
			set_status(a, "blocked")
		end
		refresh()
		select_stalled_term("discount")
		select_mode("max")
		expect_running(a, b)
		assert(vim.api.nvim_buf_is_valid(original) and is_busy(a) and occupied() == 1)
		expect_launched(b)
	]],
			{ condition }
		)
	end
)

T["a forking placeholder reserves capacity until its terminal takes over"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		add(a, b)
		start_manually(a)
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		refresh()
		assert(vim.wait(1000, function() return occupied() == 0 end))
		local git = require("neoplane.git")
		local ensure_project, ensure_worktree = git.ensure_project, git.ensure_worktree
		local resume
		git.ensure_project = function(_, callback) resume = callback end
		git.ensure_worktree = function(_, callback) callback(true) end
		local path = vim.fs.joinpath(artifacts, a)
		commands.run({ name = "second", cmd = 'read -r code; exit $code # "' .. path .. '"',
			cwd = checkout("alpha"), checkout_project = "alpha", task_path = path, task_project = "alpha", hidden = true })
		assert(resume and occupied() == 1)
		select_mode("max")
		expect_running(a)
		assert(occupied() == 1)
		local active, transferred = require("neoplane.terms.artifacts.active"), false
		local unsubscribe = active.subscribe(function()
			if not active.occupies(path) then
				assert(#term_buffers() == 2 and #launched == 1)
				transferred = true
			end
		end)
		resume(checkout("alpha"))
		unsubscribe()
		assert(transferred)
		git.ensure_project, git.ensure_worktree = ensure_project, ensure_worktree
		expect_running(a, a, b)
		assert(occupied() == 1 and is_busy(a))
		expect_launched(a, b)
	]])
end

T["a deferred automatic launch reserves a discounted task until terminal handoff"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		local git = require("neoplane.git")
		local ensure_project, resume = git.ensure_project
		git.ensure_project = function(project, callback)
			resume = function() ensure_project(project, callback) end
		end
		add(a, b)
		select_mode("max")
		assert(vim.wait(3000, function() return resume ~= nil end))
		local path = vim.fs.joinpath(artifacts, a)
		terms.start({ name = "manual", key = "manual", cmd = 'read -r code; exit $code # "' .. path .. '"',
			cwd = checkout("alpha"), task_path = path, task_project = "alpha", hidden = true })
		expect_running(a)
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		expect_running(a)
		assert(occupied() == 1)
		expect_launched(a)
		git.ensure_project = ensure_project
		resume()
		expect_running(a, a, b)
		assert(occupied() == 1 and is_busy(a))
		expect_launched(a, b)
	]])
end

T["a terminal-free hold reserves capacity alongside a discounted term until its timeout"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		local timeouts, defer_fn = {}, vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then return defer_fn(callback, delay) end
			table.insert(timeouts, callback)
		end
		config.steps[1].command = nil
		add(a, b)
		select_mode("max")
		assert(vim.wait(1000, function() return #timeouts == 1 end))
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" }
		start_manually(a)
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		expect_running(a)
		assert(occupied() == 1)
		expect_launched(a)
		timeouts[1]()
		expect_running(a, b)
		assert(occupied() == 1 and is_busy(a))
		expect_launched(a, b)
	]])
end

each(
	"a merge and its retained term share capacity with a discounted manual term",
	{ "review", "mergeable" },
	function(status)
		child.lua(
			[[
		local status = ...
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		init("alpha")
		add(a, b)
		start_manually(a)
		local original = term_buffers()[1].bufnr
		mergeable(a)
		set_status(a, status)
		refresh()
		select_stalled_term("discount")
		refresh()
		assert(vim.wait(1000, function() return occupied() == 0 end))
		local start, resume = terms.start
		terms.start = function(query, ...)
			if vim.startswith(query.name or "", "merge:") then
				resume = function() start(query) end
				return
			end
			return start(query, ...)
		end
		select_mode("max")
		assert(vim.wait(3000, function() return resume ~= nil end))
		expect_running(a)
		assert(occupied() == 1)
		expect_launched()
		terms.start = start
		resume()
		expect_merge(a, "running")
		assert(merge_term(a) and occupied() == 1)
		expect_running(a)
		end_merge(a, 1)
		expect_merge(a, "skipped")
		expect_running(a, b)
		assert(vim.api.nvim_buf_is_valid(original) and merge_term(a) and occupied() == 1)
		expect_launched(b)
	]],
			{ status }
		)
	end
)

T["mixed automatic and manual terms of a stalled task are discounted together"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		add(a, b)
		select_mode("max")
		expect_running(a)
		local first = term_buffers()[1].bufnr
		local path = vim.fs.joinpath(artifacts, a)
		terms.start({ name = "manual", key = "manual", cmd = 'read -r code; exit $code # "' .. path .. '"',
			cwd = checkout("alpha"), task_path = path, task_project = "alpha", hidden = true })
		expect_running(a, a)
		assert(occupied() == 1)
		set_status(a, "review")
		refresh()
		select_stalled_term("discount")
		expect_running(a, a, b)
		assert(vim.api.nvim_buf_is_valid(first) and occupied() == 1 and is_busy(a))
		expect_launched(a, b)
	]])
end

T["switching modes drains excess terms, and restrictive modes keep them counted"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md", "alpha/one/d/task.md", "beta/one/a/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		add("beta/two/b/task.md")
		for _, mode in ipairs({ "off", "merge", "project", "scope" }) do
			select_mode(mode)
			expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		end
		config.max_parallel_flows = 2
		select_mode("scope")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		finish("beta/one/a/task.md")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md")
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md", "beta/two/b/task.md")
		finish("beta/two/b/task.md")
		expect_running("alpha/one/b/task.md")
		finish("alpha/one/b/task.md")
		expect_running("alpha/one/c/task.md")
	]])
end

each(
	"scope keeps the place of an exited paused term until it is closed, killed or its task resumes",
	{ "closed", "killed", "resumed" },
	function(release)
		child.lua(
			[[
		config.max_parallel_flows = 4
		config.steps[1].command = {
			cmd = "read -r code; printf -- '---\\nstatus: review\\n---\\n' > {source}; exit $code # {source}",
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		answer("alpha/one/a/task.md", 0)
		expect_running("beta/one/c/task.md", "beta/two/d/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		assert(auto.auto_status():find("alpha/one/a", 1, true), auto.auto_status())
		local release = ...
		if release == "resumed" then
			set_status("alpha/one/a/task.md", "ready")
			expect_running("alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
			expect_launched("alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md", "alpha/one/a/task.md")
			return
		end
		if release == "killed" then
			terms.kill_in_dir(checkout("alpha"))
		else
			vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
		end
		expect_running("alpha/one/b/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		set_status("alpha/one/a/task.md", "ready")
		finish("alpha/one/b/task.md")
		expect_running("beta/one/c/task.md", "beta/two/d/task.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running("alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		expect_launched(
			"alpha/one/a/task.md", "beta/one/c/task.md", "beta/two/d/task.md", "alpha/one/b/task.md",
			"alpha/one/a/task.md"
		)
	]],
			{ release }
		)
	end
)

return T
