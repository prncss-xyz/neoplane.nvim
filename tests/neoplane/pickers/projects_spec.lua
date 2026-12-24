local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				root = vim.fn.tempname()
				local projects = root .. "/projects"
				main = projects .. "/sample/main"
				linked = projects .. "/sample/feature space"
				unrelated = projects .. "/sample/other"
				vim.fn.mkdir(root .. "/artifacts", "p")
				vim.fn.mkdir(main .. "/.git/worktrees/feature", "p")
				vim.fn.mkdir(main .. "/src", "p")
				vim.fn.mkdir(linked, "p")
				vim.fn.mkdir(unrelated .. "/.git", "p")
				vim.fn.writefile({ "gitdir: " .. main .. "/.git/worktrees/feature" }, linked .. "/.git")
				vim.fn.writefile({ "../.." }, main .. "/.git/worktrees/feature/commondir")
				package.loaded["neoplane.config"] = {
					dirs = { projects = projects, artifacts = root .. "/artifacts" },
					tasks = { default_status = "ready", status = { { name = "ready" } } },
					open_files_do_not_replace_types = {},
				}
				Snacks = { picker = { pick = function(opts) picker_opts = opts end } }
				tasks = require("neoplane.terms.artifacts.tasks")
				pickers = require("neoplane.pickers.projects")
				function ready()
					assert(vim.wait(3000, function() return tasks.projects() ~= nil end, 20))
				end
				function pick(worktrees)
					if worktrees then pickers.pick_worktree() else pickers.pick_project() end
					return picker_opts.finder({}, {})
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["warm pickers use the shared index without filesystem scans or processes"] = function()
	child.lua([[
		ready()
		vim.cmd.tcd(main .. "/src")
		local system, scandir, stat = vim.fn.system, vim.uv.fs_scandir, vim.uv.fs_stat
		local function unexpected() error("Picker performed IO") end
		vim.fn.system, vim.uv.fs_scandir, vim.uv.fs_stat = unexpected, unexpected, unexpected
		local projects = pick(false)
		local worktrees = pick(true)
		vim.fn.system, vim.uv.fs_scandir, vim.uv.fs_stat = system, scandir, stat
		assert(vim.deep_equal(projects, {
			{ text = linked, file = linked, dir = true },
			{ text = main, file = main, dir = true },
			{ text = unrelated, file = unrelated, dir = true },
		}), vim.inspect(projects))
		assert(vim.deep_equal(worktrees, { { text = linked, file = linked, dir = true } }), vim.inspect(worktrees))
		vim.cmd.tcd(linked)
		assert(pick(true)[1].file == main)
		vim.cmd.tcd(root)
		assert(#pick(true) == 0)
	]])
end

T["choosing a project leaves a panel that is the only window as it was"] = function()
	child.lua([[
		pickers.pick_project()
		local panel_win, panel_buf = require("neoplane.helpers.panel").open_window(40, "panel")
		vim.cmd.only()
		local picker = { main = panel_win }
		assert(vim.deep_equal(picker_opts.confirm, { { "leave_panel", "tcd", "open_project" } }))
		picker_opts.actions.leave_panel(picker)
		assert(vim.api.nvim_win_get_buf(panel_win) == panel_buf)
		assert(picker.main ~= panel_win and require("neoplane.helpers.file_windows").can_replace(picker.main))
		local opened = picker.main
		picker_opts.actions.leave_panel(picker)
		assert(picker.main == opened)
	]])
end

T["cold picker waits for the first shared scan and removes its listener"] = function()
	child.lua([[
		pickers.pick_project()
		local callbacks, items = {}, {}
		local async = {}
		local thread
		function async:on(event, callback) callbacks[event] = callback end
		function async:suspend() coroutine.yield() end
		function async:resume()
			assert(coroutine.resume(thread))
		end
		local finder = picker_opts.finder({}, { async = async })
		assert(type(finder) == "function")
		local subscribe = tasks.subscribe
		local listeners = 0
		tasks.subscribe = function(callback)
			listeners = listeners + 1
			local unsubscribe = subscribe(callback)
			return function()
				unsubscribe()
				listeners = listeners - 1
			end
		end
		thread = coroutine.create(function() finder(function(item) table.insert(items, item) end) end)
		assert(coroutine.resume(thread))
		assert(listeners == 1)
		assert(vim.wait(3000, function() return coroutine.status(thread) == "dead" end, 20))
		assert(#items == 3)
		assert(listeners == 0)
	]])
end

T["cold worktree picker finds sibling checkouts from a fast event"] = function()
	child.lua([[
		vim.cmd.tcd(main .. "/src")
		pickers.pick_worktree()
		local items, async = {}, {}
		local thread, resume_ok, resume_error
		function async:on() end
		function async:suspend() coroutine.yield() end
		function async:resume()
			local timer = vim.uv.new_timer()
			timer:start(0, 0, function()
				timer:close()
				assert(vim.in_fast_event())
				resume_ok, resume_error = coroutine.resume(thread)
			end)
		end
		local finder = picker_opts.finder({}, { async = async })
		assert(type(finder) == "function")
		thread = coroutine.create(function() finder(function(item) table.insert(items, item) end) end)
		assert(coroutine.resume(thread))
		assert(vim.wait(3000, function() return resume_ok ~= nil end, 20))
		assert(resume_ok, resume_error)
		assert(vim.deep_equal(items, { { text = linked, file = linked, dir = true } }), vim.inspect(items))
	]])
end

T["picker finds checkout changes maintained by the task watcher"] = function()
	child.lua([[
		ready()
		vim.fn.delete(linked, "rf")
		assert(vim.wait(3000, function() return #tasks.projects().checkouts == 2 end, 20))
		assert(#pick(false) == 2)
		vim.cmd.tcd(main)
		assert(#pick(true) == 0)
	]])
end

return T
