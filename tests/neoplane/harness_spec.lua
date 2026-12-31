local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				vim.opt.runtimepath:prepend(vim.fn.getcwd())
				root = vim.fn.tempname()
				vim.env.XDG_STATE_HOME = root .. "/state"
				artifacts = root .. "/artifacts"
				target = artifacts .. "/orphan"
				vim.fn.mkdir(target, "p")
				require("neoplane").setup({
					dirs = { projects = root .. "/projects", artifacts = artifacts },
					default_branches = { "main" },
					agents = { { name = "pi" } },
					middlewares = { "agents" },
				})
				config = require("neoplane.config")
				harness = require("neoplane.harness")
				messages, calls = {}, {}
				vim.notify = function(message, level)
					table.insert(messages, { message, level })
				end
				function file(path, lines)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					assert(vim.fn.writefile(lines or {}, path) == 0)
				end
				function wait_for(predicate)
					assert(vim.wait(3000, predicate, 5), vim.inspect(messages))
				end
				function capture_process()
					local system = vim.system
					vim.system = function(cmd, opts, callback)
						if cmd[1] ~= "git" then
							table.insert(calls, { cmd = cmd, opts = opts, complete = callback })
						else
							return system(cmd, opts, callback)
						end
					end
				end
				function indexed_tasks()
					config.tasks.status = { { name = "inbox" } }
					local tasks = require("neoplane.terms.artifacts.tasks")
					local refreshed
					tasks.refresh(function() refreshed = true end)
					wait_for(function() return refreshed end)
					return tasks.get()
				end
				function submit(directory, status, draft)
					local finished = {}
					harness.create_task(draft or "Draft", directory, status or "inbox", function(success)
						table.insert(finished, success)
					end)
					return finished
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["picker includes directories without checkouts"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, target .. "/misc"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers a current project without artifacts as its misc scope"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/current/misc"))
			assert(not vim.tbl_contains(items, artifacts .. "/current"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker hides dot-prefixed directories"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/.hidden/inner", "p")
		vim.fn.mkdir(artifacts .. "/other/v1.2", "p")
		vim.fn.mkdir(artifacts .. "/other/scope/.git", "p")
		vim.fn.mkdir(artifacts .. "/.config", "p")
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/other/scope"))
			assert(vim.tbl_contains(items, artifacts .. "/other/v1.2"))
			for _, item in ipairs(items) do
				assert(not ("/" .. vim.fs.relpath(artifacts, item)):find("/%."), item)
			end
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers nothing deeper than a scope"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/scope/task/sub", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(root .. "/projects", function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same(
		{ artifacts .. "/orphan/misc", artifacts .. "/other/misc", artifacts .. "/other/scope" },
		child.lua_get("offered")
	)
end

T["picker offers the scopes of the checkout's task folders first"] = function()
	child.lua([[
		local checkout = root .. "/projects/current/work"
		vim.fn.mkdir(checkout, "p")
		assert(vim.system({ "git", "init", "-b", "work", checkout }):wait().code == 0)
		local paths = require("neoplane.terms.artifacts.paths")
		for _, folder in ipairs({ "zeta/one", "zeta/two/deeper" }) do
			vim.fn.mkdir(artifacts .. "/current/" .. folder, "p")
			paths.link(checkout, artifacts .. "/current/" .. folder)
		end
		vim.fn.mkdir(artifacts .. "/current/alpha/task", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(checkout, function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same({
		artifacts .. "/current/zeta",
		artifacts .. "/current/misc",
		artifacts .. "/current/alpha",
		artifacts .. "/orphan/misc",
	}, child.lua_get("offered"))
end

T["the regular prompt sends literal arguments to the selected wrapped headless adapter"] = function()
	child.lua([=[
		local other = root .. "/projects/calling/main"
		local destination = artifacts .. [[/destination/team's mixed scope]]
		local checkout = root .. "/projects/destination/main"
		local bin = root .. "/bin"
		vim.fn.mkdir(other, "p")
		vim.fn.mkdir(checkout, "p")
		vim.fn.mkdir(destination, "p")
		vim.cmd.cd(vim.fn.fnameescape(other))
		file(bin .. "/codex", {
			"#!/bin/sh",
			[[printf '%s\0' "$PWD" "$TASK_CONTEXT" "$WRAPPED" "$@" > "$TASK_CAPTURE"]],
			[[mkdir "$TASK_CONTEXT/skill filed"]],
			[[printf '%s\n' '---' 'status: later 2' '---' > "$TASK_CONTEXT/skill filed/task.md"]],
			[[printf '%s\n' 'ordinary artifact' > "$TASK_CONTEXT/skill filed.task.md"]],
			[[printf '%s\n' 'Planning warning from the skill']],
		})
		file(bin .. "/wrap", { "#!/bin/sh", "export WRAPPED=yes", [[exec "$@"]] })
		vim.uv.fs_chmod(bin .. "/codex", 493)
		vim.uv.fs_chmod(bin .. "/wrap", 493)
		vim.env.PATH = bin .. ":" .. vim.env.PATH
		config.tasks.create_task_skill = "custom-filer"
		config.agents = {
			{ name = "claude" },
			{
				name = "codex",
				command = {
					sandbox = "test-wrapper",
					model = "custom-model",
					effort = "medium",
					env = { TASK_CONTEXT = "{artifacts}", TASK_CAPTURE = root .. "/argv" },
				},
			},
		}
		config.middlewares = { "agents", "test-wrapper" }
		require("neoplane.agents.codex").builder = function() error("interactive adapter used") end
		package.loaded["neoplane.middlewares.test-wrapper"] = function(item, done)
			assert(item.tag == "agent" and item.agent == "codex" and item.sandbox == "test-wrapper")
			assert(item.artifacts_dir == artifacts and item.artifact_dir == destination)
			resume = function()
				item.cmd = vim.list_extend({ "wrap" }, item.cmd)
				done(item)
			end
		end
		function choose_default(choice)
			vim.ui.select = function(_, opts, cb)
				assert(opts.prompt == "Default agent:")
				cb(choice)
			end
			require("neoplane.agent_selection").select()
		end
		choose_default("codex")
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "later 2" } end }
		vim.ui.select = function(items, opts, cb)
			if opts.prompt == "Select artifact directory" then
				assert(vim.tbl_contains(items, destination), vim.inspect(items))
				cb(destination)
			else
				assert(opts.prompt == "Select task status")
				cb(items[1])
			end
		end
		local draft = "  keep 'single' and \"double quotes\"\n\n$HOME $(echo not shell) `false` {artifacts} @file\n"
		local done
		require("neoplane.helpers.prompt").create_task(false, nil, other)(function(_, send)
			send(draft, nil, function(success) done = success end)
		end)
		wait_for(function() return resume ~= nil end)
		choose_default("claude")
		config.tasks.create_task_skill = "next-task-only"
		resume()
		wait_for(function() return done ~= nil end)
		assert(done, vim.inspect(messages))
		local capture = assert(io.open(root .. "/argv", "rb"))
		local actual = vim.split(capture:read("*a"), "\0", { plain = true })
		capture:close()
		local expected = {
			checkout, destination, "yes", "exec", "--model", "custom-model", "--config", "model_reasoning_effort=medium",
			"--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox",
			[[$custom-filer destination/team's mixed scope]] .. "\nlater 2\n" .. draft, "",
		}
		assert(vim.deep_equal(actual, expected), vim.inspect(actual))
		assert(messages[#messages][1] ==
			[[Created destination/team's mixed scope/skill filed/task.md]] .. "\n\nPlanning warning from the skill")
	]=])
end

for _, case in ipairs({
	{ "pi", { "pi", "--print", "--no-session" }, "/skill:create-task-from-input" },
	{
		"claude",
		{ "claude", "-p", "--permission-mode", "acceptEdits", "--allowedTools", "Bash", "--add-dir" },
		"/create-task-from-input",
	},
	{
		"codex",
		{ "codex", "exec", "--skip-git-repo-check", "--sandbox", "workspace-write", "--add-dir" },
		"$create-task-from-input",
	},
}) do
	T[case[1] .. " invokes the default skill from an existing artifacts-only directory"] = function()
		child.lua(
			[[
			local name, expected, skill = ...
			capture_process()
			config.agents = { { name = name } }
			local scope = target .. "/scope not created"
			local done = submit(scope)
			wait_for(function() return calls[1] ~= nil end)
			if name ~= "pi" then table.insert(expected, artifacts) end
			if name == "claude" then table.insert(expected, "--") end
			table.insert(expected, skill .. " orphan/scope not created\ninbox\nDraft")
			assert(vim.deep_equal(calls[1].cmd, expected), vim.inspect(calls[1]))
			assert(calls[1].opts.cwd == target and calls[1].opts.stdin == nil)
			assert(not vim.uv.fs_stat(scope), "Neoplane created the scope")
			file(scope .. "/layout/task.md", { "---", "status: inbox", "---" })
			file(scope .. "/layout/plan.md", { "Plan" })
			calls[1].complete({ code = 0, stdout = "Ready to implement" })
			wait_for(function() return done[1] ~= nil end)
			assert(done[1] and messages[#messages][1]:find("orphan/scope not created/layout/task.md", 1, true))
		]],
			case
		)
	end
end

T["submits from the source-linked checkout of a bare nested destination"] = function()
	child.lua([[
		local task = target .. "/misc/owner/task.md"
		local notes = target .. "/misc/owner/notes"
		file(task)
		vim.fn.mkdir(notes, "p")
		local checkouts = root .. "/projects/orphan"
		for _, branch in ipairs({ "main", "linked" }) do
			assert(vim.system({ "git", "init", "-b", branch, checkouts .. "/" .. branch }):wait().code == 0)
		end
		local linked = checkouts .. "/linked"
		require("neoplane.terms.artifacts.paths").link(linked, vim.fs.dirname(task), task)
		capture_process()
		local done = submit(notes)
		wait_for(function() return calls[1] ~= nil end)
		local cwd = calls[1].opts.cwd
		file(notes .. "/new task/task.md")
		calls[1].complete({ code = 0, stdout = "Created the task" })
		wait_for(function() return done[1] ~= nil end)
		assert(done[1])
		assert(cwd == linked, cwd)
	]])
end

T["rejects unsupported defaults and newline headers without launching"] = function()
	child.lua([[
		capture_process()
		local function refused(finished, message)
			assert(vim.deep_equal(finished, { false }))
			assert(messages[#messages][1]:find(message, 1, true), vim.inspect(messages))
		end
		refused(submit(target .. "/invalid\nheader"), "Task destination cannot contain line breaks")
		refused(submit(target .. "/invalid\rheader"), "Task destination cannot contain line breaks")
		refused(submit(target, "later\r\n2"), "Task status cannot contain line breaks")
		config.agents = { { name = "agy" } }
		refused(submit(target), "The default agent agy does not support headless task creation")
		config.agents = {}
		refused(submit(target), "No default agent is configured to create tasks")
		assert(#calls == 0)
	]])
end

T["requires a new visible task in the exact filing directory and a successful exit"] = function()
	child.lua([[
		capture_process()
		local scope = target .. "/scope"
		local existing = scope .. "/existing.task.md"
		file(existing, { "existing" })
		local function run(result, writes, messages_expected)
			local index = #calls + 1
			local done = submit(scope)
			wait_for(function() return calls[index] ~= nil end)
			for _, path in ipairs(writes) do file(scope .. "/" .. path, { "agent wrote this" }) end
			calls[index].complete(result)
			wait_for(function() return done[1] ~= nil end)
			assert(vim.deep_equal(done, { false }), vim.inspect(messages))
			for _, message in ipairs(messages_expected) do
				assert(messages[#messages][1]:find(message, 1, true), vim.inspect(messages))
			end
			for _, path in ipairs(writes) do assert(vim.fn.filereadable(scope .. "/" .. path) == 1) end
		end
		run({ code = 0, stdout = "Refused: unknown status" }, {}, { "No new task", "Refused: unknown status" })
		run({ code = 0, stdout = "I created the task" },
			{ "existing.task.md", "existing.plan.md", "task.md", "sub/too deep/task.md", "sub/nested.task.md", "only-flat.task.md", ".hidden.task.md" },
			{ "No new task", "I created the task" })
		run({ code = 2, stdout = "Partial work", stderr = "process failed" }, { "stray/task.md" },
			{ "exit 2", "Inspect", "Partial work", "process failed" })
		run({ code = 0, stdout = "I created two" }, { "extra/task.md", "second/task.md", "other.task.md" },
			{ "More than one new task", "orphan/scope/extra/task.md", "orphan/scope/second/task.md", "I created two" })
		harness.focus_last_created_artifact()
		assert(messages[#messages][1] == "No artifact has been created in this session")
	]])
end

T["refuses symlink components below the artifacts root before launching"] = function()
	child.lua([[
		capture_process()
		local outside = root .. "/outside"
		vim.fn.mkdir(outside .. "/nested", "p")
		assert(vim.uv.fs_symlink(outside, artifacts .. "/linked project"))
		assert(vim.uv.fs_symlink(outside, target .. "/misc"))
		assert(vim.uv.fs_symlink(outside, target .. "/linked scope"))
		local function refused(done, link)
			assert(vim.deep_equal(done, { false }), vim.inspect(messages))
			assert(messages[#messages][1]:find("not a directory visible in the task panel", 1, true))
			assert(messages[#messages][1]:find(link, 1, true))
		end
		refused(submit(artifacts .. "/linked project/nested"), artifacts .. "/linked project")
		refused(submit(target), target .. "/misc")
		refused(submit(target .. "/linked scope/nested"), target .. "/linked scope")
		refused(submit(target .. "/linked scope/missing"), target .. "/linked scope")
		local input
		package.loaded["neoplane.terms"] = { input = function(opts) input = opts end }
		vim.ui.select = function(items, _, pick) pick(items[#items], #items) end
		vim.ui.input = function(_, pick) pick("linked scope") end
		local done = {}
		require("neoplane.helpers.prompt").create_task(false, target .. "/initial", target, "inbox")(
			function(_, send, read)
				read(nil, function(draft) send(draft, nil, function(ok) table.insert(done, ok) end) end)
			end
		)
		input.actions["<C-s>"](function() end)
		input.on_submit("Draft")
		refused(done, target .. "/linked scope")
		assert(#calls == 0)
	]])
end

T["refuses a destination replaced by a symlink while middleware prepares the launch"] = function()
	child.lua([[
		capture_process()
		config.middlewares = { "delayed" }
		local resume
		package.loaded["neoplane.middlewares.delayed"] = function(item, done)
			resume = function() done(item) end
		end
		local scope = target .. "/scope"
		local done = submit(scope .. "/nested")
		wait_for(function() return resume ~= nil end)
		local outside = root .. "/outside"
		vim.fn.mkdir(outside, "p")
		assert(vim.uv.fs_symlink(outside, scope))
		resume()
		wait_for(function() return done[1] ~= nil or #calls ~= 0 end)
		assert(#calls == 0 and vim.deep_equal(done, { false }), vim.inspect(messages))
		assert(messages[#messages][1]:find(scope, 1, true))
	]])
end

T["does not confirm a task behind a symlink installed during the skill run"] = function()
	child.lua([[
		capture_process()
		local scope = target .. "/scope"
		local directory = scope .. "/nested"
		vim.fn.mkdir(directory, "p")
		local done = submit(directory)
		wait_for(function() return calls[1] ~= nil end)
		local outside = root .. "/outside"
		assert(vim.uv.fs_rename(scope, outside))
		assert(vim.uv.fs_symlink(outside, scope))
		local task = directory .. "/hidden from panel/task.md"
		file(task, { "---", "status: inbox", "---" })
		assert(#indexed_tasks() == 0, "the panel must not traverse the symlink")
		calls[1].complete({ code = 0, stdout = "Filed a task" })
		wait_for(function() return done[1] ~= nil end)
		assert(vim.deep_equal(done, { false }), vim.inspect(messages))
		local message = messages[#messages][1]
		assert(message:find("Cannot confirm task creation", 1, true))
		assert(message:find(scope, 1, true) and message:find("Filed a task", 1, true))
		assert(vim.fn.filereadable(task) == 1)
		harness.focus_last_created_artifact()
		assert(messages[#messages][1] == "No artifact has been created in this session")
	]])
end

T["confirms and indexes a task below a configured symlink artifacts root"] = function()
	child.lua([[
		capture_process()
		local alias = root .. "/configured artifacts"
		assert(vim.uv.fs_symlink(artifacts, alias))
		config.dirs.artifacts = alias
		local directory = alias .. "/orphan/new scope/nested"
		local done = submit(directory)
		wait_for(function() return calls[1] ~= nil end)
		assert(calls[1].opts.cwd == alias .. "/orphan" and not vim.uv.fs_stat(directory))
		local task = directory .. "/visible/task.md"
		file(task, { "---", "status: inbox", "---" })
		calls[1].complete({ code = 0 })
		wait_for(function() return done[1] ~= nil end)
		assert(vim.deep_equal(done, { true }), vim.inspect(messages))
		local indexed = indexed_tasks()
		assert(#indexed == 1 and indexed[1].path == task, vim.inspect(indexed))
		local focused
		package.loaded["neoplane.helpers.file_windows"] = { show = function(path) focused = path end }
		harness.focus_last_created_artifact()
		assert(focused == task)
		assert(vim.fn.delete(task) == 0)
		file(directory .. "/visible.task.md")
		focused = nil
		harness.focus_last_created_artifact()
		assert(not focused and messages[#messages][1] == "Task no longer exists: " .. task)

	]])
end

T["reserves the project and first scope through middleware, permits other scopes, and releases on failure"] = function()
	child.lua([[
		capture_process()
		config.middlewares = { "delayed" }
		local resumes = {}
		package.loaded["neoplane.middlewares.delayed"] = function(item, done)
			table.insert(resumes, function(err)
				if err then return done(nil, err) end
				done(item)
			end)
		end
		local project_only = submit(target)
		wait_for(function() return #resumes == 1 end)
		assert(vim.deep_equal(submit(target .. "/misc/nested"), { false }))
		assert(messages[#messages][1]:find("orphan/misc", 1, true))
		local different = submit(target .. "/unrelated")
		vim.fn.mkdir(artifacts .. "/second project", "p")
		local second = submit(artifacts .. "/second project/misc")
		wait_for(function() return #resumes == 3 end)
		assert(#calls == 0)
		resumes[2]()
		resumes[3]()
		wait_for(function() return #calls == 2 end)
		file(target .. "/unrelated/new/task.md")
		file(artifacts .. "/second project/misc/task name/task.md")
		calls[1].complete({ code = 0 })
		calls[2].complete({ code = 0 })
		wait_for(function() return different[1] ~= nil and second[1] ~= nil end)
		assert(different[1] and second[1] and project_only[1] == nil)
		resumes[1]("wrapper refused")
		wait_for(function() return project_only[1] ~= nil end)
		assert(not project_only[1] and messages[#messages][1]:find("wrapper refused", 1, true))
		local nested = submit(target .. "/misc/nested")
		wait_for(function() return #resumes == 4 end)
		assert(vim.deep_equal(submit(target .. "/misc/sibling"), { false }))
		resumes[4]()
		wait_for(function() return #calls == 3 end)
		file(target .. "/misc/nested/final/task.md")
		calls[3].complete({ code = 0 })
		wait_for(function() return nested[1] ~= nil end)
		assert(nested[1])
		local retry = submit(target)
		wait_for(function() return #resumes == 5 end)
		resumes[5]()
		wait_for(function() return #calls == 4 end)
		assert(calls[4].cmd[#calls[4].cmd] == "/skill:create-task-from-input orphan\ninbox\nDraft")
		file(target .. "/misc/retry/task.md")
		calls[4].complete({ code = 0 })
		wait_for(function() return retry[1] ~= nil end)
		assert(retry[1])
	]])
end

return T
