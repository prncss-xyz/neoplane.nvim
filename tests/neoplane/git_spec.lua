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
				failing, holding, held = nil, nil, {}
				lookup_error = "error connecting to api.github.com\n"
				notifications, prompts, answer = {}, {}, nil
				vim.ui.input = function(opts, callback)
					table.insert(prompts, opts.prompt)
					callback(answer)
				end
				vim.notify = function(message) table.insert(notifications, message) end
				real_system = vim.system
				vim.system = function(command, opts, callback)
					if command[1] ~= "gh" and command[1] ~= "git" then
						return real_system(command, opts, callback)
					end
					table.insert(calls, table.concat(command, " "))
					local code, stdout, stderr = 0, "", ""
					if command[1] == "gh" and command[3] == "view" then
						code, stdout = upstream and 0 or 1, upstream or ""
						stderr = upstream and "" or lookup_error
					elseif command[1] == "gh" and command[3] == "clone" then
						vim.fn.mkdir(command[5], "p")
					end
					local line = calls[#calls]
					local function finish()
						if failing and line:find(failing, 1, true) then
							code, stderr = 1, "refused"
						end
						callback({ code = code, stdout = stdout, stderr = stderr })
					end
					if holding and line:find(holding, 1, true) then
						return table.insert(held, finish)
					end
					finish()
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
				results = {}
				function start(name, method, arg)
					git[method](arg, function(result)
						assert(results[name] == nil, name)
						results[name] = { result }
					end)
				end
				function await(count)
					assert(vim.wait(1000, function() return vim.tbl_count(results) == count end), vim.inspect(results))
				end
				function await_held(wanted)
					assert(vim.wait(1000, function() return #held == wanted end), vim.inspect(calls))
				end
				function count(pattern)
					return #vim.tbl_filter(function(call) return call:find(pattern, 1, true) ~= nil end, calls)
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

T["an existing empty upstream is cloned and given an initial commit"] = function()
	child.lua([[
		upstream = ""
		local checkout = vim.fs.joinpath(projects, "sample", "main")
		assert(ensure("sample") == checkout)
		assert(vim.deep_equal(calls, {
			"gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo clone sample " .. checkout,
			"git -C " .. checkout .. " symbolic-ref HEAD refs/heads/main",
			"git -C " .. checkout .. " commit --allow-empty -m chore: initial commit",
			"git -C " .. checkout .. " push -u origin main",
		}), vim.inspect(calls))
		assert(#prompts == 0, vim.inspect(prompts))
		assert(#notifications == 0, vim.inspect(notifications))
	]])
end

T["a failed lookup fails project and worktree preparation without prompting"] = function()
	child.lua([[
		assert(ensure("sample") == nil)
		local done, ok = false, nil
		git.ensure_worktree(vim.fs.joinpath(projects, "sample", "feature"), function(result) done, ok = true, result end)
		assert(vim.wait(1000, function() return done end))
		assert(ok == false)
		local view = "gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name"
		assert(vim.deep_equal(calls, { view, view }), vim.inspect(calls))
		assert(#prompts == 0, vim.inspect(prompts))
		assert(vim.deep_equal(notifications, {
			"Failed to look up repo sample: error connecting to api.github.com",
			"Failed to look up repo sample: error connecting to api.github.com",
		}), vim.inspect(notifications))
		assert(not vim.uv.fs_stat(vim.fs.joinpath(projects, "sample")))
	]])
end

local missing = "GraphQL: Could not resolve to a Repository with the name 'me/sample'. (repository)"
local question = "Create public GitHub repository sample? [y/N]: "

T["a missing repository is created once confirmed, then cloned and given an initial commit"] = function()
	child.lua(
		[[
		local missing, question = ...
		lookup_error, answer = missing, "y"
		local checkout = vim.fs.joinpath(projects, "sample", "main")
		local done, ok = false, nil
		git.ensure_worktree(vim.fs.joinpath(projects, "sample", "feature"), function(result) done, ok = true, result end)
		assert(vim.wait(1000, function() return done end))
		assert(ok, vim.inspect(notifications))
		assert(vim.deep_equal(vim.list_slice(calls, 1, 6), {
			"gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo create sample --public",
			"gh repo clone sample " .. checkout,
			"git -C " .. checkout .. " symbolic-ref HEAD refs/heads/main",
			"git -C " .. checkout .. " commit --allow-empty -m chore: initial commit",
			"git -C " .. checkout .. " push -u origin main",
		}), vim.inspect(calls))
		assert(count("worktree add") == 1, vim.inspect(calls))
		assert(vim.deep_equal(prompts, { question }), vim.inspect(prompts))
		assert(#notifications == 0, vim.inspect(notifications))
	]],
		{ missing, question }
	)
end

T["declining or dismissing creation creates nothing"] = MiniTest.new_set({
	parametrize = { { "n" }, { "" }, { "yes" }, { vim.NIL } },
})

T["declining or dismissing creation creates nothing"]["for answer"] = function(reply)
	child.lua(
		[[
		local missing, question, reply = ...
		lookup_error, answer = missing, reply ~= vim.NIL and reply or nil
		assert(ensure("sample") == nil)
		assert(vim.deep_equal(calls, { "gh repo view sample --json defaultBranchRef -q .defaultBranchRef.name" }))
		assert(vim.deep_equal(prompts, { question }), vim.inspect(prompts))
		assert(vim.deep_equal(notifications, { "Failed to look up repo sample: " .. missing }), vim.inspect(notifications))
		assert(not vim.uv.fs_stat(vim.fs.joinpath(projects, "sample")))
	]],
		{ missing, question, reply }
	)
end

T["overlapping requests share one prompt and one creation"] = MiniTest.new_set({
	parametrize = { { true, true }, { false, true }, { true, false }, { false, false } },
}, {
	test = function(clone_first, succeeds)
		child.lua(
			[=[
			local missing, question, clone_first, succeeds = ...
			lookup_error, failing = missing, not succeeds and "gh repo create" or nil
			local confirm
			vim.ui.input = function(opts, callback)
				if not vim.endswith(opts.prompt, "[y/N]: ") then
					return callback("sample")
				end
				table.insert(prompts, opts.prompt)
				confirm = callback
			end
			local shown = {}
			package.loaded["neoplane.helpers.file_windows"] = { show = function(path) table.insert(shown, path) end }
			local function project() start("project", "ensure_project", "sample") end
			if clone_first then git.clone_github() else project() end
			assert(vim.wait(1000, function() return confirm ~= nil end))
			if clone_first then project() else git.clone_github() end
			start("worktree", "ensure_worktree", vim.fs.joinpath(projects, "sample", "feature"))
			assert(vim.tbl_isempty(results) and count("gh repo create") == 0, vim.inspect(calls))
			confirm("y")
			await(2)
			assert(vim.wait(1000, function() return not succeeds or #shown == 1 end))
			assert(results.worktree[1] == succeeds, vim.inspect(results))
			assert(results.project[1] == (succeeds and vim.fs.joinpath(projects, "sample", "main") or nil))
			assert(#shown == (succeeds and 1 or 0), vim.inspect(shown))
			assert(vim.deep_equal(prompts, { question }), vim.inspect(prompts))
			assert(count("gh repo view") == 1 and count("gh repo create") == 1, vim.inspect(calls))
			assert(count("gh repo clone") == (succeeds and 1 or 0), vim.inspect(calls))
			assert(vim.deep_equal(notifications, succeeds and {} or { "Failed to create repo sample: refused" }),
				vim.inspect(notifications))
		]=],
			{ missing, question, clone_first, succeeds }
		)
	end,
})

T["a default checkout that appears while creation is asked about is used instead"] = function()
	child.lua(
		[[
		lookup_error = ...
		local checkout = vim.fs.joinpath(projects, "sample", "master")
		vim.ui.input = function(_, callback)
			vim.fn.mkdir(checkout, "p")
			callback("y")
		end
		assert(ensure("sample") == checkout)
		assert(count("gh repo create") == 0 and #notifications == 0, vim.inspect(calls))
	]],
		{ missing }
	)
end

T["closing the creation prompt unanswered declines, and a later start asks again"] = function()
	child.lua(
		[[
		lookup_error = ...
		local window
		vim.ui.input = function(opts)
			table.insert(prompts, opts.prompt)
			window = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, { split = "below" })
		end
		for attempt = 1, 2 do
			results = {}
			start("first", "ensure_project", "sample")
			start("joined", "ensure_project", "sample")
			assert(vim.wait(1000, function() return #prompts == attempt end))
			vim.api.nvim_win_close(window, true)
			await(2)
			assert(results.first[1] == nil and results.joined[1] == nil)
		end
		assert(count("gh repo create") == 0 and #notifications == 2, vim.inspect(calls))
	]],
		{ missing }
	)
end

T["a project that became a repository while creation was asked about is not created"] = function()
	child.lua(
		[[
		lookup_error = ...
		local repo_dir = vim.fs.joinpath(projects, "sample")
		vim.ui.input = function(_, callback)
			vim.fn.mkdir(vim.fs.joinpath(repo_dir, ".git"), "p")
			callback("y")
		end
		assert(ensure("sample") == nil)
		assert(count("gh repo create") == 0 and count("gh repo clone") == 0, vim.inspect(calls))
		assert(vim.deep_equal(notifications, { "Cannot create sample: " .. repo_dir .. " is already a repository" }),
			vim.inspect(notifications))
	]],
		{ missing }
	)
end

T["creation is offered only for a creatable name"] = MiniTest.new_set({
	parametrize = {
		{ "me/My.repo_x-1", true },
		{ "https://github.com/me/sample.git", true },
		{ "git@github.com:me/sample.git", true },
		{ "me/sam ple", false },
		{ "https://github.com/me/sam~ple.git", false },
		{ "git@github.com:me/sample!", false },
		{ "caf\u{e9}", false },
		{ "me/sample.GIT", false },
		{ "sample.Git", false },
		{ "https://github.com/me/sample.GIT", false },
		{ "https://github.com/me/sample.gIt/", false },
		{ "git@github.com:me/sample.GIT", false },
	},
})

T["creation is offered only for a creatable name"]["for remote"] = function(remote, offered)
	child.lua(
		[[
		local missing, remote, offered = ...
		lookup_error, answer = missing, "n"
		vim.fn.writefile(
			{ "---", "remote: " .. vim.json.encode(remote), "---" },
			vim.fs.joinpath(artifacts, "sample", "index.md")
		)
		assert(ensure("sample") == nil)
		assert(#prompts == (offered and 1 or 0), vim.inspect(prompts))
		assert(vim.deep_equal(notifications, { "Failed to look up repo " .. remote .. ": " .. missing }),
			vim.inspect(notifications))
	]],
		{ missing, remote, offered }
	)
end

T["a .git suffix of a shorthand remote is dropped before gh sees it"] = MiniTest.new_set({
	parametrize = { { "me/sample.git", "me/sample" }, { "sample.git", "sample" } },
})

T["a .git suffix of a shorthand remote is dropped before gh sees it"]["for remote"] = function(remote, name)
	child.lua(
		[[
		local missing, remote, name = ...
		lookup_error, answer = missing, "y"
		vim.fn.writefile({ "---", "remote: " .. remote, "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
		local checkout = vim.fs.joinpath(projects, "sample", "main")
		assert(ensure("sample") == checkout)
		assert(vim.deep_equal(vim.list_slice(calls, 1, 3), {
			"gh repo view " .. name .. " --json defaultBranchRef -q .defaultBranchRef.name",
			"gh repo create " .. name .. " --public",
			"gh repo clone " .. name .. " " .. checkout,
		}), vim.inspect(calls))
		assert(vim.deep_equal(prompts, { "Create public GitHub repository " .. name .. "? [y/N]: " }), vim.inspect(prompts))
	]],
		{ missing, remote, name }
	)
end

T["clone and project share an overlapping acquisition"] = MiniTest.new_set({
	parametrize = { { true, true }, { false, true }, { true, false }, { false, false } },
}, {
	test = function(clone_first, succeeds)
		child.lua(
			[=[
			local clone_first, succeeds = ...
			upstream, holding, answer = succeeds and "main" or nil, "gh repo view", "sample"
			local shown = {}
			package.loaded["neoplane.helpers.file_windows"] = { show = function(path) table.insert(shown, path) end }
			local function clone() git.clone_github() end
			local function project() start("project", "ensure_project", "sample") end
			if clone_first then clone() else project() end
			await_held(1)
			if clone_first then project() else clone() end
			assert(#held == 1 and count("gh repo view") == 1, vim.inspect(calls))
			held[1]()
			await(1)
			assert(vim.wait(1000, function() return not succeeds or #shown == 1 end))
			local checkout = vim.fs.joinpath(projects, "sample", "main")
			assert(results.project[1] == (succeeds and checkout or nil), vim.inspect(results))
			assert(#shown == (succeeds and 1 or 0), vim.inspect(shown))
			assert(count("gh repo clone") == (succeeds and 1 or 0), vim.inspect(calls))
			assert(#notifications == (succeeds and 0 or 1), vim.inspect(notifications))
		]=],
			{ clone_first, succeeds }
		)
	end,
})

T["divergent overlapping repositories fail the later request"] = MiniTest.new_set({
	parametrize = { { true }, { false } },
}, {
	test = function(clone_first)
		child.lua(
			[=[
			local clone_first = ...
			vim.fn.writefile({ "---", "remote: other/sample", "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
			upstream, holding, answer = "main", "gh repo view", "me/sample"
			local shown = {}
			package.loaded["neoplane.helpers.file_windows"] = { show = function(path) table.insert(shown, path) end }
			local function clone() git.clone_github() end
			local function project() start("project", "ensure_project", "sample") end
			if clone_first then clone() else project() end
			await_held(1)
			if clone_first then project() else clone() end
			assert(#held == 1 and count("gh repo view") == 1, vim.inspect(calls))
			assert(#notifications == 1 and notifications[1]:find("other/sample", 1, true)
				and notifications[1]:find("me/sample", 1, true), vim.inspect(notifications))
			held[1]()
			await(1)
			assert(vim.wait(1000, function() return not clone_first or #shown == 1 end))
			assert((results.project[1] == nil) == clone_first, vim.inspect(results))
			assert(#shown == (clone_first and 1 or 0), vim.inspect(shown))
			assert(count("gh repo clone") == 1, vim.inspect(calls))
		]=],
			{ clone_first }
		)
	end,
})

T["clone requests and a project share normalized repository forms through the initial push"] = function()
	child.lua([=[
		vim.fn.writefile({ "---", "remote: me/sample", "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
		upstream, holding, answer = "", " push ", "https://github.com/me/sample.git"
		local shown = {}
		package.loaded["neoplane.helpers.file_windows"] = { show = function(path) table.insert(shown, path) end }
		git.clone_github()
		await_held(1)
		start("project", "ensure_project", "sample")
		answer = "https://GITHUB.COM/ME/sample"
		git.clone_github()
		assert(vim.tbl_isempty(results) and #shown == 0, vim.inspect(results))
		held[1]()
		await(1)
		assert(vim.wait(1000, function() return #shown == 2 end), vim.inspect(shown))
		assert(results.project[1] == vim.fs.joinpath(projects, "sample", "main"))
		assert(count("gh repo view") == 1 and count("gh repo clone") == 1 and count(" push ") == 1, vim.inspect(calls))
		assert(#notifications == 0, vim.inspect(notifications))
	]=])
end

T["a worktree joining a clone checks its repository and shares its outcome"] = MiniTest.new_set({
	parametrize = {
		{ "gh repo clone", true, true },
		{ "gh repo clone", true, false },
		{ "gh repo clone", false, true },
		{ " push ", true, true },
		{ " push ", true, false },
		{ " push ", false, true },
	},
}, {
	test = function(phase, matches, succeeds)
		child.lua(
			[=[
			local phase, matches, succeeds = ...
			local remote = matches and "me/sample" or "other/sample"
			vim.fn.writefile({ "---", "remote: " .. remote, "---" }, vim.fs.joinpath(artifacts, "sample", "index.md"))
			upstream, holding, answer = "", phase, "me/sample"
			if not succeeds then failing = phase end
			local shown = {}
			package.loaded["neoplane.helpers.file_windows"] = { show = function(path) table.insert(shown, path) end }
			git.clone_github()
			await_held(1)
			start("worktree", "ensure_worktree", vim.fs.joinpath(projects, "sample", "main"))
			if matches then
				assert(results.worktree == nil and #notifications == 0, vim.inspect(results))
			else
				assert(results.worktree[1] == false and #notifications == 1, vim.inspect(results))
				assert(notifications[1]:find("other/sample", 1, true) and notifications[1]:find("me/sample", 1, true))
			end
			held[1]()
			await(1)
			if succeeds then assert(vim.wait(1000, function() return #shown == 1 end)) end
			assert(results.worktree[1] == (matches and succeeds), vim.inspect(results))
			assert(#shown == (succeeds and 1 or 0), vim.inspect(shown))
			assert(#notifications == ((not matches or not succeeds) and 1 or 0), vim.inspect(notifications))
			assert(count("gh repo view") == 1 and count("gh repo clone") == 1, vim.inspect(calls))
		]=],
			{ phase, matches, succeeds }
		)
	end,
})

T["concurrent starts share one lookup and clone"] = function()
	child.lua([=[
		upstream = ""
		for name = 1, 3 do
			start(name, "ensure_project", "sample")
		end
		await(3)
		local checkout = vim.fs.joinpath(projects, "sample", "main")
		for name = 1, 3 do
			assert(results[name][1] == checkout, vim.inspect(results))
		end
		assert(count("gh repo view") == 1 and count("gh repo clone") == 1 and count(" push ") == 1, vim.inspect(calls))
		assert(#notifications == 0, vim.inspect(notifications))
	]=])
end

T["concurrent starts all fail with the shared attempt"] = MiniTest.new_set({
	parametrize = { { "gh repo view" }, { "gh repo clone" }, { " push " } },
}, {
	test = function(command)
		child.lua(
			[=[
			upstream, failing = "", ...
			start("project", "ensure_project", "sample")
			start("default", "ensure_worktree", vim.fs.joinpath(projects, "sample", "main"))
			start("feature", "ensure_worktree", vim.fs.joinpath(projects, "sample", "feature"))
			await(3)
			assert(results.project[1] == nil, vim.inspect(results))
			assert(results.default[1] == false and results.feature[1] == false, vim.inspect(results))
			assert(count("gh repo view") == 1, vim.inspect(calls))
			assert(#notifications == 1, vim.inspect(notifications))
			assert(count("worktree add") == 0, vim.inspect(calls))
		]=],
			{ command }
		)
	end,
})

T["a start arriving during the clone waits for its outcome"] = function()
	child.lua([=[
		upstream, holding, failing = "", " push ", " push "
		local main = vim.fs.joinpath(projects, "sample", "main")
		start("first", "ensure_project", "sample")
		await_held(1)
		assert(vim.uv.fs_stat(main))
		start("project", "ensure_project", "sample")
		start("default", "ensure_worktree", main)
		assert(vim.tbl_isempty(results), vim.inspect(results))
		held[1]()
		await(3)
		assert(results.first[1] == nil and results.project[1] == nil, vim.inspect(results))
		assert(results.default[1] == false, vim.inspect(results))
	]=])
end

T["an existing worktree does not wait for another start's attempt"] = function()
	child.lua([=[
		holding = "gh repo view"
		local develop = vim.fs.joinpath(projects, "sample", "develop")
		local feature = vim.fs.joinpath(projects, "sample", "feature")
		vim.fn.mkdir(develop, "p")
		vim.fn.mkdir(feature, "p")
		start("new", "ensure_worktree", vim.fs.joinpath(projects, "sample", "new"))
		await_held(1)
		start("develop", "ensure_worktree", develop)
		start("feature", "ensure_worktree", feature)
		assert(results.develop and results.develop[1] == true, vim.inspect(results))
		assert(results.feature and results.feature[1] == true, vim.inspect(results))
		assert(results.new == nil, vim.inspect(results))
		held[1]()
		await(3)
		assert(results.new[1] == false, vim.inspect(results))
	]=])
end

T["a default checkout that appears during a lookup is used at once"] = function()
	child.lua([=[
		holding = "gh repo view"
		start("first", "ensure_project", "sample")
		await_held(1)
		local main = vim.fs.joinpath(projects, "sample", "main")
		vim.fn.mkdir(main, "p")
		start("later", "ensure_project", "sample")
		assert(results.later and results.later[1] == main, vim.inspect(results))
		held[1]()
		await(2)
	]=])
end

T["only the branch being cloned waits, whatever its name"] = function()
	child.lua([=[
		upstream, holding, failing = "develop", "gh repo clone", "gh repo clone"
		local develop = vim.fs.joinpath(projects, "sample", "develop")
		local feature = vim.fs.joinpath(projects, "sample", "feature")
		vim.fn.mkdir(feature, "p")
		start("first", "ensure_project", "sample")
		await_held(1)
		assert(vim.uv.fs_stat(develop))
		start("feature", "ensure_worktree", feature)
		assert(results.feature and results.feature[1] == true, vim.inspect(results))
		start("project", "ensure_project", "sample")
		start("develop", "ensure_worktree", develop)
		assert(results.project == nil and results.develop == nil, vim.inspect(results))
		held[1]()
		await(4)
		assert(results.first[1] == nil and results.project[1] == nil, vim.inspect(results))
		assert(results.develop[1] == false, vim.inspect(results))
		assert(count("gh repo view") == 1, vim.inspect(calls))
	]=])
end

T["nothing is remembered after a shared attempt"] = function()
	child.lua([=[
		start(1, "ensure_project", "sample")
		start(2, "ensure_project", "sample")
		await(2)
		upstream = "main"
		assert(ensure("sample") == vim.fs.joinpath(projects, "sample", "main"))
		assert(count("gh repo view") == 2, vim.inspect(calls))
	]=])
end

T["different projects are obtained independently"] = function()
	child.lua([=[
		upstream = "main"
		start("sample", "ensure_project", "sample")
		start("other", "ensure_project", "other")
		await(2)
		assert(results.sample[1] == vim.fs.joinpath(projects, "sample", "main"), vim.inspect(results))
		assert(results.other[1] == vim.fs.joinpath(projects, "other", "main"), vim.inspect(results))
		assert(count("gh repo view") == 2 and count("gh repo clone") == 2, vim.inspect(calls))
	]=])
end

T["a new worktree starts at the local default branch tip"] = function()
	child.lua([[
		vim.system = real_system
		local main = vim.fs.joinpath(projects, "sample", "main")
		local remote = vim.fs.joinpath(vim.fs.dirname(projects), "remote.git")
		vim.fn.mkdir(main, "p")
		local function run(...)
			local result = vim.system({ "git", "-C", main, ... }, { text = true }):wait()
			assert(result.code == 0, result.stderr)
			return vim.trim(result.stdout)
		end
		run("init", "--bare", "--initial-branch=main", remote)
		run("init", "--initial-branch=main")
		run("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "published")
		run("remote", "add", "origin", remote)
		run("push", "origin", "main")
		run("tag", "main", "refs/remotes/origin/main")
		run("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "local only")

		local feature = vim.fs.joinpath(projects, "sample", "feature")
		start("feature", "ensure_worktree", feature)
		await(1)
		assert(results.feature[1] == true, vim.inspect(notifications))
		assert(run("rev-parse", "refs/heads/feature") == run("rev-parse", "refs/heads/main"))
	]])
end

T["concurrent starts add each wanted worktree once"] = function()
	child.lua([=[
		upstream, holding = "main", "worktree add"
		local feature = vim.fs.joinpath(projects, "sample", "feature")
		start("first", "ensure_worktree", feature)
		start("same", "ensure_worktree", feature)
		start("other", "ensure_worktree", vim.fs.joinpath(projects, "sample", "other"))
		await_held(2)
		vim.fn.mkdir(feature, "p")
		start("late", "ensure_worktree", feature)
		vim.wait(50)
		assert(vim.tbl_isempty(results), vim.inspect(results))
		for _, finish in ipairs(held) do
			finish()
		end
		await(4)
		for name, result in pairs(results) do
			assert(result[1] == true, name)
		end
		assert(count("gh repo clone") == 1 and count("worktree add") == 2, vim.inspect(calls))
	]=])
end

T["a raising callback leaves no start waiting"] = MiniTest.new_set({ parametrize = { { 1 }, { 2 } } }, {
	test = function(raising)
		child.lua(
			[=[
			local raising = ...
			upstream = "main"
			local reached = {}
			for name = 1, 3 do
				git.ensure_project("sample", function()
					reached[name] = true
					assert(name ~= raising, "raised by a callback")
				end)
			end
			assert(vim.wait(1000, function() return vim.tbl_count(reached) == 3 end), vim.inspect(reached))
			assert(vim.v.errmsg:find("raised by a callback", 1, true), vim.v.errmsg)
			assert(count("gh repo clone") == 1, vim.inspect(calls))
		]=],
			{ raising }
		)
	end,
})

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
		assert(ensure("sample") == nil)
		assert(#prompts == 0, vim.inspect(prompts))
		assert(#notifications == 1, vim.inspect(notifications))
		assert(notifications[1]:find("look up.*ENOENT.*'gh'"), notifications[1])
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

T.remove_clean_worktree = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([[
				vim.system = real_system
				vim.env.GIT_CONFIG_GLOBAL = "/dev/null"
				function git_cli(cwd, ...)
					local output = vim.fn.system({ "git", "-C", cwd, "-c", "user.name=test", "-c", "user.email=test@example.test", ... })
					assert(vim.v.shell_error == 0, output)
					return vim.trim(output)
				end
				function write(path, text)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					assert(vim.fn.writefile({ text }, path) == 0)
				end
				main = vim.fs.joinpath(projects, "sample", "main")
				worktree = vim.fs.joinpath(projects, "sample", "linked tree")
				write(main .. "/.gitignore", "ignored.txt")
				write(main .. "/deep/tracked.txt", "base")
				git_cli(main, "init", "-qb", "main")
				git_cli(main, "add", ".")
				git_cli(main, "commit", "-qm", "base")
				git_cli(main, "worktree", "add", "-qb", "topic", worktree)
				vacated, successes = {}, {}
				package.loaded["neoplane.terms"] = {
					kill_in_dir = function(path) table.insert(vacated, path) end,
					panel_history = { filter = function() return {} end },
				}
				package.loaded["neoplane.helpers.confirm"] = function() error("Unexpected confirmation") end
				function show_unmodifiable_panel()
					local panel = vim.api.nvim_create_buf(false, true)
					vim.api.nvim_win_set_buf(0, panel)
					vim.api.nvim_buf_set_lines(panel, 0, -1, false, { "panel" })
					vim.bo[panel].modifiable = false
				end
				function use_real_terms()
					local config = require("neoplane.config")
					config.middlewares, config.commands, config.agents = {}, {}, {}
					config.on_status = function() end
					package.loaded["neoplane.terms"] = nil
					return require("neoplane.terms")
				end
				function remove(path)
					git.remove_clean_worktree(path, function(removed) table.insert(successes, removed) end)
				end
				function attempted_removal(path)
					local attempted = false
					vim.system = function(command, ...)
						if command[1] == "git" and vim.tbl_contains(command, "worktree") and vim.tbl_contains(command, "remove") then
							attempted = true
						end
						return real_system(command, ...)
					end
					remove(path)
					vim.system = real_system
					return attempted
				end
				function assert_kept(path)
					assert(vim.uv.fs_stat(path), path)
					assert(#vacated == 0 and #successes == 0 and #prompts == 0 and #notifications == 0, vim.inspect({ vacated, successes, prompts, notifications }))
				end
				function await_removal(path)
					assert(vim.wait(1000, function() return #successes > 0 end), vim.inspect(notifications))
					assert(vim.deep_equal(vacated, { path }) and vim.deep_equal(successes, { path }))
					assert(not vim.uv.fs_stat(path) and #prompts == 0 and #notifications == 0)
				end
				cancellation = vim.fs.joinpath(artifacts, "sample", "misc", "example task", "cancellation.md")
			]])
		end,
	},
})

T.remove_clean_worktree["removes the checkout for a direct file when its HEAD is an ancestor of the default branch"] = function()
	child.lua([[
		git_cli(main, "commit", "--allow-empty", "-qm", "default advanced")
		write(worktree .. "/ignored.txt", "disposable")
		vim.cmd.cd(vim.fn.fnameescape(worktree))
		vim.cmd.edit("deep/tracked.txt")
		local was_open = vim.api.nvim_get_current_buf()
		remove("deep/tracked.txt")
		await_removal(worktree)
		assert(not vim.api.nvim_buf_is_valid(was_open) and vim.fn.getcwd() == vim.fs.dirname(worktree))
		assert(git_cli(main, "rev-parse", "topic") ~= git_cli(main, "rev-parse", "main"))
	]])
end

T.remove_clean_worktree["uses the checkout linked to the cancellation artifact"] = function()
	child.lua([[
		write(cancellation, "cancelled")
		local paths = require("neoplane.terms.artifacts.paths")
		local other = vim.fs.joinpath(projects, "sample", "not-associated")
		git_cli(main, "worktree", "add", "-qb", "other", other)
		paths.link(worktree, vim.fs.dirname(cancellation), cancellation)
		assert(vim.deep_equal(paths.checkouts(cancellation), { worktree }))
		remove(cancellation)
		await_removal(worktree)
		assert(vim.uv.fs_stat(other) and vim.fn.filereadable(cancellation) == 1)
	]])
end

T.remove_clean_worktree["resolves both spellings of an artifact under a symlinked artifacts root"] = MiniTest.new_set({
	parametrize = { { "configured" }, { "real" } },
}, {
	test = function(spelling)
		child.lua(
			[[
			local spelling = ...
			local holding_artifacts = vim.fn.tempname()
			git_cli(main, "worktree", "add", "-qb", "holding-artifacts", holding_artifacts)
			local real_root = holding_artifacts .. "/records"
			local relative = "/sample/misc/example task/cancellation.md"
			write(real_root .. relative, "cancelled")
			local configured_root = vim.fn.tempname()
			assert(vim.uv.fs_symlink(real_root, configured_root))
			package.loaded["neoplane.config"].dirs.artifacts = configured_root
			local source = configured_root .. relative
			require("neoplane.terms.artifacts.paths").link(worktree, vim.fs.dirname(source), source)

			remove(spelling == "real" and real_root .. relative or source)
			await_removal(worktree)
			assert(vim.fn.filereadable(real_root .. relative) == 1)
		]],
			{ spelling }
		)
	end,
})

T.remove_clean_worktree["leaves ambiguous artifacts and the default fallback alone"] = function()
	child.lua([[
		write(cancellation, "cancelled")
		local paths = require("neoplane.terms.artifacts.paths")
		remove(cancellation)
		assert_kept(main)
		local other = vim.fs.joinpath(projects, "sample", "other")
		git_cli(main, "worktree", "add", "-qb", "other", other)
		paths.link(worktree, vim.fs.dirname(cancellation), cancellation)
		paths.link(other, vim.fs.dirname(cancellation), cancellation)
		assert(#paths.checkouts(cancellation) == 2)
		remove(cancellation)
		assert_kept(worktree)
		assert_kept(other)
	]])
end

T.remove_clean_worktree["leaves unverifiable and non-removable checkouts untouched"] = MiniTest.new_set({
	parametrize = {
		{ "unstaged" },
		{ "staged" },
		{ "hidden untracked" },
		{ "unique commits" },
		{ "missing default" },
		{ "unsaved" },
		{ "main" },
		{ "linked default" },
		{ "locked" },
		{ "assume unchanged" },
		{ "skip worktree" },
		{ "populated submodule" },
		{ "outside Git" },
	},
}, {
	test = function(reason)
		child.lua(
			[[
			local reason = ...
			local path = worktree
			local file = worktree .. "/deep/tracked.txt"
			if reason == "unstaged" or reason == "staged" then
				write(file, "modified")
				if reason == "staged" then git_cli(worktree, "add", file) end
			elseif reason == "hidden untracked" then
				write(worktree .. "/untracked.txt", "keep me")
				git_cli(worktree, "config", "status.showUntrackedFiles", "no")
				assert(git_cli(worktree, "status", "--porcelain") == "")
			elseif reason == "unique commits" then
				git_cli(worktree, "commit", "--allow-empty", "-qm", "local")
			elseif reason == "missing default" then
				git_cli(main, "branch", "-m", "trunk")
			elseif reason == "unsaved" then
				vim.cmd.edit(vim.fn.fnameescape(file))
				vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
			elseif reason == "main" then
				git_cli(main, "switch", "-qc", "other")
				path = main
			elseif reason == "linked default" then
				git_cli(main, "switch", "-qc", "other")
				git_cli(worktree, "switch", "-q", "main")
			elseif reason == "locked" then
				git_cli(main, "worktree", "lock", "--reason", "keep this checkout", worktree)
			elseif reason == "assume unchanged" or reason == "skip worktree" then
				git_cli(worktree, "update-index", reason == "assume unchanged" and "--assume-unchanged" or "--skip-worktree", file)
				write(file, "modified")
				assert(git_cli(worktree, "status", "--porcelain") == "")
			elseif reason == "populated submodule" then
				local lib = vim.fs.joinpath(projects, "lib")
				vim.fn.mkdir(lib, "p")
				git_cli(lib, "init", "-qb", "main")
				git_cli(lib, "commit", "--allow-empty", "-qm", "base")
				git_cli(main, "-c", "protocol.file.allow=always", "submodule", "add", "-q", lib, "lib")
				git_cli(main, "commit", "-qam", "submodule")
				git_cli(worktree, "merge", "--ff-only", "main")
				git_cli(worktree, "-c", "protocol.file.allow=always", "submodule", "update", "--init", "--quiet")
				assert(git_cli(worktree, "status", "--porcelain") == "")
			elseif reason == "outside Git" then
				path = projects
			end
			vim.cmd.cd(vim.fn.fnameescape(path))
			local cwd, bufnr = vim.fn.getcwd(), vim.api.nvim_get_current_buf()
			remove(path)
			assert_kept(path)
			assert(vim.fn.getcwd() == cwd and vim.api.nvim_get_current_buf() == bufnr)
			if reason == "unsaved" then assert(vim.bo[bufnr].modified) end
		]],
			{ reason }
		)
	end,
})

T.remove_clean_worktree["keeps an unsaved buffer under a worktree alias, including a new file"] = MiniTest.new_set({
	parametrize = { { "deep/tracked.txt" }, { "new/directory/draft.txt" } },
}, {
	test = function(relative)
		child.lua(
			[[
			local relative = ...
			local alias = vim.fn.tempname()
			vim.fn.mkdir(alias, "p")
			local file = alias .. "/" .. relative
			vim.cmd.edit(vim.fn.fnameescape(file))
			local buffer = vim.api.nvim_get_current_buf()
			-- Keep the original spelling in the buffer name when it becomes a symlink.
			assert(vim.uv.fs_rmdir(alias))
			assert(vim.uv.fs_symlink(worktree, alias))
			vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "keep my changes" })
			assert(vim.api.nvim_buf_get_name(buffer) == file)
			assert(git_cli(worktree, "status", "--porcelain") == "")

			remove(alias)
			assert_kept(worktree)
			assert(vim.api.nvim_get_current_buf() == buffer and vim.bo[buffer].modified)
			assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == "keep my changes")
		]],
			{ relative }
		)
	end,
})

T.remove_clean_worktree["vacates a clean aliased buffer, tab cwd and terminal but keeps an outside terminal"] = function()
	child.lua([[
		local alias = vim.fn.tempname()
		write(alias .. "/deep/tracked.txt", "base")
		vim.cmd.edit(vim.fn.fnameescape(alias .. "/deep/tracked.txt"))
		local buffer = vim.api.nvim_get_current_buf()
		vim.cmd.tcd(vim.fn.fnameescape(alias .. "/deep"))
		assert(vim.uv.fs_rename(alias, vim.fn.tempname()))
		assert(vim.uv.fs_symlink(worktree, alias))
		assert(vim.fn.getcwd(-1, 0) == alias .. "/deep")
		assert(vim.api.nvim_buf_get_name(buffer) == alias .. "/deep/tracked.txt")

		local terms = use_real_terms()
		local killed = {}
		local function terminal(key)
			return terms.panel_history.filter(function(item) return item.key == key end)[1]
		end
		local function start(key, directory)
			terms.start({
				key = key, cwd = directory, cmd = { "sleep", "60" }, hidden = true,
				on_failure = function() killed[key] = (killed[key] or 0) + 1 end,
			})
			assert(vim.wait(1000, function() return terminal(key) ~= nil end), vim.inspect(notifications))
		end
		start("target", alias .. "/deep")
		local outside = vim.fn.tempname()
		vim.fn.mkdir(outside, "p")
		start("outside", outside)
		assert(terminal("target").cwd == alias .. "/deep")

		remove(worktree)
		assert(vim.wait(1000, function() return #successes > 0 and killed.target end), vim.inspect({ successes, killed }))
		assert(vim.deep_equal(successes, { worktree }) and killed.target == 1)
		assert(not vim.uv.fs_stat(worktree) and not terminal("target"))
		assert(terminal("outside") and not killed.outside)
		assert(not vim.api.nvim_buf_is_valid(buffer) and vim.fn.getcwd(-1, 0) == vim.fs.dirname(worktree))
		assert(#notifications == 0 and #prompts == 0)
		terms.kill_in_dir(outside)
		assert(vim.wait(1000, function() return not terminal("outside") end))
	]])
end

T.remove_clean_worktree["keeps a clean rebase paused at the default revision"] = function()
	child.lua([[
		git_cli(worktree, "commit", "--allow-empty", "-qm", "topic commit")
		local editor = vim.fn.tempname()
		vim.fn.writefile({ "#!/bin/sh", "{ echo break; cat \"$1\"; } > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"" }, editor)
		assert(vim.uv.fs_chmod(editor, 448))
		vim.env.GIT_SEQUENCE_EDITOR = editor
		git_cli(worktree, "rebase", "-i", "main")
		assert(git_cli(worktree, "rev-parse", "HEAD") == git_cli(main, "rev-parse", "HEAD"))
		assert(git_cli(worktree, "status", "--porcelain") == "")
		assert(git_cli(worktree, "branch", "--show-current") == "")

		remove(worktree)
		assert_kept(worktree)
		git_cli(worktree, "rebase", "--continue")
		assert(git_cli(worktree, "branch", "--show-current") == "topic")
	]])
end

T.remove_clean_worktree["removes a genuinely clean detached checkout"] = function()
	child.lua([[
		git_cli(worktree, "switch", "--detach", "main")
		remove(worktree)
		await_removal(worktree)
	]])
end

T.remove_clean_worktree["keeps a clean checkout with a pending Git operation"] = MiniTest.new_set({
	parametrize = {
		{ "merge" },
		{ "cherry-pick" },
		{ "revert" },
		{ "cherry-pick sequence" },
		{ "revert sequence" },
		{ "am" },
		{ "bisect" },
	},
}, {
	test = function(operation)
		child.lua(
			[[
			local operation = ...
			local function stops(code, ...)
				local result = real_system({ "git", "-C", worktree, "-c", "user.name=test", "-c", "user.email=test@example.test", ... }):wait()
				assert(result.code == code, vim.inspect(result))
			end
			local marker
			if operation == "bisect" then
				for commit = 1, 4 do
					git_cli(main, "commit", "--allow-empty", "-qm", "bisect history " .. commit)
				end
				git_cli(worktree, "bisect", "start", "main", "main~4")
				marker = "BISECT_START"
			elseif operation == "revert" or operation == "am" then
				git_cli(main, "switch", "-qc", "incoming")
				write(main .. "/deep/tracked.txt", "incoming")
				git_cli(main, "commit", "-qam", "incoming edit")
				git_cli(main, "switch", "main")
				write(main .. "/deep/tracked.txt", "default edit")
				git_cli(main, "commit", "-qam", "default edit")
				git_cli(worktree, "merge", "--ff-only", "main")
				if operation == "am" then
					local patch = git_cli(main, "format-patch", "-1", "-o", vim.fn.tempname(), "incoming")
					stops(128, "am", "--no-3way", patch)
					marker = "rebase-apply/applying"
				else
					stops(1, "revert", "--no-edit", "incoming")
					git_cli(worktree, "checkout", "--ours", "--", "deep/tracked.txt")
					git_cli(worktree, "add", "deep/tracked.txt")
					marker = "REVERT_HEAD"
				end
			else
				git_cli(main, "switch", "-qc", "incoming")
				git_cli(main, "commit", "--allow-empty", "-qm", "first")
				local first = git_cli(main, "rev-parse", "HEAD")
				git_cli(main, "commit", "--allow-empty", "-qm", "second")
				git_cli(main, "switch", "main")
				if operation == "merge" then
					git_cli(worktree, "merge", "--no-ff", "--no-commit", "incoming")
					marker = "MERGE_HEAD"
				elseif operation == "cherry-pick" then
					stops(1, "cherry-pick", first)
					marker = "CHERRY_PICK_HEAD"
				else
					if operation == "cherry-pick sequence" then
						stops(1, "cherry-pick", first, "incoming")
					else
						stops(1, "revert", "--no-edit", first, "incoming")
					end
					git_cli(worktree, "commit", "--allow-empty", "--no-edit")
					git_cli(main, "merge", "--ff-only", "topic")
					marker = "sequencer"
				end
			end
			local git_dir = git_cli(worktree, "rev-parse", "--absolute-git-dir")
			if marker == "sequencer" then
				assert(not vim.uv.fs_stat(git_dir .. "/CHERRY_PICK_HEAD") and not vim.uv.fs_stat(git_dir .. "/REVERT_HEAD"))
			else
				assert(not vim.uv.fs_stat(git_dir .. "/sequencer"))
			end
			assert(vim.uv.fs_stat(git_dir .. "/" .. marker))
			assert(git_cli(worktree, "status", "--porcelain") == "")
			if operation == "bisect" then
				assert(git_cli(worktree, "branch", "--show-current") == "")
				assert(git_cli(worktree, "rev-parse", "HEAD") ~= git_cli(main, "rev-parse", "HEAD"))
				git_cli(worktree, "merge-base", "--is-ancestor", "HEAD", "main")
			else
				assert(git_cli(worktree, "rev-parse", "HEAD") == git_cli(main, "rev-parse", "HEAD"))
			end

			remove(worktree)
			assert_kept(worktree)
			assert(vim.uv.fs_stat(git_dir .. "/" .. marker))
			if operation == "bisect" then
				git_cli(worktree, "bisect", "reset")
				assert(git_cli(worktree, "branch", "--show-current") == "topic")
			end
		]],
			{ operation }
		)
	end,
})

T.remove_clean_worktree["rechecks commits, index flags and linked checkout protections after vacating events"] = MiniTest.new_set(
	{
		parametrize = {
			{ "DirChanged", "unique commit" },
			{ "BufEnter", "unique commit" },
			{ "DirChanged", "hidden tracked edit" },
			{ "DirChanged", "lock" },
			{ "DirChanged", "default branch" },
		},
	},
	{
		test = function(event, change)
			child.lua(
				[[
			local event, change = ...
			if event == "DirChanged" then
				vim.cmd.cd(vim.fn.fnameescape(worktree))
			else
				show_unmodifiable_panel()
			end
			local function setup_change()
				if change == "unique commit" then
					git_cli(worktree, "commit", "--allow-empty", "-qm", "late commit")
				elseif change == "hidden tracked edit" then
					git_cli(worktree, "update-index", "--assume-unchanged", "deep/tracked.txt")
					write(worktree .. "/deep/tracked.txt", "late hidden edit")
				elseif change == "lock" then
					git_cli(main, "worktree", "lock", worktree)
				else
					git_cli(main, "switch", "-qc", "elsewhere")
					git_cli(worktree, "switch", "main")
				end
			end
			vim.api.nvim_create_autocmd(event, { once = true, callback = setup_change })

			assert(not attempted_removal(worktree))
			assert(git_cli(worktree, "status", "--porcelain") == "")
			if change == "unique commit" then
				assert(git_cli(worktree, "rev-list", "--count", "main..HEAD") == "1")
			elseif change == "hidden tracked edit" then
				assert(vim.fn.readfile(worktree .. "/deep/tracked.txt")[1] == "late hidden edit")
			elseif change == "lock" then
				assert(git_cli(worktree, "worktree", "list", "--porcelain"):find("\nlocked", 1, true))
			else
				assert(git_cli(worktree, "branch", "--show-current") == "main")
			end
			assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
		]],
				{ event, change }
			)
		end,
	}
)

T.remove_clean_worktree["keeps a merge started by DirChanged while vacating"] = function()
	child.lua([[
		git_cli(main, "switch", "-qc", "incoming")
		git_cli(main, "commit", "--allow-empty", "-qm", "incoming")
		git_cli(main, "switch", "main")
		vim.cmd.cd(vim.fn.fnameescape(worktree))
		vim.api.nvim_create_autocmd("DirChanged", {
			once = true,
			callback = function() git_cli(worktree, "merge", "--no-ff", "--no-commit", "incoming") end,
		})

		assert(not attempted_removal(worktree))
		assert(git_cli(worktree, "rev-parse", "MERGE_HEAD") == git_cli(main, "rev-parse", "incoming"))
		assert(git_cli(worktree, "status", "--porcelain") == "")
		assert(#successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["keeps edits made by DirChanged while vacating"] = function()
	child.lua([[
		vim.cmd.cd(vim.fn.fnameescape(worktree))
		vim.cmd.edit("deep/tracked.txt")
		local buffer = vim.api.nvim_get_current_buf()
		vim.api.nvim_create_autocmd("DirChanged", {
			once = true,
			callback = function() vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "edited on DirChanged" }) end,
		})

		assert(not attempted_removal(worktree))
		assert(vim.api.nvim_buf_is_valid(buffer) and vim.bo[buffer].modified)
		assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == "edited on DirChanged")
		assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["does not run callbacks that could edit a buffer during its own wipe"] = function()
	child.lua([[
		vim.cmd.edit(vim.fn.fnameescape(worktree .. "/deep/tracked.txt"))
		local buffer = vim.api.nvim_get_current_buf()
		local edits, custom_deletes = 0, 0
		require("neoplane.config").bdelete = function(bufnr)
			custom_deletes = custom_deletes + 1
			vim.api.nvim_buf_delete(bufnr, {})
		end
		vim.api.nvim_create_autocmd("BufWinLeave", {
			buffer = buffer,
			callback = function()
				edits = edits + 1
				vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "edited during wipe" })
			end,
		})

		remove(worktree)
		await_removal(worktree)
		assert(not vim.api.nvim_buf_is_valid(buffer) and edits == 0 and custom_deletes == 0)
	]])
end

T.remove_clean_worktree["keeps a new unsaved buffer created when entering the replacement buffer"] = function()
	child.lua([[
		show_unmodifiable_panel()
		local draft
		vim.api.nvim_create_autocmd("BufEnter", {
			once = true,
			callback = function()
				draft = vim.api.nvim_create_buf(true, false)
				vim.api.nvim_buf_set_name(draft, worktree .. "/draft.txt")
				vim.api.nvim_buf_set_lines(draft, 0, -1, false, { "new draft" })
			end,
		})

		assert(not attempted_removal(worktree))
		assert(draft and vim.api.nvim_buf_is_valid(draft) and vim.bo[draft].modified)
		assert(vim.api.nvim_buf_get_lines(draft, 0, -1, false)[1] == "new draft")
		assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["keeps a clean worktree buffer reopened when entering the replacement buffer"] = MiniTest.new_set(
	{
		parametrize = { { "loaded" }, { "aliased" }, { "unloaded" } },
	},
	{
		test = function(kind)
			child.lua(
				[[
			local kind = ...
			local checkout = worktree
			if kind == "aliased" then
				checkout = vim.fn.tempname()
				write(checkout .. "/deep/tracked.txt", "base")
			end
			local file = checkout .. "/deep/tracked.txt"
			show_unmodifiable_panel()
			local reopened
			vim.api.nvim_create_autocmd("BufEnter", {
				once = true,
				callback = function()
					reopened = vim.fn.bufadd(file)
					if kind ~= "unloaded" then vim.fn.bufload(reopened) end
					if kind == "aliased" then
						assert(vim.uv.fs_rename(checkout, vim.fn.tempname()))
						assert(vim.uv.fs_symlink(worktree, checkout))
					end
				end,
			})

			assert(not attempted_removal(worktree))
			assert(vim.api.nvim_buf_get_name(reopened) == file and not vim.bo[reopened].modified)
			assert(vim.api.nvim_buf_is_loaded(reopened) == (kind ~= "unloaded"))
			assert(git_cli(worktree, "status", "--porcelain") == "")
			assert(#successes == 0 and #notifications == 0 and #prompts == 0)
		]],
				{ kind }
			)
		end,
	}
)

T.remove_clean_worktree["keeps a checkout used as a cwd when entering the replacement buffer"] = MiniTest.new_set({
	parametrize = { { "cd" }, { "tcd" }, { "lcd" } },
}, {
	test = function(scope)
		child.lua(
			[[
			local scope = ...
			local outside = vim.fn.getcwd()
			show_unmodifiable_panel()
			vim.api.nvim_create_autocmd("BufEnter", {
				once = true,
				callback = function()
					vim.cmd[scope](vim.fn.fnameescape(worktree))
					if scope ~= "lcd" then vim.cmd.lcd(vim.fn.fnameescape(outside)) end
				end,
			})

			assert(not attempted_removal(worktree))
			local cwd = scope == "cd" and vim.fn.getcwd(-1, -1) or scope == "tcd" and vim.fn.getcwd(-1, 0) or vim.fn.getcwd()
			assert(cwd == worktree)
			assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
		]],
			{ scope }
		)
	end,
})

T.remove_clean_worktree["keeps a checkout used by a terminal started when entering the replacement buffer"] = function()
	child.lua([[
		local terms = use_real_terms()
		local alias = vim.fn.tempname()
		assert(vim.uv.fs_symlink(worktree, alias))
		local function terminal()
			return terms.panel_history.filter(function(item) return item.key == "late" end)[1]
		end
		show_unmodifiable_panel()
		vim.api.nvim_create_autocmd("BufEnter", {
			once = true,
			callback = function()
				terms.start({ key = "late", cwd = alias, cmd = { "sleep", "60" }, hidden = true })
			end,
		})

		local attempted = attempted_removal(worktree)
		local live = terminal()
		terms.kill_in_dir(alias)
		assert(vim.wait(1000, function() return not terminal() end))
		assert(live and live.cwd == alias and not attempted)
		assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["a command's checkout reservation is not a leftover terminal"] = function()
	child.lua([[
		local terms = use_real_terms()
		local reservation = terms.fork({ name = "remove-worktree", cwd = worktree })
		remove(worktree)
		assert(vim.wait(1000, function() return #successes > 0 end), vim.inspect(notifications))
		assert(vim.deep_equal(successes, { worktree }) and not vim.uv.fs_stat(worktree))
		assert(#notifications == 0 and #prompts == 0)
		terms.finish_fork(reservation)
	]])
end

T.remove_clean_worktree["keeps the checkout when Neovim refuses to stop a terminal job"] = function()
	child.lua([[
		local terms = use_real_terms()
		local alias = vim.fn.tempname()
		assert(vim.uv.fs_symlink(worktree, alias))
		local function terminal()
			return terms.panel_history.filter(function(item) return item.key == "will-not-stop" end)[1]
		end
		terms.start({ key = "will-not-stop", cwd = alias, cmd = { "sleep", "60" }, hidden = true })
		assert(vim.wait(1000, function() return terminal() ~= nil end))
		local running = terminal()
		local job = running.term.terminal.job_id
		local real_stop = vim.fn.jobstop
		local refusals = 0
		vim.fn.jobstop = function(id)
			if id ~= job then return real_stop(id) end
			refusals = refusals + 1
			return 0
		end

		local attempted = attempted_removal(worktree)
		local still_running = terminal() == running and vim.fn.jobwait({ job }, 0)[1] == -1
		vim.fn.jobstop = real_stop
		assert(real_stop(job) == 1)
		assert(vim.wait(1000, function() return not terminal() end))
		assert(refusals == 1 and still_running and not attempted)
		assert(vim.uv.fs_stat(worktree) and #successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["keeps an untracked file created while vacating even when status hides it"] = function()
	child.lua([[
		git_cli(worktree, "config", "status.showUntrackedFiles", "no")
		local new_file = worktree .. "/late.txt"
		package.loaded["neoplane.terms"].kill_in_dir = function() write(new_file, "keep me") end
		assert(not attempted_removal(worktree))
		assert(vim.fn.filereadable(new_file) == 1 and #successes == 0 and #notifications == 0 and #prompts == 0)
	]])
end

T.remove_clean_worktree["Git still refuses an untracked file created just before removal"] = function()
	child.lua([[
		git_cli(worktree, "config", "status.showUntrackedFiles", "no")
		local new_file = worktree .. "/late.txt"
		vim.system = function(command, ...)
			if command[1] == "git" and vim.tbl_contains(command, "worktree") and vim.tbl_contains(command, "remove") then
				write(new_file, "keep me")
			end
			return real_system(command, ...)
		end
		remove(worktree)
		assert(vim.wait(1000, function() return #notifications > 0 end))
		assert(#successes == 0 and #prompts == 0 and vim.fn.filereadable(new_file) == 1, vim.inspect(notifications))
		assert(notifications[1]:find("Failed to remove worktree", 1, true), vim.inspect(notifications))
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
		git_run("-C", repo, "worktree", "add", "-f", vim.fs.joinpath(projects, "sample", "zdup"), "master")
		assert(vim.uv.fs_realpath(git.worktree(feature, "master")) == vim.uv.fs_realpath(repo))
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
