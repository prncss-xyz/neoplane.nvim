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
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = artifacts },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					open_files_do_not_replace_types = {},
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					on_status = function() end,
					tasks = { default_mode = "focus" },
					task_panel = {
						width = 50,
						keybindings = { ["<CR>"] = "open", ["/"] = "filter", s = "set_root", q = "close" },
					},
					filter = { keybindings = { ["<CR>"] = "accept" } },
				})
				package.loaded["neoplane.terms.artifacts.statuses"] = {
					modes = function() return { focus = { "ready" } } end,
					order = function() return { ready = 1 } end,
				}
				package.loaded["neoplane.terms.artifacts.merge_queue"] = {
					state = function() end,
					subscribe = function() return function() end end,
				}
				tasks = {}
				package.loaded["neoplane.terms.artifacts.tasks"] = {
					get = function() return tasks end,
					fork = function()
						return true
					end,
					subscribe = function(listener)
						tasks_listener = listener
						return function() end
					end,
					latest = function(candidates, predicate)
						for _, task in ipairs(candidates) do
							if predicate(task) then
								return { path = vim.fs.joinpath(task.cwd, "task.md") }
							end
						end
					end,
				}
				function add_task(path)
					local parts = vim.split(path, "/")
					local cwd = vim.fs.joinpath(artifacts, unpack(parts))
					vim.fn.mkdir(cwd, "p")
					local file = "task.md"
					table.insert(tasks, {
						parts = parts,
						cwd = cwd,
						path = vim.fs.joinpath(cwd, file),
						status = "ready",
						logical_status = "ready",
					})
					vim.fn.writefile({}, vim.fs.joinpath(cwd, file))
					return cwd
				end
				function add(path)
					return add_task("sample/" .. path)
				end
				function init_repo(path, branch)
					vim.fn.system({ "git", "init", "-q", "-b", branch, path })
					assert(vim.v.shell_error == 0)
				end
				function checkout(branch)
					local path = vim.fs.joinpath(projects, "sample", branch)
					if not vim.uv.fs_stat(path) then
						vim.fn.mkdir(path, "p")
						init_repo(path, branch)
					end
					return path
				end
				function worktree(path)
					local file = vim.fs.joinpath(artifacts, "sample", path, "task.md")
					return checkout(require("neoplane.terms.artifacts.paths").source(file).branch)
				end
				function start(key, cwd, cmd)
					require("neoplane.terms").start({ key = key, display_name = key, cwd = cwd, cmd = cmd or "sleep 60", hidden = true })
					local item = require("neoplane.terms").panel_history.filter(function(candidate)
						return candidate.key == key
					end)[1]
					assert(item, "no term " .. key)
					return item
				end
				function open_panel()
					require("neoplane.task_panel").toggle()
					panel_win = vim.api.nvim_get_current_win()
					panel_buf = vim.api.nvim_get_current_buf()
				end
				function lines()
					return vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
				end
				function row(key, instance, status)
					local identifier = key .. ":" .. instance
					local icon = ({ idle = "○ ", failure = "✗ " })[status:match("^%a+")]
					return icon .. identifier .. string.rep(" ", 20 - #identifier) .. " (" .. status .. ")"
				end
				function expect(expected)
					vim.wait(5000, function() return vim.deep_equal(lines(), expected) end)
					assert(vim.deep_equal(lines(), expected), vim.inspect(lines()))
				end
				function highlight_at(line)
					local marks = vim.api.nvim_buf_get_extmarks(
						panel_buf, -1, { line - 1, 0 }, { line - 1, -1 }, { details = true }
					)
					return marks[1][4].hl_group
				end
				function link(checkout_dir, source)
					local file = vim.fs.joinpath(artifacts, "sample", source)
					require("neoplane.terms.artifacts.paths").link(checkout_dir, vim.fs.dirname(file), file)
				end
				function filter(query, count)
					press("/")
					vim.api.nvim_buf_set_lines(0, 0, -1, false, { query })
					vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
					assert(vim.wait(1000, function() return #lines() == count end), vim.inspect(lines()))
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

T["shows an initially hidden preparing term in an already open task panel"] = function()
	child.lua([[
		add("misc/feat")
		local dir = worktree("misc/feat")
		local config = require("neoplane.config")
		config.middlewares = { "hold" }
		local release
		package.loaded["neoplane.middlewares.hold"] = function(item, continue)
			release = function() continue(item) end
		end
		open_panel()
		start("held", dir, "cat")
		assert(vim.wait(1000, function()
			return vim.iter(lines()):any(function(line)
				return vim.startswith(line, "◌ held:2") and vim.endswith(line, "(preparing)")
			end)
		end), vim.inspect(lines()))
		release()
		assert(vim.wait(1000, function() return vim.tbl_contains(lines(), row("held", 2, "idle")) end), vim.inspect(lines()))
		assert(vim.api.nvim_get_current_win() == panel_win)
	]])
end

T["redraws task panel processing independently of status"] = MiniTest.new_set({
	parametrize = { { false }, { true } },
})

T["redraws task panel processing independently of status"]["while and after a completion callback"] = function(
	wait_for_status
)
	child.lua(
		[[
		local wait_for_status = ...
		add("misc/feat")
		local dir = worktree("misc/feat")
		local terms = require("neoplane.terms")
		local config = require("neoplane.config")
		local function shows(icon)
			return vim.iter(lines()):any(function(line)
				return vim.startswith(line, icon .. "held:2") and vim.endswith(line, "(success)")
			end)
		end
		if wait_for_status then
			config.on_status = function(item)
				if item.key == "held" and item.status == "success" then
					assert(vim.wait(1000, function() return shows("✔ ") end), vim.inspect(lines()))
				end
			end
		end
		open_panel()
		local saw_completion
		terms.start({ key = "held", cwd = dir, hidden = true, cmd = "read -r line; echo done",
			on_success = function(output)
				assert(vim.tbl_contains(output.lines(10), "done"))
				saw_completion = vim.wait(1000, function() return shows("◌ ") end)
			end })
		local buffer = vim.iter(vim.api.nvim_list_bufs()):find(function(buf)
			return vim.bo[buf].buftype == "terminal"
		end)
		vim.api.nvim_chan_send(vim.b[buffer].terminal_job_id, "\n")
		assert(vim.wait(3000, function() return saw_completion ~= nil end) and saw_completion, vim.inspect(lines()))
		assert(vim.wait(1000, function() return shows("✔ ") end), vim.inspect(lines()))
		assert(not terms.has_working())
	]],
		{ wait_for_status }
	)
end

T["lists an input term under its type"] = function()
	child.lua([[
		local child_dir = add("misc/feat")
		require("neoplane.terms").input({ prompt = "Draft", cwd = child_dir, on_submit = function() end })
		open_panel()
		assert(vim.wait(5000, function()
			return vim.iter(lines()):any(function(line) return line:find("input:2 +—  Draft") ~= nil end)
		end), vim.inspect(lines()))
	]])
end

T["lists the terms of a task worktree or directory under its row, unindented"] = function()
	child.lua([[
		add("misc")
		add("misc/feat")
		vim.fn.writefile({}, artifacts .. "/sample/misc/note.task.md")
		add("misc/parent")
		local child_dir = add("misc/parent/child")
		start("agent", worktree("misc/feat"))
		start("shell", child_dir)
		local nested = vim.fs.joinpath(worktree("misc/parent"), "src")
		vim.fn.mkdir(nested, "p")
		start("outer", nested)
		start("default", checkout("main"))
		open_panel()
		expect({
			". [focus]",
			"ready (2):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 feat",
			row("agent", 2, "idle"),
			"    󰉋 parent",
			row("outer", 4, "idle"),
			"      󰉋 child",
			row("shell", 3, "idle"),
			"count: 2",
		})
		assert(highlight_at(6) == "NeoTreeFileName", highlight_at(6))
	]])
end

T["refreshes when terms start, change status and end"] = function()
	child.lua([[
		add("misc/feat")
		local dir = worktree("misc/feat")
		open_panel()
		local function panel(...)
			local result = { ". [focus]", "ready (1):", "󰉋 sample", "  󰉋 misc", "    󰉋 feat" }
			vim.list_extend(result, { ... })
			table.insert(result, "count: 1")
			return result
		end
		expect(panel())
		local failing = start("a", dir, "while [ ! -e go ]; do sleep 0.02; done; exit 1")
		expect(panel(row("a", 2, "idle")))
		local sleeping = start("b", dir)
		expect(panel(row("a", 2, "idle"), row("b", 3, "idle")))
		vim.fn.writefile({}, vim.fs.joinpath(dir, "go"))
		expect(panel("✗ a:2*" .. string.rep(" ", 16) .. " (failure)", "○ b:3" .. string.rep(" ", 17) .. " (idle)"))
		assert(highlight_at(6) == "DiagnosticError", highlight_at(6))
		failing.term:kill()
		sleeping.term:kill()
		expect(panel())
	]])
end

T["refreshes the status age of term rows every minute"] = function()
	child.lua([[
		add("misc/feat")
		local item = start("a", worktree("misc/feat"))
		local new_timer, tick, closed = vim.uv.new_timer, nil, false
		vim.uv.new_timer = function()
			return {
				start = function(_, delay, interval, callback)
					assert(delay == 60000 and interval == 60000)
					tick = callback
				end,
				stop = function() end,
				close = function() closed = true end,
			}
		end
		open_panel()
		vim.uv.new_timer = new_timer
		assert(lines()[6] == row("a", 2, "idle"), vim.inspect(lines()))
		item.term.status_changed_at = os.time() - 300
		tick()
		vim.wait(1000, function() return lines()[6] == row("a", 2, "idle 5m") end)
		assert(lines()[6] == row("a", 2, "idle 5m"), vim.inspect(lines()))
		require("neoplane.task_panel").toggle()
		assert(closed)
	]])
end

T["keeps the cursor on its row when term rows appear and disappear above it"] = function()
	child.lua([[
		add("misc/1-first")
		add("misc/2-second")
		open_panel()
		vim.api.nvim_win_set_cursor(panel_win, { 6, 0 })
		assert(vim.api.nvim_get_current_line() == "    󰉋 2-second")
		local item = start("a", worktree("misc/1-first"))
		assert(vim.wait(5000, function() return #lines() == 8 end), vim.inspect(lines()))
		assert(vim.api.nvim_get_current_line() == "    󰉋 2-second", vim.api.nvim_get_current_line())
		item.term:kill()
		assert(vim.wait(5000, function() return #lines() == 7 end), vim.inspect(lines()))
		assert(vim.api.nvim_get_current_line() == "    󰉋 2-second", vim.api.nvim_get_current_line())
	]])
end

T["opens a term row by focusing its term, directly and from the filter"] = function()
	child.lua([[
		add("misc/feat")
		local item = start("a", worktree("misc/feat"))
		local focused = 0
		item.term.focus = function()
			focused = focused + 1
		end
		opened = {}
		require("neoplane.helpers.file_windows").open = function(path)
			table.insert(opened, path)
		end
		open_panel()
		vim.api.nvim_win_set_cursor(panel_win, { 6, 0 })
		press("<CR>")
		assert(focused == 1, focused)
		press("/")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a:2" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
		assert(vim.wait(1000, function() return #lines() == 2 end), vim.inspect(lines()))
		press("<CR>")
		assert(focused == 2, focused)
		assert(#opened == 0, vim.inspect(opened))
	]])
end

T["accepts the filtered task among tasks of the same name"] = function()
	child.lua([[
		add("a/x")
		add("b/x")
		opened = {}
		require("neoplane.helpers.file_windows").open = function(path)
			table.insert(opened, vim.fs.relpath(artifacts, path))
		end
		open_panel()
		require("neoplane.config").filter.keybindings["<Tab>"] = "next"
		press("/")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
		assert(vim.wait(1000, function() return #lines() == 3 end), vim.inspect(lines()))
		press("<Tab>")
		press("<CR>")
		assert(vim.deep_equal(opened, { "sample/b/x/task.md" }), vim.inspect(opened))
	]])
end

T["lists the terms of a linked worktree under the linked tasks only"] = function()
	child.lua([[
		add("misc/named")
		add("misc/other")
		vim.fn.writefile({}, artifacts .. "/sample/misc/note.task.md")
		add("feat/holder")
		add("feat/holder/sub")
		local named = worktree("misc/named")
		start("linked", named)
		link(named, "misc/other/plan.md")
		local main = checkout("main")
		vim.fn.system({ "git", "-C", main, "config", "--add", "branch.main.neoterm-artifacts", artifacts .. "/sample/feat" })
		start("main", main)
		open_panel()
		expect({
			". [focus]",
			"ready (3):",
			"󰉋 sample",
			"  󰉋 feat",
			"    󰉋 holder",
			row("main", 3, "idle"),
			"      󰉋 sub",
			row("main", 3, "idle"),
			"  󰉋 misc",
			"    󰉋 named",
			"    󰉋 other",
			"○ linked:2             (idle)",
			"count: 3",
		})
		link(named, "misc/named/plan.md")
		start("later", named)
		assert(
			vim.wait(5000, function()
				return #vim.tbl_filter(function(line) return line:find("later:4", 1, true) end, lines()) == 2
			end),
			vim.inspect(lines())
		)
	]])
end

T["counts a link to a former flat artifact for the folder task holding it"] = function()
	child.lua([[
		add("misc/feat")
		vim.fn.writefile({}, artifacts .. "/sample/misc/feat/note.task.md")
		local dir = worktree("misc/feat")
		link(dir, "misc/feat/note.task.md")
		start("a", dir)
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 feat",
			row("a", 2, "idle"),
			"count: 1",
		})
	]])
end

T["keeps a term under its artifact folder once its shell reports the directory"] = function()
	child.lua([[
		local dir = add("misc/feat")
		vim.fn.system({ "git", "init", "-q", artifacts })
		local elsewhere = vim.fs.joinpath(artifacts, "elsewhere")
		vim.fn.mkdir(elsewhere, "p")
		local report = "printf '\\033]7;file://localhost%s\\007' "
		local item = start(
			"a",
			dir,
			"if [ -e silent ]; then :; elif [ -e away ]; then "
				.. report
				.. "'"
				.. elsewhere
				.. "'; else "
				.. report
				.. '"$PWD"; fi; exec sleep 60'
		)
		open_panel()
		assert(vim.wait(5000, function() return item.cwd == artifacts end), item.cwd)
		vim.wait(100)
		local function listed()
			return vim.tbl_contains(lines(), row("a", 2, "idle"))
		end
		assert(listed(), vim.inspect(lines()))
		vim.fn.writefile({}, vim.fs.joinpath(dir, "away"))
		item.term:restart()
		assert(vim.wait(5000, function() return not listed() end), vim.inspect(lines()))
		vim.fn.writefile({}, vim.fs.joinpath(dir, "silent"))
		item.term:restart()
		assert(vim.wait(5000, listed), vim.inspect(lines()))
	]])
end

T["keeps the filtered selection on its row when terms appear above it"] = function()
	child.lua([[
		add("misc/1-first")
		add("misc/2-second")
		opened = {}
		require("neoplane.helpers.file_windows").open = function(path)
			table.insert(opened, vim.fs.relpath(artifacts, path))
		end
		require("neoplane.config").filter.keybindings["<Tab>"] = "next"
		open_panel()
		filter("s", 6)
		for _ = 1, 4 do
			press("<Tab>")
		end
		start("s", worktree("misc/1-first"))
		assert(vim.wait(5000, function() return #lines() == 7 end), vim.inspect(lines()))
		press("<CR>")
		assert(vim.deep_equal(opened, { "sample/misc/2-second/task.md" }), vim.inspect({ opened, lines() }))
	]])
end

T["returns to the same row when the filter is cancelled after terms appeared"] = function()
	child.lua([[
		add("misc/1-first")
		add("misc/2-second")
		open_panel()
		vim.api.nvim_win_set_cursor(panel_win, { 6, 0 })
		press("/")
		start("a", worktree("misc/1-first"))
		assert(vim.wait(5000, function() return #lines() == 8 end), vim.inspect(lines()))
		press("<Esc>")
		assert(vim.api.nvim_get_current_line() == "    󰉋 2-second", vim.api.nvim_get_current_line())
	]])
end

T["releases the previous panel when toggled while only a split of it remains"] = function()
	child.lua([[
		local index = require("neoplane.terms.artifacts.tasks")
		local subscribers = 0
		index.subscribe = function()
			subscribers = subscribers + 1
			return function()
				subscribers = subscribers - 1
			end
		end
		local new_timer, running = vim.uv.new_timer, 0
		vim.uv.new_timer = function()
			return {
				start = function() running = running + 1 end,
				stop = function() running = running - 1 end,
				close = function() end,
			}
		end
		open_panel()
		vim.cmd.split()
		vim.api.nvim_win_close(panel_win, true)
		open_panel()
		assert(subscribers == 1 and running == 1, vim.inspect({ subscribers, running }))
		require("neoplane.task_panel").toggle()
		assert(subscribers == 0 and running == 0, vim.inspect({ subscribers, running }))
		vim.uv.new_timer = new_timer
	]])
end

T["lists the terms of a shared worktree under every task sharing it"] = function()
	child.lua([[
		add("misc/1 feat x")
		add("misc/2 feat x")
		assert(worktree("misc/1 feat x") == worktree("misc/2 feat x"))
		start("a", worktree("misc/1 feat x"))
		open_panel()
		expect({
			". [focus]",
			"ready (2):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 1 feat x",
			row("a", 2, "idle"),
			"    󰉋 2 feat x",
			row("a", 2, "idle"),
			"count: 2",
		})
	]])
end

T["lists the terms of the task the panel is rooted at under the header"] = function()
	child.lua([[
		add("misc/parent")
		add("misc/parent/child")
		start("a", worktree("misc/parent"))
		open_panel()
		vim.api.nvim_win_set_cursor(panel_win, { 5, 0 })
		press("s")
		expect({
			"sample/misc/parent [focus]",
			row("a", 2, "idle"),
			"ready (1):",
			"󰉋 child",
			"count: 1",
		})
		require("neoplane.terms.artifacts.statuses").order = function() return { ready = 1, done = 2 } end
		press("q")
		tasks[2].status, tasks[2].logical_status = "done", "done"
		open_panel()
		expect({
			"sample/misc/parent [focus]",
			row("a", 2, "idle"),
			"No artifact tasks",
			"count: 0",
		})
	]])
end

T["lists a linked worktree under the nearest task folder holding the linked file"] = function()
	child.lua([[
		add("misc")
		add("misc/named")
		add("misc/other")
		local named = worktree("misc/named")
		start("a", named)
		vim.fn.mkdir(vim.fs.joinpath(artifacts, "sample/misc/other/notes/deep"), "p")
		link(named, "misc/other/notes/deep/plan.md")
		open_panel()
		expect({
			". [focus]",
			"ready (2):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 named",
			"    󰉋 other",
			row("a", 2, "idle"),
			"count: 2",
		})
		require("neoplane.task_panel").toggle()
		vim.fn.system({ "git", "-C", named, "config", "--unset-all", "branch." .. vim.fs.basename(named) .. ".neoterm-artifact-source" })
		link(named, "loose/plan.md")
		open_panel()
		expect({
			". [focus]",
			"ready (2):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 named",
			"    󰉋 other",
			"count: 2",
		})
	]])
end

T["lists the terms of a linked direct repository, at its root and below"] = function()
	child.lua([[
		add("misc/feat")
		local repo = vim.fs.joinpath(projects, "sample")
		vim.fn.mkdir(vim.fs.joinpath(repo, "src"), "p")
		vim.fn.system({ "git", "init", "-q", "-b", "topic", repo })
		link(repo, "misc/feat/plan.md")
		start("root", repo)
		start("sub", vim.fs.joinpath(repo, "src"))
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 feat",
			"○ root:2               (idle)",
			"○ sub:3                (idle)",
			"count: 1",
		})
	]])
end

T["selects the matching term that appears while the filter matches nothing"] = function()
	child.lua([[
		add("misc/feat")
		local dir = worktree("misc/feat")
		open_panel()
		filter("zz", 1)
		local item = start("zz", dir)
		local focused = 0
		item.term.focus = function()
			focused = focused + 1
		end
		assert(vim.wait(5000, function() return #lines() == 2 end), vim.inspect(lines()))
		press("<CR>")
		assert(focused == 1, vim.inspect({ focused, lines() }))
	]])
end

local relink = [[
	add("misc/named")
	add("misc/other")
	named = worktree("misc/named")
	start("a", named)
	function moved(line)
		vim.wait(5000, function() return lines()[line] == row("a", 2, "idle") end)
		assert(lines()[line] == row("a", 2, "idle"), vim.inspect(lines()))
	end
]]

T["reads links again when the task index changes"] = function()
	child.lua(relink)
	child.lua([[
		open_panel()
		moved(6)
		link(named, "misc/other/plan.md")
		tasks_listener()
		moved(7)
	]])
end

T["reads links again every minute"] = function()
	child.lua(relink)
	child.lua([[
		local new_timer, tick = vim.uv.new_timer, nil
		vim.uv.new_timer = function()
			return {
				start = function(_, _, _, callback) tick = callback end,
				stop = function() end,
				close = function() end,
			}
		end
		open_panel()
		vim.uv.new_timer = new_timer
		moved(6)
		link(named, "misc/other/plan.md")
		tick()
		moved(7)
	]])
end

T["keeps the worktrees of a direct repository apart from its root"] = function()
	child.lua([[
		add("misc/feat")
		add("misc/other")
		local repo = vim.fs.joinpath(projects, "sample")
		vim.fn.mkdir(vim.fs.joinpath(repo, "src"), "p")
		local function git(...)
			local output = vim.fn.system({ "git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", ... })
			assert(vim.v.shell_error == 0, output)
		end
		git("init", "-q", "-b", "develop")
		git("commit", "-q", "--allow-empty", "-m", "init")
		local file = vim.fs.joinpath(artifacts, "sample", "misc/feat/task.md")
		local feat = vim.fs.joinpath(repo, require("neoplane.terms.artifacts.paths").source(file).branch)
		local spare = vim.fs.joinpath(repo, "spare")
		git("worktree", "add", "-q", "-b", vim.fs.basename(feat), feat)
		git("worktree", "add", "-q", "-b", "spare", spare)
		link(repo, "misc/other/plan.md")
		start("named", feat)
		start("spare", spare)
		start("root", vim.fs.joinpath(repo, "src"))
		open_panel()
		local rows = {
			". [focus]",
			"ready (2):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 feat",
			"○ named:2              (idle)",
			"    󰉋 other",
			"○ root:4               (idle)",
			"count: 2",
		}
		expect(rows)
		require("neoplane.task_panel").toggle()
		git("worktree", "remove", "--force", feat)
		git("worktree", "remove", "--force", spare)
		open_panel()
		expect(rows)
	]])
end

T["keeps the filtered selection on the count line the user moved to"] = function()
	child.lua([[
		add("misc/1-first")
		add("misc/2-second")
		opened = {}
		require("neoplane.helpers.file_windows").open = function(path)
			table.insert(opened, path)
		end
		require("neoplane.config").filter.keybindings["<Tab>"] = "next"
		open_panel()
		filter("s", 6)
		for _ = 1, 5 do
			press("<Tab>")
		end
		start("s", worktree("misc/1-first"))
		assert(vim.wait(5000, function() return #lines() == 7 end), vim.inspect(lines()))
		start("s2", worktree("misc/1-first"))
		assert(vim.wait(5000, function() return #lines() == 8 end), vim.inspect(lines()))
		press("<CR>")
		assert(#opened == 0, vim.inspect({ opened, lines() }))
	]])
end

T["does not follow the count line a vanished row left the selection on"] = function()
	child.lua([[
		add("misc/feat")
		local dir = worktree("misc/feat")
		start("zz", dir)
		local second = start("zz2", dir)
		require("neoplane.config").filter.keybindings["<Tab>"] = "next"
		open_panel()
		filter("zz", 3)
		press("<Tab>")
		second.term:kill()
		assert(vim.wait(5000, function() return #lines() == 2 end), vim.inspect(lines()))
		local third = start("zz3", dir)
		local focused = 0
		third.term.focus = function()
			focused = focused + 1
		end
		assert(vim.wait(5000, function() return #lines() == 3 end), vim.inspect(lines()))
		press("<CR>")
		assert(focused == 1, vim.inspect({ focused, lines() }))
	]])
end

T["drops the chosen count line once it is the only row left"] = function()
	child.lua([[
		add("misc/feat")
		local dir = worktree("misc/feat")
		local first = start("zz", dir)
		require("neoplane.config").filter.keybindings["<Tab>"] = "next"
		open_panel()
		filter("zz", 2)
		press("<Tab>")
		first.term:kill()
		assert(vim.wait(5000, function() return #lines() == 1 end), vim.inspect(lines()))
		local second = start("zz2", dir)
		local focused = 0
		second.term.focus = function()
			focused = focused + 1
		end
		assert(vim.wait(5000, function() return #lines() == 2 end), vim.inspect(lines()))
		press("<CR>")
		assert(focused == 1, vim.inspect({ focused, lines() }))
	]])
end

T["keeps the cursor and view when accepting a filter that matches nothing"] = function()
	child.lua([[
		for index = 1, 40 do
			add("misc/task" .. index)
		end
		open_panel()
		vim.fn.winrestview({ topline = 3, lnum = 6 })
		local before = vim.fn.winsaveview()
		filter("zzz", 1)
		press("<CR>")
		assert(vim.api.nvim_get_current_win() == panel_win)
		local after = vim.fn.winsaveview()
		assert(after.lnum == before.lnum and after.topline == before.topline, vim.inspect({ before, after }))
	]])
end

local notes_artifacts = [[
	artifacts = vim.fs.joinpath(projects, "notes")
	require("neoplane.config").dirs.artifacts = artifacts
]]

T["keeps a task's artifact folder that is also a checkout path"] = function()
	child.lua(notes_artifacts)
	child.lua([[
		start("a", add_task("sample"))
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 sample",
			row("a", 2, "idle"),
			"count: 1",
		})
	]])
end

T["lists a linked checkout that is a task folder under its folder task and the linked tasks, once each"] = function()
	child.lua(notes_artifacts)
	child.lua([[
		local dir = add_task("notes")
		local other = add_task("notes/other")
		local second = vim.fs.joinpath(projects, "notes", "second")
		local paths = require("neoplane.terms.artifacts.paths")
		local function link_to(path, folder)
			paths.link(path, folder, vim.fs.joinpath(folder, "plan.md"))
		end
		init_repo(dir, "topic")
		init_repo(second, "second")
		link_to(dir, other)
		start("a", dir)
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 notes",
			row("a", 2, "idle"),
			"  󰉋 other",
			row("a", 2, "idle"),
			"count: 1",
		})
		require("neoplane.task_panel").toggle()
		link_to(dir, dir)
		link_to(second, dir)
		start("b", second)
		start("c", dir)
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 notes",
			row("a", 2, "idle"),
			row("b", 3, "idle"),
			row("c", 4, "idle"),
			"  󰉋 other",
			row("a", 2, "idle"),
			row("c", 4, "idle"),
			"count: 1",
		})
	]])
end

T["lists an unlinked checkout that is a task folder under its folder task and the branch owners"] = function()
	child.lua(notes_artifacts)
	child.lua([[
		add_task("notes/misc/feat")
		local file = vim.fs.joinpath(artifacts, "notes/misc/feat/task.md")
		local branch = require("neoplane.terms.artifacts.paths").source(file).branch
		start("a", add_task(branch))
		open_panel()
		expect({
			". [focus]",
			"ready (2):",
			"󰉋 " .. branch,
			row("a", 2, "idle"),
			"󰉋 notes",
			"  󰉋 misc",
			"    󰉋 feat",
			row("a", 2, "idle"),
			"count: 2",
		})
	]])
end

T["lists a term started without a display name under its key alone"] = function()
	child.lua([[
		local dir = add("misc/feat")
		local terms = require("neoplane.terms")
		terms.start({ key = "command", cwd = dir, cmd = "sleep 60", hidden = true })
		terms.start({ key = "shell", cwd = dir, hidden = true })
		open_panel()
		expect({
			". [focus]",
			"ready (1):",
			"󰉋 sample",
			"  󰉋 misc",
			"    󰉋 feat",
			row("command", 2, "idle"),
			row("shell", 3, "idle"),
			"count: 1",
		})
	]])
end

return T
