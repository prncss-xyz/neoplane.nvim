local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				root = vim.fn.tempname()
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
				vim.fn.mkdir(artifacts, "p")
				succeeded = {}
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = artifacts },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					max_parallel_flows = 1,
					on_status = function() end,
					term_panel = { width = 40, keybindings = {} },
					auto_panel = { width = 40, keybindings = {} },
					git_status_icons = {},
					open_files_do_not_replace_types = {},
					tasks = {
						default_status = "ready",
						status = {
							{ name = "ready" },
							{ name = "blocked" },
							{ name = "ongoing" },
							{ name = "review" },
							{ name = "done" },
						},
						blocking = { status = "blocked", unblock = { "done" } },
					},
					steps = {
						{
							name = "plan",
							source = "task.md",
							target = "plan.md",
							command = { cmd = "read -r code; exit $code # {source}" },
							on_success = function(vars) table.insert(succeeded, vars.name) end,
						},
					},
				})
				require("neoplane.helpers.frontmatter").update = function() end
				config = require("neoplane.config")
				auto = require("neoplane.terms.artifacts.auto")
				tasks = require("neoplane.terms.artifacts.tasks")
				terms = require("neoplane.terms")
				commands = require("neoplane.terms.artifacts.commands")
				notifications = {}
				vim.notify = function(message, level)
					table.insert(notifications, { message = message, level = level })
				end
				launched = {}
				local run = commands.run
				commands.run = function(definition)
					table.insert(launched, vim.fs.relpath(artifacts, definition.task_path))
					run(definition)
				end
				function write(path, lines)
					local file = vim.fs.joinpath(artifacts, path)
					vim.fn.mkdir(vim.fs.dirname(file), "p")
					vim.fn.writefile(lines or {}, file)
				end
				function delete(path)
					assert(vim.fn.delete(vim.fs.joinpath(artifacts, path)) == 0)
				end
				function refresh()
					local done = false
					tasks.refresh(function() done = true end)
					assert(vim.wait(3000, function() return done end, 5), "The index did not refresh")
				end
				function add(...)
					for _, path in ipairs({ ... }) do
						write(path)
						vim.fn.mkdir(vim.fs.joinpath(projects, vim.split(path, "/")[1], "main"), "p")
					end
					refresh()
				end
				function contents(path)
					local result = {}
					for name in vim.fs.dir(vim.fs.joinpath(artifacts, path)) do
						result[name] = vim.fn.readfile(vim.fs.joinpath(artifacts, path, name))
					end
					return result
				end
				function set_status(path, status)
					write(path, { "---", "status: " .. status, "---" })
				end
				function select_mode(mode)
					local select = vim.ui.select
					vim.ui.select = function(_, _, callback) callback(mode) end
					auto.auto_trigger_next()
					vim.ui.select = select
				end
				function term_buffers()
					local result = {}
					for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
						local path = vim.bo[bufnr].buftype == "terminal"
							and vim.api.nvim_buf_get_name(bufnr):match('# "(.*)"$')
						if path then
							table.insert(result, { bufnr = bufnr, path = vim.fs.relpath(artifacts, vim.fs.normalize(path)) })
						end
					end
					return result
				end
				function running()
					local result = {}
					for _, term in ipairs(term_buffers()) do
						if vim.fn.jobwait({ vim.bo[term.bufnr].channel }, 0)[1] == -1 then
							table.insert(result, term.path)
						end
					end
					table.sort(result)
					return result
				end
				function expect_running(...)
					local expected = { ... }
					table.sort(expected)
					local function same() return vim.deep_equal(running(), expected) end
					local reached = vim.wait(3000, same, 10)
					refresh()
					local kept = reached and not vim.wait(60, function() return not same() end, 10)
					assert(kept, vim.inspect({ expected = expected, running = running(), notifications = notifications }))
				end
				function expect_launched(...)
					assert(vim.deep_equal(launched, { ... }), vim.inspect(launched))
				end
				function answer(path, code)
					for _, term in ipairs(term_buffers()) do
						if term.path == path then
							vim.api.nvim_chan_send(vim.bo[term.bufnr].channel, code .. "\n")
						end
					end
				end
				function finish(path)
					write(vim.fs.joinpath(vim.fs.dirname(path), "plan.md"))
					answer(path, 0)
				end
				function checkout(project) return vim.fs.joinpath(projects, project, "main") end
				function start_manually(path, hidden)
					local file = vim.fs.joinpath(artifacts, path)
					local cwd = checkout(vim.split(path, "/")[1])
					local definition = commands.for_file({ cwd = cwd, file = file, steps = config.steps })[1]
					definition.hidden = hidden ~= false
					run(definition)
				end
				function is_active(path)
					return require("neoplane.terms.artifacts.active").has(vim.fs.joinpath(artifacts, path))
				end
				replaced = {}
				function replace(module, name, value)
					local loaded = require(module)
					local original = loaded[name]
					loaded[name] = value
					table.insert(replaced, function() loaded[name] = original end)
				end
				function middleware(name, callback)
					package.loaded["neoplane.middlewares." .. name] = callback
					table.insert(config.middlewares, name)
				end
				function expect_stopped(reason)
					assert(vim.wait(3000, function() return not auto.is_enabled() end), "Auto mode stayed on")
					vim.wait(100)
					local stopped = vim.tbl_filter(function(item)
						return item.message:find("Auto mode stopped: step plan of .*: .*" .. reason) ~= nil
					end, notifications)
					assert(#stopped == 1 and stopped[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

local function each(name, values, body)
	T[name] = MiniTest.new_set({ parametrize = vim.tbl_map(function(value)
		return { value }
	end, values) })
	T[name]["test"] = body
end

T["the picker offers every mode, keeps the mode when cancelled and applies a deferred choice"] = function()
	child.lua([[
		local offered, choose
		vim.ui.select = function(items, _, callback)
			offered, choose = items, callback
		end
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function expect_mode(mode, enabled)
			assert(auto.mode() == mode and auto.is_enabled() == enabled, auto.mode())
			local function header()
				return vim.api.nvim_buf_get_lines(panel, 0, 1, false)[1]
			end
			assert(vim.wait(1000, function() return header() == "auto mode: " .. mode end), header())
		end
		expect_mode("off", false)
		auto.auto_trigger_next()
		assert(vim.deep_equal(offered, { "off", "series", "night", "max" }), vim.inspect(offered))
		choose(nil)
		expect_mode("off", false)
		for _, mode in ipairs({ "series", "night", "max" }) do
			local previous = auto.mode()
			auto.auto_trigger_next()
			assert(auto.mode() == previous)
			vim.schedule(function() choose(mode) end)
			assert(vim.wait(1000, function() return auto.mode() == mode end))
			expect_mode(mode, true)
			auto.auto_trigger_next()
			choose(nil)
			expect_mode(mode, true)
		end
		auto.auto_trigger_next()
		choose("off")
		expect_mode("off", false)
	]])
end

each("fills one slot per scope, unoccupied projects first, within the cap", { "series", "night" }, function(mode)
	child.lua(
		[[
		config.max_parallel_flows = 4
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/a/task.md", "gamma/one/a/task.md", "alpha/two/c/task.md")
		add("alpha/three/d/task.md")
		expect_running("alpha/one/a/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md", "alpha/two/c/task.md", "beta/one/a/task.md", "gamma/one/a/task.md")
	]],
		{ mode }
	)
end)

each("starts a new task even when its new scope was already scanned", { "series", "night", "max" }, function(mode)
	child.lua(
		[[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		local scope = artifacts .. "/alpha/two"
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
		config.queries = { default = "name-task" }
		config.tasks.create_task_name = "{input}"
		local name_task
		local system = vim.system
		vim.system = function(cmd, opts, callback)
			if cmd[1] == "name-task" then
				name_task = callback
			else
				return system(cmd, opts, callback)
			end
		end
		require("neoplane.harness").create_artifact("New task", "task.md", checkout("alpha"), scope, "ready")
		assert(name_task)
		assert(vim.wait(3000, function() return complete_scan ~= nil end, 10), "The new scope was not scanned")
		name_task({ code = 0, stdout = "b", stderr = "" })
		vim.system = system
		assert(vim.wait(3000, function() return vim.fn.filereadable(scope .. "/b/task.md") == 1 end, 10))
		complete_scan()
		expect_running("alpha/one/a/task.md", "alpha/two/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/two/b/task.md")
	]],
		{ mode }
	)
end)

T["leaves slots free when every scope is taken, stays on when idle and resumes with new work"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		assert(auto.auto_status() == "waiting for task alpha/one/a", auto.auto_status())
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md")
		finish("alpha/one/b/task.md")
		expect_running()
		assert(auto.mode() == "series" and auto.auto_status() == "waiting for new tasks", auto.auto_status())
		add("alpha/one/c/task.md")
		expect_running("alpha/one/c/task.md")
	]])
end

T["series releases a completed task's slot when its live terminal is killed with the auto panel open"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		local function shows(expected)
			local lines = vim.api.nvim_buf_get_lines(panel, 0, -1, false)
			return vim.tbl_contains(lines, expected)
		end
		assert(vim.wait(1000, function() return shows("●   a  plan  → main") end))
		local bufnr = term_buffers()[1].bufnr
		vim.v.errmsg = ""
		write("alpha/one/a/plan.md")
		terms.kill_in_dir(checkout("alpha"))
		assert(vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(bufnr) end))
		assert(vim.v.errmsg == "", vim.v.errmsg)
		expect_running("alpha/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(not is_active("alpha/one/a/task.md") and auto.mode() == "series")
		assert(vim.wait(1000, function() return shows("●   b  plan  → main") end))
		assert(not shows("●   a  plan  → main"))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["misc and tasks stored without a scope share one slot of their project"] = function()
	child.lua([[
		config.steps[1].target = nil
		config.max_parallel_flows = 8
		add("alpha/one.task.md", "alpha/three.task.md", "alpha/misc/a/task.md", "alpha/misc/b.task.md", "alpha/task.md", "alpha/one/c/task.md", "alpha/one/d.task.md", "beta/misc/a/task.md")
		select_mode("series")
		assert(vim.wait(3000, function() return #running() == 3 end, 10), vim.inspect(running()))
		refresh()
		vim.wait(60)
		local slots = {}
		for _, path in ipairs(running()) do
			local slot = vim.startswith(path, "alpha/one/") and "alpha one"
				or vim.startswith(path, "alpha/") and "alpha unscoped"
				or "beta unscoped"
			slots[slot] = (slots[slot] or 0) + 1
		end
		assert(vim.deep_equal(slots, { ["alpha one"] = 1, ["alpha unscoped"] = 1, ["beta unscoped"] = 1 }), vim.inspect(running()))
	]])
end

T["max fills the cap with several tasks of one scope, unoccupied projects first"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md", "beta/one/a/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/a/task.md", "alpha/one/b/task.md")
	]])
end

each(
	"manual tasks lower their project's priority without taking a slot, and never start twice",
	{ "series", "max" },
	function(mode)
		child.lua(
			[[
		config.max_parallel_flows = 2
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		start_manually("alpha/one/a/task.md")
		expect_running("alpha/one/a/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		expect_launched("beta/one/a/task.md", "alpha/one/b/task.md")
	]],
			{ mode }
		)
	end
)

local pauses = {
	review = {
		pause = [[set_status("alpha/one/a/task.md", "review")]],
		resume = [[set_status("alpha/one/a/task.md", "ready")]],
	},
	reason = {
		pause = [[write("alpha/one/a/question.blocked.md")]],
		resume = [[write("alpha/one/a/question.unblocked.md")]],
	},
	dependency = {
		pause = [[write("alpha/one/a/task.md", { "---", "status: ongoing", "dependencies: alpha/zero/z/task.md", "---" })]],
		resume = [[set_status("alpha/zero/z/task.md", "done")]],
	},
}

each("series keeps the term and the slot of a paused task", { "review", "reason", "dependency" }, function(kind)
	child.lua([[set_status("alpha/zero/z/task.md", "review")]])
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
	]])
	child.lua(pauses[kind].pause)
	child.lua([[
		refresh()
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md")
	]])
end)

T["night and max end the term of a paused task, refill its slot and take the task again once it clears"] =
	MiniTest.new_set({
		parametrize = {
			{ "night", "review" },
			{ "night", "reason" },
			{ "night", "dependency" },
			{ "max", "review" },
		},
	})

T["night and max end the term of a paused task, refill its slot and take the task again once it clears"]["test"] = function(
	mode,
	kind
)
	child.lua(
		[[
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=working\\033\\\\'; read -r code; exit $code # {source}",
			osc_status = true,
		}
		set_status("alpha/zero/z/task.md", "review")
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		assert(vim.wait(1000, terms.has_working), "The agent did not report working")
	]],
		{ mode }
	)
	child.lua(pauses[kind].pause)
	child.lua([[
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
	child.lua(pauses[kind].resume)
	child.lua([[
		expect_running("alpha/one/a/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/a/task.md")
	]])
end

T["night leaves manual and presence-triggered terms of paused tasks alone"] = function()
	child.lua([[
		config.task_commands = {
			{ name = "watch", source = "task.md", auto = { "go.txt" }, command = { cmd = "read -r code; exit $code # {source}" } },
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md")
		write("alpha/one/b/go.txt")
		refresh()
		start_manually("alpha/one/a/task.md")
		auto.check(tasks.get())
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("night")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md")
		set_status("alpha/one/a/task.md", "review")
		set_status("alpha/one/b/task.md", "review")
		refresh()
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md")
	]])
end

each("entering night or max ends the terms series retained, including finished ones", { "night", "max" }, function(mode)
	child.lua(
		[[
		config.max_parallel_flows = 2
		add("alpha/one/a/task.md", "alpha/two/b/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md", "alpha/two/b/task.md")
		set_status("alpha/one/a/task.md", "review")
		set_status("alpha/two/b/task.md", "review")
		finish("alpha/two/b/task.md")
		refresh()
		expect_running("alpha/one/a/task.md")
		assert(#term_buffers() == 2)
		select_mode(...)
		assert(vim.wait(2000, function() return #term_buffers() == 0 end), vim.inspect(term_buffers()))
		assert(#notifications == 0, vim.inspect(notifications))
	]],
		{ mode }
	)
end)

T["switching modes drains excess terms, and off keeps them counted"] = function()
	child.lua([[
		config.max_parallel_flows = 3
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md", "alpha/one/d/task.md", "beta/one/a/task.md", "beta/two/b/task.md")
		select_mode("max")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		select_mode("off")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/a/task.md")
		config.max_parallel_flows = 2
		select_mode("series")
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
	"series keeps the slot and scope of an exited paused term until it is closed, killed or its task resumes",
	{ "closed", "killed", "resumed" },
	function(release)
		child.lua(
			[[
		config.max_parallel_flows = 2
		config.steps[1].command = {
			cmd = "read -r code; printf -- '---\\nstatus: review\\n---\\n' > {source}; exit $code # {source}",
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "beta/one/c/task.md", "beta/two/d/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md", "beta/one/c/task.md")
		answer("alpha/one/a/task.md", 0)
		expect_running("beta/one/c/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md")
		assert(auto.auto_status():find("alpha/one/a", 1, true), auto.auto_status())
		local release = ...
		if release == "resumed" then
			set_status("alpha/one/a/task.md", "ready")
			expect_running("alpha/one/a/task.md", "beta/one/c/task.md")
			expect_launched("alpha/one/a/task.md", "beta/one/c/task.md", "alpha/one/a/task.md")
			return
		end
		if release == "killed" then
			terms.kill_in_dir(checkout("alpha"))
		else
			vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
		end
		expect_running("alpha/one/b/task.md", "beta/one/c/task.md")
		set_status("alpha/one/a/task.md", "ready")
		finish("alpha/one/b/task.md")
		expect_running("beta/one/c/task.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running("alpha/one/a/task.md", "beta/one/c/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/c/task.md", "alpha/one/b/task.md", "alpha/one/a/task.md")
	]],
			{ release }
		)
	end
)

local dismissals = {}
for _, mode in ipairs({ "series", "night", "max" }) do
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
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		vim.v.errmsg = ""
		if action == "kill_in_dir" then
			terms.kill_in_dir(checkout("alpha"))
		elseif action == "off" then
			select_mode("off")
			vim.cmd("bdelete! " .. term_buffers()[1].bufnr)
			expect_running()
			select_mode("series")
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
for _, mode in ipairs({ "series", "night", "max" }) do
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
		select_mode("night")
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

T["a restart that loses to a kill keeps its dismissal"] = function()
	child.lua([[
		middleware("report", function(item)
			if item.auto_launch then
				item.on_failure = function() terms.restart({ cwd = checkout("alpha") }) end
			end
			return item
		end)
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]])
end

T["a restart after a kill starts the term again and dismisses nothing"] = function()
	child.lua([[
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		local channel = vim.bo[term_buffers()[1].bufnr].channel
		local killed = false
		config.on_status = function()
			if not killed then
				killed = true
				terms.kill_in_dir(checkout("alpha"))
				terms.restart({ cwd = checkout("alpha") })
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
			select_mode("series")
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

each("only a user removing a worktree dismisses the task of a term in it", { "merge", "removal" }, function(action)
	child.lua(
		[[
		local action = ...
		local function git(cwd, ...)
			local output = vim.fn.system({ "git", "-C", cwd, ... })
			assert(vim.v.shell_error == 0, output)
			return vim.trim(output)
		end
		vim.fn.mkdir(checkout("alpha"), "p")
		git(checkout("alpha"), "init", "-q", "-b", "main")
		git(checkout("alpha"), "-c", "user.name=x", "-c", "user.email=x@x", "commit", "-q", "--allow-empty", "-m", "x")
		config.steps[1].fork = "fork"
		config.merge = { cmd = "exit 1" }
		local failures = 0
		middleware("report", function(item)
			if item.auto_launch then
				item.on_failure = function() failures = failures + 1 end
			end
			return item
		end)
		add("alpha/one/a/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		local paths = require("neoplane.terms.artifacts.paths")
		local worktree = paths.checkout("alpha", paths.source(artifacts .. "/alpha/one/a/task.md").branch)
		if action == "merge" then
			write("alpha/one/a/mergeable.txt", { git(worktree, "rev-parse", "HEAD") })
			refresh()
			auto.check(tasks.get())
			assert(vim.wait(3000, function()
				return #notifications == 1 and notifications[1].message:find("the command exited with code 1", 1, true) ~= nil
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
		select_mode("series")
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
		add("alpha/one/a/task.md")
		select_mode("series")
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
		select_mode("series")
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
		expect_launched("alpha/one/a/task.md", "alpha/one/a/task.md")
	]])
end

T["a dismissed task can be started manually, but neither auto mode nor trigger_next picks it"] = function()
	child.lua([[
		add("alpha/one/a/task.md")
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		vim.cmd.wincmd("p")
		select_mode("series")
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
		select_mode("max")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md")
	]])
end

T["selecting a mode uses what the artifacts hold now"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		select_mode("off")
		set_status("alpha/one/a/task.md", "review")
		refresh()
		set_status("alpha/one/a/task.md", "ready")
		select_mode("night")
		expect_running("alpha/one/a/task.md")
		select_mode("off")
		set_status("alpha/one/a/task.md", "review")
		select_mode("night")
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

T["a term keeps its slot while its job lives, whatever the agent reports, and through restarts"] = function()
	child.lua([[
		config.steps[1].command = {
			cmd = "printf '\\033]7501;state=error\\033\\\\'; read -r code; exit $code # {source}",
			osc_status = true,
			exit_policy = "restart",
		}
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode("series")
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
		select_mode("night")
		expect_running("alpha/one/b/task.md")
	]])
end

T["a deferred start keeps its slot across mode changes and timeouts, and a paused one ends once it starts"] = function()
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
		select_mode("series")
		assert(
			vim.wait(3000, function() return resume ~= nil end, 10),
			vim.inspect({ launched = launched, mode = auto.mode(), notifications = notifications })
		)
		expect_launched("alpha/one/a/task.md")
		for _, mode in ipairs({ "off", "max", "night" }) do
			select_mode(mode)
			for _, timeout in ipairs(timeouts) do timeout() end
			expect_running()
			expect_launched("alpha/one/a/task.md")
		end
		set_status("alpha/one/a/task.md", "review")
		refresh()
		expect_launched("alpha/one/a/task.md")
		git.ensure_project = ensure_project
		resume()
		expect_running("beta/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
		assert(#notifications == 0, vim.inspect(notifications))
	]])
end

T["a step without a terminal keeps its slot until the timeout"] = function()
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
		expect_launched("alpha/one/a/task.md", "beta/one/b/task.md")
	]])
end

each("a failed launch turns auto mode off and releases its slot", { "raised", "deferred" }, function(kind)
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
		select_mode("series")
		assert(vim.wait(1000, function() return not auto.is_enabled() end), "Auto mode stayed on")
		vim.wait(200)
		expect_launched("alpha/one/a/task.md")
		assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
		assert(notifications[1].message:find(kind == "raised" and "Auto mode stopped: .*boom" or "Auto mode stopped: step plan of .*: no worktree at "), notifications[1].message)
		assert(auto.auto_status() == nil)
		git.ensure_worktree = ensure_worktree
		select_mode("series")
		expect_running("alpha/one/a/task.md")
	]],
		{ kind }
	)
end)

T["an automatic restart that cannot start releases its slot, and closing its term dismisses nothing"] = function()
	child.lua([[
		config.steps[1].command = { cmd = "read -r code; exit $code # {source}", exit_policy = "restart" }
		add("alpha/one/a/task.md", "beta/one/b/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "done")
		refresh()
		assert(vim.fn.delete(checkout("alpha"), "rf") == 0)
		vim.v.errmsg = ""
		answer("alpha/one/a/task.md", 1)
		assert(vim.wait(3000, function() return vim.v.errmsg:find("expected valid directory", 1, true) ~= nil end), vim.v.errmsg)
		expect_running("beta/one/b/task.md")
		assert(auto.is_enabled() and not is_active("alpha/one/a/task.md"))
		local closed = 0
		for _, term in ipairs(term_buffers()) do
			if term.path == "alpha/one/a/task.md" then
				vim.api.nvim_buf_delete(term.bufnr, { force = true })
				closed = closed + 1
			end
		end
		assert(closed == 1, "The buffer of the ended term is gone")
		assert(vim.fn.mkdir(checkout("alpha"), "p") == 1)
		set_status("alpha/one/a/task.md", "ready")
		refresh()
		assert(#auto.upcoming() == 2, "The task was dismissed by closing its ended term")
	]])
end

T["an automatic launch whose job cannot start reports why, calls on_failure and frees its slot"] = function()
	child.lua([[
		local failures, broken = {}, true
		middleware("report", function(item)
			item.on_failure = function(code, reason) table.insert(failures, { code = code, reason = reason }) end
			item.cwd = broken and vim.fs.joinpath(root, "missing") or item.cwd
			return item
		end)
		add("alpha/one/a/task.md")
		select_mode("series")
		expect_stopped("expected valid directory")
		assert(#notifications == 1, vim.inspect(notifications))
		assert(#failures == 1 and failures[1].code == nil, vim.inspect(failures))
		assert(failures[1].reason:find("expected valid directory", 1, true), failures[1].reason)
		assert(#term_buffers() == 0 and not is_active("alpha/one/a/task.md") and auto.auto_status() == nil)
		broken = false
		select_mode("series")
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
		assert(not is_active("alpha/one/a/task.md"))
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
	template = [[
		config.templates = { "slow" }
		package.loaded["neoplane.templates.slow"] = function(_, done)
			vim.schedule(function() done({ {} }) end)
		end
		reason = "Template definition must have a name"
	]],
	["after a template"] = [[
		config.templates = { "slow" }
		package.loaded["neoplane.templates.slow"] = function(_, done)
			vim.schedule(function() done({}) end)
		end
		middleware("broken", function() error("boom") end)
		reason = "boom"
	]],
	confirm = [[
		config.steps[1].command.confirm = true
		vim.ui.input = function(_, callback)
			vim.schedule(function()
				replace("neoplane.git", "ensure_worktree", function() error("boom") end)
				callback("y")
			end)
		end
		reason = "boom"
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
		select_mode("series")
		expect_stopped(reason)
		assert(#notifications == 1 and vim.v.errmsg == "", vim.inspect({ notifications, vim.v.errmsg }))
		assert(not is_active("alpha/one/a/task.md"))
	]])
	child.lua(repair)
	child.lua([[
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		local reused = false
		terms.read(2, { len = 1 }, function() reused = true end)
		assert(reused, "The failed start kept its instance number")
	]])
end)

each(
	"an error raised in a deferred start outside auto mode is raised once and releases its item",
	{ "manual", "presence", "off" },
	function(kind)
		child.lua(
			[[
		kind = ...
		add("alpha/one/a/task.md")
		middleware("slow", function(item, continue)
			resume = function() continue(item) end
		end)
		middleware("broken", function() error("boom") end)
		if kind == "manual" then
			start_manually("alpha/one/a/task.md")
		elseif kind == "presence" then
			config.steps[1].auto = {}
			auto.check(tasks.get())
		else
			select_mode("series")
			assert(vim.wait(1000, function() return resume ~= nil end))
			select_mode("off")
		end
		assert(is_active("alpha/one/a/task.md"))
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
		select_mode("series")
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
		select_mode("series")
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
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		assert(missing and auto.is_enabled() and vim.v.errmsg == "", vim.v.errmsg)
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
		select_mode("series")
		expect_stopped("no checkout of alpha")
		assert(vim.v.errmsg == "" and not is_active("alpha/one/a/task.md"), vim.v.errmsg)
	]])
end

each(
	"a manual start that succeeds after a failed one is active again",
	{ "focus", "put", "toggle", "restart" },
	function(retry)
		child.lua(
			[[
		local retry = ...
		local failures, creates, started = 0, 0, nil
		middleware("vanish", function(item)
			started = item
			item.on_failure = function() failures = failures + 1 end
			vim.fn.delete(checkout("alpha"), "rf")
			return item
		end)
		add("alpha/one/a/task.md")
		local active = require("neoplane.terms.artifacts.active")
		local add_owner = active.add
		replace("neoplane.terms.artifacts.active", "add", function(path, project, owner)
			creates = creates + (owner == started and 1 or 0)
			add_owner(path, project, owner)
		end)
		start_manually("alpha/one/a/task.md", false)
		assert(failures == 1 and creates == 1 and not is_active("alpha/one/a/task.md"))
		started.term:focus()
		assert(failures == 2 and creates == 1 and not is_active("alpha/one/a/task.md"))
		vim.fn.mkdir(checkout("alpha"), "p")
		started.term[retry](started.term, "")
		expect_running("alpha/one/a/task.md")
		assert(creates == 2 and is_active("alpha/one/a/task.md"), creates)
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		expect_launched()
		started.term:restart()
		assert(vim.wait(1000, function() return creates == 3 end))
		expect_running("alpha/one/a/task.md")
		assert(creates == 3, creates)
	]],
			{ retry }
		)
	end
)

T["a retained term whose job exited does not make its project count as running"] = function()
	child.lua([[
		add("alpha/one/a/task.md", "alpha/two/b/task.md", "beta/one/c/task.md")
		select_mode("series")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "review")
		refresh()
		answer("alpha/one/a/task.md", 0)
		expect_running()
		config.max_parallel_flows = 2
		select_mode("series")
		expect_running("alpha/two/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/two/b/task.md")
	]])
end

T["a step without a terminal counts for its project while it holds its slot"] = function()
	child.lua([[
		config.max_parallel_flows = 2
		config.steps[1].command = nil
		add("alpha/one/a/task.md", "alpha/two/b/task.md", "beta/one/c/task.md")
		select_mode("series")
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
		select_mode("night")
		expect_running("alpha/one/a/task.md")
		set_status("alpha/one/a/task.md", "review")
		expect_running("alpha/one/b/task.md")
		assert(#failures == 0 and vim.deep_equal(statuses, { "killed" }), vim.inspect({ failures, statuses }))
		assert(auto.mode() == "night" and #notifications == 0, vim.inspect(notifications))
		write("alpha/one/b/plan.md")
		terms.kill_in_dir(checkout("alpha"))
		expect_running()
		assert(#failures == 1 and vim.deep_equal(statuses, { "killed", "killed" }), vim.inspect({ failures, statuses }))
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(auto.mode() == "night" and #notifications == 0, vim.inspect(notifications))
	]])
end

T["series asks before a step with confirm, and declining turns auto mode off with one message"] = function()
	child.lua([[
		local prompts = 0
		vim.ui.input = function(_, callback)
			prompts = prompts + 1
			callback("n")
		end
		config.steps[1].command.confirm = true
		add("alpha/one/a/task.md")
		select_mode("series")
		expect_stopped("the run was not confirmed")
		assert(prompts == 1 and #notifications == 1, vim.inspect({ prompts, notifications }))
	]])
end

each("night and max accept confirm prompts, and manual starts still ask", { "night", "max" }, function(mode)
	child.lua(
		[[
		local prompts = 0
		vim.ui.input = function() prompts = prompts + 1 end
		config.steps[1].command.confirm = true
		add("alpha/one/a/task.md", "alpha/one/b/task.md")
		select_mode(...)
		expect_running("alpha/one/a/task.md")
		assert(prompts == 0)
		start_manually("alpha/one/b/task.md")
		assert(prompts == 1)
		expect_running("alpha/one/a/task.md")
	]],
		{ mode }
	)
end)

each(
	"the mode in force when the prompt would show decides whether to ask",
	{ "series", "off", "night" },
	function(final)
		child.lua(
			[[
		local final = ...
		local prompts = {}
		vim.ui.input = function(_, callback) table.insert(prompts, callback) end
		config.steps[1].command.confirm = true
		local git = require("neoplane.git")
		local ensure_project = git.ensure_project
		local resume
		git.ensure_project = function(project, callback)
			resume = function() ensure_project(project, callback) end
		end
		add("alpha/one/a/task.md")
		select_mode(final == "night" and "series" or "night")
		assert(vim.wait(1000, function() return resume ~= nil end))
		select_mode(final)
		resume()
		if final == "night" then
			assert(#prompts == 0)
		else
			assert(#prompts == 1 and #running() == 0)
			prompts[1]("y")
		end
		expect_running("alpha/one/a/task.md")
	]],
			{ final }
		)
	end
)

return T
