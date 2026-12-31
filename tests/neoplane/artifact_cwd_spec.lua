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
				artifact_dir = vim.fs.joinpath(artifacts, "utils-mono", "stores", "fix provider store")
				vim.fn.mkdir(artifact_dir, "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
				}
				cwd = require("neoplane.terms.artifacts.cwd")
				paths = require("neoplane.terms.artifacts.paths")
				function source(relative)
					local file = vim.fs.joinpath(artifacts, "utils-mono", relative)
					vim.fn.mkdir(vim.fs.dirname(file), "p")
					vim.fn.writefile({ "task" }, file)
					return file
				end
				function branch_of(relative)
					return paths.source(source(relative)).branch
				end
				function checkout(branch)
					local path = vim.fs.joinpath(projects, "utils-mono", branch)
					vim.fn.mkdir(path, "p")
					vim.fn.system({ "git", "init", "-b", branch, path })
					assert(vim.v.shell_error == 0)
					return path
				end
				function git(repo, ...)
					local output = vim.fn.system({ "git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", ... })
					return vim.v.shell_error, output
				end
				function commit(repo, line)
					vim.fn.writefile({ line }, vim.fs.joinpath(repo, "file"))
					assert(git(repo, "add", "file") == 0)
					assert(git(repo, "commit", "-m", line) == 0)
				end
				function conflicting(branch)
					local repo = checkout("main")
					commit(repo, "base")
					assert(git(repo, "branch", branch) == 0)
					commit(repo, "ours")
					assert(git(repo, "switch", branch) == 0)
					commit(repo, "theirs")
					return repo
				end
				function pause_rebase(repo, backend)
					local code, output = git(repo, "rebase", "--" .. backend, "main")
					assert(code ~= 0, output)
					local state = backend == "apply" and "rebase-apply" or "rebase-merge"
					local _, path = git(repo, "rev-parse", "--path-format=absolute", "--git-path", state)
					assert(vim.fn.isdirectory(vim.trim(path)) == 1, output)
				end
				function start_shell(repo)
					local config = package.loaded["neoplane.config"]
					config.middlewares = {}
					config.on_status = function() end
					local created
					package.loaded["neoplane.terms.create_term"] = { new = function(_, options)
						created = options
						return { focus = function() end }
					end }
					package.loaded["neoplane.terms.window"] = { get_ctx = function() return nil end }
					package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback)
						callback({ shell = { key = "shell", cwd = repo, cmd = "echo", env = { ARTIFACTS = "{artifacts}" } } })
					end }
					require("neoplane.terms").focus({ key = "shell", cwd = repo, instance_count = 2 })
					return created
				end
				function feature_worktree()
					local main = checkout("main")
					commit(main, "base")
					local feature = vim.fs.joinpath(projects, "utils-mono", "feature")
					assert(git(main, "worktree", "add", "-b", "feature", feature) == 0)
					assert(git(main, "config", "user.name", "t") == 0)
					assert(git(main, "config", "user.email", "t@t") == 0)
					assert(git(main, "config", "commit.gpgsign", "false") == 0)
					commit(feature, "one")
					commit(feature, "two")
					return main, feature
				end
				function merged_subject(main, file)
					vim.ui.input = function(_, callback) callback("y") end
					local git_module = require("neoplane.git")
					local removed = false
					git_module.remove_current_worktree = function() removed = true end
					vim.cmd.edit(file)
					git_module.merge_to_default()
					assert(vim.wait(5000, function() return removed end))
					local _, subject = git(main, "log", "-1", "--format=%s")
					return vim.trim(subject)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

for _, backend in ipairs({ "merge", "apply" }) do
	T["a paused " .. backend .. " rebase keeps the branch of a checkout"] = function()
		child.lua(
			[[
				local backend = ...
				local repo = conflicting("feature")
				pause_rebase(repo, backend)
				assert(paths.current_branch(repo) == "feature")
			]],
			{ backend }
		)
	end

	T["a paused " .. backend .. " rebase keeps the branch of a linked worktree"] = function()
		child.lua(
			[[
				local backend = ...
				local repo = conflicting("nested/feature")
				assert(git(repo, "switch", "main") == 0)
				local worktree = vim.fs.joinpath(projects, "utils-mono", "linked")
				assert(git(repo, "worktree", "add", worktree, "nested/feature") == 0)
				pause_rebase(worktree, backend)
				assert(paths.current_branch(worktree) == "nested/feature")
				assert(paths.current_branch(repo) == "main")
			]],
			{ backend }
		)
	end

	T["a paused " .. backend .. " rebase of a detached HEAD has no branch"] = function()
		child.lua(
			[[
				local backend = ...
				local repo = conflicting("feature")
				assert(git(repo, "switch", "--detach") == 0)
				pause_rebase(repo, backend)
				assert(paths.current_branch(repo) == nil)
			]],
			{ backend }
		)
	end
end

T["a detached HEAD outside a rebase and a plain directory have no branch"] = function()
	child.lua([[
		local repo = conflicting("feature")
		assert(paths.current_branch(repo) == "feature")
		assert(git(repo, "switch", "--detach") == 0)
		assert(paths.current_branch(repo) == nil)
		assert(paths.current_branch(root) == nil)
	]])
end

T["a step without a fork reads the branch of a rebasing default checkout on success"] = function()
	child.lua([[
		local repo = conflicting("feature")
		assert(git(repo, "switch", "main") == 0)
		local code = git(repo, "rebase", "feature")
		assert(code ~= 0)
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			set_fork_cwd = function() end,
			finish_fork = function() end,
		}
		local commands = require("neoplane.terms.artifacts.commands")
		local branch
		local file = source("stores/feature/task.md")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, file)
		local definitions = commands.for_file({
			cwd = repo,
			file = file,
			steps = { { name = "info", source = "task.md", on_success = function(vars)
				branch = paths.current_branch(vars.cwd)
			end } },
			executables = false,
		})
		assert(#definitions == 1, vim.inspect(definitions))
		commands.run(definitions[1])
		assert(branch == "main")
	]])
end

T["projects root has no project artifacts or available steps"] = function()
	child.lua([[
		vim.fn.mkdir(projects, "p")
		vim.fn.system({ "git", "init", "-b", "main", projects })
		local file = source("stores/feature/task.md")
		vim.fn.writefile({ "---", "approved: true", "---", "task" }, file)
		assert(paths.project(projects) == nil)
		assert(paths.project(projects .. "/utils-mono/main") == "utils-mono")
		assert(paths.direct_project(projects) == nil)
		assert(cwd.for_project(projects) == nil)
		assert(cwd.for_checkout(projects) == nil)
		cwd.select_artifacts(projects, function() error("Unexpected artifact folder") end)
		assert(vim.deep_equal(paths.artifact_folders(projects), {}))
		assert(vim.deep_equal(paths.artifact_files(projects), {}))
		local commands = require("neoplane.terms.artifacts.commands")
		local steps = { { name = "read", source = "task.md" } }
		assert(#commands.for_file({ cwd = projects, file = file, steps = steps, executables = false }) == 0)
		assert(#commands.for_file({ cwd = projects .. "/utils-mono/main", file = file, steps = steps, executables = false }) == 1)
	]])
end

T["a terminal started at the projects root does not create artifacts"] = function()
	child.lua([[
		vim.fn.mkdir(projects, "p")
		local config = package.loaded["neoplane.config"]
		config.middlewares = {}
		config.on_status = function() end
		local created
		package.loaded["neoplane.terms.create_term"] = { new = function(_, options)
			created = options
			return { focus = function() end }
		end }
		package.loaded["neoplane.terms.window"] = { get_ctx = function() return nil end }
		package.loaded["neoplane.terms.get_commands"] = { get_commands = function(_, _, callback)
			callback({ shell = { key = "shell", cwd = projects, cmd = "echo" } })
		end }
		local terms = require("neoplane.terms")
		terms.focus({ key = "shell", cwd = projects, instance_count = 2 })
		assert(created and created.artifact_dir == nil)
		assert(vim.fn.filereadable(artifacts .. "/index.md") == 0)
	]])
end

T["root artifact navigation does not open or create an artifact"] = function()
	child.lua([[
		vim.fn.mkdir(projects, "p")
		vim.cmd.cd(projects)
		package.loaded["neoplane.config"].rooter_patterns = { ".git" }
		local message
		vim.notify = function(text) message = text end
		local artifact = require("neoplane.terms.pseudo_terminal").create(function() error("Unexpected touch") end)
		artifact.term:toggle()
		assert(message == "No project found")
		assert(vim.fn.filereadable(artifacts .. "/index.md") == 0)
	]])
end

T["artifact template at the projects root falls back to an open artifact"] = function()
	child.lua([[
		vim.fn.mkdir(projects, "p")
		vim.fn.system({ "git", "init", projects })
		local file = source("stores/feature/task.md")
		vim.cmd.edit(vim.fn.fnameescape(file))
		local expanded = require("neoplane.put.init").expand("{artifacts}", { cwd = projects })
		assert(expanded == vim.fn.fnamemodify(vim.fs.dirname(file), ":~"))
	]])
end

T["commit messages use the scope and the last step of the task"] = function()
	child.lua([[
		for _, case in ipairs({
			{ "stores/fix provider store/task.md", "fix(stores): provider store" },
			{ "stores/fix provider store/plan.md", "fix(stores): provider store" },
			{ "stores/fix provider store/0.task.md", "fix(stores): provider store" },
			{ "stores/fix provider store/notes/review.plan.md", "fix(stores): provider store" },
			{ "stores/add provider store/task.md", "feat(stores): add provider store" },
			{ "stores/01 fix provider/task.md", "fix(stores): provider" },
			{ "stores/0 0 fix provider/task.md", "fix(stores): provider" },
			{ "stores/0 1 2fa provider/task.md", "feat(stores): 2fa provider" },
			{ "stores/fixation provider/task.md", "feat(stores): fixation provider" },
			{ "stores/fix-provider/task.md", "feat(stores): fix-provider" },
			{ "stores/test fast-check fuzz/task.md", "test(stores): fast-check fuzz" },
			{ "outer/my stores/docs provider store/task.md", "docs(outer): provider store" },
			{ "misc/fix provider/task.md", "fix: provider" },
		}) do
			local message = paths.commit_message(source(case[1]))
			assert(message == case[2], message)
		end
		for _, prefix in ipairs({ "feat", "fix", "build", "chore", "ci", "docs", "style", "refactor", "perf", "test", "revert" }) do
			assert(paths.commit_message(source("scope/" .. prefix .. " change/task.md")) == prefix .. "(scope): change")
		end
		for _, path in ipairs({ "task.md", "stores/task.md", "stores/fix provider.task.md", "fix provider.task.md" }) do
			assert(not pcall(paths.commit_message, source(path)))
		end
		vim.fn.writefile({ "First line", "", "Second line", "" }, vim.fs.joinpath(artifact_dir, "implementation.md"))
		local message = paths.commit_message(vim.fs.joinpath(artifact_dir, "implementation.md"))
		assert(message == "fix(stores): provider store\n\nFirst line\n\nSecond line", message)
	]])
end

T["commit messages of todo tasks use the type stored in their task file"] = function()
	child.lua([[
		for _, case in ipairs({
			{ "todo search", "fix", "fix(stores): search" },
			{ "todo cleanup", nil, "feat(stores): cleanup" },
			{ "todo", "fix", "fix(stores): todo" },
			{ "todo lookup-001", "fix", "fix(stores): lookup-001" },
			{ "01 todo parser", "refactor", "refactor(stores): parser" },
			{ "todo typo", "fxi", "feat(stores): typo" },
			{ "todo double", '"fix"', "fix(stores): double" },
			{ "todo single", "'fix'", "fix(stores): single" },
			{ "todo list", "[fix]", "feat(stores): list" },
			{ "fix index", "docs", "fix(stores): index" },
			{ "dark mode", "fix", "feat(stores): dark mode" },
			{ "todo-list sync", "fix", "feat(stores): todo-list sync" },
		}) do
			local folder = "stores/" .. case[1]
			local task = source(folder .. "/task.md")
			if case[2] then
				vim.fn.writefile({ "---", "type: " .. case[2], "---", "task" }, task)
			end
			for _, name in ipairs({ "task.md", "plan.md", "0.task.md" }) do
				local path = vim.fs.joinpath(vim.fs.dirname(task), name)
				local message = paths.commit_message(path)
				assert(message == case[3], path .. ": " .. message)
			end
		end
		local orphan = source("stores/todo orphan/plan.md")
		assert(not pcall(paths.commit_message, orphan))
	]])
end

for name, case in pairs({
	["malformed elsewhere"] = {
		{ "---", "approved: true", "title: a: b", "type: fix", "---", "task" },
		"fix(stores): broken",
	},
	["unterminated"] = { { "---", "approved: true", "type: fix", "task" }, "feat(stores): broken" },
}) do
	T["a todo task with " .. name .. " frontmatter has a commit message but no sourced step"] = function()
		child.lua(
			[[
				local lines, expected = ...
				local task = source("stores/todo broken/task.md")
				vim.fn.writefile(lines, task)
				assert(paths.commit_message(task) == expected)
				local steps = { { name = "read", source = "task.md", command = "cat {source}" } }
				local commands = require("neoplane.terms.artifacts.commands")
				local cwd = projects .. "/utils-mono/main"
				assert(#commands.for_file({ cwd = cwd, file = task, steps = steps, executables = false }) == 0)
			]],
			case
		)
	end
end

T["nested artifacts and existing forks resolve in both directions"] = function()
	child.lua([[
		local repo = checkout(branch_of("stores/fix provider store/task.md"))
		assert(cwd.resolve(artifact_dir .. "/task.md") == repo)
		assert(cwd.resolve(artifact_dir) == repo)
		assert(cwd.for_checkout(repo) == artifact_dir)
	]])
end

T["linked checkouts retain their artifact link after reloading"] = function()
	child.lua([[
		local repo = checkout("old-name")
		cwd.link(repo, artifact_dir)
		package.loaded["neoplane.terms.artifacts.cwd"] = nil
		cwd = require("neoplane.terms.artifacts.cwd")
		assert(cwd.for_checkout(repo) == artifact_dir)
		assert(cwd.resolve(artifact_dir .. "/task.md") == repo)
	]])
end

T["default and unknown branches retain their artifact locations"] = function()
	child.lua([[
		assert(cwd.for_checkout(checkout("main")) == vim.fs.joinpath(artifacts, "utils-mono"))
		assert(cwd.for_checkout(checkout("other")) == vim.fs.joinpath(artifacts, "utils-mono"))
		assert(cwd.resolve(artifact_dir .. "/task.md") == vim.fs.joinpath(projects, "utils-mono", "main"))
	]])
end

T["branches hash the path from the scope and slug the last step"] = function()
	child.lua([[
		local hash = require("neoplane.helpers.hash")
		local expected = hash("stores") .. "-fix-provider-store"
		for _, case in ipairs({
			{ "task.md", "main" },
			{ "fix.task.md", "main" },
			{ "stores/task.md", "main" },
			{ "stores/fix.task.md", "main" },
			{ "stores/fix provider store/task.md", expected },
			{ "stores/fix provider store/plan.md", expected },
			{ "stores/fix provider store/fix.task.md", expected },
			{ "stores/fix provider store/deep/er/0.task.md", expected },
			{ "outer/inner/02 Fix  the thing!/task.md", hash("outer/inner") .. "-Fix-the-thing" },
			{ "outer/inner/0 0 Fix the thing/task.md", hash("outer/inner") .. "-Fix-the-thing" },
		}) do
			local file = source(case[1])
			local identity = paths.source(file)
			assert(identity.branch == case[2], case[1] .. ": " .. identity.branch)
			assert(identity.default == (case[2] == "main"))
			assert(identity.folder == vim.fs.dirname(file))
		end
		assert(branch_of("misc/fix provider/task.md") ~= branch_of("other/fix provider/task.md"))
		assert(paths.source(source("fix provider store/deep/0.task.md")).default)
		local dotted = vim.fs.joinpath(artifacts, "flies.nvim", "scope", "fix-x", "task.md")
		vim.fn.mkdir(vim.fs.dirname(dotted), "p")
		vim.fn.writefile({ "task" }, dotted)
		local identity = paths.source(dotted)
		assert(identity.project == "flies.nvim")
		assert(identity.branch == hash("scope") .. "-fix-x")
		package.loaded["neoplane.config"].default_branches = { "main", "master" }
		checkout("master")
		assert(branch_of("stores/task.md") == "master")
	]])
end

T["github repos come from the project index frontmatter"] = function()
	child.lua([[
		assert(paths.github_repo("utils-mono") == "utils-mono")
		local index = vim.fs.joinpath(artifacts, "utils-mono", "index.md")
		vim.fn.writefile({ "# Utils" }, index)
		assert(paths.github_repo("utils-mono") == "utils-mono")
		vim.fn.writefile({ "---", "status: ready", "---", "" }, index)
		assert(paths.github_repo("utils-mono") == "utils-mono")
		vim.fn.writefile({ "---", "remote: someone/utils", "---", "" }, index)
		assert(paths.github_repo("utils-mono") == "someone/utils")
		vim.fn.writefile({ "---", "remote: utils", "---", "" }, index)
		assert(paths.github_repo("utils-mono") == "utils")
	]])
end

T["fork checkouts are found before a link is recorded"] = function()
	child.lua([[
		local file = source("stores/fix provider store/task.md")
		local repo = checkout(paths.source(file).branch)
		assert(vim.deep_equal(paths.checkouts(file), { repo }))
		assert(vim.deep_equal(paths.artifact_folders(repo), { artifact_dir }))
		assert(vim.deep_equal(paths.artifact_files(repo), { file }))
	]])
end

T["tasks that do not fork contribute no branch"] = function()
	child.lua([[
		local file = source("stores/fix provider store/task.md")
		vim.fn.writefile({ "---", "fork: false", "---", "task" }, file)
		local plan = source("stores/fix provider store/plan.md")
		local repo = checkout(paths.source(file).branch)
		assert(vim.deep_equal(paths.branches(paths.source(file)), {}))
		assert(vim.deep_equal(paths.branches(paths.source(plan)), {}))
		assert(not vim.tbl_contains(paths.checkouts(file), repo))
		assert(not vim.tbl_contains(paths.checkouts(plan), repo))
	]])
end

T["folder conversion finds the folders of a branch"] = function()
	child.lua([[
		source("stores/fix provider store/task.md")
		local plan = source("stores/fix provider store/plan.md")
		local branch = paths.source(plan).branch
		local repo = checkout(branch)
		assert(vim.deep_equal(paths.checkouts(artifact_dir), { repo }))
		assert(vim.deep_equal(paths.folders("utils-mono", branch), { artifact_dir }))
		assert(vim.deep_equal(paths.folders("utils-mono", "unknown"), {}))
	]])
end

T["former flat artifacts pick only the nearest directory task checkout"] = function()
	child.lua([[
		local main = checkout("main")
		local outer = source("stores/holder/task.md")
		local inner = source("stores/holder/child/task.md")
		local outer_checkout = checkout(paths.source(outer).branch)
		local inner_checkout = checkout(paths.source(inner).branch)
		local beside = source("stores/holder/child.task.md")
		local nested = source("stores/holder/child/notes/old.task.md")
		local orphan = source("other/plain/orphan.task.md")
		local unintended = checkout(require("neoplane.helpers.hash")("other") .. "-plain")
		assert(paths.task_owner(beside) == outer and vim.deep_equal(cwd.resolve_all(beside), { outer_checkout }))
		assert(paths.task_owner(nested) == inner and vim.deep_equal(cwd.resolve_all(nested), { inner_checkout }))
		assert(paths.task_owner(orphan) == nil and vim.deep_equal(cwd.resolve_all(orphan), { main }))
		assert(#paths.artifact_files(unintended) == 0)
		assert(vim.tbl_contains(paths.artifact_files(outer_checkout), beside))
		assert(not vim.tbl_contains(paths.artifact_files(outer_checkout), nested))
		vim.fn.writefile({ "---", "fork: false", "---" }, inner)
		assert(vim.deep_equal(cwd.resolve_all(nested), { main }))
	]])
end

T["bare nested directories and files resolve to the same source-linked task checkout"] = function()
	child.lua([[
		local main = checkout("main")
		local outer = source("stores/holder/task.md")
		local inner = source("stores/holder/child/task.md")
		local outer_checkout, inner_checkout = checkout("outer"), checkout("inner")
		paths.link(outer_checkout, vim.fs.dirname(outer), outer)
		paths.link(inner_checkout, vim.fs.dirname(inner), inner)
		local outer_notes = source("stores/holder/notes/draft.md")
		local inner_notes = source("stores/holder/child/notes/draft.md")
		local unrelated = source("stores/other/notes/draft.md")
		assert(cwd.resolve(outer_notes) == outer_checkout)
		assert(cwd.resolve(inner_notes) == inner_checkout)
		assert(cwd.resolve(vim.fs.dirname(outer_notes)) == outer_checkout)
		assert(cwd.resolve(vim.fs.dirname(inner_notes)) == inner_checkout)
		assert(cwd.resolve(vim.fs.dirname(unrelated)) == main)

		local scope = vim.fs.dirname(vim.fs.dirname(outer))
		assert(vim.deep_equal(cwd.resolve_all(scope), { inner_checkout, outer_checkout }))
		local folder_checkout = checkout("folder")
		paths.link(folder_checkout, vim.fs.dirname(outer))
		assert(vim.deep_equal(cwd.resolve_all(vim.fs.dirname(inner_notes)), { folder_checkout, inner_checkout }))
		assert(vim.deep_equal(cwd.resolve_all(scope), { inner_checkout, outer_checkout }))
	]])
end

T["one artifact exposes all forks and navigation asks which checkout"] = function()
	child.lua([[
		local file = source("stores/fix provider store/task.md")
		local a, b = checkout("fork-a"), checkout("fork-b")
		paths.link(a, artifact_dir, file)
		paths.link(b, artifact_dir, file)
		assert(vim.deep_equal(cwd.resolve_all(file), { a, b }))
		assert(cwd.resolve(file) == nil)
		vim.ui.select = function(items, _, callback)
			assert(vim.deep_equal(items, { a, b }))
			callback(items[2])
		end
		local selected
		cwd.select_checkout(file, function(path) selected = path end)
		assert(selected == b)
		vim.cmd.cd(a)
		assert(cwd.resolve(file) == a)
	]])
end

T["one checkout retains several sources and folders across reloads"] = function()
	child.lua([[
		local a = source("one/task.md")
		local b = source("two/task.md")
		local repo = checkout("shared")
		paths.link(repo, vim.fs.dirname(a), a)
		paths.link(repo, vim.fs.dirname(b), b)
		paths.link(repo, vim.fs.dirname(a), a)
		package.loaded["neoplane.terms.artifacts.paths"] = nil
		paths = require("neoplane.terms.artifacts.paths")
		assert(vim.deep_equal(paths.artifact_folders(repo), { vim.fs.dirname(a), vim.fs.dirname(b) }))
		assert(vim.deep_equal(paths.artifact_files(repo), { a, b }))
		assert(vim.deep_equal(paths.checkouts(a), { repo }))
		assert(vim.deep_equal(paths.checkouts(b), { repo }))
		assert(cwd.for_checkout(repo) == vim.fs.dirname(a))
		local selected
		vim.ui.select = function(items, _, callback) callback(items[2]) end
		cwd.select_artifacts(repo, function(folder) selected = folder end)
		assert(selected == vim.fs.dirname(a))
	]])
end

T["the same last step in different scopes maps to different checkouts"] = function()
	child.lua([[
		local first = source("one/fix-x/task.md")
		local second = source("two/fix-x/task.md")
		local repo = checkout(paths.source(first).branch)
		assert(vim.deep_equal(paths.artifact_folders(repo), { vim.fs.dirname(first) }))
		assert(vim.deep_equal(paths.checkouts(first), { repo }))
		assert(not vim.tbl_contains(paths.checkouts(second), repo))
	]])
end

T["file links retain an exact standalone artifact without inferring companions"] = function()
	child.lua([[
		local a = source("stores/first.task.md")
		local plan = source("stores/first.plan.md")
		local b = source("stores/second.task.md")
		local repo = checkout("stores-first-a")
		paths.link(repo, vim.fs.dirname(a), a)
		assert(vim.deep_equal(paths.artifact_files(repo), { a }))
		assert(not vim.tbl_contains(paths.checkouts(plan), repo))
		assert(not vim.tbl_contains(paths.checkouts(b), repo))
	]])
end

T["artifact toggle offers all forks and opens the selected checkout"] = function()
	child.lua([[
		local file = source("stores/fix provider store/task.md")
		local a, b = checkout("fork-a"), checkout("fork-b")
		paths.link(a, artifact_dir, file)
		paths.link(b, artifact_dir, file)
		package.loaded["neoplane.terms.window"] = {}
		package.loaded["neoplane.helpers.project_file"] = { get_project_file = function(dir)
			assert(dir == b)
			return dir .. "/README.md"
		end }
		local opened
		package.loaded["neoplane.config"].create = function(path) opened = path end
		vim.api.nvim_buf_set_name(0, file)
		vim.ui.select = function(items, _, callback)
			assert(vim.deep_equal(items, { a, b }))
			callback(b)
		end
		local touches = 0
		local artifact = require("neoplane.terms.pseudo_terminal").create(function() touches = touches + 1 end)
		artifact.term:toggle()
		assert(opened == b .. "/README.md")
		assert(touches == 1)
	]])
end

T["checkout toggle opens a linked standalone artifact without an existing buffer"] = function()
	child.lua([[
		local file = source("stores/first.task.md")
		source("stores/second.task.md")
		local repo = checkout("stores-first-a")
		paths.link(repo, vim.fs.dirname(file), file)
		local code = repo .. "/main.lua"
		vim.fn.writefile({ "return {}" }, code)
		vim.api.nvim_buf_set_name(0, code)
		package.loaded["neoplane.config"].rooter_patterns = { ".git" }
		local opened
		package.loaded["neoplane.config"].create = function(path) opened = path end
		package.loaded["neoplane.terms.window"] = {}
		local artifact = require("neoplane.terms.pseudo_terminal").create(function() end)
		artifact.term:toggle()
		assert(opened == file)
	]])
end

T["generic terminal creation selects artifacts before expanding its environment"] = function()
	child.lua([[
		local a, b = source("one/task.md"), source("two/task.md")
		local repo = checkout("shared")
		paths.link(repo, vim.fs.dirname(a), a)
		paths.link(repo, vim.fs.dirname(b), b)
		vim.ui.select = function() error("Artifact folder selection must be automatic") end
		assert(start_shell(repo).env.ARTIFACTS == vim.fs.dirname(a))
	]])
end

T["equivalent saved locations are deduplicated before navigation"] = function()
	child.lua([[
		local file = source("one/task.md")
		local folder = vim.fs.dirname(file)
		local alias = vim.fs.joinpath(artifacts, "utils-mono", "alias")
		assert(vim.uv.fs_symlink(folder, alias))
		local repo = checkout("shared")
		local key = "branch.shared.neoterm-artifacts"
		for _, path in ipairs({ folder, folder .. "/", folder .. "/.", alias }) do
			vim.fn.system({ "git", "-C", repo, "config", "--add", key, path })
			assert(vim.v.shell_error == 0)
		end
		paths.link(repo, folder, file)
		paths.link(repo, alias, alias .. "/task.md")
		local saved = vim.fn.systemlist({ "git", "-C", repo, "config", "--get-all", "branch.shared.neoterm-artifact-source" })
		assert(#saved == 1)
		local folders = paths.artifact_folders(repo)
		assert(vim.deep_equal(folders, { folder }))
		assert(vim.deep_equal(paths.artifact_files(repo), { file }))
		assert(vim.deep_equal(paths.checkouts(file), { repo }))
		vim.ui.select = function() error("A single location must not prompt") end
		local selected
		cwd.select_artifacts(repo, function(path) selected = path end)
		assert(selected == folder)
		cwd.select_checkout(file, function(path) selected = path end)
		assert(selected == repo)
	]])
end

for _, kind in ipairs({ "neoterm-artifact-source", "neoterm-artifacts" }) do
	T["a " .. kind .. " link to another project is ignored by every reader"] = function()
		child.lua(
			[[
				local kind = ...
				local file = source("stores/feature/task.md")
				local repo = checkout(paths.source(file).branch)
				local foreign = vim.fs.joinpath(artifacts, "notes", "other", "task.md")
				vim.fn.mkdir(vim.fs.dirname(foreign), "p")
				vim.fn.writefile({ "task" }, foreign)
				local function read()
					return {
						preferred = { paths.preferred_folder(repo) },
						folders = paths.artifact_folders(repo),
						files = paths.artifact_files(repo),
						task = paths.checkout_task(repo),
						checkouts = paths.checkouts(file),
						links = { paths.link_cache().get(repo) },
					}
				end
				local unlinked = read()
				assert(unlinked.task == file)
				local tail = kind == "neoterm-artifacts" and "/other" or "/other/task.md"
				local value = artifacts .. "/notes" .. tail
				local escaping = artifacts .. "/utils-mono/../notes" .. tail
				for _, path in ipairs({ value, escaping }) do
					assert(git(repo, "config", "--add", "branch." .. paths.current_branch(repo) .. "." .. kind, path) == 0)
				end
				assert(vim.deep_equal(read(), unlinked), vim.inspect(read()))
			]],
			{ kind }
		)
	end
end

T["valid links are used beside links to another project"] = function()
	child.lua([[
		local file = source("one/task.md")
		local linked = source("two/notes.md")
		local repo = checkout("shared")
		local function add(key, value)
			assert(git(repo, "config", "--add", "branch.shared." .. key, value) == 0)
		end
		add("neoterm-artifact-source", artifacts .. "/notes/plan.md")
		add("neoterm-artifacts", artifacts .. "/notes")
		add("neoterm-artifact-source", file)
		add("neoterm-artifacts", vim.fs.dirname(linked))
		local folders = { vim.fs.dirname(file), vim.fs.dirname(linked) }
		assert(vim.deep_equal(paths.artifact_folders(repo), folders), vim.inspect(paths.artifact_folders(repo)))
		assert(vim.deep_equal(paths.artifact_files(repo), { file, linked }))
		assert(vim.deep_equal({ paths.link_cache().get(repo) }, { { file }, { vim.fs.dirname(linked) } }))
	]])
end

T["a real checkout path keeps its links below a symlinked projects directory"] = function()
	child.lua([[
		local real = vim.fs.joinpath(root, "real")
		vim.fn.mkdir(real, "p")
		real = vim.uv.fs_realpath(real)
		assert(vim.uv.fs_symlink(real, projects))
		local file = source("one/task.md")
		checkout("shared")
		local repo = vim.fs.joinpath(real, "utils-mono", "shared")
		assert(git(repo, "config", "--add", "branch.shared.neoterm-artifact-source", file) == 0)
		assert(vim.deep_equal({ paths.link_values(repo, "shared") }, { { file }, {} }))
	]])
end

T["a terminal starts in a checkout linked only to another project"] = function()
	child.lua([[
		local repo = checkout("topic")
		local foreign = vim.fs.joinpath(artifacts, "notes", "other", "plan.md")
		vim.fn.mkdir(vim.fs.dirname(foreign), "p")
		vim.fn.writefile({ "plan" }, foreign)
		assert(git(repo, "config", "--add", "branch.topic.neoterm-artifact-source", foreign) == 0)
		assert(git(repo, "config", "--add", "branch.topic.neoterm-artifacts", vim.fs.dirname(foreign)) == 0)
		local created = start_shell(repo)
		assert(created.env.ARTIFACTS == vim.fs.joinpath(artifacts, "utils-mono"), vim.inspect(created))
	]])
end

T["merging ignores an artifact source of another project"] = function()
	child.lua([[
		local main, feature = feature_worktree()
		local foreign = vim.fs.joinpath(artifacts, "notes", "misc", "feat other", "task.md")
		vim.fn.mkdir(vim.fs.dirname(foreign), "p")
		vim.fn.writefile({ "task" }, foreign)
		assert(git(main, "config", "--add", "branch.feature.neoterm-artifact-source", foreign) == 0)
		local subject = merged_subject(main, feature .. "/file")
		assert(subject == "Merge feature", subject)
	]])
end

for _, case in ipairs({ { "outside", "alias" }, { "outside", "real" }, { "sibling", "alias" } }) do
	T["merging reads the link of a project symlinked to a " .. case[1] .. " directory, opened by its " .. case[2] .. " path"] = function()
		child.lua(
			[[
				local target, opened = ...
				local real = vim.fs.joinpath(target == "sibling" and projects or root, "realapp")
				vim.fn.mkdir(real, "p")
				vim.fn.mkdir(projects, "p")
				assert(vim.uv.fs_symlink(real, vim.fs.joinpath(projects, "utils-mono")))
				local main, feature = feature_worktree()
				local file = source("misc/fix thing/task.md")
				paths.link(feature, vim.fs.dirname(file), file)
				local directory = opened == "real" and vim.uv.fs_realpath(feature) or feature
				local subject = merged_subject(main, directory .. "/file")
				assert(subject == "fix: thing", subject)
			]],
			case
		)
	end
end

for _, case in ipairs({
	{ "the real path of a symlinked projects directory", "projects" },
	{ "an outside alias of its project", "outside" },
}) do
	T["merging is not misled by a sibling symlink when the file is opened by " .. case[1]] = function()
		child.lua(
			[[
				local alias = ...
				if alias == "projects" then
					local data = vim.fs.joinpath(root, "data")
					vim.fn.mkdir(data, "p")
					assert(vim.uv.fs_symlink(data, projects))
				end
				local main, feature = feature_worktree()
				local project = vim.fs.joinpath(projects, "utils-mono")
				assert(vim.uv.fs_symlink(project, vim.fs.joinpath(projects, "aaa")))
				local file = source("misc/fix thing/task.md")
				paths.link(feature, vim.fs.dirname(file), file)
				local directory = vim.uv.fs_realpath(feature)
				if alias == "outside" then
					local short = vim.fs.joinpath(root, "short")
					assert(vim.uv.fs_symlink(project, short))
					directory = vim.fs.joinpath(short, "feature")
				end
				local subject = merged_subject(main, directory .. "/file")
				assert(subject == "fix: thing", subject)
			]],
			{ case[2] }
		)
	end
end

T["a real path link into the project is kept below a symlinked artifacts directory"] = function()
	child.lua([[
		local file = source("one/task.md")
		local linked = source("two/notes.md")
		local alias = vim.fs.joinpath(root, "alias")
		assert(vim.uv.fs_symlink(artifacts, alias))
		package.loaded["neoplane.config"].dirs.artifacts = alias
		local repo = checkout("shared")
		local real = vim.uv.fs_realpath(artifacts) .. "/utils-mono"
		assert(git(repo, "config", "--add", "branch.shared.neoterm-artifact-source", real .. "/one/task.md") == 0)
		assert(git(repo, "config", "--add", "branch.shared.neoterm-artifacts", real .. "/two") == 0)
		local one, two = alias .. "/utils-mono/one", alias .. "/utils-mono/two"
		local links = { paths.link_cache().get(repo) }
		assert(vim.deep_equal(links, { { one .. "/task.md" }, { two } }), vim.inspect(links))
		assert(vim.deep_equal(paths.artifact_folders(repo), { one, two }))
		assert(paths.preferred_folder(repo) == one)
		assert(vim.deep_equal(paths.artifact_files(repo), { one .. "/task.md", two .. "/notes.md" }))
	]])
end

T["the deepest explicitly linked artifact folder is selected automatically"] = function()
	child.lua([[
		local shallow = vim.fs.dirname(source("stores/notes.md"))
		local deep = vim.fs.dirname(source("stores/fix provider store/notes/review.plan.md"))
		local repo = checkout("shared")
		paths.link(repo, shallow)
		paths.link(repo, deep)
		vim.ui.select = function() error("Artifact folder selection must be automatic") end
		local selected
		cwd.select_artifacts(repo, function(folder) selected = folder end)
		assert(selected == deep)
	]])
end

T["nested artifacts keep checkout task lookup and cancellation at the owner directory"] = MiniTest.new_set({
	parametrize = { { "branch" }, { "source link" } },
}, {
	test = function(mode)
		child.lua(
			[[
			local mode = ...
			local task = source("stores/fix provider store/task.md")
			local notes = source("stores/fix provider store/notes/review.plan.md")
			local child_task = source("stores/fix provider store/notes/child/task.md")
			local repo = checkout(mode == "branch" and paths.source(task).branch or "linked")
			if mode == "source link" then
				paths.link(repo, vim.fs.dirname(notes), notes)
			end
			vim.cmd.cd(repo)
			package.loaded["neoplane.prompts"] = {
				run = function(prompt)
					prompt(function(_, submit) submit("cancelled") end, "Artifact cancellation.md")
				end,
			}
			require("neoplane.helpers.prompt").create_artifact_file("cancellation.md")
			local cancellation = vim.fs.joinpath(artifact_dir, "cancellation.md")
			local result = {
				cancellation = vim.fn.filereadable(cancellation) == 1 and vim.fn.readfile(cancellation) or false,
				nested_cancellation = vim.fn.filereadable(vim.fs.joinpath(vim.fs.dirname(notes), "cancellation.md")) == 1,
				folders = paths.artifact_folders(repo),
				task = paths.checkout_task(repo),
			}
			assert(vim.deep_equal(result, {
				cancellation = { "cancelled" }, nested_cancellation = false, folders = { artifact_dir }, task = task,
			}), vim.inspect(result))
			local files = paths.artifact_files(repo)
			assert(vim.tbl_contains(files, notes) and not vim.tbl_contains(files, child_task), vim.inspect(files))
		]],
			{ mode }
		)
	end,
})

T["missing artifact folders fall back to a repo level index"] = function()
	child.lua([[
		local repo = checkout("new-branch")
		local folder = vim.fs.joinpath(artifacts, "utils-mono")
		assert(paths.preferred_folder(repo) == folder)
		cwd.select_artifacts(repo, function(selected) assert(selected == folder) end)
		assert(vim.fn.filereadable(vim.fs.joinpath(folder, "index.md")) == 1)
		local selected
		cwd.select_artifact_file(repo, cwd.for_checkout(repo), function(file) selected = file end)
		assert(selected == vim.fs.joinpath(folder, "index.md"))
	]])
end

T["checkout scans reuse git queries and refresh between scans"] = function()
	child.lua([[
		local first = source("first/task.md")
		local second = source("second/task.md")
		local repo = checkout("shared")
		paths.link(repo, vim.fs.dirname(first))
		local expected_second = paths.checkouts(second)
		local system, systemlist = vim.fn.system, vim.fn.systemlist
		local calls = 0
		vim.fn.system = function(...)
			calls = calls + 1
			return system(...)
		end
		vim.fn.systemlist = function(...)
			calls = calls + 1
			return systemlist(...)
		end
		local resolve = paths.checkout_resolver()
		assert(vim.deep_equal(resolve(first), { repo }))
		local initial_calls = calls
		assert(initial_calls == 2, tostring(initial_calls))
		assert(vim.deep_equal(resolve(second), expected_second))
		assert(vim.deep_equal(resolve(vim.fs.dirname(first)), { repo }))
		assert(calls == initial_calls)
		paths.link(repo, vim.fs.dirname(second))
		assert(vim.deep_equal(paths.checkout_resolver()(second), { repo }))
		assert(vim.deep_equal(paths.checkouts(second), { repo }))
	]])
end

T["link_cache forgets one checkout or every checkout without tracking writes"] = function()
	child.lua([[
		local first, second = checkout("first"), checkout("second")
		local first_source, second_source = source("first/task.md"), source("second/task.md")
		local links = paths.link_cache()
		assert(vim.deep_equal({ links.get(first) }, { {}, {} }))
		assert(vim.deep_equal({ links.get(second) }, { {}, {} }))
		paths.link(first, vim.fs.dirname(first_source), first_source)
		paths.link(second, vim.fs.dirname(second_source), second_source)
		assert(vim.deep_equal({ links.get(first) }, { {}, {} }))
		links.forget(first)
		assert(vim.deep_equal({ links.get(first) }, { { first_source }, {} }))
		assert(vim.deep_equal({ links.get(second) }, { {}, {} }))
		links.forget()
		assert(vim.deep_equal({ links.get(first) }, { { first_source }, {} }))
		assert(vim.deep_equal({ links.get(second) }, { { second_source }, {} }))
	]])
end

T["a terminal buffer resolves to its terminal directory"] = function()
	child.lua([[
		local dir = vim.fs.joinpath(root, "zone")
		vim.fn.mkdir(dir, "p")
		local terminal = require("neoplane.terms.terminal").new({ cmd = "cat", dir = dir })
		terminal:spawn()
		vim.api.nvim_set_current_buf(terminal.bufnr)
		result = cwd.context_dir() == dir
	]])
	assert.same(true, child.lua_get("result"))
end

return T
