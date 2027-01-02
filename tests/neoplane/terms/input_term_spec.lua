local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart()
			child.lua([[
				local repo = vim.fn.getcwd()
				vim.o.runtimepath = table.concat({ repo, vim.fs.joinpath(repo, ".tests", "mini.test"), vim.env.VIMRUNTIME }, ",")
				vim.o.columns, vim.o.lines = 120, 40
				root = vim.uv.fs_realpath(vim.fn.tempname()) or vim.fn.tempname()
				vim.fn.mkdir(root, "p")
				root = vim.uv.fs_realpath(root)
				dir = vim.fs.joinpath(root, "work")
				other = vim.fs.joinpath(root, "other")
				vim.fn.mkdir(dir, "p")
				vim.fn.mkdir(other, "p")
				vim.cmd.cd(dir)
				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				require("neoplane").setup({
					dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					term_panel = { width = 40, keybindings = { ["<CR>"] = "focus", ["x"] = "kill" } },
				})
				terms = require("neoplane.terms")
				host = require("neoplane.terms.host")
				any = require("neoplane.terms.get_query_fn").any
				submitted = {}
				function wait_for(predicate)
					assert(vim.wait(5000, predicate, 10), "Timed out")
				end
				function open_input(opts)
					opts = vim.tbl_extend("keep", opts or {}, { prompt = "Task", cwd = dir })
					opts.on_submit = opts.on_submit or function(contents)
						table.insert(submitted, contents)
					end
					return terms.input(opts)
				end
				function open_real_term()
					return require("neoplane.terms.create_term"):new({ cmd = "cat" }, function() end)
				end
				function lines(buf)
					return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
				end
				function panel_lines(query)
					terms.toggle_panel(query or { cwd = any })
					local result = lines(0)
					terms.toggle_panel(query or { cwd = any })
					return result
				end
				function listed(item, query)
					local needle = "input:" .. item.instance_count
					for _, line in ipairs(panel_lines(query)) do
						if line:find(needle, 1, true) then
							return true
						end
					end
					return false
				end
				function input_buffers()
					return #vim.tbl_filter(function(buf)
						return vim.api.nvim_buf_get_name(buf):match("^neoplane://input/") ~= nil
					end, vim.api.nvim_list_bufs())
				end
				function shown_input()
					local current = host.current()
					return current ~= nil and vim.api.nvim_buf_get_name(current.bufnr):match("^neoplane://input/") ~= nil
				end
				function next_tick()
					local done = false
					vim.schedule(function() done = true end)
					wait_for(function() return done end)
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

local function eventually(expr)
	assert(
		vim.wait(5000, function()
			return child.lua_get(expr)
		end, 20),
		"Timed out waiting for " .. expr
	)
end

local function wait_insert()
	eventually([[vim.api.nvim_get_mode().mode == "i"]])
end

T["toggle or default hides an open input without starting a terminal"] = function()
	child.lua([[
		item = open_input()
		terms.toggle_or_default()
		result = { hidden = not shown_input(), buffers = input_buffers() }
	]])
	assert.same(child.lua_get("result"), { hidden = true, buffers = 1 })
end

T["opens in the host focused in insert mode with a markdown buffer and a winbar"] = function()
	child.lua([[
		item = open_input({ prompt = "New 100% task" })
	]])
	wait_insert()
	child.lua([[
		local view = host.current()
		result = {
			count = item.instance_count,
			type = item.type,
			key = item.key,
			display_name = item.display_name,
			cwd = item.cwd,
			current = vim.api.nvim_get_current_win() == view.window,
			filetype = vim.bo[view.bufnr].filetype,
			buftype = vim.bo[view.bufnr].buftype,
			bufhidden = vim.bo[view.bufnr].bufhidden,
			float = vim.api.nvim_win_get_config(view.window).relative ~= "",
			winbar = vim.wo[view.window].winbar,
			rendered = vim.api.nvim_eval_statusline(vim.wo[view.window].winbar, { winid = view.window, use_winbar = true }).str,
		}
	]])
	assert.same({
		count = 2,
		type = "input",
		display_name = "New 100% task",
		cwd = child.lua_get("dir"),
		current = true,
		filetype = "markdown",
		buftype = "acwrite",
		bufhidden = "hide",
		float = true,
		winbar = " 2 New 100%% task  ·  <C-CR> submit · <C-c> cancel · q hide",
		rendered = " 2 New 100% task  ·  <C-CR> submit · <C-c> cancel · q hide",
	}, child.lua_get("result"))
end

T["is listed in term_panel and the picker by its cwd"] = function()
	child.lua([[
		item = open_input()
		local choices
		vim.ui.select = function(items, opts)
			choices = vim.tbl_map(opts.format_item, items)
		end
		terms.focus({ cwd = any, prompt = "Select" })
		local any_choices = choices
		terms.focus({ cwd = dir, prompt = "Select" })
		result = {
			panel = vim.tbl_filter(function(line) return line:find("input:", 1, true) ~= nil end, panel_lines()),
			matching_panel = listed(item, { cwd = dir }),
			other_panel = listed(item, { cwd = other }),
			any_choices = any_choices,
			scoped_choices = choices,
		}
	]])
	local result = child.lua_get("result")
	assert.same(1, #result.panel)
	assert(result.panel[1]:find("input:2 +—  Task"), result.panel[1])
	assert.same(true, result.matching_panel)
	assert.same(false, result.other_panel)
	assert.same(1, #result.any_choices)
	assert(result.any_choices[1]:find("(" .. child.lua_get("dir") .. ")", 1, true), result.any_choices[1])
	assert.same(1, #result.scoped_choices)
end

T["follows the split layout and toggle_layout, keeping its winbar"] = function()
	child.lua([[
		require("neoplane").set_layout("split")
		item = open_input()
		local view = host.current()
		result = {
			split = vim.api.nvim_win_get_config(view.window).relative == "",
			split_winbar = vim.wo[view.window].winbar:match("^%s*" .. item.instance_count .. " Task") ~= nil,
		}
		require("neoplane").toggle_layout()
		result.float = vim.api.nvim_win_get_config(view.window).relative ~= ""
		result.float_winbar = vim.wo[view.window].winbar:match("^%s*" .. item.instance_count .. " Task") ~= nil
		result.current = vim.api.nvim_get_current_win() == view.window
		local window = view.window
		local real = open_real_term()
		real:focus()
		result.reused = real.terminal.window == window
		result.real_winbar = vim.wo[window].winbar
		result.input_hidden = view.window == nil
	]])
	assert.same({
		split = true,
		split_winbar = true,
		float = true,
		float_winbar = true,
		current = true,
		reused = true,
		real_winbar = "",
		input_hidden = true,
	}, child.lua_get("result"))
end

T["keeps the draft across hide and show by key, toggle, count, picker and term_panel"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("hello", "<Esc>", "q")
	eventually([[not shown_input()]])
	child.lua([[
		result = { hidden_by_q = not shown_input() }
		terms.focus({ instance_count = item.instance_count })
		local view = host.current()
		buf = view.bufnr
		result.by_count = lines(buf)
	]])
	child.type_keys("<Esc>")
	child.lua([[
		next_tick()
		result.shown_after_esc = shown_input()
		host.hide()
		terms.toggle({ instance_count = item.instance_count })
		result.shown_by_toggle = shown_input()
		terms.toggle({ instance_count = item.instance_count })
		result.hidden_by_toggle = not shown_input()
		vim.ui.select = function(items, _, cb)
			cb(items[1])
		end
		terms.focus({ cwd = any, prompt = "Select" })
		result.by_picker = shown_input() and lines(host.current().bufnr)
		host.hide()
		terms.toggle_panel({ cwd = any })
		local row
		for index, line in ipairs(lines(0)) do
			if line:find("input:", 1, true) then
				row = index
			end
		end
		vim.api.nvim_win_set_cursor(0, { row, 0 })
	]])
	child.type_keys("<CR>")
	eventually([[shown_input()]])
	child.lua([[
		result.by_panel = shown_input() and lines(host.current().bufnr)
		terms.toggle_panel({ cwd = any })
		result.listed = listed(item)
	]])
	assert.same({
		hidden_by_q = true,
		by_count = { "hello" },
		shown_after_esc = true,
		shown_by_toggle = true,
		hidden_by_toggle = true,
		by_picker = { "hello" },
		by_panel = { "hello" },
		listed = true,
	}, child.lua_get("result"))
end

T["replaces the shown item when toggling between input and real terms"] = function()
	child.lua([[
		item = open_input()
		local view = host.current()
		local buf = view.bufnr
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "draft" })
		local real = open_real_term()
		real:toggle()
		result = {
			real_shown = host.current() == real.terminal and view.window == nil,
			draft = lines(buf),
		}
		item.term:toggle()
		result.input_shown = host.current() == view and real.terminal.window == nil
		result.draft_after_switch = lines(buf)
		item.term:toggle()
		result.closed = host.current() == nil
	]])
	assert.same({
		real_shown = true,
		draft = { "draft" },
		input_shown = true,
		draft_after_switch = { "draft" },
		closed = true,
	}, child.lua_get("result"))
end

T["reopens in a new host after its buffer was replaced, leaving the file window alone"] = function()
	child.lua([[
		local input = open_input()
		local view = host.current()
		local float = view.window
		vim.cmd.edit(vim.fs.joinpath(dir, "mine.txt"))
		local mine = vim.api.nvim_get_current_buf()
		assert(not input.term:is_open())
		wait_for(function() return not vim.api.nvim_win_is_valid(float) end)
		local window = vim.api.nvim_get_current_win()
		assert(vim.api.nvim_win_get_config(window).relative == "")
		input.term:toggle()
		assert(input.term:is_open())
		assert(view.window ~= window)
		assert(vim.api.nvim_win_get_buf(window) == mine)
	]])
end

T["restart clears the draft and keeps the item, count and cwd"] = function()
	child.lua([[
		item = open_input()
		local buf = host.current().bufnr
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two" })
		terms.restart({ instance_count = item.instance_count })
		result = { by_count = lines(buf) }
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "three" })
		host.hide()
		terms.restart({})
		result.latest = lines(buf)
		result.count = item.instance_count
		result.cwd = item.cwd
		result.listed = listed(item)
	]])
	assert.same({
		by_count = { "" },
		latest = { "" },
		count = 2,
		cwd = child.lua_get("dir"),
		listed = true,
	}, child.lua_get("result"))
end

T["put inserts the expanded text at the last cursor position by count and as latest"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("ab", "<Esc>", "q")
	eventually([[not shown_input()]])
	child.lua([[
		vim.fn.system({ "git", "init", dir })
		vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
		terms.put({ instance_count = item.instance_count }, "<{path}>")
		local view = host.current()
		buf = view.bufnr
		result = {
			by_count = lines(buf),
			focused = vim.api.nvim_get_current_win() == view.window,
		}
		vim.cmd.wincmd("p")
		result.hidden_on_leave = not shown_input()
		terms.put({}, "Y")
		result.latest = lines(buf)
	]])
	assert.same({
		by_count = { "a<@source.txt >b" },
		focused = true,
		hidden_on_leave = true,
		latest = { "a<@source.txt >Yb" },
	}, child.lua_get("result"))
end

local blockwise_dollar_lines = { "abcdefgh", "abcdefghijklmnop", "abcde" }

---@param source string[]
---@param cursor integer[]
---@param keys string
---@param last? boolean
---@return string[] inserted lines of the input term, the span first
local function put_selection(source, cursor, keys, last)
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("<Esc>", "q")
	eventually([[not shown_input()]])
	child.lua(
		[[
		local source, cursor = ...
		vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
		vim.api.nvim_buf_set_lines(0, 0, -1, false, source)
		vim.api.nvim_win_set_cursor(0, cursor)
		vim.keymap.set({ "x", "s", "n" }, "Z", function()
			terms.put({ instance_count = item.instance_count }, "{selection_span}\n{selection_contents}")
			put_done = true
		end)
	]],
		{ source, cursor }
	)
	child.type_keys(keys, last and "<Esc>" or "", "Z")
	eventually([[put_done]])
	return child.lua_get("lines(host.current().bufnr)")
end

T["put expands the last blockwise selection from Insert mode"] = function()
	child.lua([[
		vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
		vim.wo.virtualedit = "insert"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "abcdefghijklmnop", "abcde" })
		vim.api.nvim_win_set_cursor(0, { 1, 2 })
		vim.keymap.set("i", "<F5>", function()
			result = require("neoplane.put").expand("{selection_span}\n{selection_contents}", { bufnr = vim.api.nvim_get_current_buf() })
		end)
	]])
	child.type_keys("<C-v>2j$", "<Esc>", "i", "<F5>")
	assert.same("@source.txt:L1C:3-L3C:5\ncdefgh\ncdefghijklmnop\ncde\n", child.lua_get("result"))
	assert.same("i", child.lua_get("vim.fn.mode()"))
end

for mode, keys in pairs({ n = "", i = "i" }) do
	T["put reads the saved Visual marks from an expression mapping in mode " .. mode] = function()
		child.lua([[
			vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "abcdefghijklmnop", "abcde" })
			vim.api.nvim_win_set_cursor(0, { 1, 2 })
			local function context()
				return { vim.fn.mode(), vim.api.nvim_get_current_win(), vim.fn.winsaveview(), vim.api.nvim_list_bufs() }
			end
			vim.keymap.set({ "n", "i" }, "<F5>", function()
				local before = context()
				result = require("neoplane.put").expand("{selection_span}\n{selection_contents}", { bufnr = vim.api.nvim_get_current_buf() })
				preserved = vim.deep_equal(before, context())
				return ""
			end, { expr = true })
		]])
		child.type_keys("<C-v>2j$", "<Esc>", keys, "<F5>")
		assert.same("@source.txt:L1C:3-L3C:6\ncdefgh\nabcdefghijklmnop\nabcde\n", child.lua_get("result"))
		assert.same(true, child.lua_get("preserved"))
		assert.same(mode, child.lua_get("vim.fn.mode()"))
	end
end

T["put can expand the current blockwise selection directly from Visual mode"] = function()
	child.lua([[
		vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "abcdefghijklmnop", "abcde" })
		vim.api.nvim_win_set_cursor(0, { 1, 2 })
		vim.keymap.set("x", "<F5>", function()
			result = require("neoplane.put").expand("{selection_contents}", { bufnr = vim.api.nvim_get_current_buf() })
		end)
	]])
	child.type_keys("<C-v>2j$", "<F5>")
	assert.same("cdefgh\ncdefghijklmnop\ncde\n", child.lua_get("result"))
end

T["put expands the last blockwise selection from Terminal mode"] = function()
	child.lua([[
		vim.cmd("terminal printf 'abcdefgh\\nabcdefghijklmnop\\nabcde\\n'; cat")
		wait_for(function() return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "abcdefgh" end)
		vim.api.nvim_win_set_cursor(0, { 1, 2 })
		local function context()
			return { vim.fn.mode(), vim.api.nvim_get_current_win(), vim.fn.winsaveview(), vim.api.nvim_list_bufs() }
		end
		vim.keymap.set("t", "<F5>", function()
			local before = context()
			events = {}
			local observer = vim.api.nvim_create_autocmd({ "BufNew", "BufWipeout", "ModeChanged", "TermEnter", "TermLeave" }, {
				callback = function(ev) table.insert(events, ev.event) end,
			})
			result = require("neoplane.put").expand("{selection_contents}", { bufnr = vim.api.nvim_get_current_buf() })
			preserved = vim.deep_equal(before, context())
			vim.api.nvim_del_autocmd(observer)
		end)
	]])
	child.type_keys("<C-v>2j$", "<Esc>", "i", "<F5>")
	assert.same("cdefgh\ncdefghijklmnop\ncde\n", child.lua_get("result"))
	assert.same(true, child.lua_get("preserved"))
	assert.same({}, child.lua_get("events"))
	assert.same("t", child.lua_get("vim.fn.mode()"))
end

for mode, keys in pairs({ Visual = "", Select = "<C-g>" }) do
	T["put preserves " .. mode .. " mode while reading another buffer's last block"] = function()
		child.lua([[
			vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abcdefgh", "abcdefghijklmnop", "abcde" })
			vim.api.nvim_win_set_cursor(0, { 1, 2 })
			source = vim.api.nvim_get_current_buf()
		]])
		child.type_keys("<C-v>2j$", "<Esc>")
		child.lua([[
			vim.cmd.new()
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "caller text", "caller selection" })
			vim.api.nvim_win_set_cursor(0, { 1, 1 })
			local function context()
				return { vim.fn.mode(), vim.fn.getpos("v"), vim.fn.winsaveview(), vim.api.nvim_get_current_win() }
			end
			vim.keymap.set({ "x", "s" }, "<F5>", function()
				local before = context()
				result = require("neoplane.put").expand("{selection_span}\n{selection_contents}", { bufnr = source })
				preserved = vim.deep_equal(before, context())
			end)
		]])
		child.type_keys("vj2l", keys, "<F5>")
		assert.same("@source.txt:L1C:3-L3C:5\ncdefgh\ncdefghijklmnop\ncde\n", child.lua_get("result"))
		assert.same(true, child.lua_get("preserved"))
	end
end

for name, case in pairs({
	downwards = { { 1, 2 }, "<C-v>2j$", "L1C:3-L3C:5", { "cdefgh", "cdefghijklmnop", "cde" } },
	upwards = { { 3, 2 }, "<C-v>2k$", "L1C:3-L3C:5", { "cdefgh", "cdefghijklmnop", "cde" } },
	blockwise = { { 1, 2 }, "<C-v>2j2l", "L1C:3-L3C:5", { "cde", "cde", "cde" } },
	["left dollar"] = { { 1, 2 }, "<C-v>2j$h", "L1C:3-L3C:5", { "cde", "cde", "cde" } },
}) do
	T["put sends the last blockwise selection: " .. name] = function()
		local expected = vim.list_extend({ "@source.txt:" .. case[3] }, case[4])
		table.insert(expected, "")
		assert.same(expected, put_selection(blockwise_dollar_lines, case[1], case[2], true))
	end
end

for name, case in pairs({
	downwards = { { 1, 2 }, "<C-v>2j$" },
	upwards = { { 3, 2 }, "<C-v>2k$" },
	["in Select mode"] = { { 1, 2 }, "<C-v>2j$<C-g>" },
	["extended in Select mode"] = { { 1, 2 }, "g<C-h><C-o>2j<C-o>$" },
}) do
	T["put sends a blockwise $ selection to the end of every line: " .. name] = function()
		assert.same(
			{ "@source.txt:L1C:3-L3C:5", "cdefgh", "cdefghijklmnop", "cde", "" },
			put_selection(blockwise_dollar_lines, case[1], case[2])
		)
	end
end

for name, case in pairs({
	["a short first line"] = {
		source = { "ab", "abcdefgh", "abcde" },
		cursor = { 3, 4 },
		keys = "<C-v>2k$",
		span = "L1C:2-L3C:5",
		contents = { "", "cdefgh", "cde" },
	},
	["an empty first line"] = {
		source = { "", "abcdefgh" },
		cursor = { 2, 3 },
		keys = "<C-v>k$",
		span = "L1C:1-L2C:8",
		contents = { "", "abcdefgh" },
	},
	["a short last line"] = {
		source = { "abcdefgh", "ab" },
		cursor = { 1, 4 },
		keys = "<C-v>j$",
		span = "L1C:3-L2C:2",
		contents = { "cdefgh", "" },
	},
	["an empty last line"] = {
		source = { "abcdefgh", "" },
		cursor = { 1, 4 },
		keys = "<C-v>j$",
		span = "L1C:1-L2C:1",
		contents = { "abcdefgh", "" },
	},
	["tabs"] = {
		source = { "\tabc", "0123456789abcdef", "x\ty" },
		cursor = { 3, 2 },
		keys = "<C-v>2k$",
		span = "L1C:2-L3C:3",
		contents = { "abc", "89abcdef", "y" },
	},
	["a left column inside a tab"] = {
		source = { "\tabc", "0123456789" },
		cursor = { 2, 3 },
		keys = "<C-v>k$",
		span = "L1C:1-L2C:10",
		contents = { "     abc", "3456789" },
	},
	["multibyte characters"] = {
		source = { "éééé", "a語語語" },
		cursor = { 1, 4 },
		keys = "<C-v>j$",
		span = "L1C:5-L2C:8",
		contents = { "éé", " 語語" },
	},
}) do
	for _, last in ipairs({ false, true }) do
		T["put reports byte columns for a " .. (last and "last " or "") .. "blockwise $ selection with " .. name] = function()
			local expected = vim.list_extend({ "@source.txt:" .. case.span }, case.contents)
			table.insert(expected, "")
			assert.same(expected, put_selection(case.source, case.cursor, case.keys, last))
		end
	end
end

T["put sends a blockwise $ selection anchored past a linebreak wrap"] = function()
	child.lua([[
		vim.o.columns = 20
		vim.api.nvim_create_autocmd("BufEnter", {
			pattern = "*source.txt",
			callback = function() vim.wo.linebreak = true end,
		})
	]])

	assert.same(
		{ "@source.txt:L1C:28-L2C:35", "end", "cccccccc", "" },
		put_selection({ "aaaaaaaaaaaaaaa bbbbbbbbbb end", string.rep("c", 35) }, { 1, 27 }, "<C-v>j$")
	)
	assert.same(true, child.lua_get([[vim.wo[vim.fn.bufwinid("source.txt")].linebreak]]))
end

for name, case in pairs({
	charwise = { "v2j", "L1C:3-L3C:3", { "cdefgh", "abcdefghijklmnop", "abc" } },
	linewise = { "Vj", "L1-L2", { "abcdefgh", "abcdefghijklmnop" } },
	blockwise = { "<C-v>2j2l", "L1C:3-L3C:5", { "cde", "cde", "cde" } },
	["blockwise that left $"] = { "<C-v>2j$h", "L1C:3-L3C:5", { "cde", "cde", "cde" } },
}) do
	T["put keeps the contents and span of a " .. name .. " selection"] = function()
		local expected = vim.list_extend({ "@source.txt:" .. case[2] }, case[3])
		table.insert(expected, "")
		assert.same(expected, put_selection(blockwise_dollar_lines, { 1, 2 }, case[1]))
	end
end

---Open `source.txt` with its cursor on line 2, column 3, and a running agent term, then an input term scoped to
---another directory of the same checkout, focused in normal mode.
local function open_input_after_agent()
	child.lua([[
		local output = vim.fn.system({ "git", "init", root })
		assert(vim.v.shell_error == 0, output)
		vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first", "second" })
		vim.bo.modified = false
		source_window = vim.api.nvim_get_current_win()
	]])
	child.type_keys("jllviw<Esc>02l")
	child.lua([[
		config = require("neoplane.config")
		config.middlewares = {}
		config.commands = { helper = { cmd = "cat", tag = "agent" }, repl = { cmd = "cat" } }
		terms.start({ key = "helper" })
	]])
	eventually([[vim.api.nvim_get_mode().mode == "t"]])
	child.type_keys("<C-\\><C-n>")
	child.lua([[
		agent_buffer = host.current().bufnr
		vim.api.nvim_set_current_win(source_window)
		item = open_input({ cwd = other })
		input_buffer = host.current().bufnr
	]])
	wait_insert()
	child.type_keys("ab", "<Esc>")
	eventually([[vim.api.nvim_get_mode().mode == "n"]])
end

T["put from an input term sends the last file position to it"] = MiniTest.new_set({
	parametrize = {
		{ { tag = "agent" }, "{position}", { "a@work/source.txt:L2C:3 b" } },
		{ { tag = "agent" }, "{selection_contents}", { "asecond", "b" } },
		{ {}, "{position}", { "a@work/source.txt:L2C:3 b" } },
	},
})

T["put from an input term sends the last file position to it"]["for"] = function(query, text, expected)
	open_input_after_agent()
	child.lua("terms.put(...)", { query, text })
	assert.same(expected, child.lua_get("lines(input_buffer)"))
	assert.same(true, child.lua_get("vim.api.nvim_get_current_buf() == input_buffer"))
end

T["a put addressed elsewhere leaves the focused input term alone"] = MiniTest.new_set({
	parametrize = {
		{ [[{ key = "repl" }, "{path}"]] },
		{ [[{ tag = "agent", key = "helper" }, "{path}"]] },
		{ [[{ tag = "agent", cwd = dir }, "{path}"]] },
		{ [[{ tag = "agent", prompt = "Select" }, "{path}"]] },
		{ [[{}, "{path}", { new = true }]] },
	},
})

T["a put addressed elsewhere leaves the focused input term alone"]["with"] = function(arguments)
	open_input_after_agent()
	child.lua("vim.ui.select = function(choices, _, callback) callback(choices[1]) end")
	child.lua("terms.put(" .. arguments .. ")")
	eventually([[host.current() ~= nil and vim.bo[host.current().bufnr].buftype == "terminal"]])
	eventually([[table.concat(lines(host.current().bufnr), "\n"):find("source.txt", 1, true) ~= nil]])
	assert.same({ "ab" }, child.lua_get("lines(input_buffer)"))
end

T["a count typed in an input term addresses the put to that term"] = function()
	open_input_after_agent()
	child.lua([[vim.keymap.set("n", "Z", function() terms.put({ tag = "agent" }, "{path}") end)]])
	child.type_keys("2Z")
	eventually([[table.concat(lines(agent_buffer), "\n"):find("source.txt", 1, true) ~= nil]])
	assert.same({ "ab" }, child.lua_get("lines(input_buffer)"))
end

T["a prompt started from an input term is sent to it when the picker returns to the file"] =
	MiniTest.new_set({ parametrize = { { "text" }, { "sender" } } })

T["a prompt started from an input term is sent to it when the picker returns to the file"]["with"] = function(kind)
	open_input_after_agent()
	child.lua(
		[[
		local kind = ...
		config.prompts = { Explain = kind == "text" and "Explain {position}" or require("neoplane.helpers.prompt").sender() }
		vim.ui.select = function(choices, _, callback)
			vim.api.nvim_set_current_win(source_window)
			vim.schedule(function() callback(choices[1]) end)
		end
		vim.ui.input = function(_, callback) callback("{position}") end
		require("neoplane.prompts").prompt()
	]],
		{ kind }
	)
	eventually([[lines(input_buffer)[1]:find("Explain @work/source.txt:L2C:3", 1, true) ~= nil]])
end

T["a prompt run directly from an input term is sent to it when the input returns to the file"] = function()
	open_input_after_agent()
	child.lua([[
		vim.ui.input = function(_, callback)
			vim.api.nvim_set_current_win(source_window)
			callback("{position}")
		end
		require("neoplane.prompts").run(require("neoplane.helpers.prompt").sender(), "Explain")
	]])
	eventually([[lines(input_buffer)[1]:find("Explain @work/source.txt:L2C:3", 1, true) ~= nil]])
end

T["a count typed before a prompt addresses it"] = MiniTest.new_set({ parametrize = { { false }, { true } } })

T["a count typed before a prompt addresses it"]["with a new agent"] = function(new_agent)
	open_input_after_agent()
	child.lua(
		[[
		local new_agent = ...
		config.prompts = { Explain = "Explain" }
		vim.ui.select = function(choices, _, callback) callback(choices[1]) end
		terms.put = function(query, _, options) sent = { query.instance_count, options.new } end
		vim.keymap.set("n", "Z", function() require("neoplane.prompts").prompt(new_agent) end)
	]],
		{ new_agent }
	)
	child.type_keys("7Z")
	eventually("sent ~= nil")
	assert.same({ 7, new_agent }, child.lua_get("sent"))
end

T["a count typed before running a sender with a new agent addresses it"] = function()
	open_input_after_agent()
	child.lua([[
		vim.ui.input = function(_, callback) callback("text") end
		terms.put = function(query, _, options) sent = { query.instance_count, options.new } end
		vim.keymap.set("n", "Z", function()
			require("neoplane.prompts").run(require("neoplane.helpers.prompt").sender(), "Explain", true)
		end)
	]])
	child.type_keys("7Z")
	eventually("sent ~= nil")
	assert.same({ 7, true }, child.lua_get("sent"))
end

T["put from a file still sends to the agent while an input term and a terminal named input are open"] = function()
	open_input_after_agent()
	child.lua([[
		config.commands.input = { cmd = "cat" }
		terms.start({ key = "input" })
	]])
	eventually([[vim.api.nvim_get_mode().mode == "t"]])
	child.type_keys("<C-\\><C-n>")
	child.lua([[
		vim.api.nvim_set_current_win(source_window)
		terms.put({ tag = "agent" }, "{position}")
	]])
	eventually([[table.concat(lines(agent_buffer), "\n"):find("@work/source.txt:L2C:3", 1, true) ~= nil]])
	assert.same({ "ab" }, child.lua_get("lines(input_buffer)"))
end

T["a put to an input term does nothing while its submission is pending"] = function()
	open_input_after_agent()
	child.lua([[
		pending = open_input({ deferred_submit = true, on_submit = function() submitted_once = true end })
		pending_buffer = host.current().bufnr
		vim.api.nvim_win_set_buf(source_window, pending_buffer)
		vim.api.nvim_set_current_win(source_window)
	]])
	child.type_keys("<C-CR>")
	eventually("submitted_once == true")
	child.lua([[
		terms.put({ tag = "agent" }, "{position}")
		next_tick()
		result = {
			current = vim.api.nvim_get_current_buf() == pending_buffer,
			draft = lines(pending_buffer),
			hidden = not shown_input(),
			agent = table.concat(lines(agent_buffer)),
		}
	]])
	assert.same({ current = true, draft = { "" }, hidden = true, agent = "" }, child.lua_get("result"))
end

T["a put from a second window on an input term inserts at the cursor of that window"] =
	MiniTest.new_set({ parametrize = { { "float" }, { "split" } } })

T["a put from a second window on an input term inserts at the cursor of that window"]["with layout"] = function(layout)
	open_input_after_agent()
	child.lua(
		[[
		host.set_layout(...)
		vim.api.nvim_win_set_buf(source_window, input_buffer)
		vim.api.nvim_set_current_win(source_window)
		vim.api.nvim_win_set_cursor(source_window, { 1, 0 })
		terms.put({ tag = "agent" }, "XY")
	]],
		{ layout }
	)
	wait_insert()
	child.type_keys("z")
	eventually([[lines(input_buffer)[1] ~= "XYab"]])
	assert.same({ "XYzab" }, child.lua_get("lines(input_buffer)"))
end

T["typing after puts from Visual or Select mode continues after the inserted text"] = MiniTest.new_set({
	parametrize = {
		{ "0v", "XYxab" },
		{ "0V", "XYxab" },
		{ "0<C-v>", "XYxab" },
		{ "0gh", "XYxab" },
		{ "0gH", "XYxab" },
		{ "0g<C-h>", "XYxab" },
		{ "0i<C-o>v", "XYxab" },
		{ "0i<C-o>V", "XYxab" },
		{ "0i<C-o><C-v>", "XYxab" },
		{ "0i<C-o>gh", "XYxab" },
		{ "A<C-o>v", "aXYxb" },
		{ "0v", "XYXYxab", "terms.put(...)" },
		{ "0v$", "abXYx" },
		{ "0i<C-o>v", "XYXYxab", "terms.put(...)" },
		{ "0v", "XYXYxab", "vim.schedule_wrap(terms.put)(...)" },
	},
})

T["typing after puts from Visual or Select mode continues after the inserted text"]["with"] = function(
	keys,
	expected,
	second_put
)
	open_input_after_agent()
	child.lua(([[
		local function put(...)
			terms.put(...)
			%s
		end
		vim.keymap.set("v", "Z", function() put({ tag = "agent" }, "XY") end)
	]]):format(second_put or ""))
	child.type_keys(keys, "Z")
	wait_insert()
	child.type_keys("x")
	eventually(([[lines(input_buffer)[1] == %q]]):format(expected))
	assert.same("i", child.lua_get("vim.api.nvim_get_mode().mode"))
end

T["submitting right after a put from Visual mode leaves the file in Normal mode"] = function()
	open_input_after_agent()
	child.lua([[
		vim.keymap.set("v", "Z", function()
			terms.put({ tag = "agent" }, "XY")
			vim.cmd.write()
		end)
	]])
	child.type_keys("0v", "Z")
	eventually("#submitted > 0")
	child.lua("next_tick()")
	assert.same({ "XYab" }, child.lua_get("submitted"))
	assert.same("n", child.lua_get("vim.api.nvim_get_mode().mode"))
end

T["typing after a put continues after the inserted text"] = MiniTest.new_set({
	parametrize = { { "hidden" }, { "shown in normal mode" } },
})

T["typing after a put continues after the inserted text"]["when the input term is"] = function(state)
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("<Esc>")
	eventually([[vim.api.nvim_get_mode().mode == "n"]])
	if state == "hidden" then
		child.type_keys("q")
		eventually([[not shown_input()]])
	end
	child.lua([[terms.put({ instance_count = item.instance_count }, "XY")]])
	wait_insert()
	child.type_keys("z")
	eventually([[lines(host.current().bufnr)[1] == "XYz"]])
end

T[":edit! keeps the input term alive"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("draft", "<Esc>", ":edit!<CR>")
	child.lua([[
		next_tick()
		next_tick()
		result = { shown = shown_input(), listed = listed(item) }
		terms.focus({ instance_count = item.instance_count })
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "again" })
	]])
	child.type_keys("<C-CR>")
	eventually([[#submitted > 0]])
	assert.same({ shown = true, listed = true }, child.lua_get("result"))
	assert.same({ "again" }, child.lua_get("submitted"))
end

T["submit hands the draft to the caller once and ends the input term"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("first", "<CR>", "second", "<C-CR>")
	eventually([[#submitted > 0]])
	child.lua([[
		item.term:kill()
		next_tick()
		result = {
			submitted = submitted,
			shown = shown_input(),
			listed = listed(item),
			mode = vim.api.nvim_get_mode().mode,
			input_buffers = input_buffers(),
			reused = open_input().instance_count,
		}
	]])
	assert.same({
		submitted = { "first\nsecond" },
		shown = false,
		listed = false,
		mode = "n",
		input_buffers = 0,
		reused = 2,
	}, child.lua_get("result"))
end

T["deferred submission hides the input and ignores completion after cancellation"] = function()
	child.lua([[
		item = open_input({ deferred_submit = true, on_submit = function(contents, callback)
			table.insert(submitted, contents)
			finish = callback
		end })
	]])
	wait_insert()
	child.lua([[buf = host.current().bufnr]])
	child.type_keys("draft", "<C-CR>")
	eventually([[finish ~= nil]])
	child.lua([[
		assert(not vim.bo[buf].modifiable)
		assert(not shown_input())
		local function row_starts_with(icon)
			return vim.iter(panel_lines()):any(function(line)
				return vim.startswith(line, icon .. "input:" .. item.instance_count)
			end)
		end
		assert(row_starts_with("◌ ") and not terms.has_working())
		item.term:toggle()
		assert(shown_input() and vim.wo.winbar:find(" " .. item.instance_count .. " ◌", 1, true) == 1)
		terms.restart({ instance_count = item.instance_count })
		finish(false)
		assert(shown_input() and vim.wo.winbar:find(" " .. item.instance_count .. " Task", 1, true) == 1)
		item.term:toggle()
		item.term:toggle()
		assert(shown_input() and vim.wo.winbar:find(" " .. item.instance_count .. " Task", 1, true) == 1)
		assert(row_starts_with("○ "))
		assert(vim.bo[buf].modifiable and vim.deep_equal(lines(buf), { "draft" }))
		item.term:focus()
		finish = nil
		vim.api.nvim_buf_call(buf, function() vim.cmd.write() end)
		wait_for(function() return finish ~= nil end)
		assert(not shown_input())
		item.term:kill()
		finish(false)
		finish(true)
		assert(not vim.api.nvim_buf_is_valid(buf))
		assert(vim.deep_equal(submitted, { "draft", "draft" }))
	]])
end

local function run_then_wait_while_detaching(action)
	child.lua(
		[[
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, { on_detach = function() vim.wait(50) end })
		local action = assert(loadstring(...))
		action()
		vim.api.nvim_buf_delete(detaching, { force = true })
	]],
		{ action }
	)
end

local function assert_ended()
	eventually("input_buffers() == 0 and not shown_input()")
	assert.same("", child.lua_get("vim.v.errmsg"))
end

T["opens in insert mode after a callback waited while a buffer detached"] = function()
	run_then_wait_while_detaching("item = open_input()")
	wait_insert()
	assert.same("", child.lua_get("vim.v.errmsg"))
end

T["submits after a callback waited while a buffer detached"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("draft", "<Esc>")
	run_then_wait_while_detaching("vim.cmd.write()")
	assert_ended()
	assert.same({ "draft" }, child.lua_get("submitted"))
end

T["a deferred submission that succeeds while a buffer detaches ends the input afterwards"] = function()
	child.lua([[
		item = open_input({ deferred_submit = true, on_submit = function(_, callback) finish = callback end })
	]])
	wait_insert()
	child.type_keys("draft", "<C-CR>")
	eventually("finish ~= nil")
	run_then_wait_while_detaching("vim.schedule(function() finish(true) end)")
	assert_ended()
end

T["unloading it wipes it after a callback waited while a buffer detached"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	run_then_wait_while_detaching([[vim.cmd("bunload! " .. host.current().bufnr)]])
	assert_ended()
end

T["submits with :w"] = function()
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("text", "<Esc>", ":w<CR>")
	eventually([[#submitted > 0]])
	assert.same({ "text" }, child.lua_get("submitted"))
end

T["two concurrent input terms each submit to their own caller"] = function()
	child.lua([[
		local got = {}
		first = open_input({ prompt = "First", on_submit = function(contents) got.first = contents end })
		second = open_input({ prompt = "Second", on_submit = function(contents) got.second = contents end })
		assert(vim.wo.winbar:find(" " .. second.instance_count .. " Second", 1, true) == 1)
		terms.focus({ instance_count = first.instance_count })
		assert(vim.wo.winbar:find(" " .. first.instance_count .. " First", 1, true) == 1)
		vim.api.nvim_buf_set_lines(host.current().bufnr, 0, -1, false, { "one" })
		terms.focus({ instance_count = second.instance_count })
		assert(vim.wo.winbar:find(" " .. second.instance_count .. " Second", 1, true) == 1)
		vim.api.nvim_buf_set_lines(host.current().bufnr, 0, -1, false, { "two" })
		vim.cmd.write()
		wait_for(function() return got.second ~= nil end)
		terms.focus({ instance_count = first.instance_count })
		vim.cmd.write()
		wait_for(function() return got.first ~= nil end)
		result = { got = got, counts = { first.instance_count, second.instance_count } }
	]])
	assert.same({ got = { first = "one", second = "two" }, counts = { 2, 3 } }, child.lua_get("result"))
end

local cancel_paths = {
	["the buffer-local cancel key in normal mode"] = function()
		child.type_keys("<Esc>")
		eventually([[vim.api.nvim_get_mode().mode == "n"]])
		child.type_keys("<C-c>")
	end,
	["the buffer-local cancel key in insert mode"] = function()
		child.type_keys("<C-c>")
	end,
	["the term_panel kill key"] = function()
		child.type_keys("<Esc>")
		eventually([[vim.api.nvim_get_mode().mode == "n"]])
		child.lua([[
			terms.toggle_panel({ cwd = any })
			for index, line in ipairs(lines(0)) do
				if line:find("input:", 1, true) then
					vim.api.nvim_win_set_cursor(0, { index, 0 })
				end
			end
		]])
		child.type_keys("x")
		child.lua([[terms.toggle_panel({ cwd = any })]])
	end,
	["wiping its buffer"] = function()
		child.lua([[vim.cmd.bwipeout({ bang = true, args = { tostring(host.current().bufnr) } })]])
	end,
	["deleting its buffer"] = function()
		child.lua([[vim.cmd.bdelete({ bang = true, args = { tostring(host.current().bufnr) } })]])
	end,
	["kill_in_dir"] = function()
		child.lua([[terms.kill_in_dir(root)]])
	end,
}

T["cancel"] =
	MiniTest.new_set({ parametrize = vim.tbl_map(function(name)
		return { name }
	end, vim.tbl_keys(cancel_paths)) })

T["cancel"]["ends the input term without calling back via"] = function(name)
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("draft")
	eventually([[vim.api.nvim_get_current_line() == "draft"]])
	cancel_paths[name]()
	eventually([[input_buffers() == 0]])
	child.lua([[
		next_tick()
		next_tick()
		result = {
			submitted = submitted,
			listed = listed(item),
			reused = open_input().instance_count,
		}
	]])
	assert.same({ submitted = {}, listed = false, reused = 2 }, child.lua_get("result"))
end

T["cancelling it from another window leaves insert mode there alone"] = MiniTest.new_set({
	parametrize = { { "hidden" }, { "shown in an unfocused split" } },
})

T["cancelling it from another window leaves insert mode there alone"]["when it is"] = function(state)
	if state ~= "hidden" then
		child.lua([[require("neoplane").set_layout("split")]])
	end
	child.lua([[item = open_input()]])
	wait_insert()
	child.type_keys("<Esc>")
	if state == "hidden" then
		child.type_keys("q")
		eventually([[not shown_input()]])
	else
		child.type_keys("<C-w>p")
		eventually([[shown_input() and vim.api.nvim_get_current_win() ~= host.current().window]])
	end
	child.lua([[
		vim.cmd.enew()
		vim.keymap.set("i", "<C-k>", function() terms.kill_in_dir(dir) end, { buffer = 0 })
	]])
	child.type_keys("iab", "<C-k>")
	eventually([[input_buffers() == 0]])
	child.lua([[
		next_tick()
		next_tick()
	]])
	child.type_keys("cd")
	eventually([[vim.api.nvim_get_current_line() == "abcd"]])
	assert.same("i", child.lua_get([[vim.api.nvim_get_mode().mode]]))
end

T["cancelling it from a second window on its buffer exits insert mode"] = MiniTest.new_set({
	parametrize = { { "shown" }, { "hidden" }, { "taken by another term" } },
})

T["cancelling it from a second window on its buffer exits insert mode"]["when the host is"] = function(state)
	child.lua([[
		require("neoplane").set_layout("split")
		item = open_input()
	]])
	wait_insert()
	child.type_keys("<Esc>", ":split<CR>")
	eventually([[#vim.fn.win_findbuf(host.current().bufnr) == 2]])
	if state == "hidden" then
		child.type_keys("q")
		eventually([[not shown_input()]])
	elseif state == "taken by another term" then
		child.lua([[
			local second = vim.api.nvim_get_current_win()
			local real = open_real_term()
			real:focus()
			next_tick()
			vim.cmd.stopinsert()
			vim.api.nvim_set_current_win(second)
		]])
		eventually([[host.current() ~= nil and not shown_input() and vim.api.nvim_get_mode().mode == "n"]])
	end
	child.type_keys("ix", "<C-c>")
	eventually([[input_buffers() == 0]])
	child.lua([[next_tick()]])
	assert.same("n", child.lua_get([[vim.api.nvim_get_mode().mode]]))
end

T["deleting its buffer from the last window releases the host"] = function()
	child.lua([[
		require("neoplane").set_layout("split")
		item = open_input()
		vim.cmd.only()
		vim.cmd.bdelete({ bang = true, args = { tostring(host.current().bufnr) } })
	]])
	eventually([[input_buffers() == 0]])
	child.lua([[
		next_tick()
		result = { released = host.current() == nil }
		vim.cmd.edit(vim.fs.joinpath(dir, "file.txt"))
		local file_buf = vim.api.nvim_get_current_buf()
		local real = open_real_term()
		real:toggle()
		result.real_shown = host.current() == real.terminal
		result.file_kept = vim.api.nvim_buf_is_valid(file_buf) and #vim.fn.win_findbuf(file_buf) == 1
		result.set_layout = pcall(require("neoplane").set_layout, "float")
	]])
	assert.same({ released = true, real_shown = true, file_kept = true, set_layout = true }, child.lua_get("result"))
end

T["wiping a real term from the last window releases the host"] = MiniTest.new_set({
	parametrize = { { "bdelete" }, { "bwipeout" } },
})

T["wiping a real term from the last window releases the host"]["after deletion"] = function(command)
	child.lua(string.format(
		[[
		require("neoplane").set_layout("split")
		local real = open_real_term()
		real:toggle()
		vim.cmd.only()
		vim.cmd.%s({ bang = true, args = { tostring(real.terminal.bufnr) } })
		next_tick()
		result = { released = host.current() == nil, closed = not real.terminal:is_open() }
		vim.cmd.edit(vim.fs.joinpath(dir, "file.txt"))
		local file_buf = vim.api.nvim_get_current_buf()
		real:toggle()
		result.real_shown = host.current() == real.terminal
		result.file_kept = vim.api.nvim_buf_is_valid(file_buf) and #vim.fn.win_findbuf(file_buf) == 1
		result.set_layout = pcall(require("neoplane").set_layout, "float")
	]],
		command
	))
	assert.same(
		{ released = true, closed = true, real_shown = true, file_kept = true, set_layout = true },
		child.lua_get("result")
	)
end

T["queries scoped by tag or another key skip it"] = function()
	child.lua([[
		local picked = {}
		local agent = terms.fork({ name = "agentx", tag = "agent", cwd = dir })
		agent.term.focus = function() table.insert(picked, "agent") end
		item = open_input()
		host.hide()
		terms.focus({ tag = "agent" })
		terms.focus({ key = "agentx" })
		result = {
			picked = picked,
			input_shown = shown_input(),
			agent_panel = listed(item, { cwd = any, tag = "agent" }),
		}
		terms.focus({})
		result.latest_shown = shown_input()
	]])
	assert.same({
		picked = { "agent", "agent" },
		input_shown = false,
		agent_panel = false,
		latest_shown = true,
	}, child.lua_get("result"))
end

T["job-only operations are no-ops and never reach the job API"] = function()
	child.lua([[
		local function forbidden() error("job API reached") end
		vim.api.nvim_chan_send = forbidden
		vim.fn.jobwait = forbidden
		vim.fn.jobstart = forbidden
		vim.fn.termopen = forbidden
		item = open_input()
		local read
		terms.read(item.instance_count, { len = 10 }, function(output) read = output end)
		terms.put({ instance_count = item.instance_count }, "x")
		terms.restart({ instance_count = item.instance_count })
		vim.api.nvim_exec_autocmds("FocusGained", {})
		item.term:kill()
		next_tick()
		result = {
			read = read,
			status = item.status,
			working = terms.has_working(),
			url = item.term.url,
		}
	]])
	assert.same({ read = {}, status = "idle", working = false }, child.lua_get("result"))
end

T["actions update the input prompt"] = function()
	child.lua([[
		item = open_input({ actions = { ["<C-s>"] = function(set_prompt) set_prompt("Changed 100%") end } })
		wait_for(function() return shown_input() end)
	]])
	child.type_keys("<C-s>")
	assert.same("Changed 100%", child.lua_get("item.display_name"))
	assert.same(" 2 Changed 100%%  ·  <C-CR> submit · <C-c> cancel · q hide", child.lua_get("vim.wo.winbar"))
	assert.same(
		" 2 Changed 100%  ·  <C-CR> submit · <C-c> cancel · q hide",
		child.lua_get([[vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true }).str]])
	)
end

---Open an input term without a cwd from the artifact file of `project`, in the window cwd `other`.
local function input_from_artifact(setup)
	child.lua(
		[[
		local setup = ...
		vim.env.HOME = root .. "/home"
		vim.fn.mkdir(vim.env.HOME, "p")
		vim.env.GIT_AUTHOR_NAME, vim.env.GIT_AUTHOR_EMAIL = "test", "test@example.com"
		vim.env.GIT_COMMITTER_NAME, vim.env.GIT_COMMITTER_EMAIL = "test", "test@example.com"
		function git(...)
			local output = vim.fn.system({ "git", ... })
			assert(vim.v.shell_error == 0, output)
		end
		project = root .. "/projects/project"
		artifact = root .. "/artifacts/project/misc/feature/task.md"
		vim.fn.mkdir(vim.fs.dirname(artifact), "p")
		vim.fn.writefile({ "body" }, artifact)
		load(setup)()
		vim.cmd.edit(artifact)
		vim.cmd.lcd(other)
		item = terms.input({ prompt = "Task", on_submit = function() end })
		result = { cwd = item.cwd, project = project, host_cwd = vim.fn.getcwd() }
	]],
		{ setup }
	)
	return child.lua_get("result")
end

T["an input without a cwd takes the window cwd of the buffer it is opened from"] = function()
	child.lua([[
		vim.cmd.edit(vim.fs.joinpath(dir, "file.lua"))
		vim.cmd.lcd(other)
		item = terms.input({ prompt = "Task", on_submit = function() end })
	]])

	assert.same(child.lua_get("other"), child.lua_get("item.cwd"))
end

T["an input opened from an artifact takes its linked checkout"] = function()
	local result = input_from_artifact([[
		git("init", "-b", "main", project .. "/main")
		git("-C", project .. "/main", "commit", "--allow-empty", "-m", "init")
		git("-C", project .. "/main", "worktree", "add", "-b", "feature", project .. "/feature")
		git("-C", project .. "/feature", "config", "--add", "branch.feature.neoterm-artifact-source", artifact)
	]])

	assert.same(result.project .. "/feature", result.cwd)
	assert.same(child.lua_get("other"), result.host_cwd)
end

T["an input opened from an artifact takes its direct repository"] = function()
	local result = input_from_artifact([[git("init", "-b", "main", project)]])

	assert.same(result.project, result.cwd)
end

for name, setup in pairs({
	["an empty project directory"] = [[vim.fn.mkdir(project, "p")]],
	["a bare worktree container"] = [[git("init", "--bare", "-b", "main", project .. "/.git")]],
	["a default branch directory that is not a checkout"] = [[vim.fn.mkdir(project .. "/main", "p")]],
}) do
	T["an input opened from an artifact with " .. name .. " takes the window cwd"] = function()
		local result = input_from_artifact(setup)

		assert.same(child.lua_get("other"), result.cwd)
	end
end

T["an explicit cwd wins over the checkout of the artifact an input is opened from"] = function()
	child.lua([[
		local artifact = root .. "/artifacts/project/misc/feature/task.md"
		vim.fn.mkdir(vim.fs.dirname(artifact), "p")
		vim.fn.writefile({ "body" }, artifact)
		vim.fn.system({ "git", "init", "-b", "main", root .. "/projects/project/main" })
		vim.cmd.edit(artifact)
		item = terms.input({ prompt = "Task", cwd = dir, on_submit = function() end })
	]])

	assert.same(child.lua_get("dir"), child.lua_get("item.cwd"))
end

---Configure a command named `input`, the default command `other`, and `Z` to call `toggle_or_default`.
---@param input_cmd? string lua expression for the `cmd` of the `input` command
local function configure_input_command(input_cmd)
	child.lua(string.format(
		[[
		local config = require("neoplane.config")
		config.commands = { input = { cmd = %s }, other = { cmd = "cat" } }
		config.default_command = "other"
		config.middlewares = {}
		vim.keymap.set("n", "Z", terms.toggle_or_default)
		function shown_buf()
			local current = host.current()
			return current and current.bufnr
		end
		function start_shown(query)
			local previous = shown_buf()
			terms.focus(query)
			wait_for(function() return shown_buf() ~= nil and shown_buf() ~= previous end)
			vim.cmd.stopinsert()
			return shown_buf()
		end
		function press(keys)
			vim.api.nvim_feedkeys(keys, "x", false)
			next_tick()
			return shown_buf() or false
		end
	]],
		input_cmd or '"cat"'
	))
end

local input_command_states = {
	preparing = "function() end",
	running = '"cat"',
	ended = '{ "sh", "-c", "exit 1" }',
}

for state, input_cmd in pairs(input_command_states) do
	for _, shown in ipairs({ true, false }) do
		for label, count in pairs({ ["no count"] = "", ["a typed count"] = "2" }) do
			local name = "toggle or default toggles a %s command named input, %s, with %s"
			T[name:format(state, shown and "shown" or "hidden", label)] = function()
				configure_input_command(input_cmd)
				child.lua(
					[[
					local state, shown, count = ...
					buf = start_shown({ key = "input" })
					if state == "ended" then
						wait_for(function() return vim.bo[buf].buftype == "terminal" and vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] ~= -1 end)
					end
					if count ~= "" then
						terms.prepare({ key = "other" })
					end
					if not shown then
						host.hide()
					end
					next_tick()
					result = { press(count .. "Z"), press(count .. "Z") }
				]],
					{ state, shown, count }
				)
				local buf = child.lua_get("buf")
				assert.same(shown and { false, buf } or { buf, false }, child.lua_get("result"))
			end
		end
	end
end

T["toggle or default hides an open input, though a command named input was used later"] = function()
	configure_input_command()
	child.lua([[
		open_input()
		terms.prepare({ key = "input", instance_count = 3 })
		next_tick()
		assert(shown_input())
		terms.toggle_or_default()
		result = shown_buf() == nil
	]])
	assert.same(true, child.lua_get("result"))
end

local plain_locations = {
	"source.txt|source.txt:2|source.txt:2:1|source.txt:1-2",
	"source.txt|source.txt:2|source.txt:2:1|source.txt:1:1-2:1",
}
local agent_locations = {
	"@source.txt |@source.txt:L2 |@source.txt:L2C:1 |@source.txt:L1-L2",
	"@source.txt |@source.txt:L2 |@source.txt:L2C:1 |@source.txt:L1C:1-L2C:1",
}

for label, case in pairs({
	plainly = { nil, plain_locations },
	["tagged agent in the agent format"] = { "agent", agent_locations },
}) do
	local tag, sent = case[1], case[2]
	T["puts locations to a command named input " .. label .. " and to an input term in the agent format"] = function()
		configure_input_command([[{ "sh", "-c", 'stty raw -echo; : > "$0.ready"; exec cat > "$0"', root .. "/out" }]])
		child.lua(
			[[
			require("neoplane.config").commands.input.tag = ...
			vim.fn.system({ "git", "init", dir })
			vim.cmd.edit(vim.fs.joinpath(dir, "source.txt"))
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first", "second", "third" })
			local source = vim.api.nvim_get_current_win()
			terms.prepare({ key = "input" })
			wait_for(function() return vim.uv.fs_stat(root .. "/out.ready") ~= nil end)
			local target
			vim.keymap.set({ "n", "x" }, "P", function()
				terms.put(target, "{path}|{line}|{position}|{selection_span}")
				done = true
			end)
			function put_from_source(query, keys)
				target, done = query, false
				vim.api.nvim_set_current_win(source)
				vim.api.nvim_win_set_cursor(source, { 1, 0 })
				vim.api.nvim_feedkeys(vim.keycode(keys .. "P<Esc>"), "x", false)
				wait_for(function() return done end)
			end
			for _, keys in ipairs({ "Vj", "vj" }) do
				put_from_source({ key = "input" }, keys)
			end
			wait_for(function()
				command = table.concat(vim.fn.readfile(root .. "/out", "b"), "\n")
				return select(2, command:gsub("\27%[201~", "")) == 2
			end)
			local item = open_input()
			item.term:toggle()
			input_term = {}
			for _, keys in ipairs({ "Vj", "vj" }) do
				put_from_source({ instance_count = item.instance_count }, keys)
				vim.list_extend(input_term, lines(host.current().bufnr))
				vim.api.nvim_buf_set_lines(host.current().bufnr, 0, -1, false, {})
			end
			]],
			{ tag }
		)
		assert.same("\27[200~" .. table.concat(sent, "\27[201~\27[200~") .. "\27[201~", child.lua_get("command"))
		assert.same(agent_locations, child.lua_get("input_term"))
	end
end

for _, method in ipairs({ "focus", "toggle" }) do
	T[method .. " by the key input reaches the command while an input term exists"] = function()
		configure_input_command()
		child.lua(
			[[
			local method = ...
			local item = open_input()
			local input_buf = shown_buf()
			item.term:toggle()
			terms[method]({ key = "input" })
			wait_for(function() return shown_buf() ~= nil and vim.bo[shown_buf()].buftype == "terminal" end)
			result = { command = shown_buf() ~= input_buf }
			local buf = shown_buf()
			host.hide()
			open_input()
			host.hide()
			terms[method]({ key = "input" })
			result.reused = shown_buf() == buf
		]],
			{ method }
		)
		assert.same({ command = true, reused = true }, child.lua_get("result"))
	end
end

T["run or raise offers a command named input while an input term exists"] = function()
	configure_input_command()
	child.lua([[
		open_input()
		vim.ui.select = function(items)
			result = vim.tbl_filter(function(item) return item.key == "input" and not item.term end, items)
		end
		terms.run_or_raise(true)
		wait_for(function() return result ~= nil end)
	]])
	assert.same(1, child.lua_get("#result"))
end

T["a query by the input type selects only input terms"] = function()
	configure_input_command()
	child.lua([[
		local item = open_input()
		local input_buf = shown_buf()
		item.term:toggle()
		start_shown({ key = "input" })
		host.hide()
		terms.toggle({ type = "input" })
		result = { toggled = shown_buf() == input_buf }
		host.hide()
		vim.ui.select = function(items)
			result.choices = vim.tbl_map(function(choice) return choice.instance_count end, items)
		end
		terms.focus({ type = "input", cwd = any, prompt = "Select" })
		result.count = item.instance_count
	]])
	local result = child.lua_get("result")
	assert.same(true, result.toggled)
	assert.same({ result.count }, result.choices)
end

return T
