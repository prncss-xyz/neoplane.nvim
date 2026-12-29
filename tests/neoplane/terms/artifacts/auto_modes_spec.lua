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
							command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" },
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
				local function answer_picker(pick, choice)
					local select = vim.ui.select
					vim.ui.select = function(_, _, callback) callback(choice) end
					pick()
					vim.ui.select = select
				end
				function select_mode(mode) answer_picker(auto.auto_trigger_next, mode) end
				function select_stalled_term(state) answer_picker(auto.select_stalled_term, state) end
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
				function is_busy(path)
					return require("neoplane.terms.artifacts.active").is_busy(vim.fs.joinpath(artifacts, path))
				end
				function kill(path)
					for _, term in ipairs(term_buffers()) do
						if term.path == path then
							vim.api.nvim_buf_delete(term.bufnr, { force = true })
						end
					end
				end
				function git(cwd, ...)
					local output = vim.fn.system({ "git", "-C", cwd, ... })
					assert(vim.v.shell_error == 0, output)
					return vim.trim(output)
				end
				function init(project)
					vim.fn.mkdir(checkout(project), "p")
					git(checkout(project), "init", "-q", "-b", "main")
					git(checkout(project), "-c", "user.name=x", "-c", "user.email=x@x", "commit", "-q", "--allow-empty", "-m", "x")
				end
				function worktree(path)
					local paths = require("neoplane.terms.artifacts.paths")
					local source = paths.source(vim.fs.joinpath(artifacts, path))
					return paths.checkout(source.project, source.branch)
				end
				---Queue the task, which has no step left to run, for a merge from its own worktree.
				function mergeable(path)
					local folder, main = vim.fs.dirname(path), checkout(vim.split(path, "/")[1])
					if vim.fn.isdirectory(worktree(path)) == 0 then
						git(main, "worktree", "add", "-q", "-b", vim.fs.basename(worktree(path)), worktree(path))
					end
					write(folder .. "/plan.md")
					write(folder .. "/mergeable.txt", { git(main, "rev-parse", "HEAD") })
				end
				function merge_state(path)
					local state = require("neoplane.terms.artifacts.merge_queue").state({ path = vim.fs.joinpath(artifacts, path) })
					return state and state.state
				end
				function expect_merge(path, state)
					assert(vim.wait(3000, function() return merge_state(path) == state end, 5), vim.inspect({ path, merge_state(path), notifications }))
				end
				function merge_term(path)
					local name = "/merge:" .. vim.fs.basename(worktree(path))
					return vim.iter(vim.api.nvim_list_bufs()):find(function(bufnr)
						return vim.startswith(vim.api.nvim_buf_get_name(bufnr), "neoplane://workflow/")
							and vim.endswith(vim.api.nvim_buf_get_name(bufnr), name)
					end)
				end
				local merges = {}
				function end_merge(path, code)
					local checkout = worktree(path)
					assert(vim.wait(3000, function() return merges[checkout] ~= nil end))
					merges[checkout](code)
					merges[checkout] = nil
				end
				function occupied() return require("neoplane.terms.artifacts.active").occupancy().count end
				package.loaded["neoplane.terms.artifacts.rebase_workflow"] = {
					merge = function(opts, _, record)
						local code = merge_exit_code or vim.async.await(function(done)
							merges[opts.cwd] = done
						end)
						if code ~= 0 then
							error("Test merge failed with code " .. code, 0)
						end
						record(git(opts.cwd, "rev-parse", "HEAD"))
					end,
					cleanup = function() return {}, {} end,
				}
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
		assert(vim.deep_equal(offered, { "off", "merge", "project", "scope", "max", "isolate" }), vim.inspect(offered))
		choose(nil)
		expect_mode("off", false)
		for _, mode in ipairs({ "merge", "project", "scope", "max", "isolate" }) do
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
		config.steps[1].auto = {}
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
			config.steps[1].auto = {}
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
		write("alpha/one/parent/child/input.md", { "---", "isolate: true", "---" })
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
		assert(vim.wait(1000, function() return shows("●   a  plan  → main") end))
		local bufnr = term_buffers()[1].bufnr
		vim.v.errmsg = ""
		write("alpha/one/a/plan.md")
		terms.kill_in_dir(checkout("alpha"))
		assert(vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(bufnr) end))
		assert(vim.v.errmsg == "", vim.v.errmsg)
		expect_running("alpha/one/b/task.md")
		expect_launched("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(not is_active("alpha/one/a/task.md") and auto.mode() == "scope")
		assert(vim.wait(1000, function() return shows("●   b  plan  → main") end))
		assert(not shows("●   a  plan  → main"))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["misc and tasks stored without a scope count as one scope of their project"] = function()
	child.lua([[
		config.steps[1].target = nil
		config.max_parallel_flows = 8
		add("alpha/one.task.md", "alpha/three.task.md", "alpha/misc/a/task.md", "alpha/misc/b.task.md", "alpha/task.md", "alpha/one/c/task.md", "alpha/one/d.task.md", "beta/misc/a/task.md")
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
	child.lua([[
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
	]], { mode })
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

T["a merge reservation and its retained term share capacity with a discounted manual term"] = function()
	child.lua([[
		local a, b = "alpha/one/a/task.md", "beta/one/b/task.md"
		init("alpha")
		add(a, b)
		start_manually(a)
		local original = term_buffers()[1].bufnr
		mergeable(a)
		set_status(a, "review")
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
	]])
end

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
			config.steps[1].auto = {}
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

local every_mode = { "off", "merge", "project", "scope", "max" }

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
			"alpha/f.task.md", "alpha/misc/e/task.md", "alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/two/c/task.md",
			"beta/one/d/task.md", "beta/one/g/task.md"
		)
		start_manually("alpha/one/a/task.md")
		select_mode("max")
		expect_running(
			"alpha/one/a/task.md", "beta/one/d/task.md", "alpha/f.task.md", "alpha/two/c/task.md", "alpha/misc/e/task.md",
			"alpha/one/b/task.md"
		)
		expect_launched("beta/one/d/task.md", "alpha/f.task.md", "alpha/two/c/task.md", "alpha/misc/e/task.md", "alpha/one/b/task.md")
		set_status("alpha/two/c/task.md", "done")
		answer("alpha/two/c/task.md", 0)
		expect_running(
			"alpha/one/a/task.md", "beta/one/d/task.md", "alpha/f.task.md", "alpha/misc/e/task.md", "alpha/one/b/task.md",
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

T["an open term panel follows a term without a display name from preparing to started, with its git status"] = function()
	child.lua([[
		init("alpha")
		local hook = vim.fs.joinpath(checkout("alpha"), ".git", "hooks", "post-checkout")
		vim.fn.writefile({ "#!/bin/sh", "touch untracked" }, hook)
		vim.fn.setfperm(hook, "rwxr-xr-x")
		config.git_status_icons.untracked = "?"
		add("alpha/one/a/task.md")
		local resume
		middleware("defer", function(item, continue)
			resume = function() continue(item) end
		end)
		local window = vim.api.nvim_get_current_win()
		local dir = worktree("alpha/one/a/task.md")
		local file = vim.fs.joinpath(artifacts, "alpha/one/a/task.md")
		local definition = {
			name = "pi",
			key = "pi",
			cmd = 'read -r code; exit $code # "' .. file .. '"',
			cwd = dir,
			artifact_dir = vim.fs.dirname(file),
			artifact_source = file,
		}
		terms.start(definition, terms.fork(definition))
		assert(vim.wait(3000, function() return resume ~= nil end), vim.inspect(notifications))
		terms.raise_panel()
		local buffer = vim.api.nvim_get_current_buf()
		vim.api.nvim_set_current_win(window)
		local function shows(icon, status)
			local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
			for index, line in ipairs(lines) do
				if vim.startswith(line, icon .. "pi:") and vim.endswith(line, "(" .. status .. ")") then
					local directory = lines[index - 1]
					return directory:find(vim.fs.basename(dir), 1, true) ~= nil and vim.endswith(directory, " ?")
				end
			end
			return false
		end
		local function expect_row(icon, status)
			local reached = vim.wait(3000, function() return shows(icon, status) end, 10)
			assert(reached, vim.inspect({ vim.api.nvim_buf_get_lines(buffer, 0, -1, false), vim.v.errmsg }))
		end
		expect_row("◌ ", "preparing")
		resume()
		expect_row("○ ", "idle")
		answer("alpha/one/a/task.md", 0)
		expect_row("✔ ", "success")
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

T["the auto panel shows the stalled term policy at once and keeps it when its picker is cancelled"] = function()
	child.lua([[
		config.auto_panel.keybindings = { a = "auto_mode", k = "stalled_term" }
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function expect_header(...)
			local expected = { ... }
			assert(
				vim.wait(1000, function() return vim.deep_equal(vim.api.nvim_buf_get_lines(panel, 0, 2, false), expected) end),
				vim.inspect(vim.api.nvim_buf_get_lines(panel, 0, 2, false))
			)
		end
		local offered, choice
		vim.ui.select = function(items, _, callback)
			offered = items
			callback(choice)
		end
		local function press(key, value)
			choice = value
			vim.fn.maparg(key, "n", false, true).callback()
		end
		expect_header("auto mode: off", "stalled term: keep")
		press("k", "kill")
		assert(vim.deep_equal(offered, { "keep", "discount", "kill" }), vim.inspect(offered))
		expect_header("auto mode: off", "stalled term: kill")
		press("k", nil)
		press("a", "merge")
		expect_header("auto mode: merge", "stalled term: kill")
		press("k", "keep")
		expect_header("auto mode: merge", "stalled term: keep")
	]])
end

T["open on the auto mode and stalled term lines of the auto panel selects each"] = function()
	child.lua([[
		config.auto_panel.keybindings = { ["<CR>"] = "open" }
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function lines()
			return vim.api.nvim_buf_get_lines(panel, 0, -1, false)
		end
		local offered, choice
		vim.ui.select = function(items, _, callback)
			offered = items
			callback(choice)
		end
		local function press(line, value)
			offered, choice = nil, value
			vim.api.nvim_win_set_cursor(0, { line, 0 })
			vim.fn.maparg("<CR>", "n", false, true).callback()
			local drained = false
			vim.schedule(function() drained = true end)
			assert(vim.wait(1000, function() return drained end))
		end
		local function expect_header(...)
			local expected = { ... }
			assert(
				vim.wait(1000, function() return vim.deep_equal(vim.list_slice(lines(), 1, 2), expected) end),
				vim.inspect(lines())
			)
		end
		press(1, "merge")
		assert(vim.deep_equal(offered, { "off", "merge", "project", "scope", "max", "isolate" }), vim.inspect(offered))
		expect_header("auto mode: merge", "stalled term: keep")
		press(2, "kill")
		assert(vim.deep_equal(offered, { "keep", "discount", "kill" }), vim.inspect(offered))
		expect_header("auto mode: merge", "stalled term: kill")
		for line = 3, #lines() do
			press(line, "off")
			assert(offered == nil, vim.inspect({ line, offered }))
		end
	]])
end

T["a selector accepted from the auto panel filter opens outside insert mode"] = function()
	child.lua([[
		config.auto_panel.keybindings = { ["/"] = "filter" }
		config.filter = { keybindings = { ["<C-n>"] = "next", ["<CR>"] = "accept" } }
		require("neoplane.auto_panel").toggle()
		selected = {}
		vim.ui.select = function(_, opts)
			table.insert(selected, { opts.prompt, vim.api.nvim_get_mode().mode })
		end
	]])
	child.type_keys("/", "<CR>")
	child.lua([[assert(vim.wait(1000, function() return #selected == 1 end))]])
	child.type_keys("/", "<C-n>", "<CR>")
	child.lua([[assert(vim.wait(1000, function() return #selected == 2 end))]])
	MiniTest.expect.equality(child.lua_get("selected"), { { "Auto mode: ", "n" }, { "Stalled term: ", "n" } })
end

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
	assert(vim.wait(10000, function()
		return vim.uv.fs_stat(evidence) ~= nil
	end, 10))
	vim.uv.sleep(50)
	child.restart({ "-u", "NONE" })
	child.lua("root = vim.fn.tempname()")
	assert.same({ "launched:" }, vim.fn.readfile(evidence))
end

return T
