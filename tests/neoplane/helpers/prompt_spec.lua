local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				vim.notify = function() end
				require("neoplane.config").default_branches = { "main" }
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

T["artifact creation and mergeable refuse the projects root"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local projects = root .. "/projects"
		vim.fn.mkdir(projects, "p")
		require("neoplane.config").dirs = { projects = projects, artifacts = root .. "/artifacts" }
		vim.cmd.cd(projects)
		package.loaded["neoplane.prompts"] = { run = function() error("Unexpected prompt") end }
		package.loaded["neoplane.git"] = { head = function() error("Unexpected head lookup") end }
		vim.ui.input = function() error("Unexpected confirmation") end
		local prompt = require("neoplane.helpers.prompt")
		local function check()
			prompt.create_artifact_file("notes.md")
			prompt.mark_mergeable()
			assert(vim.fn.filereadable(projects .. "/notes.md") == 0)
			assert(vim.fn.filereadable(projects .. "/mergeable.txt") == 0)
		end
		check()
		vim.fn.system({ "git", "init", projects })
		assert(vim.v.shell_error == 0)
		check()
	]])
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
		result = { display_name = vim.wo.winbar:match("^ %d+ (.-)  ·") }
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

T["create_artifact_file is available in a repository directly under projects"] = function()
	child.lua([[
		local root = vim.fn.tempname()
		local repo = vim.fs.joinpath(root, "projects", "sample")
		vim.fn.mkdir(vim.fs.joinpath(repo, ".git"), "p")
		require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
		dir = root .. "/artifacts/sample"
		stub_cwd({
			context_dir = function() return repo end,
			for_checkout = function() return dir end,
		})
		require("neoplane.helpers.prompt").create_artifact_file("notes.md")
	]])
	wait_input()
	child.type_keys("text", "<C-CR>")
	eventually([[vim.uv.fs_stat(dir .. "/notes.md") ~= nil]])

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

T["creates a task from the submitted draft in an input term titled after the task directory"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project", "p")
		vim.fn.writefile({ "---", "remote: owner/repo", "---" }, artifacts .. "/project/index.md")
		target = artifacts .. "/project/scope/sub"
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, target, status)
				created = { contents = contents, target = target, status = status }
			end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready", "draft" } end }
		vim.ui.select = function(items, _, cb) cb(items[1]) end
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			seen = opts.prompt
			return input(opts)
		end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, target, "/root"))
	]])
	wait_input()
	child.type_keys("do it", "<C-CR>")
	eventually([[created ~= nil]])

	assert.same("Task  ·  owner/repo  ·  scope/sub", child.lua_get("seen"))
	assert.same({
		contents = "do it",
		target = child.lua_get("target"),
		status = "ready",
	}, child.lua_get("created"))
end

---Creates a task with removal from the selection made by `keys`, after an unrelated linewise selection of the last two
---lines. Without a `status`, the status picker leaves Visual mode; with one, no picker opens and Visual mode stays active.
local function create_from_selection(keys, status)
	child.lua(
		[[
		local status = ...
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project", "p")
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, _, on_finish)
				created = contents
				on_finish(true)
			end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		vim.ui.select = function(items, _, cb)
			assert(not status, "Unexpected picker")
			vim.cmd.normal({ vim.keycode("<Esc>"), bang = true })
			cb(items[1])
		end
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "abcdefghijklmnop", "abcde", "keep one", "keep two" })
		vim.api.nvim_win_set_cursor(0, { 4, 0 })
		vim.keymap.set("x", "Z", function()
			require("neoplane.prompts").run(
				require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/scope", "/root", status)
			)
		end)
	]],
		{ status }
	)
	child.type_keys("Vj<Esc>")
	child.api.nvim_win_set_cursor(0, { 1, 2 })
	child.type_keys(keys, "Z")
	eventually([[created ~= nil]])
	return child.lua_get("created"), child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)")
end

local blockwise_dollar = { "<C-v>2j$", "cdefgh\ncdefghijklmnop\ncde", { "ab", "ab", "ab", "keep one", "keep two" } }

T["creating a task from a blockwise $ selection deletes exactly the captured text"] = function()
	local created, buffer = create_from_selection(blockwise_dollar[1])

	assert.same(blockwise_dollar[2], created)
	assert.same(blockwise_dollar[3], buffer)
end

for name, case in pairs({
	charwise = { "v2l", "cde", { "abfgh", "abcdefghijklmnop", "abcde", "keep one", "keep two" } },
	linewise = { "Vj", "abcdefgh\nabcdefghijklmnop", { "abcde", "keep one", "keep two" } },
	blockwise = { "<C-v>2j2l", "cde\ncde\ncde", { "abfgh", "abfghijklmnop", "ab", "keep one", "keep two" } },
	["blockwise $"] = blockwise_dollar,
}) do
	T["creating a task with Visual mode still active deletes the " .. name .. " selection"] = function()
		local created, buffer = create_from_selection(case[1], "ready")

		assert.same(case[2], created)
		assert.same(case[3], buffer)
	end
end

T["headless launch and verification failures preserve the input buffer for retry"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		target = artifacts .. "/project/scope"
		local config = require("neoplane.config")
		config.dirs = { artifacts = artifacts, projects = vim.fn.tempname() }
		config.agents = { { name = "pi" } }
		vim.fn.mkdir(artifacts .. "/project", "p")
		config.default_branches = { "main" }
		stub_cwd({ resolve = function() return nil end })
		local system = vim.system
		vim.system = function(command, opts, callback)
			if command[1] == "pi" then
				if not launch_failed then launch_failed = true; error("process launch failed") end
				agent_finished = callback
			else return system(command, opts, callback) end
		end
		vim.notify = function(message) notified = message end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, target, "/root", "ready"))
	]])
	wait_input()
	child.lua([[buf = shown_input_view().bufnr]])
	child.type_keys("first", "<CR>", "second", "<C-CR>")
	eventually([[notified and notified:find("process launch failed", 1, true)]])
	child.lua([[
		assert(not shown_input_view())
		assert(vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modifiable)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "first", "second" }))
		vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "edited" })
		vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "second" })
		vim.api.nvim_buf_call(buf, function() vim.cmd.write() end)
		wait_for(function() return agent_finished ~= nil end)
		agent_finished({ code = 1, stderr = "process failed", stdout = "" })
		next_tick()
		assert(vim.api.nvim_buf_is_valid(buf))
		assert(vim.bo[buf].modifiable)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "first", "second" }))
		for _, names in ipairs({ { "legacy.task.md" }, { "first/task.md", "second/task.md" } }) do
			agent_finished = nil
			vim.api.nvim_buf_call(buf, function() vim.cmd.write() end)
			wait_for(function() return agent_finished ~= nil end)
			for _, name in ipairs(names) do
				local path = target .. "/" .. name
				vim.fn.mkdir(vim.fs.dirname(path), "p")
				vim.fn.writefile({ "partial result" }, path)
			end
			agent_finished({ code = 0, stdout = "Created a task" })
			next_tick()
			for _, name in ipairs(names) do
				assert(vim.deep_equal(vim.fn.readfile(target .. "/" .. name), { "partial result" }))
			end
			assert(vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modifiable)
			assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "first", "second" }))
		end
		agent_finished = nil
		vim.api.nvim_buf_call(buf, function() vim.cmd.write() end)
		wait_for(function() return agent_finished ~= nil end)
		vim.fn.mkdir(target .. "/skill filed", "p")
		vim.fn.writefile({ "---", "status: ready", "---", "", "filed by skill" }, target .. "/skill filed/task.md")
		agent_finished({ code = 0, stdout = "Filed task" })
		wait_for(function() return not vim.api.nvim_buf_is_valid(buf) end)
		assert(vim.deep_equal(vim.fn.readfile(target .. "/skill filed/task.md"), { "---", "status: ready", "---", "", "filed by skill" }))
	]])
end

for name, case in pairs({
	["the draft is blank"] = { draft = "  ", status = "ready" },
	["the status picker is dismissed"] = { draft = "do it" },
}) do
	T["a submitted task input stays hidden and notifies when " .. name] = function()
		child.lua(
			[[
			local status = ...
			stub_cwd({})
			local artifacts = vim.fn.tempname()
			require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
			vim.fn.mkdir(artifacts .. "/project", "p")
			package.loaded["neoplane.harness"] = { create_task = function() error("no task must be created") end }
			package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
			vim.ui.select = function(_, _, cb) cb(nil) end
			notified = {}
			vim.notify = function(message, level) table.insert(notified, { message, level }) end
			require("neoplane.prompts").run(
				require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc", "/root", status)
			)
		]],
			{ case.status }
		)
		wait_input()
		child.lua([[buf = shown_input_view().bufnr]])
		child.type_keys(case.draft, "<C-CR>")
		eventually([[#notified > 0]])
		child.lua([[
			next_tick()
			result = {
				notified = notified,
				hidden = shown_input_view() == nil,
				draft = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
				modifiable = vim.bo[buf].modifiable,
			}
			require("neoplane.terms").toggle({ cwd = require("neoplane.terms.get_query_fn").any })
			result.listed = shown_input_view() ~= nil and shown_input_view().bufnr == buf
		]])
		assert.same({
			notified = { { "The task was not created: the draft is kept", child.lua_get("vim.log.levels.WARN") } },
			hidden = true,
			draft = { case.draft },
			modifiable = true,
			listed = true,
		}, child.lua_get("result"))
	end
end

T["changes task scope from the input term"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project/existing", "p")
		package.loaded["neoplane.harness"] = {
			create_task = function(_, target) created = target end,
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

T["a scope change while status is being picked only applies to a later submission"] = function()
	child.lua([[
		stub_cwd({})
		local artifacts = vim.fn.tempname()
		local target = artifacts .. "/project/misc"
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project/other", "p")
		package.loaded["neoplane.terms"] = { input = function(opts) input = opts end }
		package.loaded["neoplane.harness"] = {
			create_task = function(draft, directory, status) launched = { draft, directory, status } end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		vim.ui.select = function(items, opts, cb)
			if opts.prompt == "Select task status" then pick_status = cb else cb(items[1], 1) end
		end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, target, "/root"))
		wait_for(function() return input ~= nil end)
		input.on_submit("first")
		input.actions["<C-s>"](function() end)
		pick_status("ready")
		assert(vim.deep_equal(launched, { "first", target, "ready" }), vim.inspect(launched))
		input.on_submit("second")
		pick_status("ready")
		assert(vim.deep_equal(launched, { "second", artifacts .. "/project/other", "ready" }), vim.inspect(launched))
	]])
end

T["submits a task to an existing scope named like the new scope option"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project/New scope…", "p")
		package.loaded["neoplane.harness"] = {
			create_task = function(_, target) created = target end,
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
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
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
			create_task = function(contents) created = contents end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready", "draft" } end }
		vim.ui.select = function(items, _, cb) cb(items[1]) end
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "selected text" })
		vim.cmd.normal({ "V", bang = true })
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc", "/root"))
		wait_for(function() return created ~= nil end)
		result = { created = created, input_buffers = input_buffers() }
	]])

	assert.same({ created = "selected text", input_buffers = 0 }, child.lua_get("result"))
end

T["deletes the original selection only after successful task creation"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		source = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(source, 0, -1, false, { "first", "selected", "last" })
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, _, callback)
				assert(contents == "selected")
				complete = callback
			end,
		}
	]])
	child.type_keys("V")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready"))
		wait_for(function() return complete ~= nil end)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(source, 0, -1, false), { "first", "selected", "last" }))
		complete(false)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(source, 0, -1, false), { "first", "selected", "last" }))
		vim.cmd.enew()
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "other" })
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(source, 0, -1, false), { "first", "last" }))
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "other" }))
	]])
end

T["deletes the selection when headless creation completes during buffer detach"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		local config = require("neoplane.config")
		config.dirs = { projects = vim.fn.tempname(), artifacts = artifacts }
		config.default_branches = { "main" }
		config.agents = { { name = "pi" } }
		vim.fn.mkdir(artifacts .. "/project", "p")
		stub_cwd({ resolve = function() return nil end })
		local system = vim.system
		vim.system = function(command, opts, callback)
			if command[1] ~= "pi" then
				return system(command, opts, callback)
			end
			complete_agent = function()
				local directory = artifacts .. "/project/misc/skill filed"
				vim.fn.mkdir(directory, "p")
				vim.fn.writefile({ "filed by skill" }, directory .. "/task.md")
				callback({ code = 0, stdout = "Filed task" })
			end
		end
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first", "selected", "last" })
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
	]])
	child.type_keys("V")
	child.lua([[
		local source, scope = vim.api.nvim_get_current_buf(), artifacts .. "/project/misc"
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, scope, "/root", "ready"))
		wait_for(function() return complete_agent ~= nil end)
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, {
			on_detach = function()
				complete_agent()
				vim.wait(50)
			end,
		})
		vim.api.nvim_buf_delete(detaching, { force = true })
		wait_for(function() return vim.api.nvim_buf_line_count(source) == 2 end)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(source, 0, -1, false), { "first", "last" }))
		assert(vim.fn.filereadable(scope .. "/skill filed/task.md") == 1 and vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["preserves virtual columns when deleting a block selection"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.o.virtualedit = "all"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "ab" })
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, _, callback)
				created = contents
				complete = callback
			end,
		}
	]])
	child.type_keys("g", "g", "0", "3l", "<C-v>", "j", "3l")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready"))
		wait_for(function() return complete ~= nil end)
		assert(created == "defg\n    ")
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "abch", "ab" }))
	]])
end

T["custom input preserves virtual columns from visual marks"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.o.virtualedit = "all"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "ab" })
		package.loaded["neoplane.harness"] = {
			create_task = function(_, _, _, callback) complete = callback end,
		}
	]])
	child.type_keys("g", "g", "0", "3l", "<C-v>", "j", "3l", "<Esc>")
	child.lua([[
		local function input(_, callback) callback("defg\n    ", true) end
		require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready")(input)
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "abch", "ab" }))
	]])
end

T["preserves swapped virtual block endpoints with block-only virtual editing"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.o.virtualedit = "block"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "ab" })
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, _, callback)
				created = contents
				complete = callback
			end,
		}
	]])
	child.type_keys("g", "g", "0", "3l", "<C-v>", "j", "3l", "o")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready"))
		wait_for(function() return complete ~= nil end)
		assert(created == "defg\n    ")
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "abch", "ab" }))
	]])
end

T["keeps a changed source buffer after successful task creation"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "selected" })
		package.loaded["neoplane.harness"] = {
			create_task = function(_, _, _, callback) complete = callback end,
		}
		vim.notify = function(message) notified = message end
	]])
	child.type_keys("V")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready"))
		wait_for(function() return complete ~= nil end)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "changed" }))
		assert(notified:find("selection was not deleted", 1, true))
	]])
end

T["an unconfirmed submission preserves a selection and a confirmed retry deletes it"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		target = artifacts .. "/project/misc"
		local config = require("neoplane.config")
		config.dirs = { artifacts = artifacts, projects = vim.fn.tempname() }
		config.agents = { { name = "pi" } }
		vim.fn.mkdir(artifacts .. "/project", "p")
		config.default_branches = { "main" }
		stub_cwd({ resolve = function() return nil end })
		local system = vim.system
		vim.system = function(command, opts, callback)
			if command[1] == "pi" then agent_finished = callback else return system(command, opts, callback) end
		end
		vim.notify = function() end
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "before selected after" })
		vim.api.nvim_win_set_cursor(0, { 1, 7 })
		vim.fn.setreg('"', "kept")
	]])
	child.type_keys("v", "7l")
	child.lua([[
		local run = function()
			require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, target, "/root", "ready"))
		end
		run()
		wait_for(function() return agent_finished ~= nil end)
		vim.fn.mkdir(target, "p")
		vim.fn.writefile({ "partial" }, target .. "/partial.task.md")
		agent_finished({ code = 1, stderr = "failed", stdout = "" })
		next_tick()
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "before selected after" }))
		agent_finished = nil
		run()
		wait_for(function() return agent_finished ~= nil end)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "before selected after" }))
		vim.fn.mkdir(target .. "/skill filed", "p")
		vim.fn.writefile({ "filed by skill" }, target .. "/skill filed/task.md")
		agent_finished({ code = 0, stdout = "Filed task" })
		wait_for(function() return vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "before  after" end)
		assert(vim.fn.filereadable(target .. "/skill filed/task.md") == 1)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "before  after" }))
		assert(vim.fn.getreg('"') == "kept")
	]])
end

T["warns when the source buffer is unloaded before task creation succeeds"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		source = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(source, 0, -1, false, { "selected" })
		package.loaded["neoplane.harness"] = {
			create_task = function(_, _, _, callback) complete = callback end,
		}
		vim.notify = function(message) notified = message end
	]])
	child.type_keys("V")
	child.lua([[
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready"))
		wait_for(function() return complete ~= nil end)
		vim.api.nvim_buf_delete(source, { force = true })
		complete(true)
		assert(notified:find("selection was not deleted", 1, true))
	]])
end

T["create_task accepts a custom input supplying a visual selection"] = function()
	child.lua([[
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "selected", "other" })
		vim.cmd.normal({ "V\27", bang = true })
		package.loaded["neoplane.harness"] = {
			create_task = function(_, _, _, callback) complete = callback end,
		}
		local function input(_, callback) callback("selected", true) end
		require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root", "ready")(input)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "selected", "other" }))
		complete(true)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "other" }))
	]])
end

T["create_task with a status does not ask for one"] = function()
	child.lua([[
		stub_cwd({})
		artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project", "p")
		vim.fn.writefile({ "---", "remote: owner/repo", "---" }, artifacts .. "/project/index.md")
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, status)
				created = { contents = contents, status = status }
			end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready", "draft" } end }
		vim.ui.select = function() error("status must not be asked") end
		require("neoplane.prompts").run(
			require("neoplane.helpers.prompt").create_task(false, artifacts .. "/project/misc", "/root", "draft")
		)
	]])
	wait_input()
	child.type_keys("text", "<C-CR>")
	eventually([[created ~= nil]])

	assert.same({ contents = "text", status = "draft" }, child.lua_get("created"))
end

T["create_artifact_file writes into the directory of the given task, not the current checkout"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		stub_cwd({
			context_dir = function() return "/checkout" end,
			for_checkout = function() error("the current checkout must not be used") end,
			resolve = function(path)
				resolved = path
				return "/task-checkout"
			end,
		})
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			cwd = opts.cwd
			return input(opts)
		end
		vim.fn.writefile({}, dir .. "/task.md")
		local prompt = require("neoplane.helpers.prompt")
		prompt.create_artifact_file("cancellation.md", { cwd = dir, path = dir .. "/task.md" })
	]])
	wait_input()
	child.type_keys("text", "<C-CR>")
	eventually([[vim.uv.fs_stat(dir .. "/cancellation.md") ~= nil]])

	assert.same({ "text" }, child.lua_get("vim.fn.readfile(dir .. '/cancellation.md')"))
	assert.same(true, child.lua_get("resolved == dir"))
	assert.same("/task-checkout", child.lua_get("cwd"))
end

T["create_artifact_file scopes a task without a checkout to the working directory"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({}, dir .. "/task.md")
		stub_cwd({ resolve = function() return nil end })
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			cwd = opts.cwd
			return input(opts)
		end
		require("neoplane.helpers.prompt").create_artifact_file("cancellation.md", { cwd = dir, path = dir .. "/task.md" })
	]])
	wait_input()

	assert.same(child.lua_get("vim.uv.cwd()"), child.lua_get("cwd"))
end

T["create_artifact_file does not recreate a task deleted while its prompt is open"] = function()
	child.lua([[
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local path = dir .. "/task.md"
		vim.fn.writefile({}, path)
		stub_cwd({ resolve = function() return dir end })
		vim.notify = function(message) notified = message end
		require("neoplane.helpers.prompt").create_artifact_file("cancellation.md", { cwd = dir, path = path })
	]])
	wait_input()
	child.lua([[assert(vim.fn.delete(dir, "rf") == 0)]])
	child.type_keys("text", "<C-CR>")
	eventually([[notified == "Task no longer exists: " .. dir .. "/task.md"]])
	assert.same(false, child.lua_get("vim.uv.fs_stat(dir) ~= nil"))
end

T["mark_mergeable marks the given task at the head of its own checkout"] = function()
	child.lua([[
		root = vim.fn.tempname()
		require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
		require("neoplane.config").default_branches = { "main" }
		local task_file = root .. "/artifacts/project/misc/feature/task.md"
		vim.fn.mkdir(vim.fs.dirname(task_file), "p")
		vim.fn.writefile({ "body" }, task_file)
		worktree = root .. "/projects/project/" .. require("neoplane.terms.artifacts.paths").source(task_file).branch
		vim.fn.mkdir(worktree, "p")
		stub_cwd({
			context_dir = function() error("the current checkout must not be used") end,
			for_checkout = function() error("the current checkout must not be used") end,
		})
		package.loaded["neoplane.git"] = {
			head = function(path)
				asked_head = path
				return "deadbeef"
			end,
		}
		vim.ui.input = function(_, cb) cb("y") end
		task = { project = "project", path = task_file, cwd = vim.fs.dirname(task_file) }
		require("neoplane.helpers.prompt").mark_mergeable(task)
		result = { head = asked_head == worktree, lines = vim.fn.readfile(task.cwd .. "/mergeable.txt") }
	]])

	assert.same({ head = true, lines = { "deadbeef" } }, child.lua_get("result"))
end

T["mark_mergeable refuses a task without a worktree"] = function()
	child.lua([[
		root = vim.fn.tempname()
		require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
		require("neoplane.config").default_branches = { "main" }
		local task_file = root .. "/artifacts/project/misc/feature/task.md"
		vim.fn.mkdir(vim.fs.dirname(task_file), "p")
		vim.fn.writefile({ "body" }, task_file)
		stub_cwd({})
		messages = {}
		vim.notify = function(message) table.insert(messages, message) end
		vim.ui.input = function() error("must not confirm") end
		local prompt = require("neoplane.helpers.prompt")
		prompt.mark_mergeable({ project = "project", path = task_file, cwd = vim.fs.dirname(task_file) })
		worktree = root .. "/projects/project/" .. require("neoplane.terms.artifacts.paths").source(task_file).branch
	]])

	assert.same({ "No worktree " .. child.lua_get("worktree") }, child.lua_get("messages"))
end

T["mark_mergeable writes the checkout head to mergeable.txt once confirmed"] = function()
	child.lua([[
		local artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { projects = "/projects", artifacts = artifacts }
		dir = artifacts .. "/sample/misc/feature"
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({}, dir .. "/task.md")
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
		local artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { projects = "/projects", artifacts = artifacts }
		dir = artifacts .. "/sample/misc/feature"
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({}, dir .. "/task.md")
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

for _, route in ipairs({ "panel row", "current checkout" }) do
	for _, case in ipairs({
		{ state = "a rebase of a branch", detach = false, rebase = true },
		{ state = "a rebase of a detached HEAD", detach = true, rebase = true },
		{ state = "a plain detached HEAD", detach = true, rebase = false },
	}) do
		local verb = case.rebase and " refuses " or " accepts "
		T["mark_mergeable from the " .. route .. verb .. case.state] = function()
			child.lua(
				[[
					local route, detach, rebase = ...
					local root = vim.fn.tempname()
					require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
					require("neoplane.config").default_branches = { "main" }
					local task_file = root .. "/artifacts/project/misc/feature/task.md"
					vim.fn.mkdir(vim.fs.dirname(task_file), "p")
					vim.fn.writefile({ "body" }, task_file)
					local branch = require("neoplane.terms.artifacts.paths").source(task_file).branch
					local worktree = root .. "/projects/project/" .. branch
					vim.fn.mkdir(worktree, "p")
					local function git(...)
						local command = { "git", "-C", worktree, "-c", "user.name=t", "-c", "user.email=t@t", ... }
						local output = vim.fn.system(command)
						return vim.v.shell_error, output
					end
					local function commit(line)
						vim.fn.writefile({ line }, worktree .. "/file")
						assert(git("add", "file") == 0)
						assert(git("commit", "-m", line) == 0)
					end
					assert(git("init", "-b", "main") == 0)
					commit("base")
					assert(git("branch", branch) == 0)
					commit("ours")
					assert(git("switch", branch) == 0)
					commit("theirs")
					if detach then
						assert(git("switch", "--detach") == 0)
					end
					if rebase then
						local code, output = git("rebase", "main")
						assert(code ~= 0, output)
					end
					local _, head = git("rev-parse", "HEAD")
					local errors, asked = 0, 0
					vim.notify = function(_, level)
						errors = errors + (level == vim.log.levels.ERROR and 1 or 0)
					end
					vim.ui.input = function(_, cb)
						asked = asked + 1
						cb("y")
					end
					local task
					if route == "panel row" then
						task = { project = "project", path = task_file, cwd = vim.fs.dirname(task_file) }
					else
						if detach and not rebase then
							vim.fn.writefile({}, root .. "/artifacts/project/task.md")
						end
						vim.cmd.cd(worktree)
					end
					require("neoplane.helpers.prompt").mark_mergeable(task)
					local written = vim.fs.find("mergeable.txt", { path = root .. "/artifacts", limit = math.huge })
					result = {
						errors = errors,
						asked = asked,
						written = #written,
						head = written[1] and vim.fn.readfile(written[1])[1] == vim.trim(head) or nil,
					}
				]],
				{ route, case.detach, case.rebase }
			)
			local expected = case.rebase and { errors = 1, asked = 0, written = 0 }
				or { errors = 0, asked = 1, written = 1, head = true }
			assert.same(expected, child.lua_get("result"))
		end
	end
end

for _, route in ipairs({ "panel row", "current checkout" }) do
	T["mark_mergeable from the " .. route .. " refuses a running apply rebase"] = function()
		child.lua(
			[[
			local route = ...
			local root = vim.fn.tempname()
			require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
			local task_file = root .. "/artifacts/project/misc/feature/task.md"
			vim.fn.mkdir(vim.fs.dirname(task_file), "p")
			vim.fn.writefile({ "body" }, task_file)
			local paths = require("neoplane.terms.artifacts.paths")
			local worktree = root .. "/projects/project/" .. paths.source(task_file).branch
			vim.fn.mkdir(worktree, "p")
			local function git(...)
				local output = vim.fn.system({ "git", "-C", worktree, "-c", "user.name=t", "-c", "user.email=t@t", ... })
				assert(vim.v.shell_error == 0, output)
			end
			git("init", "-b", "main")
			for _, line in ipairs({ "base", "change" }) do
				vim.fn.writefile({ line }, worktree .. "/file")
				git("add", "file")
				git("commit", "-m", line)
			end
			local control = root .. "/hooks"
			vim.fn.mkdir(control, "p")
			local hook = control .. "/pre-applypatch"
			vim.fn.writefile({
				"#!/bin/sh",
				"touch '" .. control .. "/running'",
				"for _ in $(seq 200); do [ -e '" .. control .. "/finish' ] && exit 0; sleep 0.05; done",
				"exit 1",
			}, hook)
			vim.fn.setfperm(hook, "rwx------")
			git("config", "core.hooksPath", control)
			local job = vim.system({ "git", "-C", worktree, "-c", "user.name=t", "-c", "user.email=t@t", "rebase", "--apply", "--force-rebase", "HEAD~1" })
			assert(vim.wait(5000, function() return vim.uv.fs_stat(control .. "/running") ~= nil end))
			assert(paths.rebase_head(worktree) == nil and paths.in_apply_rebase(worktree))
			local errors, asked = 0, 0
			vim.notify = function(_, level) errors = errors + (level == vim.log.levels.ERROR and 1 or 0) end
			vim.ui.input = function(_, cb) asked = asked + 1; cb("y") end
			local task
			if route == "panel row" then
				task = { project = "project", path = task_file, cwd = vim.fs.dirname(task_file) }
			else
				vim.cmd.cd(worktree)
			end
			require("neoplane.helpers.prompt").mark_mergeable(task)
			result = { errors = errors, asked = asked, written = #vim.fs.find("mergeable.txt", { path = root .. "/artifacts", limit = math.huge }) }
			vim.fn.writefile({}, control .. "/finish")
			local finished = job:wait(5000)
			assert(finished.code == 0, finished.stderr)
		]],
			{ route }
		)
		assert.same({ errors = 1, asked = 0, written = 0 }, child.lua_get("result"))
	end
end

T["block and unblock select a task and active reason"] = function()
	child.lua([[
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local path = dir .. "/task.md"
		vim.fn.writefile({}, path)
		local item = { cwd = dir, path = path, parts = { "project", "task" }, block_reasons = { "access" } }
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

	assert.same({
		{
			"Project sample is a repository directly under the projects directory; forking needs a branch directory",
			4,
		},
	}, child.lua_get("notified"))
end

local original_lines = { "earlier", "one two", "three four", "five", "later" }

local select_implementations = {
	synchronous = "vim.ui.select = function(items, _, callback) callback(items[1]) end",
	floating = [[vim.ui.select = function(items, _, callback)
		local buf = vim.api.nvim_create_buf(false, true)
		local config = { relative = "editor", row = 1, col = 1, width = 10, height = 2 }
		local win = vim.api.nvim_open_win(buf, true, config)
		vim.schedule(function()
			vim.api.nvim_win_close(win, true)
			callback(items[1])
		end)
	end]],
	["in insert mode"] = [[vim.ui.select = function(items, _, callback)
		local buf = vim.api.nvim_create_buf(false, true)
		local config = { relative = "editor", row = 1, col = 1, width = 10, height = 2 }
		local win = vim.api.nvim_open_win(buf, true, config)
		vim.keymap.set("i", "<CR>", function()
			vim.api.nvim_win_close(win, true)
			vim.cmd.stopinsert()
			callback(items[1])
		end, { buffer = buf })
		vim.cmd.startinsert()
		vim.api.nvim_input("<CR>")
	end]],
}

local function create_task_from_selection(select_implementation, ...)
	child.lua(
		[[
		local lines, select_implementation = ...
		stub_cwd({})
		local artifacts = vim.fn.tempname()
		require("neoplane.config").dirs = { artifacts = artifacts, projects = artifacts .. "-projects" }
		vim.fn.mkdir(artifacts .. "/project", "p")
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, _, _, finish)
				created = contents
				finish(true)
			end,
		}
		package.loaded["neoplane.helpers.frontmatter"] = { statuses = function() return { "ready" } end }
		notified = {}
		vim.notify = function(message, level) table.insert(notified, { message, level }) end
		assert(loadstring(select_implementation))()
		source = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(source, 0, -1, false, lines)
		vim.fn.setreg('"', "kept")
		vim.keymap.set("x", "X", function()
			require("neoplane.prompts").run(
				require("neoplane.helpers.prompt").create_task(true, artifacts .. "/project/misc", "/root")
			)
		end)
	]],
		{ original_lines, select_implementation }
	)
	child.type_keys("1G0", "v", "l", "<Esc>")
	child.type_keys(...)
	child.api_notify.nvim_input("X")
end

local function answer_builtin_select(answer)
	assert(vim.wait(5000, function()
		return child.api.nvim_get_mode().mode == "c"
	end, 20))
	child.api_notify.nvim_input(answer)
end

local function source_lines()
	return child.lua_get("vim.api.nvim_buf_get_lines(source, 0, -1, false)")
end

local function assert_selection_deleted(case)
	eventually("created ~= nil")
	assert.same(case.text, child.lua_get("created"))
	assert.same(case.left, source_lines())
	assert.same("kept", child.fn.getreg('"'))
	assert.same({}, child.lua_get("notified"))
	assert.same({}, child.lua_get("vim.api.nvim_buf_get_extmarks(source, -1, 0, -1, {})"))
	assert.same("n", child.fn.mode())
end

for name, implementation in pairs(select_implementations) do
	T["create_task(true) deletes the selected text with a select that is " .. name] = function()
		create_task_from_selection(implementation, "2G0w", "v", "j0", "e")
		assert_selection_deleted({ text = "two\nthree", left = { "earlier", "one  four", "five", "later" } })
	end
end

for name, case in pairs({
	charwise = {
		keys = { "2G0w", "v", "j0", "e" },
		text = "two\nthree",
		left = { "earlier", "one  four", "five", "later" },
	},
	["charwise backwards"] = {
		keys = { "3G0e", "v", "b", "k", "0w" },
		text = "two\nthree",
		left = { "earlier", "one  four", "five", "later" },
	},
	["charwise with the line break"] = {
		keys = { "2G0w", "v", "$" },
		text = "two",
		left = { "earlier", "one three four", "five", "later" },
	},
	["charwise from a line break"] = {
		keys = { "2G0w", "v", "$", "o", "j0" },
		text = "\nt",
		left = { "earlier", "one twohree four", "five", "later" },
	},
	linewise = {
		keys = { "2G", "V", "j" },
		text = "one two\nthree four",
		left = { "earlier", "five", "later" },
	},
	blockwise = {
		keys = { "2G0l", "<C-v>", "2jl" },
		text = "ne\nhr\niv",
		left = { "earlier", "o two", "tee four", "fe", "later" },
	},
	["blockwise ending with $"] = {
		keys = { "2G0l", "<C-v>", "2j$" },
		text = "ne two\nhree four\nive",
		left = { "earlier", "o", "t", "f", "later" },
	},
	["blockwise upwards ending with $"] = {
		keys = { "4G0l", "<C-v>", "2k$" },
		text = "ne two\nhree four\nive",
		left = { "earlier", "o", "t", "f", "later" },
	},
	["blockwise from past the end of a line with virtualedit"] = {
		keys = { ":set virtualedit=block<CR>", "GA longer<Esc>", "04l", "<C-v>", "k2l" },
		text = "   \nr l",
		left = { "earlier", "one two", "three four", "five", "lateonger" },
	},
	["blockwise to past the end of a line with virtualedit"] = {
		keys = { ":set virtualedit=block<CR>", "2G06l", "<C-v>", "2j" },
		text = "o\nf\n ",
		left = { "earlier", "one tw", "three our", "five", "later" },
	},
}) do
	T["create_task(true) deletes exactly the selected text: " .. name] = function()
		create_task_from_selection("", unpack(case.keys))
		answer_builtin_select("1<CR>")
		assert_selection_deleted(case)
	end
end

T["create_task(true) keeps the selection when the status selection is cancelled"] = function()
	create_task_from_selection("", "2G", "V")
	answer_builtin_select("<CR>")
	child.lua("next_tick()")
	assert.same(vim.NIL, child.lua_get("created"))
	assert.same(original_lines, source_lines())
end

local deferred_select = "vim.ui.select = function(items, _, callback) choose = function() callback(items[1]) end end"

for name, case in pairs({
	["another buffer replaces it"] = {
		move = "vim.cmd.enew()",
		left = { "earlier", "one five", "later" },
	},
	["another window has a selection"] = {
		move = [[vim.cmd.new()
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "other", "other" })]],
		keys = { "1G", "V" },
		left = { "earlier", "one five", "later" },
	},
	["another window is in insert mode"] = {
		move = "vim.cmd.new()",
		keys = { "i", "typing" },
		left = { "earlier", "one five", "later" },
	},
	["another window is in terminal mode"] = {
		move = [[vim.cmd.new()
			vim.fn.jobstart({ "cat" }, { term = true })]],
		keys = { "i" },
		left = { "earlier", "one five", "later" },
	},
	["other lines of it are selected"] = {
		move = "",
		keys = { "G", "V" },
		left = { "earlier", "one five", "later" },
	},
	["other text of it is selected in Select mode"] = {
		move = "",
		keys = { "G0", "gh" },
		left = { "earlier", "one five", "later" },
	},
	["lines are added above it"] = {
		move = [[vim.api.nvim_buf_set_lines(source, 0, 0, false, { "added" })]],
		left = { "added", "earlier", "one five", "later" },
	},
}) do
	T["create_task(true) deletes the selection from its own buffer after " .. name] = function()
		create_task_from_selection(deferred_select, "2G0w", "v", "j$")
		eventually("choose ~= nil")
		child.type_keys("<Esc>")
		child.lua("vim.o.hidden = true\n" .. case.move)
		child.type_keys(case.keys or {})
		local other_lines = "vim.api.nvim_get_current_buf() ~= source and vim.api.nvim_buf_get_lines(0, 0, -1, false)"
		local before = child.lua_get(other_lines)
		child.lua("choose()")
		assert.same("two\nthree four", child.lua_get("created"))
		assert.same(case.left, source_lines())
		assert.same(before, child.lua_get(other_lines))
		assert.same({}, child.lua_get("notified"))
	end
end

T["create_task(true) deletes the captured occurrence after the same text is selected elsewhere"] = function()
	create_task_from_selection(deferred_select, "Gyy", "p", "2Gyy", "Gp", "2G", "V")
	eventually("choose ~= nil")
	child.type_keys("<Esc>", "G", "V")
	child.lua("choose()")
	assert.same({ "earlier", "three four", "five", "later", "later", "one two" }, source_lines())
end

T["create_task(true) deletes a line after another is added right above it"] = function()
	create_task_from_selection(deferred_select, "3G0", "V")
	eventually("choose ~= nil")
	child.type_keys("<Esc>", "3GO", "new", "<Esc>")
	child.lua("choose()")
	assert.same({ "earlier", "one two", "new", "five", "later" }, source_lines())
	assert.same({}, child.lua_get("notified"))
end

for name, case in pairs({
	["the selected line was deleted"] = {
		keys = { "2Gyy", "p", "2G0", "V" },
		edit = { "2Gdd" },
		left = original_lines,
	},
	["the last selected line was deleted"] = {
		keys = { "2Gyy", "2p", "2G0", "V", "j" },
		edit = { "3Gdd" },
		left = { "earlier", "one two", "one two", "three four", "five", "later" },
	},
	["the first selected line was joined into it"] = {
		keys = { "2Gyy", "p", "3G0", "V", "j" },
		edit = { "3GS", "<BS>", "<Esc>" },
		left = original_lines,
	},
}) do
	T["create_task(true) keeps the same text next to it after " .. name] = function()
		create_task_from_selection(deferred_select, unpack(case.keys))
		eventually("choose ~= nil")
		child.type_keys("<Esc>", case.edit)
		child.lua("choose()")
		assert.same(case.left, source_lines())
	end
end

for name, change in pairs({
	["the selected text changed"] = [[vim.api.nvim_buf_set_text(source, 1, 2, 1, 3, { "E" })]],
	["its lines were moved"] = 'vim.cmd("2move $ | $delete")',
	["its buffer was wiped"] = [[vim.cmd.new()
		vim.api.nvim_buf_delete(source, { force = true })]],
	["its buffer was closed and reopened"] = [[local file = vim.fn.tempname()
		vim.cmd.write(file)
		vim.cmd.new()
		vim.cmd.bdelete(source)
		vim.cmd.edit(file)
		assert(vim.api.nvim_get_current_buf() == source)]],
	["its buffer is not modifiable"] = "vim.bo[source].modifiable = false",
}) do
	T["create_task(true) creates the task and deletes nothing when " .. name] = function()
		create_task_from_selection(deferred_select, "3G", "V", "k")
		eventually("choose ~= nil")
		child.type_keys("<Esc>")
		child.lua(change)
		local before = child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)")
		child.lua("choose()")
		assert.same("one two\nthree four", child.lua_get("created"))
		assert.same(before, child.api.nvim_buf_get_lines(0, 0, -1, false))
		assert.same({
			{
				"The selection was not deleted: its lines changed, or its buffer was closed or is not modifiable",
				child.lua_get("vim.log.levels.WARN"),
			},
		}, child.lua_get("notified"))
	end
end

---Create a task input term filing into `project` while a file of another checkout is open, after `setup` made the
---checkouts of `project`. Type a draft, move it to another scope and submit it.
---@param setup string
local function task_input(setup)
	child.lua(
		[[
		local setup = ...
		root = vim.fn.tempname()
		vim.fn.mkdir(root, "p")
		root = vim.uv.fs_realpath(root)
		vim.env.HOME = root .. "/home"
		vim.fn.mkdir(vim.env.HOME, "p")
		vim.env.GIT_AUTHOR_NAME, vim.env.GIT_AUTHOR_EMAIL = "test", "test@example.com"
		vim.env.GIT_COMMITTER_NAME, vim.env.GIT_COMMITTER_EMAIL = "test", "test@example.com"
		function git(...)
			local output = vim.fn.system({ "git", ... })
			assert(vim.v.shell_error == 0, output)
		end
		require("neoplane.config").dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }
		require("neoplane.config").default_branches = { "main", "master" }
		project = root .. "/projects/filing"
		target = root .. "/artifacts/filing/misc"
		vim.fn.mkdir(target, "p")
		load(setup)()
		local opening = root .. "/projects/opening/main"
		git("init", "-b", "main", opening)
		vim.cmd.cd(opening)
		vim.cmd.edit(opening .. "/file.lua")
		package.loaded["neoplane.harness"] = {
			create_task = function(contents, directory, _, finish)
				created = { contents = contents, directory = directory }
				finish(true)
			end,
		}
		vim.ui.select = function(items, _, pick)
			pick(items[#items], #items)
		end
		vim.ui.input = function(_, pick)
			pick("moved")
		end
		local terms = require("neoplane.terms")
		local input = terms.input
		terms.input = function(opts)
			item = input(opts)
			return item
		end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").create_task(false, target, opening, "ready"))
	]],
		{ setup }
	)
	wait_input()
	child.lua([[opened_cwd = item.cwd]])
	child.type_keys("the draft", "<Esc>", "<C-s>")
	eventually([[vim.wo.winbar:find("moved", 1, true) ~= nil]])
	child.lua([[scoped_cwd = item.cwd]])
	child.type_keys("<C-CR>")
	eventually([[created ~= nil]])
	assert.same(child.lua_get("root .. '/artifacts/filing/moved'"), child.lua_get("created.directory"))
	assert.same("the draft", child.lua_get("created.contents"))
	assert.same(child.lua_get("opened_cwd"), child.lua_get("scoped_cwd"))
	return child.lua_get("opened_cwd")
end

local function clone_bare_container()
	return [[
		git("init", "-b", "main", root .. "/origin")
		git("-C", root .. "/origin", "commit", "--allow-empty", "-m", "init")
		git("clone", "--bare", root .. "/origin", project .. "/.git")
	]]
end

for name, case in pairs({
	["its default checkout"] = {
		[[
			git("init", "-b", "master", project .. "/master")
			vim.fn.mkdir(project .. "/other", "p")
		]],
		"project .. '/master'",
	},
	["its first configured default checkout"] = {
		[[
			git("init", "-b", "main", project .. "/main")
			git("init", "-b", "master", project .. "/master")
		]],
		"project .. '/main'",
	},
	["its direct repository"] = { [[git("init", "-b", "main", project)]], "project" },
	["its repository holding ordinary default branch folders"] = {
		[[
			git("init", "-b", "trunk", project)
			vim.fn.mkdir(project .. "/main", "p")
			vim.fn.mkdir(project .. "/master", "p")
		]],
		"project",
	},
	["HOME when it has no directory"] = { "", "vim.env.HOME" },
	["HOME when its directory is empty"] = { [[vim.fn.mkdir(project, "p")]], "vim.env.HOME" },
	["HOME when its default branch has no checkout"] = { clone_bare_container(), "vim.env.HOME" },
}) do
	T["a task input term runs in the filing project at " .. name .. " and keeps it across scopes"] = function()
		local cwd = task_input(case[1])

		assert.same(child.lua_get(case[2]), cwd)
	end
end

return T
