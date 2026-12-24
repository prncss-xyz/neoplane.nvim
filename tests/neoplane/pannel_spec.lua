local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[package.loaded["neoplane.terms.window"] = {}]])
			child.lua([[vim.system = function(_, _, callback) callback({ code = 1, stdout = "" }) end]])
			child.lua(
				[[package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path]]
			)
		end,
		post_once = child.stop,
	},
})

T["terminal panel"] = MiniTest.new_set()

T["terminal panel"]["shows a unique task subtitle below the title"] = function()
	child.lua([[
		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir .. "/.git", "p")
		local task = dir .. "/task.md"
		vim.fn.writefile({ "---", "status: ready", "---", "", "Task description" }, task)
		package.loaded["neoplane.config"] = { dirs = { projects = dir, artifacts = dir }, term_panel = { width = 24, keybindings = {} } }
		local files = { task }
		local branch = "feature"
		local paths = require("neoplane.terms.artifacts.paths")
		paths.current_branch = function() return branch end
		paths.is_default = function(branch) return branch == "main" end
		paths.artifact_files = function() return files end
		local item = { key = "shell", instance_count = 1, display_name = "shell", cwd = dir, title = "Shell title", term = {} }
		local history = { filter = function() return { item } end }
		local panel = require("neoplane.terms.term_panel")
		local function subscribe() return function() end end
		panel.open(history, subscribe)
		local buf = vim.api.nvim_get_current_buf()
		local first = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		panel.toggle({}, history, subscribe)
		files = { task, dir .. "/other.task.md" }
		panel.open(history, subscribe)
		local multiple = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		panel.toggle({}, history, subscribe)
		files = { task }
		branch = "main"
		panel.open(history, subscribe)
		local default = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		panel.toggle({}, history, subscribe)
		branch = "feature"
		files = {}
		panel.open(history, subscribe)
		result = { first = first, multiple = multiple, default = default, none = vim.api.nvim_buf_get_lines(0, 0, -1, false) }
		vim.fn.delete(dir, "rf")
	]])
	local result = child.lua_get("result")
	assert.same("Shell title", result.first[#result.first - 1])
	assert.same("Task description", result.first[#result.first])
	assert.same("Shell title", result.multiple[#result.multiple])
	assert.same("Shell title", result.default[#result.default])
	assert.same("Shell title", result.none[#result.none])
end

T["terminal panel"]["toggles a filtered side panel and focuses the selected terminal"] = function()
	child.lua([[
		local focused = {}
		local items = {
			{
				hash = "agent:one",
				key = "agent",
				instance_count = 1,
				display_name = "Agent one",
				cwd = "/tmp/one",
				status = "working",
				title = "Development server",
				term = {
					focus = function() table.insert(focused, "agent:one") end,
					url = { "http://localhost:3000", "http://127.0.0.1:3001/docs" },
				},
			},
			{
				hash = "shell:one",
				key = "shell",
				instance_count = 1,
				display_name = "Shell",
				cwd = "/tmp/one",
				status = "idle",
				term = { focus = function() table.insert(focused, "shell:one") end },
			},
		}
		local listener
		local history = {
			filter = function(filter)
				return vim.tbl_filter(filter, items)
			end,
		}
		local function subscribe(cb)
			listener = cb
			return function() listener = nil end
		end
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.status .. " " .. item.display_name end end,
		}

		local panel = require("neoplane.terms.term_panel")
		panel.toggle({ key = "agent" }, history, subscribe)
		local win = vim.api.nvim_get_current_win()
		local buf = vim.api.nvim_win_get_buf(win)
		local opened = {
			filetype = vim.bo[buf].filetype,
			lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
			winfixwidth = vim.wo[win].winfixwidth,
			width = vim.api.nvim_win_get_width(win),
		}
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		panel.toggle({ key = "agent" }, history, subscribe)
		local closed = not vim.api.nvim_win_is_valid(win)
		local unsubscribed = listener == nil
		panel.open(history, subscribe)
		vim.api.nvim_win_set_cursor(0, { 4, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		result = {
			opened = opened,
			focused = focused,
			closed = closed,
			unsubscribed = unsubscribed,
			reopened_lines = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false),
		}
	]])

	assert.same({
		opened = {
			filetype = "neoplane-panel",
			lines = {
				"󰉋 /tmp/one",
				"working Agent one (working)",
				"Development server",
				"󰖟 http://localhost:3000",
				"󰖟 http://127.0.0.1:3001/docs",
			},
			winfixwidth = true,
			width = 24,
		},
		focused = { "agent:one" },
		closed = true,
		unsubscribed = true,
		reopened_lines = {
			"󰉋 /tmp/one",
			"working Agent one (working)",
			"Development server",
			"󰖟 http://localhost:3000",
			"󰖟 http://127.0.0.1:3001/docs",
		},
	}, child.lua_get("result"))
end

T["terminal panel"]["refreshes from events and preserves selection by hash"] = function()
	child.lua([[
		local items = {
			{ hash = "one", key = "agent", instance_count = 1, display_name = "One", cwd = "/tmp", status = "idle", term = { focus = function() end } },
			{ hash = "two", key = "agent", instance_count = 2, display_name = "Two", cwd = "/tmp", status = "working", term = { focus = function() end } },
		}
		local listener
		local history = {
			filter = function() return items end,
		}
		local function subscribe(cb)
			listener = cb
			return function() listener = nil end
		end
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.hash .. ":" .. item.status end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.toggle({}, history, subscribe)
		local win = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_cursor(win, { 3, 0 })
		items[2].status = "blocked"
		items = { items[2], items[1] }
		listener({ type = "status" })
		vim.wait(100, function()
			return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 1, 2, false)[1] == "two:blocked (blocked)"
		end)
		result = {
			lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false),
			cursor = vim.api.nvim_win_get_cursor(win),
		}
	]])

	assert.same({
		lines = { "󰉋 /tmp", "one:idle    (idle)", "two:blocked (blocked)" },
		cursor = { 3, 0 },
	}, child.lua_get("result"))
end

T["terminal panel"]["shows full cwd paths while keeping nested cwd grouped"] = function()
	child.lua([[
		local items = {
			{ hash = "parent", cwd = "/tmp/a", label = "long", status = "idle", term = { focus = function() end } },
			{ hash = "child", cwd = "/tmp/a/b", label = "x", status = "working", term = { focus = function() end } },
		}
		local history = { filter = function() return items end }
		local function subscribe() return function() end end
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.label end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.toggle({}, history, subscribe)
		result = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false)
	]])

	assert.same({
		"󰉋 /tmp/a",
		"long (idle)",
		"󰉋 /tmp/a/b",
		"x    (working)",
	}, child.lua_get("result"))
end

T["terminal panel"]["shortens home directories without shortening sibling paths"] = function()
	child.lua([[
		vim.env.HOME = "/tmp/panel-home"
		local items = {
			{ cwd = "/tmp/panel-home", term = {} },
			{ cwd = "/tmp/panel-home/project", term = {} },
			{ cwd = "/tmp/panel-home-other", term = {} },
		}
		local history = { filter = function() return items end }
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = {} } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function() return "terminal" end end,
		}
		require("neoplane.terms.term_panel").toggle({}, history, function() return function() end end)
		result = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false)
	]])

	assert.same({
		"󰉋 /tmp/panel-home-other",
		"terminal",
		"󰉋 ~",
		"terminal",
		"󰉋 ~/project",
		"terminal",
	}, child.lua_get("result"))
end

T["terminal panel"]["shows the task auto mode is waiting for and refreshes when it changes"] = function()
	child.lua([[
		local items = { { cwd = "/tmp", status = "idle", term = { focus = function() end } } }
		local history = { filter = function() return items end }
		local waiting
		local auto_listener
		package.loaded["neoplane.terms.artifacts.auto"] = {
			auto_status = function() return waiting end,
			subscribe_auto = function(callback)
				auto_listener = callback
				return function() auto_listener = nil end
			end,
		}
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function() return "terminal" end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.toggle({}, history, function() return function() end end)
		local buf = vim.api.nvim_get_current_buf()
		local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		waiting = "waiting for task sample/one"
		auto_listener()
		vim.wait(100, function() return vim.api.nvim_buf_line_count(buf) == 3 end)
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		panel.toggle({}, history, function() return function() end end)
		result = { before = before, after = after, unsubscribed = auto_listener == nil }
	]])

	assert.same({
		before = { "󰉋 /tmp", "terminal (idle)" },
		after = { "waiting for task sample/one", "󰉋 /tmp", "terminal (idle)" },
		unsubscribed = true,
	}, child.lua_get("result"))
end

T["terminal panel"]["highlights directories and terminal states"] = function()
	child.lua([[
		local items = {
			{ hash = "default", instance_count = 1, cwd = "/tmp", status = "idle", term = { focus = function() end } },
			{ hash = "unseen", instance_count = 2, cwd = "/tmp", status = "working", changed = 1, term = { focus = function() end } },
			{ hash = "failure", instance_count = 3, cwd = "/tmp", status = "failure", changed = 2, term = { focus = function() end } },
			{ hash = "killed", instance_count = 4, cwd = "/tmp", status = "killed", term = { focus = function() end } },
		}
		local history = { filter = function() return items end }
		local function subscribe() return function() end end
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function(item) return item.hash end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.toggle({}, history, subscribe)
		local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_get_current_buf(), -1, 0, -1, { details = true })
		result = vim.tbl_map(function(mark)
			return { row = mark[2] + 1, group = mark[4].hl_group }
		end, marks)
	]])

	assert.same({
		{ row = 1, group = "NeoTreeDirectoryIcon" },
		{ row = 1, group = "NeoTreeDirectoryName" },
		{ row = 2, group = "NeoTreeFileName" },
		{ row = 3, group = "DiagnosticWarn" },
		{ row = 4, group = "DiagnosticError" },
		{ row = 5, group = "DiagnosticWarn" },
	}, child.lua_get("result"))
end

T["terminal panel"]["shows the icon, status and age of each terminal in aligned columns"] = function()
	child.lua([[
		local now = os.time()
		os.time = function() return now end
		local function item(key, instance_count, status, age)
			return {
				key = key,
				display_name = key,
				instance_count = instance_count,
				cwd = "/tmp",
				status = status,
				term = { status_changed_at = now - age },
			}
		end
		local items = {
			item("agent", 2, "killed", 30),
			item("agent", 3, "killed", 300),
			item("agent", 4, "failure", 7200),
		}
		local history = { filter = function() return items end }
		package.loaded["neoplane.config"] = { term_panel = { width = 40, keybindings = {} } }
		require("neoplane.terms.term_panel").toggle({}, history, function() return function() end end)
		result = vim.api.nvim_buf_get_lines(0, 1, -1, false)
	]])

	assert.same({
		"■ agent:2              (killed)",
		"■ agent:3              (killed 5m)",
		"✗ agent:4              (failure 2h)",
	}, child.lua_get("result"))
end

T["terminal panel"]["renders an empty state and enter is a no-op"] = function()
	child.lua([[
		local history = {
			filter = function() return {} end,
		}
		local function subscribe() return function() end end
		package.loaded["neoplane.config"] = { term_panel = { width = 24, keybindings = { ["<CR>"] = "focus" } } }
		package.loaded["neoplane.terms.format_item"] = {
			format_item = function() return function() error("must not format") end end,
		}
		local panel = require("neoplane.terms.term_panel")
		panel.toggle({}, history, subscribe)
		local buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		result = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	]])

	assert.same({ "No matching terminals" }, child.lua_get("result"))
end

return T
