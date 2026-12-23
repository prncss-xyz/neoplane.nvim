local child = MiniTest.new_child_neovim()

local function restart_child()
	child.restart({ "-u", "NONE" })
	child.lua([=[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		package.loaded["neoplane.config"] = {
			filter = { keybindings = { ["<C-n>"] = "next", ["<C-p>"] = "previous", ["<CR>"] = "accept" } },
		}
	]=])
end

local T = MiniTest.new_set({
	hooks = {
		pre_case = restart_child,
		post_once = child.stop,
	},
})

T["matches all literal words case insensitively"] = function()
	child.lua([=[
		local panel_utils = require("neoplane.helpers.panel")
		local rows = { { text = "alpha [beta]" }, { text = "Alpha [beta]" }, { text = "alpha other" } }
		assert(panel_utils.filter_rows(rows, nil) == rows)
		assert(panel_utils.filter_rows(rows, "") == rows)
		assert(#panel_utils.filter_rows(rows, "  ") == 3)
		local result = panel_utils.filter_rows(rows, "[BETA] ALpha")
		assert(#result == 2 and result[1] == rows[1] and result[2] == rows[2])
		assert(#panel_utils.filter_rows(rows, "missing") == 0)
	]=])
end

local function setup()
	child.lua([=[
		panel_utils = require("neoplane.helpers.panel")
		local rows = { { text = "same", id = 1 }, { text = "same", id = 2 }, { text = "other", id = 3 } }
		panel = { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf(), rows = rows }
		local ns = vim.api.nvim_create_namespace("filter-test")
		local function render()
			panel.rows = panel_utils.filter_rows(rows, panel.filter)
			vim.api.nvim_buf_set_lines(panel.buf, 0, -1, false, vim.tbl_map(function(row) return row.text end, panel.rows))
			vim.api.nvim_buf_clear_namespace(panel.buf, ns, 0, -1)
			panel_utils.highlight_filter(panel, ns)
		end
		render()
		vim.api.nvim_win_set_cursor(panel.win, { 3, 0 })
		panel_utils.open_filter(panel, {
			render = render,
			valid = function() return vim.api.nvim_buf_is_valid(panel.buf) and vim.api.nvim_win_is_valid(panel.win) end,
			same = function(a, b) return a.id == b.id end,
			accept = function() accepted = panel.rows[vim.api.nvim_win_get_cursor(panel.win)[1]].id end,
		})
		input = vim.api.nvim_get_current_buf()
		function press(key)
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(input, "i")) do
				if map.lhs:lower() == key:lower() then map.callback(); return end
			end
			error("Missing mapping " .. key)
		end
		function query(text)
			vim.api.nvim_buf_set_lines(input, 0, -1, false, { text })
			vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		end
	]=])
end

T["reopening focuses the existing popup and preserves its query and selection"] = function()
	setup()
	child.lua([=[
		local popup = vim.api.nvim_get_current_win()
		query("same")
		assert(vim.wait(500, function() return #panel.rows == 2 end))
		press("<C-n>")
		local windows = #vim.api.nvim_list_wins()
		vim.api.nvim_set_current_win(panel.win)
		panel_utils.open_filter(panel, {})
		assert(vim.api.nvim_get_current_win() == popup)
		assert(#vim.api.nvim_list_wins() == windows)
		assert(vim.api.nvim_get_current_buf() == input)
		assert(panel.filter == "same" and panel.filter_index == 2)
		press("<Esc>")
		assert(not vim.api.nvim_win_is_valid(popup))
		assert(panel.filter_popup == nil and panel.filter == nil and #panel.rows == 3)
	]=])
end

T["debounces, wraps selection, and accepts by identity"] = function()
	setup()
	child.lua([=[
		query("same")
		assert(vim.wait(500, function() return #panel.rows == 2 end))
		press("<C-p>")
		assert(panel.filter_index == 2)
		press("<C-n>")
		assert(panel.filter_index == 1)
		press("<C-n>")
		press("<CR>")
		assert(accepted == 2 and panel.filter == nil and #panel.rows == 3)
		assert(not vim.api.nvim_buf_is_valid(input))
	]=])
end

T["uses configured filter bindings in normal and insert mode"] = function()
	child.lua([=[
		require("neoplane.config").filter.keybindings = {
			["<Down>"] = "next", ["<Up>"] = "previous", ["<C-y>"] = "accept",
		}
	]=])
	setup()
	child.lua([=[
		for _, mode in ipairs({ "n", "i" }) do
			local keys = {}
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(input, mode)) do keys[map.lhs] = true end
			assert(keys["<Down>"] and keys["<Up>"] and keys["<C-Y>"])
			assert(not keys["<C-N>"] and not keys["<C-P>"] and not keys["<CR>"])
		end
		press("<Down>")
		assert(panel.filter_index == 2)
		press("<Up>")
		assert(panel.filter_index == 1)
		press("<C-y>")
		assert(accepted == 1)
	]=])
end

T["cancel restores cursor and ignores pending updates"] = function()
	setup()
	child.lua([=[
		query("same")
		press("<Esc>")
		vim.wait(150, function() return false end)
		assert(panel.filter == nil and #panel.rows == 3 and accepted == nil)
		assert(vim.api.nvim_win_get_cursor(panel.win)[1] == 3)
	]=])
end

T["accept flushes pending input and handles no matches"] = function()
	setup()
	child.lua([=[
		query("missing")
		press("<CR>")
		assert(accepted == nil and panel.filter == nil and #panel.rows == 3)
	]=])
end

local function setup_beside_window(split)
	child.lua("vim.cmd(...)", { split or "leftabove vsplit" })
	setup()
	child.lua([=[
		popup = vim.api.nvim_get_current_win()
		function assert_popup_fits_panel()
			local config = vim.api.nvim_win_get_config(popup)
			local width, height = vim.api.nvim_win_get_width(panel.win), vim.api.nvim_win_get_height(panel.win)
			assert(config.width == width - 2 and config.row == height - 1, vim.inspect({ config.width, config.row, width, height }))
			assert(config.col == 0 and config.win == panel.win and config.height == 1)
			vim.cmd.redraw()
			local left, popup_left = vim.api.nvim_win_get_position(panel.win)[2], vim.api.nvim_win_get_position(popup)[2]
			assert(popup_left == left, vim.inspect({ popup_left, left }))
		end
		function resize_handlers()
			return #vim.api.nvim_get_autocmds({ event = "WinResized" })
		end
	]=])
end

T["the popup and its border open inside the columns of a panel on either side"] = function()
	for _, split in ipairs({ "leftabove vsplit", "rightbelow vsplit" }) do
		restart_child()
		setup_beside_window(split)
		child.lua([=[assert_popup_fits_panel()]=])
	end
end

T["the popup follows a resize of its panel window and of the editor"] = function()
	setup_beside_window()
	for _, resize in ipairs({
		"vim.api.nvim_win_set_width(panel.win, 20)",
		"vim.api.nvim_win_call(panel.win, vim.cmd.split)",
		"vim.o.columns, vim.o.lines = 50, 14",
		"vim.o.columns, vim.o.lines = 120, 40",
	}) do
		child.lua(resize)
		child.lua([=[
			assert_popup_fits_panel()
			assert(vim.wo[popup].winfixbuf and not vim.wo[popup].number)
			assert(type(vim.api.nvim_win_get_config(popup).border) == "table")
			assert(vim.v.errmsg == "", vim.v.errmsg)
		]=])
	end
end

T["the popup keeps a column when its panel window is squeezed to no width"] = function()
	setup_beside_window()
	child.lua([=[
		vim.o.winminwidth, vim.o.equalalways = 0, false
		vim.api.nvim_win_set_width(panel.win, 0)
	]=])
	child.lua([=[
		assert(vim.v.errmsg == "", vim.v.errmsg)
		assert(vim.api.nvim_win_get_width(panel.win) == 0)
		assert(vim.api.nvim_win_get_config(popup).width == 1)
	]=])
end

T["the popup stops following resizes once it is closed"] = function()
	for _, close in ipairs({ 'press("<CR>")', 'press("<Esc>")', 'vim.cmd("bwipeout!")' }) do
		restart_child()
		setup_beside_window()
		child.lua([=[assert(resize_handlers() == 1)]=])
		child.lua(close)
		child.lua([=[
			assert(not vim.api.nvim_win_is_valid(popup))
			assert(resize_handlers() == 0)
		]=])
	end
end

T["closing or moving the panel closes its popup and cancels pending input"] = function()
	for _, close in ipairs({
		"vim.api.nvim_win_close(panel.win, false)",
		"vim.api.nvim_win_call(panel.win, function() vim.cmd.wincmd('T') end)",
		"vim.api.nvim_buf_delete(panel.buf, { force = true })",
	}) do
		restart_child()
		setup_beside_window()
		child.lua('query("same")')
		child.lua(close)
		child.lua([=[
			assert(vim.wait(500, function() return not vim.api.nvim_win_is_valid(popup) end))
			vim.wait(150, function() return false end)
			assert(not vim.api.nvim_buf_is_valid(input) and resize_handlers() == 0)
			assert(panel.filter == nil and panel.filter_index == nil and accepted == nil)
			assert(vim.v.errmsg == "", vim.v.errmsg)
		]=])
	end
end

T["binds panel actions and provides help from configured bindings"] = function()
	child.lua([=[
		local utils = require("neoplane.helpers.panel")
		local panel = { buf = vim.api.nvim_get_current_buf() }
		local bindings = { x = "close", ["?"] = "help" }
		local called
		utils.bind(panel, bindings, { close = function(state) called = state end })
		local maps = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(panel.buf, "n")) do
			maps[map.lhs] = map
		end
		assert(maps.x.silent == 1 and maps.x.nowait == 1)
		maps.x.callback()
		assert(called == panel)
		maps["?"].callback()
		local win = vim.api.nvim_get_current_win()
		local buf = vim.api.nvim_get_current_buf()
		assert(buf ~= panel.buf)
		assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "?  help", "x  close" }))
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			if map.lhs == "q" then map.callback(); break end
		end
		assert(not vim.api.nvim_win_is_valid(win))
	]=])
end

T["rejects unknown panel operations"] = function()
	child.lua([=[
		local ok, err = pcall(require("neoplane.helpers.panel").bind,
			{ buf = vim.api.nvim_get_current_buf() }, { x = "missing" }, {})
		assert(not ok and err:find("Unknown panel operation: missing", 1, true))
	]=])
end

return T
