local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

local every_mode = { "off", "merge", "project", "scope", "max" }

each("merges start at a full cap in every mode but off", { "merge", "project", "scope", "max" }, function(mode)
	child.lua(
		[[
		init("alpha")
		add("alpha/one/a/task.md", "beta/one/b/task.md", "gamma/one/c/task.md")
		start_manually("beta/one/b/task.md")
		mergeable("alpha/one/a/task.md")
		select_mode(...)
		expect_merge("alpha/one/a/task.md", "running")
		expect_running("beta/one/b/task.md")
		assert(occupied() == 2, occupied())
		end_merge("alpha/one/a/task.md", 0)
		expect_merge("alpha/one/a/task.md", nil)
		assert(vim.fn.filereadable(artifacts .. "/alpha/one/a/merged.txt") == 1)
		assert(vim.wait(1000, function() return occupied() == 1 end), occupied())
		expect_running("beta/one/b/task.md")
		expect_launched()
	]],
		{ mode }
	)
end)

each("merges reserve their place before the tasks that compete with them", { "selected", "indexed" }, function(ready)
	child.lua(
		[[
		local ready = ...
		init("alpha")
		local ensure_worktree = require("neoplane.git").ensure_worktree
		replace("neoplane.git", "ensure_worktree", function(path, callback)
			vim.defer_fn(function() ensure_worktree(path, callback) end, path:find("main$") and 0 or 200)
		end)
		if ready == "indexed" then
			refresh()
			select_mode("max")
			vim.wait(100)
		end
		mergeable("alpha/one/a/task.md")
		mergeable("alpha/one/b/task.md")
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/c/task.md")
		if ready == "selected" then
			select_mode("max")
		end
		for _, path in ipairs({ "alpha/one/a/task.md", "alpha/one/b/task.md" }) do
			expect_merge(path, "running")
			assert(merge_term(path) == nil and occupied() == 1, occupied())
			refresh()
			expect_launched()
			assert(vim.wait(1000, function() return merge_term(path) ~= nil end))
			end_merge(path, 0)
		end
		expect_running("beta/one/c/task.md")
		expect_launched("beta/one/c/task.md")
	]],
		{ ready }
	)
end)

T["a merge due while a buffer detaches still starts before the tasks that compete with it"] = function()
	child.lua([[
		config.merge = { cmd = merge_cmd }
		init("alpha")
		select_mode("max")
		refresh()
		mergeable("alpha/one/a/task.md")
		vim.fn.bufload(vim.fn.bufadd(worktree("alpha/one/a/task.md") .. "/file.txt"))
		local detaching, seen = vim.api.nvim_create_buf(false, true), nil
		vim.api.nvim_buf_attach(detaching, false, {
			on_detach = function()
				add("alpha/one/a/task.md", "beta/one/b/task.md")
				vim.wait(50)
				seen = { merge = merge_state("alpha/one/a/task.md"), occupied = occupied(), launched = #launched }
			end,
		})
		vim.api.nvim_buf_delete(detaching, { force = true })
		assert(vim.deep_equal(seen, { merge = "waiting", occupied = 0, launched = 0 }), vim.inspect({ seen, notifications }))
		expect_merge("alpha/one/a/task.md", "running")
		assert(vim.wait(1000, function() return merge_term("alpha/one/a/task.md") ~= nil end), vim.inspect(notifications))
		expect_running()
		expect_launched()
		end_merge("alpha/one/a/task.md", 0)
		expect_running("beta/one/b/task.md")
		expect_launched("beta/one/b/task.md")
		assert(auto.mode() == "max" and vim.v.errmsg == "", vim.inspect({ auto.mode(), vim.v.errmsg, notifications }))
	]])
end

T["a merge takes the place its task already has, and its ended term keeps it"] = function()
	child.lua([[
		config.steps[1].command.exit_policy = "keep"
		init("alpha")
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		finish("alpha/one/a/task.md")
		expect_running()
		mergeable("alpha/one/a/task.md")
		refresh()
		expect_merge("alpha/one/a/task.md", "running")
		assert(occupied() == 1, occupied())
		end_merge("alpha/one/a/task.md", 1)
		expect_merge("alpha/one/a/task.md", "skipped")
		kill("alpha/one/a/task.md")
		expect_running()
		assert(is_active("alpha/one/a/task.md") and not is_busy("alpha/one/a/task.md"))
		expect_launched("alpha/one/a/task.md")
		vim.api.nvim_buf_delete(merge_term("alpha/one/a/task.md"), { force = true })
		expect_running("beta/one/b/task.md")
	]])
end

each(
	"the stalled term policy, in every mode, only ends the terms auto mode started for paused tasks",
	every_mode,
	function(mode)
		child.lua(
			[[
		local mode = ...
		local failures = 0
		middleware("report", function(item)
			item.on_failure = function() failures = failures + 1 end
			return item
		end)
		config.max_parallel_flows = 20
		config.steps[1].command.exit_policy = "keep"
		config.task_commands = {
			{ name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } },
		}
		set_status("alpha/zero/z/task.md", "review")
		write("alpha/two/presence/go.txt")
		write("alpha/two/presence/plan.md")
		local paused = { "alpha/one/dependency/task.md", "alpha/one/reason/task.md", "alpha/one/review/task.md", "alpha/one/status/task.md" }
		local kept = { "alpha/one/working/task.md", "alpha/two/manual/task.md", "alpha/two/presence/task.md" }
		add("alpha/one/ended/task.md", "alpha/two/finished/task.md", unpack(vim.list_extend(vim.list_slice(paused), kept)))
		start_manually("alpha/two/manual/task.md")
		auto.check(tasks.get())
		select_mode("max")
		local all = vim.list_extend(vim.list_slice(paused), kept)
		expect_running("alpha/one/ended/task.md", "alpha/two/finished/task.md", unpack(all))
		finish("alpha/one/ended/task.md")
		finish("alpha/two/finished/task.md")
		set_status("alpha/two/finished/task.md", "review")
		write("alpha/one/dependency/task.md", { "---", "status: ongoing", "dependencies: alpha/zero/z/task.md", "---" })
		write("alpha/one/reason/question.blocked.md")
		set_status("alpha/one/status/task.md", "blocked")
		for _, name in ipairs({ "alpha/one/review", "alpha/two/manual", "alpha/two/presence" }) do
			set_status(name .. "/task.md", "review")
		end
		select_mode(mode)
		expect_running(unpack(all))
		select_stalled_term(nil)
		assert(auto.stalled_term() == "keep")
		expect_running(unpack(all))
		assert(#term_buffers() == 9 and occupied() == 9, occupied())
		select_stalled_term("discount")
		expect_running(unpack(all))
		assert(#term_buffers() == 9 and occupied() == 2, occupied())

		local count = #launched
		select_stalled_term("kill")
		assert(auto.stalled_term() == "kill" and auto.mode() == mode)
		expect_running(unpack(kept))
		local function remaining()
			local paths = vim.tbl_map(function(term) return term.path end, term_buffers())
			table.sort(paths)
			return paths
		end
		assert(vim.deep_equal(remaining(), { "alpha/one/ended/task.md", unpack(kept) }), vim.inspect(remaining()))
		assert(failures == 0 and #notifications == 0 and #launched == count, vim.inspect({ failures, notifications, launched }))
		select_stalled_term("keep")
		set_status("alpha/one/working/task.md", "review")
		set_status("alpha/one/review/task.md", "ready")
		set_status("alpha/zero/z/task.md", "done")
		write("alpha/one/reason/question.unblocked.md")
		set_status("alpha/one/status/task.md", "ready")
		refresh()
		assert(vim.tbl_contains(running(), "alpha/one/working/task.md"))
		local upcoming = vim.tbl_map(function(item) return vim.fs.relpath(artifacts, item.task.path) end, auto.upcoming())
		assert(vim.deep_equal(upcoming, paused), vim.inspect(upcoming))
	]],
			{ mode }
		)
	end
)

T["the stalled term policy spares merge terms"] = function()
	child.lua([[
		init("alpha")
		mergeable("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "review")
		add()
		select_stalled_term("kill")
		select_mode("merge")
		expect_merge("alpha/one/a/task.md", "running")
		refresh()
		vim.wait(100)
		end_merge("alpha/one/a/task.md", 1)
		expect_merge("alpha/one/a/task.md", "skipped")
		refresh()
		vim.wait(100)
		assert(merge_term("alpha/one/a/task.md") ~= nil)
	]])
end

T["another session holding the auto lock keeps merges, not the stalled term policy"] = function()
	child.lua([[
		init("alpha")
		mergeable("alpha/one/m/task.md")
		add("alpha/one/m/task.md", "beta/one/b/task.md")
		local lock = vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
		vim.fn.mkdir(vim.fs.dirname(lock), "p")
		vim.fn.writefile({ tostring(vim.uv.os_getppid()) }, lock)
		select_mode("max")
		select_stalled_term("kill")
		expect_running("beta/one/b/task.md")
		assert(merge_state("alpha/one/m/task.md") == "waiting")
		set_status("beta/one/b/task.md", "review")
		expect_running()
		assert(#term_buffers() == 0)
	]])
end

return T
