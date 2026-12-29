local setup = dofile("tests/neoplane/terms/artifacts/auto_modes_setup.lua")
local child, T = setup.child, setup.T

T["the picker offers every mode, keeps the mode when cancelled and applies a deferred choice"] = function()
	child.lua([[
		local offered, choose
		vim.ui.select = function(items, _, callback)
			offered, choose = items, callback
		end
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function expect_mode(mode, enabled)
			assert(auto.mode() == mode and auto.is_enabled() == enabled, auto.mode())
			local function header()
				return vim.api.nvim_buf_get_lines(panel, 0, 1, false)[1]
			end
			assert(vim.wait(1000, function() return header() == "auto mode: " .. mode end), header())
		end
		expect_mode("off", false)
		auto.auto_trigger_next()
		assert(vim.deep_equal(offered, { "off", "merge", "project", "scope", "max", "isolate" }), vim.inspect(offered))
		choose(nil)
		expect_mode("off", false)
		for _, mode in ipairs({ "merge", "project", "scope", "max", "isolate" }) do
			local previous = auto.mode()
			auto.auto_trigger_next()
			assert(auto.mode() == previous)
			vim.schedule(function() choose(mode) end)
			assert(vim.wait(1000, function() return auto.mode() == mode end))
			expect_mode(mode, true)
			auto.auto_trigger_next()
			choose(nil)
			expect_mode(mode, true)
		end
		auto.auto_trigger_next()
		choose("off")
		expect_mode("off", false)
	]])
end

T["an open term panel follows a term without a display name from preparing to started, with its git status"] = function()
	child.lua([[
		init("alpha")
		local hook = vim.fs.joinpath(checkout("alpha"), ".git", "hooks", "post-checkout")
		vim.fn.writefile({ "#!/bin/sh", "touch untracked" }, hook)
		vim.fn.setfperm(hook, "rwxr-xr-x")
		config.git_status_icons.untracked = "?"
		add("alpha/one/a/task.md")
		local resume
		middleware("defer", function(item, continue)
			resume = function() continue(item) end
		end)
		local window = vim.api.nvim_get_current_win()
		local dir = worktree("alpha/one/a/task.md")
		local file = vim.fs.joinpath(artifacts, "alpha/one/a/task.md")
		local definition = {
			name = "pi",
			key = "pi",
			cmd = 'read -r code; exit $code # "' .. file .. '"',
			cwd = dir,
			artifact_dir = vim.fs.dirname(file),
			artifact_source = file,
		}
		terms.start(definition, terms.fork(definition))
		assert(vim.wait(3000, function() return resume ~= nil end), vim.inspect(notifications))
		terms.raise_panel()
		local buffer = vim.api.nvim_get_current_buf()
		vim.api.nvim_set_current_win(window)
		local function shows(icon, status)
			local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
			for index, line in ipairs(lines) do
				if vim.startswith(line, icon .. "pi:") and vim.endswith(line, "(" .. status .. ")") then
					local directory = lines[index - 1]
					return directory:find(vim.fs.basename(dir), 1, true) ~= nil and vim.endswith(directory, " ?")
				end
			end
			return false
		end
		local function expect_row(icon, status)
			local reached = vim.wait(3000, function() return shows(icon, status) end, 10)
			assert(reached, vim.inspect({ vim.api.nvim_buf_get_lines(buffer, 0, -1, false), vim.v.errmsg }))
		end
		expect_row("◌ ", "preparing")
		resume()
		expect_row("○ ", "idle")
		answer("alpha/one/a/task.md", 0)
		expect_row("✔ ", "success")
	]])
end

T["the auto panel shows the stalled term policy at once and keeps it when its picker is cancelled"] = function()
	child.lua([[
		config.auto_panel.keybindings = { a = "auto_mode", k = "stalled_term" }
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function expect_header(...)
			local expected = { ... }
			assert(
				vim.wait(1000, function() return vim.deep_equal(vim.api.nvim_buf_get_lines(panel, 0, 2, false), expected) end),
				vim.inspect(vim.api.nvim_buf_get_lines(panel, 0, 2, false))
			)
		end
		local offered, choice
		vim.ui.select = function(items, _, callback)
			offered = items
			callback(choice)
		end
		local function press(key, value)
			choice = value
			vim.fn.maparg(key, "n", false, true).callback()
		end
		expect_header("auto mode: off", "stalled term: keep")
		press("k", "kill")
		assert(vim.deep_equal(offered, { "keep", "discount", "kill" }), vim.inspect(offered))
		expect_header("auto mode: off", "stalled term: kill")
		press("k", nil)
		press("a", "merge")
		expect_header("auto mode: merge", "stalled term: kill")
		press("k", "keep")
		expect_header("auto mode: merge", "stalled term: keep")
	]])
end

T["open on the auto mode and stalled term lines of the auto panel selects each"] = function()
	child.lua([[
		config.auto_panel.keybindings = { ["<CR>"] = "open" }
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function lines()
			return vim.api.nvim_buf_get_lines(panel, 0, -1, false)
		end
		local offered, choice
		vim.ui.select = function(items, _, callback)
			offered = items
			callback(choice)
		end
		local function press(line, value)
			offered, choice = nil, value
			vim.api.nvim_win_set_cursor(0, { line, 0 })
			vim.fn.maparg("<CR>", "n", false, true).callback()
			local drained = false
			vim.schedule(function() drained = true end)
			assert(vim.wait(1000, function() return drained end))
		end
		local function expect_header(...)
			local expected = { ... }
			assert(
				vim.wait(1000, function() return vim.deep_equal(vim.list_slice(lines(), 1, 2), expected) end),
				vim.inspect(lines())
			)
		end
		press(1, "merge")
		assert(vim.deep_equal(offered, { "off", "merge", "project", "scope", "max", "isolate" }), vim.inspect(offered))
		expect_header("auto mode: merge", "stalled term: keep")
		press(2, "kill")
		assert(vim.deep_equal(offered, { "keep", "discount", "kill" }), vim.inspect(offered))
		expect_header("auto mode: merge", "stalled term: kill")
		for line = 3, #lines() do
			press(line, "off")
			assert(offered == nil, vim.inspect({ line, offered }))
		end
	]])
end

T["a selector accepted from the auto panel filter opens outside insert mode"] = function()
	child.lua([[
		config.auto_panel.keybindings = { ["/"] = "filter" }
		config.filter = { keybindings = { ["<C-n>"] = "next", ["<CR>"] = "accept" } }
		require("neoplane.auto_panel").toggle()
		selected = {}
		vim.ui.select = function(_, opts)
			table.insert(selected, { opts.prompt, vim.api.nvim_get_mode().mode })
		end
	]])
	child.type_keys("/", "<CR>")
	child.lua([[assert(vim.wait(1000, function() return #selected == 1 end))]])
	child.type_keys("/", "<C-n>", "<CR>")
	child.lua([[assert(vim.wait(1000, function() return #selected == 2 end))]])
	MiniTest.expect.equality(child.lua_get("selected"), { { "Auto mode: ", "n" }, { "Stalled term: ", "n" } })
end

return T
