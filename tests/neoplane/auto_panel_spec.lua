local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				state_dir = vim.fn.tempname()
				vim.fn.stdpath = function() return state_dir end
				package.loaded["neoplane.config"] = {
					auto_panel = { width = 40, keybindings = { ["<CR>"] = "open", q = "close", ["/"] = "filter" } },
					filter = { keybindings = { ["<C-n>"] = "next", ["<CR>"] = "accept" } },
				}
				package.loaded["neoplane.terms.artifacts.tasks"] = {
					latest = require("neoplane.terms.artifacts.tasks").latest,
					get = function()
						return {}
					end,
					subscribe = function(listener)
						tasks_listener = listener
						return function()
							tasks_listener = nil
						end
					end,
				}
				merges = {}
				package.loaded["neoplane.terms.artifacts.merge_queue"] = {
					entries = function()
						return vim.deepcopy(merges)
					end,
					subscribe = function(listener)
						merge_listener = listener
						return function()
							merge_listener = nil
						end
					end,
				}
				upcoming = {}
				working = {}
				package.loaded["neoplane.terms.artifacts.active"] = {
					is_busy = function(path) return working[path] == true end,
				}
				package.loaded["neoplane.terms.artifacts.auto"] = {
					upcoming = function()
						return upcoming
					end,
					mode = function() return mode or "off" end,
					stalled_term = function() return stalled_term or "keep" end,
					max_parallel_flows = function() return 4 end,
					subscribe_auto = function()
						return function() end
					end,
				}
				opened = {}
				package.loaded["neoplane.helpers.file_windows"] = {
					open = function(path)
						table.insert(opened, path)
					end,
				}
				function lines()
					return vim.api.nvim_buf_get_lines(0, 0, -1, false)
				end
				function artifact_task(parts)
					local cwd = state_dir .. "/artifacts/" .. table.concat(parts, "/")
					local path = cwd .. "/task.md"
					vim.fn.mkdir(cwd, "p")
					vim.fn.writefile({}, path)
					return { project = parts[1], parts = parts, cwd = cwd, path = path, files = {} }
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(state_dir, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["lists upcoming auto steps in order and opens the latest file of the task"] = function()
	child.lua([[
		local task = artifact_task({ "sample", "b" })
		local older, newer = task.cwd .. "/implementation.md", task.cwd .. "/notes.md"
		vim.fn.writefile({}, older)
		vim.fn.writefile({}, newer)
		assert(vim.uv.fs_utime(older, 1000, 1000))
		task.files = { [older] = true, [newer] = true }
		upcoming = {
			{ task = { parts = { "sample", "a" }, files = {} }, step = { name = "plan" }, variant = "fast", file = "/a/task.md", checkouts = {}, cwd = "/p/main" },
			{ task = task, step = { name = "merge" }, file = older, checkouts = { "/p/x-b", "/p/y-b" } },
		}
		require("neoplane.auto_panel").toggle()
		assert(vim.deep_equal(lines(), { "auto mode: off", "stalled term: keep", "max tasks: 4", "  plan:fast  sample/a  → main", "  merge  sample/b  → ambiguous: x-b, y-b", "count: 2" }), vim.inspect(lines()))
		assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 4, 2 }))
		vim.api.nvim_win_set_cursor(0, { 5, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert(vim.deep_equal(opened, { newer }), vim.inspect(opened))
		for _, line in ipairs({ 1, 2, 3, 6 }) do
			vim.api.nvim_win_set_cursor(0, { line, 0 })
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		end
		assert(#opened == 1, vim.inspect(opened))
		upcoming = {}
		tasks_listener()
		assert(vim.deep_equal(lines(), { "auto mode: off", "stalled term: keep", "max tasks: 4", "No upcoming auto steps", "count: 0" }), vim.inspect(lines()))
		vim.api.nvim_feedkeys("q", "x", false)
		assert(vim.bo.filetype ~= "neoplane-auto-panel" and tasks_listener == nil)
	]])
end

T["redraws after a callback waited while a buffer detached"] = function()
	child.lua([[
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local buffer = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(buffer, false, {
			on_detach = function()
				mode = "max"
				tasks_listener()
				vim.wait(50)
			end,
		})
		vim.api.nvim_buf_delete(buffer, { force = true })
		assert(vim.wait(1000, function()
			return vim.api.nvim_buf_get_lines(panel, 0, 1, false)[1] == "auto mode: max"
		end, 5))
	]])
end

T["shows the current default agent on the first line while open"] = function()
	child.lua([[
		package.loaded["neoplane.config"].agents = { { name = "claude" }, { name = "codex" } }
		upcoming = {
			{ task = { parts = { "sample", "a" } }, step = { name = "plan" }, file = "/a/task.md", cwd = "/p/main" },
		}
		local function header()
			return lines()[1]
		end
		local function shows(text)
			assert(vim.wait(1000, function()
				return header() == text
			end), header())
		end
		local function watchers()
			local count = 0
			vim.uv.walk(function(handle)
				if handle:get_type() == "fs_event" and not handle:is_closing() then
					count = count + 1
				end
			end)
			return count
		end
		require("neoplane.auto_panel").toggle()
		assert(header() == "auto mode: off (claude)", header())
		vim.api.nvim_win_set_cursor(0, { 4, 2 })
		vim.ui.select = function(items, _, callback) callback(items[2]) end
		require("neoplane.agent_selection").select()
		shows("auto mode: off (codex)")
		assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 4, 2 }), vim.inspect(vim.api.nvim_win_get_cursor(0)))
		vim.fn.writefile({ "claude" }, state_dir .. "/neoplane/default-agent")
		shows("auto mode: off (claude)")
		mode = "max"
		tasks_listener()
		assert(header() == "auto mode: max (claude)", header())
		assert(vim.fn.maparg("/", "n", false, true).callback)()
		local panel_buf = vim.fn.bufnr("#")
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "nothing" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		vim.fn.writefile({ "codex" }, state_dir .. "/neoplane/default-agent")
		assert(vim.wait(1000, function()
			return vim.deep_equal(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false), { "auto mode: max (codex)", "stalled term: keep", "max tasks: 4", "No upcoming auto steps", "count: 0" })
		end), vim.inspect(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)))
		assert(vim.fn.maparg("<Esc>", "i", false, true).callback)()
		assert(header() == "auto mode: max (codex)", header())
		vim.api.nvim_feedkeys("q", "x", false)
		assert(watchers() == 0, watchers())
		require("neoplane.auto_panel").toggle()
		vim.cmd.bwipeout()
		assert(watchers() == 0, watchers())
	]])
end

T["opens and closes when the state directory cannot be created"] = function()
	child.lua([[
		package.loaded["neoplane.config"].agents = { { name = "claude" } }
		vim.fn.writefile({}, state_dir)
		require("neoplane.auto_panel").toggle()
		assert(lines()[1] == "auto mode: off (claude)", lines()[1])
		require("neoplane.auto_panel").toggle()
		assert(#vim.api.nvim_list_wins() == 1, #vim.api.nvim_list_wins())
		assert(tasks_listener == nil and merge_listener == nil)
	]])
end

T["lists running and waiting merges by target and refreshes on merge queue changes"] = function()
	child.lua([[
		local function merge(parts, state, target, reason)
			return { task = artifact_task(parts), state = state, target = target, reason = reason }
		end
		merges = {
			merge({ "sample", "2 b" }, "waiting", "main", "held: dirty /p/main"),
			merge({ "sample", "10 a" }, "waiting", "main"),
			merge({ "other", "x" }, "waiting", "main"),
			merge({ "sample", "c" }, "running", "main"),
			merge({ "sample", "d" }, "skipped", "main"),
			merge({ "sample", "e" }, "waiting", "develop"),
		}
		require("neoplane.auto_panel").toggle()
		local expected = {
			"auto mode: off",
			"stalled term: keep",
			"max tasks: 4",
			"merge queue:",
			"  other → main",
			"    x  waiting",
			"  sample → develop",
			"    e  waiting",
			"  sample → main",
			"●   c  running",
			"    10 a  waiting",
			"    2 b  waiting  held: dirty /p/main",
			"count: 5",
		}
		assert(vim.deep_equal(lines(), expected), vim.inspect(lines()))
		assert(vim.api.nvim_win_get_cursor(0)[1] == 6)
		vim.api.nvim_win_set_cursor(0, { 12, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert(vim.deep_equal(opened, { state_dir .. "/artifacts/sample/2 b/index.md" }), vim.inspect(opened))
		upcoming = {
			{ task = { parts = { "sample", "z" } }, step = { name = "plan" }, file = "/z/task.md", checkouts = {}, cwd = "/p/main" },
		}
		merges = { merge({ "sample", "c" }, "running", "main") }
		merge_listener()
		assert(vim.deep_equal(lines(), {
			"auto mode: off",
			"stalled term: keep",
			"max tasks: 4",
			"  plan  sample/z  → main",
			"merge queue:",
			"  sample → main",
			"●   c  running",
			"count: 2",
		}), vim.inspect(lines()))
		merges = { merge({ "sample", "d" }, "skipped", "main") }
		upcoming = {}
		merge_listener()
		assert(vim.deep_equal(lines(), { "auto mode: off", "stalled term: keep", "max tasks: 4", "No upcoming auto steps", "count: 0" }), vim.inspect(lines()))
		vim.api.nvim_feedkeys("q", "x", false)
		assert(merge_listener == nil)
	]])
end

T["lists nested tasks flat, with their full paths, in the order given"] = function()
	child.lua([[
		upcoming = {}
		for _, parts in ipairs({
			{ "alpha", "nested", "a" },
			{ "alpha", "nested", "b" },
			{ "alpha", "nested" },
			{ "alpha", "other", "a" },
			{ "beta", "nested", "a" },
			{ "standalone" },
		}) do
			table.insert(upcoming, { task = { parts = parts, path = "/" .. table.concat(parts, "/") .. "/task.md" }, step = { name = "plan" }, file = "/" .. table.concat(parts, "/") .. "/task.md", cwd = "/p/main" })
		end
		mode = "max"
		working = { ["/alpha/nested/a/task.md"] = true, ["/beta/nested/a/task.md"] = true }
		require("neoplane.auto_panel").toggle()
		assert(vim.deep_equal(lines(), {
			"auto mode: max",
			"stalled term: keep",
			"max tasks: 4",
			"● plan  alpha/nested/a  → main",
			"  plan  alpha/nested/b  → main",
			"  plan  alpha/nested  → main",
			"  plan  alpha/other/a  → main",
			"● plan  beta/nested/a  → main",
			"  plan  standalone  → main",
			"count: 6",
		}), vim.inspect(lines()))
		local namespace = vim.api.nvim_get_namespaces()["neoplane-auto-panel"]
		local last = #lines() - 1
		local marks = vim.api.nvim_buf_get_extmarks(0, namespace, { last, 0 }, { last, -1 }, { details = true })
		assert(marks[1][4].hl_group == "Comment", vim.inspect(marks))
	]])
end

T["filters full paths and opens matching tasks with duplicate leaf names"] = function()
	child.lua([[
		upcoming = {}
		for _, parts in ipairs({ { "alpha", "a" }, { "beta", "a" }, { "beta", "b" } }) do
			local task = artifact_task(parts)
			table.insert(upcoming, { task = task, step = { name = "plan" }, file = task.path, cwd = "/p/main" })
		end
		require("neoplane.auto_panel").toggle()
		local panel_buf = vim.api.nvim_get_current_buf()
		assert(vim.fn.maparg("/", "n", false, true).callback)()
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "beta/a" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		assert(vim.wait(500, function()
			return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: 1"
		end))
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false), {
			"auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  beta/a  → main", "count: 1",
		}))
		for _ = 1, 3 do
			assert(vim.fn.maparg("<C-n>", "i", false, true).callback)()
		end
		assert(vim.fn.maparg("<CR>", "i", false, true).callback)()
		assert(vim.deep_equal(opened, { state_dir .. "/artifacts/beta/a/index.md" }), vim.inspect(opened))
		assert(lines()[#lines()] == "count: 3")
	]])
end

local task_actions_fixture = [[
	artifacts = vim.fn.tempname()
	local config = package.loaded["neoplane.config"]
	config.dirs = { artifacts = artifacts }
	config.auto_panel.keybindings = {
		c = "create",
		C = "cancel",
		b = "block",
		B = "unblock",
		d = "add_dependency",
		s = "update_status",
		x = "delete",
		t = "trigger",
		a = "auto_mode",
		k = "stalled_term",
		n = "max_parallel_flows",
	}
	local function task(name, status)
		local cwd = vim.fs.joinpath(artifacts, "sample", "scope", name)
		vim.fn.mkdir(cwd, "p")
		vim.fn.writefile({}, cwd .. "/task.md")
		return { project = "sample", parts = { "sample", "scope", name }, path = cwd .. "/task.md", cwd = cwd, files = {}, logical_status = status }
	end
	step_task, merge_task = task("step", "ready"), task("merged", "ERROR:UNKNOWN TAG")
	upcoming = { { task = step_task, step = { name = "plan" }, file = step_task.path, cwd = "/p/main" } }
	merges = { { task = merge_task, state = "waiting", target = "main" } }
	calls = {}
	local function record(...)
		table.insert(calls, { ... })
	end
	local function name(selected)
		return selected and selected.parts[3]
	end
	package.loaded["neoplane.helpers.prompt"] = {
		create_artifact_file = function(filename, selected) record("cancel", filename, name(selected)) end,
		create_task = function(remove, directory, project_root, status)
			record("create", remove, vim.fs.relpath(artifacts, directory), project_root, status)
		end,
		block_task = name,
		unblock_task = name,
	}
	package.loaded["neoplane.helpers.frontmatter"] = {
		add_dependency = function(path) record("add_dependency", vim.fs.relpath(artifacts, path)) end,
		update_status = function(path) record("update_status", vim.fs.relpath(artifacts, path)) end,
	}
	package.loaded["neoplane.prompts"] = {
		run = function(arg, title) record("run", arg, title) end,
	}
	package.loaded["neoplane.terms.artifacts.statuses"] = {
		order = function() return { ready = 1 } end,
	}
	require("neoplane.terms.artifacts.paths").task_directory = function(directory) return directory end
	package.loaded["neoplane.terms.artifacts.cwd"] = {
		resolve = function() return "/checkout" end,
		latest_file = function() end,
	}
	local auto = package.loaded["neoplane.terms.artifacts.auto"]
	auto.trigger_task = function(path) record("trigger", vim.fs.relpath(artifacts, path)) end
	auto.auto_trigger_next = function() record("auto_mode") end
	auto.select_stalled_term = function() record("stalled_term") end
	auto.input_max_parallel_flows = function() record("max_parallel_flows") end
	messages = {}
	vim.notify = function(message, level) table.insert(messages, { message, level }) end
	require("neoplane.auto_panel").toggle()
	function press(row, keys)
		for index, line in ipairs(lines()) do
			if line:find(row) then
				vim.api.nvim_win_set_cursor(0, { index, 0 })
				for _, key in ipairs(keys) do
					vim.fn.maparg(key, "n", false, true).callback()
				end
				return
			end
		end
		error("No row matching " .. row)
	end
]]

T["task actions use the task of an upcoming step or of a queued merge"] = function()
	child.lua(task_actions_fixture .. [[
		press("plan  sample/scope/step", { "C", "d", "s", "b", "B", "c", "t", "a", "k", "n" })
		press("merged  waiting", { "C", "d", "s", "b", "B", "c", "t" })
		assert(vim.deep_equal(calls, {
			{ "cancel", "cancellation.md", "step" },
			{ "add_dependency", "sample/scope/step/task.md" },
			{ "update_status", "sample/scope/step/task.md" },
			{ "run", "step", "Block" },
			{ "run", "step", "Unblock" },
			{ "create", false, "sample/scope/step", "/checkout", "ready" },
			{ "run", nil, "task" },
			{ "trigger", "sample/scope/step/task.md" },
			{ "auto_mode" },
			{ "stalled_term" },
			{ "max_parallel_flows" },
			{ "cancel", "cancellation.md", "merged" },
			{ "add_dependency", "sample/scope/merged/task.md" },
			{ "update_status", "sample/scope/merged/task.md" },
			{ "run", "merged", "Block" },
			{ "run", "merged", "Unblock" },
			{ "create", false, "sample/scope/merged", "/checkout", nil },
			{ "run", nil, "task" },
			{ "trigger", "sample/scope/merged/task.md" },
		}), vim.inspect(calls))
		assert(#messages == 0, vim.inspect(messages))
	]])
end

T["rows without a task only allow selecting a mode, the stalled term policy or the task limit"] = function()
	child.lua(task_actions_fixture .. [[
		for _, row in ipairs({ "^auto mode", "^stalled term", "^max tasks", "^merge queue:", "sample → main", "^count:" }) do
			press(row, { "C", "d", "s", "t", "x", "c" })
		end
		assert(#calls == 0, vim.inspect(calls))
		assert(#messages == 24 and messages[1][1] == "No task under cursor", vim.inspect(messages))
		press("^auto mode", { "a", "k", "n" })
		assert(vim.deep_equal(calls, {
			{ "auto_mode" },
			{ "stalled_term" },
			{ "max_parallel_flows" },
		}), vim.inspect(calls))
	]])
end

T["deletes the task under the cursor after confirmation and redraws"] = function()
	child.lua(task_actions_fixture .. [[
		package.loaded["neoplane.helpers.confirm"] = function(message, callback)
			record_message = message
			upcoming = {}
			callback(true)
		end
		press("plan  sample/scope/step", { "x" })
		assert(record_message == "Delete task sample/scope/step?", record_message)
		assert(not vim.uv.fs_stat(step_task.cwd) and vim.uv.fs_stat(merge_task.cwd))
		assert(not vim.tbl_contains(lines(), "  plan  sample/scope/step  → main"), vim.inspect(lines()))
	]])
end

T["refuses to delete a folder task that has subtasks"] = function()
	child.lua(task_actions_fixture .. [[
		local sub_cwd = vim.fs.joinpath(step_task.cwd, "sub")
		vim.fn.mkdir(sub_cwd, "p")
		vim.fn.writefile({}, sub_cwd .. "/task.md")
		local sub = { parts = { "sample", "scope", "step", "sub" }, path = sub_cwd .. "/task.md", cwd = sub_cwd }
		require("neoplane.terms.artifacts.tasks").get = function() return { step_task, sub } end
		package.loaded["neoplane.helpers.confirm"] = function() record("confirm") end
		vim.cmd.badd(sub.path)
		press("plan  sample/scope/step", { "x" })
		assert(#calls == 0, vim.inspect(calls))
		assert(vim.deep_equal(messages, { { "Cannot delete task sample/scope/step: it has subtasks", vim.log.levels.WARN } }), vim.inspect(messages))
		assert(vim.uv.fs_stat(step_task.path) and vim.uv.fs_stat(sub.path))
		assert(vim.fn.bufexists(sub.path) == 1)
	]])
end

T["a redraw keeps the cursor and the selected match of the filter on their entry, or on their line once it is gone"] = function()
	child.lua([[
		local function item(name)
			local task = artifact_task({ "sample", name })
			return { task = task, step = { name = "plan" }, file = task.path, cwd = "/p/main" }
		end
		local a, b, c = item("a"), item("b"), item("c")
		upcoming = { a, b, c }
		merges = { { task = artifact_task({ "sample", "m" }), state = "waiting", target = "main" } }
		require("neoplane.auto_panel").toggle()
		local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		local function row(line) return vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] end
		local function at_cursor() return row(vim.api.nvim_win_get_cursor(win)[1]) end
		local function selected()
			local namespace = vim.api.nvim_create_namespace("neoplane-auto-panel")
			for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, namespace, 0, -1, { details = true })) do
				if mark[4].line_hl_group == "Visual" then return row(mark[2] + 1) end
			end
		end
		local function list(...)
			upcoming = { ... }
			tasks_listener()
		end
		vim.api.nvim_win_set_cursor(win, { 4, 3 })
		list(c, b, a)
		assert(vim.deep_equal(vim.api.nvim_win_get_cursor(win), { 6, 3 }) and at_cursor() == "  plan  sample/a  → main", at_cursor())
		list(c, b)
		assert(vim.api.nvim_win_get_cursor(win)[1] == 6, at_cursor())
		vim.fn.search("waiting")
		list(a, b, c)
		assert(at_cursor() == "    m  waiting", at_cursor())
		vim.fn.maparg("/", "n", false, true).callback()
		for _ = 1, 3 do vim.fn.maparg("<C-n>", "i", false, true).callback() end
		assert(selected() == "  plan  sample/a  → main", selected())
		list(c, b, a)
		assert(selected() == "  plan  sample/a  → main", selected())
		vim.api.nvim_set_current_win(win)
		vim.api.nvim_win_set_cursor(win, { 4, 0 })
		list(b, a, c)
		assert(at_cursor() == "  plan  sample/c  → main" and selected() == "  plan  sample/a  → main", vim.inspect({ at_cursor(), selected() }))
		list(b, c)
		assert(at_cursor() == "  plan  sample/c  → main" and selected() == "  plan  sample/c  → main", vim.inspect({ at_cursor(), selected() }))
	]])
end

for _, event in ipairs({ "closed", "closed while opening", "reopened", "refreshed" }) do
	T["draws nothing from a ranking during which the panel was " .. event] = function()
		child.lua(
			[[
			local event = ...
			local function item(name)
				return { task = artifact_task({ "sample", name }), step = { name = "plan" }, file = "/task.md", cwd = "/p/main" }
			end
			local toggle = require("neoplane.auto_panel").toggle
			local during
			package.loaded["neoplane.terms.artifacts.auto"].upcoming = function()
				local computed, action = upcoming, during
				during = nil
				if action then action() end
				return computed
			end
			upcoming = { item("old") }
			if event ~= "closed while opening" then toggle() end
			during = function()
				upcoming = { item("new") }
				if event ~= "reopened" then tasks_listener() end
				if event == "refreshed" then return end
				toggle()
				if event == "reopened" then toggle() end
				vim.api.nvim_buf_set_lines = function() error("drawn again") end
			end
			if event == "closed while opening" then toggle() else tasks_listener() end
			if event == "reopened" or event == "refreshed" then
				assert(lines()[4] == "  plan  sample/new  → main" and lines()[5] == "count: 1", vim.inspect(lines()))
			else
				assert(#vim.api.nvim_list_wins() == 1 and tasks_listener == nil)
			end
			assert(vim.v.errmsg == "", vim.v.errmsg)
		]],
			{ event }
		)
	end
end

local function setup_filter()
	child.lua([[
		computed = { upcoming = 0, merges = 0 }
		local auto = package.loaded["neoplane.terms.artifacts.auto"]
		auto.upcoming = function()
			computed.upcoming = computed.upcoming + 1
			return upcoming
		end
		local merge_queue = package.loaded["neoplane.terms.artifacts.merge_queue"]
		local entries = merge_queue.entries
		merge_queue.entries = function()
			computed.merges = computed.merges + 1
			return entries()
		end
		function item(name, parts)
			local task = artifact_task(parts or { "sample", name })
			return { task = task, step = { name = "plan" }, file = task.path, cwd = "/p/main" }
		end
		function merge(name, target)
			return { task = artifact_task({ "sample", name }), state = "waiting", target = target }
		end
		function open_filter()
			require("neoplane.auto_panel").toggle()
			panel_buf = vim.api.nvim_get_current_buf()
			vim.fn.maparg("/", "n", false, true).callback()
			input = vim.api.nvim_get_current_buf()
		end
		function press(key)
			vim.fn.maparg(key, "i", false, true).callback()
		end
		function shows(expected)
			local actual = vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
			assert(vim.deep_equal(actual, expected), vim.inspect(actual))
		end
		function type_filter(text, count)
			vim.api.nvim_buf_set_lines(input, 0, -1, false, { text })
			vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
			assert(vim.wait(1000, function()
				return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: " .. count
			end), vim.inspect(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)))
		end
	]])
end

T["cancelling or accepting a filter finds the same row after rows and texts changed"] = function()
	setup_filter()
	child.lua([[
		local file = vim.fn.tempname()
		vim.fn.writefile({}, file)
		local function nested(project, name)
			local result = item(name, { project, "misc", name })
			result.task.files = { [file] = true }
			return result
		end
		local function reset()
			mode, stalled_term, working = "off", "keep", {}
			upcoming = { nested("other", "z"), nested("sample", "b") }
			merges = { merge("c", "main") }
			tasks_listener()
		end
		local function change()
			mode, stalled_term = "max", "kill"
			working = { [state_dir .. "/artifacts/sample/misc/b/task.md"] = true }
			upcoming = { nested("other", "a"), nested("other", "z"), nested("sample", "b") }
			upcoming[3].step.name = "build"
			merges[1].state = "running"
			tasks_listener()
		end
		require("neoplane.auto_panel").toggle()
		panel_buf = vim.api.nvim_get_current_buf()
		local win = vim.api.nvim_get_current_win()
		local function filter_from(line)
			reset()
			vim.api.nvim_win_set_cursor(win, { line, 0 })
			vim.fn.maparg("/", "n", false, true).callback()
			input = vim.api.nvim_get_current_buf()
		end
		local found = {}
		for line = 1, 9 do
			filter_from(line)
			change()
			press("<Esc>")
			table.insert(found, vim.api.nvim_win_get_cursor(win)[1])
		end
		assert(vim.deep_equal(found, { 1, 2, 3, 5, 6, 7, 8, 9, 10 }), vim.inspect(found))

		filter_from(5)
		upcoming = { nested("other", "z") }
		tasks_listener()
		press("<Esc>")
		assert(vim.api.nvim_win_get_cursor(win)[1] == 5, vim.api.nvim_get_current_line())

		filter_from(1)
		for _ = 1, 4 do
			press("<C-n>")
		end
		working = { [state_dir .. "/artifacts/sample/misc/b/task.md"] = true }
		upcoming[2].step.name = "build"
		press("<CR>")
		assert(vim.deep_equal(opened, { file }), vim.inspect(opened))
		assert(vim.api.nvim_get_current_line() == "● build  sample/misc/b  → main", vim.api.nvim_get_current_line())
	]])
end

T["filtering reuses the computed rows from opening to leaving"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = { merge("n", "main"), merge("m", "main"), merge("k", "develop") }
		working = { [upcoming[1].task.path] = true }
		local all = {
			"auto mode: off", "stalled term: keep", "max tasks: 4", "● plan  sample/a  → main", "  plan  sample/b  → main",
			"merge queue:", "  sample → develop", "    k  waiting", "  sample → main", "    m  waiting", "    n  waiting", "count: 5",
		}
		open_filter()
		shows(all)
		type_filter("waiting", 3)
		shows({
			"auto mode: off", "stalled term: keep", "max tasks: 4", "merge queue:", "  sample → develop", "    k  waiting", "  sample → main", "    m  waiting", "    n  waiting", "count: 3",
		})
		type_filter("sample/a", 1)
		shows({ "auto mode: off", "stalled term: keep", "max tasks: 4", "● plan  sample/a  → main", "count: 1" })
		type_filter("", 5)
		for _ = 1, 3 do
			press("<C-n>")
		end
		shows(all)
		press("<CR>")
		assert(vim.deep_equal(opened, { upcoming[1].task.cwd .. "/index.md" }), vim.inspect(opened))
		shows(all)
		vim.fn.maparg("/", "n", false, true).callback()
		press("<Esc>")
		shows(all)
		assert(vim.deep_equal(computed, { upcoming = 1, merges = 1 }), vim.inspect(computed))
	]])
end

T["a notification while filtering replaces the rows that filtering reuses"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = {}
		open_filter()
		type_filter("sample/", 2)
		upcoming = { item("c"), item("d") }
		tasks_listener()
		shows({ "auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/c  → main", "  plan  sample/d  → main", "count: 2" })
		type_filter("sample/d", 1)
		shows({ "auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/d  → main", "count: 1" })
		press("<C-n>")
		merges = { merge("d", "main") }
		merge_listener()
		local filtered = {
			"auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/d  → main", "merge queue:", "  sample → main", "    d  waiting", "count: 2",
		}
		shows(filtered)
		press("<C-n>")
		shows(filtered)
		press("<Esc>")
		shows({
			"auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/c  → main", "  plan  sample/d  → main", "merge queue:", "  sample → main", "    d  waiting", "count: 3",
		})
	]])
end

T["filtering computes the rows after a failed first render"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = { merge("m", "main") }
		local auto = package.loaded["neoplane.terms.artifacts.auto"]
		local merge_queue = package.loaded["neoplane.terms.artifacts.merge_queue"]
		for _, source in ipairs({ { auto, "upcoming" }, { merge_queue, "entries" } }) do
			local owner, name = unpack(source)
			local compute = owner[name]
			owner[name] = function() error("Duplicate step name: plan") end
			local function fails(run)
				local ok, err = pcall(run)
				assert(not ok and err:find("Duplicate step name: plan", 1, true), tostring(err))
			end
			fails(require("neoplane.auto_panel").toggle)
			panel_buf = vim.api.nvim_get_current_buf()
			local panel_win = vim.api.nvim_get_current_win()
			local filter = vim.fn.maparg("/", "n", false, true).callback
			fails(filter)
			vim.api.nvim_win_close(0, true)
			vim.api.nvim_set_current_win(panel_win)
			owner[name] = compute
			filter()
			input = vim.api.nvim_get_current_buf()
			computed = { upcoming = 0, merges = 0 }
			type_filter("sample/a", 1)
			shows({ "auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/a  → main", "count: 1" })
			press("<Esc>")
			shows({
				"auto mode: off", "stalled term: keep", "max tasks: 4", "  plan  sample/a  → main", "  plan  sample/b  → main",
				"merge queue:", "  sample → main", "    m  waiting", "count: 3",
			})
			assert(vim.deep_equal(computed, { upcoming = 0, merges = 0 }), vim.inspect(computed))
			require("neoplane.auto_panel").toggle()
		end
	]])
end

return T
