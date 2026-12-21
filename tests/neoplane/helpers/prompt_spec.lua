local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				vim.notify = function() end
				function stub_cwd(fields)
					package.loaded["neoplane.terms.artifacts.cwd"] = vim.tbl_extend("keep", fields, {
						context_dir = function() return nil end,
						contains = function() return false end,
					})
				end
				function wait_for(predicate)
					assert(vim.wait(5000, predicate, 10), "Timed out")
				end
				function next_tick()
					local done = false
					vim.schedule(function() done = true end)
					wait_for(function() return done end)
				end
				function shown_input_view()
					local view = require("neoplane.terms.host").current()
					return view and vim.api.nvim_buf_get_name(view.bufnr):match("^neoplane://input/") and view or nil
				end
				function input_buffers()
					return #vim.tbl_filter(function(buf)
						return vim.api.nvim_buf_get_name(buf):match("^neoplane://input/") ~= nil
					end, vim.api.nvim_list_bufs())
				end
			]])
		end,
		post_once = child.stop,
	},
})

local function eventually(expr)
	assert(
		vim.wait(5000, function()
			return child.lua_get(expr)
		end, 20),
		"Timed out waiting for " .. expr
	)
end

local function wait_input()
	eventually([[shown_input_view() ~= nil and vim.api.nvim_get_mode().mode == "i"]])
end

T["writes the submitted input term draft to the current artifact directory"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		stub_cwd({
			context_dir = function() return "/checkout" end,
			for_checkout = function(checkout)
				assert(checkout == "/checkout")
				return dir
			end,
		})
		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
	]])
	wait_input()
	child.lua([[
		result = { display_name = vim.wo.winbar:match("^ (.-)  ·") }
	]])
	child.type_keys("first", "<CR>", "second", "<C-CR>")
	eventually([[vim.uv.fs_stat(dir .. "/notes.md") ~= nil]])
	child.lua([[
		result.lines = vim.fn.readfile(dir .. "/notes.md")
	]])

	assert.same({ display_name = "Artifact notes.md", lines = { "first", "second" } }, child.lua_get("result"))
end

T["scopes the input term to the checkout, falling back to the working directory"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		local work = vim.fn.tempname()
		vim.fn.mkdir(work, "p")
		vim.cmd.cd(work)
		expected = vim.uv.cwd()
		stub_cwd({
			context_dir = function() return nil end,
			for_checkout = function(checkout)
				assert(checkout == expected)
				return dir
			end,
		})
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			cwd = opts.cwd
			return input(opts)
		end
		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
	]])
	wait_input()
	child.type_keys("text", "<C-CR>")
	eventually([[vim.uv.fs_stat(dir .. "/notes.md") ~= nil]])

	assert.same(child.lua_get("expected"), child.lua_get("cwd"))
	assert.same({ "text" }, child.lua_get("vim.fn.readfile(dir .. '/notes.md')"))
end

T["writes nothing when the input term is cancelled"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		stub_cwd({
			context_dir = function() return "/checkout" end,
			for_checkout = function() return dir end,
		})
		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
	]])
	wait_input()
	child.type_keys("text", "<C-c>")
	eventually([[input_buffers() == 0]])
	child.lua([[
		next_tick()
		result = vim.uv.fs_stat(dir .. "/notes.md") == nil
	]])

	assert.same(true, child.lua_get("result"))
end

T["creates a task from the submitted draft in an input term scoped to the task root"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts }
		vim.fn.mkdir(artifacts .. "/project", "p")
		vim.fn.writefile({ "---", "remote: owner/repo", "---" }, artifacts .. "/project/index.md")
		target = artifacts .. "/project/scope/sub"
		package.loaded["neoplane.harness"] = {
			create_artifact = function(contents, filename, root, target, status)
				created = { contents = contents, filename = filename, root = root, target = target, status = status }
			end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready", "draft" } end }
		vim.ui.select = function(items, _, cb) cb(items[1]) end
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			seen = { cwd = opts.cwd, prompt = opts.prompt }
			return input(opts)
		end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, target, "/root"))
	]])
	wait_input()
	child.type_keys("do it", "<C-CR>")
	eventually([[created ~= nil]])

	assert.same({ cwd = "/root", prompt = "Task  ·  owner/repo  ·  scope/sub" }, child.lua_get("seen"))
	assert.same({
		contents = "do it",
		filename = "task.md",
		root = "/root",
		target = child.lua_get("target"),
		status = "ready",
	}, child.lua_get("created"))
end

T["changes task scope from the input term"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts }
		vim.fn.mkdir(artifacts .. "/project/existing", "p")
		package.loaded["neoplane.harness"] = {
			create_artifact = function(_, _, _, target) created = target end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		choice = "existing"
		vim.ui.select = function(items, opts, cb)
			if opts.prompt == "Select scope" then
				local index = choice == "new" and #items or 1
				cb(items[index], index)
			else cb(items[1], 1) end
		end
		vim.ui.input = function(_, cb) cb("new") end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc/sub", "/root"))
	]])
	wait_input()
	child.type_keys("<C-s>")
	assert.same(true, child.lua_get([[vim.wo.winbar:find("existing/sub", 1, true) ~= nil]]))
	child.lua([[choice = "new"]])
	child.type_keys("<C-s>")
	assert.same(true, child.lua_get([[vim.wo.winbar:find("new/sub", 1, true) ~= nil]]))
	child.type_keys("task", "<C-CR>")
	eventually([[created ~= nil]])
	assert.same(child.lua_get([[artifacts .. "/project/new/sub"]]), child.lua_get("created"))
end

T["submits a task to an existing scope named like the new scope option"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts }
		vim.fn.mkdir(artifacts .. "/project/New scope…", "p")
		package.loaded["neoplane.harness"] = {
			create_artifact = function(_, _, _, target) created = target end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		vim.ui.select = function(items, _, cb) cb(items[1], 1) end
		vim.ui.input = function() asked = true end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc/sub", "/root"))
	]])
	wait_input()
	child.type_keys("<C-s>", "task", "<C-CR>")
	eventually([[created ~= nil]])
	assert.same(child.lua_get([[artifacts .. "/project/New scope…/sub"]]), child.lua_get("created"))
	assert.same(vim.NIL, child.lua_get("asked"))
end

T["cancelling scope selection creates no directory"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts }
		vim.ui.select = function(items, _, cb) cb(items[#items], #items) end
		vim.ui.input = function(_, cb) cb(nil) end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc", "/root"))
	]])
	wait_input()
	child.type_keys("<C-s>", "<C-c>")
	eventually([[input_buffers() == 0]])
	assert.same(true, child.lua_get([[vim.uv.fs_stat(artifacts) == nil]]))
end

T["creates a task from a visual selection without an input term"] = function()
	child.lua([[
		stub_cwd({})
		package.loaded["neoplane.harness"] = {
			create_artifact = function(contents) created = contents end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready", "draft" } end }
		vim.ui.select = function(items, _, cb) cb(items[1]) end
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts }
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "selected text" })
		vim.cmd.normal({ "V", bang = true })
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc", "/root"))
		wait_for(function() return created ~= nil end)
		result = { created = created, input_buffers = input_buffers() }
	]])

	assert.same({ created = "selected text", input_buffers = 0 }, child.lua_get("result"))
end

T["mark_mergeable writes the checkout head to mergeable.txt once confirmed"] = function()
	child.lua([[
		require("neoplane.config").dirs = { projects = "/projects", artifacts = "/artifacts" }
		dir = vim.fn.tempname()
		stub_cwd({
			context_dir = function() return "/checkout" end,
			for_checkout = function() return dir end,
		})
		package.loaded["neoplane.git"] = { head = function(path) assert(path == "/checkout") return "deadbeef" end }
		answers = { "n", "y" }
		vim.ui.input = function(opts, cb)
			asked = opts.prompt
			cb(table.remove(answers, 1))
		end
		local prompt = require("neoplane.helpers.prompt")
		prompt.mark_mergeable()
		result = { declined = vim.uv.fs_stat(dir .. "/mergeable.txt") == nil }
		prompt.mark_mergeable()
		result.lines = vim.fn.readfile(dir .. "/mergeable.txt")
		result.asked = asked
	]])

	assert.same(
		{ declined = true, lines = { "deadbeef" }, asked = "Mark current task as mergeable at deadbee? [y/N]: " },
		child.lua_get("result")
	)
end

T["mark_mergeable asks again only when the head moved"] = function()
	child.lua([[
		require("neoplane.config").dirs = { projects = "/projects", artifacts = "/artifacts" }
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({ "old" }, dir .. "/mergeable.txt")
		stub_cwd({
			context_dir = function() return "/checkout" end,
			for_checkout = function() return dir end,
		})
		head = "old"
		package.loaded["neoplane.git"] = { head = function() return head end }
		asked = 0
		vim.ui.input = function(_, cb)
			asked = asked + 1
			cb("y")
		end
		local prompt = require("neoplane.helpers.prompt")
		prompt.mark_mergeable()
		head = "new"
		prompt.mark_mergeable()
		result = { asked = asked, lines = vim.fn.readfile(dir .. "/mergeable.txt") }
	]])

	assert.same({ asked = 1, lines = { "new" } }, child.lua_get("result"))
end

T["block and unblock select a task and active reason"] = function()
	child.lua([[
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local item = { cwd = dir, parts = { "project", "task" }, flat = false, block_reasons = { "access" } }
		package.loaded["neoplane.task_panel"] = { list_tasks = function() return { item } end }
		local selections = 0
		vim.ui.select = function(items, opts, callback)
			selections = selections + 1
			callback(items[1])
		end
		local prompt = require("neoplane.helpers.prompt")
		local function input(_, callback) callback("Access") end
		prompt.block_task()(input, "Block")
		assert(vim.uv.fs_stat(dir .. "/access.blocked.md"))
		prompt.unblock_task()(input, "Unblock")
		assert(vim.uv.fs_stat(dir .. "/access.unblocked.md"))
		assert(selections == 3)
	]])
end

T["mark_mergeable refuses a repository directly under projects"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local repo = vim.fs.joinpath(root, "projects", "sample")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		package.loaded["neoplane.config"] = {
			dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
			default_branches = { "main" },
		}
		stub_cwd({ context_dir = function() return repo end })
		package.loaded["neoplane.git"] = { head = function() error("Unexpected head") end }
		vim.ui.input = function() error("Unexpected prompt") end
		notified = {}
		vim.notify = function(message, level) table.insert(notified, { message, level }) end
		require("neoplane.helpers.prompt").mark_mergeable()
	]])

	assert.same(
		{ { "Project sample is a repository directly under the projects directory; forking needs a branch directory", 4 } },
		child.lua_get("notified")
	)
end

return T
