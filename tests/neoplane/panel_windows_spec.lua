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
					on_status = function() end,
					create = function(path) vim.cmd.edit(vim.fn.fnameescape(path)) end,
					term_panel = { width = 40, keybindings = {} },
					task_panel = { width = 40, keybindings = {} },
					auto_panel = { width = 40, keybindings = {} },
					git_status_icons = { untracked = "?" },
					llm_query = "echo named",
					tasks = {
						create_task_name = "{input}",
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
		local target = vim.fs.joinpath(artifacts, "sample", "misc")
		local harness = require("neoplane.harness")
		harness.create_artifact("text", "task.md", main, target)
		local path = vim.fs.joinpath(target, "named", "task.md")
		assert(vim.wait(5000, function() return vim.uv.fs_stat(path) ~= nil end))
		open_panel(...)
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

T["the callback of a worktree created with only a panel left runs in a new window"] = function(panel)
	child.lua(
		[[
		open_file(readme)
		vim.cmd.cd(vim.fn.fnameescape(main))
		vim.ui.input = function(_, callback) callback("feature") end
		local called
		require("neoplane.git").create_worktree_from_input(function() called = true end)
		open_panel(...)
		vim.cmd.only()
		assert(vim.wait(5000, function() return called end))
		assert_panel_kept()
		local empty = vim.api.nvim_get_current_buf()
		assert(vim.api.nvim_get_current_win() ~= panel_win)
		assert(empty ~= panel_buf and vim.api.nvim_buf_get_name(empty) == "" and vim.bo[empty].buftype == "")
		vim.cmd.buffer(vim.fn.bufadd(readme))
		assert(vim.api.nvim_buf_get_name(0) == readme and not vim.api.nvim_buf_is_valid(empty))
	]],
		{ panel }
	)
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
