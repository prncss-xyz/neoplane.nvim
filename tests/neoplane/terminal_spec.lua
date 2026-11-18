local child = MiniTest.new_child_neovim()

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
				function wait_for(predicate)
					assert(vim.wait(5000, predicate, 10), "Timed out")
				end
				function floats()
					return vim.tbl_filter(function(win)
						return vim.api.nvim_win_get_config(win).relative ~= ""
					end, vim.api.nvim_list_wins())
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
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["creates, shows, hides and exits terminals without toggleterm"] = function()
	child.lua([[
		require("neoplane.terms")
		local a = Term:new({ cmd = "cat" }, function() end)
		local statuses = {}
		local b = Term:new({ cmd = "read line" }, function(event)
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
			toggleterm_files = vim.api.nvim_get_runtime_file("lua/toggleterm*", true),
			shown = shown,
			hidden = hidden,
			statuses = statuses,
		}
	]])

	assert.same({
		toggleterm_files = {},
		shown = true,
		hidden = true,
		statuses = { "success" },
	}, child.lua_get("result"))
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
			style = vim.api.nvim_win_get_config(window).style,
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
		style = "minimal",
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

T["hiding closes the host and showing again reuses the buffer and job"] = function()
	child.lua([[
		terminal = Terminal.new({ cmd = "cat" })
		terminal:open()
		first = { bufnr = terminal.bufnr, job_id = terminal.job_id }
		vim.cmd.wincmd("p")
		vim.cmd.startinsert()
	]])
	child.lua([[wait_for(function() return vim.api.nvim_get_mode().mode == "i" end)]])
	child.lua([[
		terminal:close()
		result = { window = terminal.window, floats = #floats() }
	]])
	child.lua([[
		result.mode = vim.api.nvim_get_mode().mode
		terminal:open()
		result.same_buffer = terminal.bufnr == first.bufnr
		result.same_job = terminal.job_id == first.job_id
		result.running = vim.fn.jobwait({ terminal.job_id }, 0)[1] == -1
	]])

	assert.same({
		mode = "n",
		floats = 0,
		same_buffer = true,
		same_job = true,
		running = true,
	}, child.lua_get("result"))
end

T["keeps at most one terminal visible"] = function()
	child.lua([[
		local current = require("neoplane.terms.host").current
		local a = Term:new({ cmd = "cat" }, function() end)
		local b = Term:new({ cmd = "cat" }, function() end)
		a:focus()
		local host = a.terminal.window
		b:focus()
		result = {
			focus = {
				same_host = b.terminal.window == host,
				shows_b = vim.api.nvim_win_get_buf(host) == b.terminal.bufnr,
				a_window = a.terminal.window,
				floats = #floats(),
				current_is_b = current() == b.terminal,
			},
		}
		a:focus()
		b:toggle()
		result.toggle = {
			a_window = a.terminal.window,
			b_window = b.terminal.window,
			floats = #floats(),
			current = current(),
		}
		a:toggle()
		result.show = {
			current_is_a = current() == a.terminal,
			floats = #floats(),
		}
	]])

	assert.same({
		focus = { same_host = true, shows_b = true, floats = 1, current_is_b = true },
		toggle = { floats = 0 },
		show = { current_is_a = true, floats = 1 },
	}, child.lua_get("result"))
end

return T
