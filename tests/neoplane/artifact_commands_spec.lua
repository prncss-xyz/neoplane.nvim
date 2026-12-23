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
		vim.fn.writefile({ "task" }, source)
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
		vim.fn.writefile({ "walkthrough" }, walkthrough)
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
			{ name = "callback", fork = "fork", source = "task.md", on_success = function(vars)
				calls = calls + 1
				assert(vars.source == '"' .. source .. '"')
			end },
			{ name = "noop", source = "task.md" },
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
		package.loaded["neoplane.terms"] = { fork = function() return {} end, finish_fork = function() end, start = function() error("Unexpected terminal") end }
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

T["running a step records its name, variant and time in the source frontmatter"] = function()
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
					{ name = "plain", source = "task.md" },
					{ name = "pick", source = "task.md", variants = { "a", "b" } },
				},
			})
			commands.run(definitions[index])
		end
		run(2)
		created = require("neoplane.yaml").read_file(source)
		created_body = vim.list_slice(vim.fn.readfile(source), 4)
		vim.fn.writefile({ "---", "status: ready", "step: old", "time: old", "---", "", "body" }, source)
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
	MiniTest.expect.equality(child.lua_get("overridden"), { status = "ready", step = "plain", time = "2026-01-01T00:00:02Z" })
	MiniTest.expect.equality(child.lua_get("buffer"), child.lua_get("saved"))
	MiniTest.expect.equality(child.lua_get("modified"), false)
	local recorded = { status = "ready", step = "pick:b", time = "2026-01-01T00:00:03Z" }
	MiniTest.expect.equality(child.lua_get("recorded"), recorded)
	MiniTest.expect.equality(child.lua_get("unsaved_buffer"), { status = "ready", step = "plain", time = "2026-01-01T00:00:04Z" })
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
			assert(#items == 2)
			local command = vim.iter(items):find(function(item) return vim.startswith(item.name, "command:") end)
			assert(command and command.step_label == nil)
			assert(vim.iter(items):any(function(item) return item.step_label == "plan" end))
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
			return { name = item.name, title = item.title, resume = item.resume, prompt = item.prompt }
		end, runs) }
	]])
	local levels = child.lua_get("vim.log.levels")
	MiniTest.expect.equality(child.lua_get("result"), {
		notified = { levels.WARN, levels.ERROR, levels.ERROR, levels.ERROR, levels.ERROR },
		runs = { { name = "plan:b:main:feature", title = "plan:b:main:feature", resume = true } },
	})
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
		vim.fn.writefile({ "task" }, source)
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
		for _, item in ipairs(definitions()) do
			assert(item.cwd == vim.fs.joinpath(projects, "sample", branch), item.cwd)
			assert(item.artifact_dir == vim.fs.dirname(source))
			assert(item.refusal == nil)
		end
		vim.fn.writefile({ "---", "fork: false", "---", "task" }, source)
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
		vim.fn.writefile({ "---", "fork: maybe", "---", "task" }, source)
		assert(not pcall(definitions))
		vim.fn.writefile({ "task" }, source)
		for _, invalid in ipairs({
			{ name = "fork", source = "task.md", fork = "yes", command = "echo" },
			{ name = "boolean", source = "task.md", fork = true, command = "echo" },
			{ name = "false", source = "task.md", fork = false, command = "echo" },
		}) do
			assert(not pcall(commands.for_file, { cwd = cwd, file = source, steps = { invalid } }))
		end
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
			steps = { { name = "merge", source = "task.md", fork = "required", command = { tag = "agent", prompt = "merge" } } },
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
		package.loaded["neoplane.terms"] = { fork = function() return {} end, finish_fork = function() end, start = function(item) started = item end }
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
			config.steps = { { name = "do", source = "task.md", fork = case.fork, command = { tag = "agent", prompt = "do" } } }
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
		vim.fn.writefile({ "task" }, source)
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
		vim.fn.writefile({ "task" }, task)
		package.loaded["neoplane.config"] = {
			dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = artifacts },
			default_branches = { "main" },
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
		vim.fn.writefile({ "plan" }, plan)
		check(task, plan)
		check(plan, plan)
		local paths = require("neoplane.terms.artifacts.paths")
		assert(#paths.branches(paths.source(plan)) == 1)
		for _, target in ipairs(step.target) do
			local path = vim.fs.joinpath(folder, target)
			vim.fn.writefile({ "done" }, path)
			assert(#definitions(task) == 0)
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
			assert(runs[1].prompt == nil)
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
		vim.fn.writefile({ "task" }, task)
		vim.fn.writefile({ "plan" }, plan)
		vim.fn.writefile({ "flat" }, flat)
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
		assert(count(task) == 0)
		statuses[task] = "inbox"
		assert(count(task) == 0)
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
		statuses[flat] = "inbox"
		assert(#commands.for_file({ cwd = cwd, file = flat, steps = { flat_step } }) == 0)
		statuses[flat] = "ready"
		assert(#commands.for_file({ cwd = cwd, file = flat, steps = { flat_step } }) == 1)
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
		vim.fn.writefile({ "task" }, vim.fs.joinpath(folder, "task.md"))
		vim.fn.writefile({ "cancelled" }, cancellation)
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
		local identity = require("neoplane.terms.artifacts.paths").source(cancellation, "cancellation.md")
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
		vim.fn.writefile({ "task" }, source)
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
		package.loaded["neoplane.terms"] = { fork = function() return {} end, finish_fork = function() end, start = function(definition) started = definition.cwd end }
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

T["preparing steps are visible, inert, active, and launch only once"] = function()
	child.lua([[
		local cwd = "/projects/sample/feature"
		local task = "/artifacts/sample/feature/task.md"
		local project_ready, checkout_ready, middleware_ready, panel_history
		local projects, spawned, focused = 0, 0, 0
		package.loaded["neoplane.config"] = {
			dirs = { projects = "/projects", artifacts = "/artifacts" },
			middlewares = { "test_fork" },
			on_status = function() end,
		}
		package.loaded["neoplane.git"] = {
			ensure_project = function(_, callback)
				projects = projects + 1
				project_ready = callback
			end,
			ensure_worktree = function(_, callback)
				if checkout_ready then callback(true) else checkout_ready = callback end
			end,
		}
		package.loaded["neoplane.middlewares.test_fork"] = function(item, callback)
			middleware_ready = function(err) callback(vim.tbl_extend("force", {}, item), err) end
		end
		package.loaded["neoplane.terms.get_commands"] = {
			get_commands = function(_, _, callback) callback({}) end,
		}
		package.loaded["neoplane.terms.artifacts.cwd"] = { context_dir = function() end, link = function() end, contains = function() return false end }
		package.loaded["neoplane.terms.create_term"] = {
			new = function()
				spawned = spawned + 1
				return { focus = function() focused = focused + 1 end }
			end,
		}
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
			name = "do:feature", cmd = "echo done", cwd = cwd, artifact_dir = "/artifacts/sample/feature",
			checkout_project = "sample", checkout_branch = "feature",
			task_path = task, task_project = "sample",
		}
		commands.run(vim.deepcopy(definition))
		assert(#items() == 1 and items()[1].status == "preparing")
		assert(active.has(task) and active.projects().sample == 1)
		local number = items()[1].instance_count
		local query = { instance_count = number }
		terms.focus(query)
		terms.toggle(query)
		terms.restart(query)
		terms.kill_in_dir(cwd)
		terms.read(number, {}, function() error("Unexpected read") end)
		items()[1].term:put("hello")
		commands.run(vim.deepcopy(definition))
		terms.start({ key = definition.name, cwd = cwd })
		assert(projects == 1 and spawned == 0 and focused == 0)
		project_ready("/projects/sample/main")
		assert(#items() == 1 and items()[1].status == "preparing")
		checkout_ready(true)
		assert(spawned == 0 and items()[1].status == "preparing")
		commands.run(vim.deepcopy(definition))
		assert(projects == 1)
		middleware_ready()
		assert(spawned == 1 and focused == 1)
		assert(#items() == 1 and items()[1].status == "idle" and items()[1].instance_count == number)
		assert(active.has(task) and active.projects().sample == 1)
		local retry = vim.deepcopy(definition)
		retry.name = "retry:feature"
		commands.run(vim.deepcopy(retry))
		project_ready("/projects/sample/main")
		local failure
		vim.notify = function(message) failure = message end
		middleware_ready("Could not prepare agent")
		assert(failure == "Could not prepare agent" and #items() == 1)
		assert(active.projects().sample == 1)
		retry.confirm = true
		package.loaded["neoplane.helpers.confirm"] = function(_, callback) callback(false) end
		commands.run(vim.deepcopy(retry))
		project_ready("/projects/sample/main")
		assert(#items() == 1 and spawned == 1)
		assert(active.projects().sample == 1)
		local opened
		package.loaded["neoplane.config"].create = function(path) opened = path end
		package.loaded["neoplane.helpers.project_file"] = { get_project_file = function() return cwd .. "/README.md" end }
		retry.confirm, retry.cmd, retry.tag = nil, nil, "open"
		commands.run(vim.deepcopy(retry))
		assert(#items() == 2 and items()[1].status == "preparing")
		commands.run(vim.deepcopy(retry))
		project_ready("/projects/sample/main")
		assert(opened == cwd .. "/README.md" and #items() == 1 and spawned == 1)
	]])
end

T["failed forks disappear and can be retried"] = function()
	child.lua([[
		local ready, panel_history
		package.loaded["neoplane.config"] = { dirs = {} }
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
			name = "do:feature", cmd = "echo done", cwd = "/projects/sample/feature",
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
		vim.fn.writefile({ "task" }, source)
		vim.fn.writefile({ "flat" }, flat)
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
		assert(vim.deep_equal(offered(flat), { "note", "plain" }), vim.inspect(offered(flat)))
		assert(not commands.is_enabled({ cwd = cwd, file = source, step = steps[1] }))
		assert(commands.is_enabled({ cwd = cwd, file = source, step = steps[3] }))
		vim.fn.writefile({ "---", "fork: false", "---", "task" }, source)
		assert(vim.deep_equal(offered(), { "note", "plain" }), vim.inspect(offered()))
		vim.fn.writefile({ "task" }, source)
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
				{ name = "review", fork = "fork", source = "task.md", target = "review.md", auto = { "go.txt" }, command = { cmd = "review" } },
				{ name = "note", source = "task.md", target = "note.md", auto = { "go.txt" }, command = { cmd = "note" } },
			},
		}
		local started = {}
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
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
			return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), present = present, flat = false }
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
				{ name = "review", fork = "fork", source = "task.md", target = "review.md", auto = { "go.txt" }, command = { cmd = "review" } },
			},
		}
		local started, hidden = {}, nil
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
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
			return { project = "sample", cwd = folder, path = vim.fs.joinpath(folder, "task.md"), present = present, flat = false }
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
		vim.fn.writefile({ "task" }, source)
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
		vim.fn.writefile({ "task" }, source)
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
	assert.same({ "Step implement is not available for " .. child.lua_get("vim.api.nvim_buf_get_name(0)") }, child.lua_get("notified"))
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
			finish_fork = function() end,
			start = function(definition) table.insert(started, definition.cwd) end,
		}
		local commands = require("neoplane.terms.artifacts.commands")
		local definitions = commands.for_file({
			cwd = repo,
			file = source,
			steps = { { name = "plain", source = "task.md", command = { cmd = "echo {cwd}" } } },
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
		vim.fn.writefile({ "task" }, source)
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
