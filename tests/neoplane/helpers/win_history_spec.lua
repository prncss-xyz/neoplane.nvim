local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

local function wait_for_mode(mode)
	assert(
		vim.wait(1000, function()
			return child.lua_get("vim.api.nvim_get_mode().mode") == mode
		end, 20),
		"Timed out waiting for mode " .. mode
	)
end

---Show a buffer of `kind` in a second window and go back to the first one, in terminal mode there when `from` is "t".
---@param kind string
---@param from "n"|"t"
local function setup(kind, from)
	child.lua(
		[==[
		local kind, from = ...
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		history = require("neoplane.helpers.win_history")
		vim.api.nvim_create_autocmd("WinEnter", { callback = history.on_win_enter })
		history.on_win_enter()
		local origin = vim.api.nvim_get_current_win()
		bufnr = vim.api.nvim_create_buf(true, false)
		local function run(script)
			local exited = false
			vim.api.nvim_create_autocmd("TermClose", { buffer = bufnr, callback = function() exited = true end })
			vim.api.nvim_buf_call(bufnr, function() vim.fn.jobstart({ "sh", "-c", script }, { term = true }) end)
			assert(vim.wait(3000, function()
				return vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "one"
			end, 5))
			return function() assert(vim.wait(3000, function() return exited end, 5)) end
		end
		local function lose_terminal()
			run("echo one; exec cat")
			local channel = vim.bo[bufnr].channel
			vim.api.nvim_create_autocmd("BufUnload", {
				buffer = bufnr,
				once = true,
				callback = function() error("autocmd failed") end,
			})
			local ok, err = pcall(vim.cmd, "bdelete! " .. bufnr)
			assert(not ok and err:find("autocmd failed"), err)
			assert(vim.wait(3000, function() return vim.tbl_isempty(vim.api.nvim_get_chan_info(channel)) end, 5))
		end
		local prepare = {
			["live terminal"] = function() run("echo one; exec cat") end,
			["exited terminal"] = function() run("echo one; exit 1")() end,
			["pty-less terminal"] = function() vim.api.nvim_open_term(bufnr, {}) end,
			["terminal left without its terminal"] = lose_terminal,
			["modifiable terminal left without its terminal"] = function()
				lose_terminal()
				vim.bo[bufnr].modifiable = true
			end,
			file = function() end,
			["unmodifiable file"] = function() vim.bo[bufnr].modifiable = false end,
		}
		prepare[kind]()
		vim.cmd.split()
		vim.api.nvim_set_current_buf(bufnr)
		target = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(origin)
		if from == "t" then
			vim.cmd.enew()
			vim.fn.jobstart({ "cat" }, { term = true })
			vim.keymap.set("t", "<F5>", history.focus_last_win)
			vim.cmd.startinsert()
		end
		function state()
			return {
				win = vim.api.nvim_get_current_win(),
				lines = vim.tbl_filter(function(line) return line ~= "" end, vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)),
				channel = vim.bo[bufnr].channel,
				channels = #vim.api.nvim_list_chans(),
			}
		end
		before = state()
		before.win = target
	]==],
		{ kind, from }
	)
end

T["focusing the last window"] = MiniTest.new_set({
	parametrize = {
		{ "live terminal", "n", "t" },
		{ "exited terminal", "n", "t" },
		{ "pty-less terminal", "n", "t" },
		{ "terminal left without its terminal", "n", "n" },
		{ "modifiable terminal left without its terminal", "n", "i" },
		{ "modifiable terminal left without its terminal", "t", "i" },
		{ "file", "n", "n" },
		{ "unmodifiable file", "n", "n" },
	},
})
T["focusing the last window"]["enters insert mode only in a buffer that accepts it"] = function(kind, from, mode)
	setup(kind, from)
	wait_for_mode(from)
	if from == "t" then
		child.type_keys("<F5>")
	else
		child.lua("history.focus_last_win()")
	end
	child.lua("vim.wait(50)")
	wait_for_mode(mode)
	assert.same(child.lua_get("before"), child.lua_get("state()"))
	assert.same("", child.lua_get("vim.v.errmsg"))
	assert.same(mode, child.lua_get("vim.api.nvim_get_mode().mode"))
end

T["passes keys queued after focusing the last window to a live terminal"] = function()
	setup("live terminal", "n")
	child.lua([[vim.keymap.set("n", "<F5>", history.focus_last_win)]])
	child.api.nvim_input("<F5>ls<CR>")
	assert(
		vim.wait(1000, function()
			return child.lua_get([[vim.tbl_contains(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), "ls")]])
		end, 20),
		"Timed out waiting for the terminal to receive the keys"
	)
	assert.same("", child.lua_get("vim.v.errmsg"))
end

return T
