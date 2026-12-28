local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart()
			child.lua([[
				local repo = vim.fn.getcwd()
				vim.o.runtimepath = table.concat({ repo, vim.env.VIMRUNTIME }, ",")
				vim.o.columns, vim.o.lines = 200, 40
				root = vim.fn.tempname()
				vim.fn.mkdir(root, "p")
				root = vim.uv.fs_realpath(root)
				home = root .. "/home"
				vim.fn.mkdir(home, "p")
				vim.env.HOME = home
				vim.env.GIT_AUTHOR_NAME, vim.env.GIT_AUTHOR_EMAIL = "test", "test@example.com"
				vim.env.GIT_COMMITTER_NAME, vim.env.GIT_COMMITTER_EMAIL = "test", "test@example.com"

				function git(...)
					local output = vim.fn.system({ "git", ... })
					assert(vim.v.shell_error == 0, output)
				end
				function write(path)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					assert(vim.fn.writefile({ "first", "second" }, path) == 0)
					return path
				end

				templates = "{path}|{line}|{position}"
				main = home .. "/projects/project/main"
				feature = home .. "/projects/project/feature"
				other = home .. "/projects/other/main"
				git("init", "-b", "main", main)
				git("-C", main, "commit", "--allow-empty", "-m", "init")
				git("-C", main, "worktree", "add", "-b", "feature", feature)
				git("init", "-b", "main", other)
				subdirectory = main .. "/sub/deeper"
				vim.fn.mkdir(subdirectory, "p")

				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				require("neoplane").setup({
					dirs = { projects = home .. "/projects", artifacts = home .. "/artifacts" },
					rooter_patterns = { ".git" },
					agents = {},
					commands = {},
					steps = {},
					task_commands = {},
					default_branches = { "main", "master" },
					templates = {},
					middlewares = {},
				})
				terms = require("neoplane.terms")
				host = require("neoplane.terms.host")
				any = require("neoplane.terms.get_query_fn").any

				function open(path)
					vim.cmd.edit(vim.fn.fnameescape(path))
					vim.api.nvim_win_set_cursor(0, { math.min(2, vim.api.nvim_buf_line_count(0)), 2 })
				end
				function open_source(path)
					open(write(path))
				end
				function hidden_target(cwd)
					local item = terms.input({ prompt = "Target", cwd = cwd, on_submit = function() end })
					item.term:toggle()
					return item
				end
				function received()
					local view = assert(host.current(), "The target is not shown")
					return table.concat(vim.api.nvim_buf_get_lines(view.bufnr, 0, -1, false), "\n")
				end
				function send(cwd, template)
					local item = hidden_target(cwd)
					terms.put({ instance_count = item.instance_count }, template or "{path}")
					local result = received()
					item.term:kill()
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

T["sends checkout-root-relative locations to an agent target in a subdirectory of the same checkout"] = function()
	child.lua([[
		open_source(main .. "/lua/pkg/file.lua")
		vim.cmd.cd(main .. "/lua")
		result = send(subdirectory, templates)
	]])

	assert.same(
		"@lua/pkg/file.lua |@lua/pkg/file.lua:L2 |@lua/pkg/file.lua:L2C:3 ",
		child.lua_get("result")
	)
end

T["sends checkout-root-relative locations to a terminal in a subdirectory of the same checkout"] = function()
	child.lua([[
		open_source(main .. "/lua/pkg/file.lua")
		vim.cmd.cd(main .. "/lua")
		local source = vim.api.nvim_get_current_win()
		local out = root .. "/sink"
		terms.start({
			key = "sink",
			cwd = subdirectory,
			cmd = { "sh", "-c", 'stty raw -echo; : > "$0.ready"; exec cat > "$0"', out },
		})
		assert(vim.wait(5000, function()
			return vim.uv.fs_stat(out .. ".ready") ~= nil
		end, 10), "The terminal did not start")
		vim.api.nvim_set_current_win(source)
		terms.put({ key = "sink", cwd = subdirectory }, templates)
		assert(vim.wait(5000, function()
			local stat = vim.uv.fs_stat(out)
			if not stat or stat.size == 0 then
				return false
			end
			result = table.concat(vim.fn.readfile(out, "b"), "\n")
			return result:find("\27[201~", 1, true) ~= nil
		end, 10), "Nothing was received")
	]])

	assert.same(
		"\27[200~lua/pkg/file.lua|lua/pkg/file.lua:2|lua/pkg/file.lua:2:3\27[201~",
		child.lua_get("result")
	)
end

T["keeps the source when selecting the target changes the current buffer"] = function()
	child.lua([[
		open_source(main .. "/lua/pkg/file.lua")
		local elsewhere = write(other .. "/elsewhere.lua")
		hidden_target(main)
		vim.ui.select = function(items, _, pick)
			vim.cmd.edit(elsewhere)
			pick(items[1])
		end
		terms.put({ key = "input", cwd = any, prompt = "Target" }, templates)
		result = received()
	]])

	assert.same(
		"@lua/pkg/file.lua |@lua/pkg/file.lua:L2 |@lua/pkg/file.lua:L2C:3 ",
		child.lua_get("result")
	)
end

---A picker choosing the first target from a window that has no file and no saved context.
local function pick_from_a_window_without_context()
	child.lua([[
		vim.ui.select = function(items, _, pick)
			vim.cmd.new()
			vim.bo.buftype = "nofile"
			vim.cmd.lcd(other)
			pick(items[1])
		end
	]])
end

T["sends the captured source when selecting the target leaves no file context"] = function()
	child.lua([[
		open_source(main .. "/lua/pkg/file.lua")
		hidden_target(main)
	]])
	pick_from_a_window_without_context()
	child.type_keys("V")
	child.lua([[
		terms.put({ key = "input", cwd = any, prompt = "Target" }, "{position}|{filename}|{selection_contents}")
		result = received()
	]])

	assert.same("@lua/pkg/file.lua:L2C:3 |file.lua|second\n", child.lua_get("result"))
end

T["sends nothing to the artifact term when selecting it leaves no file context"] = function()
	child.lua([[
		local artifact = write(home .. "/artifacts/other/index.md")
		open(artifact)
		open_source(main .. "/lua/pkg/file.lua")
	]])
	pick_from_a_window_without_context()
	child.lua([[
		terms.put({ key = "artifact", cwd = any, prompt = "Target" }, "{position}")
		result = vim.api.nvim_buf_get_lines(vim.fn.bufnr(home .. "/artifacts/other/index.md"), 0, -1, false)
	]])

	assert.same({ "first", "second" }, child.lua_get("result"))
end

T["sends the absolute source when the target is in another repository"] = function()
	child.lua([[
		open_source(other .. "/lua/file.lua")
		vim.cmd.cd(other)
		result = send(main, templates)
	]])

	local path = "~/projects/other/main/lua/file.lua"
	assert.same(string.format("@%s |@%s:L2 |@%s:L2C:3 ", path, path, path), child.lua_get("result"))
end

T["sends the absolute source between separate worktrees of one project"] = function()
	child.lua([[
		open_source(feature .. "/file.lua")
		vim.cmd.cd(feature)
		result = { send(main) }
		open_source(main .. "/file.lua")
		vim.cmd.cd(main)
		table.insert(result, send(feature))
	]])

	assert.same(
		{ "@~/projects/project/feature/file.lua ", "@~/projects/project/main/file.lua " },
		child.lua_get("result")
	)
end

T["sends the absolute source when a checkout cannot be identified"] = function()
	child.lua([[
		local plain = home .. "/plain"
		vim.fn.mkdir(plain, "p")
		open_source(home .. "/notes/file.txt")
		vim.cmd.cd(home .. "/notes")
		result = { send(main), send(home .. "/notes") }
		open_source(main .. "/file.lua")
		vim.cmd.cd(main)
		table.insert(result, send(plain))
		table.insert(result, send(home .. "/missing"))
	]])

	assert.same({
		"@~/notes/file.txt ",
		"@~/notes/file.txt ",
		"@~/projects/project/main/file.lua ",
		"@~/projects/project/main/file.lua ",
	}, child.lua_get("result"))
end

T["does not take a bare worktree container for a checkout"] = function()
	child.lua([[
		local container = home .. "/projects/bare"
		git("init", "--bare", "-b", "main", container .. "/.git")
		open_source(container .. "/notes.txt")
		vim.cmd.cd(container)
		result = send(container)
	]])

	assert.same("@~/projects/bare/notes.txt ", child.lua_get("result"))
end

T["abbreviates only sources below HOME"] = function()
	child.lua([[
		open_source(root .. "/outside/file.lua")
		result = { send(main) }
		open_source(root .. "/home-sibling/file.lua")
		table.insert(result, send(main))
	]])

	local base = child.lua_get("root")
	assert.same(
		{ "@" .. base .. "/outside/file.lua ", "@" .. base .. "/home-sibling/file.lua " },
		child.lua_get("result")
	)
end

T["identifies a checkout through symlink aliases"] = function()
	child.lua([[
		local alias = root .. "/alias"
		assert(vim.uv.fs_symlink(main, alias))
		open_source(main .. "/lua/file.lua")
		vim.cmd.cd(main .. "/lua")
		result = { send(alias .. "/sub") }
		open(alias .. "/lua/file.lua")
		table.insert(result, send(main))
	]])

	assert.same({ "@lua/file.lua ", "@lua/file.lua " }, child.lua_get("result"))
end

T["sends a new file in a directory not yet created relative to its checkout"] = function()
	child.lua([[
		vim.cmd.cd(subdirectory)
		open(main .. "/new/directory/file.lua")
		result = send(main)
	]])

	assert.same("@new/directory/file.lua ", child.lua_get("result"))
end

T["quotes relative and absolute paths that need it"] = function()
	child.lua([[
		open_source(main .. "/with space/file.lua")
		vim.cmd.cd(main .. "/with space")
		result = { send(main), send(other) }
	]])

	assert.same(
		{ '@"with space/file.lua" ', '@"~/projects/project/main/with space/file.lua" ' },
		child.lua_get("result")
	)
end

T["sends a file name holding an environment variable as it is"] = function()
	child.lua([[
		vim.env.USER = "someone"
		open_source(home .. "/routes/$USER.lua")
		result = send(main)
	]])

	assert.same('@"~/routes/$USER.lua" ', child.lua_get("result"))
end

T["sends a linked artifact from where it is and leaves the other placeholders as they were"] = function()
	child.lua([[
		git("init", "-b", "main", home .. "/artifacts")
		local artifact = write(home .. "/artifacts/project/misc/feature/task.md")
		git("-C", feature, "config", "--add", "branch.feature.neoterm-artifact-source", artifact)
		open(artifact)
		vim.cmd.cd(main)
		result = send(feature, "{path}|{directory}|{filename}")
	]])

	assert.same(
		"@~/artifacts/project/misc/feature/task.md |~/artifacts/project/misc/feature|task.md",
		child.lua_get("result")
	)
end

T["leaves other placeholders and put functions relative to the working directory"] = function()
	child.lua([[
		open_source(main .. "/lua/pkg/file.lua")
		vim.cmd.cd(main .. "/lua")
		result = {
			send(main, "{path}|{directory}"),
			send(main, function(ctx)
				return ctx.path
			end),
		}
	]])

	assert.same({ "@lua/pkg/file.lua |pkg", "pkg/file.lua" }, child.lua_get("result"))
end

return T
