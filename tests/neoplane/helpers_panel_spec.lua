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

---@param count? integer number of distinct rows, instead of the three default ones
---@param view? table the panel's view when the filter opens
local function setup(count, view, immediate)
	child.lua(
		[=[
		local count, view = ...
		panel_utils = require("neoplane.helpers.panel")
		local rows = { { text = "same", id = 1 }, { text = "same", id = 2 }, { text = "other", id = 3 } }
		if count then
			rows = {}
			for i = 1, count do rows[i] = { text = "row" .. i, id = i } end
		end
		panel = { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf(), rows = rows }
		local ns = vim.api.nvim_create_namespace("filter-test")
		renders = 0
		function render()
			renders = renders + 1
			panel.rows = panel_utils.filter_rows(rows, panel.filter)
			vim.api.nvim_buf_set_lines(panel.buf, 0, -1, false, vim.tbl_map(function(row) return row.text end, panel.rows))
			vim.api.nvim_buf_clear_namespace(panel.buf, ns, 0, -1)
			panel_utils.highlight_filter(panel, ns)
		end
		render()
		vim.api.nvim_win_set_cursor(panel.win, { 3, 0 })
		if view then vim.fn.winrestview(view) end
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
		function panel_view()
			return vim.api.nvim_win_call(panel.win, vim.fn.winsaveview)
		end
		function assert_selected_above_popup()
			vim.cmd.redraw()
			local row = vim.fn.screenpos(panel.win, panel.filter_index, 1).row
			local popup_top = vim.api.nvim_win_get_position(panel.filter_popup)[1]
			assert(row > 0 and row <= popup_top, vim.inspect({ panel.filter_index, row, popup_top, panel_view() }))
			assert(vim.api.nvim_win_get_cursor(panel.win)[1] == panel.filter_index)
			assert(vim.v.errmsg == "", vim.v.errmsg)
		end
	]=],
		{ count or false, view or false }
	)
	if not immediate then
		child.lua([=[vim.wait(150, function() return false end)]=])
	end
end

T["an immediate selection survives the initial prompt change"] = function()
	for _, move in ipairs({ { "<C-n>", 2 }, { "<C-p>", 3 } }) do
		restart_child()
		setup(nil, nil, true)
		child.lua(
			[=[
			local key, expected = ...
			press(key)
			vim.wait(200, function() return false end)
			assert(panel.filter_index == expected, panel.filter_index)
			press("<CR>")
			assert(accepted == expected, accepted)
		]=],
			move
		)
	end
end

T["accept preserves an immediate selection with an unchanged update pending"] = function()
	setup(nil, nil, true)
	child.lua([=[
		press("<C-n>")
		vim.api.nvim_exec_autocmds("TextChangedI", { buffer = input })
		press("<CR>")
		assert(accepted == 2, accepted)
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

local function setup_beside_window(split, winbar, height, count)
	child.lua("vim.cmd(...)", { split or "leftabove vsplit" })
	child.lua("vim.wo.winbar = ...", { winbar or "" })
	if height then
		child.lua("vim.api.nvim_win_set_height(0, ...)", { height })
	end
	setup(count)
	child.lua([=[
		popup = vim.api.nvim_get_current_win()
		function assert_popup_fits_panel()
			local config = vim.api.nvim_win_get_config(popup)
			local width, height = vim.api.nvim_win_get_width(panel.win), vim.fn.getwininfo(panel.win)[1].height
			assert(config.width == width - 2 and config.row == height - 3, vim.inspect({ config.width, config.row, width, height }))
			assert(config.col == 0 and config.win == panel.win and config.height == 1)
			vim.cmd.redraw()
			local top, left = unpack(vim.api.nvim_win_get_position(panel.win))
			local popup_top, popup_left = unpack(vim.api.nvim_win_get_position(popup))
			assert(popup_left == left, vim.inspect({ popup_left, left }))
			local bottom = math.max(top + vim.api.nvim_win_get_height(panel.win), 3)
			assert(popup_top + 3 == bottom, vim.inspect({ popup_top, bottom }))
		end
		function resize_handlers()
			return #vim.api.nvim_get_autocmds({ event = "WinResized" })
		end
	]=])
end

T["the popup and its border open at the bottom of a panel, inside its lines and columns"] = function()
	for _, split in ipairs({ "leftabove vsplit", "rightbelow vsplit", "leftabove split", "rightbelow split" }) do
		for _, winbar in ipairs({ "", "bar" }) do
			restart_child()
			setup_beside_window(split, winbar)
			child.lua([=[assert_popup_fits_panel()]=])
		end
	end
end

T["a panel too short for the popup keeps it on its last line, over the lines above"] = function()
	for _, split in ipairs({ "leftabove split", "rightbelow split" }) do
		for _, height in ipairs({ 1, 2 }) do
			restart_child()
			setup_beside_window(split, nil, height)
			child.lua([=[
				assert(vim.api.nvim_win_get_height(panel.win) < 3)
				assert_popup_fits_panel()
				assert(vim.v.errmsg == "", vim.v.errmsg)
			]=])
		end
	end
end

T["the popup follows a resize of its panel window and of the editor"] = function()
	setup_beside_window()
	for _, resize in ipairs({
		"vim.api.nvim_win_set_width(panel.win, 20)",
		"vim.api.nvim_win_call(panel.win, vim.cmd.split)",
		"vim.api.nvim_win_set_height(panel.win, 2)",
		"vim.api.nvim_win_set_height(panel.win, 8)",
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

T["the popup follows its panel's winbar while open"] = function()
	setup_beside_window(nil, nil, nil, 60)
	child.lua([=[
		for _ = 1, 39 do press("<C-n>") end
		for _, winbar in ipairs({ "bar", "", "bar", "" }) do
			vim.wo[panel.win].winbar = winbar
			assert(vim.wait(500, function()
				return vim.api.nvim_win_get_config(popup).row == vim.fn.getwininfo(panel.win)[1].height - 3
			end))
			assert_popup_fits_panel()
			assert_selected_above_popup()
		end
		vim.api.nvim_set_current_win(panel.win)
		vim.fn.winrestview({ topline = 1, lnum = 5 })
		local view = panel_view()
		vim.wo[panel.win].winbar = "bar"
		assert(vim.wait(500, function()
			return vim.api.nvim_win_get_config(popup).row == vim.fn.getwininfo(panel.win)[1].height - 3
		end))
		assert(vim.deep_equal(panel_view(), view))
		assert_popup_fits_panel()
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]=])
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
			assert(#vim.api.nvim_get_autocmds({ event = "OptionSet", pattern = "winbar" }) == 0)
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

local function run_then_wait_while_detaching(action)
	child.lua(
		[=[
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, { on_detach = function() vim.wait(200) end })
		assert(loadstring(...))()
		vim.api.nvim_buf_delete(detaching, { force = true })
	]=],
		{ action }
	)
end

T["the filter applies after a callback waited while a buffer detached"] = function()
	setup()
	run_then_wait_while_detaching('query("other")')
	child.lua([=[
		assert(vim.wait(500, function() return #panel.rows == 1 end), vim.inspect(panel.rows))
		assert(vim.api.nvim_buf_get_lines(panel.buf, 0, -1, false)[1] == "other")
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]=])
end

T["closing the panel closes its popup after a callback waited while a buffer detached"] = function()
	setup_beside_window()
	run_then_wait_while_detaching("vim.api.nvim_win_close(panel.win, false)")
	child.lua([=[
		assert(vim.wait(500, function() return not vim.api.nvim_win_is_valid(popup) end))
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]=])
end

T["closing the popup shows every row after a callback waited while a buffer detached"] = function()
	setup()
	child.lua([=[
		query("other")
		assert(vim.wait(500, function() return #panel.rows == 1 end))
	]=])
	run_then_wait_while_detaching("vim.api.nvim_win_close(panel.filter_popup, true)")
	child.lua([=[
		assert(vim.wait(500, function() return #panel.rows == 3 end), vim.inspect(panel.rows))
		assert(vim.api.nvim_buf_line_count(panel.buf) == 3 and vim.v.errmsg == "", vim.v.errmsg)
	]=])
end

T["the selected row stays above the popup through every selection move"] = function()
	for _, winbar in ipairs({ "", "bar" }) do
		for _, scrolloff in ipairs({ 0, 999 }) do
			restart_child()
			child.lua("vim.wo.winbar, vim.o.scrolloff = ...", { winbar, scrolloff })
			setup(60, { topline = 30, lnum = 35 })
			child.lua([=[
				assert_selected_above_popup()
				press("<C-p>")
				assert(panel.filter_index == 60)
				assert_selected_above_popup()
				press("<C-n>")
				assert(panel.filter_index == 1)
				assert_selected_above_popup()
				for _, key in ipairs({ "<C-n>", "<C-p>" }) do
					for _ = 1, 59 do
						press(key)
						assert_selected_above_popup()
					end
				end
			]=])
		end
	end
end

T["the view stays put while the selected row is visible above the popup"] = function()
	setup(60)
	child.lua([=[
		for _ = 1, 39 do press("<C-n>") end
		local topline = panel_view().topline
		assert(topline > 1)
		for _, key in ipairs({ "<C-p>", "<C-p>", "<C-p>", "<C-n>" }) do
			press(key)
			assert(panel_view().topline == topline, vim.inspect({ topline, panel_view() }))
		end
		render()
		assert(panel_view().topline == topline)
		assert_selected_above_popup()
	]=])
end

T["the selected row stays above the popup after typing, an outside render and a resize"] = function()
	child.lua("vim.cmd.split()")
	setup(60)
	child.lua([=[
		for _ = 1, 39 do press("<C-n>") end
		query("row")
		assert(vim.wait(500, function() return panel.filter_index == 1 end))
		assert_selected_above_popup()
		press("<C-p>")
		query("row5")
		assert(vim.wait(500, function() return #panel.rows == 11 end))
		assert_selected_above_popup()
		press("<C-p>")
		vim.api.nvim_win_call(panel.win, function() vim.fn.winrestview({ topline = 1, lnum = 1 }) end)
		render()
		assert_selected_above_popup()
	]=])
	for _, resize in ipairs({
		"vim.api.nvim_win_set_height(panel.win, 16)",
		"vim.api.nvim_win_set_height(panel.win, 4)",
		"vim.o.lines = 40",
		"vim.o.lines = 16",
	}) do
		child.lua(resize)
		child.lua([=[assert_selected_above_popup()]=])
	end
end

T["a panel the user moved into keeps its cursor and view until the popup is entered again"] = function()
	child.lua("vim.cmd.split()")
	setup(60)
	child.lua([=[
		for _ = 1, 39 do press("<C-n>") end
		vim.api.nvim_set_current_win(panel.win)
		vim.fn.winrestview({ topline = 1, lnum = 5 })
		view = panel_view()
		render()
		assert(vim.deep_equal(panel_view(), view), vim.inspect({ view, panel_view() }))
		vim.api.nvim_win_set_height(panel.win, 16)
	]=])
	child.lua([=[
		assert(vim.deep_equal(panel_view(), view), vim.inspect({ view, panel_view() }))
		vim.api.nvim_set_current_win(panel.filter_popup)
		assert_selected_above_popup()
	]=])
end

T["a panel with no line above the popup keeps its view, then reveals the row once it grows"] = function()
	for _, height in ipairs({ 1, 2, 3 }) do
		restart_child()
		child.lua("vim.cmd.split()")
		child.lua("vim.api.nvim_win_set_height(0, ...)", { height })
		setup(60)
		child.lua([=[
			local view = panel_view()
			for _ = 1, 30 do press("<C-n>") end
			render()
			assert(vim.deep_equal(panel_view(), view), vim.inspect({ view, panel_view() }))
			assert(vim.v.errmsg == "", vim.v.errmsg)
			vim.api.nvim_win_set_height(panel.win, 8)
		]=])
		child.lua([=[assert_selected_above_popup()]=])
	end
end

T["closing the filter leaves the view it had, or shows the accepted row"] = function()
	for _, close in ipairs({ 'press("<Esc>")', 'vim.cmd("bwipeout!")', 'press("<CR>")' }) do
		restart_child()
		child.lua("vim.o.scrolloff = 2")
		setup(60, { topline = 20, lnum = 25 })
		child.lua([=[
			for _ = 1, 44 do press("<C-n>") end
			assert_selected_above_popup()
		]=])
		child.lua(close)
		child.lua([=[
			assert(vim.wait(500, function() return #panel.rows == 60 end))
			local function scrolloff() return vim.api.nvim_get_option_value("scrolloff", { win = panel.win, scope = "local" }) end
			assert(vim.wait(500, function() return scrolloff() == -1 end), scrolloff())
		]=])
		if close == 'press("<CR>")' then
			child.lua([=[
				vim.cmd.redraw()
				assert(accepted == 45 and vim.api.nvim_win_get_cursor(panel.win)[1] == 45)
				assert(vim.fn.screenpos(panel.win, 45, 1).row > 0)
			]=])
		else
			child.lua([=[
				assert(vim.wait(500, function() return panel_view().lnum == 25 end))
				local view = panel_view()
				assert(view.topline == 20, vim.inspect(view))
			]=])
		end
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
