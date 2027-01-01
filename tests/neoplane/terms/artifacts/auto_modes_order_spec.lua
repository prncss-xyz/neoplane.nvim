local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T, each = setup.child, setup.T, setup.each

local fixture = [[
	local make_later_directory = dofile("tests/neoplane/make_later_directory.lua")
	local function step(name, source)
		return {
			name = name, source = source, target = name .. ".done",
			command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" },
		}
	end
	config.steps = { step("first", "first.txt"), step("second", "second.txt"), step("unsourced") }
	---Create a task directory later than every other one, with these files and frontmatter lines.
	function make(path, files, frontmatter)
		make_later_directory(vim.fs.joinpath(artifacts, path))
		vim.fn.mkdir(checkout(vim.split(path, "/")[1]), "p")
		local lines = { "---" }
		vim.list_extend(lines, frontmatter or {})
		write(path .. "/task.md", vim.list_extend(lines, { "---" }))
		for _, name in ipairs(files or {}) do write(path .. "/" .. name) end
	end
	function launched_tasks() return vim.tbl_map(vim.fs.dirname, launched) end
	function upcoming()
		return vim.tbl_map(function(item) return table.concat(item.task.parts, "/") end, auto.upcoming())
	end
	function expect_launched_tasks(...)
		local expected = { ... }
		vim.wait(3000, function() return #launched >= #expected end, 5)
		refresh()
		vim.wait(60)
		assert(vim.deep_equal(launched_tasks(), expected), vim.inspect({ launched_tasks(), notifications }))
	end
	---Check that these tasks start one after the other, each once the one before is done.
	function expect_one_by_one(...)
		for index, expected in ipairs({ ... }) do
			assert(vim.wait(3000, function() return #launched >= index and #running() == 1 end, 5), vim.inspect({ expected, launched, notifications }))
			assert(launched_tasks()[index] == expected, vim.inspect(launched))
			local path = running()[1]
			set_status(expected .. "/task.md", "done")
			refresh()
			answer(path, 0)
			assert(vim.wait(3000, function() return not vim.tbl_contains(running(), path) end, 5))
		end
		expect_running()
		assert(#launched == select("#", ...), vim.inspect(launched))
	end
]]

local every_mode = { "project", "scope", "max", "isolate" }

each("among equal preferences, the later eligible step, the priority, then the age decide", every_mode, function(mode)
	child.lua(fixture .. [[
		make("alpha/one/0-unranked", {}, { "isolate: " .. ..., "priority: 9" })
		make("alpha/one/c-old", { "first.txt" }, { "isolate: " .. ... })
		make("alpha/one/b-new", { "first.txt" }, { "isolate: " .. ... })
		make("alpha/one/d-priority", { "first.txt" }, { "isolate: " .. ..., "priority: 1" })
		make("alpha/one/e-step", { "second.txt" }, { "isolate: " .. ..., "priority: -5" })
	]], { tostring(mode == "isolate") })
	child.lua(
		[[
		select_mode(...)
		expect_one_by_one("alpha/one/e-step", "alpha/one/d-priority", "alpha/one/c-old", "alpha/one/b-new", "alpha/one/0-unranked")
	]],
		{ mode }
	)
end)

T["tasks without a creation time tie on age and start by plain comparison of their paths"] = function()
	child.lua(fixture .. [[
		local fs_stat = vim.uv.fs_stat
		vim.uv.fs_stat = function(path, callback)
			local function without_creation(err, stat)
				if stat then stat.birthtime = { sec = 0, nsec = 0 } end
				return err, stat
			end
			if callback then
				return fs_stat(path, function(...) callback(without_creation(...)) end)
			end
			return fs_stat(path)
		end
		make("alpha/one/a")
		make("alpha/one/2 x")
		make("alpha/one/10 x")
		select_mode("max")
		expect_one_by_one("alpha/one/10 x", "alpha/one/2 x", "alpha/one/a")
	]])
end

each(
	"active tasks, idle projects, then idle scopes come before task order, except in isolate",
	every_mode,
	function(mode)
		child.lua(fixture .. [[
		local mode = ...
		local isolate = "isolate: " .. tostring(mode == "isolate")
		config.max_parallel_flows = 9
		config.steps[1].command.exit_policy = "keep"
		make("beta/one/idle-project", {}, { isolate, "priority: -8" })
		make("alpha/one/active", { "first.txt" }, { isolate, "priority: -9" })
		make("alpha/two/idle-scope", { "first.txt" }, { isolate })
		make("alpha/one/best", { "second.txt" }, { isolate, "priority: 9" })
		refresh()
		start_manually("alpha/one/active/first.txt")
		expect_running("alpha/one/active/first.txt")
		write("alpha/one/active/first.done")
		answer("alpha/one/active/first.txt", 0)
		expect_running()
		assert(is_active("alpha/one/active/task.md") and not is_busy("alpha/one/active/task.md"))
		select_mode(mode)
		expect_launched_tasks(unpack(({
			project = { "alpha/one/active", "beta/one/idle-project" },
			scope = { "alpha/one/active", "beta/one/idle-project", "alpha/two/idle-scope" },
			max = { "alpha/one/active", "beta/one/idle-project", "alpha/two/idle-scope", "alpha/one/best" },
			isolate = { "alpha/one/best" },
		})[mode]))
	]], { mode })
	end
)

each(
	"a parent waits for the subtasks that could start, at any depth and whatever their rank",
	every_mode,
	function(mode)
		child.lua(fixture .. [[
		local isolate = "isolate: " .. tostring(... == "isolate")
		make("alpha/one/top", { "second.txt" }, { isolate, "priority: 9" })
		make("alpha/one/top/parent", { "second.txt" }, { isolate, "priority: 8" })
		make("alpha/one/other", { "first.txt" }, { isolate })
		make("alpha/one/top/parent/folder/child", {}, { isolate, "priority: -9" })
		select_mode(...)
		expect_one_by_one("alpha/one/other", "alpha/one/top/parent/folder/child", "alpha/one/top/parent", "alpha/one/top")
	]], { mode })
	end
)

T["a parent waits even when its scope is idle and that of its subtask is not"] = function()
	child.lua(fixture .. [[
		config.max_parallel_flows = 2
		make("alpha", { "second.txt" })
		make("alpha/one/child")
		make("alpha/one/running")
		refresh()
		start_manually("alpha/one/running/task.md")
		select_mode("max")
		expect_launched_tasks("alpha/one/child")
		config.max_parallel_flows = 3
		refresh()
		expect_launched_tasks("alpha/one/child", "alpha")
	]])
end

each("a subtask that cannot start does not hold its parent", {
	"blocked",
	"review",
	"done",
	"dismissed",
	"running",
	"without step",
	"refused",
	"held",
	"isolated",
	"not admitted",
}, function(kind)
	child.lua(fixture .. [[
		local kind = ...
		local parent, sub = "alpha/one/parent", "alpha/one/parent/sub"
		if kind == "not admitted" then parent, sub = "alpha", "alpha/one/sub" end
		config.max_parallel_flows = 3
		make(parent)
		make(sub, kind == "refused" and { "first.txt" } or {}, { kind == "isolated" and "isolate: true" or nil })
		local before = {}
		if kind == "blocked" then
			write(sub .. "/x.access.blocked.md")
		elseif kind == "review" or kind == "done" then
			set_status(sub .. "/task.md", kind)
		elseif kind == "without step" then
			write(sub .. "/unsourced.done")
		elseif kind == "running" then
			refresh()
			start_manually(sub .. "/task.md")
		elseif kind == "not admitted" then
			make("alpha/one/running")
			refresh()
			start_manually("alpha/one/running/task.md")
		elseif kind == "held" then
			config.steps[3].command = nil
			config.steps[3].on_success = function() end
			before = { sub }
		elseif kind == "dismissed" then
			config.max_parallel_flows = 1
			refresh()
			select_mode("max")
			expect_running(sub .. "/task.md")
			kill(sub .. "/task.md")
			before = { sub }
		elseif kind == "refused" then
			config.steps[3].source = "task.md"
			write(parent .. "/task.md", { "---", "approved: true", "---" })
			local paths = require("neoplane.terms.artifacts.paths")
			for _, name in ipairs({ "left", "right" }) do
				local directory = vim.fs.joinpath(projects, "alpha", name)
				vim.fn.mkdir(directory, "p")
				git(directory, "init", "-q", "-b", name)
				paths.link(directory, vim.fs.joinpath(artifacts, sub), vim.fs.joinpath(artifacts, sub, "first.txt"))
			end
		end
		refresh()
		select_mode(kind == "not admitted" and "scope" or "max")
		table.insert(before, parent)
		expect_launched_tasks(unpack(before))
		assert(auto.is_enabled(), vim.inspect(notifications))
	]], { kind })
end)

each("a parent that is already active continues, except in isolate", every_mode, function(mode)
	child.lua(fixture .. [[
		local mode = ...
		local isolate = "isolate: " .. tostring(mode == "isolate")
		config.max_parallel_flows = 9
		config.steps[1].command.exit_policy = "keep"
		make("alpha/one/parent", { "first.txt" }, { isolate })
		make("alpha/one/parent/sub", { "second.txt" }, { isolate, "priority: 9" })
		refresh()
		start_manually("alpha/one/parent/first.txt")
		expect_running("alpha/one/parent/first.txt")
		write("alpha/one/parent/first.done")
		answer("alpha/one/parent/first.txt", 0)
		expect_running()
		select_mode(mode)
		expect_launched_tasks(unpack(({
			project = { "alpha/one/parent" },
			scope = { "alpha/one/parent" },
			max = { "alpha/one/parent", "alpha/one/parent/sub" },
			isolate = { "alpha/one/parent/sub" },
		})[mode]))
	]], { mode })
end)

each(
	"a parent can be started by hand while a subtask could start",
	{ "off", "merge", "project", "scope", "max", "isolate" },
	function(mode)
		child.lua(fixture .. [[
		make("alpha/one/parent", {}, { "priority: 9" })
		make("alpha/one/parent/sub")
		make("beta/one/running")
		refresh()
		start_manually("beta/one/running/task.md")
		select_mode(...)
		refresh()
		auto.trigger_task(vim.fs.joinpath(artifacts, "alpha/one/parent/task.md"))
		expect_launched_tasks("alpha/one/parent")
		expect_running("alpha/one/parent/task.md", "beta/one/running/task.md")
	]], { mode })
	end
)

T["upcoming steps follow task order with each parent after its subtasks, and the first one is triggered"] = function()
	child.lua(fixture .. [[
		for path, priority in pairs({
			["alpha/one/top"] = 10, ["alpha/one/top/parent"] = 9, ["alpha/one/late/sub"] = 8,
			["alpha/one/top/parent/a"] = 5, ["alpha/one/x"] = 4, ["alpha/one/top/parent/b"] = 3,
			["alpha/one/y"] = 2, ["alpha/one/late"] = 1, ["beta/one/idle"] = -1,
		}) do
			make(path, {}, { "priority: " .. priority })
		end
		make("alpha/one/running", {}, { "priority: -2" })
		refresh()
		start_manually("alpha/one/running/task.md")
		assert(vim.deep_equal(upcoming(), {
			"alpha/one/late/sub", "alpha/one/top/parent/a", "alpha/one/x", "alpha/one/top/parent/b", "alpha/one/top/parent",
			"alpha/one/top", "alpha/one/y", "alpha/one/late", "beta/one/idle", "alpha/one/running",
		}), vim.inspect(upcoming()))
		auto.trigger_next()
		expect_launched_tasks("alpha/one/late/sub")
	]])
end

T["a saved priority changes the next choice"] = function()
	child.lua(fixture .. [[
		make("alpha/one/a")
		make("alpha/one/b")
		refresh()
		assert(vim.deep_equal(upcoming(), { "alpha/one/a", "alpha/one/b" }), vim.inspect(upcoming()))
		write("alpha/one/b/task.md", { "---", "priority: 1", "---" })
		assert(vim.wait(3000, function() return upcoming()[1] == "alpha/one/b" end, 20), vim.inspect(upcoming()))
		select_mode("max")
		expect_launched_tasks("alpha/one/b")
	]])
end

T["steps started by a file and the lists to pick a task from compare the paths as plain text, without task order"] = function()
	child.lua(fixture .. [[
		config.max_parallel_auto_steps = 1
		config.task_commands = { {
			name = "watch", source = "task.md", auto = { "go.txt" }, target = "watch.done",
			command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" },
		} }
		make("alpha/one/2 x", { "go.txt", "second.txt" }, { "priority: 9" })
		make("alpha/one/10 x", { "go.txt" })
		auto.start()
		refresh()
		expect_launched_tasks("alpha/one/10 x")
		answer("alpha/one/10 x/task.md", 0)
		expect_launched_tasks("alpha/one/10 x", "alpha/one/2 x")
		local listed = vim.tbl_map(function(task) return task.parts[3] end, require("neoplane.task_panel").list_tasks())
		assert(vim.deep_equal(listed, { "10 x", "2 x" }), vim.inspect(listed))
	]])
end

T["the first enabled step runs, whatever step gives the task its place"] = function()
	child.lua(fixture .. [[
		make("alpha/one/a", { "first.txt" }, { "priority: 9" })
		make("alpha/one/b", { "first.txt", "second.txt" })
		select_mode("max")
		expect_running("alpha/one/b/first.txt")
		expect_launched("alpha/one/b/task.md")
	]])
end

T["a refused step keeps giving its task its place for the rest of the pass"] = function()
	child.lua(fixture .. [[
		config.max_parallel_flows = 2
		make("alpha/one/a", { "first.txt" })
		make("alpha/one/b", { "second.txt" })
		local run = commands.run
		local attempts = {}
		commands.run = function(definition)
			table.insert(attempts, vim.fs.basename(vim.fs.dirname(definition.task_path)) .. " " .. definition.step_label)
			if definition.step_label == "second" then
				return commands.refuse(definition, "refused by the test")
			end
			return run(definition)
		end
		refresh()
		select_mode("max")
		expect_launched_tasks("alpha/one/b", "alpha/one/a")
		assert(vim.deep_equal(vim.list_slice(attempts, 1, 3), { "b second", "b unsourced", "a first" }), vim.inspect(attempts))
	]])
end

T["a step that cannot be ranked does not count, stop auto mode or change the step that runs"] = function()
	child.lua(fixture .. [[
		table.insert(config.steps, { name = "document", source = "document.md", command = "true" })
		table.insert(config.steps, { name = "invalid", source = "first.txt", command = 5 })
		make("alpha/one/unknown", { "second.txt" }, { "priority: 9" })
		make("alpha/one/partly", { "first.txt", "second.txt" })
		make("alpha/one/malformed", { "first.txt" })
		write("alpha/one/malformed/document.md", { "---", "approved: true", "extra: [", "---" })
		make("alpha/one/sound", { "first.txt" }, { "priority: 1" })
		refresh()
		local is_enabled = commands.is_enabled
		commands.is_enabled = function(opts)
			if opts.step.name == "second" and not opts.selection then error("sentinel failure") end
			return is_enabled(opts)
		end
		config.auto_panel.keybindings = {}
		require("neoplane.auto_panel").toggle()
		local lines = vim.api.nvim_buf_get_lines(0, 3, 7, false)
		assert(vim.deep_equal(lines, {
			"  alpha/one/sound  first  → main", "  alpha/one/partly  first  → main", "  alpha/one/malformed  first  → main",
			"  alpha/one/unknown  second  → main",
		}), vim.inspect(lines))
		select_mode("max")
		expect_one_by_one("alpha/one/sound", "alpha/one/partly", "alpha/one/malformed", "alpha/one/unknown")
		assert(auto.is_enabled() and #notifications == 0, vim.inspect(notifications))
	]])
end

each(
	"a choice made while tasks are ranked replaces the pass",
	{ "off", "merge", "project", "isolate", "limit" },
	function(choice)
		child.lua(fixture .. [[
		local choice = ...
		config.max_parallel_flows = 3
		make("alpha/one/a")
		make("alpha/one/b")
		make("alpha/one/c", {}, { "isolate: true" })
		refresh()
		local eligibility = commands.eligibility
		commands.eligibility = function(...)
			local rank = eligibility(...)
			return function(task)
				if choice then
					local made = choice
					choice = nil
					if made == "limit" then
						vim.ui.input = function(_, callback) callback("1") end
						auto.input_max_parallel_flows()
					else
						select_mode(made)
					end
					vim.wait(300)
				end
				return rank(task)
			end
		end
		select_mode("max")
		assert(vim.wait(3000, function() return choice == nil end, 5))
		expect_launched_tasks(unpack(({
			off = {}, merge = {}, project = { "alpha/one/a" }, isolate = { "alpha/one/c" }, limit = { "alpha/one/a" },
		})[...]))
		assert(#notifications == 0, vim.inspect(notifications))
	]], { choice })
	end
)

T["auto mode stopping while tasks are ranked starts nothing more"] = function()
	child.lua(fixture .. [[
		config.max_parallel_flows = 3
		make("alpha/one/a", {}, { "priority: 1" })
		make("alpha/one/b")
		local give_up
		middleware("slow", function(_, continue)
			give_up = function() continue(nil, "boom") end
		end)
		refresh()
		local eligibility = commands.eligibility
		commands.eligibility = function(...)
			if give_up then give_up() end
			return eligibility(...)
		end
		select_mode("max")
		assert(vim.wait(3000, function() return not auto.is_enabled() end, 5))
		expect_launched_tasks("alpha/one/a")
	]])
end

return T
