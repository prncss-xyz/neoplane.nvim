local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua(
				[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path]]
			)
		end,
		post_once = child.stop,
	},
})

T["expands variants in string and function templates"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local fork = vim.fs.joinpath(projects, "sample", require("neoplane.terms.artifacts.paths").source(source).branch)
		for _, command in ipairs({
			{ open = true },
			{ tag = "unknown" },
			{ tag = "open", cmd = "echo invalid" },
			{ tag = "agent", cmd = "echo invalid" },
			{ tag = "open", prompt = "invalid" },
		}) do
			local ok = pcall(commands.for_file, {
				cwd = cwd,
				file = source,
				steps = { { name = "invalid", source = "task.md", command = command } },
			})
			assert(not ok, "Invalid command should fail validation")
		end
		local callback_vars, callback_output, template_vars
		local definitions = commands.for_file({
			cwd = cwd,
			file = source,
			steps = {
				{ name = "var", fork = "fork", source = "task.md", variants = { "a", "b" }, command = { cmd = "echo {variant}", title = "{name}", skill = "{step}" } },
				{ name = "fn", fork = "fork", source = "task.md", variants = { "a", "b" }, command = function(vars)
					template_vars = vars
					return { cmd = vars.variant .. " " .. vars.name }
				end, on_success = function(vars, output) callback_vars, callback_output = vars, output end },
			},
		})
		assert(callback_vars == nil)
		local output = {}
		definitions[#definitions].on_success(output)
		assert(callback_output == output)
		assert(callback_vars == template_vars)
		assert(definitions[1].skill == "var")
		assert(definitions[2].skill == "var")
		assert(template_vars.step == "fn")
		assert(callback_vars.source == '"' .. source .. '"')
		assert(template_vars.message == "feat(scope): feature")
		assert(callback_vars.message == "feat(scope): feature")
		assert(callback_vars.cwd == fork)
		local walkthrough = vim.fs.joinpath(vim.fs.dirname(source), "walkthrough.md")
		vim.fn.writefile({ "---", "approved: true", "---", "walkthrough" }, walkthrough)
		local merge = commands.for_file({
			cwd = cwd,
			file = walkthrough,
			steps = { { name = "merge", source = "walkthrough.md", command = { cmd = { "merge-from-current", "{message}" } } } },
		})
		assert(vim.deep_equal(merge[1].cmd, { "merge-from-current", "feat(scope): feature" }))
		vim.fn.writefile({ "Did it." }, vim.fs.joinpath(vim.fs.dirname(source), "implementation.md"))
		merge = commands.for_file({
			cwd = cwd,
			file = walkthrough,
			steps = { { name = "merge", source = "walkthrough.md", command = { cmd = { "merge-from-current", "{message}" } } } },
		})
		assert(vim.deep_equal(merge[1].cmd, { "merge-from-current", "feat(scope): feature\n\nDid it." }))
		result = vim.tbl_map(function(item)
			local name = item.name:gsub(vim.pesc(vim.fs.basename(fork)), "<branch>")
			local title = item.title and item.title:gsub(vim.pesc(vim.fs.basename(fork)), "<branch>")
			local cmd = item.cmd:gsub(vim.pesc(vim.fs.basename(fork)), "<branch>")
			return { name = name, cmd = cmd, title = title }
		end, definitions)
		local calls = 0
		package.loaded["neoplane.config"].steps = {
			{ name = "callback", fork = "fork", on_success = function(vars)
				calls = calls + 1
				assert(vars.source == '"' .. source .. '"')
			end },
			{ name = "noop" },
		}
		vim.api.nvim_buf_set_name(0, source)
		local ensured, linked = {}, {}
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return cwd end,
			link = function(path, folder) table.insert(linked, { path, folder }) end,
		}
		package.loaded["neoplane.git"] = { ensure_project = function(_, callback) callback(cwd) end, ensure_worktree = function(path, callback)
			table.insert(ensured, path)
			callback(true)
		end }
		package.loaded["neoplane.terms"] = { fork = function() return {} end, set_fork_cwd = function() end, finish_fork = function() end, start = function() error("Unexpected terminal") end }
		for index = 1, 2 do
			vim.ui.select = function(items, _, callback)
				assert(calls == index - 1)
				callback(items[index])
			end
			commands.select_for_current_file()
		end
		assert(calls == 1)
		assert(vim.deep_equal(ensured, { fork, fork }))
		assert(vim.deep_equal(linked, { { fork, vim.fs.dirname(source) } }))
	]])
	assert.same({
		{ name = "var:a:<branch>:feature", cmd = "echo a", title = "var:a:<branch>:feature" },
		{ name = "var:b:<branch>:feature", cmd = "echo b", title = "var:b:<branch>:feature" },
		{ name = "fn:a:<branch>:feature", cmd = "a fn:a:<branch>:feature" },
		{ name = "fn:b:<branch>:feature", cmd = "b fn:b:<branch>:feature" },
	}, child.lua_get("result"))
end

T["an unsourced step records its name, variant and time in the source frontmatter"] = function()
	child.lua([[
		local date = os.date
		local times = { "2026-01-01T00:00:01Z", "2026-01-01T00:00:02Z", "2026-01-01T00:00:03Z", "2026-01-01T00:00:04Z" }
		os.date = function(format, ...)
			if format == "!%Y-%m-%dT%H:%M:%SZ" then
				return table.remove(times, 1)
			end
			return date(format, ...)
		end
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "body" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		local commands = require("neoplane.terms.artifacts.commands")
		local function run(index)
			local definitions = commands.for_file({
				cwd = cwd,
				file = source,
				executables = false,
				steps = {
					{ name = "plain" },
					{ name = "pick", variants = { "a", "b" } },
				},
			})
			commands.run(definitions[index])
		end
		run(2)
		created = require("neoplane.yaml").read_file(source)
		created_body = vim.list_slice(vim.fn.readfile(source), 4)
		vim.fn.writefile({ "---", "status: ready", "step: old", "time: old", "agent: old", "session: old", "---", "", "body" }, source)
		run(1)
		overridden = require("neoplane.yaml").read_file(source)
		vim.cmd.edit(source)
		run(3)
		buffer = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		modified = vim.bo.modified
		saved = vim.fn.readfile(source)
		recorded = require("neoplane.yaml").read_file(source)
		vim.api.nvim_buf_set_lines(0, -1, -1, false, { "unsaved" })
		run(1)
		unsaved_buffer = require("neoplane.yaml").read(0)
		unsaved_file = require("neoplane.yaml").read_file(source)
	]])
	MiniTest.expect.equality(child.lua_get("created"), { step = "pick:a", time = "2026-01-01T00:00:01Z" })
	MiniTest.expect.equality(child.lua_get("created_body"), { "---", "", "body" })
	MiniTest.expect.equality(
		child.lua_get("overridden"),
		{ status = "ready", step = "plain", time = "2026-01-01T00:00:02Z" }
	)
	MiniTest.expect.equality(child.lua_get("buffer"), child.lua_get("saved"))
	MiniTest.expect.equality(child.lua_get("modified"), false)
	local recorded = { status = "ready", step = "pick:b", time = "2026-01-01T00:00:03Z" }
	MiniTest.expect.equality(child.lua_get("recorded"), recorded)
	MiniTest.expect.equality(
		child.lua_get("unsaved_buffer"),
		{ status = "ready", step = "plain", time = "2026-01-01T00:00:04Z" }
	)
	MiniTest.expect.equality(child.lua_get("unsaved_file"), recorded)
end

T["task commands appear in the menu without recording frontmatter"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local cwd = vim.fs.joinpath(root, "projects", "sample", "main")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local source = vim.fs.joinpath(artifacts, "sample", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "step: old", "time: old", "---", "body" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = artifacts },
			default_branches = { "main" },
			steps = { { name = "plan", source = "task.md" } },
			task_commands = { { name = "command", source = "task.md" } },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		vim.api.nvim_buf_set_name(0, source)
		vim.ui.select = function(items, _, callback)
			assert(#items == 1)
			local command = vim.iter(items):find(function(item) return vim.startswith(item.name, "command:") end)
			assert(command and command.step_label == nil)
			callback(command)
		end
		vim.cmd.lcd(cwd)
		require("neoplane.terms.artifacts.commands").select_for_current_file()
		assert(vim.deep_equal(require("neoplane.yaml").read_file(source), { step = "old", time = "old" }))
		package.loaded["neoplane.config"].steps = { { name = "command" } }
		assert(not pcall(require("neoplane.terms.artifacts.steps").all))
	]])
end

T["resuming reads the step recorded in the current buffer"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "body" }, source)
		vim.fn.writefile({ "done" }, vim.fs.joinpath(vim.fs.dirname(source), "plan.md"))
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			agents = { { name = "claude" } },
			steps = {
				{ name = "plan", source = "task.md", target = "plan.md", variants = { "a", "b" }, command = { tag = "agent", title = "{name}", prompt = "plan" } },
				{ name = "shell", source = "task.md", command = "echo" },
			},
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return cwd end }
		local commands = require("neoplane.terms.artifacts.commands")
		local runs, notified = {}, {}
		commands.run = function(item) table.insert(runs, item) end
		vim.notify = function(_, level) table.insert(notified, level) end
		vim.cmd.edit(source)
		local function resume(step)
			vim.api.nvim_buf_set_lines(0, 0, -1, false, step and { "---", "step: " .. step, "---" } or { "body" })
			commands.resume_current_file()
		end
		resume(nil)
		resume("missing")
		resume("plan")
		resume("plan:c")
		resume("shell")
		resume("plan:b")
		result = { notified = notified, runs = vim.tbl_map(function(item)
			return { name = item.name, title = item.title, resume = item.resume, prompt = item.prompt or nil }
		end, runs) }
	]])
	local levels = child.lua_get("vim.log.levels")
	MiniTest.expect.equality(child.lua_get("result"), {
		notified = { levels.WARN, levels.ERROR, levels.ERROR, levels.ERROR, levels.ERROR },
		runs = { { name = "plan:b:main:feature", title = "plan:b:main:feature", resume = true } },
	})
end

local function setup_recorded_runs()
	child.lua([[
		local root = vim.fn.tempname()
		vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		main = vim.fs.joinpath(projects, "sample", "main")
		folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		source = vim.fs.joinpath(folder, "plan.md")
		vim.fn.mkdir(main, "p")
		vim.fn.mkdir(folder, "p")
		vim.fn.writefile({ "task" }, vim.fs.joinpath(folder, "task.md"))
		config = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			agents = {
				{ name = "claude", alias = { deep = { model = "opus", account = "work" } } },
				{ name = "fx", alias = { deep = { model = "other", account = "other" } } },
			},
			tasks = {
				default_status = "ready",
				forked = "active",
				status = { { name = "ready" }, { name = "active" }, { name = "done" } },
				blocking = { status = "ready", unblock = { "done" } },
			},
		}
		package.loaded["neoplane.config"] = config
		local paths = require("neoplane.terms.artifacts.paths")
		paths.current_branch = vim.fs.basename
		branch = paths.source(source).branch
		worktree = paths.checkout("sample", branch)
		cwd = main
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return cwd end }
		package.loaded["neoplane.git"] = {
			ensure_project = function(_, callback) callback(main) end,
			ensure_worktree = function(path, callback)
				vim.fn.mkdir(path, "p")
				callback(true)
			end,
		}
		started, notified = {}, {}
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			set_fork_cwd = function() end,
			finish_fork = function() end,
			start = function(item) table.insert(started, require("neoplane.middlewares.agents")(item)) end,
		}
		vim.notify = function(message) table.insert(notified, message) end
		function select_agent(name)
			vim.ui.select = function(_, _, callback) callback(name) end
			require("neoplane.agent_selection").select()
		end
		function launch()
			local definitions = require("neoplane.terms.artifacts.commands").for_file({
				cwd = main, file = source, steps = config.steps, executables = false,
			})
			assert(#definitions == 1, vim.inspect(definitions))
			require("neoplane.terms.artifacts.commands").run(definitions[1])
		end
		function resume()
			vim.cmd.edit(vim.fn.fnameescape(source))
			require("neoplane.terms.artifacts.commands").resume_current_file()
		end
	]])
end

T["a recorded run resumes with what it was launched with"] = MiniTest.new_set({
	parametrize = { { "gated" }, { "unsourced" } },
})

T["a recorded run resumes with what it was launched with"]["whatever the default agent and checkout are"] = function(
	kind
)
	setup_recorded_runs()
	child.lua(
		[[
		local kind = ...
		vim.fn.writefile({ "---", "approved: true", "agent: old", "session: old", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = kind == "gated" and "plan.md" or nil,
			fork = "fork",
			command = {
				tag = "agent",
				title = "{name} from {branch}",
				alias = "deep",
				env = { NOTES = "{step}" },
				skill = "{step}",
				prompt = "@{source}",
			},
			on_success = function() end,
		} }
		select_agent("claude")
		launch()
		recorded = require("neoplane.yaml").read_file(source)
		recorded.time = nil
		select_agent("fx")
		cwd = worktree
		resume()
		title = "implement:" .. branch .. ":feature from main"
		assert(#started == 2, vim.inspect(notified))
		assert(started[1].title == title, started[1].title)
		resumed = vim.tbl_map(function(item)
			return { agent = item.agent, title = item.title, account = item.account, env = item.env, cwd = item.cwd }
		end, started)
		command = started[2].cmd
		on_success = started[2].on_success and true or false
	]],
		{ kind }
	)
	local title = child.lua_get("title")
	local launched = {
		agent = "claude",
		title = title,
		account = "work",
		env = { NOTES = "implement" },
		cwd = child.lua_get("worktree"),
	}
	MiniTest.expect.equality(child.lua_get("resumed"), { launched, launched })
	MiniTest.expect.equality(child.lua_get("command"), { "claude", "--resume", title })
	MiniTest.expect.equality(child.lua_get("on_success"), false)
	MiniTest.expect.equality(
		child.lua_get("recorded"),
		{ approved = true, step = "implement", agent = "claude", session = title }
	)
end

T["an untitled run resumes the last session of its agent even if its step has a title since"] = function()
	setup_recorded_runs()
	child.lua([[
		vim.fn.writefile({ "---", "approved: true", "session: old", "---", "plan" }, source)
		config.steps = { { name = "implement", source = "plan.md", command = { tag = "agent" } } }
		launch()
		recorded = require("neoplane.yaml").read_file(source)
		recorded.time = nil
		config.steps[1].command.title = "{name}"
		resume()
	]])
	MiniTest.expect.equality(child.lua_get("recorded"), { approved = true, step = "implement", agent = "claude" })
	MiniTest.expect.equality(child.lua_get("started[2].cmd"), { "claude", "--continue" })
end

T["agents that start sessions without a title resume the last session of the checkout"] = MiniTest.new_set({
	parametrize = {
		{ "codex", { "codex", "resume", "--last" } },
		{ "fx", { "fx", "--resume", "last" } },
	},
})

T["agents that start sessions without a title resume the last session of the checkout"]["from any record"] = function(
	agent,
	command
)
	setup_recorded_runs()
	child.lua(
		[[
		config.agents = { { name = ... }, { name = "claude" } }
		vim.fn.writefile({ "---", "approved: true", "session: old", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = "plan.md",
			fork = "fork",
			command = { tag = "agent", title = "{name}", prompt = "@{source}" },
		} }
		launch()
		recorded = require("neoplane.yaml").read_file(source)
		recorded.time = nil
		resume()
		vim.fn.writefile({ "---", "step: implement", "---", "plan" }, source)
		resume()
		resumed = vim.tbl_map(function(item) return { cmd = item.cmd, cwd = item.cwd } end, vim.list_slice(started, 2))
	]],
		{ agent }
	)
	MiniTest.expect.equality(
		child.lua_get("recorded"),
		{ approved = true, step = "implement", agent = agent, session = child.lua_get("started[1].title") }
	)
	local resumed = { cmd = command, cwd = child.lua_get("worktree") }
	MiniTest.expect.equality(child.lua_get("resumed"), { resumed, resumed })
end

T["resuming never starts new work"] = MiniTest.new_set({
	parametrize = {
		{ "claude", "alias" },
		{ "claude", "command" },
		{ "codex", "alias" },
		{ "codex", "command" },
		{ "fx", "alias" },
		{ "fx", "command" },
	},
})

T["resuming never starts new work"]["whatever prompt, skill and title the agent sets"] = function(agent, holder)
	setup_recorded_runs()
	child.lua(
		[[
		local agent, holder = ...
		local options = {
			model = "opus",
			account = "work",
			skill = "review",
			prompt = "start now",
			title = "agent title",
		}
		config.agents = { {
			name = agent,
			command = holder == "command" and options or nil,
			alias = { deep = holder == "alias" and options or {} },
		} }
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = "plan.md",
			command = { tag = "agent", title = "{name}", alias = "deep" },
		} }
		launch()
		resume()
	]],
		{ agent, holder }
	)
	local commands = {
		claude = { "claude", "--resume", child.lua_get("started[1].title") },
		codex = { "codex", "resume", "--last" },
		fx = { "fx", "--resume", "last" },
	}
	MiniTest.expect.equality(child.lua_get("started[2].cmd"), commands[agent])
	MiniTest.expect.equality(child.lua_get("started[2].account"), "work")
end

T["resuming ignores the command line of an alias but not its other fields"] = MiniTest.new_set({
	parametrize = {
		{ "claude", vim.NIL, { "claude", "--continue" } },
		{ "codex", "{name}", { "codex", "resume", "--last" } },
	},
})

T["resuming ignores the command line of an alias but not its other fields"]["test"] = function(agent, title, command)
	setup_recorded_runs()
	child.lua(
		[[
		local agent, title = ...
		config.agents = { { name = agent, alias = { work = { cmd = { agent, "--profile", "x" }, account = "work" } } } }
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = "plan.md",
			command = { tag = "agent", title = title ~= vim.NIL and title or nil, alias = "work" },
		} }
		launch()
		resume()
	]],
		{ agent, title }
	)
	MiniTest.expect.equality(child.lua_get("started[1].cmd"), { agent, "--profile", "x" })
	MiniTest.expect.equality(child.lua_get("started[2].cmd"), command)
	MiniTest.expect.equality(child.lua_get("started[2].account"), "work")
end

T["resuming applies the callbacks of the agent but not the callbacks and confirmation of the step"] = function()
	setup_recorded_runs()
	child.lua([[
		asked, called = 0, {}
		package.loaded["neoplane.helpers.confirm"] = function(_, callback)
			asked = asked + 1
			callback(true)
		end
		local function callback(name)
			return function() table.insert(called, name) end
		end
		config.agents = { {
			name = "claude",
			command = { on_failure = callback("agent failure") },
			alias = { deep = { on_success = callback("alias success") } },
		} }
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = "plan.md",
			command = { tag = "agent", alias = "deep", confirm = true },
			on_success = function() table.insert(called, "step success") end,
		} }
		launch()
		resume()
		for _, item in ipairs(started) do
			for _, field in ipairs({ "on_success", "on_failure" }) do
				if item[field] then item[field]({}) end
			end
		end
	]])
	MiniTest.expect.equality(child.lua_get("asked"), 1)
	MiniTest.expect.equality(
		child.lua_get("called"),
		{ "step success", "agent failure", "alias success", "agent failure" }
	)
end

T["resuming leaves out the alias of a step that names another agent since"] = function()
	setup_recorded_runs()
	child.lua([[
		config.agents = {
			{ name = "claude", alias = { fast = { account = "claude" } } },
			{ name = "codex", alias = { fast = { account = "codex" }, only = { account = "codex" } } },
		}
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, source)
		local command = { tag = "agent", agent = "claude", title = "{name}" }
		config.steps = { { name = "implement", source = "plan.md", command = command } }
		launch()
		command.agent = "codex"
		for _, alias in ipairs({ "fast", "only" }) do
			command.alias = alias
			resume()
		end
		title = started[1].title
		resumed = vim.tbl_map(function(item)
			return { cmd = item.cmd, account = item.account }
		end, vim.list_slice(started, 2))
	]])
	local resumed = { cmd = { "claude", "--resume", child.lua_get("title") } }
	MiniTest.expect.equality(child.lua_get("resumed"), { resumed, resumed })
end

T["a recorded run resumes after it changed the status of its task"] = function()
	setup_recorded_runs()
	child.lua([[
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, source)
		config.steps = { {
			name = "implement",
			source = "plan.md",
			fork = "fork",
			status = "ready",
			command = { tag = "agent", title = "{name}" },
		} }
		local tasks = require("neoplane.terms.artifacts.tasks")
		local function status()
			local done = false
			tasks.refresh(function() done = true end)
			assert(vim.wait(3000, function() return done end))
			return tasks.status(vim.fs.joinpath(folder, "task.md"))
		end
		assert(status() == "ready")
		launch()
		assert(status() == "active")
		resume()
	]])
	MiniTest.expect.equality(child.lua_get("notified"), {})
	MiniTest.expect.equality(
		child.lua_get("started[2].cmd"),
		{ "claude", "--resume", "implement:" .. child.lua_get("branch") .. ":feature" }
	)
end

T["steps opt into forking and task fork false uses the default checkout"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local branch = require("neoplane.terms.artifacts.paths").source(source).branch
		local steps = {
			{ name = "open", fork = "fork", source = "task.md", command = { tag = "open" } },
			{ name = "plain", fork = "fork", source = "task.md", command = "echo plain" },
			{ name = "merge", fork = "required", source = "task.md", command = "echo merge" },
		}
		local function definitions()
			return commands.for_file({ cwd = cwd, file = source, steps = steps })
		end
		local forked = definitions()
		assert(#forked == 2)
		for _, item in ipairs(forked) do
			assert(item.cwd == vim.fs.joinpath(projects, "sample", branch), item.cwd)
			assert(item.artifact_dir == vim.fs.dirname(source))
			assert(item.refusal == nil)
		end
		vim.fn.writefile({ "---", "fork: false", "approved: true", "---", "task" }, source)
		local items = definitions()
		assert(#items == 3)
		for _, item in ipairs(items) do
			assert(item.cwd == cwd, item.cwd)
			assert(item.artifact_dir == nil and item.artifact_source == nil)
		end
		assert(items[1].refusal == nil and items[2].refusal == nil)
		assert(items[3].refusal:find("default branch main", 1, true))
		local notified
		vim.notify = function(message, level) notified = { message, level } end
		package.loaded["neoplane.terms"] = { start = function() error("Refused steps must not start") end }
		commands.run(items[3])
		assert(notified[1] == items[3].refusal and notified[2] == vim.log.levels.ERROR)
	]])
end

T["required steps refuse the default branch when the task does not fork, including resumes"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main", "master" },
			agents = { { name = "claude" } },
			steps = { { name = "merge", fork = "required", command = { tag = "agent", prompt = "merge" } } },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return cwd end }
		package.loaded["neoplane.git"] = { ensure_project = function() error("Refused steps must not prepare a project") end }
		package.loaded["neoplane.terms"] = { start = function() error("Refused steps must not start") end }
		vim.api.nvim_buf_set_name(0, source)
		for _, branch in ipairs({ "main", "master" }) do
			vim.fn.delete(cwd, "rf")
			cwd = vim.fs.joinpath(projects, "sample", branch)
			vim.fn.mkdir(cwd, "p")
			local lines = { "---", "fork: false", "step: merge", "---", "task" }
			vim.fn.writefile(lines, source)
			vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
			for _, resume in ipairs({ false, true }) do
				local notified
				vim.notify = function(message, level) notified = { message, level } end
				vim.ui.select = function(items, _, callback)
					assert(#items == 1)
					callback(items[1])
				end
				if resume then
					commands.resume_current_file()
				else
					commands.select_for_current_file()
				end
				assert(notified and notified[2] == vim.log.levels.ERROR)
				assert(notified[1]:find("default branch " .. branch, 1, true), notified[1])
			end
		end
		vim.fn.delete(root, "rf")
	]])
end

T["steps prepare their checkout before starting, including resumes and default branches"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = root .. "/projects"
		local artifacts = root .. "/artifacts"
		local cwd = projects .. "/sample/main"
		local source = artifacts .. "/sample/scope/feature/task.md"
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "task" }, source)
		local config = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main", "master" },
			agents = { { name = "claude" } },
		}
		package.loaded["neoplane.config"] = config
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local paths = require("neoplane.terms.artifacts.paths")
		local commands = require("neoplane.terms.artifacts.commands")
		local branch = paths.source(source).branch
		local project_ready, checkout_ready, ensured, started
		package.loaded["neoplane.git"] = {
			ensure_project = function(project, callback)
				assert(project == "sample")
				project_ready = callback
			end,
			ensure_worktree = function(path, callback)
				ensured = path
				checkout_ready = callback
			end,
		}
		package.loaded["neoplane.terms"] = { fork = function() return {} end, set_fork_cwd = function() end, finish_fork = function() end, start = function(item) started = item end }
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return cwd end }
		for _, case in ipairs({
			{ fork = "fork", branch = branch },
			{ fork = "required", branch = branch },
			{ fork = "default", branch = "master" },
			{ branch = "master" },
			{ fork = "fork", task_fork = false, branch = "master" },
		}) do
			local file = source
			if case.fork == "required" then
				vim.fn.mkdir(projects .. "/sample/" .. case.branch, "p")
			end
			local lines = case.task_fork == false and { "---", "fork: false", "step: do", "---" } or { "---", "step: do", "---" }
			vim.fn.writefile(lines, file)
			config.steps = { { name = "do", fork = case.fork, command = { tag = "agent", prompt = "do" } } }
			for _, resume in ipairs({ false, true }) do
				project_ready, checkout_ready, ensured, started = nil, nil, nil, nil
				vim.api.nvim_buf_set_name(0, file)
				vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
				vim.ui.select = function(items, _, callback)
					assert(#items == 1)
					callback(items[1])
				end
				if resume then
					commands.resume_current_file()
				else
					commands.select_for_current_file()
				end
				assert(project_ready and not checkout_ready and not started)
				project_ready(projects .. "/sample/master")
				assert(ensured == projects .. "/sample/" .. case.branch, ensured)
				assert(not started)
				checkout_ready(true)
				assert(started.cwd == ensured)
				assert(started.resume == (resume and true or nil))
			end
		end
		started = nil
		commands.select_for_current_file()
		project_ready(nil)
		assert(started == nil)
		commands.select_for_current_file()
		project_ready(projects .. "/sample/master")
		checkout_ready(false)
		assert(started == nil)
		vim.fn.delete(root, "rf")
	]])
end

T["project-level tasks hide steps that fork"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(artifacts, "sample", "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local steps = {
			{ name = "fork", fork = "fork", source = "task.md", command = "echo" },
			{ name = "required", fork = "required", source = "task.md", command = "echo" },
			{ name = "default", fork = "default", source = "task.md", command = "echo" },
			{ name = "plain", source = "task.md", command = "echo" },
		}
		local definitions = require("neoplane.terms.artifacts.commands").for_file({ cwd = cwd, file = source, steps = steps })
		result = vim.tbl_map(function(item) return item.name end, definitions)
	]])
	assert.same({ "default:main:sample", "plain:main:sample" }, child.lua_get("result"))
end

T["fork opens a project file only after the worktree is ready"] = function()
	child.lua([[
		local cwd = "/projects/sample/feature"
		local events = {}
		local ready
		package.loaded["neoplane.config"] = {
			dirs = {},
			steps = {},
			create = function(path) table.insert(events, { "open", path }) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = {
			context_dir = function() return cwd end,
			link = function(path, artifacts) table.insert(events, { "link", path, artifacts }) end,
		}
		package.loaded["neoplane.git"] = { ensure_worktree = function(path, callback)
			table.insert(events, { "ensure", path })
			ready = callback
		end }
		package.loaded["neoplane.helpers.project_file"] = { get_project_file = function(path)
			assert(path == cwd)
			return path .. "/src/main.lua"
		end }
		local commands = require("neoplane.terms.artifacts.commands")
		commands.for_file = function()
			return { { name = "fork:feature", cwd = cwd, tag = "open", artifact_dir = "/artifacts/sample/feature" } }
		end
		vim.ui.select = function(items, _, callback) callback(items[1]) end
		commands.select_for_current_file()
		assert(#events == 1)
		ready(false)
		assert(#events == 1)
		ready(true)
		result = events
	]])
	assert.same({
		{ "ensure", "/projects/sample/feature" },
		{ "link", "/projects/sample/feature", "/artifacts/sample/feature" },
		{ "open", "/projects/sample/feature/src/main.lua" },
	}, child.lua_get("result"))
end

T["source arrays prefer the last existing file and target arrays block on any file"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local cwd = vim.fs.joinpath(root, "projects", "sample", "main")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(folder, "p")
		local task = vim.fs.joinpath(folder, "task.md")
		local plan = vim.fs.joinpath(folder, "plan.md")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, task)
		package.loaded["neoplane.config"] = {
			dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = artifacts },
			default_branches = { "main" },
			agents = { { name = "claude" } },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local step = {
			name = "implement",
			fork = "fork",
			source = { "task.md", "plan.md" },
			target = { "walkthrough.md", "done.md" },
			command = { cmd = "{source} {target}" },
		}
		local function definitions(file)
			return commands.for_file({ cwd = cwd, file = file, steps = { step } })
		end
		local function check(file, expected)
			local items = definitions(file)
			assert(#items == 1)
			assert(items[1].artifact_source == expected)
			assert(items[1].cmd == '"' .. expected .. '" "' .. folder .. '/walkthrough.md"')
			local branch = require("neoplane.terms.artifacts.paths").source(task).branch
			assert(items[1].cwd == vim.fs.joinpath(root, "projects", "sample", branch))
		end
		check(task, task)
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, plan)
		assert(#definitions(task) == 0)
		check(plan, plan)
		local paths = require("neoplane.terms.artifacts.paths")
		assert(#paths.branches(paths.source(plan)) == 1)
		for _, target in ipairs(step.target) do
			local path = vim.fs.joinpath(folder, target)
			vim.fn.writefile({ "done" }, path)
			assert(#definitions(plan) == 0)
			package.loaded["neoplane.config"].steps = {
				vim.tbl_extend("force", step, { command = { tag = "agent", prompt = "implement" } }),
			}
			package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return cwd end }
			vim.cmd.edit(plan)
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "---", "step: implement", "---" })
			local runs = {}
			local run = commands.run
			commands.run = function(item) table.insert(runs, item) end
			commands.resume_current_file()
			commands.run = run
			assert(#runs == 1)
			assert(runs[1].resume == true)
			assert(runs[1].artifact_source == plan)
			assert(not runs[1].prompt)
			vim.cmd("bwipeout!")
			vim.fn.delete(path)
		end
		vim.fn.delete(plan)
		check(task, task)
		assert(type(step.source) == "table" and type(step.target) == "table")
	]])
end

T["steps without a source accept any artifact and respect targets"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(folder, "p")
		local step = { name = "diff", fork = "fork", target = "merge.txt" }
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			steps = { step },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local paths = require("neoplane.terms.artifacts.paths")
		for _, name in ipairs({ "task.md", "plan.md", "custom.txt" }) do
			local source = vim.fs.joinpath(folder, name)
			vim.fn.writefile({ "artifact" }, source)
			local function definitions()
				return commands.for_file({ cwd = cwd, file = source, steps = { step } })
			end
			local items = definitions()
			assert(#items == 1)
			assert(items[1].artifact_source == source)
			local branch = paths.source(source).branch
			assert(items[1].cwd == vim.fs.joinpath(projects, "sample", branch))
			assert(vim.tbl_contains(paths.branches(paths.source(source)), branch))
			local target = vim.fs.joinpath(folder, "merge.txt")
			vim.fn.writefile({ "merged" }, target)
			assert(#definitions() == 0)
			vim.fn.delete(target)
		end
		assert(step.source == nil)
	]])
end

T["steps match only the configured task statuses"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local folder = vim.fs.joinpath(artifacts, "sample", "feature")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(folder, "p")
		local task = vim.fs.joinpath(folder, "task.md")
		local plan = vim.fs.joinpath(folder, "plan.md")
		local flat = vim.fs.joinpath(folder, "other.task.md")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, task)
		vim.fn.writefile({ "---", "approved: true", "---", "plan" }, plan)
		vim.fn.writefile({ "---", "approved: true", "---", "flat" }, flat)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			tasks = { status = { { name = "inbox" }, { name = "ready" }, { name = "active" }, { name = "hold:quota" }, { name = "done" } } },
		}
		local statuses = {}
		package.loaded["neoplane.terms.artifacts.tasks"] = {
			executables = function() return {} end,
			status = function(path) return statuses[path] end,
			fork = function() return true end,
		}
		local commands = require("neoplane.terms.artifacts.commands")
		local step = { name = "implement", source = { "task.md", "plan.md" }, status = "ready", command = { cmd = "echo" } }
		local function count(file)
			return #commands.for_file({ cwd = cwd, file = file, steps = { step } })
		end
		assert(count(plan) == 0)
		statuses[task] = "inbox"
		assert(count(plan) == 0)
		statuses[task] = "ready"
		assert(count(plan) == 1)
		statuses[task] = "done"
		assert(count(plan) == 0)
		statuses[task] = "ERROR:INDIRECT"
		assert(count(plan) == 0)
		step.status = { "ready", "active" }
		for _, status in ipairs({ "ready", "active", "hold:quota", "done" }) do
			statuses[task] = status
			assert(count(plan) == ((status == "ready" or status == "active") and 1 or 0))
		end
		step.status = {}
		assert(count(plan) == 0)
		step.status = nil
		assert(count(plan) == 1)
		local flat_step = { name = "flat", source = "task.md", status = "ready", command = { cmd = "echo" } }
		assert(#commands.for_file({ cwd = cwd, file = flat, steps = { flat_step } }) == 0)
		local ok = pcall(commands.for_file, {
			cwd = cwd,
			file = task,
			steps = { { name = "invalid", source = "task.md", status = "unknown" } },
		})
		assert(not ok, "Unknown step status should fail validation")
	]])
end

T["required fork steps are offered only when the task worktree exists"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(folder, "p")
		local cancellation = vim.fs.joinpath(folder, "cancellation.md")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, vim.fs.joinpath(folder, "task.md"))
		vim.fn.writefile({ "---", "approved: true", "---", "cancelled" }, cancellation)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		require("neoplane.terms.artifacts.tasks").fork = function() return true end
		local commands = require("neoplane.terms.artifacts.commands")
		local step = { name = "remove", source = "cancellation.md", fork = "required", on_success = function() end }
		local function count()
			return #commands.for_file({ cwd = cwd, file = cancellation, steps = { step } })
		end
		assert(count() == 0)
		local identity = require("neoplane.terms.artifacts.paths").source(cancellation)
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", identity.branch), "p")
		assert(count() == 1)
	]])
end

T["resolved step commands are not expanded again as prompt templates"] = function()
	child.lua([[
		local cwd = vim.fn.tempname()
		vim.fn.mkdir(cwd, "p")
		package.loaded["neoplane.config"] = { dirs = { projects = vim.fn.tempname() }, default_branches = { "main" }, middlewares = {}, agents = {}, commands = {} }
		package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return nil end, contains = function() return false end }
		package.loaded["neoplane.terms.create_term"] = {
			new = function(_, opts)
				created = opts.cmd
				return { focus = function() end, is_in_view = function() return false end }
			end,
		}
		require("neoplane.terms.artifacts.commands").run({
			name = "merge main",
			cmd = { "merge-from-current", "main", "body ${position} {unknown}" },
			cwd = cwd,
		})
	]])
	MiniTest.expect.equality(child.lua_get("created"), "'merge-from-current' 'main' 'body ${position} {unknown}'")
end

T["steps are offered for an artifact project without a checkout"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local other = vim.fs.joinpath(projects, "other", "main")
		local source = vim.fs.joinpath(artifacts, "fresh", "misc", "feature", "task.md")
		vim.fn.mkdir(other, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			steps = { { name = "do", source = "task.md", command = { cmd = "echo" } } },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		vim.cmd.cd(other)
		vim.api.nvim_buf_set_name(0, source)
		local commands = require("neoplane.terms.artifacts.commands")
		local started
		package.loaded["neoplane.git"] = { ensure_project = function(project, callback) callback(vim.fs.joinpath(projects, project, "main")) end, ensure_worktree = function(_, callback) callback(true) end }
		package.loaded["neoplane.terms"] = { fork = function() return {} end, set_fork_cwd = function() end, finish_fork = function() end, start = function(definition) started = definition.cwd end }
		vim.ui.select = function(items, _, callback)
			assert(#items == 1)
			callback(items[1])
		end
		commands.select_for_current_file()
		cwd_started = started
		expected = vim.fs.joinpath(projects, "fresh", "main")
	]])
	MiniTest.expect.equality(child.lua_get("cwd_started"), child.lua_get("expected"))
end

T["a committed artifact launch is listed under its intended checkout before Git or middleware finishes"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects, artifacts = root .. "/projects", root .. "/artifacts"
		local cwd = projects .. "/sample/feature"
		local task = artifacts .. "/sample/feature/task.md"
		local project_ready, checkout_ready, middleware_ready, confirm
		local projects_started, links, git_queries = 0, 0, 0
		package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() error("unexpected file open") end }
		require("neoplane").setup({
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" }, templates = {}, middlewares = { "hold" },
			term_panel = { width = 40, keybindings = {} },
		})
		local git = require("neoplane.git")
		local terms = require("neoplane.terms")
		local commands = require("neoplane.terms.artifacts.commands")
		local active = require("neoplane.terms.artifacts.active")
		local host = require("neoplane.terms.host")
		local function items()
			return terms.panel_history.filter(function(item) return item.key == "do:feature" end)
		end
		git.ensure_project = function(project, continue)
			assert(project == "sample" and not vim.uv.fs_stat(cwd))
			assert(#items() == 1 and items()[1].cwd == cwd and host.current())
			projects_started = projects_started + 1
			project_ready = continue
		end
		git.ensure_worktree = function(dir, continue)
			assert(dir == cwd)
			if vim.uv.fs_stat(dir) then return continue(true) end
			checkout_ready = continue
		end
		package.loaded["neoplane.helpers.confirm"] = function(_, answer) confirm = answer end
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			middleware_ready = function() continue(vim.tbl_extend("force", {}, item)) end
		end
		require("neoplane.terms.artifacts.cwd").link = function(dir)
			assert(dir == cwd and vim.uv.fs_stat(cwd))
			links = links + 1
		end
		local definition = {
			name = "do:feature", cmd = "pwd; cat", cwd = cwd, artifact_dir = vim.fs.dirname(task),
			checkout_project = "sample", checkout_branch = "feature", task_path = task, task_project = "sample",
		}
		local needs_confirmation = vim.tbl_extend("force", {}, definition, { confirm = true })
		commands.run(needs_confirmation)
		assert(#items() == 0 and not host.current() and projects_started == 0)
		confirm(false)
		assert(projects_started == 0 and not active.has(task))
		commands.run(needs_confirmation)
		confirm(true)
		local pending, blank = items()[1], host.current().bufnr
		assert(pending and vim.bo[blank].buftype ~= "terminal" and active.is_busy(task))
		assert(active.occupancy().count == 1 and links == 0)
		confirm = nil
		commands.run(needs_confirmation)
		assert(confirm)
		confirm(true)
		terms.start({ key = definition.name, cwd = cwd })
		local system = vim.system
		vim.system = function(cmd, opts, done)
			if opts and opts.cwd == cwd then
				assert(vim.uv.fs_stat(cwd), "a panel Git query used the missing checkout")
				git_queries = git_queries + 1
			end
			return system(cmd, opts, done)
		end
		terms.raise_panel()
		local rows = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		assert(vim.iter(rows):any(function(line) return line:find("feature", 1, true) ~= nil end))
		assert(git_queries == 0)
		assert(projects_started == 1 and #items() == 1)
		project_ready(projects .. "/sample/main")
		assert(checkout_ready and not middleware_ready and links == 0)
		vim.fn.mkdir(cwd, "p")
		checkout_ready(true)
		assert(items()[1] == pending and middleware_ready and links == 1)
		assert(vim.bo[blank].buftype ~= "terminal")
		middleware_ready()
		assert(#items() == 1 and items()[1] == pending and pending.status == "idle")
		assert(vim.bo[blank].buftype == "terminal" and active.is_busy(task) and active.occupancy().count == 1)
		assert(vim.wait(3000, function()
			return vim.tbl_contains(vim.api.nvim_buf_get_lines(blank, 0, -1, false), cwd)
		end, 10))
		assert(vim.wait(3000, function() return git_queries > 0 end, 10), "the panel kept the missing-checkout result")
		terms.kill_in_dir(cwd)
		vim.fn.delete(root, "rf")
	]])
end

T["a preparing step getting its cwd stays behind a term used since"] = function()
	child.lua([[
		local cwd = "/projects/sample/feature"
		local checkout_ready, step_held
		local toggled = 0
		package.loaded["neoplane.config"] = {
			dirs = { projects = "/projects", artifacts = "/artifacts" },
			middlewares = { "held" }, on_status = function() end,
			terminal = { layout = "split", split = { side = "bottom", size = function() return 5 end } },
		}
		package.loaded["neoplane.middlewares.held"] = function(item)
			if item.key ~= "work" then return item end
			step_held = true
		end
		package.loaded["neoplane.git"] = {
			ensure_project = function(_, callback) callback("/projects/sample/main") end,
			ensure_worktree = function(dir, callback)
				if dir == cwd and not checkout_ready then checkout_ready = callback else callback(true) end
			end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { link = function() end, contains = function() return false end }
		package.loaded["neoplane.terms.create_term"] = {
			new = function() return { focus = function() end, toggle = function() toggled = toggled + 1 end } end,
		}
		package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback) callback({}) end }
		local terms = require("neoplane.terms")
		require("neoplane.terms.artifacts.commands").run({
			name = "work", cmd = "echo done", cwd = cwd, artifact_dir = "/artifacts/sample/feature",
			checkout_project = "sample", checkout_branch = "feature",
			task_path = "/artifacts/sample/feature/task.md", task_project = "sample",
		})
		terms.focus({ key = "shell", cmd = "sh", cwd = "/projects/sample", artifact_dir = "/artifacts/sample" })
		checkout_ready(true)
		assert(step_held)
		terms.toggle({ cwd = "/projects/sample" })
		assert(toggled == 1, toggled)
	]])
end

T["failed forks disappear and can be retried"] = function()
	child.lua([[
		local ready, panel_history
		package.loaded["neoplane.config"] = { dirs = { projects = "/projects" } }
		package.loaded["neoplane.git"] = {
			ensure_project = function(_, callback) ready = callback end,
			ensure_worktree = function(_, callback) ready = callback end,
		}
		package.loaded["neoplane.terms.create_term"] = {}
		package.loaded["neoplane.terms.term_panel"] = {
			open = function(history) panel_history = history end,
		}
		local terms = require("neoplane.terms")
		local commands = require("neoplane.terms.artifacts.commands")
		local active = require("neoplane.terms.artifacts.active")
		terms.raise_panel()
		local function items()
			return panel_history.filter(function(item) return not item.artifact end)
		end
		local definition = {
			name = "do:feature", cmd = "echo done", hidden = true, cwd = "/projects/sample/feature",
			checkout_project = "sample", checkout_branch = "feature",
			task_path = "/artifacts/sample/feature/task.md", task_project = "sample",
		}
		commands.run(vim.deepcopy(definition))
		local number = items()[1].instance_count
		ready(nil)
		assert(#items() == 0 and not active.has(definition.task_path))
		commands.run(vim.deepcopy(definition))
		assert(#items() == 1 and items()[1].instance_count == number)
		ready("/projects/sample/main")
		ready(false)
		assert(#items() == 0 and not active.has(definition.task_path))
		commands.run(vim.deepcopy(definition))
		assert(#items() == 1 and active.has(definition.task_path))
	]])
end

T["manual artifact checkout failure reports once and releases the claim"] = MiniTest.new_set({
	parametrize = { { "project" }, { "worktree" }, { "raised" }, { "handler raises" } },
})

T["manual artifact checkout failure reports once and releases the claim"]["after delayed preparation"] = function(
	failure
)
	child.lua(
		[[
		local failure = ...
		local root = vim.fn.tempname()
		local projects, artifacts = root .. "/projects", root .. "/artifacts"
		local repo, cwd = projects .. "/sample/main", projects .. "/sample/feature"
		local task = artifacts .. "/sample/feature/task.md"
		local notices, calls, lookup, ready = {}, {}, nil, nil
		vim.notify = function(message) table.insert(notices, message) end
		require("neoplane").setup({
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" }, templates = {}, middlewares = {},
		})
		if failure == "project" or failure == "handler raises" then
			package.loaded["neoplane.helpers.system"] = function(command, _, done)
				assert(command[1] == "gh" and command[2] == "repo" and command[3] == "view", vim.inspect(command))
				lookup = function() done({ code = 1, stderr = "unavailable test repo" }) end
			end
		end
		local git = require("neoplane.git")
		if failure == "worktree" then
			local function run(args)
				local result = vim.system(vim.list_extend({ "git", "-C", repo }, args), { text = true }):wait()
				assert(result.code == 0, result.stderr)
			end
			vim.fn.mkdir(repo, "p")
			run({ "init", "-b", "main" })
			run({ "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Test" })
			run({ "worktree", "add", "-b", "feature", root .. "/occupied" })
		elseif failure == "raised" then
			git.ensure_project = function(_, done) ready = function() done(repo) end end
			git.ensure_worktree = function() error("checkout preparation raised", 0) end
		end
		local terms = require("neoplane.terms")
		local commands = require("neoplane.terms.artifacts.commands")
		local active = require("neoplane.terms.artifacts.active")
		local function items()
			return terms.panel_history.filter(function(item) return item.task_path == task end)
		end
		local detached
		terms.subscribe(function(event, item)
			if item.task_path == task and event.type == "detach" then detached = event end
		end)
		commands.run({ name = "manual", cmd = "cat", cwd = cwd, hidden = true,
			checkout_project = "sample", checkout_branch = "feature", task_path = task, task_project = "sample",
			on_failure = function(code, reason)
				table.insert(calls, { code = code, reason = reason, released = not active.has(task) and #items() == 0 })
				if failure == "handler raises" then error("on_failure raised", 0) end
			end })
		assert(#calls == 0 and active.has(task) and #items() == 1)
		if lookup or ready then
			local ok, err = pcall(lookup or ready)
			assert(ok == (failure ~= "handler raises") and (ok or tostring(err):find("on_failure raised", 1, true)), tostring(err))
		end
		assert(vim.wait(3000, function() return not active.has(task) end, 5))
		assert(#calls == 1 and calls[1].code == nil and calls[1].released, vim.inspect({ calls, notices }))
		assert(calls[1].reason == ({ project = "no checkout of sample", worktree = "no worktree at " .. cwd,
			raised = "checkout preparation raised", ["handler raises"] = "no checkout of sample" })[failure])
		assert(detached and not detached.dismissed and #items() == 0)
		local diagnostic = vim.tbl_filter(function(notice)
			return notice:find("Failed to look up repo", 1, true) or notice:find("Failed to create worktree", 1, true)
		end, notices)
		assert(#diagnostic == (failure == "raised" and 0 or 1), vim.inspect(notices))
		vim.fn.delete(root, "rf")
	]],
		{ failure }
	)
end

T["artifact preparation reports a step recording error after checkout"] = MiniTest.new_set({
	parametrize = { { "handled" }, { "handler raises" }, { "unhandled" } },
})

T["artifact preparation reports a step recording error after checkout"]["before handing off to a job"] = function(
	reporting
)
	child.lua(
		[[
		local reporting = ...
		local root = vim.fn.tempname()
		local projects, artifacts = root .. "/projects", root .. "/artifacts"
		local checkout = projects .. "/sample/feature"
		local task = artifacts .. "/sample/feature/task.md"
		local source = vim.fs.joinpath(vim.fs.dirname(task), "missing.md")
		vim.fn.mkdir(vim.fs.dirname(task), "p")
		vim.fn.writefile({}, task)
		vim.fn.mkdir(checkout, "p")
		require("neoplane").setup({ dirs = { projects = projects, artifacts = artifacts }, templates = {}, middlewares = {} })
		local active = require("neoplane.terms.artifacts.active")
		local terms = require("neoplane.terms")
		local git = require("neoplane.git")
		local ready, detach
		local calls = {}
		local function listed()
			return terms.panel_history.filter(function(item) return item.task_path == task end)
		end
		git.ensure_project = function(_, done) done(checkout) end
		git.ensure_worktree = function(_, done) ready = function() done(true) end end
		terms.subscribe(function(event, item)
			if item.task_path == task and event.type == "detach" then detach = event end
		end)
		require("neoplane.terms.artifacts.commands").run({ name = "manual", cmd = "cat", cwd = checkout, hidden = true,
			checkout_project = "sample", checkout_branch = "feature", task_path = task, task_project = "sample",
			step_source = source, step_label = "Record me",
			on_failure = reporting ~= "unhandled" and function(code, reason)
				table.insert(calls, { code = code, reason = reason, released = #listed() == 0 and not active.has(task) })
				if reporting == "handler raises" then error("recording failure handler raised", 0) end
			end or nil })
		assert(ready and #listed() == 1 and active.is_busy(task) and not vim.uv.fs_stat(source))
		local ok, err = pcall(ready)
		assert(ok == (reporting == "handled"), tostring(err))
		if reporting == "unhandled" then
			assert(#calls == 0 and tostring(err):find("E484", 1, true), tostring(err))
		else
			assert(#calls == 1 and calls[1].code == nil and calls[1].released, vim.inspect(calls))
			assert(calls[1].reason:find("E484", 1, true), vim.inspect(calls))
			if not ok then assert(tostring(err):find("recording failure handler raised", 1, true), tostring(err)) end
		end
		assert(#listed() == 0 and not active.has(task) and detach and not detach.dismissed)
		vim.fn.delete(root, "rf")
	]],
		{ reporting }
	)
end

T["cancelling an artifact launch during step recording wins over a read error"] = MiniTest.new_set({
	parametrize = { { true }, { false } },
})

T["cancelling an artifact launch during step recording wins over a read error"]["with a real BufReadPost"] = function(
	with_handler
)
	child.lua(
		[[
		local with_handler = ...
		local root = vim.fn.tempname()
		local projects, artifacts = root .. "/projects", root .. "/artifacts"
		local checkout = projects .. "/sample/feature"
		local task = artifacts .. "/sample/feature/task.md"
		vim.fn.mkdir(checkout, "p")
		vim.fn.mkdir(vim.fs.dirname(task), "p")
		vim.fn.writefile({ "Task" }, task)
		require("neoplane").setup({ dirs = { projects = projects, artifacts = artifacts }, templates = {}, middlewares = {} })
		local active = require("neoplane.terms.artifacts.active")
		local terms = require("neoplane.terms")
		local git = require("neoplane.git")
		local ready, reads, jobs, failures, detached = nil, 0, 0, {}, {}
		local function listed()
			return terms.panel_history.filter(function(item) return item.task_path == task end)
		end
		git.ensure_project = function(_, done) done(checkout) end
		git.ensure_worktree = function(_, done) ready = function() done(true) end end
		terms.subscribe(function(event, item)
			if item.task_path == task and event.type == "detach" then table.insert(detached, event) end
		end)
		vim.cmd.edit(task)
		vim.api.nvim_create_autocmd("BufReadPost", { buffer = vim.api.nvim_get_current_buf(), once = true, callback = function()
			reads = reads + 1
			terms.kill_in_dir(checkout)
			error("step reload failed after cancellation", 0)
		end })
		vim.api.nvim_create_autocmd("TermOpen", { callback = function() jobs = jobs + 1 end })
		require("neoplane.terms.artifacts.commands").run({ name = "manual", cmd = "cat", cwd = checkout, hidden = true,
			checkout_project = "sample", checkout_branch = "feature", task_path = task, task_project = "sample",
			step_source = task, step_label = "Record me",
			on_failure = with_handler and function(_, reason) table.insert(failures, reason) end or nil })
		assert(ready and #listed() == 1 and active.is_busy(task) and reads == 0)
		local ok, err = pcall(ready)
		ready()
		assert(reads == 1 and jobs == 0 and #listed() == 0 and not active.has(task))
		assert(#detached == 1 and detached[1].cancelled and detached[1].dismissed and not detached[1].failure)
		assert(ok and #failures == 0, vim.inspect({ err, failures }))
		vim.fn.delete(root, "rf")
	]],
		{ with_handler }
	)
end

T["worktree steps are hidden while the task is in the merge queue"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "main")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		local source = vim.fs.joinpath(folder, "task.md")
		local flat = vim.fs.joinpath(folder, "flat.task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.mkdir(folder, "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		vim.fn.writefile({ "---", "approved: true", "---", "flat" }, flat)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local branch = require("neoplane.terms.artifacts.paths").source(source).branch
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", branch), "p")
		local steps = {
			{ name = "diff", fork = "fork", source = "task.md", command = "echo diff" },
			{ name = "rebase", fork = "required", source = "task.md", command = "echo rebase" },
			{ name = "note", source = "task.md", command = "echo note" },
			{ name = "plain", fork = "default", source = "task.md", command = "echo plain" },
		}
		local function offered(file)
			return vim.tbl_map(function(item)
				return item.name:match("^[^:]+")
			end, commands.for_file({ cwd = cwd, file = file or source, steps = steps }))
		end
		assert(vim.deep_equal(offered(), { "diff", "rebase", "note", "plain" }), vim.inspect(offered()))
		vim.fn.writefile({ "" }, vim.fs.joinpath(folder, "mergeable.txt"))
		assert(vim.deep_equal(offered(), { "note", "plain" }), vim.inspect(offered()))
		assert(#offered(flat) == 0, vim.inspect(offered(flat)))
		assert(not commands.is_enabled({ cwd = cwd, file = source, step = steps[1] }))
		assert(commands.is_enabled({ cwd = cwd, file = source, step = steps[3] }))
		vim.fn.writefile({ "---", "fork: false", "approved: true", "---", "task" }, source)
		assert(vim.deep_equal(offered(), { "note", "plain" }), vim.inspect(offered()))
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		vim.fn.writefile({ "abc" }, vim.fs.joinpath(folder, "merged.txt"))
		assert(vim.deep_equal(offered(), { "diff", "rebase", "note", "plain" }), vim.inspect(offered()))
	]])
end

T["a presence-based step refused while queued fires once the task leaves the queue"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", "main"), "p")
		vim.fn.mkdir(folder, "p")
		vim.fn.writefile({ "task" }, vim.fs.joinpath(folder, "task.md"))
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			tasks = {},
			steps = {
				{ name = "review", fork = "fork", target = "review.md", auto = { "go.txt" }, command = { cmd = "review" } },
				{ name = "note", target = "note.md", auto = { "go.txt" }, command = { cmd = "note" } },
			},
		}
		local started = {}
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			set_fork_cwd = function() end,
			finish_fork = function() end,
			start = function(definition) table.insert(started, definition.name:match("^[^:]+")) end,
		}
		package.loaded["neoplane.git"] = {
			ensure_project = function(project, callback) callback(vim.fs.joinpath(projects, project, "main")) end,
			ensure_worktree = function(_, callback) callback(true) end,
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local branch = require("neoplane.terms.artifacts.paths").source(vim.fs.joinpath(folder, "task.md")).branch
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", branch), "p")
		local function task()
			local present = {}
			for name in vim.fs.dir(folder) do
				present[name] = true
			end
			return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), present = present }
		end
		local auto = require("neoplane.terms.artifacts.auto")
		vim.fn.writefile({ "" }, vim.fs.joinpath(folder, "mergeable.txt"))
		vim.fn.writefile({ "" }, vim.fs.joinpath(folder, "go.txt"))
		auto.check({ task() })
		auto.check({ task() })
		assert(vim.deep_equal(started, { "note" }), vim.inspect(started))
		vim.fn.delete(vim.fs.joinpath(folder, "mergeable.txt"))
		auto.check({ task() })
		auto.check({ task() })
		assert(vim.deep_equal(started, { "note", "review" }), vim.inspect(started))
	]])
end

T["a step that fired before the task was queued does not fire again when it leaves the queue"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", "main"), "p")
		vim.fn.mkdir(folder, "p")
		vim.fn.writefile({ "task" }, vim.fs.joinpath(folder, "task.md"))
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			tasks = {},
			steps = {
				{ name = "review", fork = "fork", target = "review.md", auto = { "go.txt" }, command = { cmd = "review" } },
			},
		}
		local started, hidden = {}, nil
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			set_fork_cwd = function() end,
			finish_fork = function() end,
			start = function(definition)
				hidden = definition.hidden
				table.insert(started, definition.name:match("^[^:]+"))
			end,
		}
		package.loaded["neoplane.git"] = {
			ensure_project = function(project, callback) callback(vim.fs.joinpath(projects, project, "main")) end,
			ensure_worktree = function(_, callback) callback(true) end,
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local branch = require("neoplane.terms.artifacts.paths").source(vim.fs.joinpath(folder, "task.md")).branch
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", branch), "p")
		local function task()
			local present = {}
			for name in vim.fs.dir(folder) do
				present[name] = true
			end
			return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), present = present }
		end
		local auto = require("neoplane.terms.artifacts.auto")
		vim.fn.writefile({ "" }, vim.fs.joinpath(folder, "go.txt"))
		auto.check({ task() })
		assert(vim.deep_equal(started, { "review" }), vim.inspect(started))
		assert(hidden, "Presence-based steps start hidden")
		vim.fn.writefile({ "" }, vim.fs.joinpath(folder, "mergeable.txt"))
		auto.check({ task() })
		auto.check({ task() })
		vim.fn.delete(vim.fs.joinpath(folder, "mergeable.txt"))
		auto.check({ task() })
		assert(vim.deep_equal(started, { "review" }), vim.inspect(started))
	]])
end

T["source_branch resolves to the first default branch with a local ref"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local cwd = vim.fs.joinpath(projects, "sample", "master")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		local output = vim.fn.system({ "git", "init", "-b", "master", cwd })
		assert(vim.v.shell_error == 0, output)
		output = vim.fn.system({ "git", "-C", cwd, "-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial" })
		assert(vim.v.shell_error == 0, output)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main", "master" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local definitions = require("neoplane.terms.artifacts.commands").for_file({
			cwd = cwd,
			file = source,
			steps = { { name = "show", source = "task.md", command = { cmd = "show {source_branch}" } } },
		})
		assert(#definitions == 1 and definitions[1].cmd == "show master", vim.inspect(definitions))
	]])
end

T["a repository directly under projects offers no writable step"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local repo = vim.fs.joinpath(projects, "sample")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		local commands = require("neoplane.terms.artifacts.commands")
		local steps = {
			{ name = "plain", source = "task.md" },
			{ name = "fork", fork = "fork", source = "task.md" },
			{ name = "required", fork = "required", source = "task.md" },
		}
		local function names(cwd)
			return vim.tbl_map(function(item) return item.step_label end, commands.for_file({ cwd = cwd, file = source, steps = steps }))
		end
		direct = names(repo)
		direct_enabled = {}
		for _, step in ipairs(steps) do
			direct_enabled[step.name] = commands.is_enabled({ cwd = repo, file = source, step = step })
		end
		local branch = require("neoplane.terms.artifacts.paths").source(source).branch
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", "main"), "p")
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", branch), "p")
		layout = names(vim.fs.joinpath(projects, "sample", "main"))
	]])
	assert.same({ "plain" }, child.lua_get("direct"))
	assert.same({ plain = true, fork = false, required = false }, child.lua_get("direct_enabled"))
	assert.same({ "plain", "fork", "required" }, child.lua_get("layout"))
end

T["resuming a writable step in a repository directly under projects is refused"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local repo = vim.fs.joinpath(projects, "sample")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "step: implement", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
			steps = { { name = "implement", fork = "fork", source = "task.md", command = { tag = "agent" } } },
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() return repo end }
		package.loaded["neoplane.terms"] = { fork = function() error("Unexpected start") end }
		vim.cmd.edit(vim.fn.fnameescape(source))
		notified = {}
		vim.notify = function(message) table.insert(notified, message) end
		require("neoplane.terms.artifacts.commands").resume_current_file()
	]])
	assert.same(
		{ "Step implement is not available for " .. child.lua_get("vim.api.nvim_buf_get_name(0)") },
		child.lua_get("notified")
	)
end

T["a plain step in a repository directly under projects runs at its root without cloning"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		repo = vim.fs.joinpath(projects, "sample")
		local source = vim.fs.joinpath(artifacts, "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function() return {} end
		system_calls, started = {}, {}
		vim.system = function(command) table.insert(system_calls, table.concat(command, " ")) error("Unexpected command") end
		package.loaded["neoplane.helpers.frontmatter"] = { update = function() end }
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			set_fork_cwd = function() end,
			finish_fork = function() end,
			start = function(definition) table.insert(started, definition.cwd) end,
		}
		local commands = require("neoplane.terms.artifacts.commands")
		local definitions = commands.for_file({
			cwd = repo,
			file = source,
			steps = { { name = "plain", command = { cmd = "echo {cwd}" } } },
		})
		assert(#definitions == 1)
		built_cwd = definitions[1].cwd
		commands.run(definitions[1])
		assert(vim.wait(1000, function() return #started == 1 end))
	]])
	assert.same(child.lua_get("repo"), child.lua_get("built_cwd"))
	assert.same({ child.lua_get("repo") }, child.lua_get("started"))
	assert.same({}, child.lua_get("system_calls"))
end

T["default and nil branches skip the related checkout lookup for steps and task executables"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = vim.fs.joinpath(root, "projects")
		local artifacts = vim.fs.joinpath(root, "artifacts")
		local main = vim.fs.joinpath(projects, "sample", "main")
		local other = vim.fs.joinpath(projects, "sample", "other")
		local folder = vim.fs.joinpath(artifacts, "sample", "scope", "feature")
		local source = vim.fs.joinpath(folder, "task.md")
		vim.fn.mkdir(main, "p")
		vim.fn.mkdir(folder, "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		package.loaded["neoplane.config"] = {
			dirs = { projects = projects, artifacts = artifacts },
			default_branches = { "main" },
		}
		require("neoplane.terms.artifacts.tasks").executables = function()
			return { vim.fs.joinpath(folder, "check") }
		end
		local paths = require("neoplane.terms.artifacts.paths")
		local commands = require("neoplane.terms.artifacts.commands")
		local lookups = 0
		local checkouts = paths.checkouts
		paths.checkouts = function(path)
			lookups = lookups + 1
			return checkouts(path)
		end
		local step = { name = "note", source = "task.md", command = "echo note" }
		local function offered(cwd, expected)
			local names = vim.tbl_map(function(item)
				return item.name:match("^[^:]+")
			end, commands.for_file({ cwd = cwd, file = source, steps = { step } }))
			assert(vim.deep_equal(names, expected), vim.inspect(names))
		end
		offered(main, { "note", "script" })
		assert(commands.is_enabled({ cwd = main, file = source, step = step }))
		assert(lookups == 0, lookups)
		vim.fn.system({ "git", "init", "-b", "main", main })
		offered(main, { "note", "script" })
		assert(commands.is_enabled({ cwd = main, file = source, step = step }))
		assert(lookups == 0, lookups)
		vim.fn.system({ "git", "init", "-b", "other", other })
		offered(other, {})
		assert(lookups == 1, lookups)
		paths.link(other, folder, source)
		offered(other, { "note", "script" })
		assert(lookups == 2, lookups)
		local function enabled(branch, matches)
			return commands.is_enabled({
				cwd = other,
				file = source,
				step = step,
				current_branch = function() return branch end,
				checkouts = function() return matches end,
			})
		end
		assert(enabled("main", {}))
		assert(not enabled("topic", {}))
		assert(enabled("topic", { other }))
		assert(lookups == 2, lookups)
	]])
end

return T
