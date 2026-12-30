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
					git_status_icons = { staged = "+", untracked = "?" },
				})
				function git_run(...)
					local output = vim.fn.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", ... })
					assert(vim.v.shell_error == 0, output)
				end
				function panel_lines()
					return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(panel_win), 0, -1, false)
				end
				function open_repo_panel()
					local dir = vim.fs.joinpath(root, "repo")
					git_run("init", "-q", dir)
					vim.fn.writefile({}, vim.fs.joinpath(dir, "untracked.txt"))
					local time, elapsed = os.time, 0
					os.time = function(...)
						return time(...) + elapsed
					end
					package.loaded["neoplane.terms.format_item"] = {
						format_item = function() return function(item) return item.label end end,
					}
					local items = { { key = "a", instance_count = 1, label = "in repo", cwd = dir, term = {} } }
					local panel = { dir = dir, renders = 0 }
					function panel.expire()
						elapsed = 31
					end
					require("neoplane.terms.term_panel").open({
						filter = function()
							panel.renders = panel.renders + 1
							return items
						end,
					}, function(callback)
						panel.emit = callback
						return function() end
					end)
					panel_win = vim.api.nvim_get_current_win()
					assert(vim.wait(5000, function() return vim.endswith(panel_lines()[1], "?") end), vim.inspect(panel_lines()))
					return panel
				end
				function assert_status_cleared(invalidate)
					local panel = open_repo_panel()
					local dir = panel.dir
					invalidate(dir)
					panel.expire()
					panel.renders = 0
					panel.emit({ type = "status" })
					assert(vim.wait(1000, function() return panel_lines()[1] == "󰉋 " .. dir end), vim.inspect(panel_lines()))
					vim.wait(100)
					assert(panel.renders == 2, panel.renders)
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

T["the term panel clears the git status of a directory that stops being a repository"] = function()
	child.lua([[
		assert_status_cleared(function(dir)
			vim.fn.delete(vim.fs.joinpath(dir, ".git"), "rf")
		end)
	]])
end

T["the term panel clears the git status of a removed directory"] = function()
	child.lua([[
		assert_status_cleared(function(dir)
			vim.fn.delete(dir, "rf")
		end)
	]])
end

T["the term panel keeps the git status of a directory while rechecking it"] = function()
	child.lua([[
		local panel = open_repo_panel()
		local system, release = vim.system, nil
		vim.system = function(command, opts, callback)
			if command[2] ~= "status" then
				return system(command, opts, callback)
			end
			release = function()
				system(command, opts, callback)
			end
		end
		panel.expire()
		panel.emit({ type = "status" })
		assert(vim.wait(5000, function() return release ~= nil end), "no recheck")
		panel.renders = 0
		panel.emit({ type = "status" })
		assert(vim.wait(1000, function() return panel.renders == 1 end), panel.renders)
		assert(vim.endswith(panel_lines()[1], " ?"), vim.inspect(panel_lines()))
		git_run("-C", panel.dir, "add", "untracked.txt")
		release()
		assert(vim.wait(5000, function() return vim.endswith(panel_lines()[1], " +") end), vim.inspect(panel_lines()))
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

T["a forked step shows git status as soon as its worktree is ready"] = function()
	child.lua([[
		local main = vim.fs.joinpath(projects, "sample", "main")
		local source = vim.fs.joinpath(root, "artifacts", "sample", "scope", "feature", "task.md")
		vim.fn.mkdir(main, "p")
		vim.fn.mkdir(vim.fs.dirname(source), "p")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, source)
		local commands = require("neoplane.terms.artifacts.commands")
		local definitions = commands.for_file({
			cwd = main, file = source, executables = false,
			steps = { { name = "work", source = "task.md", fork = "fork", command = "echo done" } },
		})
		assert(#definitions == 1, vim.inspect(definitions))
		local definition = definitions[1]
		local ready, release
		require("neoplane.config").middlewares = { "held" }
		package.loaded["neoplane.middlewares.held"] = function(item, continue)
			release = function() continue(item) end
		end
		package.loaded["neoplane.git"] = {
			ensure_project = function(_, callback) callback(main) end,
			ensure_worktree = function(_, callback)
				if ready then callback(true) else ready = callback end
			end,
		}
		local terms = require("neoplane.terms")
		terms.raise_panel()
		panel_win = vim.api.nvim_get_current_win()
		commands.run(definition)
		assert(ready ~= nil)
		vim.wait(100)
		local before = panel_lines()
		assert(#before == 2 and vim.endswith(before[2], "(preparing)"), vim.inspect(before))
		assert(not vim.endswith(before[1], "?"), vim.inspect(before))
		git_run("init", "-q", definition.cwd)
		vim.fn.writefile({}, vim.fs.joinpath(definition.cwd, "untracked.txt"))
		ready(true)
		local function shows(status)
			return vim.wait(2000, function()
				local lines = panel_lines()
				return vim.endswith(lines[1], "?") and lines[2] ~= nil and vim.endswith(lines[2], "(" .. status .. ")")
			end)
		end
		assert(shows("preparing"), vim.inspect(panel_lines()))
		release()
		assert(shows("success"), vim.inspect(panel_lines()))
	]])
end

return T
