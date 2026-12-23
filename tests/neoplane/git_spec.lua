local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				local root = vim.fn.tempname()
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				vim.fn.mkdir(vim.fs.joinpath(artifacts, "sample"), "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main", "master" },
				}
				calls, upstream = {}, nil
				notifications, prompts, answer = {}, {}, nil
				vim.ui.input = function(opts, callback)
					table.insert(prompts, opts.prompt)
					callback(answer)
				end
				vim.notify = function(message) table.insert(notifications, message) end
				local system = vim.system
				vim.system = function(command, opts, callback)
					if command[1] ~= "gh" and command[1] ~= "git" then
						return system(command, opts, callback)
					end
					table.insert(calls, table.concat(command, " "))
					local code, stdout, stderr = 0, "", ""
					if command[1] == "gh" and command[3] == "view" then
						code, stdout = upstream and 0 or 1, upstream or ""
						stderr = upstream and "" or "error connecting to api.github.com\n"
					elseif command[1] == "gh" and command[3] == "clone" then
						vim.fn.mkdir(command[5], "p")
					end
					callback({ code = code, stdout = stdout, stderr = stderr })
				end
				git = require("neoplane.git")
				function ensure(project)
					local done, result = false, nil
					git.ensure_project(project, function(checkout)
						done, result = true, checkout
					end)
					assert(vim.wait(1000, function() return done end))
					return result
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["an existing default checkout is used without calling gh"] = function()
	child.lua([[
		local checkout = vim.fs.joinpath(projects, "sample", "master")
		vim.fn.mkdir(checkout, "p")
		assert(ensure("sample") == checkout)
		assert(#calls == 0)
	]])
end

T["an existing upstream is cloned into its default branch directory"] = function()
	child.lua([[
		upstream = "develop\n"
		vim.fn.writefile({ "---", "remote: someone/sample-repo", "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
		local checkout = vim.fs.joinpath(projects, "sample", "develop")
		assert(ensure("sample") == checkout)
		assert(vim.deep_equal(calls, {
			"gh repo view someone/sample-repo --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo clone someone/sample-repo " .. checkout,
		}), vim.inspect(calls))
		assert(#prompts == 0, vim.inspect(prompts))
	]])
end

T["a failed lookup, once confirmed, creates, clones and gives an initial commit"] = function()
	child.lua([[
		answer = "y"
		local checkout = vim.fs.joinpath(projects, "sample", "main")
		assert(ensure("sample") == checkout)
		assert(vim.deep_equal(calls, {
			"gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo create sample --public",
			"gh repo clone sample " .. checkout,
			"git -C " .. checkout .. " symbolic-ref HEAD refs/heads/main",
			"git -C " .. checkout .. " commit --allow-empty -m chore: initial commit",
			"git -C " .. checkout .. " push -u origin main",
		}), vim.inspect(calls))
		assert(vim.deep_equal(prompts, { "Create sample as a public GitHub repository? [y/N]: " }), vim.inspect(prompts))
		assert(vim.deep_equal(notifications, {
			"Failed to look up repo sample: error connecting to api.github.com",
		}), vim.inspect(notifications))
	]])
end

T["a failed lookup, once declined, creates nothing"] = function()
	child.lua([[
		answer = "n"
		assert(ensure("sample") == nil)
		local done, ok = false, nil
		git.ensure_worktree(vim.fs.joinpath(projects, "sample", "feature"), function(result) done, ok = true, result end)
		assert(vim.wait(1000, function() return done end))
		assert(ok == false)
		local view = "gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name"
		assert(vim.deep_equal(calls, { view, view }), vim.inspect(calls))
		assert(#prompts == 2, vim.inspect(prompts))
		assert(not vim.uv.fs_stat(vim.fs.joinpath(projects, "sample")))
	]])
end

T["ensure_worktree creates the project before adding the worktree"] = function()
	child.lua([[
		upstream = "main"
		local dir = vim.fs.joinpath(projects, "sample", "feature")
		local done, ok = false, nil
		git.ensure_worktree(dir, function(result) done, ok = true, result end)
		assert(vim.wait(1000, function() return done end))
		local main = vim.fs.joinpath(projects, "sample", "main")
		assert(calls[2] == "gh repo clone sample " .. main, vim.inspect(calls))
		assert(vim.tbl_contains(calls, "git -C " .. main .. " worktree add " .. dir .. " feature"), vim.inspect(calls))
		assert(ok == true)
	]])
end

T["a command that cannot start is reported as a failure"] = function()
	child.lua([[
		local system = vim.system
		vim.system = function(command, ...)
			assert(command[1] ~= "gh", "ENOENT: no such file or directory (cmd): 'gh'")
			return system(command, ...)
		end
		vim.fn.writefile({ "---", "remote: someone/sample", "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
		answer = "y"
		assert(ensure("sample") == nil)
		assert(#notifications == 2, vim.inspect(notifications))
		assert(notifications[1]:find("look up.*ENOENT.*'gh'"), notifications[1])
		assert(notifications[2]:find("create.*ENOENT.*'gh'"), notifications[2])
	]])
end

T["removal confirmation follows cancellation, unique commits and dirty state"] = function()
	child.lua([[
		local removed, prompts
		local file, dirty, count, default
		vim.fn.expand = function() return file end
		vim.system = function(command, _, callback)
			local output = command[4] == "rev-parse" and "/tmp/worktree" or dirty
			callback({ code = 0, stdout = output, stderr = "" })
		end
		vim.fn.system = function() return count end
		git.default_branch_ref = function() return default end
		git.remove_worktree = function(_, _, force) removed = { force = force } end
		package.loaded["neoplane.helpers.confirm"] = function() prompts = prompts + 1 end
		local cases = {
			{ "cancellation.md", "", "1", "main", true },
			{ "cancellation.md", " M task.md", "1", "main", true },
			{ "task.md", "", "0", "main", true },
			{ "task.md", "", "1", "main", false },
			{ "task.md", " M task.md", "0", "main", true },
			{ "task.md", "", "0", false, false },
		}
		for _, case in ipairs(cases) do
			file, dirty, count, default = "/tmp/worktree/" .. case[1], case[2], case[3], case[4]
			removed, prompts = nil, 0
			git.remove_current_worktree()
			assert(vim.wait(1000, function() return removed ~= nil or prompts > 0 end))
			assert((removed ~= nil) == case[5], vim.inspect(case))
			assert(prompts == (case[5] and 0 or 1))
			if removed then assert(removed.force == (dirty ~= "") or removed.force == nil and dirty == "") end
		end
	]])
end

T["remove_worktree forcibly removes the given worktree"] = function()
	child.lua([[
		package.loaded["neoplane.terms"] = { kill_in_dir = function() end }
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		local removed
		git.remove_worktree(worktree, function(path) removed = path end, true)
		assert(vim.wait(1000, function() return removed ~= nil end))
		assert(removed == worktree)
		assert(vim.tbl_contains(calls, "git -C " .. worktree .. " worktree remove --force " .. worktree))
	]])
end

T["vacate_worktree kills its terminals, closes only its buffers and moves only directories inside it"] = function()
	child.lua([[
		local killed
		package.loaded["neoplane.terms"] = { kill_in_dir = function(dir) killed = dir end }
		local deleted = {}
		package.loaded["neoplane.config"].bdelete = function(bufnr)
			table.insert(deleted, bufnr)
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		local sibling = vim.fs.joinpath(projects, "sample", "feature-other")
		local fallback = vim.fs.dirname(worktree)
		vim.fn.mkdir(vim.fs.joinpath(worktree, "sub"), "p")
		vim.fn.mkdir(sibling, "p")
		local function edit(path)
			vim.cmd.edit(vim.fn.fnameescape(path))
			return vim.api.nvim_get_current_buf()
		end
		local function load(path)
			local bufnr = vim.fn.bufadd(path)
			vim.fn.bufload(bufnr)
			return bufnr
		end
		vim.cmd.cd(vim.fn.fnameescape(worktree))
		local follows_global = vim.api.nvim_get_current_win()
		edit(vim.fs.joinpath(sibling, "kept.txt"))
		vim.cmd.split()
		local shows_worktree = vim.api.nvim_get_current_win()
		local open = edit(vim.fs.joinpath(worktree, "sub", "file.txt"))
		vim.cmd.lcd(vim.fn.fnameescape(vim.fs.joinpath(worktree, "sub")))
		vim.cmd.split()
		edit(vim.fs.joinpath(sibling, "other.txt"))
		vim.cmd.lcd(vim.fn.fnameescape(sibling))
		local hidden = load(vim.fs.joinpath(worktree, "hidden.txt"))
		load(vim.fs.joinpath(sibling, "hidden.txt"))
		vim.cmd.tabnew()
		vim.cmd.tcd(vim.fn.fnameescape(worktree))
		local follows_tab = vim.api.nvim_get_current_win()
		vim.cmd.split()
		vim.cmd.lcd(vim.fn.fnameescape(sibling))
		vim.cmd.tabnew()
		vim.cmd.tcd(vim.fn.fnameescape(sibling))
		vim.cmd.vsplit()
		local panel = vim.api.nvim_get_current_win()
		local panel_buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(panel, panel_buf)
		vim.api.nvim_buf_set_lines(panel_buf, 0, -1, false, { "sample [focus]" })
		vim.bo[panel_buf].bufhidden = "wipe"
		vim.bo[panel_buf].modifiable = false
		vim.cmd.lcd(vim.fn.fnameescape(sibling))
		local function snapshot()
			local state = { current = vim.api.nvim_get_current_win(), global = vim.fn.getcwd(-1, -1), tabs = {}, wins = {} }
			for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
				local tabnr = vim.api.nvim_tabpage_get_number(tab)
				local has_local = vim.fn.haslocaldir(-1, tabnr)
				state.tabs[tab] = { has_local = has_local, cwd = has_local == 1 and vim.fn.getcwd(-1, tabnr) or nil }
				for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
					if win ~= shows_worktree then
						state.wins[win] = {
							buf = vim.api.nvim_win_get_buf(win),
							has_local = vim.fn.haslocaldir(win, tabnr),
							cwd = vim.fn.getcwd(win, tabnr),
						}
					end
				end
			end
			state.bufs = vim.tbl_filter(function(bufnr)
				return bufnr ~= open and bufnr ~= hidden
			end, vim.api.nvim_list_bufs())
			return state
		end
		local expected = snapshot()
		expected.global = fallback
		expected.wins[follows_global].cwd = fallback
		expected.wins[follows_tab].cwd = fallback
		expected.tabs[vim.api.nvim_win_get_tabpage(follows_tab)].cwd = fallback
		git.vacate_worktree(worktree)
		assert(killed == worktree, killed)
		table.sort(deleted)
		assert(vim.deep_equal(deleted, { open, hidden }), vim.inspect(deleted))
		assert(not vim.api.nvim_buf_is_valid(open) and not vim.api.nvim_buf_is_valid(hidden))
		local actual = snapshot()
		assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
	]])
end

T["vacate_worktree force-deletes its buffers without config.bdelete"] = function()
	child.lua([[
		package.loaded["neoplane.terms"] = { kill_in_dir = function() end }
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		local sibling = vim.fs.joinpath(projects, "sample", "feature-other")
		local function modified(path)
			local bufnr = vim.fn.bufadd(path)
			vim.fn.bufload(bufnr)
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved" })
			return bufnr
		end
		local closed = modified(vim.fs.joinpath(worktree, "file.txt"))
		local kept = modified(vim.fs.joinpath(sibling, "file.txt"))
		git.vacate_worktree(worktree)
		assert(not vim.api.nvim_buf_is_valid(closed))
		assert(vim.api.nvim_buf_is_valid(kept) and vim.bo[kept].modified)
	]])
end

T["vacate_worktree wipes file buffers after config.bdelete and other buffers with their windows"] = function()
	child.lua([[
		package.loaded["neoplane.terms"] = { kill_in_dir = function() end }
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		local sibling = vim.fs.joinpath(projects, "sample", "feature-other")
		vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(sibling, "kept.txt")))
		local kept = vim.api.nvim_get_current_buf()
		local explorer = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(explorer, vim.fs.joinpath(worktree, "explorer [1]"))
		vim.cmd.vsplit()
		local explorer_win = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_buf(explorer_win, explorer)
		vim.cmd.split()
		local file_win = vim.api.nvim_get_current_win()
		vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(worktree, "shown.txt")))
		local shown = vim.api.nvim_get_current_buf()
		local hidden = vim.fn.bufadd(vim.fs.joinpath(worktree, "hidden.txt"))
		vim.fn.bufload(hidden)
		local deleted = {}
		package.loaded["neoplane.config"].bdelete = function(bufnr)
			table.insert(deleted, bufnr)
			for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
				vim.api.nvim_win_set_buf(win, kept)
			end
			vim.cmd.bdelete({ tostring(bufnr), bang = true })
		end
		git.vacate_worktree(worktree)
		table.sort(deleted)
		assert(vim.deep_equal(deleted, { shown, hidden }), vim.inspect(deleted))
		for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
			local name = vim.api.nvim_buf_get_name(bufnr)
			assert(not vim.startswith(name, worktree .. "/"), name)
		end
		assert(not vim.api.nvim_win_is_valid(explorer_win))
		assert(vim.api.nvim_win_get_buf(file_win) == kept)
	]])
end

T["vacate_worktree raises and keeps a buffer config.bdelete leaves with unsaved changes"] = function()
	child.lua([[
		package.loaded["neoplane.terms"] = { kill_in_dir = function() end }
		package.loaded["neoplane.config"].bdelete = function() end
		local worktree = vim.fs.joinpath(projects, "sample", "feature")
		local bufnr = vim.fn.bufadd(vim.fs.joinpath(worktree, "file.txt"))
		vim.fn.bufload(bufnr)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved" })
		local ok, err = pcall(git.vacate_worktree, worktree)
		assert(not ok and err:find("Failed to unload buffer", 1, true), err)
		assert(vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].modified)
		assert(not git.vacating)
	]])
end

T["default_branch_ref, worktree and dirty read the local repository"] = function()
	child.lua([[
		local repo = vim.fs.joinpath(projects, "sample", "master")
		local feature = vim.fs.joinpath(projects, "sample", "feature")
		local function git_run(...)
			local output = vim.fn.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", ... })
			assert(vim.v.shell_error == 0, output)
		end
		git_run("init", "-b", "master", repo)
		assert(git.default_branch_ref(repo) == nil)
		git_run("-C", repo, "commit", "--allow-empty", "-m", "initial")
		git_run("-C", repo, "worktree", "add", "-b", "feature", feature)
		assert(git.default_branch_ref(feature) == "master")
		git_run("-C", repo, "branch", "main")
		assert(git.default_branch_ref(feature) == "main")
		assert(vim.uv.fs_realpath(git.worktree(feature, "master")) == vim.uv.fs_realpath(repo))
		assert(vim.uv.fs_realpath(git.worktree(repo, "feature")) == vim.uv.fs_realpath(feature))
		assert(git.worktree(repo, "main") == nil)
		assert(not git.dirty(repo) and not git.dirty(feature))
		vim.fn.writefile({ "new" }, vim.fs.joinpath(feature, "untracked.txt"))
		assert(git.dirty(feature) and not git.dirty(repo))
	]])
end

T["ensure_worktree refuses a repository directly under projects"] = function()
	child.lua([[
		vim.fn.mkdir(vim.fs.joinpath(projects, "sample", ".git"), "p")
		local dir = vim.fs.joinpath(projects, "sample", "feature")
		local done, ok = false, nil
		git.ensure_worktree(dir, function(result) done, ok = true, result end)
		assert(vim.wait(1000, function() return done end))
		assert(ok == false)
		assert(#calls == 0, vim.inspect(calls))
		assert(#notifications == 1 and notifications[1]:find("sample", 1, true), vim.inspect(notifications))
	]])
end

T["create_worktree refuses a repository directly under projects"] = function()
	child.lua([[
		local repo = vim.fs.joinpath(projects, "sample")
		vim.fn.mkdir(repo, "p")
		vim.fn.system({ "git", "-C", repo, "init" })
		assert(vim.v.shell_error == 0)
		vim.cmd.cd(vim.fn.fnameescape(repo))
		local created = false
		git.create_worktree("feature", function() created = true end)
		assert(not created)
		assert(#calls == 0, vim.inspect(calls))
		assert(#notifications == 1 and notifications[1]:find("sample", 1, true), vim.inspect(notifications))
	]])
end

T["create_worktree is not refused in a repository with a branch directory"] = function()
	child.lua([[
		local main = vim.fs.joinpath(projects, "sample", "main")
		vim.fn.mkdir(main, "p")
		vim.fn.system({ "git", "-C", main, "init" })
		assert(vim.v.shell_error == 0)
		vim.cmd.cd(vim.fn.fnameescape(main))
		git.create_worktree("feature", function() end)
		assert(notifications[1] == "No file open", vim.inspect(notifications))
	]])
end

T["ensure_project uses a repository directly under projects as its own checkout"] = function()
	child.lua([[
		local repo = vim.fs.joinpath(projects, "sample")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		assert(ensure("sample") == repo)
		assert(#calls == 0, vim.inspect(calls))
	]])
end

return T
