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
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
					task_panel = {
						width = 30,
						keybindings = { ["."] = "project_root", n = "next_mode", s = "set_root", u = "up_root", q = "close" },
					},
					tasks = { default_mode = "focus" },
					open_files_do_not_replace_types = {},
				}
				package.loaded["neoplane.terms.artifacts.statuses"] = {
					modes = function()
						return { all = {}, focus = {} }
					end,
					order = function()
						return {}
					end,
				}
				merge_states = {}
				package.loaded["neoplane.terms.artifacts.merge_queue"] = {
					state = function(task)
						return merge_states[task.cwd]
					end,
					subscribe = function(listener)
						merge_listener = listener
						return function()
							merge_listener = nil
						end
					end,
				}
				package.loaded["neoplane.terms.artifacts.tasks"] = {
					precedes = require("neoplane.terms.artifacts.tasks").precedes,
					get = function()
						return {}
					end,
					subscribe = function()
						return function() end
					end,
					fork = function()
						return true
					end,
				}
				function checkout(project, branch)
					local path = vim.fs.joinpath(projects, project, branch)
					vim.fn.mkdir(path, "p")
					vim.fn.system({ "git", "init", "-b", branch, path })
					assert(vim.v.shell_error == 0)
					return path
				end
				function panel_root()
					require("neoplane.task_panel").toggle()
					return panel_header():match("^(.-) %[")
				end
				function panel_header()
					return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
				end
				function press(key)
					assert(vim.fn.maparg(key, "n", false, true).callback)()
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["orders tasks like the auto panel and shows a task with subtasks only as their ancestor"] = function()
	child.lua([[
		vim.cmd.cd(checkout("sample", "main"))
		local tasks = {}
		for _, path in ipairs({ "10-last", "2-first", "z", "a", "a/10-ten", "a/2-two", "a/x" }) do
			local status = path == "a" and "done" or "ready"
			table.insert(tasks, {
				parts = vim.split("sample/" .. path, "/"),
				cwd = vim.fs.joinpath(artifacts, "sample", path),
				status = status,
				logical_status = status,
			})
		end
		require("neoplane.terms.artifacts.tasks").get = function() return tasks end
		require("neoplane.terms.artifacts.statuses").modes = function()
			return { focus = { "ready", "done" } }
		end
		require("neoplane.terms.artifacts.statuses").order = function()
			return { ready = 1, done = 2 }
		end
		require("neoplane.task_panel").toggle()
		local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		assert(vim.deep_equal(lines, {
			"sample [focus]",
			"ready (6):",
			"󰉋 a",
			"  󰉋 x",
			"  󰉋 2-two",
			"  󰉋 10-ten",
			"󰉋 z",
			"󰉋 2-first",
			"󰉋 10-last",
			"count: 6",
		}), vim.inspect(lines))
	]])
end

T["marks queued tasks with their merge state and refreshes on merge queue changes"] = function()
	child.lua([[
		vim.cmd.cd(checkout("sample", "main"))
		local tasks = {}
		for _, name in ipairs({ "held", "plain", "running", "skipped" }) do
			table.insert(tasks, {
				parts = { "sample", name },
				cwd = vim.fs.joinpath(artifacts, "sample", name),
				status = "ready",
				logical_status = "ready",
			})
		end
		require("neoplane.terms.artifacts.tasks").get = function() return tasks end
		require("neoplane.terms.artifacts.statuses").modes = function()
			return { focus = { "ready" } }
		end
		require("neoplane.terms.artifacts.statuses").order = function()
			return { ready = 1 }
		end
		local function at(name)
			return vim.fs.joinpath(artifacts, "sample", name)
		end
		merge_states = {
			[at("held")] = { state = "waiting", reason = "held: dirty /p/main" },
			[at("running")] = { state = "waiting" },
			[at("skipped")] = { state = "skipped" },
		}
		require("neoplane.task_panel").toggle()
		local function rows()
			return vim.api.nvim_buf_get_lines(0, 2, 6, false)
		end
		assert(vim.deep_equal(rows(), {
			"󰉋 held  [merge waiting, held: dirty /p/main]",
			"󰉋 plain",
			"󰉋 running  [merge waiting]",
			"󰉋 skipped  [merge skipped]",
		}), vim.inspect(rows()))
		merge_states[at("running")] = { state = "running" }
		merge_listener()
		assert(vim.api.nvim_buf_get_lines(0, 4, 5, false)[1] == "󰉋 running  [merge running]", vim.inspect(rows()))
		require("neoplane.task_panel").toggle()
		assert(merge_listener == nil)
	]])
end

local filter_fixture = [[
	vim.cmd.cd(checkout("sample", "main"))
	local config = package.loaded["neoplane.config"]
	config.task_panel.keybindings["/"] = "filter"
	config.filter = { keybindings = { ["<CR>"] = "accept" } }
	tasks = {}
	function add(name)
		local cwd = vim.fs.joinpath(artifacts, "sample", name)
		local path = vim.fs.joinpath(cwd, "task.md")
		vim.fn.mkdir(cwd, "p")
		vim.fn.writefile({}, path)
		table.insert(tasks, {
			parts = { "sample", name },
			cwd = cwd,
			path = path,
			status = "ready",
			logical_status = "ready",
		})
	end
	add("1-first")
	add("2-second")
	local index = require("neoplane.terms.artifacts.tasks")
	index.get = function() return tasks end
	index.latest = function(candidates, predicate)
		for _, task in ipairs(candidates) do
			if predicate(task) then
				return { path = vim.fs.joinpath(task.cwd, "task.md") }
			end
		end
	end
	require("neoplane.terms.artifacts.statuses").modes = function()
		return { focus = { "ready" } }
	end
	require("neoplane.terms.artifacts.statuses").order = function()
		return { ready = 1 }
	end
	opened = {}
	require("neoplane.helpers.file_windows").open = function(path)
		table.insert(opened, vim.fs.relpath(artifacts, path))
	end
	require("neoplane.task_panel").toggle()
	local panel_buf = vim.api.nvim_get_current_buf()
	function filter(query, count)
		press("/")
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { query })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		assert(vim.wait(500, function()
			return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: " .. count
		end))
	end
	function accept()
		assert(vim.fn.maparg("<CR>", "i", false, true).callback)()
	end
]]

T["is redrawn after a callback waited while a buffer detached"] =
	MiniTest.new_set({ parametrize = { { "tasks" }, { "merges" }, { "directory" } } })
T["is redrawn after a callback waited while a buffer detached"]["when the change is in the"] = function(source)
	child.lua(filter_fixture .. [[
		require("neoplane.task_panel").toggle()
		local tasks_listener
		index.subscribe = function(listener)
			tasks_listener = listener
			return function() end
		end
		require("neoplane.task_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local other = checkout("other", "main")
		local change, expected = unpack(({
			tasks = { function() add("3-third"); tasks_listener() end, "3-third" },
			merges = {
				function()
					merge_states[vim.fs.joinpath(artifacts, "sample", "1-first")] = { state = "running" }
					merge_listener()
				end,
				"[merge running]",
			},
			directory = { function() vim.cmd.cd(other) end, "other [focus]" },
		})[...])
		local function text()
			return table.concat(vim.api.nvim_buf_get_lines(panel, 0, -1, false), "\n")
		end
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, {
			on_detach = function()
				change()
				vim.wait(50)
			end,
		})
		assert(not text():find(expected, 1, true))
		vim.api.nvim_buf_delete(detaching, { force = true })
		assert(vim.wait(1000, function() return text():find(expected, 1, true) ~= nil end, 5), text())
		assert(not vim.bo[panel].modifiable and vim.v.errmsg == "", vim.v.errmsg)
	]], { source })
end

T["accepting a filtered row finds it after its merge marker changes"] = function()
	child.lua(filter_fixture .. [[
		local first = vim.fs.joinpath(artifacts, "sample", "1-first")
		merge_states = { [first] = { state = "waiting" } }
		filter("1-first", 1)
		merge_states[first] = { state = "running" }
		accept()
		assert(vim.deep_equal(opened, { "sample/1-first/task.md" }), vim.inspect(opened))
	]])
end

T["accepting a saved task row does not open a different task under its former heading"] = function()
	child.lua(filter_fixture .. [[
		filter("2-second", 1)
		local stale = table.remove(tasks)
		assert(vim.fn.delete(stale.path) == 0)
		add("2-second/child")
		tasks[#tasks].parts = { "sample", "2-second", "child" }
		accept()
		assert(#opened == 0, vim.inspect(opened))
	]])
end

T["counts the tasks of each status under the panel root, filtered or not"] = function()
	child.lua([[
		vim.cmd.cd(checkout("sample", "main"))
		local config = package.loaded["neoplane.config"]
		config.task_panel.keybindings["/"] = "filter"
		config.filter = { keybindings = {} }
		local tasks = {}
		local function add(path, status)
			table.insert(tasks, {
				parts = vim.split(path, "/"),
				cwd = vim.fs.joinpath(artifacts, path),
				status = status,
				logical_status = status,
			})
		end
		add("sample/a", "ready")
		add("sample/a/x", "ready")
		add("sample/b", "ready")
		add("sample/c", "draft")
		add("sample/d", "bogus")
		add("other/e", "ready")
		local index = require("neoplane.terms.artifacts.tasks")
		index.get = function() return tasks end
		require("neoplane.terms.artifacts.statuses").modes = function()
			return { focus = { "draft", "ready" } }
		end
		require("neoplane.terms.artifacts.statuses").order = function()
			return { draft = 1, ready = 2 }
		end
		require("neoplane.task_panel").toggle()
		local panel_buf = vim.api.nvim_get_current_buf()
		local function headings()
			return vim.tbl_filter(function(line)
				return line:match("%):$") ~= nil
			end, vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false))
		end
		assert(vim.deep_equal(headings(), { "ERROR:UNKNOWN TAG (1):", "draft (1):", "ready (2):" }), vim.inspect(headings()))
		press("/")
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "ready" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		assert(vim.wait(500, function()
			return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: 0"
		end))
		assert(vim.deep_equal(headings(), { "ready (2):" }), vim.inspect(headings()))
		assert(vim.fn.maparg("<Esc>", "i", false, true).callback)()
		press("u")
		assert(vim.deep_equal(headings(), { "ERROR:UNKNOWN TAG (1):", "draft (1):", "ready (3):" }), vim.inspect(headings()))
	]])
end

T["accepting a filtered row ignores the count of its status heading"] = function()
	child.lua(filter_fixture .. [[
		filter("2", 1)
		accept()
		assert(vim.deep_equal(opened, { "sample/2-second/task.md" }), vim.inspect(opened))
	]])
end

T["accepting a filtered heading finds it after its count changes"] = function()
	child.lua(filter_fixture .. [[
		filter("ready:", 0)
		add("3-third")
		accept()
		assert(vim.deep_equal(opened, { "sample/1-first/task.md" }), vim.inspect(opened))
	]])
end

local task_actions_fixture = [[
	vim.cmd.cd(checkout("sample", "main"))
	local config = package.loaded["neoplane.config"]
	config.task_panel.keybindings = {
		c = "cancel",
		m = "mergeable",
		a = "add_dependency",
		t = "update_status",
		b = "block",
		u = "unblock",
		N = "create",
		U = "up_root",
	}
	tasks = {}
	for _, name in ipairs({ "alpha", "beta" }) do
		table.insert(tasks, {
			parts = { "sample", name },
			path = vim.fs.joinpath(artifacts, "sample", name, "task.md"),
			cwd = vim.fs.joinpath(artifacts, "sample", name),
			status = "ready",
			logical_status = "ready",
		})
		vim.fn.mkdir(tasks[#tasks].cwd, "p")
		vim.fn.writefile({}, tasks[#tasks].path)
	end
	require("neoplane.terms.artifacts.tasks").get = function() return tasks end
	require("neoplane.terms.artifacts.statuses").modes = function()
		return { focus = { "draft", "ready" } }
	end
	require("neoplane.terms.artifacts.statuses").order = function()
		return { draft = 1, ready = 2 }
	end
	require("neoplane.terms.artifacts.paths").task_directory = function(directory) return directory end
	require("neoplane.terms.artifacts.cwd").resolve = function() return "/checkout" end
	calls = {}
	local function record(name)
		return function(...)
			table.insert(calls, { name, ... })
		end
	end
	package.loaded["neoplane.helpers.prompt"] = {
		create_artifact_file = function(filename, task) table.insert(calls, { "cancel", filename, task.parts[2] }) end,
		mark_mergeable = function(task) table.insert(calls, { "mergeable", task.parts[2] }) end,
		create_task = function(remove, directory, project_root, status)
			table.insert(calls, { "create", remove, vim.fs.relpath(artifacts, directory), project_root, status })
		end,
		block_task = function(task) return task and task.parts[2] end,
		unblock_task = function(task) return task and task.parts[2] end,
	}
	package.loaded["neoplane.helpers.frontmatter"] = {
		add_dependency = function(path) table.insert(calls, { "add_dependency", vim.fs.basename(vim.fs.dirname(path)) }) end,
		update_status = function(path) table.insert(calls, { "update_status", vim.fs.basename(vim.fs.dirname(path)) }) end,
	}
	package.loaded["neoplane.prompts"] = {
		run = function(arg, name) table.insert(calls, { "run", arg, name }) end,
	}
	local other = vim.fs.joinpath(artifacts, "sample", "other", "task.md")
	vim.fn.mkdir(vim.fs.dirname(other), "p")
	vim.fn.writefile({ "other" }, other)
	vim.cmd.edit(other)
	require("neoplane.task_panel").toggle()
	function goto_row(pattern)
		for index, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
			if line:find(pattern) then
				return vim.api.nvim_win_set_cursor(0, { index, 0 })
			end
		end
		error("No row matching " .. pattern)
	end
]]

T["task actions use the task under the cursor, not the current buffer"] = function()
	child.lua(task_actions_fixture .. [[
		goto_row(" beta$")
		for _, key in ipairs({ "c", "m", "a", "t", "b", "u" }) do
			press(key)
		end
		goto_row(" alpha$")
		press("c")
		press("t")
		assert(vim.deep_equal(calls, {
			{ "cancel", "cancellation.md", "beta" },
			{ "mergeable", "beta" },
			{ "add_dependency", "beta" },
			{ "update_status", "beta" },
			{ "run", "beta", "Block" },
			{ "run", "beta", "Unblock" },
			{ "cancel", "cancellation.md", "alpha" },
			{ "update_status", "alpha" },
		}), vim.inspect(calls))
	]])
end

T["task actions do nothing and warn on a row without a task"] = function()
	child.lua(task_actions_fixture .. [[
		local messages = {}
		vim.notify = function(message, level) table.insert(messages, { message, level }) end
		for _, pattern in ipairs({ "^ready %(", "%[focus%]" }) do
			goto_row(pattern)
			for _, key in ipairs({ "c", "m", "a", "t" }) do
				press(key)
			end
		end
		assert(#calls == 0, vim.inspect(calls))
		assert(#messages == 8 and messages[1][1] == "No task under cursor", vim.inspect(messages))
	]])
end

T["creating a task takes its directory and status from the cursor row"] = function()
	child.lua(task_actions_fixture .. [[
		tasks[2].status, tasks[2].logical_status = "draft", "draft"
		require("neoplane.task_panel").toggle()
		require("neoplane.task_panel").toggle()
		press("U")
		goto_row(" alpha$")
		press("N")
		goto_row("^draft %(")
		press("N")
		goto_row(" beta$")
		press("N")
		goto_row("%[focus%]")
		press("N")
		local created = vim.tbl_filter(function(call) return call[1] == "create" end, calls)
		assert(vim.deep_equal(created, {
			{ "create", false, "sample/alpha", "/checkout", "ready" },
			{ "create", false, "sample", "/checkout", "draft" },
			{ "create", false, "sample/beta", "/checkout", "draft" },
			{ "create", false, "sample", "/checkout", nil },
		}), vim.inspect(created))
	]])
end

T["refuses to create a task in the artifacts root"] = function()
	child.lua(task_actions_fixture .. [[
		package.loaded["neoplane.terms.artifacts.paths"] = nil
		local messages = {}
		vim.notify = function(message, level) table.insert(messages, { message, level }) end
		for _, pattern in ipairs({ "^%. %[focus%]", "^ready %(" }) do
			goto_row(pattern)
			press("N")
		end
		assert(#calls == 0, vim.inspect(calls))
		local refusal = { "Cannot create a task outside a project", vim.log.levels.WARN }
		assert(vim.deep_equal(messages, { refusal, refusal }), vim.inspect(messages))
	]])
end

T["creates a task from a row inside a project while in the artifacts root"] = function()
	child.lua(task_actions_fixture .. [[
		package.loaded["neoplane.terms.artifacts.paths"] = nil
		goto_row(" sample$")
		press("N")
		goto_row(" alpha$")
		press("N")
		local created = vim.tbl_filter(function(call) return call[1] == "create" end, calls)
		assert(vim.deep_equal(created, {
			{ "create", false, "sample/misc", "/checkout", "ready" },
			{ "create", false, "sample/alpha", "/checkout", "ready" },
		}), vim.inspect(created))
	]])
end

T["deletes a leaf with ordinary former flat children via the configured artifact alias"] = function()
	child.lua([[
		local real = root .. "/artifact storage"
		vim.fn.mkdir(real .. "/sample/feature/notes", "p")
		assert(vim.uv.fs_symlink(real, artifacts))
		local folder = artifacts .. "/sample/feature"
		local task = folder .. "/task.md"
		vim.fn.writefile({ "task" }, task)
		vim.fn.writefile({ "child artifact" }, folder .. "/notes/child.task.md")
		local sibling = artifacts .. "/sample/feature.task.md"
		vim.fn.writefile({ "sibling artifact" }, sibling)
		local config = require("neoplane.config")
		config.task_panel.keybindings.D = "delete"
		config.tasks = { default_mode = "all", default_status = "ready", status = { { name = "ready" } } }
		package.loaded["neoplane.terms.artifacts.tasks"] = nil
		package.loaded["neoplane.terms.artifacts.statuses"] = nil
		local index = require("neoplane.terms.artifacts.tasks")
		local function refresh()
			local done
			index.refresh(function() done = true end)
			assert(vim.wait(3000, function() return done end))
		end
		refresh()
		vim.cmd.cd(checkout("sample", "main"))
		require("neoplane.task_panel").toggle()
		local function panel_text() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
		assert(panel_text():find("ready (1):", 1, true) and not panel_text():find(" child", 1, true), panel_text())
		local confirm
		vim.ui.input = function(_, callback) confirm = callback end
		local function delete_row()
			for line, text in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
				if text:match(" feature$") then
					vim.api.nvim_win_set_cursor(0, { line, 0 })
					press("D")
					return
				end
			end
			error(panel_text())
		end
		delete_row()
		confirm("n")
		assert(vim.fn.filereadable(task) == 1)
		delete_row()
		confirm("y")
		refresh()
		assert(not vim.uv.fs_stat(real .. "/sample/feature"))
		assert(vim.deep_equal(vim.fn.readfile(sibling), { "sibling artifact" }))
		assert(#index.get() == 0)
	]])
end

T["opens on the project of the current working directory"] = function()
	child.lua([[
		vim.fn.mkdir(vim.fs.joinpath(artifacts, "utils-mono"), "p")
		vim.cmd.cd(checkout("utils-mono", "main"))
		assert(panel_root() == "utils-mono")
	]])
end

T["opens on the project of the current artifact file"] = function()
	child.lua([[
		checkout("utils-mono", "main")
		vim.cmd.cd(checkout("other", "main"))
		local file = vim.fs.joinpath(artifacts, "utils-mono", "fix-store", "task.md")
		vim.fn.mkdir(vim.fs.dirname(file), "p")
		vim.fn.writefile({ "task" }, file)
		vim.cmd.edit(file)
		assert(panel_root() == "utils-mono")
	]])
end

T["moves focus to the new project when the cwd changes outside the focus"] = function()
	child.lua([[
		vim.cmd.cd(checkout("first", "main"))
		local other = checkout("second", "main")
		assert(panel_root() == "first")
		vim.cmd.cd(other)
		assert(panel_header():match("^(.-) %[") == "second")
	]])
end

T["keeps the focus when the new cwd project is inside the focus"] = function()
	child.lua([[
		vim.cmd.cd(checkout("first", "main"))
		local other = checkout("second", "main")
		assert(panel_root() == "first")
		press("u")
		assert(panel_header():match("^(.-) %[") == ".")
		vim.cmd.cd(other)
		assert(panel_header():match("^(.-) %[") == ".")
	]])
end

T["up at the top root focuses the current project"] = function()
	child.lua([[
		local project = checkout("utils-mono", "main")
		vim.cmd.cd(checkout("other", "main"))
		vim.cmd.edit(vim.fs.joinpath(project, "source.lua"))
		assert(panel_root() == "other")
		press("u")
		assert(panel_header():match("^(.-) %[") == ".")
		press("u")
		assert(panel_header() == "utils-mono [focus]")
	]])
end

T["keeps the focus when the cwd changes to the repo of an opened artifact"] = function()
	child.lua([[
		local notes = checkout("notes", "main")
		artifacts = vim.fs.joinpath(notes, "dev", "artifacts")
		require("neoplane.config").dirs.artifacts = artifacts
		local project = checkout("first", "main")
		vim.cmd.cd(project)
		vim.cmd.edit(vim.fs.joinpath(project, "source.lua"))
		local file_win = vim.api.nvim_get_current_win()
		assert(panel_root() == "first")
		local panel_win = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(file_win)
		local file = vim.fs.joinpath(artifacts, "first", "fix-store", "task.md")
		vim.fn.mkdir(vim.fs.dirname(file), "p")
		vim.fn.writefile({ "task" }, file)
		vim.cmd.edit(file)
		vim.cmd.cd(notes)
		vim.api.nvim_set_current_win(panel_win)
		assert(panel_header():match("^(.-) %[") == "first")
	]])
end

local vacate_fixture = [[
	package.loaded["neoplane.terms"] = {
		kill_in_dir = function() end,
		panel_history = { filter = function() return {} end },
		subscribe = function() return function() end end,
	}
	require("neoplane.config").bdelete = function(bufnr)
		vim.api.nvim_buf_delete(bufnr, { force = true })
	end
	main = checkout("sample", "main")
	worktree = checkout("sample", "feature")
	other = checkout("other", "main")
	vim.cmd.cd(worktree)
	vim.cmd.edit(vim.fs.joinpath(main, "source.lua"))
]]

T["vacating a worktree for a merge leaves the focused panel window and its buffer in place"] = function()
	child.lua(vacate_fixture .. [[
		local file_win, file_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		local worktree_buf = vim.fn.bufadd(vim.fs.joinpath(worktree, "source.lua"))
		vim.fn.bufload(worktree_buf)
		assert(panel_root() == "sample")
		local panel_win, panel_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		require("neoplane.git").vacate_worktree(worktree)
		assert(not vim.api.nvim_buf_is_valid(worktree_buf))
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
		assert(vim.fn.haslocaldir(panel_win) == 0)
		assert(vim.api.nvim_win_get_buf(file_win) == file_buf)
		assert(vim.deep_equal(vim.api.nvim_list_wins(), { panel_win, file_win }), vim.inspect(vim.api.nvim_list_wins()))
		assert(panel_header() == "sample [focus]", panel_header())
	]])
end

T["vacating a worktree keeps the panel root when it restores the focused tab's directory"] = function()
	child.lua(vacate_fixture .. [[
		vim.cmd.tcd(other)
		assert(panel_root() == "other")
		press(".")
		assert(panel_header() == "sample [focus]", panel_header())
		local events = {}
		vim.api.nvim_create_autocmd("DirChanged", {
			callback = function(args)
				table.insert(events, args.match .. ":" .. args.file)
			end,
		})
		require("neoplane.git").vacate_worktree(worktree)
		assert(vim.deep_equal(events, { "global:" .. vim.fs.dirname(worktree) }), vim.inspect(events))
		assert(vim.fn.getcwd(-1, 0) == other, vim.fn.getcwd(-1, 0))
		assert(panel_header() == "sample [focus]", panel_header())
	]])
end

T["vacating a worktree keeps the panel root when it restores the panel window's directory"] = function()
	child.lua(vacate_fixture .. [[
		vim.cmd.lcd(other)
		assert(panel_root() == "other")
		press(".")
		assert(panel_header() == "sample [focus]", panel_header())
		require("neoplane.git").vacate_worktree(worktree)
		assert(vim.fn.getcwd() == other, vim.fn.getcwd())
		assert(panel_header() == "sample [focus]", panel_header())
	]])
end

T["vacating a worktree keeps a panel root narrowed inside the project"] = function()
	child.lua(vacate_fixture .. [[
		local tasks = {}
		for _, path in ipairs({ "a", "a/x" }) do
			table.insert(tasks, {
				parts = vim.split("sample/" .. path, "/"),
				cwd = vim.fs.joinpath(artifacts, "sample", path),
				status = "ready",
				logical_status = "ready",
			})
		end
		require("neoplane.terms.artifacts.tasks").get = function() return tasks end
		require("neoplane.terms.artifacts.statuses").modes = function()
			return { focus = { "ready" } }
		end
		require("neoplane.terms.artifacts.statuses").order = function()
			return { ready = 1 }
		end
		assert(panel_root() == "sample")
		vim.fn.search(" a$")
		press("s")
		assert(panel_header() == "sample/a [focus]", panel_header())
		require("neoplane.git").vacate_worktree(worktree)
		assert(panel_header() == "sample/a [focus]", panel_header())
	]])
end

T["opens on all artifacts for an artifact file without a checkout"] = function()
	child.lua([[
		local file = vim.fs.joinpath(artifacts, "orphan", "fix-store", "task.md")
		vim.fn.mkdir(vim.fs.dirname(file), "p")
		vim.fn.writefile({ "task" }, file)
		vim.cmd.edit(file)
		assert(panel_root() == ".")
	]])
end

T["dot roots the last regular file's project independently of cwd"] = function()
	child.lua([[
		local project = checkout("utils-mono", "main")
		vim.cmd.cd(checkout("other", "main"))
		vim.cmd.edit(vim.fs.joinpath(project, "source.lua"))
		assert(panel_root() == "other")
		press(".")
		assert(panel_header() == "utils-mono [focus]")
		press("n")
		press("q")
		require("neoplane.task_panel").toggle()
		assert(panel_header() == "utils-mono [all]")
	]])
end

T["dot uses the latest regular file and ignores named special buffers"] = function()
	child.lua([[
		vim.cmd.cd(checkout("other", "main"))
		local project = checkout("utils-mono", "main")
		vim.cmd.edit(vim.fs.joinpath(projects, "other", "main", "first.lua"))
		local file_win = vim.api.nvim_get_current_win()
		panel_root()
		local panel_win = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(file_win)
		vim.cmd.edit(vim.fs.joinpath(project, "source.lua"))
		local special = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(special, vim.fs.joinpath(projects, "other", "special"))
		vim.api.nvim_win_set_buf(file_win, special)
		vim.api.nvim_set_current_win(panel_win)
		press(".")
		assert(panel_header() == "utils-mono [focus]")
	]])
end

T["dot roots an artifact file's project without a checkout"] = function()
	child.lua([[
		local file = vim.fs.joinpath(artifacts, "orphan", "fix-store", "task.md")
		vim.fn.mkdir(vim.fs.dirname(file), "p")
		vim.fn.writefile({ "task" }, file)
		vim.cmd.edit(file)
		assert(panel_root() == ".")
		press(".")
		assert(panel_header() == "orphan [focus]")
	]])
end

T["dot leaves the root unchanged without a project file"] = function()
	child.lua([[
		vim.cmd.cd(checkout("utils-mono", "main"))
		panel_root()
		press(".")
		assert(panel_header() == "utils-mono [focus]")
		local panel_win = vim.api.nvim_get_current_win()
		vim.cmd.wincmd("p")
		vim.cmd.edit(vim.fs.joinpath(root, "unrelated.md"))
		vim.api.nvim_set_current_win(panel_win)
		press(".")
		assert(panel_header() == "utils-mono [focus]")
	]])
end

for _, action in ipairs({ "toggle", "binding", "window", "buffer" }) do
	T["remembers initial mode and root after closing via " .. action] = function()
		child.lua(
			[[
			local action = ...
			vim.fn.mkdir(vim.fs.joinpath(artifacts, "utils-mono"), "p")
			vim.cmd.cd(checkout("utils-mono", "main"))
			assert(panel_root() == "utils-mono")
			local close = {
				toggle = function() require("neoplane.task_panel").toggle() end,
				binding = function() press("q") end,
				window = function() vim.api.nvim_win_close(0, false) end,
				buffer = function() vim.api.nvim_buf_delete(0, { force = true }) end,
			}
			close[action]()
			vim.cmd.cd(checkout("other", "main"))
			require("neoplane.config").tasks.default_mode = "all"
			require("neoplane.task_panel").toggle()
			assert(panel_header() == "utils-mono [focus]")
		]],
			{ action }
		)
	end
end

return T
