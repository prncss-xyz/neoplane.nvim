local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				root = vim.fn.tempname()
				projects = vim.fs.joinpath(root, "projects")
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = vim.fs.joinpath(root, "artifacts") },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					open_files_do_not_replace_types = {},
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					on_status = function() end,
					term_panel = { width = 40, keybindings = {} },
					git_status_icons = { untracked = "?" },
				})
				function git_run(...)
					local output = vim.fn.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", ... })
					assert(vim.v.shell_error == 0, output)
				end
				function panel_lines()
					return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(panel_win), 0, -1, false)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["the term panel renders every row when a listed terminal's directory was removed"] = function()
	child.lua([[
		local present = vim.fs.joinpath(root, "present")
		local removed = vim.fs.joinpath(root, "removed")
		git_run("init", "-q", present)
		vim.fn.writefile({}, vim.fs.joinpath(present, "untracked.txt"))
		vim.fn.mkdir(removed, "p")
		vim.fn.delete(removed, "rf")
		local items = {
			{ key = "a", instance_count = 1, label = "in present", cwd = present, term = {} },
			{ key = "b", instance_count = 2, label = "in removed", cwd = removed, term = {} },
		}
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.label end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.open({ filter = function() return items end }, function() return function() end end)
		panel_win = vim.api.nvim_get_current_win()
		assert(vim.wait(5000, function() return vim.endswith(panel_lines()[1], "?") end), vim.inspect(panel_lines()))
		local lines = panel_lines()
		assert(#lines == 4, vim.inspect(lines))
		assert(vim.startswith(lines[1], "󰉋 " .. present .. " "), lines[1])
		assert(lines[2] == "in present", lines[2])
		assert(lines[3] == "󰉋 " .. removed, lines[3])
		assert(lines[4] == "in removed", lines[4])
	]])
end

T["the term panel tolerates a directory removed before its git status runs"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(root, "repo")
		git_run("init", "-q", dir)
		local system = vim.system
		local spawned = {}
		vim.system = function(command, opts, callback)
			table.insert(spawned, command[2])
			if command[2] ~= "rev-parse" then
				return system(command, opts, callback)
			end
			vim.schedule(function()
				vim.fn.delete(dir, "rf")
				callback({ code = 0, stdout = dir .. "\n" })
			end)
		end
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.label end end,
		}
		local items = { { key = "a", instance_count = 1, label = "in repo", cwd = dir, term = {} } }
		vim.v.errmsg = ""
		require("neoplane.terms.term_panel").open({ filter = function() return items end }, function() return function() end end)
		panel_win = vim.api.nvim_get_current_win()
		assert(vim.wait(1000, function() return vim.tbl_contains(spawned, "status") end), vim.inspect(spawned))
		vim.wait(100)
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(vim.deep_equal(panel_lines(), { "󰉋 " .. dir, "in repo" }), vim.inspect(panel_lines()))
	]])
end

T["the term panel raises a git status spawn failure while the directory exists"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(root, "repo")
		git_run("init", "-q", dir)
		local spawned = {}
		vim.system = function(command, _, callback)
			table.insert(spawned, command[2])
			if command[2] ~= "rev-parse" then
				error("spawn failed")
			end
			vim.schedule(function()
				callback({ code = 0, stdout = dir .. "\n" })
			end)
		end
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.label end end,
		}
		local items = { { key = "a", instance_count = 1, label = "in repo", cwd = dir, term = {} } }
		vim.v.errmsg = ""
		require("neoplane.terms.term_panel").open({ filter = function() return items end }, function() return function() end end)
		assert(vim.wait(1000, function() return vim.tbl_contains(spawned, "status") end), vim.inspect(spawned))
		vim.wait(100)
	]])
	assert(child.lua_get("vim.v.errmsg"):find("spawn failed", 1, true) ~= nil, child.lua_get("vim.v.errmsg"))
end

local artifact_fixture = [[
		local main = vim.fs.joinpath(projects, "sample", "main")
		git_run("init", "-q", "-b", "main", main)
		vim.fn.writefile({ "main" }, vim.fs.joinpath(main, "README.md"))
		local folder = vim.fs.joinpath(root, "artifacts", "sample", "task")
		vim.fn.mkdir(folder, "p")
		local task = vim.fs.joinpath(folder, "task.md")
		vim.fn.writefile({ "task" }, task)
		require("neoplane.terms.artifacts.paths").link(main, folder, task)
		local artifact = vim.fn.bufadd(task)
		vim.fn.bufload(artifact)
		vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(main, "README.md")))
		local file_win = vim.api.nvim_get_current_win()
		vim.cmd.cd(vim.fn.fnameescape(main))
		terms = require("neoplane.terms")
		terms.toggle_panel({ cwd = require("neoplane.terms.get_query_fn").any })
		panel_win = vim.api.nvim_get_current_win()
		local panel_buf = vim.api.nvim_get_current_buf()
]]

T["focusing the artifact from the term panel opens it in a file window"] = function()
	child.lua(artifact_fixture .. [[
		vim.v.errmsg = ""
		terms.focus({ key = "artifact" })
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(vim.api.nvim_win_get_buf(file_win) == artifact)
		assert(vim.api.nvim_get_current_win() == file_win)
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
	]])
end

T["focusing the artifact from the term panel without a file window opens it in a new window"] = function()
	local globals = { cursorline = false, number = true, relativenumber = true, signcolumn = "yes", wrap = true }
	child.lua("globals = ...; for name, value in pairs(globals) do vim.o[name] = value end", { globals })
	child.lua(artifact_fixture .. [[
		local scratch = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(file_win, scratch)
		vim.api.nvim_set_current_win(panel_win)
		local before = vim.api.nvim_tabpage_list_wins(0)
		vim.v.errmsg = ""
		terms.focus({ key = "artifact" })
		assert(vim.v.errmsg == "", vim.v.errmsg)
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
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
	]])
end

T["a focused term panel keeps its buffer when a merge starts in a vacated worktree"] = function()
	child.lua([[
		local main = vim.fs.joinpath(projects, "sample", "main")
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		git_run("init", "-q", "-b", "main", main)
		vim.fn.writefile({ "main" }, vim.fs.joinpath(main, "README.md"))
		git_run("-C", main, "add", ".")
		git_run("-C", main, "commit", "-q", "-m", "initial")
		git_run("-C", main, "worktree", "add", "-q", "-b", "feature", worktree)
		vim.fn.writefile({ "feature" }, vim.fs.joinpath(worktree, "file.txt"))
		vim.api.nvim_create_autocmd("BufEnter", {
			callback = function()
				require("neoplane.rooter").on_buf_enter()
			end,
		})
		vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(main, "README.md")))
		local kept = vim.api.nvim_get_current_buf()
		vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(worktree, "file.txt")))
		vim.v.oldfiles = { vim.fs.joinpath(worktree, "file.txt") }
		local file_win = vim.api.nvim_get_current_win()
		require("neoplane.config").bdelete = function(bufnr)
			for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
				vim.api.nvim_win_set_buf(win, kept)
			end
			vim.cmd.bdelete({ tostring(bufnr), bang = true })
		end
		local terms = require("neoplane.terms")
		terms.toggle_panel({ cwd = require("neoplane.terms.get_query_fn").any })
		panel_win = vim.api.nvim_get_current_win()
		local panel_buf = vim.api.nvim_get_current_buf()
		require("neoplane.git").vacate_worktree(worktree)
		terms.start({
			key = "merge:feature",
			name = "merge:feature",
			display_name = "merge:feature",
			cmd = "cat",
			cmd_expanded = true,
			cwd = worktree,
			hidden = true,
		})
		assert(vim.wait(5000, function()
			return vim.iter(panel_lines()):any(function(line) return line:find("merge:feature", 1, true) ~= nil end)
		end), vim.inspect(panel_lines()))
		vim.wait(50)
		assert(not pcall(vim.cmd.edit, vim.fn.fnameescape(vim.fs.joinpath(main, "README.md"))))
		assert(vim.api.nvim_get_current_win() == panel_win)
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
		assert(vim.api.nvim_win_get_buf(file_win) == kept)
		assert(vim.fs.relpath(worktree, vim.fn.getcwd()) == nil, vim.fn.getcwd())
		for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
			local name = vim.api.nvim_buf_get_name(bufnr)
			assert(not vim.startswith(name, worktree .. "/"), name)
		end
	]])
end

return T
