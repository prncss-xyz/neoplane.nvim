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
		for line = 4, #lines() do
			press(line, "off")
			assert(offered == nil, vim.inspect({ line, offered }))
		end
	]])
end

local function click_screen(row, column)
	for _, action in ipairs({ "press", "release" }) do
		child.api.nvim_input_mouse("left", action, "", 0, row, column)
	end
	child.lua([[
		local drained = false
		vim.schedule(function() drained = true end)
		assert(vim.wait(1000, function() return drained end))
	]])
end

T["clicking the number on the auto panel, and only there, enters the task limit"] = function()
	child.o.lines, child.o.columns = 24, 120
	child.lua([[
		config.max_parallel_flows = 3
		require("neoplane.auto_panel").toggle()
		prompts, modes = {}, {}
		vim.ui.input = function(opts)
			table.insert(prompts, opts)
			table.insert(modes, vim.api.nvim_get_mode().mode)
		end
		vim.cmd.wincmd("p")
		assert(vim.bo.filetype ~= "neoplane-auto-panel")
	]])
	local function click(row, column)
		click_screen(row, column)
		return child.lua_get("#prompts")
	end
	local number = #"max tasks: "
	MiniTest.expect.equality(
		child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.winbufnr(1), 2, 3, false)"),
		{ "max tasks: 3" }
	)
	MiniTest.expect.equality(click(2, 0), 0)
	MiniTest.expect.equality(click(2, number - 1), 0)
	MiniTest.expect.equality(click(2, number + 1), 0)
	MiniTest.expect.equality(click(1, number), 0)
	MiniTest.expect.equality(click(3, number), 0)
	MiniTest.expect.equality(click(2, 60), 0)
	MiniTest.expect.equality(click(2, number), 1)
	MiniTest.expect.equality(child.lua_get("prompts[1]"), { prompt = "Max parallel flows: ", default = "3" })
	for index, key in ipairs({ "i", "R" }) do
		for _, case in ipairs({ { column = 0, prompts = index }, { column = number, prompts = index + 1 } }) do
			child.lua([[vim.cmd.wincmd("p")]])
			child.type_keys(key)
			MiniTest.expect.equality(child.api.nvim_get_mode().mode, key)
			MiniTest.expect.equality(click(2, case.column), case.prompts)
			MiniTest.expect.equality(child.lua_get("vim.bo.filetype"), "neoplane-auto-panel")
			MiniTest.expect.equality(child.api.nvim_get_mode().mode, "n")
		end
	end
	MiniTest.expect.equality(child.lua_get("modes"), { "n", "n", "n" })
end

T["a LeftRelease binding of the auto panel replaces the click that enters the task limit"] = function()
	child.o.lines, child.o.columns = 24, 120
	child.lua([[
		config.auto_panel.keybindings = { ["<leftrelease>"] = "auto_mode" }
		require("neoplane.auto_panel").toggle()
		selects, prompts = 0, 0
		vim.ui.select = function() selects = selects + 1 end
		vim.ui.input = function() prompts = prompts + 1 end
		vim.cmd.wincmd("p")
	]])
	click_screen(2, #"max tasks: ")
	MiniTest.expect.equality(child.lua_get("{ selects, prompts }"), { 1, 0 })
	child.lua([[vim.cmd.wincmd("p")]])
	child.type_keys("i")
	click_screen(2, #"max tasks: ")
	MiniTest.expect.equality(child.lua_get("{ selects, prompts }"), { 1, 0 })
end

T["the task limit entered from the auto panel applies at once and survives cancelled and invalid input"] = function()
	child.lua([[
		config.max_parallel_flows = nil
		config.auto_panel.keybindings = { ["<CR>"] = "open", n = "max_parallel_flows" }
		require("neoplane.auto_panel").toggle()
		local panel = vim.api.nvim_get_current_buf()
		local function expect_limit(limit)
			local function line() return vim.api.nvim_buf_get_lines(panel, 2, 3, false)[1] end
			assert(vim.wait(1000, function() return line() == "max tasks: " .. limit end), line())
		end
		local answer, default
		vim.ui.input = function(opts, callback)
			default = opts.default
			callback(answer)
		end
		local function enter(value)
			answer = value
			vim.fn.maparg("n", "n", false, true).callback()
		end
		expect_limit("unset")
		enter(nil)
		assert(default == nil)
		expect_limit("unset")
		add("alpha/one/a/task.md", "alpha/one/b/task.md", "alpha/one/c/task.md")
		enter("1")
		expect_limit("1")
		select_mode("max")
		expect_running("alpha/one/a/task.md")
		enter(" 2 ")
		expect_limit("2")
		assert(default == "1")
		expect_running("alpha/one/a/task.md", "alpha/one/b/task.md")
		assert(#notifications == 0, vim.inspect(notifications))
		for _, value in ipairs({ "0", "-1", "1.5", "0x3", "many" }) do
			enter(value)
			local last = notifications[#notifications]
			assert(last.level == vim.log.levels.ERROR and last.message:find("positive integer", 1, true), vim.inspect(last))
		end
		assert(#notifications == 5, vim.inspect(notifications))
		enter("")
		enter(nil)
		expect_limit("2")
		assert(auto.max_parallel_flows() == 2 and auto.mode() == "max" and #notifications == 5)
		enter("1")
		expect_limit("1")
		finish("alpha/one/a/task.md")
		expect_running("alpha/one/b/task.md")
		finish("alpha/one/b/task.md")
		expect_running("alpha/one/c/task.md")
		config.max_parallel_flows = 5
		assert(auto.max_parallel_flows() == 1)
		vim.api.nvim_win_set_cursor(0, { 3, 0 })
		default, answer = nil, "3"
		vim.fn.maparg("<CR>", "n", false, true).callback()
		expect_limit("3")
		assert(default == "1")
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
