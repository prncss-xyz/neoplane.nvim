local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	parametrize = { { "term" }, { "task" }, { "auto" } },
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
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = artifacts },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					open_files_do_not_replace_types = {},
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					max_parallel_flows = 1,
					on_status = function() end,
					create = function(path) vim.cmd.edit(vim.fn.fnameescape(path)) end,
					term_panel = { width = 40, keybindings = {} },
					task_panel = { width = 40, keybindings = {} },
					auto_panel = { width = 40, keybindings = {} },
					filter = { keybindings = {} },
					git_status_icons = { untracked = "?" },
					tasks = {
						default_status = "ready",
						default_mode = "all",
						status = { { name = "ready", modes = { "all" } } },
					},
				})
				local system = vim.system
				vim.system = function(command, opts, callback)
					if command[1] ~= "gh" then
						return system(command, opts, callback)
					end
					vim.schedule(function() callback({ code = 0, stdout = "main", stderr = "" }) end)
				end
				function git_run(...)
					local output = vim.fn.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", ... })
					assert(vim.v.shell_error == 0, output)
				end
				main = vim.fs.joinpath(projects, "sample", "main")
				readme = vim.fs.joinpath(main, "README.md")
				git_run("init", "-q", "-b", "main", main)
				vim.fn.writefile({ "main" }, readme)
				git_run("-C", main, "add", ".")
				git_run("-C", main, "commit", "-q", "-m", "initial")
				function add_worktree()
					local worktree = vim.fs.joinpath(projects, "sample", "feature")
					git_run("-C", main, "worktree", "add", "-q", "-b", "feature", worktree)
					vim.fn.writefile({ "feature" }, vim.fs.joinpath(worktree, "file.txt"))
					return worktree
				end
				function open_artifact()
					local folder = vim.fs.joinpath(artifacts, "sample", "task")
					vim.fn.mkdir(folder, "p")
					local task = vim.fs.joinpath(folder, "task.md")
					vim.fn.writefile({ "task" }, task)
					require("neoplane.terms.artifacts.paths").link(main, folder, task)
					local bufnr = vim.fn.bufadd(task)
					vim.fn.bufload(bufnr)
					return bufnr
				end
				function open_file(path)
					vim.cmd.edit(vim.fn.fnameescape(path))
					file_win = vim.api.nvim_get_current_win()
				end
				toggles = {
					term = function()
						require("neoplane.terms").toggle_panel({ cwd = require("neoplane.terms.get_query_fn").any })
					end,
					task = function() require("neoplane.task_panel").toggle() end,
					auto = function() require("neoplane.auto_panel").toggle() end,
				}
				function open_panel(name)
					toggles[name]()
					panel_win = vim.api.nvim_get_current_win()
					panel_buf = vim.api.nvim_get_current_buf()
					vim.v.errmsg = ""
				end
				function open_filterable_panel(name)
					require("neoplane.config")[name .. "_panel"].keybindings["/"] = "filter"
					open_panel(name)
				end
				function assert_filter_kept()
					assert(vim.api.nvim_get_mode().mode == "n", vim.api.nvim_get_mode().mode)
					assert(vim.api.nvim_win_get_buf(popup) == input)
					assert(vim.api.nvim_buf_get_lines(input, 0, -1, false)[1] == "ma")
				end
				function close_other_windows()
					for _, win in ipairs(vim.api.nvim_list_wins()) do
						if win ~= panel_win and win ~= popup and win ~= other_win then
							vim.api.nvim_win_close(win, false)
						end
					end
				end
				function assert_popup_fits_panel()
					local row = vim.api.nvim_win_get_config(popup).row
					assert(row == vim.api.nvim_win_get_height(panel_win) - 3, row)
					local width = vim.api.nvim_win_get_width(popup)
					assert(width == vim.api.nvim_win_get_width(panel_win) - 2, width)
				end
				function assert_new_window_beside_panel(path)
					assert_panel_kept()
					local current = vim.api.nvim_get_current_win()
					assert(current ~= panel_win and current ~= popup)
					assert(vim.api.nvim_win_get_config(current).relative == "")
					assert(not vim.wo[current].winfixbuf)
					assert(vim.api.nvim_buf_get_name(0) == path, vim.api.nvim_buf_get_name(0))
					local row, col = unpack(vim.api.nvim_win_get_position(current))
					local panel_row = vim.api.nvim_win_get_position(panel_win)[1]
					assert(row == panel_row and col == vim.api.nvim_win_get_width(panel_win) + 1, row .. " " .. col)
				end
				function assert_panel_window_blanked()
					assert(not vim.api.nvim_buf_is_valid(panel_buf))
					assert(vim.api.nvim_win_get_buf(panel_win) ~= panel_buf)
					assert(vim.bo.buftype == "" and vim.bo.modifiable and vim.api.nvim_buf_get_name(0) == "")
					for name, value in pairs(globals) do
						assert(vim.wo[panel_win][name] == value, name)
					end
					assert(not vim.wo[panel_win].winfixbuf and not vim.wo[panel_win].winfixwidth)
					vim.cmd.write(vim.fn.fnameescape(vim.fn.tempname()))
					assert(vim.bo.bufhidden == "")
					vim.cmd.edit(vim.fn.fnameescape(readme))
					assert(vim.api.nvim_buf_get_name(0) == readme)
				end
				function panel_wins(filetype)
					return vim.tbl_filter(function(win)
						return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == filetype
					end, vim.api.nvim_list_wins())
				end
				function assert_panel_kept()
					assert(vim.v.errmsg == "", vim.v.errmsg)
					assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
				end
				function assert_shown_in_file_window(path)
					assert_panel_kept()
					assert(vim.api.nvim_get_current_win() == file_win)
					assert(vim.api.nvim_buf_get_name(0) == path, vim.api.nvim_buf_get_name(0))
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["a focused panel keeps its buffer when a merge starts in a vacated worktree"] = function(panel)
	child.lua(
		[[
		local worktree = add_worktree()
		vim.api.nvim_create_autocmd("BufEnter", {
			callback = function()
				require("neoplane.rooter").on_buf_enter()
			end,
		})
		open_file(readme)
		local kept = vim.api.nvim_get_current_buf()
		open_file(vim.fs.joinpath(worktree, "file.txt"))
		vim.v.oldfiles = { vim.fs.joinpath(worktree, "file.txt") }
		require("neoplane.config").bdelete = function(bufnr)
			for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
				vim.api.nvim_win_set_buf(win, kept)
			end
			vim.cmd.bdelete({ tostring(bufnr), bang = true })
		end
		open_panel(...)
		require("neoplane.git").vacate_worktree(worktree)
		require("neoplane.terms").start({
			key = "merge:feature",
			name = "merge:feature",
			display_name = "merge:feature",
			cmd = "cat",
			cmd_expanded = true,
			cwd = worktree,
			hidden = true,
		})
		assert(vim.wait(5000, function()
			return vim.iter(vim.api.nvim_list_bufs()):any(function(bufnr)
				return vim.bo[bufnr].filetype == "neoplane-terminal"
			end)
		end))
		vim.wait(50)
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert_panel_kept()
		assert(not pcall(vim.cmd.edit, vim.fn.fnameescape(readme)))
		assert(not pcall(vim.cmd.buffer, kept))
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
		assert(vim.api.nvim_win_get_buf(file_win) == kept)
		assert(vim.fs.relpath(worktree, vim.fn.getcwd()) == nil, vim.fn.getcwd())
		for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
			local name = vim.api.nvim_buf_get_name(bufnr)
			assert(not vim.startswith(name, worktree .. "/"), name)
		end
	]],
		{ panel }
	)
end

T["removing a worktree while a panel is focused leaves the panel as it was"] = function(panel)
	child.lua(
		[[
		local worktree = add_worktree()
		open_file(readme)
		open_panel(...)
		local removed
		require("neoplane.git").remove_worktree(worktree, function(path) removed = path end, true)
		assert(vim.wait(5000, function() return removed ~= nil end))
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert_panel_kept()
	]],
		{ panel }
	)
end

T["focusing the artifact from a panel opens it in a file window"] = function(panel)
	child.lua(
		[[
		local artifact = open_artifact()
		open_file(readme)
		vim.cmd.cd(vim.fn.fnameescape(main))
		open_panel(...)
		require("neoplane.terms").focus({ key = "artifact" })
		assert_shown_in_file_window(vim.api.nvim_buf_get_name(artifact))
	]],
		{ panel }
	)
end

T["focusing the artifact from a panel without a file window opens it in a new window"] = function(panel)
	local globals = { cursorline = false, number = true, relativenumber = true, signcolumn = "yes", wrap = true }
	child.lua("globals = ...; for name, value in pairs(globals) do vim.o[name] = value end", { globals })
	child.lua(
		[[
		local artifact = open_artifact()
		open_file(readme)
		vim.cmd.cd(vim.fn.fnameescape(main))
		local scratch = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(file_win, scratch)
		open_panel(...)
		local before = vim.api.nvim_tabpage_list_wins(0)
		require("neoplane.terms").focus({ key = "artifact" })
		assert_panel_kept()
		local current = vim.api.nvim_get_current_win()
		assert(not vim.tbl_contains(before, current))
		assert(vim.api.nvim_win_get_buf(current) == artifact)
		assert(not vim.wo[current].winfixbuf)
		assert(not vim.wo[current].winfixwidth)
		for name, value in pairs(globals) do
			assert(vim.wo[current][name] == value, name)
			assert(vim.wo[panel_win][name] ~= value, name)
		end
		assert(vim.api.nvim_win_get_buf(file_win) == scratch)
	]],
		{ panel }
	)
end

T["focusing the last created artifact from a panel opens it in a file window"] = function(panel)
	child.lua(
		[[
		open_file(readme)
		local panel = ...
		require("neoplane.config").agents = { { name = "pi" } }
		local target = vim.fs.joinpath(artifacts, "sample", "misc")
		local harness = require("neoplane.harness")
		local path = vim.fs.joinpath(target, "skill named", "task.md")
		local system = vim.system
		vim.system = function(command, opts, callback)
			if command[1] ~= "pi" then return system(command, opts, callback) end
			assert(command[#command] == "/skill:create-task-from-input sample/misc\nready\ntext", vim.inspect(command))
			assert(opts.cwd == main, opts.cwd)
			vim.fn.mkdir(vim.fs.dirname(path), "p")
			vim.fn.writefile({ "---", "status: ready", "---", "filed by skill" }, path)
			vim.schedule(function() callback({ code = 0 }) end)
		end
		if panel == "task" then
			vim.cmd.cd(vim.fn.fnameescape(main))
			require("neoplane.config").task_panel.keybindings.c = "create"
			vim.ui.select = function(_, opts, cb)
				assert(opts.prompt == "Select task status")
				cb("ready")
			end
			open_panel(panel)
			assert(vim.fn.maparg("c", "n", false, true).callback)()
			local input
			assert(vim.wait(5000, function()
				local current = vim.api.nvim_get_current_buf()
				if vim.bo[current].buftype == "acwrite" then input = current; return true end
			end))
			vim.api.nvim_buf_set_lines(input, 0, -1, false, { "text" })
			vim.api.nvim_buf_call(input, function() vim.cmd.write() end)
			assert(vim.wait(5000, function()
				local lines = vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
				return not vim.api.nvim_buf_is_valid(input) and table.concat(lines, "\n"):find("skill named", 1, true)
			end))
			vim.api.nvim_set_current_win(panel_win)
		else
			local finished
			harness.create_task("text", target, "ready", function(success) finished = success end)
			assert(vim.wait(5000, function() return finished ~= nil end) and finished)
			open_panel(panel)
		end
		vim.system = system
		harness.focus_last_created_artifact()
		assert_shown_in_file_window(path)
	]],
		{ panel }
	)
end

T["an open step that ends while a panel is focused opens its file in a file window"] = function(panel)
	child.lua(
		[[
		local worktree = add_worktree()
		open_file(vim.fs.joinpath(worktree, "file.txt"))
		open_panel(...)
		require("neoplane.terms.artifacts.commands").run({ name = "open", tag = "open", cwd = main })
		assert_shown_in_file_window(readme)
	]],
		{ panel }
	)
end

T["a repository cloned while a panel is focused opens in a file window"] = function(panel)
	child.lua(
		[[
		open_file(vim.fs.joinpath(add_worktree(), "file.txt"))
		vim.ui.input = function(_, callback) callback("sample") end
		open_panel(...)
		require("neoplane.git").clone_github()
		assert(vim.wait(1000, function() return vim.api.nvim_get_current_win() ~= panel_win end))
		assert_shown_in_file_window(readme)
	]],
		{ panel }
	)
end

T["the callback of a worktree created while a panel is focused can edit in a file window"] = function(panel)
	child.lua(
		[[
		open_file(readme)
		vim.cmd.cd(vim.fn.fnameescape(main))
		vim.ui.input = function(_, callback) callback("feature") end
		local edited
		require("neoplane.git").create_worktree_from_input(function(file, worktree_path)
			assert(worktree_path == vim.fs.joinpath(projects, "sample", "feature"))
			vim.cmd.edit(vim.fn.fnameescape(file))
			edited = file
		end)
		open_panel(...)
		vim.wait(5000, function() return edited ~= nil or vim.v.errmsg:find("E1513", 1, true) ~= nil end)
		assert_shown_in_file_window(vim.fs.joinpath(projects, "sample", "feature", "README.md"))
	]],
		{ panel }
	)
end

local function open_empty_split(panel)
	child.lua(
		[[
		open_file(readme)
		vim.cmd.cd(vim.fn.fnameescape(main))
		vim.ui.input = function(_, callback) callback("topic") end
		local called
		require("neoplane.git").create_worktree_from_input(function() called = true end)
		open_panel(...)
		vim.cmd.only()
		assert(vim.wait(5000, function() return called end))
		empty = vim.api.nvim_get_current_buf()
	]],
		{ panel }
	)
end

T["the callback of a worktree created with only a panel left runs in a new window"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		assert_panel_kept()
		assert(vim.api.nvim_get_current_win() ~= panel_win)
		assert(empty ~= panel_buf and vim.api.nvim_buf_get_name(empty) == "" and vim.bo[empty].buftype == "")
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(vim.api.nvim_buf_get_name(0) == readme and not vim.api.nvim_buf_is_valid(empty))
	]])
end

local naming = "a file named from the empty buffer beside a panel is kept when hidden"

local seen_namings = { { "write" }, { "saveas" }, { "file" } }
local unseen_namings = { { "noautocmd write" }, { "noautocmd file" }, { "doautocmd User" } }

T[naming] = MiniTest.new_set()
T[naming]["right after"] = MiniTest.new_set({ parametrize = vim.list_extend(seen_namings, unseen_namings) })
T[naming]["once idle after"] = MiniTest.new_set({ parametrize = unseen_namings })

local function open_nameable_split(panel)
	open_empty_split(panel)
	child.lua([[
		vim.api.nvim_create_autocmd("User", { callback = function(args) vim.cmd.write(args.match) end })
		vim.api.nvim_buf_set_lines(empty, 0, -1, false, { "typed" })
		vim.cmd.undo()
		named = vim.fs.joinpath(vim.uv.fs_realpath(root), "named")
		function assert_named_kept()
			assert(vim.api.nvim_buf_is_valid(empty), "wiped")
			assert(vim.api.nvim_buf_get_name(empty) == named, vim.api.nvim_buf_get_name(empty))
			assert(#vim.fn.undotree(empty).entries == 1, "undo history lost")
		end
	]])
end

T[naming]["right after"]["by"] = function(panel, command)
	open_nameable_split(panel)
	child.lua(
		[[
		vim.cmd(... .. " " .. named)
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert_named_kept()
	]],
		{ command }
	)
end

T[naming]["once idle after"]["by"] = function(panel, command)
	open_nameable_split(panel)
	child.lua(
		[[
		vim.o.eventignore = "OptionSet"
		vim.cmd(... .. " " .. named)
		vim.api.nvim_create_autocmd("SafeState", { once = true, callback = function() idle = true end })
	]],
		{ command }
	)
	assert(vim.wait(5000, function()
		return child.lua_get("idle == true")
	end))
	child.lua([[
		vim.cmd("noautocmd edit " .. readme)
		assert_named_kept()
	]])
end

T["a file named from the empty buffer beside a panel is kept when closed from the panel"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		vim.api.nvim_set_current_win(panel_win)
		vim.api.nvim_buf_call(empty, function() vim.cmd("noautocmd write " .. vim.fs.joinpath(root, "named")) end)
		vim.cmd.only()
		assert(vim.api.nvim_buf_is_valid(empty), "wiped")
	]])
end

T["the empty buffer beside a panel is wiped when writing it does not name it"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		vim.opt.cpoptions:remove("F")
		vim.cmd.write(vim.fs.joinpath(root, "copy"))
		assert(vim.api.nvim_buf_get_name(empty) == "")
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(not vim.api.nvim_buf_is_valid(empty))
	]])
end

T["naming the empty buffer beside a panel keeps a bufhidden set on it"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		vim.bo[empty].bufhidden = "hide"
		vim.cmd.write(vim.fs.joinpath(root, "named"))
		assert(vim.bo[empty].bufhidden == "hide", vim.bo[empty].bufhidden)
	]])
end

T["a file named from the empty buffer beside a panel is kept after the global bufhidden is set"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		vim.cmd.setglobal("bufhidden=hide")
		vim.cmd.setglobal("bufhidden=")
		vim.cmd.write(vim.fs.joinpath(root, "named"))
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(vim.api.nvim_buf_is_valid(empty), "wiped")
	]])
end

T["naming the empty buffer beside a panel without autocommands keeps a wipe set on it since"] = function(panel)
	open_empty_split(panel)
	child.lua([[
		vim.cmd("noautocmd write " .. vim.fs.joinpath(root, "named"))
		vim.bo.bufhidden = "wipe"
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(not vim.api.nvim_buf_is_valid(empty))
	]])
end

local filetype_wipe = "a wipe set by a filetype on the buffer beside a panel is kept"

T[filetype_wipe] = MiniTest.new_set({ parametrize = { { "write" }, { "saveas" } } })

T[filetype_wipe]["by"] = function(panel, command)
	open_empty_split(panel)
	child.lua(
		[[
		vim.cmd.filetype("on")
		vim.api.nvim_create_autocmd("FileType", { callback = function() vim.bo.bufhidden = "wipe" end })
		vim.cmd[...](vim.fs.joinpath(root, "named.lua"))
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(not vim.api.nvim_buf_is_valid(empty))
	]],
		{ command }
	)
end

local function type_filter()
	child.type_keys("/", "ma")
	child.lua([[
		popup, input = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
		assert(vim.api.nvim_win_get_config(popup).relative == "win")
	]])
end

T["an open step that ends while a panel filter is being typed opens its file in a file window"] = function(panel)
	child.lua(
		[[
		open_file(vim.fs.joinpath(add_worktree(), "file.txt"))
		open_filterable_panel(...)
	]],
		{ panel }
	)
	type_filter()
	child.lua([[require("neoplane.terms.artifacts.commands").run({ name = "open", tag = "open", cwd = main })]])
	child.lua([[
		assert_shown_in_file_window(readme)
		assert_filter_kept()
		vim.api.nvim_set_current_win(popup)
	]])
	child.type_keys("in")
	child.lua([[assert(vim.api.nvim_buf_get_lines(input, 0, -1, false)[1] == "main")]])
	child.type_keys("<Esc>")
	child.lua([[
		assert(not vim.api.nvim_win_is_valid(popup) and not vim.api.nvim_buf_is_valid(input))
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert_panel_kept()
		assert(#vim.api.nvim_list_wins() == 2)
	]])
end

T["a repository cloned while a filter is typed with only the panel left opens in a new window"] = function(panel)
	child.lua([[
		open_file(vim.fs.joinpath(add_worktree(), "file.txt"))
		vim.ui.input = function(_, callback) callback("sample") end
	]])
	child.lua("open_filterable_panel(...); vim.cmd.only()", { panel })
	type_filter()
	child.lua([[
		require("neoplane.git").clone_github()
		assert(vim.wait(1000, function() return vim.api.nvim_get_current_win() ~= popup end))
	]])
	child.lua([[
		assert_new_window_beside_panel(readme)
		assert_filter_kept()
		assert_popup_fits_panel()
		assert(#vim.api.nvim_list_wins() == 3)
	]])
end

T["the selected row of a panel filter stays above the popup"] = function(panel)
	child.lua([[
		require("neoplane.config").filter.keybindings["<C-p>"] = "previous"
		for _, name in ipairs({ "first", "second" }) do
			local folder = vim.fs.joinpath(artifacts, "sample", name)
			vim.fn.mkdir(folder, "p")
			vim.fn.writefile({ name }, vim.fs.joinpath(folder, "task.md"))
			require("neoplane.terms").start({
				key = name,
				name = name,
				display_name = name,
				cmd = "cat",
				cmd_expanded = true,
				cwd = main,
			})
		end
	]])
	child.lua(
		[[
		vim.cmd.stopinsert()
		local panel_utils = require("neoplane.helpers.panel")
		local highlight_filter = panel_utils.highlight_filter
		panel_utils.highlight_filter = function(state, namespace)
			rendered_query = state.filter
			return highlight_filter(state, namespace)
		end
		open_filterable_panel(...)
		vim.api.nvim_win_set_height(panel_win, 4)
	]],
		{ panel }
	)
	type_filter()
	child.lua([[assert(vim.wait(1000, function() return rendered_query == "ma" end), rendered_query)]])
	child.type_keys("<BS>", "<BS>")
	child.lua([[assert(vim.wait(1000, function() return rendered_query == "" end), rendered_query)]])
	child.type_keys("<C-p>")
	child.lua([[
		vim.cmd.redraw()
		local cursor = vim.api.nvim_win_get_cursor(panel_win)[1]
		local row = vim.fn.screenpos(panel_win, cursor, 1).row
		assert(cursor > 1, vim.inspect(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)))
		assert(row > 0 and row <= vim.api.nvim_win_get_position(popup)[1], row)
		assert_panel_kept()
	]])
end

T["a term started from a panel that takes focus back leaves it in normal mode"] = function(panel)
	child.lua("open_panel(...)", { panel })
	child.lua([[
		require("neoplane.terms").start({
			key = "named",
			name = "named",
			display_name = "named",
			cmd = "cat",
			cmd_expanded = true,
			cwd = main,
		})
		assert(vim.api.nvim_get_current_win() ~= panel_win)
		vim.api.nvim_set_current_win(panel_win)
	]])
	child.lua([[
		vim.wait(50)
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert(vim.api.nvim_get_mode().mode == "n", vim.api.nvim_get_mode().mode)
		assert_panel_kept()
	]])
end

T["a file opened from a panel filter splits beside its panel"] = function(panel)
	child.lua([[
		vim.cmd.new()
		vim.bo.buftype = "nofile"
		vim.cmd.wincmd("J")
		other_win = vim.api.nvim_get_current_win()
		vim.cmd.wincmd("k")
	]])
	child.lua("open_filterable_panel(...)", { panel })
	type_filter()
	child.lua([[
		close_other_windows()
		require("neoplane.helpers.file_windows").show(readme)
	]])
	child.lua([[
		assert_new_window_beside_panel(readme)
		assert_filter_kept()
	]])
end

T["toggling off a panel closes its filter popup"] = function(panel)
	child.lua("open_filterable_panel(...)", { panel })
	type_filter()
	child.lua("toggles[...]()", { panel })
	child.lua([[
		assert(vim.wait(500, function() return not vim.api.nvim_win_is_valid(popup) end))
		assert(not vim.api.nvim_buf_is_valid(input))
	]])
end

T["windows split from a panel show other buffers with the global options"] = function(panel)
	child.lua(
		[[
		open_file(readme)
		open_panel(...)
		for _, split in ipairs({ vim.cmd.vsplit, vim.cmd.new, vim.cmd.tabnew }) do
			vim.api.nvim_set_current_win(panel_win)
			split()
			vim.cmd.edit(vim.fn.fnameescape(vim.fn.tempname()))
			assert(not vim.wo.winfixbuf and not vim.wo.winfixwidth and vim.wo.wrap)
		end
		assert_panel_kept()
	]],
		{ panel }
	)
end

T["the last window can show other buffers once its panel is wiped"] = function(panel)
	child.lua(
		[[
		open_panel(...)
		vim.cmd.only()
		vim.cmd.bwipeout()
		assert(vim.api.nvim_get_current_win() == panel_win)
		vim.cmd.edit(vim.fn.fnameescape(readme))
		assert(vim.api.nvim_buf_get_name(0) == readme)
	]],
		{ panel }
	)
end

local globals = { cursorline = false, number = true, relativenumber = true, signcolumn = "yes", wrap = true }

local function set_globals()
	child.lua("globals = ...; for name, value in pairs(globals) do vim.o[name] = value end", { globals })
end

T["closing a panel after splitting its buffer removes it from every window"] = function(panel)
	child.lua(
		[[
		local name = ...
		for _, method in ipairs({ "toggle", "close" }) do
			require("neoplane.config")[name .. "_panel"].keybindings.q = "close"
			open_panel(name)
			vim.cmd.split()
			local split = vim.api.nvim_get_current_win()
			assert(split ~= panel_win and vim.api.nvim_win_get_buf(split) == panel_buf)
			if method == "toggle" then
				toggles[name]()
			else
				vim.api.nvim_feedkeys("q", "x", false)
			end
			assert(not vim.api.nvim_buf_is_valid(panel_buf))
			assert(#vim.fn.win_findbuf(panel_buf) == 0)
		end
	]],
		{ panel }
	)
end

T["toggling off a panel that is the last window leaves an ordinary window"] = function(panel)
	set_globals()
	child.lua(
		[[
		local name = ...
		open_file(readme)
		open_panel(name)
		vim.cmd.only()
		toggles[name]()
		assert(#vim.api.nvim_list_wins() == 1 and vim.api.nvim_get_current_win() == panel_win)
		assert_panel_window_blanked()
	]],
		{ panel }
	)
end

T["the close operation of a panel that is the last window leaves an ordinary window"] = function(panel)
	set_globals()
	child.lua(
		[[
		local name = ...
		require("neoplane.config")[name .. "_panel"].keybindings.q = "close"
		open_panel(name)
		vim.cmd.only()
		vim.api.nvim_feedkeys("q", "x", false)
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert_panel_window_blanked()
	]],
		{ panel }
	)
end

T["toggling off a panel beside only floating windows leaves an ordinary window"] = function(panel)
	set_globals()
	child.lua(
		[[
		local name = ...
		open_panel(name)
		vim.cmd.only()
		local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
			relative = "editor", row = 1, col = 1, width = 5, height = 2,
		})
		toggles[name]()
		assert(vim.api.nvim_get_current_win() == float and #vim.api.nvim_list_wins() == 2)
		vim.api.nvim_set_current_win(panel_win)
		assert_panel_window_blanked()
	]],
		{ panel }
	)
end

T["toggling a panel again after closing it as the last window opens one panel"] = function(panel)
	child.lua(
		[[
		local name = ...
		open_panel(name)
		vim.cmd.only()
		toggles[name]()
		open_panel(name)
		local filetype = vim.bo.filetype
		assert(#vim.api.nvim_list_wins() == 2 and #panel_wins(filetype) == 1)
		if name == "auto" then
			assert(vim.api.nvim_buf_get_lines(panel_buf, 0, 1, false)[1] == "auto mode: off")
			vim.ui.select = function(_, _, callback) callback("scope") end
			require("neoplane.terms.artifacts.auto").auto_trigger_next()
			assert(vim.wait(1000, function()
				return vim.api.nvim_buf_get_lines(panel_buf, 0, 1, false)[1] == "auto mode: scope"
			end))
		end
		toggles[name]()
		assert(#vim.api.nvim_list_wins() == 1 and #panel_wins(filetype) == 0)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]],
		{ panel }
	)
end

T["toggling off a panel that is the last window of one of several tabpages closes the tabpage"] = function(panel)
	child.lua(
		[[
		local name = ...
		open_file(readme)
		vim.cmd.tabnew()
		open_panel(name)
		vim.cmd.only()
		toggles[name]()
		assert(#vim.api.nvim_list_tabpages() == 1 and #vim.api.nvim_list_wins() == 1)
		assert(not vim.api.nvim_buf_is_valid(panel_buf))
		assert(vim.api.nvim_buf_get_name(0) == readme)
	]],
		{ panel }
	)
end

T["panels open beside each other, close and reopen"] = function(panel)
	child.lua(
		[[
		open_file(readme)
		local name = ...
		open_panel(name)
		for other, toggle in pairs(toggles) do
			if other ~= name then
				toggle()
				assert(vim.api.nvim_get_current_win() ~= panel_win and vim.wo.winfixbuf)
				toggle()
			end
		end
		assert_panel_kept()
		toggles[name]()
		assert(not vim.api.nvim_win_is_valid(panel_win) and not vim.api.nvim_buf_is_valid(panel_buf))
		open_panel(name)
		assert(vim.wo.winfixbuf and #vim.api.nvim_tabpage_list_wins(0) == 2)
	]],
		{ panel }
	)
end

return T
