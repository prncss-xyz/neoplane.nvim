local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

T["isolate selects one marked task at a time and ignores retained terms"] = function()
	child.lua([[
		config.steps[1].command.exit_policy = "keep"
		add("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/c/task.md", { "---", "isolate: true", "---" })
		refresh()
		select_mode("isolate")
		expect_running("alpha/b/task.md")
		expect_launched("alpha/b/task.md")
		finish("alpha/b/task.md")
		expect_running("alpha/c/task.md")
		assert(is_active("alpha/b/task.md") and not is_busy("alpha/b/task.md"))
		expect_launched("alpha/b/task.md", "alpha/c/task.md")
	]])
end

T["ordinary modes exclude isolated tasks but manual task launch remains available"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
		write("alpha/a/task.md", { "---", "isolate: false", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/c/task.md", { "---", "isolate: unknown", "---" })
		refresh()
		select_mode("max")
		expect_running("alpha/a/task.md", "alpha/c/task.md")
		auto.trigger_task(vim.fs.joinpath(artifacts, "alpha/b/task.md"))
		expect_running("alpha/a/task.md", "alpha/c/task.md", "alpha/b/task.md")
	]])
end

T["isolate waits for manual work and flag changes do not revoke it"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/c/task.md", { "---", "isolate: true", "---" })
		refresh()
		start_manually("alpha/a/task.md")
		expect_running("alpha/a/task.md")
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		finish("alpha/a/task.md")
		expect_running("alpha/b/task.md")
		write("alpha/b/task.md", { "---", "isolate: false", "---" })
		refresh()
		expect_running("alpha/b/task.md")
		finish("alpha/b/task.md")
		expect_running("alpha/c/task.md")
	]])
end

T["presence deferral survives a switch to off without replaying a fired trigger"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		refresh()
		config.steps[1].auto = { "task.md" }
		auto.start()
		auto.check(tasks.get())
		expect_running("alpha/a/task.md")
		answer("alpha/a/task.md", 0)
		expect_running()
		select_mode("isolate")
		expect_running("alpha/b/task.md")
		add("alpha/c/task.md")
		select_mode("off")
		expect_running("alpha/b/task.md")
		answer("alpha/b/task.md", 0)
		expect_running("alpha/c/task.md")
		expect_launched("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
	]])
end

T["isolate and a merge in another project wait in both directions"] = function()
	child.lua([[
		init("beta")
		add("alpha/a/task.md", "beta/one/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		mergeable("beta/one/b/task.md")
		refresh()
		select_mode("isolate")
		expect_merge("beta/one/b/task.md", "running")
		expect_running()
		end_merge("beta/one/b/task.md", 0)
		expect_running("alpha/a/task.md")
		add("beta/one/c/task.md")
		mergeable("beta/one/c/task.md")
		refresh()
		expect_merge("beta/one/c/task.md", "waiting")
		finish("alpha/a/task.md")
		expect_merge("beta/one/c/task.md", "running")
		end_merge("beta/one/c/task.md", 0)
	]])
end

each("isolate reserves while a launch is delayed", { "lifecycle", "presence" }, function(kind)
	child.lua(
		[[
		local kind = ...
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		refresh()
		middleware("slow", function(item, continue)
			resume = function() continue(item) end
		end)
		if kind == "presence" then
			config.steps[1].auto = { "task.md" }
			auto.start()
		end
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		assert(is_busy("alpha/a/task.md") and not is_busy("alpha/b/task.md"))
		expect_running()
		local first = resume
		resume = nil
		first()
		expect_running("alpha/a/task.md")
		kill("alpha/a/task.md")
		assert(vim.wait(3000, function() return resume ~= nil end))
		assert(is_busy("alpha/b/task.md"))
	]],
		{ kind }
	)
end)

T["isolation reads the selected task file, not its owner or source artifact"] = function()
	child.lua([[
		add("alpha/one/parent/task.md", "alpha/one/parent/child/task.md")
		write("alpha/one/parent/task.md", { "---", "isolate: true", "---" })
		write("alpha/one/parent/child/task.md", { "---", "isolate: false", "---" })
		write("alpha/one/parent/child/input.md", { "---", "isolate: true", "approved: true", "---" })
		config.steps[1].source = "input.md"
		refresh()
		select_mode("max")
		expect_running("alpha/one/parent/child/input.md")
		expect_launched("alpha/one/parent/child/task.md")
	]])
end

T["an isolated terminal-free hold does not block another isolated task"] = function()
	child.lua([[
		local timeouts, defer_fn = {}, vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then return defer_fn(callback, delay) end
			table.insert(timeouts, callback)
		end
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		config.steps[1].command = nil
		refresh()
		select_mode("isolate")
		assert(vim.wait(3000, function() return #timeouts == 2 end), vim.inspect({ launched, notifications, timeouts }))
		expect_launched("alpha/a/task.md", "alpha/b/task.md")
		assert(is_active("alpha/a/task.md") and is_active("alpha/b/task.md"))
		write("alpha/a/task.md", { "---", "isolate: false", "---" })
		refresh()
		config.max_parallel_flows = 3
		select_mode("max")
		vim.wait(100)
		expect_launched("alpha/a/task.md", "alpha/b/task.md")
		timeouts[1]()
		assert(vim.wait(3000, function() return #launched == 3 end), vim.inspect(launched))
		expect_launched("alpha/a/task.md", "alpha/b/task.md", "alpha/a/task.md")
	]])
end

T["a failed isolated preparation releases its reservation in off mode"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: false", "---" })
		refresh()
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		auto.start()
		local git = require("neoplane.git")
		local ensure = git.ensure_worktree
		git.ensure_worktree = function(path, callback)
			resume = function() git.ensure_worktree = ensure; callback(false) end
		end
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		write("alpha/b/go.txt")
		refresh()
		select_mode("off")
		expect_running()
		resume()
		expect_running("alpha/b/task.md")
	]])
end

T["an isolated task waits while a merge is reserved before its term exists"] = function()
	child.lua([[
		init("beta")
		add("alpha/a/task.md", "beta/one/merge/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		mergeable("beta/one/merge/task.md")
		refresh()
		local start, resume = terms.start
		terms.start = function(query, ...)
			if vim.startswith(query.name or "", "merge:") then
				resume = function() start(query) end
				return
			end
			return start(query, ...)
		end
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		expect_merge("beta/one/merge/task.md", "running")
		assert(merge_term("beta/one/merge/task.md") == nil)
		expect_running()
		expect_launched()
		terms.start = start
		resume()
		end_merge("beta/one/merge/task.md", 0)
		expect_running("alpha/a/task.md")
	]])
end

T["isolate prioritizes presence then merge then lifecycle advancement"] = function()
	child.lua([[
		init("beta")
		add("alpha/a/task.md", "alpha/b/task.md", "beta/one/merge/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/a/plan.md")
		write("alpha/a/go.txt")
		mergeable("beta/one/merge/task.md")
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		refresh()
		auto.start()
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		expect_merge("beta/one/merge/task.md", "waiting")
		expect_launched("alpha/a/task.md")
		answer("alpha/a/task.md", 0)
		expect_merge("beta/one/merge/task.md", "running")
		expect_running()
		end_merge("beta/one/merge/task.md", 0)
		expect_running("alpha/b/task.md")
		expect_launched("alpha/a/task.md", "alpha/b/task.md")
	]])
end

T["leaving idle isolate for off reconsiders unfired presence without replay"] = function()
	child.lua([[
		add("alpha/a/task.md")
		write("alpha/a/go.txt")
		config.steps = {}
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		refresh()
		auto.start()
		auto.check(tasks.get())
		expect_running("alpha/a/task.md")
		answer("alpha/a/task.md", 0)
		expect_running()
		select_mode("isolate")
		add("alpha/b/task.md")
		write("alpha/b/go.txt")
		refresh()
		expect_running()
		select_mode("off")
		expect_running("alpha/b/task.md")
		expect_launched("alpha/a/task.md", "alpha/b/task.md")
	]])
end

each("release refreshes blocked presence before reconsidering", { "off", "isolate" }, function(mode)
	child.lua(
		[[
		local mode = ...
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: " .. (mode == "isolate" and "true" or "false"), "---" })
		write("alpha/b/plan.md")
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		refresh()
		auto.start()
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		write("alpha/b/go.txt")
		refresh()
		if mode == "off" then select_mode("off"); refresh() end
		local real_refresh, resume = tasks.refresh
		tasks.refresh = function(callback) resume = function() real_refresh(callback) end end
		write("alpha/b/question.blocked.md")
		finish("alpha/a/task.md")
		assert(vim.wait(3000, function() return resume ~= nil end))
		auto.wake()
		vim.wait(100)
		assert(#launched == 1, vim.inspect(launched))
		tasks.refresh = real_refresh
		resume()
		assert(vim.wait(3000, function() return not is_busy("alpha/a/task.md") end))
		refresh()
		vim.wait(100)
		expect_launched("alpha/a/task.md")
	]],
		{ mode }
	)
end)

T["release refreshes new presence before advancing a previously indexed task"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
		for _, name in ipairs({"a", "b", "c"}) do write("alpha/" .. name .. "/task.md", { "---", "isolate: true", "---" }) end
		write("alpha/c/plan.md")
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		refresh()
		auto.start()
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		local real_refresh, resume = tasks.refresh
		tasks.refresh = function(callback) resume = function() real_refresh(callback) end end
		write("alpha/c/go.txt")
		finish("alpha/a/task.md")
		assert(vim.wait(3000, function() return resume ~= nil end))
		auto.wake()
		vim.wait(100)
		expect_launched("alpha/a/task.md")
		tasks.refresh = real_refresh
		resume()
		expect_running("alpha/c/task.md")
		expect_launched("alpha/a/task.md", "alpha/c/task.md")
	]])
end

T["an ordinary terminal-free hold does not delay isolate mode"] = function()
	child.lua([[
		local timeouts, defer_fn = {}, vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then return defer_fn(callback, delay) end
			table.insert(timeouts, callback)
		end
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		config.steps[1].command = nil
		refresh()
		select_mode("max")
		assert(vim.wait(3000, function() return #timeouts == 1 end))
		assert(is_active("alpha/a/task.md") and not is_busy("alpha/a/task.md"))
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" }
		select_mode("isolate")
		expect_running("alpha/b/task.md")
	]])
end

T["hold expiry reconsiders a task with a retained idle term"] = function()
	child.lua([[
		local timeouts, defer_fn = {}, vim.defer_fn
		vim.defer_fn = function(callback, delay)
			if delay < 30000 then return defer_fn(callback, delay) end
			table.insert(timeouts, callback)
		end
		add("alpha/a/task.md")
		config.steps[1].command.exit_policy = "keep"
		start_manually("alpha/a/task.md")
		expect_running("alpha/a/task.md")
		answer("alpha/a/task.md", 0)
		expect_running()
		config.steps[1].command = nil
		select_mode("max")
		assert(vim.wait(3000, function() return #timeouts == 1 end))
		assert(is_active("alpha/a/task.md") and not is_busy("alpha/a/task.md"))
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" }
		timeouts[1]()
		expect_running("alpha/a/task.md")
		expect_launched("alpha/a/task.md", "alpha/a/task.md")
	]])
end

T["a failed delayed presence variant releases isolation despite an ended retained variant"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/a/plan.md")
		write("alpha/a/go.txt")
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, variants = { "first", "second" }, command = { cmd = "read -r code; exit $code # {source}", exit_policy = "keep" } } }
		middleware("slow", function(item, continue)
			if item.name:find("second", 1, true) then
				resume = function() continue(nil, "delayed failure") end
			else return item end
		end)
		refresh()
		auto.start()
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		expect_running("alpha/a/task.md")
		answer("alpha/a/task.md", 0)
		expect_running()
		assert(is_busy("alpha/a/task.md"))
		resume()
		expect_running("alpha/b/task.md")
		assert(is_active("alpha/a/task.md") and not is_busy("alpha/a/task.md"))
	]])
end

T["isolation survives a restart handoff with a closed buffer"] = function()
	child.lua([[
		config.steps[1].command.cmd = "trap 'sleep 0.3; exit 5' HUP; while :; do sleep 0.02; done # {source}"
		add("alpha/a/task.md", "beta/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("beta/b/task.md", { "---", "isolate: true", "---" })
		refresh()
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		vim.wait(100)
		local bufnr = term_buffers()[1].bufnr
		terms.restart({ cwd = checkout("alpha") })
		vim.cmd("bdelete! " .. bufnr)
		refresh()
		vim.wait(60)
		assert(is_busy("alpha/a/task.md"))
		expect_launched("alpha/a/task.md")
		expect_running("alpha/a/task.md")
		kill("alpha/a/task.md")
		expect_running("beta/b/task.md")
	]])
end

T["a synchronous isolated presence release reconciles missing ready marks before rescanning"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md")
		write("alpha/a/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/task.md", { "---", "isolate: true", "---" })
		write("alpha/b/go.txt")
		config.steps = {}
		local fired_names = {}
		config.task_commands = { {
			name = "watch", source = "task.md", auto = { "go.txt" },
			on_success = function(vars)
				table.insert(fired_names, vars.source)
				if vars.source:find("/alpha/a/task.md", 1, true) then
					write("alpha/b/go.txt")
				end
			end,
		} }
		local git = require("neoplane.git")
		git.ensure_project = function(_, callback) callback(checkout("alpha")) end
		git.ensure_worktree = function(_, callback) callback(true) end
		refresh()
		auto.start()
		select_mode("isolate")
		assert(vim.wait(3000, function() return #fired_names == 1 end), vim.inspect(fired_names))
		refresh()
		delete("alpha/b/go.txt")
		write("alpha/a/go.txt")
		refresh()
		assert(vim.wait(3000, function() return #fired_names == 3 end), vim.inspect(fired_names))
		assert(fired_names[1]:find("/alpha/b/task.md", 1, true))
		assert(fired_names[2]:find("/alpha/a/task.md", 1, true))
		assert(fired_names[3]:find("/alpha/b/task.md", 1, true))
	]])
end

each(
	"the next isolated task starts once the first one stalls with its agent open",
	{ "kill", "discount" },
	function(policy)
		child.lua(
			[[
		local policy = ...
		local a, b, c = "alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md"
		add(a, b, c)
		for _, path in ipairs({ a, b, c }) do set_isolated(path) end
		refresh()
		select_stalled_term(policy)
		select_mode("isolate")
		expect_running(a)
		set_isolated(a, "review")
		expect_running(b, unpack(policy == "discount" and { a } or {}))
		expect_launched(a, b)
		local refreshes, refresh_index = 0, tasks.refresh
		tasks.refresh = function(callback)
			refreshes = refreshes + 1
			return refresh_index(callback)
		end
		vim.wait(200)
		assert(refreshes == 0, refreshes)
	]],
			{ policy }
		)
	end
)

each(
	"an isolated agent that counts again holds back the next isolated task until it ends",
	{ "ready", "keep" },
	function(change)
		child.lua(
			[[
		local change = ...
		local a, b, c = "alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md"
		add(a, b, c)
		for _, path in ipairs({ a, b, c }) do set_isolated(path) end
		refresh()
		select_stalled_term("discount")
		select_mode("isolate")
		expect_running(a)
		set_isolated(a, "review")
		expect_running(a, b)
		if change == "keep" then select_stalled_term("keep") else set_isolated(a, "ready") end
		expect_running(a, b)
		expect_launched(a, b)
		finish(b)
		expect_running(a)
		expect_launched(a, b)
		finish(a)
		expect_running(c)
		expect_launched(a, b, c)
	]],
			{ change }
		)
	end
)

each(
	"presence and merges held back by a stalled isolated task come before the next one",
	{ "kill", "discount" },
	function(policy)
		child.lua(
			[[
		local policy = ...
		local a, b, c, merging = "alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md", "beta/one/merge/task.md"
		local kept = policy == "discount" and { a } or {}
		init("beta")
		add(a, b, c)
		for _, path in ipairs({ a, b, c }) do set_isolated(path) end
		write("alpha/c/plan.md")
		watch_go()
		refresh()
		auto.start()
		select_stalled_term(policy)
		select_mode("isolate")
		expect_running(a)
		write("alpha/c/go.txt")
		mergeable(merging)
		refresh()
		expect_running(a)
		expect_merge(merging, "waiting")
		set_isolated(a, "review")
		expect_running(c, unpack(kept))
		expect_merge(merging, "waiting")
		answer(c, 0)
		expect_merge(merging, "running")
		expect_running(unpack(kept))
		expect_launched(a, c)
		end_merge(merging, 0)
		expect_running(b, unpack(kept))
		expect_launched(a, c, b)
	]],
			{ policy }
		)
	end
)

T["a discounted manual term does not hold back isolate mode, presence first"] = function()
	child.lua([[
		local manual, b, c = "beta/manual/task.md", "alpha/b/task.md", "alpha/c/task.md"
		add(manual, b, c)
		set_isolated(b)
		set_isolated(c)
		write("alpha/c/plan.md")
		write("alpha/c/go.txt")
		watch_go()
		start_manually(manual)
		set_status(manual, "review")
		refresh()
		auto.start()
		select_stalled_term("discount")
		select_mode("isolate")
		expect_running(manual, c)
		expect_launched(c)
		answer(c, 0)
		expect_running(manual, b)
		expect_launched(c, b)
	]])
end

T["a running merge holds back isolate mode beside a discounted term of its task"] = function()
	child.lua([[
		local merging, b = "beta/one/merge/task.md", "alpha/b/task.md"
		init("beta")
		add(merging, b)
		set_isolated(b)
		start_manually(merging)
		mergeable(merging)
		set_status(merging, "mergeable")
		refresh()
		select_stalled_term("discount")
		select_mode("isolate")
		expect_merge(merging, "running")
		expect_running(merging)
		expect_launched()
		end_merge(merging, 0)
		expect_running(merging, b)
		expect_launched(b)
	]])
end

T["presence does not start in isolate mode once a discounted running task is ready again"] = function()
	child.lua([[
		local manual, c = "beta/manual/task.md", "alpha/c/task.md"
		add(manual, c)
		set_isolated(c)
		write("alpha/c/plan.md")
		watch_go()
		start_manually(manual)
		set_status(manual, "review")
		refresh()
		auto.start()
		select_stalled_term("discount")
		select_mode("isolate")
		refresh()
		assert(vim.wait(3000, function() return occupied() == 0 end))
		set_status(manual, "ready")
		write("alpha/c/go.txt")
		refresh()
		expect_running(manual)
		expect_launched()
		finish(manual)
		expect_running(c)
		expect_launched(c)
	]])
end

T["presence of an isolated task waits for its own discounted agent"] = function()
	child.lua([[
		local a, b = "alpha/a/task.md", "alpha/b/task.md"
		add(a, b)
		set_isolated(a)
		set_isolated(b)
		watch_go()
		refresh()
		auto.start()
		select_stalled_term("discount")
		select_mode("isolate")
		expect_running(a)
		write("alpha/a/go.txt")
		set_isolated(a, "review")
		expect_running(a, b)
		expect_launched(a, b)
		finish(b)
		expect_running(a)
		expect_launched(a, b)
		finish(a)
		expect_running(a)
		expect_launched(a, b, a)
	]])
end

T["a presence step of a task in review reserves isolate mode through its variants until it ends"] = function()
	child.lua([[
		local a, b = "alpha/a/task.md", "alpha/b/task.md"
		add(a, b)
		set_isolated(a, "review")
		set_isolated(b)
		write("alpha/a/go.txt")
		watch_go({ "first", "second" })
		middleware("slow", function(item, continue)
			if item.name:find("second", 1, true) then
				resume = function() continue(item) end
			else return item end
		end)
		refresh()
		auto.start()
		select_stalled_term("discount")
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		expect_running(a)
		resume()
		expect_running(a, a)
		expect_launched(a, a)
		answer(a, 0)
		expect_running(b)
		expect_launched(a, a, b)
	]])
end

T["a delayed isolated launch keeps its reservation until its stalled task has a term"] = function()
	child.lua([[
		local a, b = "alpha/a/task.md", "alpha/b/task.md"
		add(a, b)
		set_isolated(a)
		set_isolated(b)
		refresh()
		middleware("slow", function(item, continue)
			if resume then return item end
			resume = function() continue(item) end
		end)
		select_stalled_term("discount")
		select_mode("isolate")
		assert(vim.wait(3000, function() return resume ~= nil end))
		set_isolated(a, "review")
		refresh()
		expect_running()
		assert(is_busy(a))
		expect_launched(a)
		resume()
		expect_running(a, b)
		expect_launched(a, b)
	]])
end

T["a task that stalls while its isolated launch is starting releases isolation afterwards"] = function()
	child.lua([[
		local a, b = "alpha/a/task.md", "alpha/b/task.md"
		add(a, b)
		set_isolated(a)
		set_isolated(b)
		refresh()
		local during
		terms.subscribe(function(event)
			if event.type == "create" and not during then
				during = {}
				set_isolated(a, "review")
				refresh()
				vim.wait(100)
				during = { occupied = occupied(), launched = vim.deepcopy(launched) }
			end
		end)
		select_stalled_term("discount")
		select_mode("isolate")
		expect_running(a, b)
		assert(vim.deep_equal(during, { occupied = 0, launched = { a } }), vim.inspect(during))
		expect_launched(a, b)
	]])
end

T["a barrier raised while retiring a paused term preserves presence priority"] = function()
	child.lua([[
		add("alpha/a/task.md", "alpha/b/task.md", "alpha/c/task.md")
		for _, name in ipairs({ "a", "b", "c" }) do write("alpha/" .. name .. "/task.md", { "---", "isolate: true", "---" }) end
		write("alpha/c/plan.md")
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } } }
		local tracked
		middleware("capture", function(item) if item.auto_launch then tracked = item end; return item end)
		refresh()
		auto.start()
		select_mode("isolate")
		expect_running("alpha/a/task.md")
		set_status("alpha/a/task.md", "review")
		refresh()
		local term, real_refresh, resume = tracked.term, tasks.refresh
		local kill = term.kill
		term.kill = function(self, ...)
			write("alpha/c/go.txt")
			tasks.refresh = function(callback) resume = function() real_refresh(callback) end end
			kill(self, ...)
			assert(vim.wait(3000, function() return resume ~= nil end))
		end
		select_stalled_term("kill")
		assert(vim.wait(3000, function() return resume ~= nil end))
		expect_launched("alpha/a/task.md")
		tasks.refresh = real_refresh
		resume()
		expect_running("alpha/c/task.md")
		expect_launched("alpha/a/task.md", "alpha/c/task.md")
	]])
end

return T
