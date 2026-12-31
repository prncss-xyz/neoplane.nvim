local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				local root = vim.fn.tempname()
				vim.env.XDG_STATE_HOME = root .. "/state"
				project, folder = root .. "/projects/sample/main", root .. "/artifacts/sample/scope/feature"
				vim.fn.mkdir(project, "p")
				vim.fn.mkdir(folder, "p")
				vim.cmd.cd(project)
				config = {
					dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" },
					default_branches = { "main" },
					steps = {}, task_commands = {}, middlewares = {}, commands = {}, tasks = {},
					max_parallel_flows = 1, on_status = function() end,
				}
				package.loaded["neoplane.config"] = config
				function file(name) return folder .. "/" .. name end
				function save(name, metadata)
					local lines = { "---" }
					vim.list_extend(lines, metadata or { "approved: true" })
					vim.list_extend(lines, { "---", "", "body" })
					vim.fn.writefile(lines, file(name))
				end
				function raw(name, lines) vim.fn.writefile(lines, file(name)) end
				function erase(name) assert(vim.fn.delete(file(name)) == 0) end
				function edit(name) vim.cmd.edit(vim.fn.fnameescape(file(name))) end
				function snapshot(task, flat, dir)
					dir = dir or folder
					local present = {}
					for name in vim.fs.dir(dir) do present[name] = true end
					return { path = dir .. "/" .. (task or "task.md"), project = "sample", cwd = dir,
						parts = { "sample", "scope", vim.fs.basename(dir) }, flat = flat or false, present = present }
				end
				paths = require("neoplane.terms.artifacts.paths")
				tasks = require("neoplane.terms.artifacts.tasks")
				tasks.get = function() return { snapshot() } end
				tasks.executables = function() return {} end
				tasks.subscribe = function() end
				tasks.refresh = function(done) done() end
				commands = require("neoplane.terms.artifacts.commands")
				auto = require("neoplane.terms.artifacts.auto")
				active = require("neoplane.terms.artifacts.active")
				yaml = require("neoplane.yaml")
				terms = require("neoplane.terms")
				git = require("neoplane.git")
				git.ensure_project = function(_, done) done(project) end
				git.ensure_worktree = function(_, done) done(true) end
				checked, dispatches, expansions, notices = {}, {}, {}, {}
				paths.checkouts = function(path)
					table.insert(checked, path)
					return { project }
				end
				paths.checkout_resolver = function() return paths.checkouts end
				vim.notify = function(message) table.insert(notices, message) end
				function configure(source)
					local step = {
						name = "run", source = source, auto = {}, variants = { "first", "second" },
						command = function(vars) table.insert(expansions, vars.source); return "echo {source}" end,
					}
					config.steps = { step }
					return step
				end
				-- Observe the real command pipeline at its last boundary; avoid spawning a job in routing tests.
				terms.start = function(definition, pending)
					local source = definition.step_source
					table.insert(dispatches, { source = source, cmd = definition.cmd,
						marker = vim.endswith(source, ".md") and yaml.read_file(source) or nil })
					if definition.auto_launch then definition.auto_launch.started = true end
					terms.finish_fork(pending)
				end
				function definitions(name)
					return commands.for_file({ file = file(name), cwd = project, steps = config.steps, executables = false })
				end
				function picker(name)
					edit(name)
					local entries, choose
					vim.ui.select = function(items, _, done) entries, choose = items, done end
					commands.select_for_current_file()
					return entries, choose
				end
				function upcoming() return auto.upcoming()[1] end
				function enter_mode(mode)
					vim.ui.select = function(_, _, done) done(mode) end
					auto.auto_trigger_next()
				end
				save("task.md", { "status: ready" })
			]])
		end,
		post_once = child.stop,
	},
})

for _, route in ipairs({ "picker", "auto mode", "presence" }) do
	T["winner, approval, and launch inputs agree via " .. route] = function()
		child.lua("route = " .. vim.inspect(route))
		child.lua([[
			local step = configure({ "early.md", "late.md", "input.txt" })
			local function linked(name) return vim.fs.dirname(project) .. "/linked-" .. name end
			paths.checkouts = function(path)
				table.insert(checked, path)
				return { linked(vim.fs.basename(path)) }
			end
			git.default_branch_ref = vim.fs.basename
			step.command = function(vars)
				table.insert(expansions, vars.source)
				return "echo {source} # {source_branch}"
			end
			save("early.md")
			local bom = "\239\187\191"
			raw("late.md", { bom .. "---", "approved: true", "extra: [one, two]", "---", "", "body" })
			local function check(expected, variant)
				checked, dispatches, expansions = {}, {}, {}
				if route == "picker" then
					for _, name in ipairs({ "early.md", "late.md", "input.txt" }) do
						if vim.fn.filereadable(file(name)) == 1 then
							local entries, choose = picker(name)
							assert(#entries == (name == expected and 2 or 0), name .. ": " .. vim.inspect(entries))
							if #entries > 0 then choose(entries[variant or 1]) end
						end
					end
				elseif route == "auto mode" then
					local item = upcoming()
					assert((item and item.file) == (expected and file(expected)))
					assert(not item or item.cwd == linked(expected), vim.inspect(item))
					if auto.mode() == "off" then enter_mode("max") end
					auto.wake()
					if expected then assert(vim.wait(3000, function() return #dispatches > 0 end), vim.inspect(notices)) end
				else
					auto.check({ snapshot() })
				end
				if not expected then
					assert(#dispatches == 0 and #expansions == 0, vim.inspect(dispatches))
					return
				end
				local is_markdown = vim.endswith(expected, ".md")
				assert(#dispatches == (route == "presence" and not is_markdown and 2 or 1), vim.inspect(dispatches))
				local source = file(expected)
				for _, run in ipairs(dispatches) do
					assert(run.source == source and run.cmd == 'echo "' .. source .. '" # linked-' .. expected, vim.inspect(run))
					if is_markdown then
						assert(run.marker.approved == true and run.marker.step == (variant == 2 and "run:second" or "run:first"))
						assert(run.marker.time:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
						if expected == "late.md" then assert(vim.deep_equal(run.marker.extra, { "one", "two" })) end
						local lines = vim.fn.readfile(source)
						assert(lines[#lines - 1] == "" and lines[#lines] == "body", vim.inspect(lines))
					else
						assert(vim.deep_equal(vim.fn.readfile(source), { "non-Markdown" }))
					end
				end
				assert(vim.tbl_contains(checked, source), vim.inspect(checked))
				for _, expanded in ipairs(expansions) do assert(expanded == '"' .. source .. '"', expanded) end
			end
			check("late.md", route == "picker" and 2 or nil)
			local committed = assert(io.open(file("late.md"), "rb"))
			assert(committed:read(3) == bom, "the marker write removed the UTF-8 BOM")
			committed:close()
			assert(#definitions("early.md") == 0 and not upcoming(), "other routes must see the same marker")
			check(nil)
			for _, entry in ipairs({ {}, { "approved: false" }, { 'approved: "true"' }, { "approved: [" },
				{ "approved: true", 'step: ""' }, { "approved: true", "step: false" },
				{ "approved: true", "step: null" }, { "approved: true", "step: other:variant" } }) do
				save("late.md", entry)
				check(nil)
			end
			save("late.md", { "approved: true", "extra: [one, two]" })
			check("late.md") -- approval/marker changes need no presence change
			erase("late.md")
			check("early.md")
			raw("input.txt", { "non-Markdown" })
			check("input.txt")
			if route == "presence" then
				local count = #dispatches
				auto.check({ snapshot() })
				assert(#dispatches == count, "non-Markdown variants retain presence tracking")
			end
			erase("input.txt")
			erase("early.md")
			check(nil)
		]])
	end
end

T["flat tasks never pair with flat or unrelated artifacts, even with no source configured"] = function()
	child.lua([[
		erase("task.md")
		for _, name in ipairs({ "x.task.md", "x.plan.md", "plan.md", "go.txt" }) do save(name) end
		local flat = snapshot("x.task.md", true)
		tasks.get = function() return { flat } end
		for _, sourced in ipairs({ true, false }) do
			local step = configure(sourced and { "task.md", "plan.md" } or nil)
			step.auto = { "go.txt" }
			for _, name in ipairs({ "x.task.md", "x.plan.md", "plan.md" }) do assert(#picker(name) == 0, name) end
			assert(not upcoming())
			auto.check({ flat })
			assert(#dispatches == 0 and #expansions == 0)
		end
	]])
end

T["a source that opens but cannot be read is refused without raising"] = function()
	child.lua([[
		configure({ "early.md", "late.md" })
		save("early.md")
		local source = require("neoplane.terms.artifacts.lifecycle_source")
		local selection = assert(source.resolve(config.steps[1], file("task.md")))
		assert(#definitions("early.md") == 2 and upcoming())
		assert(vim.uv.fs_symlink("/proc/self/mem", file("late.md")))
		assert(#definitions("late.md") == 0 and #definitions("early.md") == 0 and not upcoming())
		local reason, failure = source.check(assert(source.resolve(config.steps[1], file("task.md"))))
		assert(reason == "cannot read the source frontmatter" and failure:find("/mem: ", 1, true), failure)
		assert(source.check(selection) == "the winning source changed")
		assert(#notices == 0 and #dispatches == 0)
	]])
end

T["a stale picker or upcoming item explains the refusal without redirecting"] = function()
	child.lua([[
		configure({ "early.md", "late.md" })
		save("early.md")
		local entries, choose = picker("early.md")
		local item = assert(upcoming())
		save("late.md")
		local original_window = vim.api.nvim_get_current_win()
		choose(entries[1])
		local current_upcoming = auto.upcoming
		auto.upcoming = function() return { item } end
		assert(auto.trigger_next() == nil)
		assert(#notices == 2 and notices[1]:find("winning source changed", 1, true)
			and notices[2]:find("winning source changed", 1, true), vim.inspect(notices))
		assert(#dispatches == 0 and vim.api.nvim_get_current_win() == original_window)
		auto.upcoming = current_upcoming
		assert(auto.trigger_task(file("task.md")))
		assert(#dispatches == 1 and dispatches[1].source == file("late.md"))
	]])
end

T["confirmation revalidates unsaved edits, approval and markers without relying on events"] = function()
	child.lua([[
		local step = configure("late.md")
		step.command = { cmd = "echo {source}", confirm = true }
		local confirm
		package.loaded["neoplane.helpers.confirm"] = function(_, done) confirm = done end
		for _, change in ipairs({ "dirty", "approval", "marker" }) do
			save("late.md")
			local entries, choose = picker("late.md")
			choose(entries[1])
			assert(confirm)
			if change == "dirty" then
				vim.cmd("noautocmd normal! Goedited")
			else
				save("late.md", change == "approval" and { "approved: false" } or { "approved: true", "step: false" })
			end
			confirm(true)
			confirm = nil
			assert(#dispatches == 0)
			if change == "dirty" then
				assert(vim.bo.modified and vim.fn.getline("$") == "edited")
				assert(yaml.read_file(file("late.md")).step == nil)
				vim.cmd("edit!")
			end
		end
		assert(#notices == 3 and notices[1]:find("unsaved edits", 1, true)
			and notices[2]:find("saved approved", 1, true) and notices[3]:find("saved step marker", 1, true), vim.inspect(notices))
		save("late.md", { "approved: false" })
		vim.cmd("edit!")
		vim.api.nvim_buf_set_lines(0, 1, 2, false, { "approved: true" })
		assert(#definitions("late.md") == 0 and not upcoming())
		auto.check({ snapshot() })
		assert(#dispatches == 0 and not yaml.read_file(file("late.md")).approved)
	]])
end

for _, route in ipairs({ "auto mode", "presence" }) do
	T["a deferred checkout refuses a changed winning source without holding a slot via " .. route] = function()
		child.lua("route = " .. vim.inspect(route))
		child.lua([[
			configure({ "early.md", "late.md" })
			save("early.md")
			local done
			local preparations = 0
			git.ensure_worktree = function(_, ready)
				assert(not done, "another variant prepared during the same batch")
				preparations, done = preparations + 1, ready
			end
			if route == "auto mode" then
				enter_mode("max")
				assert(vim.wait(3000, function() return done ~= nil end), vim.inspect(notices))
			else
				auto.check({ snapshot() })
			end
			assert(done and preparations == 1 and active.is_busy(file("task.md")))
			assert(#definitions("early.md") == 0 and not upcoming())
			save("late.md", { "approved: false" })
			local ready = done
			done = nil
			ready(true)
			assert(#dispatches == 0 and #notices == 0 and preparations == 1)
			assert(not active.is_busy(file("task.md")) and active.auto_step_count() == 0)
			assert(next(active.occupancy().projects) == nil and yaml.read_file(file("early.md")).step == nil)
			assert(auto.mode() == (route == "auto mode" and "max" or "off"))
			erase("late.md")
			git.ensure_worktree = function(_, complete) complete(true) end
			if route == "auto mode" then
				auto.wake()
				assert(vim.wait(3000, function() return #dispatches > 0 end), vim.inspect(notices))
			else
				auto.check({ snapshot() })
			end
			assert(#dispatches == 1 and dispatches[1].marker.step == "run:first", vim.inspect(dispatches))
		]])
	end
end

T["a refused non-Markdown presence variant retries without repeating pending or handed-off variants"] = function()
	child.lua([[
		local step = configure({ "input.txt", "later.md" })
		step.command = "echo {variant} {source}"
		raw("input.txt", { "input" })
		local ready = {}
		git.ensure_worktree = function(_, done) table.insert(ready, done) end
		auto.check({ snapshot() })
		assert(#ready == 2 and active.auto_step_count() == 2)
		auto.check({ snapshot() })
		assert(#ready == 2, "a pending presence variant was prepared twice")
		save("later.md")
		ready[1](true)
		assert(#dispatches == 0 and active.auto_step_count() == 1)
		erase("later.md")
		ready[2](true)
		assert(#dispatches == 1 and dispatches[1].cmd:find("second", 1, true))
		auto.check({ snapshot() })
		assert(#ready == 3 and active.auto_step_count() == 1, "the handed-off variant was prepared again")
		ready[3](true)
		auto.check({ snapshot() })
		assert(#ready == 3 and #notices == 0 and active.auto_step_count() == 0)
		assert(#dispatches == 2 and dispatches[2].cmd:find("first", 1, true), vim.inspect(dispatches))
	]])
end

for _, mode in ipairs({ "max", "isolate" }) do
	T["an ambiguous winning source refuses manual and automatic advancement in " .. mode] = function()
		child.lua(
			[[
		local mode = ...
		configure({ "early.md", "late.md" })
		local other_source, ready
		if mode == "isolate" then
			save("task.md", { "isolate: true" })
			local other = vim.fs.dirname(folder) .. "/other"
			vim.fn.mkdir(other, "p")
			vim.fn.writefile({ "---", "isolate: true", "---" }, other .. "/task.md")
			other_source = other .. "/early.md"
			vim.fn.writefile({ "---", "approved: true", "---" }, other_source)
			tasks.get = function() return { snapshot(), snapshot(nil, false, other) } end
			git.ensure_worktree = function(_, done) ready = done end
		end
		save("early.md")
		paths.checkouts = function(path)
			return path == file("late.md") and { project, project .. "-other" } or { project }
		end
		local initial = assert(upcoming())
		assert(initial.cwd == project and initial.file == file("early.md"))
		save("late.md")
		local ambiguous = assert(upcoming())
		assert(ambiguous.file == file("late.md") and ambiguous.cwd == nil)
		assert(auto.trigger_task(initial.task.path) == nil)
		assert(#notices == 1 and notices[1]:find("checkout", 1, true)
			and notices[1]:find(file("late.md"), 1, true), vim.inspect(notices))
		local add = active.add
		local reservations = 0
		active.add = function(path, ...)
			if path == file("task.md") then
				reservations = reservations + 1
				assert(reservations == 1, "reservation churn retried the ambiguous source")
			end
			return add(path, ...)
		end
		local refuse = commands.refuse
		local refused = 0
		commands.refuse = function(...)
			refused = refused + 1
			return refuse(...)
		end
		notices = {}
		enter_mode(mode)
		assert(vim.wait(3000, function() return refused > 0 end))
		assert(refused == 1 and reservations == 0 and auto.mode() == mode and #notices == 0,
			vim.inspect({ refused = refused, reservations = reservations, mode = auto.mode(), notices = notices }))
		if other_source then
			assert(ready and #dispatches == 0, "isolate did not prepare the next task in the same pass")
			ready(true)
			assert(#dispatches == 1 and dispatches[1].source == other_source, vim.inspect(dispatches))
		else
			assert(active.occupancy().count == 0 and #dispatches == 0)
		end
		assert(yaml.read_file(file("early.md")).step == nil and yaml.read_file(file("late.md")).step == nil)
	]],
			{ mode }
		)
	end
end

T["isolate clears a reservation on immediate source refusal and prepares the next task in that pass"] = function()
	child.lua([[
		local step = configure("input.md")
		save("task.md", { "isolate: true" })
		save("input.md")
		local other = vim.fs.dirname(folder) .. "/other"
		vim.fn.mkdir(other, "p")
		vim.fn.writefile({ "---", "isolate: true", "---" }, other .. "/task.md")
		vim.fn.writefile({ "---", "approved: true", "---" }, other .. "/input.md")
		tasks.get = function() return { snapshot(), snapshot(nil, false, other) } end
		local refused_source = false
		step.command = function(vars)
			if vars.source == '"' .. file("input.md") .. '"' then
				save("input.md", { "approved: false" })
				refused_source = true
			end
			return "echo {source}"
		end
		local refreshed = false
		tasks.refresh = function(done)
			if not refreshed then
				refreshed = true
				done()
			end
		end
		local ready
		git.ensure_worktree = function(_, done) ready = done end
		enter_mode("isolate")
		assert(vim.wait(3000, function() return refused_source end))
		assert(ready and not active.is_busy(file("task.md")) and active.is_busy(other .. "/task.md"))
		assert(#notices == 0 and #dispatches == 0)
		ready(true)
		assert(#dispatches == 1 and dispatches[1].source == other .. "/input.md", vim.inspect(dispatches))
	]])
end

for _, order in ipairs({ "after refusal", "before refusal", "before refusal with a handed-off sibling" }) do
	T["presence follower observation " .. order .. " preserves takeover deduplication"] = function()
		child.lua(
			[[
		local order = ...
		local partial = order == "before refusal with a handed-off sibling"
		local step = configure({ "input.txt", "later.md" })
		if partial then
			step.command = "echo {variant} {source}"
		else
			step.variants = nil
		end
		raw("input.txt", { "input" })
		local ready = {}
		git.ensure_worktree = function(_, done) table.insert(ready, done) end
		auto.check({ snapshot() })
		local variants = partial and 2 or 1
		assert(#ready == variants and active.auto_step_count() == variants)
		if partial then
			ready[2](true)
			assert(#dispatches == 1 and dispatches[1].cmd:find("second", 1, true))
		end
		local lock = vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
		local function follow()
			vim.fn.writefile({ tostring(vim.uv.os_getppid()) }, lock)
			auto.check({ snapshot() })
			assert(#ready == variants, "the follower prepared another run")
		end
		if order == "after refusal" then
			save("later.md")
			ready[1](true)
			erase("later.md")
			follow()
		else
			follow()
			assert(active.auto_step_count() == 1, "the follower must observe a pending variant")
			ready[1](true) -- The deferred run now fails the lock guard; do not check again until takeover.
		end
		assert(#dispatches == (partial and 1 or 0) and active.auto_step_count() == 0)
		git.ensure_worktree = function(_, done) done(true) end
		vim.fn.writefile({ "99999999" }, lock)
		auto.check({ snapshot() })
		assert(#dispatches == (partial and 2 or 0), "takeover lost follower or variant progress: " .. vim.inspect(dispatches))
		if partial then assert(dispatches[2].cmd:find("first", 1, true)) end
		assert(vim.fn.readfile(lock)[1] == tostring(vim.uv.os_getpid()))
		local dispatched = #dispatches
		erase("input.txt")
		auto.check({ snapshot() })
		raw("input.txt", { "input" })
		auto.check({ snapshot() })
		assert(#dispatches == dispatched + variants, "losing readiness did not rearm the trigger")
	]],
			{ order }
		)
	end
end

T["an ambiguous isolated Markdown presence trigger does not schedule another wake"] = function()
	child.lua([[
		configure("input.md")
		save("task.md", { "isolate: true" })
		save("input.md")
		paths.checkouts = function() return { project, project .. "-other" } end
		local get = tasks.get
		tasks.get = function() return {} end
		local initialized = false
		tasks.refresh = function(done) done(); initialized = true end
		enter_mode("isolate")
		assert(vim.wait(3000, function() return initialized end))
		tasks.get = get
		tasks.start = function() end
		auto.start()
		local refreshes = 0
		-- Count a forced refresh without letting a regression reschedule forever.
		tasks.refresh = function() refreshes = refreshes + 1 end
		auto.check({ snapshot() })
		local drained = false
		vim.schedule(function() drained = true end)
		assert(vim.wait(3000, function() return drained end))
		assert(refreshes == 0 and #dispatches == 0 and active.occupancy().count == 0, refreshes)
		assert(#notices == 1 and notices[1]:find("found 2", 1, true), vim.inspect(notices))
		assert(auto.mode() == "isolate" and yaml.read_file(file("input.md")).step == nil)
	]])
end

T["a presence launch still needs the auto lock after checkout preparation"] = function()
	child.lua([[
		configure("input.md")
		save("input.md")
		local ready
		git.ensure_worktree = function(_, done) ready = done end
		auto.check({ snapshot() })
		assert(ready and active.auto_step_count() == 1)
		auto.release()
		ready(true)
		assert(#notices == 0 and #dispatches == 0 and active.auto_step_count() == 0)
		assert(yaml.read_file(file("input.md")).step == nil)
		git.ensure_worktree = function(_, done) done(true) end
		auto.check({ snapshot() })
		assert(#dispatches == 1 and dispatches[1].marker.step == "run:first")
	]])
end

T["aliased source claims survive reentry during serialization and detect live alias edits"] = function()
	child.lua([[
		local first = configure("input.md")
		local alias = { name = "alias", source = "alias.md", command = "echo {source}" }
		config.steps = { first, alias }
		save("input.md")
		assert(vim.uv.fs_symlink(file("input.md"), file("alias.md")))
		local direct, alternate = definitions("input.md")[1], definitions("alias.md")[1]
		assert(direct and alternate)
		local alias_buf = vim.fn.bufadd(file("alias.md"))
		vim.fn.bufload(alias_buf)
		local write_lines = yaml.write_lines
		yaml.write_lines = function(...)
			assert(commands.run(alternate) == false, "alias admitted during a pending claim")
			vim.api.nvim_buf_set_lines(alias_buf, -1, -1, false, { "changed only in memory" })
			return write_lines(...)
		end
		commands.run(direct)
		assert(#dispatches == 0 and #notices == 2 and notices[1]:find("pending run", 1, true)
			and notices[2]:find("unsaved edits", 1, true), vim.inspect(notices))
		assert(not active.is_busy(file("task.md")) and yaml.read_file(file("input.md")).step == nil)
		assert(vim.bo[alias_buf].modified and #definitions("input.md") == 0)
		vim.api.nvim_buf_delete(alias_buf, { force = true })
		yaml.write_lines = write_lines
		commands.run(alternate)
		assert(#dispatches == 1 and dispatches[1].source == file("alias.md"))
		assert(vim.uv.fs_lstat(file("alias.md")).type == "link" and yaml.read_file(file("input.md")).step == "alias")
		assert(#definitions("input.md") == 0)
	]])
end

T["only a successful disk commit consumes eligibility, even when preparation or refresh is cancelled"] = function()
	child.lua([[
		configure({ "input.md", "new.md" })
		save("input.md")
		local original_fork = terms.fork
		local pending
		terms.fork = function(...)
			pending = original_fork(...)
			return pending
		end
		local done
		git.ensure_worktree = function(_, ready) done = ready end
		commands.run(definitions("input.md")[1])
		pending.term:kill()
		done(true)
		assert(not active.is_busy(file("task.md")) and #dispatches == 0 and #definitions("input.md") == 2)
		git.ensure_worktree = function(_, ready) ready(true) end
		local rename = vim.uv.fs_rename
		vim.uv.fs_rename = function(from, to)
			if to == file("input.md") then return nil, "injected rename error" end
			return rename(from, to)
		end
		local ok, err = pcall(commands.run, definitions("input.md")[1])
		vim.uv.fs_rename = rename
		assert(not ok and tostring(err):find("injected rename error", 1, true), tostring(err))
		assert(not active.is_busy(file("task.md")) and #dispatches == 0 and #definitions("input.md") == 2)
		for name in vim.fs.dir(folder) do assert(not vim.startswith(name, ".neoplane-step-"), name) end
		edit("input.md")
		local reloaded = false
		vim.api.nvim_create_autocmd("BufReadPost", { buffer = 0, once = true, callback = function()
			reloaded = true
			assert(yaml.read_file(file("input.md")).step == "run:first")
			pending.term:kill()
		end })
		commands.run(definitions("input.md")[1])
		assert(reloaded and not active.is_busy(file("task.md")) and #dispatches == 0)
		assert(yaml.read_file(file("input.md")).step == "run:first" and #definitions("input.md") == 0)
		save("input.md")
		vim.cmd("edit!")
		vim.api.nvim_create_autocmd("BufReadPost", { buffer = 0, once = true, callback = function()
			save("new.md")
		end })
		commands.run(definitions("input.md")[1])
		assert(#notices == 1 and notices[1]:find("winning source changed", 1, true), vim.inspect(notices))
		assert(#dispatches == 0 and yaml.read_file(file("input.md")).step == "run:first")
	]])
end

T["a saved marker survives failed handoff, approval toggles, and a different session"] = function()
	child.lua([[
		local step = configure("input.md")
		local body = "\r\nbody\r\nsecond line without an ending"
		local input = assert(io.open(file("input.md"), "wb"))
		input:write("---\r\napproved: true\r\nextra: retained\r\n---\r\n" .. body)
		input:close()
		local start = terms.start
		terms.start = function() error("injected handoff failure") end
		local ok, err = pcall(commands.run, definitions("input.md")[1])
		terms.start = start
		assert(not ok and tostring(err):find("injected handoff failure", 1, true))
		local committed = assert(io.open(file("input.md"), "rb"))
		local text = committed:read("*a")
		committed:close()
		assert(text:sub(-#body) == body)
		assert(yaml.read_file(file("input.md")).extra == "retained" and not active.is_busy(file("task.md")))
		edit("input.md")
		local toggle = require("neoplane.helpers.frontmatter").toggle_step_approval
		toggle()
		toggle()
		assert(yaml.read_file(file("input.md")).approved and #definitions("input.md") == 0 and not upcoming())
		auto.check({ snapshot() })
		assert(#dispatches == 0)
		local script = vim.fn.tempname() .. ".lua"
		assert(vim.fn.writefile({
			"package.path = " .. vim.inspect(package.path),
			"local select = require('neoplane.terms.artifacts.lifecycle_source').select",
			("assert(select({ source = %q }, %q) == nil)"):format(step.source, file("task.md")),
		}, script) == 0)
		local result = vim.system({ vim.v.progpath, "-u", "NONE", "-l", script }, { text = true }):wait(5000)
		vim.fn.delete(script)
		assert(result.code == 0, result.stderr)
	]])
end

T["a template that changes the winner cannot redirect a presence launch in the same pass"] = function()
	child.lua([[
		local step = configure({ "early.md", "late.md" })
		save("early.md")
		enter_mode("max")
		-- Drain the mode pick's scheduled refresh while the task is still ineligible.
		local get = tasks.get
		tasks.get = function() return {} end
		local refreshed = false
		tasks.refresh = function(done) done(); refreshed = true end
		assert(vim.wait(3000, function() return refreshed end))
		tasks.get = get
		step.command = function(vars)
			if vars.source == '"' .. file("early.md") .. '"' then
				save("late.md")
				error("template failed after its input became stale")
			end
			return "echo {source}"
		end
		auto.check({ snapshot() })
		assert(#notices == 0 and #dispatches == 0 and not active.is_busy(file("task.md")))
		assert(yaml.read_file(file("early.md")).step == nil and yaml.read_file(file("late.md")).step == nil)
		auto.check({ snapshot() })
		assert(#dispatches == 1 and dispatches[1].source == file("late.md"))
	]])
end

T["an unreadable winning Markdown source blocks earlier sources on all routes"] = function()
	child.lua([[
		configure({ "early.md", "late.md" })
		save("early.md")
		save("late.md")
		local open = io.open
		io.open = function(path, ...)
			if path == file("late.md") then return nil, "injected read error" end
			return open(path, ...)
		end
		assert(#definitions("early.md") == 0 and #definitions("late.md") == 0 and not upcoming())
		auto.check({ snapshot() })
		assert(#dispatches == 0 and #notices == 0)
	]])
end

T["unsourced lifecycle steps still write the marker, and task commands do not consume it"] = function()
	child.lua([[
		configure("input.md")
		local command = { name = "command", source = "input.md", auto = {}, command = { cmd = "echo {source}", hidden = true } }
		config.task_commands = { command }
		save("input.md", { "approved: false" })
		local entries, choose = picker("input.md")
		assert(#entries == 1 and entries[1].name:match("^command:"))
		choose(entries[1])
		auto.check({ snapshot() })
		assert(#dispatches == 2 and not dispatches[1].marker.step and not dispatches[2].marker.step)
		save("input.md")
		vim.cmd("edit!")
		configure(nil).command = { cmd = "echo {source}", hidden = true }
		commands.run(definitions("input.md")[1])
		assert(#dispatches == 3 and dispatches[3].marker.step == "run:first" and dispatches[3].marker.approved)
		configure("input.md")
		assert(#definitions("input.md") == 0 and not upcoming())
	]])
end

T["a stale manual definition selected under text lock waits without moving focus or writing"] = function()
	child.lua([[
		configure("input.md")
		save("input.md")
		edit("input.md")
		local definition = definitions("input.md")[1]
		local win, buf, mode = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf(), vim.api.nvim_get_mode().mode
		local detached = vim.api.nvim_create_buf(false, true)
		assert(vim.api.nvim_buf_attach(detached, false, { on_detach = function()
			assert(require("neoplane.helpers.text_lock").is_locked())
			commands.run(definition)
			assert(#dispatches == 0 and #notices == 0)
			save("input.md", { "approved: false" })
		end }))
		vim.api.nvim_buf_delete(detached, { force = true })
		assert(vim.wait(3000, function() return #notices == 1 end), vim.inspect(notices))
		assert(#dispatches == 0 and notices[1]:find("saved approved", 1, true))
		assert(vim.api.nvim_get_current_win() == win and vim.api.nvim_get_current_buf() == buf and vim.api.nvim_get_mode().mode == mode)
	]])
end

return T
