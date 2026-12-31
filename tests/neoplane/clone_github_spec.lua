local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				vim.env.GIT_CONFIG_GLOBAL = vim.fn.tempname()
				projects = vim.fs.joinpath(vim.fn.tempname(), "projects")
				root = vim.fs.joinpath(projects, "sample")
				vim.fn.mkdir(projects, "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = vim.fn.tempname() },
					default_branches = { "main", "master" },
					open_files_do_not_replace_types = {},
					create = function(path) vim.cmd.edit(vim.fn.fnameescape(path)) end,
				}
				github = {
					["me/sample"] = "https://github.com/me/sample",
					["sample"] = "https://github.com/me/sample",
					["github.com/me/sample"] = "https://github.com/me/sample",
					["github.com/me/old-name"] = "https://github.com/me/sample",
					["ssh.github.com/me/sample"] = "https://github.com/me/sample",
					["https://github.com/me/sample"] = "https://github.com/me/sample",
					["https://www.github.com/me/sample"] = "https://github.com/me/sample",
					["git@github.com:me/sample"] = "https://github.com/me/sample",
					["other/sample"] = "https://github.com/other/sample",
					["github.com/other/sample"] = "https://github.com/other/sample",
				}
				default_branch = "main"
				notifications, calls, prompts = {}, {}, {}
				vim.notify = function(message, level) table.insert(notifications, { message = message, level = level }) end
				local system = vim.system
				vim.system = function(command, opts, callback)
					table.insert(calls, table.concat(command, " "))
					if command[1] ~= "gh" then
						return system(command, opts, callback)
					end
					local repo, fields = command[4], command[6]
					local result = { code = 0, stdout = "", stderr = "" }
					if command[3] == "view" then
						local url = github[repo]
						if url then
							local values = { url = url, defaultBranchRef = default_branch }
							for field in vim.gsplit(fields, ",") do
								result.stdout = result.stdout .. values[field] .. "\n"
							end
						else
							result = { code = 1, stdout = "", stderr = "Could not resolve to a Repository" }
						end
					elseif command[3] == "clone" then
						vim.fn.mkdir(command[5], "p")
						vim.fn.writefile({ "cloned" }, vim.fs.joinpath(command[5], "README.md"))
					end
					callback(result)
				end
				function git_run(...)
					local output = vim.fn.system({ "git", "-c", "user.name=test", "-c", "user.email=test@example.com", "-C", root, ... })
					assert(vim.v.shell_error == 0, output)
					return output
				end
				function init(origin)
					vim.fn.mkdir(root, "p")
					git_run("init", "-q", "-b", "main")
					vim.fn.writefile({ "existing" }, vim.fs.joinpath(root, "README.md"))
					if origin then
						git_run("remote", "add", "origin", origin)
					end
				end
				function init_bare(git_dir, origin)
					vim.fn.mkdir(root, "p")
					git_run("init", "-q", "--bare", "-b", "trunk", git_dir)
					if git_dir ~= ".git" then
						vim.fn.writefile({ "gitdir: ./" .. git_dir }, vim.fs.joinpath(root, ".git"))
					end
					git_run("remote", "add", "origin", origin)
				end
				function add_worktree(branch)
					local worktree = vim.fs.joinpath(root, branch)
					git_run("worktree", "add", "-q", "--orphan", "-b", branch, worktree)
					vim.fn.writefile({ branch }, vim.fs.joinpath(worktree, "README.md"))
					return worktree
				end
				function clone(input, answer)
					vim.ui.input = function(opts, callback)
						if vim.endswith(opts.prompt, "[y/N]: ") then
							table.insert(prompts, opts.prompt)
							return callback(answer)
						end
						callback(input)
					end
					require("neoplane.git").clone_github()
					assert(vim.wait(5000, function()
						return #notifications > 0 or vim.api.nvim_buf_get_name(0) ~= ""
					end))
				end
				function assert_nothing_cloned()
					for _, call in ipairs(calls) do
						assert(not call:find("^gh repo clone") and not call:find("^gh repo create"), call)
					end
				end
				function assert_reused(checkout)
					checkout = checkout or root
					assert_nothing_cloned()
					assert(#notifications == 1 and notifications[1].level == vim.log.levels.INFO, vim.inspect(notifications))
					assert(notifications[1].message:find("existing checkout", 1, true), notifications[1].message)
					assert(notifications[1].message:find(checkout, 1, true), notifications[1].message)
					local readme = vim.uv.fs_realpath(vim.fs.joinpath(checkout, "README.md"))
					assert(vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == readme, vim.api.nvim_buf_get_name(0))
				end
				function assert_refused(reason)
					assert_nothing_cloned()
					assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
					assert(notifications[1].message:find(root, 1, true), notifications[1].message)
					assert(notifications[1].message:find(reason, 1, true), notifications[1].message)
					assert(vim.api.nvim_buf_get_name(0) == "", vim.api.nvim_buf_get_name(0))
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["reuses a repository whose origin is the requested one"] = MiniTest.new_set({
	parametrize = {
		{ "https://github.com/me/sample" },
		{ "https://github.com/me/sample.git" },
		{ "https://github.com/me/sample/" },
		{ "https://user:token@github.com/me/sample.git" },
		{ "git@github.com:me/sample.git" },
		{ "org-1@github.com:me/sample.git" },
		{ "github.com:me/sample" },
		{ "git@github.com:/me/sample.git" },
		{ "ssh://git@github.com/me/sample.git" },
		{ "ssh://git@ssh.github.com:443/me/sample.git" },
		{ "git+ssh://git@github.com/me/sample.git" },
		{ "git://github.com/me/sample.git" },
		{ "https://github.com/me/old-name.git" },
		{ "gh:me/sample" },
	},
})

T["reuses a repository whose origin is the requested one"]["for origin"] = function(origin)
	child.lua(
		[[
		init(...)
		git_run("config", "--global", "url.git@github.com:.insteadOf", "gh:")
		clone("me/sample")
		assert_reused()
	]],
		{ origin }
	)
end

T["reuses a repository requested without an owner"] = function()
	child.lua([[
		init("git@github.com:me/sample.git")
		clone("sample")
		assert_reused()
	]])
end

T["reuses a repository holding a directory named after a default branch"] = function()
	child.lua([[
		init("git@github.com:me/sample.git")
		vim.fn.mkdir(vim.fs.joinpath(root, "master"))
		clone("me/sample")
		assert_reused()
		assert(not vim.uv.fs_stat(vim.fs.joinpath(root, "main")))
	]])
end

T["opens a repository found while a buffer detaches once that is over"] = function()
	child.lua([[
		init("https://github.com/me/sample")
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, { on_detach = function() vim.wait(300) end })
		vim.ui.input = function(_, callback) callback("me/sample") end
		require("neoplane.git").clone_github()
		vim.api.nvim_buf_delete(detaching, { force = true })
		assert(vim.wait(5000, function() return vim.api.nvim_buf_get_name(0) ~= "" end), vim.inspect(notifications))
		assert_reused()
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["reuse keeps the branch and local changes without fetching"] = function()
	child.lua([[
		init("git@github.com:me/sample.git")
		git_run("add", ".")
		git_run("commit", "-q", "--no-gpg-sign", "-m", "initial")
		git_run("switch", "-q", "-c", "feature")
		vim.fn.writefile({ "changed" }, vim.fs.joinpath(root, "README.md"))
		vim.fn.writefile({ "new" }, vim.fs.joinpath(root, "untracked.txt"))
		local before = git_run("status", "--porcelain", "--branch")
		clone("me/sample")
		assert_reused()
		assert(git_run("status", "--porcelain", "--branch") == before)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "changed" }))
		assert(vim.deep_equal(calls, {
			"git --git-dir " .. root .. "/.git remote get-url origin",
			"gh repo view me/sample --json url,defaultBranchRef -q .url, .defaultBranchRef.name",
			"gh repo view github.com/me/sample --json url,defaultBranchRef -q .url, .defaultBranchRef.name",
			"git --git-dir " .. root .. "/.git rev-parse --path-format=absolute --is-bare-repository",
		}), vim.inspect(calls))
	]])
end

T["refuses a repository that is not verified as the requested one"] = MiniTest.new_set({
	parametrize = {
		{ "git@github.com:other/sample.git", "me/sample", "its origin is https://github.com/other/sample" },
		{ "git@github.com:other/sample.git", "sample", "its origin is https://github.com/other/sample" },
		{ "git@github.com:me/sample.git", "typo/sample", "requested repository cannot be verified" },
		{ "git@github.com:me/deleted.git", "me/sample", "origin github.com/me/deleted cannot be verified" },
		{
			"https://user:token@example.com/me/sample.git",
			"me/sample",
			"origin example.com/me/sample cannot be verified",
		},
		{ "me/sample", "me/sample", "not a GitHub URL" },
		{ "/srv/me/sample.git", "me/sample", "not a GitHub URL" },
		{ "file:///me/sample.git", "me/sample", "not a GitHub URL" },
	},
})

T["refuses a repository that is not verified as the requested one"]["for origin and request"] = function(
	origin,
	request,
	reason
)
	child.lua(
		[[
		local origin, request, reason = ...
		init(origin)
		clone(request)
		assert_refused(reason)
	]],
		{ origin, request, reason }
	)
end

T["refuses a repository without an origin"] = function()
	child.lua([[
		init()
		clone("me/sample")
		assert_refused("origin remote cannot be read")
	]])
end

T["refuses a broken repository instead of reading the one around it"] = function()
	child.lua([[
		vim.fn.system({ "git", "init", "-q", projects })
		vim.fn.system({ "git", "-C", projects, "remote", "add", "origin", "git@github.com:me/sample.git" })
		vim.fn.mkdir(vim.fs.joinpath(root, ".git"), "p")
		clone("me/sample")
		assert_refused("origin remote cannot be read")
	]])
end

T["a bare repository"] = MiniTest.new_set({ parametrize = { { ".bare" }, { ".git" } } })

T["a bare repository"]["is reused at its default branch worktree, left on its branch without fetching"] = function(
	git_dir
)
	child.lua(
		[[
		init_bare(..., "git@github.com:me/sample.git")
		local main = add_worktree("main")
		git_run("-C", main, "symbolic-ref", "HEAD", "refs/heads/other")
		local before = git_run("-C", main, "status", "--porcelain", "--branch")
		clone("me/sample")
		assert_reused(main)
		assert(git_run("-C", main, "status", "--porcelain", "--branch") == before)
		assert(vim.deep_equal(calls, {
			"git --git-dir " .. root .. "/.git remote get-url origin",
			"gh repo view me/sample --json url,defaultBranchRef -q .url, .defaultBranchRef.name",
			"gh repo view github.com/me/sample --json url,defaultBranchRef -q .url, .defaultBranchRef.name",
			"git --git-dir " .. root .. "/.git rev-parse --path-format=absolute --is-bare-repository",
			"git --git-dir " .. root .. "/.git rev-parse --path-format=absolute --git-common-dir",
			"git --git-dir " .. main .. "/.git rev-parse --path-format=absolute --git-common-dir",
		}), vim.inspect(calls))
	]],
		{ git_dir }
	)
end

T["a bare repository"]["is reused at the GitHub default branch, else at the first configured one"] = MiniTest.new_set({
	parametrize = {
		{ "trunk", { "trunk" }, "trunk" },
		{ "master", { "main", "master" }, "master" },
		{ "trunk", { "master", "main" }, "main" },
		{ "", { "master" }, "master" },
	},
})

T["a bare repository"]["is reused at the GitHub default branch, else at the first configured one"]["for worktrees"] = function(
	git_dir,
	github_default,
	worktrees,
	expected
)
	child.lua(
		[[
		local git_dir, github_default, worktrees, expected = ...
		default_branch = github_default
		init_bare(git_dir, "git@github.com:me/sample.git")
		for _, branch in ipairs(worktrees) do
			add_worktree(branch)
		end
		clone("me/sample")
		assert_reused(vim.fs.joinpath(root, expected))
	]],
		{ git_dir, github_default, worktrees, expected }
	)
end

T["a bare repository"]["is reused at a worktree reached through a symlink"] = function(git_dir)
	child.lua(
		[[
		local target = vim.fs.joinpath(projects, "target")
		vim.fn.mkdir(target)
		vim.uv.fs_symlink(target, root)
		init_bare(..., "git@github.com:me/sample.git")
		add_worktree("master")
		clone("me/sample")
		assert_reused(vim.fs.joinpath(root, "master"))
	]],
		{ git_dir }
	)
end

T["a bare repository"]["is refused when its origin is another repository"] = function(git_dir)
	child.lua(
		[[
		init_bare(..., "git@github.com:other/sample.git")
		add_worktree("main")
		clone("me/sample")
		assert_refused("its origin is https://github.com/other/sample")
	]],
		{ git_dir }
	)
end

T["a bare repository"]["is refused without a default branch worktree of its own"] = function(git_dir)
	child.lua(
		[[
		init_bare(..., "git@github.com:me/sample.git")
		default_branch = "trunk"
		add_worktree("feature")
		vim.fn.mkdir(vim.fs.joinpath(root, "trunk"))
		vim.fn.mkdir(vim.fs.joinpath(root, "main"))
		vim.fn.system({ "git", "init", "-q", vim.fs.joinpath(root, "master") })
		clone("me/sample")
		assert_refused("it is bare, without a worktree for a default branch")
	]],
		{ git_dir }
	)
end

T["reuses the repository named by a browser URL, trailing slashes or a .git suffix"] = MiniTest.new_set({
	parametrize = {
		{ "https://github.com/me/sample.git" },
		{ "git@github.com:me/sample.git" },
		{ "https://github.com/me/sample/" },
		{ "https://github.com/me/sample.git/" },
		{ "me/sample/" },
		{ "me/sample.git" },
		{ "me/sample.git//" },
		{ "https://github.com/me/sample/tree/main" },
	},
})

T["reuses the repository named by a browser URL, trailing slashes or a .git suffix"]["for request"] = function(request)
	child.lua(
		[[
		init("git@github.com:me/sample.git")
		clone(...)
		assert_reused()
		assert(not vim.uv.fs_stat(root .. ".git"))
	]],
		{ request }
	)
end

T["clones into the default branch directory when there is no repository"] = MiniTest.new_set({
	parametrize = {
		{ "me/sample", "me/sample" },
		{ "me/sample/", "me/sample" },
		{ "me/sample.git", "me/sample" },
		{ "https://github.com/me/sample.git", "https://github.com/me/sample" },
		{ "https://github.com/me/sample.git/", "https://github.com/me/sample" },
		{ "git@github.com:me/sample.git", "git@github.com:me/sample" },
		{ "https://github.com/me/sample/tree/main", "https://github.com/me/sample" },
		{ "https://github.com/me/sample/blob/main/lua/init.lua#L3", "https://github.com/me/sample" },
		{ "https://github.com/me/sample/pulls?q=is%3Aopen+head%3Ame/topic", "https://github.com/me/sample" },
		{ "https://github.com/me/sample?tab=readme-ov-file", "https://github.com/me/sample" },
		{ "https://github.com/me/sample#readme", "https://github.com/me/sample" },
		{ "https://github.com/me/sample/#readme", "https://github.com/me/sample" },
		{ "  me/sample  ", "me/sample" },
		{ "me/sample.git \n", "me/sample" },
		{ "\thttps://github.com/me/sample/ ", "https://github.com/me/sample" },
		{ " https://github.com/me/sample/tree/main ", "https://github.com/me/sample" },
		{ "https://www.github.com/me/sample/tree/main", "https://www.github.com/me/sample" },
	},
})

T["clones into the default branch directory when there is no repository"]["for request"] = function(request, repo)
	child.lua(
		[[
		local request, repo = ...
		clone(request)
		local checkout = vim.fs.joinpath(root, "main")
		assert(vim.api.nvim_buf_get_name(0) == vim.fs.joinpath(checkout, "README.md"))
		assert(#notifications == 0, vim.inspect(notifications))
		assert(vim.deep_equal(calls, {
			"gh repo view " .. repo .. " --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo clone " .. repo .. " " .. checkout,
		}), vim.inspect(calls))
	]],
		{ request, repo }
	)
end

T["leaves the URL of a page on another host uncut"] = MiniTest.new_set({
	parametrize = {
		{ "https://gist.github.com/me/0123abcd/revisions", "revisions" },
		{ "https://github.example.com/me/sample/tree/main", "main" },
		{ "https://githubXcom/me/sample/tree/main", "main" },
		{ "https://wwwXgithub.com/me/sample/tree/main", "main" },
		{ "https://github.com.evil.org/me/sample/tree/main", "main" },
		{ "https://www.github.com.evil.org/me/sample/tree/main", "main" },
	},
})

T["leaves the URL of a page on another host uncut"]["for request"] = function(request, name)
	child.lua(
		[[
		local request, name = ...
		github[request] = request
		clone(request)
		local checkout = vim.fs.joinpath(projects, name, "main")
		assert(vim.deep_equal(calls, {
			"gh repo view " .. request .. " --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo clone " .. request .. " " .. checkout,
		}), vim.inspect(calls))
	]],
		{ request, name }
	)
end

T["refuses a request naming no repository"] = MiniTest.new_set({
	parametrize = { { "octocat/" }, { "https://" }, { "sample/" }, { "/" }, { ".git" } },
})

T["refuses a request naming no repository"]["for request"] = function(request)
	child.lua(
		[[
		local request = ...
		vim.ui.input = function(_, callback) callback(request) end
		require("neoplane.git").clone_github()
		assert(#calls == 0, vim.inspect(calls))
		assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
		assert(notifications[1].message:find(request, 1, true), notifications[1].message)
	]],
		{ request }
	)
end

T["ignores a blank or cancelled request"] = MiniTest.new_set({ parametrize = { { "" }, { "  " }, { vim.NIL } } })

T["ignores a blank or cancelled request"]["for request"] = function(request)
	child.lua(
		[[
		local request = ...
		vim.ui.input = function(_, callback) callback(request ~= vim.NIL and request or nil) end
		require("neoplane.git").clone_github()
		assert(#calls == 0, vim.inspect(calls))
		assert(#notifications == 0, vim.inspect(notifications))
	]],
		{ request }
	)
end

T["a missing repository opens nothing, and is only offered without a default checkout"] = MiniTest.new_set({
	parametrize = { { false }, { true } },
})

T["a missing repository opens nothing, and is only offered without a default checkout"]["for checkout presence"] = function(
	existing
)
	child.lua(
		[[
		local existing = ...
		if existing then
			local checkout = vim.fs.joinpath(root, "main")
			vim.fn.mkdir(checkout, "p")
			vim.fn.writefile({ "existing" }, vim.fs.joinpath(checkout, "README.md"))
		end
		github["me/sample"] = nil
		clone("me/sample", "n")
		assert(vim.deep_equal(calls, {
			"gh repo view me/sample --json defaultBranchRef -q .defaultBranchRef.name",
		}), vim.inspect(calls))
		assert(#prompts == (existing and 0 or 1), vim.inspect(prompts))
		assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
		assert(notifications[1].message == "Failed to look up repo me/sample: Could not resolve to a Repository", notifications[1].message)
		assert(vim.api.nvim_buf_get_name(0) == "", vim.api.nvim_buf_get_name(0))
		assert((vim.uv.fs_stat(root) ~= nil) == existing)
		if existing then
			assert(vim.deep_equal(vim.fn.readfile(vim.fs.joinpath(root, "main", "README.md")), { "existing" }))
		end
	]],
		{ existing }
	)
end

T["opens an existing default branch directory"] = function()
	child.lua([[
		local checkout = vim.fs.joinpath(root, "main")
		vim.fn.mkdir(checkout, "p")
		vim.fn.writefile({ "existing" }, vim.fs.joinpath(checkout, "README.md"))
		clone("me/sample")
		assert(vim.api.nvim_buf_get_name(0) == vim.fs.joinpath(checkout, "README.md"))
		assert(#notifications == 0, vim.inspect(notifications))
		assert_nothing_cloned()
	]])
end

return T
