local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				root = vim.fn.tempname()
				projects, artifacts = root .. "/projects", root .. "/artifacts"
				vim.env.XDG_STATE_HOME = root .. "/state"
				dirs = { projects = projects, artifacts = artifacts }
				calls, notices, painted, running = {}, {}, {}, 0
				local function called(name)
					return function() table.insert(calls, name); return "true" end
				end
				require("neoplane").setup({
					dirs = dirs,
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					open_files_do_not_replace_types = {},
					commands = {}, templates = {}, middlewares = {},
					min_runtime = 0,
					on_status = function() end,
					create = function(path) vim.cmd.edit(vim.fn.fnameescape(path)) end,
					tasks = {
						default_status = "ready", default_mode = "focus",
						status = {
							{ name = "draft", modes = { "focus" } },
							{ name = "ready", modes = { "focus" } },
							{ name = "done", modes = { "past" } },
						},
					},
					task_panel = {
						width = 50,
						keybindings = { ["/"] = "filter", n = "next_mode", s = "set_root", u = "up_root", q = "close" },
					},
					filter = { keybindings = { ["<CR>"] = "accept" } },
					steps = {
						{ name = "build", source = { "task.md", "plan.md" }, target = { "result.md", "merged.txt" },
							fork = "fork", status = { "ready" }, command = called("build") },
						{ name = "check", source = "notes.txt", variants = { "first", "second" }, on_success = called("check") },
						{ name = "free", command = called("free") },
					},
					task_commands = { { name = "note", source = "task.md", command = called("note") } },
				})
				config = require("neoplane.config")
				index = require("neoplane.terms.artifacts.tasks")
				paths = require("neoplane.terms.artifacts.paths")
				commands = require("neoplane.terms.artifacts.commands")
				yaml = require("neoplane.yaml")
				discovery = require("neoplane.helpers.discovery")
				vim.notify = function(message) table.insert(notices, message) end
				local run = discovery.run
				discovery.run = function(read, current, complete)
					running = running + 1
					run(read, current, function(...)
						complete(...)
						running = running - 1
					end)
				end
				local set_extmark = vim.api.nvim_buf_set_extmark
				vim.api.nvim_buf_set_extmark = function(buf, namespace, line, col, opts)
					if opts.hl_group == "NeoplaneEligibleTask" then
						table.insert(painted, vim.api.nvim_buf_get_text(buf, line, col, line, opts.end_col, {})[1])
					end
					return set_extmark(buf, namespace, line, col, opts)
				end
				function git(checkout, ...)
					local result = vim.system({ "git", "-C", checkout, ... }, { text = true }):wait()
					assert(result.code == 0, result.stderr)
					return result.stdout
				end
				function repository(path, branch)
					vim.fn.mkdir(path, "p")
					git(path, "init", "-q", "-b", branch)
					return path
				end
				function save(path, metadata)
					path = vim.fs.joinpath(dirs.artifacts, path)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					local lines = { "---" }
					vim.list_extend(lines, metadata or {})
					vim.list_extend(lines, { "---", "", "body" })
					vim.fn.writefile(lines, path)
					return path
				end
				approved = { "approved: true" }
				function settle()
					assert(vim.wait(10000, function() return running == 0 end, 5), "a check did not finish")
				end
				function refresh(unsettled)
					local done = false
					index.refresh(function() done = true end)
					assert(vim.wait(10000, function() return done end, 5), "the index was not rebuilt")
					if not unsettled then settle() end
				end
				function open_panel()
					refresh()
					require("neoplane.task_panel").toggle()
					panel_win, panel_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
					settle()
				end
				function press(key)
					assert(vim.fn.maparg(key, "n", false, true).callback)()
				end
				function marks(name)
					local namespace = name and vim.api.nvim_create_namespace(name) or -1
					return vim.api.nvim_buf_get_extmarks(panel_buf, namespace, 0, -1, { details = true })
				end
				function titles()
					local result = {}
					for _, mark in ipairs(marks()) do
						if mark[4].hl_group == "NeoplaneEligibleTask" then
							table.insert(result, vim.api.nvim_buf_get_text(panel_buf, mark[2], mark[3], mark[2], mark[4].end_col, {})[1])
						end
					end
					table.sort(result)
					return result
				end
				function expect(expected)
					assert(vim.deep_equal(titles(), expected), vim.inspect({ titles(), notices }))
				end
				function offered(task)
					local result = {}
					for name in vim.fs.dir(vim.fs.joinpath(dirs.artifacts, task)) do
						vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(dirs.artifacts, task, name)))
						vim.ui.select = function(items)
							for _, item in ipairs(items) do
								if item.source_selection then table.insert(result, name .. " " .. item.step_label) end
							end
						end
						commands.select_for_current_file()
					end
					return result
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["colors the titles of the tasks whose step menu offers a sourced lifecycle step, without side effects"] = function()
	child.lua([[
		for _, project in ipairs({ "sample", "other", "merging" }) do
			repository(projects .. "/" .. project .. "/main", "main")
		end
		repository(projects .. "/direct", "main")
		vim.cmd.cd(projects .. "/sample/main")
		local expected = {
			["sample/misc/companion"] = { "plan.md build" },
			["sample/misc/shadowed"] = {},
			["sample/misc/command"] = {},
			["sample/misc/variant"] = { "notes.txt check:first", "notes.txt check:second" },
			["sample/misc/early"] = {},
			["sample/misc/finished"] = {},
			["sample/misc/marked"] = {},
			["other/misc/elsewhere"] = { "plan.md build" },
			["merging/misc/queued"] = {},
			["merging/misc/readonly"] = { "notes.txt check:first", "notes.txt check:second" },
			["direct/misc/unforkable"] = {},
		}
		for task in pairs(expected) do save(task .. "/task.md") end
		save("sample/misc/companion/plan.md", approved)
		save("sample/misc/shadowed/task.md", approved)
		save("sample/misc/shadowed/plan.md")
		save("sample/misc/variant/notes.txt")
		save("sample/misc/early/task.md", { "status: draft" })
		save("sample/misc/early/plan.md", approved)
		save("sample/misc/finished/plan.md", approved)
		save("sample/misc/finished/result.md")
		save("sample/misc/marked/plan.md", { "approved: true", "step: build" })
		save("sample/misc/flat.task.md", approved)
		save("other/misc/elsewhere/plan.md", approved)
		save("merging/misc/queued/plan.md", approved)
		save("merging/misc/queued/mergeable.txt")
		save("merging/misc/readonly/notes.txt")
		save("direct/misc/unforkable/plan.md", approved)

		local function state()
			local result = { git(projects .. "/sample/main", "config", "--local", "--list"), vim.fn.getcwd() }
			for path, kind in vim.fs.dir(root, { depth = math.huge }) do
				local full = vim.fs.joinpath(root, path)
				local stat = vim.uv.fs_stat(full)
				table.insert(result, path .. (kind == "file" and vim.fn.sha256(vim.fn.readblob(full)) or ""))
				table.insert(result, stat.ino .. ":" .. stat.mtime.sec .. "." .. stat.mtime.nsec)
			end
			return result
		end
		refresh()
		local before = state()
		local spawned = {}
		local system = vim.system
		vim.system = function(command, ...)
			table.insert(spawned, table.concat(command, " "))
			return system(command, ...)
		end
		for _, name in ipairs({ "jobstart", "termopen", "input", "confirm" }) do
			vim.fn[name] = function() error("called " .. name) end
		end
		vim.ui.select = function() error("prompted") end
		vim.ui.input = vim.ui.select
		require("neoplane.task_panel").toggle()
		panel_win, panel_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		press("u")
		settle()
		vim.system = system
		assert(vim.deep_equal(state(), before))
		assert(#calls == 0 and #notices == 0, vim.inspect({ calls, notices }))
		assert(#require("neoplane.terms").panel_history.filter(function() return true end) == 0)
		assert(next(require("neoplane.terms.artifacts.active").occupancy().projects) == nil)
		for _, command in ipairs(spawned) do
			local read = vim.startswith(command, "yq ") or command:find(" branch --show-current", 1, true)
				or command:find(" config --local --null --get-regexp ", 1, true)
			assert(read, command)
		end
		expect({ "companion", "elsewhere", "readonly", "variant" })
		vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("#")))
		for task, items in pairs(expected) do
			assert(vim.deep_equal(offered(task), items), task .. vim.inspect(offered(task)))
		end
		vim.cmd.edit(artifacts .. "/sample/misc/flat.task.md")
		vim.ui.select = function(items)
			for _, item in ipairs(items) do assert(not item.source_selection, item.name) end
		end
		commands.select_for_current_file()
	]])
end

T["reads Git once per checkout in a check, and only for approved sources"] = function()
	child.lua([[
		local main = repository(projects .. "/sample/main", "main")
		repository(projects .. "/sample/extra", "extra")
		repository(projects .. "/idle/main", "main")
		vim.cmd.cd(main)
		for _, name in ipairs({ "a", "b", "c" }) do
			save("sample/misc/" .. name .. "/task.md", approved)
			save("idle/misc/" .. name .. "/task.md")
		end
		open_panel()
		press("u")
		settle()
		expect({ "a", "b", "c" })
		local spawned = {}
		local system = vim.system
		vim.system = function(command, ...)
			table.insert(spawned, table.concat(command, " "))
			return system(command, ...)
		end
		refresh()
		table.sort(spawned)
		local links = " config --local --null --get-regexp \\.neoterm-artifact(s|-source)$"
		assert(vim.deep_equal(spawned, {
			"git -C " .. projects .. "/sample/extra branch --show-current",
			"git -C " .. projects .. "/sample/extra" .. links,
			"git -C " .. main .. " branch --show-current",
			"git -C " .. main .. links,
		}), vim.inspect(spawned))
	]])
end

T["follows the winning source, approval and unsaved edits on refresh"] = function()
	child.lua([[
		vim.cmd.cd(repository(projects .. "/sample/main", "main"))
		local source = save("sample/misc/alpha/task.md", approved)
		save("sample/misc/beta/task.md", approved)
		open_panel()
		local function check(expected)
			expect(expected and { "alpha", "beta" } or { "beta" })
			vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("#")))
			assert((#offered("sample/misc/alpha") > 0) == expected)
			vim.api.nvim_set_current_win(panel_win)
			settle()
		end
		check(true)
		local plan = save("sample/misc/alpha/plan.md")
		refresh()
		check(false)
		save("sample/misc/alpha/plan.md", approved)
		refresh()
		check(true)
		assert(vim.uv.fs_symlink(plan, root .. "/alias.md"))
		local alias = vim.fn.bufadd(root .. "/alias.md")
		vim.fn.bufload(alias)
		vim.api.nvim_buf_set_lines(alias, -1, -1, false, { "unsaved" })
		refresh()
		check(false)
		vim.api.nvim_buf_delete(alias, { force = true })
		local lifecycle_source = require("neoplane.terms.artifacts.lifecycle_source")
		local _, release = lifecycle_source.reserve(lifecycle_source.resolve(config.steps[1], source))
		refresh()
		check(false)
		release()
		refresh()
		check(true)
		save("sample/misc/alpha/plan.md", { "approved: true", "step: build" })
		refresh()
		check(false)
	]])
end

T["colors exactly a multibyte title and leaves every other highlight as it was"] = function()
	child.lua([[
		vim.cmd.cd(repository(projects .. "/sample/main", "main"))
		local name = "été 日本 ✓"
		local folder = vim.fs.dirname(save("sample/misc/" .. name .. "/task.md"))
		save("sample/misc/" .. name .. "/notes.txt")
		require("neoplane.terms.artifacts.merge_queue").state = function() return { state = "waiting" } end
		require("neoplane.terms").start({
			key = "job", display_name = "job", cwd = folder, cmd = "sleep 60", hidden = true,
		})
		open_panel()
		local lines = vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
		assert(lines[2] == "ready (1):" and lines[3] == "󰉋 misc" and lines[4] == "  󰉋 " .. name .. "  [merge waiting]"
			and lines[5]:find("job:", 1, true), vim.inspect(lines))
		local eligible = marks("neoplane-task-panel-eligible")
		assert(#eligible == 1, vim.inspect(eligible))
		local start_col = #"  󰉋 "
		assert(eligible[1][2] == 3 and eligible[1][3] == start_col and eligible[1][4].end_col == start_col + #name,
			vim.inspect(eligible))
		local function color(line, text)
			local col = assert(lines[line]:find(text, 1, true))
			vim.cmd.redraw()
			local position = vim.fn.screenpos(panel_win, line, col)
			return vim.fn.screenattr(position.row, position.col)
		end
		assert(color(4, "é") == color(4, "✓") and color(4, "é") == color(4, "本"))
		local ordinary = color(4, "[")
		assert(color(4, "é") ~= ordinary and color(4, "󰉋") == ordinary)
		local others = marks("neoplane-task-panel")
		local terminal, heading, ancestor = color(5, "job"), color(2, "ready"), color(3, "misc")
		assert(vim.fn.delete(folder .. "/notes.txt") == 0)
		refresh()
		expect({})
		local function without_ids(items)
			return vim.tbl_map(function(mark) return { unpack(mark, 2) } end, items)
		end
		assert(vim.deep_equal(without_ids(marks("neoplane-task-panel")), without_ids(others)))
		assert(color(4, "é") == ordinary)
		assert(color(5, "job") == terminal and color(2, "ready") == heading and color(3, "misc") == ancestor)
	]])
end

T["a theme can override the highlight"] = function()
	child.lua([[
		vim.cmd.cd(repository(projects .. "/sample/main", "main"))
		vim.api.nvim_set_hl(0, "NeoplaneEligibleTask", { fg = "#123456" })
		open_panel()
		assert(vim.api.nvim_get_hl(0, { name = "NeoplaneEligibleTask" }).fg == 0x123456)
		vim.cmd("highlight clear")
		refresh()
		assert(vim.api.nvim_get_hl(0, { name = "NeoplaneEligibleTask" }).link == "DiagnosticOk")
	]])
end

T["does not depend on the working directory when several checkouts match"] = function()
	child.lua([[
		local main = repository(projects .. "/sample/main", "develop")
		local first, second = repository(projects .. "/sample/first", "first"), repository(projects .. "/sample/second", "second")
		local source = save("sample/misc/linked/task.md", approved)
		for _, checkout in ipairs({ first, second }) do paths.link(checkout, vim.fs.dirname(source), source) end
		vim.cmd.cd(main)
		local file_win = vim.api.nvim_get_current_win()
		open_panel()
		for _, checkout in ipairs({ first, second, main }) do
			vim.cmd.cd(checkout)
			refresh()
			expect({})
		end
		vim.api.nvim_set_current_win(file_win)
		assert(#offered("sample/misc/linked") == 0)
		vim.fn.writefile({ "code" }, second .. "/code.lua")
		vim.cmd.edit(second .. "/code.lua")
		settle()
		for _, checkout in ipairs({ first, second, main }) do
			vim.cmd.cd(checkout)
			refresh()
			expect({ "linked" })
		end
		assert(#offered("sample/misc/linked") == 1)
	]])
end

T["prefers the checkout holding the winning source, as if it were the current buffer"] = function()
	child.lua([[
		local main, first = repository(projects .. "/sample/main", "develop"), repository(projects .. "/sample/first", "first")
		local second = repository(projects .. "/sample/second", "second")
		dirs.artifacts = first .. "/artifacts"
		vim.cmd.cd(main)
		local source = save("sample/misc/linked/task.md", approved)
		for _, checkout in ipairs({ first, second }) do paths.link(checkout, vim.fs.dirname(source), source) end
		local file_win = vim.api.nvim_get_current_win()
		open_panel()
		expect({ "linked" })
		vim.api.nvim_set_current_win(file_win)
		assert(#offered("sample/misc/linked") == 1)
	]])
end

for _, change in ipairs({ "source", "mode", "root", "filter", "close", "reopen" }) do
	T["a check finishing after a change colors only titles still shown: " .. change] = function()
		child.lua(
			[[local change = ...
			vim.cmd.cd(repository(projects .. "/sample/main", "main"))
			save("sample/scope/nested/task.md")
			save("sample/misc/alpha/task.md", approved)
			save("sample/misc/beta/task.md", { "approved: true", "hold: true" })
			local read_lines, release = yaml.read_lines, nil
			yaml.read_lines = function(lines)
				if discovery.is_async() and not release and vim.tbl_contains(lines, "hold: true") then
					coroutine.yield(function(resume) release = resume end)
				end
				return read_lines(lines)
			end
			refresh()
			require("neoplane.task_panel").toggle()
			panel_buf = vim.api.nvim_get_current_buf()
			assert(vim.wait(5000, function() return release ~= nil end, 5))
			if change == "source" then
				save("sample/misc/alpha/task.md")
				refresh(true)
			elseif change == "mode" then
				press("n")
			elseif change == "root" then
				vim.fn.search("scope")
				press("s")
			elseif change == "filter" then
				press("/")
				vim.api.nvim_buf_set_lines(0, 0, -1, false, { "beta" })
				vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
				assert(vim.wait(1000, function()
					return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: 1"
				end, 5))
			else
				press("q")
			end
			if change == "reopen" then
				for _, name in ipairs({ "alpha", "beta" }) do save("sample/misc/" .. name .. "/task.md") end
				refresh(true)
				require("neoplane.task_panel").toggle()
				panel_buf = vim.api.nvim_get_current_buf()
			end
			assert(#painted == 0)
			release()
			settle()
			local expected = ({ source = { "alpha", "beta", "beta" }, filter = { "beta" } })[change] or {}
			assert(vim.deep_equal(painted, expected), vim.inspect(painted))
			assert(#notices == 0 and vim.v.errmsg == "", vim.inspect({ notices, vim.v.errmsg }))
			if change == "source" then
				expect({ "beta" })
			elseif change == "filter" then
				expect({ "beta" })
				assert(vim.fn.maparg("<Esc>", "i", false, true).callback)()
				expect({ "alpha", "beta" })
			elseif change == "mode" or change == "root" then
				press(change == "mode" and "n" or "u")
				settle()
				expect({ "alpha", "beta" })
			end
		]],
			{ change }
		)
	end
end

T["refreshes arriving faster than a check do not hold its results back"] = function()
	child.lua([[
		local main = repository(projects .. "/sample/main", "main")
		vim.cmd.cd(main)
		for _, name in ipairs({ "alpha", "beta", "gamma" }) do save("sample/misc/" .. name .. "/task.md", approved) end
		open_panel()
		expect({ "alpha", "beta", "gamma" })
		local checks, active, most = 0, 0, 0
		local eligibility = commands.eligibility
		commands.eligibility = function()
			checks = checks + 1
			local is_eligible = eligibility()
			return function(task, failures)
				active = active + 1
				most = math.max(most, active)
				coroutine.yield(function(resume) vim.defer_fn(resume, 40) end)
				active = active - 1
				return is_eligible(task, failures)
			end
		end
		save("sample/misc/alpha/task.md")
		refresh(true)
		local file = vim.fn.bufadd(main .. "/code.lua")
		local refreshes = 0
		local timer = vim.uv.new_timer()
		timer:start(0, 20, vim.schedule_wrap(function()
			refreshes = refreshes + 1
			vim.api.nvim_exec_autocmds("BufEnter", { buffer = file })
		end))
		local cleared = vim.wait(3000, function() return vim.deep_equal(titles(), { "beta", "gamma" }) end, 5)
		timer:stop()
		timer:close()
		assert(cleared, vim.inspect({ titles(), checks, refreshes }))
		assert(checks < refreshes and most == 1, vim.inspect({ checks, refreshes, most }))
		settle()
		expect({ "beta", "gamma" })
		local finished = checks
		vim.wait(200, function() return false end)
		assert(checks == finished, "checks went on without a refresh")
	]])
end

T["filtering reuses the results of the last check"] = function()
	child.lua([[
		vim.cmd.cd(repository(projects .. "/sample/main", "main"))
		for _, name in ipairs({ "alpha", "beta" }) do save("sample/misc/" .. name .. "/task.md", approved) end
		open_panel()
		expect({ "alpha", "beta" })
		local checks = 0
		local eligibility = commands.eligibility
		commands.eligibility = function() checks = checks + 1; return eligibility() end
		press("/")
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "beta" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		assert(vim.wait(1000, function() return #titles() == 1 end, 5))
		expect({ "beta" })
		assert(checks == 0)
		refresh()
		assert(checks == 1)
		assert(vim.fn.maparg("<Esc>", "i", false, true).callback)()
		expect({ "alpha", "beta" })
		assert(checks == 1)
	]])
end

for _, problem in ipairs({ "malformed", "scalar", "unreadable", "broken read", "inaccessible", "injected" }) do
	T["a failing check leaves only its task ordinary and is reported once: " .. problem] = function()
		child.lua(
			[[local problem = ...
			vim.cmd.cd(repository(projects .. "/sample/main", "main"))
			local task = save("sample/misc/alpha/task.md", approved)
			local plan = save("sample/misc/alpha/plan.md", approved)
			save("sample/misc/beta/task.md", approved)
			save("sample/misc/gamma/task.md")
			local function repair() save("sample/misc/alpha/plan.md", approved) end
			local cause = ({
				malformed = "cannot parse the frontmatter of " .. plan .. ": ",
				scalar = "cannot parse the frontmatter of " .. plan .. ": it is not a mapping",
				unreadable = "cannot read the source: " .. plan .. ": Permission denied",
				["broken read"] = "cannot read the source: " .. vim.uv.fs_realpath("/proc/self/mem") .. ": ",
				inaccessible = "cannot inspect " .. task .. ": EACCES",
				injected = "sentinel failure",
			})[problem]
			if problem == "malformed" then
				save("sample/misc/alpha/plan.md", { "approved: true", "extra: [" })
			elseif problem == "scalar" then
				save("sample/misc/alpha/plan.md", { "approved" })
			elseif problem == "unreadable" then
				assert(vim.uv.fs_chmod(plan, 0))
				repair = function() assert(vim.uv.fs_chmod(plan, 420)) end
			elseif problem == "broken read" then
				assert(vim.fn.delete(plan) == 0 and vim.uv.fs_symlink("/proc/self/mem", plan))
				repair = function()
					assert(vim.fn.delete(plan) == 0)
					save("sample/misc/alpha/plan.md", approved)
				end
			elseif problem == "inaccessible" then
				assert(vim.uv.fs_chmod(vim.fs.dirname(plan), 256))
				repair = function() assert(vim.uv.fs_chmod(vim.fs.dirname(plan), 493)) end
			else
				local is_enabled = commands.is_enabled
				commands.is_enabled = function(opts)
					if opts.file == plan then error("sentinel failure", 0) end
					return is_enabled(opts)
				end
				repair = function() commands.is_enabled = is_enabled end
			end
			open_panel()
			expect({ "beta" })
			local rows = vim.api.nvim_buf_get_lines(panel_buf, 1, -1, false)
			assert(rows[1] == "ready (3):" and rows[#rows] == "count: 3", vim.inspect(rows))
			assert(#notices == 1 and notices[1]:find("sample/misc/alpha: " .. cause, 1, true)
				and not notices[1]:find("beta", 1, true), vim.inspect(notices))
			refresh()
			expect({ "beta" })
			assert(#notices == 1, vim.inspect(notices))
			if problem == "malformed" or problem == "scalar" then
				vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("#")))
				assert(#offered("sample/misc/alpha") == 0 and #notices == 1, vim.inspect(notices))
			end
			repair()
			refresh()
			expect({ "alpha", "beta" })
			assert(#notices == 1, vim.inspect(notices))
		]],
			{ problem }
		)
	end
end

for _, reversed in ipairs({ false, true }) do
	T["a step that cannot be checked does not hide an eligible one, in " .. (reversed and "reversed order" or "order")] = function()
		child.lua(
			[[local reversed = ...
			table.insert(config.steps, 2, { name = "audit", source = "plan.md", command = "true" })
			if reversed then
				local steps = {}
				for _, step in ipairs(config.steps) do table.insert(steps, 1, step) end
				config.steps = steps
			end
			vim.cmd.cd(repository(projects .. "/sample/main", "main"))
			for _, name in ipairs({ "both", "failing", "refused", "sound" }) do
				save("sample/misc/" .. name .. "/task.md")
				save("sample/misc/" .. name .. "/plan.md", { name ~= "refused" and "approved: true" or nil })
			end
			local malformed = { "approved: true", "extra: [" }
			save("sample/misc/both/plan.md", malformed)
			save("sample/misc/both/notes.txt")
			save("sample/misc/failing/plan.md", malformed)
			open_panel()
			expect({ "both", "sound" })
			local function count(text)
				return select(2, notices[#notices]:gsub(vim.pesc(text), ""))
			end
			assert(#notices == 1 and count("sample/misc/both: cannot parse the frontmatter") == 1
				and count("sample/misc/failing: cannot parse the frontmatter") == 1 and count("sample/misc/") == 4,
				vim.inspect(notices))
			local parsed = 0
			local read_lines = yaml.read_lines
			yaml.read_lines = function(...)
				parsed = parsed + 1
				return read_lines(...)
			end
			refresh()
			assert(parsed == 2, "a source shared by steps was parsed again in a check: " .. parsed)
			yaml.read_lines = read_lines
			assert(#notices == 1, vim.inspect(notices))
			vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("#")))
			assert(vim.deep_equal(offered("sample/misc/both"), { "notes.txt check:first", "notes.txt check:second" }))
			assert(#offered("sample/misc/failing") == 0 and #offered("sample/misc/refused") == 0)
			assert(#offered("sample/misc/sound") == 2)
			local is_enabled = commands.is_enabled
			commands.is_enabled = function(opts)
				if opts.step.name == "audit" then error("sentinel failure", 0) end
				return is_enabled(opts)
			end
			refresh()
			expect({ "both", "sound" })
			assert(#notices == 2 and notices[2]:find("sample/misc/sound: sentinel failure", 1, true)
				and count("sample/misc/") == 1, vim.inspect(notices))
		]],
			{ reversed }
		)
	end
end

for _, problem in ipairs({ "missing", "exiting", "killed" }) do
	T["a failing YAML command is reported and does not stick: " .. problem] = function()
		child.lua(
			[[local problem = ...
			package.preload.lyaml = function() error("not installed") end
			package.loaded.lyaml, package.loaded["neoplane.yaml"] = nil, nil
			vim.cmd.cd(repository(projects .. "/sample/main", "main"))
			save("sample/misc/alpha/task.md", approved)
			save("sample/misc/beta/notes.txt")
			save("sample/misc/beta/task.md", { "status: draft" })
			local system = vim.system
			local commands_by_problem = {
				missing = { root .. "/no-such-yq" },
				exiting = { "sh", "-c", "echo broken backend >&2; exit 3" },
				killed = { "sh", "-c", "kill -9 $$" },
			}
			vim.system = function(command, ...)
				return system(command[1] == "yq" and commands_by_problem[problem] or command, ...)
			end
			open_panel()
			expect({ "beta" })
			local cause = ({ missing = "ENOENT", exiting = "broken backend", killed = "signal 9" })[problem]
			assert(#notices == 1 and notices[1]:find("sample/misc/alpha: ", 1, true) and notices[1]:find(cause, 1, true),
				vim.inspect(notices))
			vim.system = system
			refresh()
			expect({ "alpha", "beta" })
			assert(#notices == 1, vim.inspect(notices))
		]],
			{ problem }
		)
	end
end

local order_fixture = [[
	local make_later_directory = dofile("tests/neoplane/make_later_directory.lua")
	vim.cmd.cd(repository(projects .. "/sample/main", "main"))
	---Create a task directory later than every other one.
	function make(task, metadata)
		make_later_directory(vim.fs.joinpath(artifacts, task))
		save(task .. "/task.md", metadata)
	end
	function rows()
		return vim.tbl_map(function(line) return (line:gsub("^[%s󰉋]*", "")) end, vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false))
	end
	function expect_rows(...)
		assert(vim.deep_equal(rows(), { ... }), vim.inspect(rows()))
	end
	function toggle()
		require("neoplane.task_panel").toggle()
		panel_win, panel_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
	end
	checks, held = 0, {}
	---Make each check wait, once it has started, until `release`.
	function hold()
		local eligibility = commands.eligibility
		commands.eligibility = function(...)
			checks = checks + 1
			local rank, first = eligibility(...), true
			return function(task, failures)
				if first and holding then
					first = false
					coroutine.yield(function(resume) table.insert(held, resume) end)
				end
				return rank(task, failures)
			end
		end
		holding = true
	end
	function expect_held()
		assert(vim.wait(5000, function() return #held > 0 end, 5), "no check started")
	end
	function release()
		expect_held()
		table.remove(held, 1)()
	end
	draws = 0
	local set_lines = vim.api.nvim_buf_set_lines
	vim.api.nvim_buf_set_lines = function(buf, ...)
		if buf == panel_buf then draws = draws + 1 end
		return set_lines(buf, ...)
	end
]]

T["sorts by priority and age at first, then in the order of auto mode once the check ends"] = function()
	child.lua(order_fixture .. [[
		make("sample/misc/old")
		make("sample/misc/new")
		make("sample/misc/high", { "priority: 2" })
		make("sample/misc/low", { "priority: -1" })
		make("sample/misc/early", approved)
		make("sample/misc/both", { "approved: true", "priority: -7" })
		save("sample/misc/both/notes.txt")
		make("sample/misc/late", { "priority: -8" })
		save("sample/misc/late/notes.txt")
		refresh()
		hold()
		toggle()
		expect_rows("sample [focus]", "ready (7):", "misc", "high", "old", "new", "early", "low", "both", "late", "count: 7")
		release()
		settle()
		expect_rows("sample [focus]", "ready (7):", "misc", "both", "late", "early", "high", "old", "new", "low", "count: 7")
		holding = false
		local upcoming = vim.tbl_map(function(item) return item.task.parts[3] end, require("neoplane.terms.artifacts.auto").upcoming())
		assert(vim.deep_equal(upcoming, vim.list_slice(rows(), 4, 10)), vim.inspect(upcoming))
		holding = true
		save("sample/misc/new/task.md", { "priority: 3" })
		refresh(true)
		expect_rows("sample [focus]", "ready (7):", "misc", "both", "late", "early", "new", "high", "old", "low", "count: 7")
		holding = false
		release()
		settle()
	]])
end

T["places a folder by its best task in each status group"] = function()
	child.lua(order_fixture .. [[
		make("sample/a/one", { "priority: 1" })
		make("sample/b/two")
		save("sample/b/two/notes.txt")
		make("sample/b/three", { "priority: -5" })
		make("sample/b/four", { "status: draft" })
		make("sample/a/inner/five", { "status: draft", "priority: 5" })
		make("sample/a/six", { "status: draft", "priority: -5" })
		open_panel()
		expect_rows(
			"sample [focus]", "draft (3):", "a", "inner", "five", "six", "b", "four",
			"ready (3):", "b", "two", "three", "a", "one", "count: 6"
		)
	]])
end

T["a saved priority reorders the open panel"] = function()
	child.lua(order_fixture .. [[
		make("sample/misc/a")
		make("sample/misc/b")
		open_panel()
		expect_rows("sample [focus]", "ready (2):", "misc", "a", "b", "count: 2")
		save("sample/misc/b/task.md", { "priority: 1" })
		assert(vim.wait(3000, function() return rows()[4] == "b" end, 5), vim.inspect(rows()))
		settle()
		expect_rows("sample [focus]", "ready (2):", "misc", "b", "a", "count: 2")
	]])
end

T["a finished check redraws once and starts no other check than the one a refresh requested meanwhile"] = function()
	child.lua(order_fixture .. [[
		make("sample/misc/a")
		refresh()
		hold()
		toggle()
		draws = 0
		release()
		settle()
		vim.wait(50)
		assert(draws == 1 and checks == 1, vim.inspect({ draws, checks }))
		refresh(true)
		expect_held()
		refresh(true)
		refresh(true)
		draws = 0
		release()
		release()
		settle()
		vim.wait(50)
		assert(draws == 2 and checks == 3, vim.inspect({ draws, checks }))
	]])
end

for _, panel in ipairs({ "open", "closed", "reopened" }) do
	T["a check ending while Neovim refuses changes redraws after that if the same panel is still open: " .. panel] = function()
		child.lua(order_fixture .. [[
			local panel = ...
			make("sample/misc/a")
			make("sample/misc/b")
			save("sample/misc/b/notes.txt")
			refresh()
			hold()
			toggle()
			expect_held()
			draws = 0
			local buffer = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_attach(buffer, false, {
				on_detach = function()
					release()
					settle()
				end,
			})
			vim.api.nvim_buf_delete(buffer, { force = true })
			assert(draws == 0, draws)
			if panel ~= "open" then press("q") end
			if panel == "reopened" then toggle() end
			assert(vim.wait(1000, function() return panel ~= "open" or draws > 0 end, 5))
			vim.wait(50)
			assert(draws == (panel == "open" and 1 or 0), draws)
			if panel == "open" then
				expect_rows("sample [focus]", "ready (2):", "misc", "b", "a", "count: 2")
			elseif panel == "reopened" then
				expect_rows("sample [focus]", "ready (2):", "misc", "a", "b", "count: 2")
				release()
				settle()
				expect_rows("sample [focus]", "ready (2):", "misc", "b", "a", "count: 2")
			end
			assert(vim.v.errmsg == "" and #notices == 0, vim.inspect({ vim.v.errmsg, notices }))
		]], { panel })
	end
end

for _, filtering in ipairs({ false, true }) do
	T["the cursor follows its row when a check moves it" .. (filtering and ", and so does the selected match" or "")] = function()
		child.lua(order_fixture .. [[
			local filtering = ...
			config.filter.keybindings["<C-n>"] = "next"
			make("sample/a/one")
			make("sample/b/two")
			require("neoplane.terms").start({
				key = "job", display_name = "job", cwd = artifacts .. "/sample/a/one", cmd = "sleep 60", hidden = true,
			})
			open_panel()
			local function row(line) return rows()[line] end
			local function at_cursor() return row(vim.api.nvim_win_get_cursor(panel_win)[1]) end
			local function selected()
				for _, mark in ipairs(marks("neoplane-task-panel")) do
					if mark[4].line_hl_group == "Visual" then return row(mark[2] + 1) end
				end
			end
			local job = rows()[5]
			assert(job:find("job", 1, true), vim.inspect(rows()))
			local first = { "sample [focus]", "ready (2):", "a", "one", job, "b", "two", "count: 2" }
			local second = { "sample [focus]", "ready (2):", "b", "two", "a", "one", job, "count: 2" }
			local moved = false
			local function move()
				moved = not moved
				if moved then
					save("sample/b/two/notes.txt")
				else
					assert(vim.fn.delete(artifacts .. "/sample/b/two/notes.txt") == 0)
				end
				refresh()
				expect_rows(unpack(moved and second or first))
			end
			expect_rows(unpack(first))
			if filtering then
				press("/")
				for _ = 1, 3 do vim.fn.maparg("<C-n>", "i", false, true).callback() end
				assert(selected() == "one", selected())
				move()
				assert(selected() == "one", selected())
				vim.api.nvim_set_current_win(panel_win)
			end
			for _, target in ipairs({ "a", "one", job, "b", "two", "ready (2):" }) do
				for index, text in ipairs(rows()) do
					if text == target then vim.api.nvim_win_set_cursor(panel_win, { index, 0 }) end
				end
				move()
				assert(at_cursor() == target, vim.inspect({ target, at_cursor() }))
				assert(not filtering or selected() == "one", selected())
			end
			vim.fn.search("two")
			local line = vim.api.nvim_win_get_cursor(panel_win)[1]
			assert(vim.fn.delete(artifacts .. "/sample/b", "rf") == 0)
			refresh()
			assert(vim.api.nvim_win_get_cursor(panel_win)[1] == math.min(line, #rows()), at_cursor())
			if not filtering then
				save("sample/c/task.md", { "status: draft" })
				vim.fn.search("ready")
				refresh()
				assert(at_cursor() == "ready (1):" and rows()[2] == "draft (1):", vim.inspect(rows()))
			end
		]], { filtering })
	end
end

for _, problem in ipairs({ "partway", "invalid step" }) do
	T["a check that fails as a whole clears the colors, orders by priority and age and is reported once: " .. problem] = function()
		child.lua(order_fixture .. [[
			local problem = ...
			make("sample/misc/alpha")
			make("sample/misc/beta", approved)
			make("sample/misc/gamma", approved)
			open_panel()
			local ranked = { "sample [focus]", "ready (3):", "misc", "beta", "gamma", "alpha", "count: 3" }
			expect_rows(unpack(ranked))
			local eligibility = commands.eligibility
			if problem == "partway" then
				commands.eligibility = function()
					local rank, count = eligibility(), 0
					return function(task, failures)
						count = count + 1
						if count == 3 then error("sentinel failure", 0) end
						return rank(task, failures)
					end
				end
			else
				table.insert(config.steps, { name = "sentinel failure", source = "other.txt", command = 5 })
			end
			refresh()
			refresh()
			expect({})
			expect_rows("sample [focus]", "ready (3):", "misc", "alpha", "beta", "gamma", "count: 3")
			assert(#notices == 1 and notices[1]:find("sentinel failure", 1, true), vim.inspect(notices))
			commands.eligibility = eligibility
			if problem == "invalid step" then table.remove(config.steps) end
			refresh()
			expect({ "beta", "gamma" })
			expect_rows(unpack(ranked))
		]], { problem })
	end
end

return T
