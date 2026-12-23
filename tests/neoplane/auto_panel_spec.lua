local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				state_dir = vim.fn.tempname()
				vim.fn.stdpath = function() return state_dir end
				package.loaded["neoplane.config"] = {
					auto_panel = { width = 40, keybindings = { ["<CR>"] = "open", q = "close", ["/"] = "filter" } },
					filter = { keybindings = { ["<C-n>"] = "next", ["<CR>"] = "accept" } },
				}
				package.loaded["neoplane.terms.artifacts.tasks"] = {
					precedes = require("neoplane.terms.artifacts.tasks").precedes,
					get = function()
						return {}
					end,
					subscribe = function(listener)
						tasks_listener = listener
						return function()
							tasks_listener = nil
						end
					end,
				}
				merges = {}
				package.loaded["neoplane.terms.artifacts.merge_queue"] = {
					entries = function()
						return vim.deepcopy(merges)
					end,
					subscribe = function(listener)
						merge_listener = listener
						return function()
							merge_listener = nil
						end
					end,
				}
				upcoming = {}
				working = {}
				package.loaded["neoplane.terms.artifacts.active"] = {
					has = function(path) return working[path] == true end,
				}
				package.loaded["neoplane.terms.artifacts.auto"] = {
					upcoming = function()
						return upcoming
					end,
					mode = function() return mode or "off" end,
					subscribe_auto = function()
						return function() end
					end,
				}
				opened = {}
				package.loaded["neoplane.helpers.file_windows"] = {
					open = function(path)
						table.insert(opened, path)
					end,
				}
				function lines()
					return vim.api.nvim_buf_get_lines(0, 0, -1, false)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(state_dir, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["lists upcoming auto steps in order and opens the step file"] = function()
	child.lua([[
		upcoming = {
			{ task = { parts = { "sample", "a" } }, step = { name = "plan" }, variant = "fast", file = "/a/task.md", checkouts = {}, cwd = "/p/main" },
			{ task = { parts = { "sample", "b" } }, step = { name = "merge" }, file = "/b/implementation.md", checkouts = { "/p/x-b", "/p/y-b" } },
		}
		require("neoplane.auto_panel").toggle()
		assert(vim.deep_equal(lines(), { "auto mode: off", "sample/", "  a  plan:fast  → main", "  b  merge  → ambiguous: x-b, y-b", "count: 2" }), vim.inspect(lines()))
		assert(vim.api.nvim_win_get_cursor(0)[1] == 3)
		vim.api.nvim_win_set_cursor(0, { 4, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert(vim.deep_equal(opened, { "/b/implementation.md" }), vim.inspect(opened))
		upcoming = {}
		tasks_listener()
		assert(vim.deep_equal(lines(), { "auto mode: off", "No upcoming auto steps", "count: 0" }), vim.inspect(lines()))
		vim.api.nvim_feedkeys("q", "x", false)
		assert(vim.bo.filetype ~= "neoplane-auto-panel" and tasks_listener == nil)
	]])
end

T["shows the current default agent on the first line while open"] = function()
	child.lua([[
		package.loaded["neoplane.config"].agents = { { name = "claude" }, { name = "codex" } }
		upcoming = {
			{ task = { parts = { "sample", "a" } }, step = { name = "plan" }, file = "/a/task.md", cwd = "/p/main" },
		}
		local function header()
			return lines()[1]
		end
		local function shows(text)
			assert(vim.wait(1000, function()
				return header() == text
			end), header())
		end
		local function watchers()
			local count = 0
			vim.uv.walk(function(handle)
				if handle:get_type() == "fs_event" and not handle:is_closing() then
					count = count + 1
				end
			end)
			return count
		end
		require("neoplane.auto_panel").toggle()
		assert(header() == "auto mode: off (claude)", header())
		vim.api.nvim_win_set_cursor(0, { 3, 2 })
		vim.ui.select = function(items, _, callback) callback(items[2]) end
		require("neoplane.agent_selection").select()
		shows("auto mode: off (codex)")
		assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 3, 2 }), vim.inspect(vim.api.nvim_win_get_cursor(0)))
		vim.fn.writefile({ "claude" }, state_dir .. "/neoplane/default-agent")
		shows("auto mode: off (claude)")
		mode = "night"
		tasks_listener()
		assert(header() == "auto mode: night (claude)", header())
		assert(vim.fn.maparg("/", "n", false, true).callback)()
		local panel_buf = vim.fn.bufnr("#")
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "nothing" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		vim.fn.writefile({ "codex" }, state_dir .. "/neoplane/default-agent")
		assert(vim.wait(1000, function()
			return vim.deep_equal(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false), { "auto mode: night (codex)", "No upcoming auto steps", "count: 0" })
		end), vim.inspect(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)))
		assert(vim.fn.maparg("<Esc>", "i", false, true).callback)()
		assert(header() == "auto mode: night (codex)", header())
		vim.api.nvim_feedkeys("q", "x", false)
		assert(watchers() == 0, watchers())
		require("neoplane.auto_panel").toggle()
		vim.cmd.bwipeout()
		assert(watchers() == 0, watchers())
	]])
end

T["opens and closes when the state directory cannot be created"] = function()
	child.lua([[
		package.loaded["neoplane.config"].agents = { { name = "claude" } }
		vim.fn.writefile({}, state_dir)
		require("neoplane.auto_panel").toggle()
		assert(lines()[1] == "auto mode: off (claude)", lines()[1])
		require("neoplane.auto_panel").toggle()
		assert(#vim.api.nvim_list_wins() == 1, #vim.api.nvim_list_wins())
		assert(tasks_listener == nil and merge_listener == nil)
	]])
end

T["lists running and waiting merges by target and refreshes on merge queue changes"] = function()
	child.lua([[
		local function merge(parts, state, target, reason)
			return { task = { project = parts[1], parts = parts, path = "/" .. table.concat(parts, "/") .. "/task.md" }, state = state, target = target, reason = reason }
		end
		merges = {
			merge({ "sample", "b" }, "waiting", "main", "held: dirty /p/main"),
			merge({ "sample", "a" }, "waiting", "main"),
			merge({ "other", "x" }, "waiting", "main"),
			merge({ "sample", "c" }, "running", "main"),
			merge({ "sample", "d" }, "skipped", "main"),
			merge({ "sample", "e" }, "waiting", "develop"),
		}
		require("neoplane.auto_panel").toggle()
		local expected = {
			"auto mode: off",
			"merge queue:",
			"  other → main",
			"    x  waiting",
			"  sample → develop",
			"    e  waiting",
			"  sample → main",
			"●   c  running",
			"    a  waiting",
			"    b  waiting  held: dirty /p/main",
			"count: 5",
		}
		assert(vim.deep_equal(lines(), expected), vim.inspect(lines()))
		assert(vim.api.nvim_win_get_cursor(0)[1] == 4)
		vim.api.nvim_win_set_cursor(0, { 10, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert(vim.deep_equal(opened, { "/sample/b/task.md" }), vim.inspect(opened))
		upcoming = {
			{ task = { parts = { "sample", "z" } }, step = { name = "plan" }, file = "/z/task.md", checkouts = {}, cwd = "/p/main" },
		}
		merges = { merge({ "sample", "c" }, "running", "main") }
		merge_listener()
		assert(vim.deep_equal(lines(), {
			"auto mode: off",
			"sample/",
			"  z  plan  → main",
			"merge queue:",
			"  sample → main",
			"●   c  running",
			"count: 2",
		}), vim.inspect(lines()))
		merges = { merge({ "sample", "d" }, "skipped", "main") }
		upcoming = {}
		merge_listener()
		assert(vim.deep_equal(lines(), { "auto mode: off", "No upcoming auto steps", "count: 0" }), vim.inspect(lines()))
		vim.api.nvim_feedkeys("q", "x", false)
		assert(merge_listener == nil)
	]])
end

T["groups nested directories without changing task order"] = function()
	child.lua([[
		upcoming = {}
		for _, parts in ipairs({
			{ "alpha", "nested", "a" },
			{ "alpha", "nested", "b" },
			{ "alpha", "nested" },
			{ "alpha", "other", "a" },
			{ "beta", "nested", "a" },
			{ "standalone" },
		}) do
			table.insert(upcoming, { task = { parts = parts, path = "/" .. table.concat(parts, "/") .. "/task.md" }, step = { name = "plan" }, file = "/" .. table.concat(parts, "/") .. "/task.md", cwd = "/p/main" })
		end
		mode = "night"
		working = { ["/alpha/nested/a/task.md"] = true, ["/beta/nested/a/task.md"] = true }
		require("neoplane.auto_panel").toggle()
		assert(vim.deep_equal(lines(), {
			"auto mode: night",
			"alpha/",
			"  nested/",
			"●   a  plan  → main",
			"    b  plan  → main",
			"  nested  plan  → main",
			"  other/",
			"    a  plan  → main",
			"beta/",
			"  nested/",
			"●   a  plan  → main",
			"standalone  plan  → main",
			"count: 6",
		}), vim.inspect(lines()))
		local namespace = vim.api.nvim_get_namespaces()["neoplane-auto-panel"]
		local last = #lines() - 1
		local marks = vim.api.nvim_buf_get_extmarks(0, namespace, { last, 0 }, { last, -1 }, { details = true })
		assert(marks[1][4].hl_group == "Comment", vim.inspect(marks))
	]])
end

T["filters full paths and opens matching tasks with duplicate leaf names"] = function()
	child.lua([[
		upcoming = {}
		for _, parts in ipairs({ { "alpha", "a" }, { "beta", "a" }, { "beta", "b" } }) do
			table.insert(upcoming, { task = { parts = parts, path = "/" .. table.concat(parts, "/") .. "/task.md" }, step = { name = "plan" }, file = "/" .. table.concat(parts, "/") .. "/task.md", cwd = "/p/main" })
		end
		require("neoplane.auto_panel").toggle()
		local panel_buf = vim.api.nvim_get_current_buf()
		assert(vim.fn.maparg("/", "n", false, true).callback)()
		local input = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(input, 0, -1, false, { "beta/a" })
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		assert(vim.wait(500, function()
			return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: 1"
		end))
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false), {
			"auto mode: off", "beta/", "  a  plan  → main", "count: 1",
		}))
		assert(vim.fn.maparg("<C-n>", "i", false, true).callback)()
		assert(vim.fn.maparg("<C-n>", "i", false, true).callback)()
		assert(vim.fn.maparg("<CR>", "i", false, true).callback)()
		assert(vim.deep_equal(opened, { "/beta/a/task.md" }), vim.inspect(opened))
		assert(lines()[#lines()] == "count: 3")
	]])
end

local function setup_filter()
	child.lua([[
		computed = { upcoming = 0, merges = 0 }
		local auto = package.loaded["neoplane.terms.artifacts.auto"]
		auto.upcoming = function()
			computed.upcoming = computed.upcoming + 1
			return upcoming
		end
		local merge_queue = package.loaded["neoplane.terms.artifacts.merge_queue"]
		local entries = merge_queue.entries
		merge_queue.entries = function()
			computed.merges = computed.merges + 1
			return entries()
		end
		function item(name)
			local path = "/sample/" .. name .. "/task.md"
			return { task = { parts = { "sample", name }, path = path }, step = { name = "plan" }, file = path, cwd = "/p/main" }
		end
		function merge(name, target)
			return { task = { project = "sample", parts = { "sample", name }, path = "/sample/" .. name .. "/task.md" }, state = "waiting", target = target }
		end
		function open_filter()
			require("neoplane.auto_panel").toggle()
			panel_buf = vim.api.nvim_get_current_buf()
			vim.fn.maparg("/", "n", false, true).callback()
			input = vim.api.nvim_get_current_buf()
		end
		function press(key)
			vim.fn.maparg(key, "i", false, true).callback()
		end
		function shows(expected)
			local actual = vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
			assert(vim.deep_equal(actual, expected), vim.inspect(actual))
		end
		function type_filter(text, count)
			vim.api.nvim_buf_set_lines(input, 0, -1, false, { text })
			vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
			assert(vim.wait(1000, function()
				return vim.api.nvim_buf_get_lines(panel_buf, -2, -1, false)[1] == "count: " .. count
			end), vim.inspect(vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)))
		end
	]])
end

T["filtering reuses the computed rows from opening to leaving"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = { merge("n", "main"), merge("m", "main"), merge("k", "develop") }
		working = { ["/sample/a/task.md"] = true }
		local all = {
			"auto mode: off", "sample/", "● a  plan  → main", "  b  plan  → main",
			"merge queue:", "  sample → develop", "    k  waiting", "  sample → main", "    m  waiting", "    n  waiting", "count: 5",
		}
		open_filter()
		shows(all)
		type_filter("waiting", 3)
		shows({
			"auto mode: off", "merge queue:", "  sample → develop", "    k  waiting", "  sample → main", "    m  waiting", "    n  waiting", "count: 3",
		})
		type_filter("sample/a", 1)
		shows({ "auto mode: off", "sample/", "● a  plan  → main", "count: 1" })
		type_filter("", 5)
		press("<C-n>")
		press("<C-n>")
		shows(all)
		press("<CR>")
		assert(vim.deep_equal(opened, { "/sample/a/task.md" }), vim.inspect(opened))
		shows(all)
		vim.fn.maparg("/", "n", false, true).callback()
		press("<Esc>")
		shows(all)
		assert(vim.deep_equal(computed, { upcoming = 1, merges = 1 }), vim.inspect(computed))
	]])
end

T["a notification while filtering replaces the rows that filtering reuses"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = {}
		open_filter()
		type_filter("sample/", 2)
		upcoming = { item("c"), item("d") }
		tasks_listener()
		shows({ "auto mode: off", "sample/", "  c  plan  → main", "  d  plan  → main", "count: 2" })
		type_filter("sample/d", 1)
		shows({ "auto mode: off", "sample/", "  d  plan  → main", "count: 1" })
		press("<C-n>")
		merges = { merge("d", "main") }
		merge_listener()
		local filtered = {
			"auto mode: off", "sample/", "  d  plan  → main", "merge queue:", "  sample → main", "    d  waiting", "count: 2",
		}
		shows(filtered)
		press("<C-n>")
		shows(filtered)
		press("<Esc>")
		shows({
			"auto mode: off", "sample/", "  c  plan  → main", "  d  plan  → main", "merge queue:", "  sample → main", "    d  waiting", "count: 3",
		})
	]])
end

T["filtering computes the rows after a failed first render"] = function()
	setup_filter()
	child.lua([[
		upcoming = { item("a"), item("b") }
		merges = { merge("m", "main") }
		local auto = package.loaded["neoplane.terms.artifacts.auto"]
		local merge_queue = package.loaded["neoplane.terms.artifacts.merge_queue"]
		for _, source in ipairs({ { auto, "upcoming" }, { merge_queue, "entries" } }) do
			local owner, name = unpack(source)
			local compute = owner[name]
			owner[name] = function() error("Duplicate step name: plan") end
			local function fails(run)
				local ok, err = pcall(run)
				assert(not ok and err:find("Duplicate step name: plan", 1, true), tostring(err))
			end
			fails(require("neoplane.auto_panel").toggle)
			panel_buf = vim.api.nvim_get_current_buf()
			local panel_win = vim.api.nvim_get_current_win()
			local filter = vim.fn.maparg("/", "n", false, true).callback
			fails(filter)
			vim.api.nvim_win_close(0, true)
			vim.api.nvim_set_current_win(panel_win)
			owner[name] = compute
			filter()
			input = vim.api.nvim_get_current_buf()
			computed = { upcoming = 0, merges = 0 }
			type_filter("sample/a", 1)
			shows({ "auto mode: off", "sample/", "  a  plan  → main", "count: 1" })
			press("<Esc>")
			shows({
				"auto mode: off", "sample/", "  a  plan  → main", "  b  plan  → main",
				"merge queue:", "  sample → main", "    m  waiting", "count: 3",
			})
			assert(vim.deep_equal(computed, { upcoming = 0, merges = 0 }), vim.inspect(computed))
			require("neoplane.auto_panel").toggle()
		end
	]])
end

return T
