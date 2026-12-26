local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				vim.opt.rtp:prepend(vim.fn.getcwd())
				root = vim.fn.tempname()
				vim.fn.mkdir(root .. "/projects", "p")
				vim.fn.mkdir(root .. "/artifacts", "p")
				notices, statuses, calls = {}, {}, {}
				vim.notify = function(message, level) table.insert(notices, message) end
				require("neoplane").setup({
					dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" },
					default_branches = { "main" },
					agents = {},
					middlewares = {},
					commands = {},
					templates = {},
					steps = {},
					tasks = { default_status = "ready", status = { { name = "ready" } } },
					on_status = function(item) table.insert(statuses, item.status) end,
				})
				terms = require("neoplane.terms")
				function expect(check)
					assert(vim.wait(3000, check, 5), vim.inspect({ notices, statuses, calls }))
				end
				---Start a term whose workflow waits for `resume(result)`, or `resume(nil, error)`.
				function start(opts)
					terms.start(vim.tbl_extend("force", {
						key = "work",
						name = "work",
						display_name = "work",
						cwd = root,
						workflow = function(run)
							console = run
							local result, err = vim.async.await(function(done) resume = done end)
							if err then
								error(err, 0)
							end
							return result
						end,
						on_success = function(output) table.insert(calls, { "success", output.lines(10) }) end,
						on_failure = function(code, reason) table.insert(calls, { "failure", code, reason }) end,
					}, opts or {}))
					expect(function() return resume ~= nil end)
					bufnr = vim.iter(vim.api.nvim_list_bufs()):find(function(candidate)
						return vim.startswith(vim.api.nvim_buf_get_name(candidate), "neoplane://workflow/")
					end)
				end
				function lines() return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) end
				function shown() return require("neoplane.terms.host").current() ~= nil end
				function listed()
					local found
					terms.read(2, { len = 100 }, function(output) found = output end)
					return found
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["the output is read-only, followed while its end is in view, and hidden or shown at will"] = function()
	child.lua([[
		start()
		assert(shown() and vim.api.nvim_get_current_buf() == bufnr and not vim.bo[bufnr].modifiable)
		assert(terms.has_working())
		console.write("one\r\ntw")
		console.write("o\nthree")
		assert(vim.deep_equal(lines(), { "one", "two", "three" }))
		assert(vim.api.nvim_win_get_cursor(0)[1] == 3)
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		console.write("\nfour")
		assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
		assert(vim.deep_equal(listed(), { "one", "two", "three", "four" }))
		vim.api.nvim_feedkeys("q", "x", false)
		assert(not shown() and listed())
		terms.toggle({ key = "work", cwd = root })
		assert(shown())
		resume()
		expect(function() return #calls == 1 end)
		assert(vim.deep_equal(calls, { { "success", { "one", "two", "three", "four" } } }), vim.inspect(calls))
		assert(shown() and listed() and not terms.has_working())
	]])
end

T["a process shows its output as it comes, without input, and gives its code"] = function()
	child.lua([[
		local code
		start({
			workflow = function(run)
				resume = function() end
				console = run
				code = run.run({ "sh", "-c", "cat; echo $NAME; printf end >&2; exit 3" }, { cwd = root, env = { NAME = "value" } })
				run.write("next\n")
			end,
		})
		expect(function() return #calls == 1 end)
		assert(code == 3 and lines()[1]:find("value"), vim.inspect({ code, lines() }))
		assert(table.concat(lines(), "\n"):find("end.*\nnext\n$"), vim.inspect(lines()))
	]])
end

T["the term stays or goes when its workflow ends as its exit policy says"] = MiniTest.new_set({
	parametrize = {
		{ "keep", true, true },
		{ "keep_on_error", false, true },
		{ "close", false, false },
	},
})

T["the term stays or goes when its workflow ends as its exit policy says"]["test"] = function(
	policy,
	on_success,
	on_failure
)
	child.lua(
		[[
		local policy, on_success, on_failure = ...
		start({ exit_policy = policy, hidden = true })
		assert(not shown())
		console.write("done")
		resume()
		expect(function() return #calls == 1 end)
		assert(vim.deep_equal(calls[1], { "success", { "done" } }), vim.inspect(calls))
		assert(vim.api.nvim_buf_is_valid(bufnr) == on_success and (listed() ~= nil) == on_success)
		if on_success then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		vim.wait(50)
		resume = nil
		start({ exit_policy = policy, hidden = true })
		resume(nil, "broken")
		expect(function() return #calls == 2 end)
		assert(vim.deep_equal(calls[2], { "failure", 1, "broken" }), vim.inspect(calls))
		assert(vim.api.nvim_buf_is_valid(bufnr) == on_failure and (listed() ~= nil) == on_failure)
		assert(vim.deep_equal(statuses, { "success", "failure" }) and #notices == 0)
	]],
		{ policy, on_success, on_failure }
	)
end

T["a workflow can keep its term open after a success"] = function()
	child.lua([[
		start({ exit_policy = "keep_on_error" })
		resume(true)
		expect(function() return #calls == 1 end)
		assert(calls[1][1] == "success" and vim.api.nvim_buf_is_valid(bufnr) and listed())
	]])
end

T["a kill lets work outside a process finish, then the term goes"] = MiniTest.new_set({
	parametrize = { { "kill" }, { "delete" }, { "unload" } },
})

T["a kill lets work outside a process finish, then the term goes"]["test"] = function(how)
	child.lua(
		[[
		local how = ...
		start()
		console.write("before")
		if how == "kill" then
			terms.kill_in_dir(root)
		else
			vim.api.nvim_buf_delete(bufnr, { force = true, unload = how == "unload" })
		end
		vim.wait(50)
		assert(not shown() and #calls == 0 and terms.has_working())
		terms.toggle({ key = "work", cwd = root })
		terms.kill_in_dir(root)
		assert(#calls == 0)
		resume()
		expect(function() return #calls == 1 end)
		assert(calls[1][1] == "success" and calls[1][2][1] == "before", vim.inspect(calls))
		vim.wait(50)
		assert(not listed() and not vim.api.nvim_buf_is_valid(bufnr) and not terms.has_working() and not shown())
	]],
		{ how }
	)
end

T["a killed workflow starts no other process and ends as killed"] = function()
	child.lua([[
		local reached = false
		start({
			hidden = true,
			workflow = function(run)
				resume = function() end
				pcall(run.run, { "sleep", "60" }, { cwd = root })
				run.run({ "touch", root .. "/started" }, { cwd = root })
				reached = true
			end,
		})
		vim.wait(50)
		terms.kill_in_dir(root)
		expect(function() return #calls == 1 end)
		assert(vim.deep_equal(calls, { { "failure", 1, "work was killed" } }), vim.inspect(calls))
		assert(statuses[1] == "killed" and not reached and not vim.uv.fs_stat(root .. "/started"))
		assert(not vim.api.nvim_buf_is_valid(bufnr))
	]])
end

T["a term that cannot be shown runs nothing, reports once and gives the host back"] = MiniTest.new_set({
	parametrize = {
		{ "no term shown", "Invalid terminal split side" },
		{ "a term shown", "cannot enter" },
		{ "a term shown that cannot be shown again", "cannot enter" },
	},
})

T["a term that cannot be shown runs nothing, reports once and gives the host back"]["test"] = function(kind, message)
	child.lua(
		[[
		local kind, message = ...
		local host = require("neoplane.terms.host")
		require("neoplane.config").terminal.layout = "split"
		local shown_before
		if kind == "no term shown" then
			require("neoplane.config").terminal.split.side = "nowhere"
		else
			start({ key = "shown", name = "shown", display_name = "shown" })
			shown_before = bufnr
			vim.api.nvim_create_autocmd("BufEnter", {
				pattern = "neoplane://workflow/*",
				callback = function(args)
					if args.buf ~= shown_before or kind == "a term shown that cannot be shown again" then
						error("cannot enter", 0)
					end
				end,
			})
		end
		local ran = false
		terms.start({
			key = "work",
			name = "work",
			display_name = "work",
			cwd = root,
			workflow = function() ran = true end,
			on_success = function() table.insert(calls, { "success" }) end,
			on_failure = function(code, reason) table.insert(calls, { "failure", code, reason }) end,
		})
		vim.wait(100)
		assert(#calls == 1 and calls[1][1] == "failure" and calls[1][2] == nil, vim.inspect(calls))
		assert(calls[1][3]:find(message, 1, true), calls[1][3])
		assert(not ran and #notices == 0 and #statuses == 0)
		local left = vim.tbl_filter(function(buf)
			return vim.startswith(vim.api.nvim_buf_get_name(buf), "neoplane://workflow/")
		end, vim.api.nvim_list_bufs())
		assert(vim.deep_equal(left, { shown_before }), vim.inspect(left))
		assert((host.current() or {}).bufnr == shown_before, vim.inspect(host.current()))
		local other
		terms.read(shown_before and 3 or 2, { len = 1 }, function(output) other = output end)
		assert(other == nil)
	]],
		{ kind, message }
	)
end

T["an error raised by on_success is reported, not swallowed"] = function()
	child.lua([[start({ on_success = function() error("callback failed", 0) end })]])
	child.lua([[
		vim.v.errmsg = ""
		vim.schedule(function() resume() end)
	]])
	vim.uv.sleep(200)
	local message = child.lua_get("vim.v.errmsg")
	assert.same("callback failed", message:match("callback failed"))
end

return T
