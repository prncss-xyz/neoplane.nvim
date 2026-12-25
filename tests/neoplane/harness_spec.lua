local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				root = vim.fn.tempname()
				vim.env.XDG_STATE_HOME = root .. "/state"
				artifacts = root .. "/artifacts"
				target = artifacts .. "/orphan"
				vim.fn.mkdir(target, "p")
				package.loaded["neoplane.config"] = {
					dirs = { projects = root .. "/projects", artifacts = artifacts },
					default_branches = { "main" },
					queries = { default = "name-task" },
					tasks = { create_task_name = "{input}" },
				}
				harness = require("neoplane.harness")
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["picker includes directories without checkouts"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, target .. "/misc"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers a current project without artifacts as its misc scope"] = function()
	child.lua([[
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/current/misc"))
			assert(not vim.tbl_contains(items, artifacts .. "/current"))
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker hides dot-prefixed directories"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/.hidden/inner", "p")
		vim.fn.mkdir(artifacts .. "/other/v1.2", "p")
		vim.fn.mkdir(artifacts .. "/other/scope/.git", "p")
		vim.fn.mkdir(artifacts .. "/.config", "p")
		vim.ui.select = function(items)
			assert(vim.tbl_contains(items, artifacts .. "/other/scope"))
			assert(vim.tbl_contains(items, artifacts .. "/other/v1.2"))
			for _, item in ipairs(items) do
				assert(not ("/" .. vim.fs.relpath(artifacts, item)):find("/%."), item)
			end
			selected = true
		end
		harness.select_artifact_directory(root .. "/projects/current/main", function() end)
		assert(selected)
	]])
end

T["picker offers nothing deeper than a scope"] = function()
	child.lua([[
		vim.fn.mkdir(artifacts .. "/other/scope/task/sub", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(root .. "/projects", function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same({ artifacts .. "/orphan/misc", artifacts .. "/other/misc", artifacts .. "/other/scope" }, child.lua_get("offered"))
end

T["picker offers the scopes of the checkout's task folders first"] = function()
	child.lua([[
		local checkout = root .. "/projects/current/work"
		vim.fn.mkdir(checkout, "p")
		assert(vim.system({ "git", "init", "-b", "work", checkout }):wait().code == 0)
		local paths = require("neoplane.terms.artifacts.paths")
		for _, folder in ipairs({ "zeta/one", "zeta/two/deeper" }) do
			vim.fn.mkdir(artifacts .. "/current/" .. folder, "p")
			paths.link(checkout, artifacts .. "/current/" .. folder)
		end
		vim.fn.mkdir(artifacts .. "/current/alpha/task", "p")
		vim.ui.select = function(items)
			offered = items
		end
		harness.select_artifact_directory(checkout, function() end)
	]])
	local artifacts = child.lua_get("artifacts")
	assert.same({
		artifacts .. "/current/zeta",
		artifacts .. "/current/misc",
		artifacts .. "/current/alpha",
		artifacts .. "/orphan/misc",
	}, child.lua_get("offered"))
end

T["orphan task naming uses its directory and preserves existing tasks"] = function()
	child.lua([[
		vim.fn.mkdir(target .. "/Todo example", "p")
		vim.fn.writefile({ "original" }, target .. "/Todo example/task.md")
		vim.fn.mkdir(target .. "/Todo example-000", "p")
		vim.system = function(command, opts, callback)
			assert(opts.cwd == target)
			assert(command[1] == "name-task")
			callback({ code = 0, stdout = " Todo example\n", stderr = "" })
		end
		harness.create_artifact("new task", "task.md", root .. "/projects/unrelated/main", target)
		assert(vim.wait(1000, function()
			return vim.fn.filereadable(target .. "/Todo example-001/task.md") == 1
		end))
		assert(vim.fn.readfile(target .. "/Todo example/task.md")[1] == "original")
		assert(vim.fn.readfile(target .. "/Todo example-001/task.md")[1] == "new task")
	]])
end

local function create_named(name, status, existing)
	child.lua(
		[[
			local name, status, existing = ...
			for _, taken in ipairs(existing) do
				vim.fn.mkdir(target .. "/" .. taken, "p")
			end
			local system = vim.system
			vim.system = function(command, opts, callback)
				if command[1] ~= "name-task" then
					return system(command, opts, callback)
				end
				callback({ code = 0, stdout = name .. "\n", stderr = "" })
			end
			vim.notify = function(message)
				local relative = message:match("^Created (.*/task%.md)$")
				created = relative and artifacts .. "/" .. relative or created
			end
			harness.create_artifact("new task", "task.md", nil, target, status)
			assert(vim.wait(1000, function()
				return created ~= nil
			end))
		]],
		{ name, status, existing or {} }
	)
	return child.lua_get("vim.fs.basename(vim.fs.dirname(created))")
end

local function stored_type()
	return child.lua_get([[require("neoplane.yaml").read_file(created).type]])
end

for _, case in ipairs({
	{ "feat dark mode", "todo dark mode", "feat" },
	{ "fix search", "todo search", "fix" },
	{ "Fix provider store!", "todo provider store!", "fix" },
	{ "todo meeting amanda", "todo meeting amanda" },
	{ "feat", "todo", "feat" },
	{ "cleanup", "todo cleanup" },
	{ "dark mode toggle", "todo dark mode toggle" },
	{ "fix-flaky test", "todo fix-flaky test" },
}) do
	T["todo status names '" .. case[1] .. "' as '" .. case[2] .. "'"] = function()
		assert.same(case[2], create_named(case[1], "todo"))
		assert.same(case[3] or vim.NIL, stored_type())
	end
end

T["statuses other than todo keep the task name"] = function()
	assert.same("feat dark mode", create_named("feat dark mode", "ready"))
	assert.same(vim.NIL, stored_type())
end

T["todo tasks take a free name after the type is replaced"] = function()
	assert.same("todo search-001", create_named("fix search", "todo", { "todo search", "todo search-000" }))
end

T["a bare todo task named with a free suffix keeps its commit type"] = function()
	child.lua([[target = artifacts .. "/project/stores"]])
	local name = create_named("fix", "todo", { "todo" })
	local message = child.lua_get([[require("neoplane.terms.artifacts.paths").commit_message(created)]])
	assert.same("fix(stores): " .. name, message)
end

T["a todo task keeps its commit type through status changes"] = function()
	child.lua([[target = artifacts .. "/project/stores"]])
	create_named("fix search", "todo")
	child.lua([[
		package.loaded["neoplane.config"].tasks.status = { { name = "ready", modes = { "present" } } }
		vim.ui.select = function(_, _, callback)
			callback("ready")
		end
		require("neoplane.helpers.frontmatter").update_status(created)
		assert(require("neoplane.yaml").read_file(created).status == "ready")
		local paths = require("neoplane.terms.artifacts.paths")
		assert(paths.commit_message(created) == "fix(stores): search")
		assert(paths.commit_message(vim.fs.joinpath(vim.fs.dirname(created), "plan.md")) == "fix(stores): search")
	]])
end

T["task names preserve spaces and punctuation until branch derivation"] = function()
	child.lua([[
		target = artifacts .. "/project/scope"
		vim.system = function(command, opts, callback)
			assert(command[1] == "name-task")
			callback({ code = 0, stdout = " Fix provider store!\n", stderr = "" })
		end
		harness.create_artifact("Fix the provider store", "task.md", nil, target)
		local path = target .. "/Fix provider store!/task.md"
		assert(vim.wait(1000, function()
			return vim.fn.filereadable(path) == 1
		end))
		assert(vim.fn.readfile(path)[1] == "Fix the provider store")
		local identity = require("neoplane.terms.artifacts.paths").source(path)
		assert(identity.branch == require("neoplane.helpers.hash")("scope") .. "-Fix-provider-store")
	]])
end

local function setup_queries(agents, queries)
	child.lua(
		[[
		local agents, queries = ...
		config = package.loaded["neoplane.config"]
		config.agents = vim.tbl_map(function(name) return { name = name } end, agents)
		config.queries = queries
		calls = {}
		vim.system = function(command, opts, callback)
			if command[1] == "git" then
				return callback({ code = 0, stdout = "" })
			end
			table.insert(calls, { command = command, stdin = opts.stdin })
			callback({ code = 0, stdout = "named", stderr = "" })
		end
		package.loaded["neoplane.git"] = { create_worktree = function() end }
		name_with = {
			task = function(input) harness.create_artifact(input, "task.md", nil, target) end,
			branch = function(input) harness.input_to_worktree(input, "", { cmd = "" }) end,
		}
	]],
		{ agents, queries }
	)
end

for _, creation in ipairs({ "task", "branch" }) do
	T[creation .. " creation is named by the default agent, or by queries.default without a command of its own"] = function()
		setup_queries({ "claude", "codex" }, { claude = "name-claude  --flag", default = "name-default" })
		child.lua(
			[[
			local creation = ...
			name_with[creation]("first")
			vim.ui.select = function(_, _, callback) callback("codex") end
			require("neoplane.agent_selection").select()
			name_with[creation]("second")
		]],
			{ creation }
		)
		assert.same({
			{ command = { "name-claude", "--flag" }, stdin = "first" },
			{ command = { "name-default" }, stdin = "second" },
		}, child.lua_get("calls"))
	end

	T[creation .. " creation puts the whole prompt in the argument holding {prompt}"] = function()
		setup_queries({ "agy" }, { agy = "name --ask={prompt} -q" })
		local input = "two  words\n100% done, %1 and {prompt}"
		child.lua(
			[[
			local creation, input = ...
			name_with[creation](input)
		]],
			{ creation, input }
		)
		assert.same({ { command = { "name", "--ask=" .. input, "-q" } } }, child.lua_get("calls"))
	end
end

for _, case in ipairs({
	{ agents = { "codex" }, message = "No query command for agent codex" },
	{ agents = {}, message = "No query command: no agent is configured" },
}) do
	local name = case.agents[1] or "no agent"

	T["branch creation without a query command for " .. name .. " starts no process"] = function()
		setup_queries(case.agents, { claude = "name-claude" })
		local message = child.lua([[
			local ok, message = pcall(name_with.branch, "text")
			assert(not ok)
			return message
		]])
		assert.same(true, message:find(case.message, 1, true) ~= nil)
		assert.same({}, child.lua_get("calls"))
	end
end

T["task creation without a query command fails before asking for text"] = function()
	setup_queries({ "codex" }, { claude = "name-claude" })
	child.lua([[
		package.loaded["neoplane.terms"] = { input = function() asked = true end }
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, target))
		assert(vim.wait(1000, function() return asked or vim.v.errmsg ~= "" end))
	]])
	assert.same(vim.NIL, child.lua_get("asked"))
	assert.same(true, child.lua_get("vim.v.errmsg"):find("No query command for agent codex", 1, true) ~= nil)
	assert.same({}, child.lua_get("calls"))
end

T["task creation keeps the selection when the default agent loses its command before the status is chosen"] = function()
	setup_queries({ "claude", "codex" }, { claude = "name-claude" })
	child.lua([[
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		vim.ui.select = function(items, opts, callback)
			if opts.prompt == "Default agent:" then
				return callback("codex")
			end
			require("neoplane.agent_selection").select()
			vim.cmd.normal({ "\27", bang = true })
			callback(items[1])
		end
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "selected" })
	]])
	child.type_keys("V")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, target))
		assert(vim.wait(1000, function() return vim.v.errmsg ~= "" end))
	]])
	assert.same(true, child.lua_get("vim.v.errmsg"):find("No query command for agent codex", 1, true) ~= nil)
	assert.same({ "selected" }, child.api.nvim_buf_get_lines(0, 0, -1, false))
end

T["direct worktree creation slugs names and avoids existing branches"] = function()
	child.lua([[
		vim.system = function(command, opts, callback)
			if command[1] == "name-task" then
				callback({ code = 0, stdout = " Fix provider store!\n", stderr = "" })
			else
				assert(command[1] == "git")
				callback({ code = 0, stdout = "  fix-provider-store\n  remotes/origin/fix-provider-store-000\n" })
			end
		end
		package.loaded["neoplane.git"] = {
			create_worktree = function(branch, callback)
				assert(branch == "fix-provider-store-001")
				callback(true, root .. "/worktree")
			end,
		}
		package.loaded["neoplane.terms"] = {
			focus = function(opts)
				assert(opts.cwd == root .. "/worktree")
				assert(opts.cmd == "agent implement")
				focused = true
			end,
		}
		harness.input_to_worktree("Fix the provider store", "implement", { cmd = "agent " })
		assert(vim.wait(1000, function() return focused end))
	]])
end

T["branch naming propagates query launch errors"] = function()
	setup_queries({ "codex" }, { default = "name-task" })
	child.lua([[
		vim.system = function() error("query launch failed") end
		local ok, message = pcall(name_with.branch, "text")
		assert(not ok and message:find("query launch failed", 1, true))
	]])
end

T["worktree picker leaves out artifacts of a repository directly under projects"] = function()
	child.lua([[
		vim.fn.mkdir(root .. "/projects/direct/.git", "p")
		vim.fn.mkdir(root .. "/projects/layout/main", "p")
		for _, project in ipairs({ "direct", "layout" }) do
			vim.fn.mkdir(artifacts .. "/" .. project .. "/misc/feature", "p")
			vim.fn.writefile({ "plan" }, artifacts .. "/" .. project .. "/misc/feature/plan.md")
		end
		vim.ui.select = function(items) offered = items end
		harness.pick_with_worktree(true)
		assert(vim.wait(1000, function() return offered ~= nil end))
	]])
	assert.same({ child.lua_get("artifacts") .. "/layout/misc/feature/plan.md" }, child.lua_get("offered"))
end

T["with_worktree refuses a repository directly under projects"] = function()
	child.lua([[
		vim.fn.mkdir(root .. "/projects/direct/.git", "p")
		local path = artifacts .. "/direct/misc/feature/plan.md"
		vim.fn.mkdir(vim.fs.dirname(path), "p")
		vim.fn.writefile({ "plan" }, path)
		local system = vim.system
		vim.system = function(command, opts, callback)
			assert(command[1] ~= "git" and command[1] ~= "gh", table.concat(command, " "))
			return system(command, opts, callback)
		end
		package.loaded["neoplane.terms"] = {
			fork = function() return {} end,
			finish_fork = function() end,
			focus = function() error("Unexpected term") end,
		}
		notified = {}
		vim.notify = function(message) table.insert(notified, message) end
		vim.cmd.edit(vim.fn.fnameescape(path))
		harness.with_worktree()
	]])
	assert.same(
		{ "Project direct is a repository directly under the projects directory; forking needs a branch directory" },
		child.lua_get("notified")
	)
end

return T
