local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				vim.opt.rtp:prepend(vim.fn.getcwd())
				vim.env.XDG_STATE_HOME = vim.fn.tempname()
				lock = vim.fs.joinpath(vim.fn.stdpath("state"), "neoterm-auto.lock")
				vim.fn.mkdir(vim.fs.dirname(lock), "p")
				pid, foreign = tostring(vim.uv.os_getpid()), tostring(vim.uv.os_getppid())
				config = require("neoplane.config")
				tasks = require("neoplane.terms.artifacts.tasks")
				tasks.subscribe = function(callback) publish = callback end
				tasks.start = function() end
				tasks.get = function() return {} end
				auto = require("neoplane.terms.artifacts.auto")
				calls = 0
				function watch_lock()
					config.task_commands = { { name = "watch", auto = { "ready.md" }, command = { cmd = "cat" } } }
				end
				function tick()
					local ready = false
					vim.schedule(function() ready = true end)
					assert(vim.wait(1000, function() return ready end))
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["presence in off mode notifies only on fresh acquisition, including stale takeover"] = function()
	child.lua([[
		config.on_lock = function(...)
			assert(select("#", ...) == 0 and not require("neoplane.helpers.discovery").is_async())
			calls = calls + 1
			auto.check({})
			return false
		end
		auto.check({})
		tick()
		assert(vim.uv.fs_stat(lock) == nil and calls == 0)
		watch_lock()
		vim.fn.writefile({ foreign }, lock)
		auto.check({})
		tick()
		assert(vim.fn.readfile(lock)[1] == foreign and calls == 0)
		vim.fn.writefile({ pid }, lock)
		auto.check({})
		tick()
		assert(calls == 0)
		assert(not require("neoplane.helpers.process_alive")(99999999))
		vim.fn.writefile({ "99999999" }, lock)
		auto.check({})
		auto.check({})
		assert(vim.fn.readfile(lock)[1] == pid and calls == 0)
		tick()
		assert(calls == 1)
		auto.release()
		assert(vim.uv.fs_stat(lock) == nil)
		auto.check({})
		tick()
		assert(calls == 2)
	]])
end

T["losing the hard-link race does not notify"] = function()
	child.lua([[
		watch_lock()
		config.on_lock = function() calls = calls + 1 end
		local link = vim.uv.fs_link
		vim.uv.fs_link = function(from, to)
			vim.fn.writefile({ foreign }, to)
			return link(from, to)
		end
		auto.check({})
		vim.uv.fs_link = link
		tick()
		assert(vim.fn.readfile(lock)[1] == foreign and calls == 0)
	]])
end

T["the merge path acquires without candidates and a hook error does not stop automation"] = function()
	child.lua([[
		local notices, evaluated = {}, 0
		vim.notify = function(message, level) table.insert(notices, { message, level }) end
		local queue = require("neoplane.terms.artifacts.merge_queue")
		local evaluate = queue.evaluate
		queue.evaluate = function(indexed, processing, ...)
			assert(#indexed == 0 and processing)
			evaluated = evaluated + 1
			return evaluate(indexed, processing, ...)
		end
		config.on_lock = function()
			calls = calls + 1
			error("test hook failure")
		end
		vim.ui.select = function(_, _, apply) apply("merge") end
		tasks.refresh = function(done) done() end
		auto.auto_trigger_next()
		auto.wake()
		assert(vim.fn.readfile(lock)[1] == pid and calls == 0 and evaluated == 1)
		watch_lock()
		auto.check({})
		tick()
		assert(auto.mode() == "merge" and calls == 1 and #notices == 1, vim.inspect(notices))
		assert(notices[1][2] == vim.log.levels.ERROR and notices[1][1]:find("on_lock.*test hook failure"))
		local before = evaluated
		auto.check({})
		tick()
		assert(calls == 1 and #notices == 1 and evaluated > before)
		auto.release()
		assert(vim.uv.fs_stat(lock) == nil)
	]])
end

T["superseding startup after acquisition does not drop or replay the notification"] = function()
	child.lua([[
		watch_lock()
		local discovery = require("neoplane.helpers.discovery")
		local superseded = false
		config.on_lock = function()
			assert(superseded and not discovery.is_async())
			calls = calls + 1
		end
		local link = vim.uv.fs_link
		vim.uv.fs_link = function(from, to)
			assert(discovery.is_async() and to == lock)
			local linked = assert(link(from, to))
			vim.schedule(function()
				assert(vim.fn.readfile(lock)[1] == pid and calls == 0)
				superseded = true
				auto.check({})
			end)
			return linked
		end
		auto.start()
		publish()
		assert(vim.wait(1000, function() return calls > 0 end))
		vim.uv.fs_link = link
		publish()
		tick()
		assert(calls == 1)
	]])
end

T["delivery waits while Neovim detaches a buffer under text lock"] = function()
	child.lua([[
		watch_lock()
		local text_lock = require("neoplane.helpers.text_lock")
		config.on_lock = function()
			assert(not text_lock.is_locked())
			calls = calls + 1
		end
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(buf, false, { on_detach = function()
			assert(text_lock.is_locked())
			auto.check({})
			assert(vim.fn.readfile(lock)[1] == pid)
			vim.wait(40)
			assert(calls == 0)
		end })
		vim.api.nvim_buf_delete(buf, { force = true })
		assert(vim.wait(1000, function() return calls == 1 end))
	]])
end

T["release before delivery invalidates only the old acquisition"] = function()
	child.lua([[
		watch_lock()
		local function obsolete() calls = calls + 100 end
		config.on_lock = obsolete
		auto.check({})
		auto.release()
		assert(vim.uv.fs_stat(lock) == nil and calls == 0)
		config.on_lock = function() calls = calls + 1 end
		auto.check({})
		tick()
		assert(calls == 1)
	]])
end

T["delivery skips an acquisition no longer held"] = function()
	child.lua([[
		watch_lock()
		config.on_lock = function() calls = calls + 1 end
		auto.check({})
		assert(vim.fn.readfile(lock)[1] == pid)
		vim.fn.writefile({ foreign }, lock)
		tick()
		assert(calls == 0 and vim.fn.readfile(lock)[1] == foreign)
	]])
end

T["VimLeavePre drains pending work without notifying or releasing the auto lock early"] = function()
	local evidence = vim.fn.tempname()
	local pid = child.lua_get("pid")
	child.lua_notify(
		[[
		local evidence = ...
		watch_lock()
		config.on_lock = function() calls = calls + 1 end
		auto.start()
		vim.api.nvim_create_autocmd("VimLeavePre", { callback = function()
			assert(vim.v.exiting ~= vim.NIL)
			tick()
			vim.fn.writefile({ tostring(calls), vim.fn.readfile(lock)[1] }, evidence)
		end })
		vim.api.nvim_create_autocmd("VimLeave", { callback = function()
			vim.fn.writefile({ tostring(vim.uv.fs_stat(lock) == nil) }, evidence, "a")
		end })
		auto.check({})
		vim.cmd.qall({ bang = true })
	]],
		{ evidence }
	)
	assert(vim.fn.jobwait({ child.job.id }, 10000)[1] ~= -1)
	assert.same({ "0", pid, "true" }, vim.fn.readfile(evidence))
end

return T
