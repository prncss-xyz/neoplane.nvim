local child = MiniTest.new_child_neovim()

-- Mode changes may not take effect until the child returns to its input loop after the RPC.
local function wait_for_mode(expected, phase)
	local mode
	local reached = vim.wait(5000, function()
		mode = child.api.nvim_get_mode().mode
		return mode == expected
	end, 10)
	local context = phase and (" (" .. phase .. ")") or ""
	assert(reached, ("Timed out waiting for mode %q%s; last mode: %q"):format(expected, context, mode))
end

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart()
			child.lua([[
				local repo = vim.fn.getcwd()
				vim.o.runtimepath = table.concat({ repo, vim.fs.joinpath(repo, ".tests", "mini.test"), vim.env.VIMRUNTIME }, ",")
				vim.o.columns, vim.o.lines = 120, 40
				root = vim.fn.tempname()
				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				require("neoplane").setup({
					dirs = { projects = vim.fs.joinpath(root, "projects"), artifacts = vim.fs.joinpath(root, "artifacts") },
					rooter_patterns = { ".git" },
				})
				Terminal = require("neoplane.terms.terminal")
				Term = require("neoplane.terms.create_term")
				launch_marker = root .. ".launched"
				launch_cat = "touch " .. vim.fn.shellescape(launch_marker) .. "; exec cat"
				function wait_until_launched()
					while not vim.uv.fs_stat(launch_marker) do vim.uv.sleep(5) end
				end
				function wait_for(predicate)
					assert(vim.wait(5000, predicate, 10), "Timed out")
				end
				-- Let the shell enter its own session before a test tears down the PTY.
				function wait_for_cat_launch()
					assert(vim.wait(5000, function() return vim.uv.fs_stat(launch_marker) ~= nil end, 10), "Timed out waiting for cat to launch")
					assert(vim.fn.delete(launch_marker) == 0)
				end
				function floats()
					return vim.tbl_filter(function(win)
						return vim.api.nvim_win_get_config(win).relative ~= ""
					end, vim.api.nvim_list_wins())
				end
				function visible()
					return #vim.api.nvim_tabpage_list_wins(0) - 1
				end
				function configure(layout, side)
					require("neoplane").setup({ terminal = { layout = layout, split = { side = side } } })
				end
				function geometry(win)
					local config = vim.api.nvim_win_get_config(win)
					return {
						relative = config.relative,
						border = config.border,
						width = config.width,
						height = config.height,
						row = config.row,
						col = config.col,
					}
				end
				function has_line(bufnr, text)
					return vim.tbl_contains(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), text)
				end
				function write_marker(terminal, text)
					vim.api.nvim_chan_send(terminal.job_id, text .. "\n")
					wait_for(function() return has_line(terminal.bufnr, text) end)
				end
				function host_layout(terminal)
					return vim.api.nvim_win_get_config(terminal.window).relative == "" and "split" or "float"
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf") vim.fn.delete(launch_marker)]])
		end,
		post_once = child.stop,
	},
})

T["creates, shows, hides and exits terminals"] = function()
	child.lua([[
		require("neoplane.terms")
		local a = Term:new({ cmd = "cat" }, function() end)
		local statuses = {}
		local b = Term:new({ cmd = "read line", exit_policy = "keep_on_error" }, function(event)
			if event.type == "status" then
				table.insert(statuses, event.value)
			end
		end)
		a:focus()
		local shown = a.terminal.window ~= nil and vim.api.nvim_win_get_buf(a.terminal.window) == a.terminal.bufnr
		b:focus()
		b:toggle()
		local hidden = b.terminal.window == nil and #floats() == 0
		local bufnr = b.terminal.bufnr
		vim.api.nvim_chan_send(b.terminal.job_id, "\n")
		wait_for(function() return not vim.api.nvim_buf_is_valid(bufnr) end)
		result = {
			shown = shown,
			hidden = hidden,
			statuses = statuses,
		}
	]])

	assert.same({
		shown = true,
		hidden = true,
		statuses = { "success" },
	}, child.lua_get("result"))
end

for _, action in ipairs({ "close", "exit" }) do
	T["a hidden terminal " .. action .. " leaves insert mode alone"] = function()
		child.lua([[
			terminal = Terminal.new({ cmd = "read line", close_on_exit = function() return true end })
			terminal:spawn()
			bufnr = terminal.bufnr
			vim.cmd.startinsert()
		]])
		wait_for_mode("i")
		if action == "close" then
			child.lua([[terminal:close()]])
		else
			child.lua([[
				vim.api.nvim_chan_send(terminal.job_id, "\n")
				wait_for(function() return not vim.api.nvim_buf_is_valid(bufnr) end)
			]])
		end
		assert.same("i", child.lua_get([[vim.api.nvim_get_mode().mode]]))
	end
end

T["shutdown clears the buffer and allows reopening"] = function()
	child.lua([[
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		local bufnr = terminal.bufnr
		terminal:shutdown()
		result = {
			cleared = terminal.bufnr == nil,
			deleted = not vim.api.nvim_buf_is_valid(bufnr),
			hidden = terminal.window == nil,
			unregistered = Terminal.find(bufnr) == nil,
		}
		terminal:open()
		result.reopened = terminal.bufnr ~= bufnr and vim.api.nvim_buf_is_valid(terminal.bufnr)
	]])
	assert.same(
		{ cleared = true, deleted = true, hidden = true, unregistered = true, reopened = true },
		child.lua_get("result")
	)
end

T["opens a float sized by the default geometry, recomputed on each open"] = function()
	child.lua([[
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		result = { geometry(terminal.window) }
		terminal:close()
		vim.o.columns = 100
		terminal:open()
		table.insert(result, geometry(terminal.window))
		vim.o.columns = 90
		vim.api.nvim_exec_autocmds("VimResized", {})
		table.insert(result, geometry(terminal.window))
	]])

	local border = { "", "", "", "", "", "", "", "│" }
	assert.same({
		{ relative = "editor", border = border, width = 80, height = 38, row = 0, col = 40 },
		{ relative = "editor", border = border, width = 80, height = 38, row = 0, col = 20 },
		{ relative = "editor", border = border, width = 80, height = 38, row = 0, col = 10 },
	}, child.lua_get("result"))
end

T["swapping terminals keeps the default height when only one window has a statusline"] = function()
	child.lua([[
		vim.o.laststatus = 1
		local a = Terminal.new({ cmd = "cat" })
		local b = Terminal.new({ cmd = "cat" })
		a:open()
		result = { opened = vim.api.nvim_win_get_config(a.window).height }
		b:open()
		result.swapped = vim.api.nvim_win_get_config(b.window).height
		vim.api.nvim_exec_autocmds("VimResized", {})
		result.resized = vim.api.nvim_win_get_config(b.window).height
	]])

	assert.same({ opened = 39, swapped = 39, resized = 39 }, child.lua_get("result"))
end

T["honours geometry overrides from setup"] = function()
	child.lua([[
		require("neoplane").setup({
			terminal = {
				float = {
					border = "none",
					width = 30,
					height = function() return 10 end,
					row = 2,
					col = function(size) return size.width + size.height end,
				},
			},
		})
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		result = geometry(terminal.window)
	]])

	assert.same(
		{ relative = "editor", border = "none", width = 30, height = 10, row = 2, col = 40 },
		child.lua_get("result")
	)
end

T["sets up the buffer and window like a terminal float"] = function()
	child.lua([[
		vim.cmd.set("number relativenumber cursorline cursorcolumn spell foldcolumn=1 colorcolumn=80 statuscolumn=%l")
		local terminal = Terminal.new({})
		terminal:open()
		local bufnr, window = terminal.bufnr, terminal.window
		local argv = vim.api.nvim_get_chan_info(terminal.job_id).argv
		result = {
			filetype = vim.bo[bufnr].filetype,
			buftype = vim.bo[bufnr].buftype,
			buflisted = vim.bo[bufnr].buflisted,
			number = vim.wo[window].number,
			relativenumber = vim.wo[window].relativenumber,
			cursorline = vim.wo[window].cursorline,
			cursorcolumn = vim.wo[window].cursorcolumn,
			spell = vim.wo[window].spell,
			foldcolumn = vim.wo[window].foldcolumn,
			colorcolumn = vim.wo[window].colorcolumn,
			statuscolumn = vim.wo[window].statuscolumn,
			fillchars = vim.wo[window].fillchars,
			current = vim.api.nvim_get_current_win() == window,
			auto_scroll = terminal.auto_scroll,
			runs_shell = argv[#argv] == vim.o.shell,
			found = Terminal.find(bufnr) == terminal,
		}
	]])

	assert.same({
		filetype = "neoplane-terminal",
		buftype = "terminal",
		buflisted = false,
		number = false,
		relativenumber = false,
		cursorline = false,
		cursorcolumn = false,
		spell = false,
		foldcolumn = "0",
		colorcolumn = "",
		statuscolumn = "",
		fillchars = "eob: ",
		current = true,
		auto_scroll = true,
		runs_shell = true,
		found = true,
	}, child.lua_get("result"))
end

T["scrolls to the bottom on output only with auto_scroll"] = function()
	child.lua([[
		result = {}
		for _, auto_scroll in ipairs({ true, false }) do
			local terminal = Terminal.new({ cmd = "cat", auto_scroll = auto_scroll })
			terminal:open()
			local lines = {}
			for i = 1, 60 do
				table.insert(lines, "line " .. i)
			end
			vim.api.nvim_chan_send(terminal.job_id, table.concat(lines, "\n") .. "\n")
			wait_for(function()
				return vim.tbl_contains(vim.api.nvim_buf_get_lines(terminal.bufnr, 0, -1, false), "line 60")
			end)
			vim.cmd("normal! gg")
			vim.api.nvim_chan_send(terminal.job_id, "done\n")
			wait_for(function()
				local buffer = vim.api.nvim_buf_get_lines(terminal.bufnr, 0, -1, false)
				return #vim.tbl_filter(function(line) return line == "done" end, buffer) == 2
			end)
			vim.wait(50)
			local cursor = vim.api.nvim_win_get_cursor(terminal.window)[1]
			result[tostring(auto_scroll)] = cursor > 1
			terminal:shutdown()
		end
	]])

	assert.same({ ["true"] = true, ["false"] = false }, child.lua_get("result"))
end

local layouts = {
	{ layout = "float", side = "bottom" },
	{ layout = "split", side = "bottom" },
	{ layout = "split", side = "right" },
}

for _, case in ipairs(layouts) do
	local name = case.layout .. " " .. case.side

	T["hiding closes the host and showing again reuses the buffer and job (" .. name .. ")"] = function()
		child.lua(([[
			configure("%s", "%s")
			terminal = Terminal.new({ cmd = "cat" })
			terminal:open()
			first = { bufnr = terminal.bufnr, job_id = terminal.job_id }
			vim.cmd.wincmd("p")
			vim.cmd.startinsert()
		]]):format(case.layout, case.side))
		wait_for_mode("i")
		child.lua([[
			terminal:close()
			result = { window = terminal.window, visible = visible() }
		]])
		child.lua([[
			result.mode = vim.api.nvim_get_mode().mode
			terminal:open()
			result.same_buffer = terminal.bufnr == first.bufnr
			result.same_job = terminal.job_id == first.job_id
			result.running = vim.fn.jobwait({ terminal.job_id }, 0)[1] == -1
		]])

		assert.same({
			mode = case.layout == "float" and "i" or "n",
			visible = 0,
			same_buffer = true,
			same_job = true,
			running = true,
		}, child.lua_get("result"))
	end

	T["keeps at most one terminal visible and deletes the buffer on exit (" .. name .. ")"] = function()
		child.lua(([[
			configure("%s", "%s")
			local current = require("neoplane.terms.host").current
			local a = Term:new({ cmd = "cat" }, function() end)
			local b = Term:new({ cmd = "read line" }, function() end)
			b.terminal.close_on_exit = function() return true end
			a:focus()
			local host = a.terminal.window
			b:focus()
			result = {
				focus = {
					same_host = b.terminal.window == host,
					shows_b = vim.api.nvim_win_get_buf(host) == b.terminal.bufnr,
					a_window = a.terminal.window,
					visible = visible(),
					current_is_b = current() == b.terminal,
				},
			}
			a:focus()
			b:toggle()
			result.toggle = {
				a_window = a.terminal.window,
				shows_b = vim.api.nvim_win_get_buf(b.terminal.window) == b.terminal.bufnr,
				visible = visible(),
				current_is_b = current() == b.terminal,
			}
			b:toggle()
			result.closed = { visible = visible(), current = current() }
			a:toggle()
			result.show = {
				current_is_a = current() == a.terminal,
				visible = visible(),
			}
			b:focus()
			local bufnr = b.terminal.bufnr
			vim.api.nvim_chan_send(b.terminal.job_id, "\n")
			wait_for(function() return not vim.api.nvim_buf_is_valid(bufnr) end)
			result.exited = { visible = visible(), current = current() }
		]]):format(case.layout, case.side))

		assert.same({
			focus = { same_host = true, shows_b = true, visible = 1, current_is_b = true },
			toggle = { shows_b = true, visible = 1, current_is_b = true },
			closed = { visible = 0 },
			show = { current_is_a = true, visible = 1 },
			exited = { visible = 0 },
		}, child.lua_get("result"))
	end
end

for _, layout in ipairs({ "float", "split" }) do
	local function replaced(name, code)
		T["replacing the buffer of the " .. layout .. " host " .. name] = function()
			child.lua(([[
				configure(%q, "bottom")
				host = require("neoplane.terms.host")
				terminal = Terminal.new({ cmd = "cat" })
				terminal:open()
				window = terminal.window
				function replace_buffer()
					vim.cmd.edit(vim.fs.joinpath(root, "mine.txt"))
					mine = vim.api.nvim_get_current_buf()
				end
				function assert_released()
					assert(terminal.window == nil)
					assert(not terminal:is_open())
					assert(host.current() == nil)
				end
				function assert_file_kept()
					assert(vim.api.nvim_win_is_valid(window))
					assert(vim.api.nvim_win_get_buf(window) == mine)
				end
			]]):format(layout) .. code)
		end
	end

	replaced(
		"hides the terminal, also when autocommands do not run",
		[[
			vim.api.nvim_create_autocmd("User", { pattern = "Replace", callback = replace_buffer })
			vim.api.nvim_exec_autocmds("User", { pattern = "Replace" })
			assert_released()
			assert_file_kept()
		]]
	)

	replaced(
		"leaves the file window alone on shutdown",
		[[
			replace_buffer()
			terminal:shutdown()
			assert_file_kept()
		]]
	)

	replaced(
		"leaves the file window alone when another terminal opens and closes",
		[[
			replace_buffer()
			local other = Terminal.new({ cmd = "cat" })
			other:open()
			assert(other.window ~= window)
			assert_file_kept()
			other:close()
			assert_file_kept()
		]]
	)

	replaced(
		"leaves the file window alone at once when focus, the layout or the editor size changes",
		[[
			replace_buffer()
			local config = vim.api.nvim_win_get_config(window)
			vim.cmd.wincmd("p")
			assert(vim.api.nvim_get_current_win() ~= window)
			require("neoplane").toggle_layout()
			vim.api.nvim_exec_autocmds("VimResized", {})
			assert_file_kept()
			assert(vim.deep_equal(vim.api.nvim_win_get_config(window), config))
			assert_released()
		]]
	)

	replaced(
		"hides the terminal while another window displays its buffer",
		[[
			vim.api.nvim_win_set_buf(vim.fn.win_getid(1), terminal.bufnr)
			vim.api.nvim_set_current_win(window)
			replace_buffer()
			assert_released()
		]]
	)

	replaced(
		"shows the terminal again once its buffer returns to that window",
		[[
			replace_buffer()
			vim.cmd.buffer(terminal.bufnr)
			assert(terminal.window == window)
			assert(host.current() == terminal)
			terminal:close()
			assert(not vim.api.nvim_win_is_valid(window))
			assert_released()
		]]
	)
end

local settle_fixture = [[
	host = require("neoplane.terms.host")
	vim.fn.mkdir(root, "p")
	path = vim.fs.joinpath(root, "mine.lua")
	vim.fn.writefile({ "one", "two", "three" }, path)
	file_win = vim.api.nvim_get_current_win()
	file_buf = vim.api.nvim_get_current_buf()
	terminal = Terminal.new({ cmd = "cat" })
	function settle()
		vim.wait(50)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	end
	function open_host_in(layout, side)
		configure(layout, side)
		terminal:open()
		window = terminal.window
		settle()
	end
	function winfix(win)
		return { height = vim.wo[win].winfixheight, width = vim.wo[win].winfixwidth }
	end
	function assert_moved_to_split()
		assert(not vim.api.nvim_win_is_valid(window))
		local split = vim.fn.win_findbuf(vim.fn.bufnr(path))
		assert(#split == 1)
		assert(vim.api.nvim_win_get_config(split[1]).relative == "")
		assert(vim.deep_equal(winfix(split[1]), { height = false, width = false }))
		assert(vim.api.nvim_win_get_buf(file_win) == file_buf)
		return split[1]
	end
]]

local function replaced_float(name, code)
	T["a buffer replacing the one of the float host " .. name] = function()
		child.lua(settle_fixture .. [[open_host_in("float", "bottom")]] .. "\n" .. code)
	end
end

replaced_float(
	"moves to a split with the focus, cursor, filetype and unsaved changes",
	[[
		vim.cmd.filetype("on")
		local reads = 0
		vim.api.nvim_create_autocmd("BufRead", { callback = function() reads = reads + 1 end })
		vim.cmd("edit +3 " .. vim.fn.fnameescape(path))
		vim.api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
		vim.bo.bufhidden = "wipe"
		settle()
		assert(vim.api.nvim_get_current_win() == assert_moved_to_split())
		assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 3, 0 }))
		assert(vim.bo.filetype == "lua")
		assert(reads == 1)
		assert(vim.bo.modified)
		assert(has_line(0, "changed"))
	]]
)

for name, action in pairs({
	["a file whose autocommands set minimal values"] = [[
		vim.api.nvim_create_autocmd("FileType", {
			pattern = "lua",
			command = "setlocal spell nowrap nonumber nolist signcolumn=auto colorcolumn= winhighlight=Normal:Pmenu fillchars=eob:x",
		})
		function replace()
			vim.cmd.edit(path)
			vim.bo.filetype = "lua"
		end
	]],
	["a man page"] = [[
		vim.cmd.filetype("plugin on")
		function replace()
			vim.cmd.enew()
			vim.bo.filetype = "man"
		end
	]],
	["another terminal"] = [[
		function replace()
			vim.cmd.terminal(launch_cat)
			wait_for_cat_launch()
		end
	]],
	["a file while another window displays the terminal"] = [[
		vim.api.nvim_create_autocmd("BufReadPost", {
			command = "setlocal nonumber signcolumn=number winhighlight=Normal:Pmenu",
		})
		vim.api.nvim_win_set_buf(file_win, terminal.bufnr)
		function replace() vim.cmd.edit(path) end
	]],
}) do
	replaced_float("moves to a split with the options of an ordinary window: " .. name, action .. [[
		local function options()
			local result = {}
			for name, info in pairs(vim.api.nvim_get_all_options_info()) do
				if info.scope == "win" and name ~= "scroll" then
					result[name] = vim.wo[name]
				end
			end
			return result
		end
		terminal:close()
		vim.cmd.set("number list signcolumn=yes foldcolumn=1 colorcolumn=80 cursorline")
		vim.cmd.split()
		replace()
		local ordinary = options()
		vim.cmd.bwipeout({ bang = true })
		terminal:open()
		window = terminal.window
		replace()
		settle()
		assert(not vim.api.nvim_win_is_valid(window))
		assert(vim.api.nvim_win_get_config(0).relative == "")
		local moved = options()
		assert(vim.deep_equal(moved, ordinary), vim.inspect({ moved = moved, ordinary = ordinary }))
	]])
end

for name, leave in pairs({
	["the float closes"] = [[vim.cmd.close()]],
	["the float closes in an autocommand"] = [[
		vim.api.nvim_create_autocmd("User", { callback = function() terminal:close() end })
		vim.api.nvim_exec_autocmds("User", { pattern = "Close" })
	]],
	["the replaced float moves to a split"] = [[vim.cmd.edit(path)]],
	["the replaced float closes at once"] = [[vim.cmd("edit " .. path .. " | quit")]],
	["the terminal returns to the float and closes at once"] = [[
		vim.cmd.edit(path)
		vim.cmd.buffer(terminal.bufnr)
		terminal:close()
	]],
	["another terminal takes the float and its buffer replaces that one"] = [[
		vim.cmd.setlocal("scrolloff=3")
		Terminal.new({ cmd = "cat" }):open()
		terminal:open()
		assert(terminal.window == window)
		assert(vim.wo.scrolloff == 3 and not vim.wo.wrap and vim.wo.winhighlight:find("StatusLineTerm"))
		assert(vim.wo.statuscolumn == "" and not vim.wo.cursorline and vim.wo.fillchars == "eob: ")
		Terminal.new({ cmd = "cat" }):open()
		vim.cmd.buffer(terminal.bufnr)
		settle()
		assert(vim.api.nvim_win_get_config(0).relative == "")
		assert(vim.wo.cursorline and vim.wo.statuscolumn == "%l")
		assert(vim.wo.fillchars == "" and not vim.wo.winhighlight:find("EndOfBuffer"))
	]],
}) do
	T["the terminal does not keep the options of the float once " .. name] = function()
		child.lua(settle_fixture .. [[
			vim.cmd.set("cursorline statuscolumn=%l")
			open_host_in("float", "bottom")
		]] .. leave .. [[
			settle()
			open_host_in("split", "bottom")
			local wo = vim.wo[window]
			assert(wo.cursorline and wo.statuscolumn == "%l")
			assert(wo.fillchars == "" and not wo.winhighlight:find("EndOfBuffer"))
		]])
	end
end

replaced_float(
	"moves to a split when the terminal had returned to a split host without autocommands",
	[[
		require("neoplane").set_layout("split")
		vim.cmd.edit(path)
		settle()
		vim.cmd("noautocmd buffer " .. terminal.bufnr)
		require("neoplane").set_layout("float")
		window = terminal.window
		vim.cmd.edit(path)
		settle()
		assert_moved_to_split()
	]]
)

replaced_float(
	"without autocommands moves to a split with ordinary options once any window shows another buffer",
	[[
		terminal:close()
		vim.cmd.set("number cursorline")
		terminal:open()
		window = terminal.window
		vim.api.nvim_create_autocmd("User", { pattern = "Replace", callback = function() vim.cmd.edit(path) end })
		vim.api.nvim_exec_autocmds("User", { pattern = "Replace" })
		settle()
		assert(vim.api.nvim_win_get_config(window).relative == "editor")
		file_buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_win_set_buf(file_win, file_buf)
		settle()
		local wo = vim.wo[assert_moved_to_split()]
		assert(wo.number and wo.cursorline and wo.fillchars == "" and wo.winhighlight == "")
	]]
)

replaced_float(
	"moves to a split without the focus when the float does not have it",
	[[
		vim.api.nvim_win_set_buf(window, vim.fn.bufadd(path))
		vim.api.nvim_set_current_win(file_win)
		settle()
		assert_moved_to_split()
		assert(vim.api.nvim_get_current_win() == file_win)
	]]
)

replaced_float(
	"moves to a split of the tabpage of the float",
	[[
		local tabpage = vim.api.nvim_get_current_tabpage()
		vim.cmd.edit(path)
		vim.cmd.tabnew()
		local current = vim.api.nvim_get_current_win()
		settle()
		assert(vim.api.nvim_win_get_tabpage(assert_moved_to_split()) == tabpage)
		assert(vim.api.nvim_get_current_win() == current)
	]]
)

replaced_float(
	"moves to a split when the terminal opens again at once",
	[[
		vim.cmd.edit(path)
		terminal:open()
		settle()
		assert_moved_to_split()
		assert(vim.api.nvim_get_current_win() == terminal.window)
		assert(#floats() == 1)
	]]
)

replaced_float(
	"moves to a split when another window already displays it",
	[[
		vim.api.nvim_win_set_buf(file_win, vim.fn.bufadd(path))
		vim.cmd.edit(path)
		settle()
		assert(#floats() == 0)
		assert(#vim.fn.win_findbuf(vim.fn.bufnr(path)) == 2)
	]]
)

replaced_float(
	"stays there when the terminal returns at once",
	[[
		vim.go.number, vim.go.cursorline = true, true
		local function options_of_float()
			local wo = vim.wo[window]
			return { wo.number, wo.relativenumber, wo.cursorline, wo.list, wo.foldcolumn, wo.fillchars, wo.winbar }
		end
		local before = options_of_float()
		vim.cmd.edit(path)
		vim.cmd.buffer(terminal.bufnr)
		settle()
		assert(terminal.window == window)
		assert(visible() == 1)
		assert(vim.deep_equal(options_of_float(), before))
	]]
)

replaced_float(
	"is left alone when the float closes at once",
	[[
		vim.cmd.edit(path)
		vim.api.nvim_win_close(window, true)
		settle()
		assert(visible() == 0)
	]]
)

for _, layout in ipairs({ "float", "split" }) do
	for _, event in ipairs({ "BufLeave", "WinLeave", "WinClosed" }) do
		T["toggling the layout on " .. event .. " while the " .. layout .. " host closes leaves it closed"] = function()
			child.lua(settle_fixture .. ([[
				open_host_in(%q, "bottom")
				vim.api.nvim_create_autocmd(%q, { once = true, callback = function()
					require("neoplane").toggle_layout()
				end })
				terminal:close()
				settle()
				assert(#vim.fn.win_findbuf(terminal.bufnr) == 0)
				assert(host.current() == nil)
				assert(visible() == 0)
			]]):format(layout, event))
		end
	end

	T["the buffer changes neoplane makes in the " .. layout .. " host keep that host"] = function()
		child.lua(settle_fixture .. ([[
			open_host_in(%q, "bottom")
			local fixed = { height = %s, width = false }
			local other = Terminal.new({ cmd = "cat" })
			other:open()
			settle()
			assert(other.window == window)
			assert(vim.deep_equal(winfix(window), fixed))
			assert(visible() == 1)
			for _ = 1, 2 do
				require("neoplane").toggle_layout()
				settle()
				assert(host.current() == other)
				assert(visible() == 1)
			end
			assert(vim.deep_equal(winfix(other.window), fixed))
			other:close()
			settle()
			assert(visible() == 0)
		]]):format(layout, tostring(layout == "split")))
	end
end

for side, fixed in pairs({
	bottom = "{ height = true, width = false }",
	right = "{ height = false, width = true }",
}) do
	T["the " .. side .. " split host has a fixed size only while it displays the terminal"] = function()
		child.lua(settle_fixture .. ([[
			open_host_in("split", %q)
			assert(vim.deep_equal(winfix(window), %s))
			vim.cmd.edit(path)
			settle()
			assert(vim.deep_equal(winfix(window), { height = false, width = false }))
			vim.cmd.buffer(terminal.bufnr)
			settle()
			assert(terminal.window == window)
			assert(vim.deep_equal(winfix(window), %s))
		]]):format(side, fixed, fixed))
	end
end

T["showing the terminal of the float host again keeps its look, and refreshes its geometry and focus"] = function()
	child.lua(settle_fixture .. [[
		vim.cmd.set("cursorline list spell signcolumn=yes colorcolumn=80 statuscolumn=%l")
		open_host_in("float", "bottom")
		local function look()
			local wo = vim.wo[window]
			return { wo.cursorline, wo.list, wo.spell, wo.signcolumn, wo.colorcolumn, wo.statuscolumn, wo.fillchars }
		end
		local before = look()
		assert(vim.deep_equal(before, { false, false, false, "no", "", "", "eob: " }), vim.inspect(before))
		vim.cmd("noautocmd call win_gotoid(" .. file_win .. ")")
		vim.cmd("noautocmd set columns=100")
		terminal:open()
		assert(terminal.window == window and vim.api.nvim_get_current_win() == window)
		assert(vim.deep_equal(look(), before), vim.inspect(look()))
		assert(geometry(window).col == 20)
	]])
end

T["the float host keeps the options set on the terminal when it is resized"] = function()
	child.lua(settle_fixture .. [[
		open_host_in("float", "bottom")
		vim.cmd.setlocal("cursorcolumn signcolumn=yes")
		vim.api.nvim_exec_autocmds("VimResized", {})
		assert(vim.wo[window].cursorcolumn and vim.wo[window].signcolumn == "yes")
	]])
end

T["a buffer that replaces the terminal in the float host moves to a split after a callback waited while a buffer detached"] = function()
	child.lua([[
		configure("float")
		local term = Term:new({ cmd = "cat" }, function() end)
		term:focus()
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, { on_detach = function() vim.wait(50) end })
		vim.cmd.enew()
		vim.api.nvim_buf_delete(detaching, { force = true })
		wait_for(function() return #floats() == 0 end)
		assert(visible() == 1 and vim.v.errmsg == "", vim.v.errmsg)
	]])
end

T["a fixed size set on the former split host is kept when other buffers open"] = function()
	child.lua(settle_fixture .. [[
		open_host_in("split", "bottom")
		vim.cmd.edit(path)
		settle()
		vim.wo[window].winfixheight = true
		vim.api.nvim_set_current_win(file_win)
		vim.cmd.edit(vim.fs.joinpath(root, "other.lua"))
		settle()
		assert(vim.wo[window].winfixheight)
	]])
end

T["the split host loses its fixed size when the terminal opens again at once"] = function()
	child.lua(settle_fixture .. [[
		open_host_in("split", "bottom")
		vim.cmd.edit(path)
		terminal:open()
		settle()
		assert(vim.deep_equal(winfix(window), { height = false, width = false }))
		assert(vim.deep_equal(winfix(terminal.window), { height = true, width = false }))
	]])
end

T["split host survives being the last window of the editor"] = function()
	child.lua([[
		configure("split", "bottom")
		vim.go.number, vim.go.relativenumber, vim.go.sidescrolloff = true, true, 5
		local listed = #vim.fn.getbufinfo({ buflisted = 1 })
		local host = require("neoplane.terms.host")
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		vim.cmd.only()
		terminal:close()
		local window = vim.api.nvim_get_current_win()
		vim.go.sidescrolloff = 9
		result = {
			number = vim.wo[window].number,
			relativenumber = vim.wo[window].relativenumber,
			follows_global = vim.wo[window].sidescrolloff,
			winfixheight = vim.wo[window].winfixheight,
			extra_listed = #vim.fn.getbufinfo({ buflisted = 1 }) - listed,
			current = host.current(),
			window = terminal.window,
			valid = vim.api.nvim_win_is_valid(window),
			buftype = vim.bo[vim.api.nvim_win_get_buf(window)].buftype,
			term_buffer_kept = vim.api.nvim_buf_is_valid(terminal.bufnr),
		}
		terminal:open()
		result.reopened = host.current() == terminal
		result.windows = #vim.api.nvim_tabpage_list_wins(0)
	]])

	assert.same({
		number = true,
		relativenumber = true,
		follows_global = 9,
		winfixheight = false,
		extra_listed = 0,
		valid = true,
		buftype = "nofile",
		term_buffer_kept = true,
		reopened = true,
		windows = 2,
	}, child.lua_get("result"))
end

T["split host alone in a second tab closes that tab on hide"] = function()
	child.lua([[
		configure("split", "bottom")
		vim.cmd.tabnew()
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		vim.cmd.only()
		terminal:close()
		result = {
			tabs = #vim.api.nvim_list_tabpages(),
			current = require("neoplane.terms.host").current(),
		}
	]])

	assert.same({ tabs = 1 }, child.lua_get("result"))
end

T["split host exit with close_on_exit deletes the buffer after the editing window is gone"] = function()
	child.lua([[
		configure("split", "bottom")
		local editing = vim.api.nvim_get_current_win()
		local terminal = Terminal.new({ cmd = "read line", close_on_exit = function() return true end })
		terminal:open()
		local bufnr = terminal.bufnr
		vim.api.nvim_win_close(editing, true)
		vim.api.nvim_chan_send(terminal.job_id, "\n")
		wait_for(function() return not vim.api.nvim_buf_is_valid(bufnr) end)
		result = {
			current = require("neoplane.terms.host").current(),
			windows = #vim.api.nvim_tabpage_list_wins(0),
		}
	]])

	assert.same({ windows = 1 }, child.lua_get("result"))
end

T["defaults to the float layout with a bottom split"] = function()
	child.lua([[
		local terminal = require("neoplane.config").terminal
		result = {
			layout = terminal.layout,
			side = terminal.split.side,
			size = terminal.split.size("height"),
		}
	]])

	assert.same({ layout = "float", side = "bottom", size = 13 }, child.lua_get("result"))
end

T["opens a split on each configured side sized from config"] = function()
	child.lua([[
		result = {}
		for _, side in ipairs({ "bottom", "top", "left", "right" }) do
			require("neoplane").setup({
				terminal = {
					layout = "split",
					split = {
						side = side,
						size = function(axis) return axis == "height" and 7 or 30 end,
					},
				},
			})
			local editing = vim.api.nvim_get_current_win()
			local terminal = Terminal.new({ cmd = launch_cat })
			terminal:open()
			wait_for_cat_launch()
			local window = terminal.window
			local config = vim.api.nvim_win_get_config(window)
			local host_row, host_col = unpack(vim.api.nvim_win_get_position(window))
			local edit_row, edit_col = unpack(vim.api.nvim_win_get_position(editing))
			result[side] = {
				relative = config.relative,
				height = vim.api.nvim_win_get_height(window),
				width = vim.api.nvim_win_get_width(window),
				winfixheight = vim.wo[window].winfixheight,
				winfixwidth = vim.wo[window].winfixwidth,
				below = host_row > edit_row,
				above = host_row < edit_row,
				right = host_col > edit_col,
				left = host_col < edit_col,
			}
			terminal:shutdown()
		end
	]])

	assert.same({
		bottom = {
			relative = "",
			height = 7,
			width = 120,
			winfixheight = true,
			winfixwidth = false,
			below = true,
			above = false,
			right = false,
			left = false,
		},
		top = {
			relative = "",
			height = 7,
			width = 120,
			winfixheight = true,
			winfixwidth = false,
			below = false,
			above = true,
			right = false,
			left = false,
		},
		left = {
			relative = "",
			height = 38,
			width = 30,
			winfixheight = false,
			winfixwidth = true,
			below = false,
			above = false,
			right = false,
			left = true,
		},
		right = {
			relative = "",
			height = 38,
			width = 30,
			winfixheight = false,
			winfixwidth = true,
			below = false,
			above = false,
			right = true,
			left = false,
		},
	}, child.lua_get("result"))
end

T["moving focus to another window hides the float host but leaves the split host open"] = function()
	child.lua([[
		result = {}
		for _, layout in ipairs({ "float", "split" }) do
			configure(layout, "bottom")
			local terminal = Terminal.new({ cmd = "cat" })
			local editing = vim.api.nvim_get_current_win()
			terminal:open()
			vim.api.nvim_set_current_win(editing)
			result[layout] = {
				open = terminal:is_open(),
				shown = require("neoplane.terms.host").current() == terminal,
				current = vim.api.nvim_get_current_win() == editing,
			}
			terminal:shutdown()
		end
	]])

	assert.same({
		float = { open = false, shown = false, current = true },
		split = { open = true, shown = true, current = true },
	}, child.lua_get("result"))
end

T["without_autohide keeps the float host open and restores autohide after an error"] = function()
	child.lua([[
		local host = require("neoplane.terms.host")
		local terminal = Terminal.new({ cmd = "cat" })
		local editing = vim.api.nvim_get_current_win()
		terminal:open()
		host.without_autohide(function()
			vim.api.nvim_set_current_win(editing)
		end)
		local kept = terminal:is_open()
		vim.api.nvim_set_current_win(terminal.window)
		local ok, err = pcall(host.without_autohide, function()
			error("boom", 0)
		end)
		vim.api.nvim_set_current_win(editing)
		result = { kept = kept, ok = ok, err = err, hidden = not terminal:is_open() }
		terminal:shutdown()
	]])

	assert.same({ kept = true, ok = false, err = "boom", hidden = true }, child.lua_get("result"))
end

T["a background job start returning zero deletes its fresh buffer"] = function()
	child.lua([[
		local terminal = Terminal.new({ cmd = "cat" })
		local jobstart = vim.fn.jobstart
		local bufnr
		vim.fn.jobstart = function()
			bufnr = vim.api.nvim_get_current_buf()
			return 0
		end
		pcall(function() terminal:spawn() end)
		vim.fn.jobstart = jobstart
		result = { deleted = not vim.api.nvim_buf_is_valid(bufnr),
			cleared = terminal.bufnr == nil, unregistered = Terminal.find(bufnr) == nil }
	]])
	local result = child.lua_get("result")
	assert.same(true, result.deleted)
	assert.same(true, result.cleared)
	assert.same(true, result.unregistered)
end

T["a failed background job start preserves a reused buffer and raises the error"] = function()
	child.lua([[
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:spawn()
		local bufnr = terminal.bufnr
		local jobstart = vim.fn.jobstart
		vim.fn.jobstart = function() error("jobstart failed", 0) end
		local ok, err = pcall(function() terminal:spawn() end)
		vim.fn.jobstart = jobstart
		result = { ok = ok, error_reported = tostring(err):find("jobstart failed", 1, true) ~= nil, retained = terminal.bufnr == bufnr
			and vim.api.nvim_buf_is_valid(bufnr) and Terminal.find(bufnr) == terminal }
		terminal:shutdown()
	]])
	assert.same({ ok = false, error_reported = true, retained = true }, child.lua_get("result"))
end

T["moving focus to another float leaves the float host open"] = function()
	child.lua([[
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
			relative = "editor", width = 10, height = 1, row = 0, col = 0,
		})
		result = { open = terminal:is_open(), shown = require("neoplane.terms.host").current() == terminal }
	]])

	assert.same({ open = true, shown = true }, child.lua_get("result"))
end

T["set_layout and toggle_layout change the layout of later shows for every terminal"] = function()
	child.lua([[
		local neoplane = require("neoplane")
		local a = Term:new({ cmd = "cat" }, function() end)
		local b = Term:new({ cmd = "cat" }, function() end)
		result = {}
		neoplane.set_layout("split")
		for _, term in ipairs({ a, b }) do
			term:focus()
			table.insert(result, host_layout(term.terminal))
			term:toggle()
		end
		neoplane.toggle_layout()
		for _, term in ipairs({ a, b, Term:new({ cmd = "cat" }, function() end) }) do
			term:focus()
			table.insert(result, host_layout(term.terminal))
			term:toggle()
		end
		neoplane.toggle_layout()
		local c = Term:new({ cmd = "cat" }, function() end)
		c:focus()
		table.insert(result, host_layout(c.terminal))
	]])

	assert.same({ "split", "split", "float", "float", "float", "split" }, child.lua_get("result"))
end

T["switching while visible re-hosts the same buffer, job and scrollback in both directions"] = function()
	child.lua([[
		local neoplane = require("neoplane")
		local terminal = Term:new({ cmd = "cat" }, function() end).terminal
		terminal:open()
		local first = { bufnr = terminal.bufnr, job_id = terminal.job_id, window = terminal.window }
		write_marker(terminal, "before split")
		neoplane.set_layout("split")
		result = {
			split = {
				layout = host_layout(terminal),
				same_buffer = terminal.bufnr == first.bufnr,
				same_job = terminal.job_id == first.job_id,
				shows_buffer = vim.api.nvim_win_get_buf(terminal.window) == first.bufnr,
				old_window_closed = not vim.api.nvim_win_is_valid(first.window),
				marker = has_line(terminal.bufnr, "before split"),
			},
		}
		local split_window = terminal.window
		write_marker(terminal, "before float")
		neoplane.set_layout("float")
		result.float = {
			layout = host_layout(terminal),
			same_buffer = terminal.bufnr == first.bufnr,
			same_job = terminal.job_id == first.job_id,
			shows_buffer = vim.api.nvim_win_get_buf(terminal.window) == first.bufnr,
			old_window_closed = not vim.api.nvim_win_is_valid(split_window),
			markers = has_line(terminal.bufnr, "before split") and has_line(terminal.bufnr, "before float"),
			running = vim.fn.jobwait({ terminal.job_id }, 0)[1] == -1,
		}
	]])

	assert.same({
		split = {
			layout = "split",
			same_buffer = true,
			same_job = true,
			shows_buffer = true,
			old_window_closed = true,
			marker = true,
		},
		float = {
			layout = "float",
			same_buffer = true,
			same_job = true,
			shows_buffer = true,
			old_window_closed = true,
			markers = true,
			running = true,
		},
	}, child.lua_get("result"))
end

T["put with insert on a focused term enters terminal mode"] = function()
	child.lua([[
		configure("split", "bottom")
		term = Term:new({ cmd = "cat" }, function() end)
		term:focus()
	]])
	wait_for_mode("t", "after focusing the terminal")
	child.lua([[vim.cmd.stopinsert()]])
	wait_for_mode("nt")
	child.lua([[term:put("hello", true)]])
	wait_for_mode("t", "after putting text with insert")
end

for _, shown in ipairs({ false, true }) do
	local name = shown and "shown" or "new"

	T["put with insert on a " .. name .. " term without focus leaves the focused buffer in normal mode"] = function()
		child.lua("shown = ...", { shown })
		child.lua([[
			configure("split", "bottom")
			vim.bo.modifiable = false
			editing = vim.api.nvim_get_current_win()
			term = Term:new({ cmd = "cat" }, function() end)
			if shown then
				term:focus()
				vim.api.nvim_set_current_win(editing)
			end
		]])
		child.lua([[
			vim.wait(50)
			vim.v.errmsg = ""
			term:put("hello", true)
			vim.api.nvim_set_current_win(editing)
		]])
		child.lua([[
			vim.wait(200)
			result = {
				errmsg = vim.v.errmsg,
				focused = vim.api.nvim_get_current_win() == editing,
				mode = vim.api.nvim_get_mode().mode,
			}
		]])

		assert.same({ errmsg = "", focused = true, mode = "n" }, child.lua_get("result"))
	end
end

for _, from in ipairs({ "float", "split" }) do
	T["switching from a focused " .. from .. " host keeps it focused in terminal mode"] = function()
		child.lua(([[
			configure("%s", "bottom")
			term = Term:new({ cmd = "cat" }, function() end)
			term:focus()
		]]):format(from))
		wait_for_mode("t", "before toggling the focused host")
		child.lua([[require("neoplane").toggle_layout()]])
		child.lua([[
			vim.wait(50)
			result = {
				layout = host_layout(term.terminal),
				focused = vim.api.nvim_get_current_win() == term.terminal.window,
				mode = vim.api.nvim_get_mode().mode,
			}
		]])

		assert.same({
			layout = from == "float" and "split" or "float",
			focused = true,
			mode = "t",
		}, child.lua_get("result"))
	end

	T["switching from an unfocused " .. from .. " host leaves focus and mode alone"] = function()
		child.lua(([[
			configure("%s", "bottom")
			focus_events = 0
			term = Term:new({ cmd = "cat" }, function(event)
				if event.type == "focus" then
					focus_events = focus_events + 1
				end
			end)
			term:focus()
		]]):format(from))
		wait_for_mode("t", "Terminal mode before leaving the host")
		child.lua([[
			vim.cmd.stopinsert()
			vim.cmd("noautocmd wincmd p")
			editing = vim.api.nvim_get_current_win()
		]])
		wait_for_mode("n", "Normal mode in the editing window before toggling the host")
		child.lua([[
			focus_events = 0
			require("neoplane").toggle_layout()
		]])
		child.lua([[
			vim.wait(50)
			result = {
				layout = host_layout(term.terminal),
				editing_focused = vim.api.nvim_get_current_win() == editing,
				mode = vim.api.nvim_get_mode().mode,
				focus_events = focus_events,
			}
		]])

		assert.same({
			layout = from == "float" and "split" or "float",
			editing_focused = true,
			mode = "n",
			focus_events = 0,
		}, child.lua_get("result"))
	end

	T["switching from " .. from .. " in another tabpage keeps the host in its own tabpage"] = function()
		child.lua(([[
			configure("%s", "bottom")
			local terminal = Terminal.new({ cmd = "cat" })
			terminal:open()
			host_tab = vim.api.nvim_get_current_tabpage()
			vim.cmd("noautocmd tabnew")
			other_tab = vim.api.nvim_get_current_tabpage()
			require("neoplane").toggle_layout()
			result = {
				layout = host_layout(terminal),
				host_in_own_tab = vim.api.nvim_win_get_tabpage(terminal.window) == host_tab,
				current_is_other = vim.api.nvim_get_current_tabpage() == other_tab,
				other_tab_wins = #vim.api.nvim_tabpage_list_wins(other_tab),
				host_tab_hosts = #vim.tbl_filter(function(win)
					return vim.api.nvim_win_get_buf(win) == terminal.bufnr
				end, vim.api.nvim_tabpage_list_wins(host_tab)),
			}
		]]):format(from))

		assert.same({
			layout = from == "float" and "split" or "float",
			host_in_own_tab = true,
			current_is_other = true,
			other_tab_wins = 1,
			host_tab_hosts = 1,
		}, child.lua_get("result"))
	end

	T["switching while hidden from " .. from .. " keeps the host closed until the next show"] = function()
		child.lua(([[
			configure("%s", "bottom")
			local host = require("neoplane.terms.host")
			local terminal = Terminal.new({ cmd = "cat" })
			terminal:open()
			terminal:close()
			require("neoplane").toggle_layout()
			result = {
				layout = host.layout(),
				window = terminal.window,
				current = host.current(),
				visible = visible(),
			}
			terminal:open()
			result.shown = host_layout(terminal)
		]]):format(from))

		local to = from == "float" and "split" or "float"
		assert.same({ layout = to, visible = 0, shown = to }, child.lua_get("result"))
	end

	T["switching from " .. from .. " keeps exactly one terminal visible and in view"] = function()
		child.lua(([[
			configure("%s", "bottom")
			local host = require("neoplane.terms.host")
			local a = Term:new({ cmd = "cat" }, function() end)
			local b = Term:new({ cmd = "cat" }, function() end)
			a:focus()
			b:focus()
			require("neoplane").toggle_layout()
			result = {
				visible = visible(),
				current_is_b = host.current() == b.terminal,
				b_shows_buffer = vim.api.nvim_win_get_buf(b.terminal.window) == b.terminal.bufnr,
				b_in_view = b:is_in_view() == true,
				a_window = a.terminal.window,
				a_in_view = a:is_in_view() == true,
			}
			b:toggle()
			result.hidden = {
				visible = visible(),
				b_window = b.terminal.window,
				b_in_view = b:is_in_view() == true,
				current = host.current(),
			}
		]]):format(from))

		assert.same({
			visible = 1,
			current_is_b = true,
			b_shows_buffer = true,
			b_in_view = true,
			a_in_view = false,
			hidden = { visible = 0, b_in_view = false },
		}, child.lua_get("result"))
	end
end

T["switching a split host that is the last window to float keeps the editor open"] = function()
	child.lua([[
		configure("split", "bottom")
		local host = require("neoplane.terms.host")
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		vim.cmd.only()
		local previous = terminal.window
		require("neoplane").set_layout("float")
		result = {
			layout = host_layout(terminal),
			previous_valid = vim.api.nvim_win_is_valid(previous),
			previous_buftype = vim.bo[vim.api.nvim_win_get_buf(previous)].buftype,
			previous_winfixheight = vim.wo[previous].winfixheight,
			windows = #vim.api.nvim_tabpage_list_wins(0),
			current = host.current() == terminal,
		}
		terminal:close()
		result.after_hide = { window = terminal.window, windows = #vim.api.nvim_tabpage_list_wins(0) }
	]])

	assert.same({
		layout = "float",
		previous_valid = true,
		previous_buftype = "nofile",
		previous_winfixheight = false,
		windows = 2,
		current = true,
		after_hide = { windows = 1 },
	}, child.lua_get("result"))
end

T["switching from split in another tabpage keeps the tabpage when the host is its only window"] = function()
	child.lua([[
		configure("split", "bottom")
		local host = require("neoplane.terms.host")
		local terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		host_tab = vim.api.nvim_get_current_tabpage()
		vim.cmd.only()
		vim.cmd.tabnew()
		require("neoplane").set_layout("float")
		result = {
			layout = host_layout(terminal),
			host_in_own_tab = vim.api.nvim_win_get_tabpage(terminal.window) == host_tab,
			current_is_host = host.current() == terminal,
			tabpages = #vim.api.nvim_list_tabpages(),
		}
	]])

	assert.same({
		layout = "float",
		host_in_own_tab = true,
		current_is_host = true,
		tabpages = 2,
	}, child.lua_get("result"))
end

T[":NeoplaneToggleLayout toggles the layout and re-hosts the visible terminal"] = function()
	child.lua([[
		terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		bufnr = terminal.bufnr
	]])
	child.cmd("NeoplaneToggleLayout")
	child.lua([[
		result = { layout = require("neoplane.terms.host").layout(), hosted = host_layout(terminal) }
	]])
	child.cmd("NeoplaneToggleLayout")
	child.lua([[
		result.toggled_back = { layout = require("neoplane.terms.host").layout(), hosted = host_layout(terminal) }
		result.same_buffer = terminal.bufnr == bufnr
	]])

	assert.same({
		layout = "split",
		hosted = "split",
		toggled_back = { layout = "float", hosted = "float" },
		same_buffer = true,
	}, child.lua_get("result"))
end

T["set_layout leaves the configured layout unchanged"] = function()
	child.lua([[require("neoplane").set_layout("split")]])

	assert.same("float", child.lua_get([[require("neoplane.config").terminal.layout]]))
end

T["toggle_layout switches away from the layout of the shown host"] = function()
	child.lua([[
		terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		configure("split", "bottom")
		require("neoplane").toggle_layout()
	]])

	assert.same("split", child.lua_get([[host_layout(terminal)]]))
end

T["job start failure reasons omit tracebacks and preserve the error"] = function()
	child.lua([[
		local reasons = {}
		local terminal = Terminal.new({
			cmd = "cat",
			dir = vim.fs.joinpath(root, "missing-directory"),
			on_start_failure = function(reason) table.insert(reasons, reason) end,
		})
		terminal:open()
		terminal:spawn()
		result = reasons
	]])
	local reasons = child.lua_get("result")
	assert.same(2, #reasons)
	for _, reason in ipairs(reasons) do
		assert(reason:find("directory", 1, true), reason)
		assert(not reason:find("\nstack traceback:", 1, true), reason)
	end
end

T["job start failure reasons retain multiline errors and numeric failures"] = function()
	child.lua([[
		local reasons = {}
		local terminal = Terminal.new({ on_start_failure = function(reason) table.insert(reasons, reason) end })
		local jobstart = vim.fn.jobstart
		vim.fn.jobstart = function() error("first line\nsecond line", 0) end
		terminal:spawn()
		vim.fn.jobstart = function() return 0 end
		terminal:spawn()
		vim.fn.jobstart = jobstart
		result = reasons
	]])
	assert.same({ "Lua: first line\nsecond line", "jobstart returned 0" }, child.lua_get("result"))
end

T["a job that cannot start reports a failure through on_failure, or raises without it"] = function()
	child.lua([[
		local failures, events = {}, {}
		local term = Term:new({
			cmd = { vim.fs.joinpath(root, "missing-command") },
			on_failure = function(code, reason)
				table.insert(failures, { code = code, reason = reason })
			end,
		}, function(event)
			if event.type ~= "processing" then
				table.insert(events, event.type == "status" and event.value or event.type)
			end
		end)
		local before = vim.api.nvim_list_bufs()
		local function attempt()
			local ok = pcall(term.focus, term)
			vim.wait(50)
			return {
				ok = ok,
				mode = vim.api.nvim_get_mode().mode,
				bufnr = term.terminal.bufnr,
				window = term.terminal.window,
				buffers = #vim.api.nvim_list_bufs() - #before,
			}
		end
		local first = attempt()
		local second = attempt()
		local plain = Term:new({ cmd = { vim.fs.joinpath(root, "missing-command") } }, function() end)
		local plain_ok, plain_err = pcall(plain.focus, plain)
		result = {
			first = first,
			second = second,
			failures = failures,
			events = events,
			plain_ok = plain_ok,
			plain_not_executable = tostring(plain_err):find("not executable", 1, true) ~= nil,
		}
	]])
	local result = child.lua_get("result")
	for _, attempt in ipairs({ result.first, result.second }) do
		assert.same({ ok = true, mode = "n", buffers = 0 }, attempt)
	end
	assert.same(2, #result.failures)
	for _, failure in ipairs(result.failures) do
		assert.same(nil, failure.code)
		assert(failure.reason:find("not executable", 1, true), failure.reason)
	end
	assert.same({ "failure", "failure" }, result.events)
	assert.same(false, result.plain_ok)
	assert.same(true, result.plain_not_executable)
end

T["put on a term whose job cannot start sends nothing and raises nothing"] = function()
	child.lua([[
		local failures, sent = 0, 0
		local chan_send = vim.api.nvim_chan_send
		vim.api.nvim_chan_send = function(...)
			sent = sent + 1
			return chan_send(...)
		end
		local term = Term:new({
			cmd = { vim.fs.joinpath(root, "missing-command") },
			on_failure = function()
				failures = failures + 1
			end,
		}, function() end)
		vim.v.errmsg = ""
		local ok = pcall(term.put, term, "hello", true)
		vim.wait(50)
		result = { ok = ok, failures = failures, sent = sent, errmsg = vim.v.errmsg, mode = vim.api.nvim_get_mode().mode }
	]])
	assert.same({ ok = true, failures = 1, sent = 0, errmsg = "", mode = "n" }, child.lua_get("result"))
end

T["a job that cannot start leaves the previously shown terminal in the host"] = function()
	child.lua([[
		local shown = Term:new({ cmd = "cat" }, function() end)
		shown:focus()
		local failing = Term:new({
			cmd = { vim.fs.joinpath(root, "missing-command") },
			on_failure = function() end,
		}, function() end)
		local opened = failing:focus()
		local window = shown.terminal.window
		result = {
			opened = opened,
			window_valid = window ~= nil and vim.api.nvim_win_is_valid(window),
			shows_buffer = window ~= nil and vim.api.nvim_win_get_buf(window) == shown.terminal.bufnr,
			current = require("neoplane.terms.host").current() == shown.terminal,
			failing_window = failing.terminal.window,
		}
	]])
	assert.same({ opened = false, window_valid = true, shows_buffer = true, current = true }, child.lua_get("result"))
end

local deleted_starts = {}
for _, path in ipairs({ "open", "spawn", "reused spawn" }) do
	for _, event in ipairs({ "TermOpen", "FileType" }) do
		for _, reporting in ipairs({ true, false }) do
			table.insert(deleted_starts, { path, event, reporting })
		end
	end
end

T["a buffer deleted by an autocmd while its job starts"] = MiniTest.new_set({ parametrize = deleted_starts })
T["a buffer deleted by an autocmd while its job starts"]["fails that start only"] = function(path, event, reporting)
	child.lua(
		[==[
		local path, event, reporting = ...
		local host = require("neoplane.terms.host")
		local reason = "Terminal buffer deleted during startup"

		local function expect(expected, actual)
			assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
		end

		local function check(layout, order, code)
			configure(layout)
			local shown = Terminal.new({ cmd = "cat" })
			shown:open()
			local shown_bufnr, shown_job = shown.bufnr, shown.job_id
			local calls = {}
			local function record(name)
				return function(_, _, exit_code)
					table.insert(calls, exit_code and name .. " " .. exit_code or name)
				end
			end
			local terminal = Terminal.new({
				cmd = "exit 7",
				on_create = record("on_create"),
				on_open = record("on_open"),
				on_exit = record("on_exit"),
				on_start_failure = reporting and function(failure) table.insert(calls, failure) end or nil,
			})
			if path == "reused spawn" then
				terminal:spawn()
				wait_for(function() return calls[2] == "on_exit 7" end)
				vim.bo[terminal.bufnr].modified = false
			end
			calls = {}
			vim.fn.delete(launch_marker)
			terminal.cmd = order == "wait, delete" and "exit " .. code
				or "trap 'exit " .. code .. "' HUP; touch " .. vim.fn.shellescape(launch_marker) .. "; while :; do sleep 0.02; done"

			local jobstart = vim.fn.jobstart
			local exit_status, bufnr
			vim.fn.jobstart = function(cmd, opts)
				local on_exit = opts.on_exit
				opts.on_exit = function(job_id, status)
					exit_status = status
					on_exit(job_id, status)
				end
				return jobstart(cmd, opts)
			end
			local function wait_for_exit() wait_for(function() return exit_status end) end
			vim.api.nvim_create_autocmd(event, {
				once = true,
				pattern = event == "FileType" and "neoplane-terminal" or "*",
				callback = function(args)
					bufnr = args.buf
					if order == "wait, delete" then
						wait_for_exit()
					else
						wait_until_launched()
					end
					local ok, err = pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
					if order == "delete, wait" then wait_for_exit() end
					if not ok and event == "TermOpen" then error(err, 0) end
				end,
			})
			local method = path == "open" and "open" or "spawn"
			local ok, result = pcall(terminal[method], terminal)
			vim.fn.jobstart = jobstart
			wait_for_exit()
			vim.wait(20)

			expect({ code, false }, { exit_status, vim.api.nvim_buf_is_valid(bufnr) })
			expect(reporting and { reason } or {}, calls)
			if reporting then
				assert(ok and not result, result)
			else
				expect({ false, reason }, { ok, result })
			end
			expect({}, { terminal.bufnr, terminal.job_id, terminal.window })
			assert(host.current() == shown and shown.bufnr == shown_bufnr)
			expect(-1, vim.fn.jobwait({ shown_job }, 0)[1])
			expect(2, #vim.api.nvim_list_wins())

			calls = {}
			terminal.cmd = "exit 9"
			assert(terminal:open())
			wait_for(function() return #calls == 3 end)
			vim.wait(20)
			expect({ "on_create", "on_open", "on_exit 9" }, calls)
			terminal:shutdown()
			shown:shutdown()
		end

		for _, layout in ipairs({ "float", "split" }) do
			for _, order in ipairs({ "delete", "delete, wait", "wait, delete" }) do
				for _, code in ipairs({ 0, 5 }) do
					check(layout, order, code)
				end
			end
		end
	]==],
		{ path, event, reporting }
	)
end

T["nothing else starts until the start of a deleted buffer has failed"] = function()
	child.lua([[
		local starts, failures, nested = 0, {}, {}
		local terminal = Terminal.new({
			cmd = launch_cat,
			on_start_failure = function(reason) table.insert(failures, reason) end,
		})
		vim.api.nvim_create_autocmd("TermOpen", {
			callback = function(event)
				starts = starts + 1
				if starts == 1 then
					wait_until_launched()
					vim.api.nvim_buf_delete(event.buf, { force = true })
					nested = { terminal:open(), #failures }
				end
			end,
		})
		local first = terminal:open()
		result = { first = first, nested = nested, starts = starts, failures = #failures, retried = terminal:open() }
	]])
	assert.same(
		{ first = false, nested = { false, 0 }, starts = 1, failures = 1, retried = true },
		child.lua_get("result")
	)
end

T["a failed start is reported although restoring the host raises"] = MiniTest.new_set({
	parametrize = { { "TermOpen", true }, { "TermOpen", false }, { "directory", true } },
})
T["a failed start is reported although restoring the host raises"]["and can be retried"] = function(cause, reporting)
	child.lua(
		[==[
		local cause, reporting = ...
		local schedule = vim.schedule
		vim.schedule = function(callback)
			schedule(function()
				local ok, err = pcall(callback)
				if not ok then vim.v.errmsg = tostring(err) end
			end)
		end
		local shown = Term:new({ cmd = "cat" }, function() end)
		shown:focus()
		local failures, statuses = {}, {}
		local term = Term:new({
			cmd = launch_cat,
			on_failure = reporting and function(code, reason)
				table.insert(failures, reason)
				assert(code == nil)
			end or nil,
		}, function(event)
			if event.type == "status" then table.insert(statuses, event.value) end
		end)
		vim.api.nvim_create_autocmd("TermOpen", {
			once = true,
			callback = function(event)
				wait_until_launched()
				vim.api.nvim_buf_delete(event.buf, { force = true })
			end,
		})
		local dir = term.terminal.dir
		if cause == "directory" then term.terminal.dir = root .. "/missing" end
		vim.api.nvim_create_autocmd("BufEnter", {
			buffer = shown.terminal.bufnr,
			once = true,
			callback = function() error("BufEnter failed", 0) end,
		})
		local buffers = #vim.api.nvim_list_bufs()
		vim.v.errmsg = ""
		local ok, result = pcall(term.focus, term)
		vim.wait(50)
		local reason = cause == "directory" and "directory" or "Terminal buffer deleted during startup"
		local label = vim.inspect({ ok, result, failures, statuses, vim.v.errmsg })
		assert(vim.v.errmsg:find("BufEnter failed", 1, true), label)
		if reporting then
			assert(ok and result == false and #failures == 1 and failures[1]:find(reason, 1, true), label)
			assert(vim.deep_equal(statuses, { "failure" }), label)
		else
			assert(not ok and result == reason and #statuses == 0, label)
		end
		assert(term.terminal.bufnr == nil and #vim.api.nvim_list_bufs() == buffers, label)
		vim.api.nvim_clear_autocmds({ event = "TermOpen" })
		term.terminal.dir = dir
		assert(term:focus() and vim.fn.jobwait({ term.terminal.job_id }, 0)[1] == -1)
	]==],
		{ cause, reporting }
	)
end

return T
