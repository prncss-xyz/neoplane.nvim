local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

T["trigger_task runs the upcoming step of the given task, not the first one, as a manual start"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		local path = vim.fs.joinpath(artifacts, "alpha/one/b/task.md")
		assert(auto.trigger_task(path).path == path)
		expect_running("alpha/one/b/task.md")
		assert(#vim.fn.win_findbuf(term_buffers()[1].bufnr) == 1, "The term of the manual start is not shown")
		assert(auto.trigger_task(vim.fs.joinpath(artifacts, "alpha/one/c/task.md")) == nil)
		assert(notifications[#notifications].message == "No auto task", vim.inspect(notifications))
		expect_launched("alpha/one/b/task.md")
		config.max_parallel_flows = 2
		select_mode("max")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md")
	]])
end

T["selecting a mode or the stalled term policy uses what the artifacts hold now"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("scope")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "review")
		refresh()
		set_status("alpha/one/a/task.md", "ready")
		select_stalled_term("kill")
		expect_running("alpha/one/a/task.md")
		select_stalled_term("keep")
		set_status("alpha/one/a/task.md", "review")
		select_stalled_term("kill")
		assert(vim.wait(1000, function() return not is_active("alpha/one/a/task.md") end), "The term was not ended")
		expect_running("alpha/one/b/task.md")
		select_mode("off")
		set_status("alpha/one/b/task.md", "review")
		answer("alpha/one/b/task.md", 0)
		assert(vim.wait(1000, function() return not is_active("alpha/one/b/task.md") end, 1))
		select_mode("max")
		expect_running()
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
	]])
end

T["task files directly in the artifacts directory reach no presence step, merge queue or auto mode"] = function()
	child.lua([[
		config.task_commands = { { name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code" } } }
		write("task.md")
		write("stray.task.md")
		write("go.txt")
		write("mergeable.txt", { string.rep("a", 40) })
		auto.start()
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		finish("alpha/one/a/task.md")
		expect_running("beta/one/b/task.md")
		finish("beta/one/b/task.md")
		expect_running()
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		assert(#require("neoplane.terms.artifacts.merge_queue").entries(tasks.get()) == 0)
		assert(auto.mode() == "max" and #notifications == 0, vim.inspect(notifications))
	]])
end

T["project starts a task only in projects without any active task, in task order"] = function()
	child.lua([[
		config.max_parallel_flows = 5
		add("alpha/one/a/task.md", "alpha/two/b/task.md", "beta/one/c/task.md", "beta/one/d/task.md")
		select_mode("project")
		expect_running("alpha/one/a/task.md", "beta/one/c/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md")
		finish("alpha/one/a/task.md")
		expect_running("alpha/two/b/task.md", "beta/one/c/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md", "alpha/two/b/task.md")
	]])
end

T["max fills the cap with idle projects, then idle scopes, then any task"] = function()
	child.lua([[
		config.max_parallel_flows = 6
		config.steps[1].target = nil
		add(
			"alpha/misc/a/task.md", "alpha/misc/e/task.md", "alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/c/task.md",
			"beta/one/d/task.md", "beta/one/g/task.md"
		)
		start_manually("alpha/one/a/task.md")
		select_mode("max")
		expect_running(
			"alpha/one/a/task.md", "beta/one/d/task.md", "alpha/misc/a/task.md", "alpha/two/c/task.md", "alpha/misc/e/task.md",
			"alpha/one/b/task.md"
		)
		expect_launched("beta/one/d/task.md", "alpha/misc/a/task.md", "alpha/two/c/task.md", "alpha/misc/e/task.md", "alpha/one/b/task.md")
		set_status("alpha/two/c/task.md", "done")
		answer("alpha/two/c/task.md", 0)
		expect_running(
			"alpha/one/a/task.md", "beta/one/d/task.md", "alpha/misc/a/task.md", "alpha/misc/e/task.md", "alpha/one/b/task.md",
			"beta/one/g/task.md"
		)
	]])
end

each("off and merge start no task and continue none", { "off", "merge" }, function(mode)
	child.lua(
		[[
		table.insert(config.steps, { name = "implement", source = "plan.md", target = "done.md", command = { cmd = "read -r code; exit $code # {source}" } })
		config.max_parallel_flows = 3
		config.steps[1].command.exit_policy = "keep"
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		start_manually("alpha/one/a/task.md")
		select_mode(...)
		finish("alpha/one/a/task.md")
		expect_running()
		assert(is_active("alpha/one/a/task.md") and not is_busy("alpha/one/a/task.md"))
		expect_launched()
		select_mode("project")
		expect_running("alpha/one/a/plan.md", "beta/one/b/task.md")
	]],
		{ mode }
	)
end)

each(
	"an active task goes on with its next step at a full or exceeded cap, one step at a time",
	{ "project", "scope", "max" },
	function(mode)
		child.lua(
			[[
		config.steps[1].command.exit_policy = "keep"
		table.insert(config.steps, {
			name = "implement", source = "plan.md", target = "done.md",
			command = { cmd = "read -r code; exit $code # {source}" },
		})
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/m/task.md", "beta/one/n/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		start_manually("alpha/two/m/task.md")
		start_manually("beta/one/n/task.md")
		write("alpha/one/a/plan.md")
		refresh()
		expect_running("alpha/one/a/task.md", "alpha/two/m/task.md", "beta/one/n/task.md")
		answer("alpha/one/a/task.md", 0)
		expect_running("alpha/one/a/plan.md", "alpha/two/m/task.md", "beta/one/n/task.md")
		finish("alpha/two/m/task.md")
		expect_running("alpha/one/a/plan.md", "alpha/two/m/plan.md", "beta/one/n/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/a/task.md", "alpha/two/m/task.md")
		write("alpha/one/a/done.md")
		answer("alpha/one/a/plan.md", 0)
		expect_running("alpha/two/m/plan.md", "beta/one/n/task.md")
		assert(#term_buffers() == 5 and occupied() == 3, occupied())
	]],
			{ mode }
		)
	end
)

local confirmations = {}
for _, mode in ipairs({ "project", "scope", "max" }) do
	for _, killer in ipairs({ "keep", "kill" }) do
		table.insert(confirmations, { mode, killer })
	end
end

T["auto mode never asks to confirm, manual starts do and presence triggers do not"] =
	MiniTest.new_set({ parametrize = confirmations })

T["auto mode never asks to confirm, manual starts do and presence triggers do not"]["test"] = function(mode, killer)
	child.lua(
		[[
		local mode, killer = ...
		local prompts = 0
		vim.ui.input = function() prompts = prompts + 1 end
		config.steps[1].command.confirm = true
		config.task_commands = {
			{ name = "watch", source = "task.md", auto = { "go.txt" }, command = { confirm = true, cmd = "cat # {source}" } },
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md", "alpha/one/d/task.md")
		select_stalled_term(killer)
		select_mode(mode)
		expect_running("alpha/one/a/task.md")
		write("alpha/one/c/go.txt")
		refresh()
		auto.check(tasks.get())
		expect_running("alpha/one/a/task.md", "alpha/one/c/task.md")
		assert(prompts == 0)
		write("alpha/one/a/plan.md")
		refresh()
		assert(auto.trigger_next().path:find("alpha/one/b/task.md", 1, true))
		assert(prompts == 1)
		auto.trigger_task(vim.fs.joinpath(artifacts, "alpha/one/d/task.md"))
		assert(prompts == 2)
		start_manually("alpha/one/c/task.md")
		assert(prompts == 3)
		expect_running("alpha/one/a/task.md", "alpha/one/c/task.md")
	]],
		{ mode, killer }
	)
end

each(
	"a deferred auto launch does not ask to confirm whatever the mode became",
	{ "off", "merge", "max" },
	function(final)
		child.lua(
			[[
		local prompts = 0
		vim.ui.input = function() prompts = prompts + 1 end
		config.steps[1].command.confirm = true
		local ensure_project = require("neoplane.git").ensure_project
		local resume
		replace("neoplane.git", "ensure_project", function(project, callback)
			resume = function() ensure_project(project, callback) end
		end)
		add("alpha/one/a/task.md")
		select_mode("scope")
		assert(vim.wait(1000, function() return resume ~= nil end))
		select_mode(...)
		resume()
		expect_running("alpha/one/a/task.md")
		assert(prompts == 0)
	]],
			{ final }
		)
	end
)
T["nothing starts once Neovim exits"] = function()
	local evidence = vim.fn.tempname()
	child.lua(
		[[
		local evidence = ...
		table.insert(config.steps, { name = "present", auto = { "ready.md" }, source = "task.md", command = { cmd = "cat" } })
		auto.start()
		select_mode("project")
		vim.wait(100)
		vim.api.nvim_create_autocmd("VimLeavePre", {
			callback = function()
				add("one/a/task.md", "two/a/task.md")
				write("two/a/plan.md")
				write("two/a/ready.md")
				refresh()
				auto.wake()
				vim.wait(300)
				vim.fn.writefile(vim.list_extend({ "launched:" }, launched), evidence)
			end,
		})
	]],
		{ evidence }
	)
	child.api_notify.nvim_command("qall!")
	assert(vim.fn.jobwait({ child.job.id }, 10000)[1] ~= -1)
	child.restart({ "-u", "NONE" })
	child.lua("root = vim.fn.tempname()")
	assert.same({ "launched:" }, vim.fn.readfile(evidence))
end

return T
