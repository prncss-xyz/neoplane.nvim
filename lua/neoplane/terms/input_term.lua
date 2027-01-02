local M = {}

local host = require("neoplane.terms.host")
local text_lock = require("neoplane.helpers.text_lock")
local window = require("neoplane.terms.window")
local processing_icon = require("neoplane.terms.format_item").processing_icon

local submit_key = "<C-CR>"
local cancel_key = "<C-c>"
local hide_key = "q"

---@class neoplane.InputTermOpts
---@field prompt string shown as the input term's display name and in its winbar
---@field cwd? string used for query matching and term_panel grouping; defaults to the checkout of the artifact file in the
---current buffer, else the cwd of the current window
---@field actions? table<string, fun(set_prompt: fun(prompt: string))>
---@field on_submit fun(contents: string, finish?: fun(success: boolean)) receives the draft on Submit, never after Cancel
---@field deferred_submit? boolean wait for the submit callback to finish

---@param prompt string
---@return string
local function winbar(instance_count, prompt, processing)
	return string.format(
		" %d %s%s  ·  %s submit · %s cancel · %s hide",
		instance_count,
		processing and processing_icon or "",
		(prompt:gsub("%%", "%%%%")),
		submit_key,
		cancel_key,
		hide_key
	)
end

---@return string
local function opening_cwd()
	local artifact_cwd = require("neoplane.terms.artifacts.cwd")
	local file = vim.api.nvim_buf_get_name(0)
	if file ~= "" and artifact_cwd.contains(file) then
		local checkout = artifact_cwd.context_dir()
		if checkout and require("neoplane.terms.artifacts.paths").is_checkout(checkout) then
			return checkout
		end
	end
	return vim.fn.getcwd()
end

---Create an input term item; it is not displayed until its `term:focus()` is called.
---Submit always hides the input term. It wipes the buffer at once or, for a deferred submission, only when it
---succeeds; Cancel wipes it. Wiping sends the `detach` event; an unloaded buffer is wiped on the next tick, or once
---Neovim accepts changes again, while `:edit!` keeps the input term alive.
---@param opts neoplane.InputTermOpts
---@param send fun(event: table)
---@return table item
function M.create(opts, send)
	assert(type(opts.prompt) == "string", "Input term requires a prompt")
	assert(type(opts.on_submit) == "function", "Input term requires an on_submit callback")
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.bo[bufnr].buftype = "acwrite"
	vim.bo[bufnr].bufhidden = "hide"
	vim.bo[bufnr].filetype = "markdown"
	vim.api.nvim_buf_set_name(bufnr, "neoplane://input/" .. bufnr)

	local ended = false
	local submitting = false
	local cursor = { 1, 0 }
	local prompt = opts.prompt
	local item

	local view = setmetatable({
		bufnr = bufnr,
	}, { __index = host.index({}) })

	function view:is_open()
		return self.window ~= nil
	end

	function view:is_current()
		return vim.api.nvim_get_current_buf() == self.bufnr
	end

	function view:close()
		if self:is_open() then
			local current = self:is_current()
			host.hide()
			if current then
				vim.cmd.stopinsert()
			end
		end
	end

	local function update_winbar()
		view.winbar = winbar(item.instance_count, prompt, opts.deferred_submit and submitting)
		if view:is_open() then
			vim.wo[view.window].winbar = view.winbar
		end
	end

	local function set_prompt(value)
		prompt = value
		item.display_name = value
		update_winbar()
	end

	local function set_editing_blocked(blocked)
		submitting = blocked
		vim.bo[bufnr].modifiable = not blocked
		update_winbar()
		send({ type = "processing", value = blocked })
	end

	local function save_cursor()
		cursor = vim.api.nvim_win_get_cursor(0)
	end

	---@return integer row
	---@return integer col
	---@return string line
	local function clamped_cursor()
		local row = math.min(cursor[1], vim.api.nvim_buf_line_count(bufnr))
		local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1]
		return row, math.min(cursor[2], #line), line
	end

	local function show()
		if view:is_open() then
			vim.api.nvim_set_current_win(view.window)
			return
		end
		update_winbar()
		host.show(view)
		local row, col = clamped_cursor()
		vim.api.nvim_win_set_cursor(view.window, { row, col })
		send({ type = "focus" })
	end

	---Enter insert mode at the last cursor position. From Visual or Select mode, `startinsert` is not reliable, so a key
	---is queued instead. It replaces an insert that another call left pending, and does nothing once insert mode is active
	---or the input term was left.
	local function enter_insert_at_cursor()
		local from_visual = vim.fn.mode():match("[vVsS\19\22]") ~= nil
		if from_visual then
			vim.cmd.normal({ "\27", bang = true })
			vim.cmd.stopinsert()
		end
		local row, col, line = clamped_cursor()
		vim.api.nvim_win_set_cursor(view.window, { row, col })
		if from_visual then
			local key = col == #line and "A" or "i"
			local enter =
				[[<Cmd>if mode() ==# "n" && bufnr() == %d | stopinsert | call feedkeys("%s", "ni") | endif<CR>]]
			vim.api.nvim_feedkeys(vim.keycode(enter:format(bufnr, key)), "ni", false)
		else
			vim.cmd.startinsert({ bang = col == #line })
		end
	end

	local function teardown()
		view:close()
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
	end

	local function submit()
		if ended or submitting then
			return
		end
		local contents = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
		submitting = true
		vim.cmd.stopinsert()
		if opts.deferred_submit then
			set_editing_blocked(true)
		end
		text_lock.schedule(function()
			if ended then
				return
			end
			if not opts.deferred_submit then
				ended = true
				teardown()
				return opts.on_submit(contents)
			end
			view:close()
			local settled = false
			opts.on_submit(contents, function(success)
				if settled then
					return
				end
				settled = true
				text_lock.run(function()
					if ended then
						return
					end
					if success then
						ended = true
						teardown()
					else
						set_editing_blocked(false)
					end
				end)
			end)
		end)
	end

	local function cancel()
		if ended then
			return
		end
		ended = true
		teardown()
	end

	local term = {}

	---Show the input term in the host and focus it; with `insert`, enter insert mode once displayed.
	---@param insert? boolean
	function term:focus(insert)
		show()
		if insert then
			text_lock.schedule(function()
				if view:is_open() then
					vim.api.nvim_set_current_win(view.window)
					enter_insert_at_cursor()
				end
			end)
		end
	end

	function term:toggle()
		if view:is_open() then
			view:close()
		else
			show()
		end
	end

	---Insert `str` at the cursor of the current window when it displays the input term, else at the input term's last
	---cursor position, leave the cursor after it and show it. Do nothing while a submission is pending.
	---@param str string
	---@param start_insert? boolean
	function term:put(str, start_insert)
		if submitting then
			return
		end
		local source_window = view:is_current() and vim.api.nvim_get_current_win() or view.window
		if source_window then
			cursor = vim.api.nvim_win_get_cursor(source_window)
		end
		local row, col = clamped_cursor()
		local lines = vim.split(str, "\n", { plain = true })
		vim.api.nvim_buf_set_text(bufnr, row - 1, col, row - 1, col, lines)
		self:focus(start_insert)
		cursor = { row + #lines - 1, (#lines == 1 and col or 0) + #lines[#lines] }
		vim.api.nvim_win_set_cursor(view.window, cursor)
	end

	term.kill = cancel

	function term:restart()
		if submitting then
			return
		end
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
		vim.bo[bufnr].modified = false
		cursor = { 1, 0 }
		if view:is_open() then
			vim.api.nvim_win_set_cursor(view.window, cursor)
		end
	end

	function term:is_open()
		return view:is_open()
	end

	---Whether the current buffer is the one of the input term.
	function term:is_current()
		return view:is_current()
	end

	function term:is_in_view()
		return window.is_in_view(view.window)
	end

	function term:read(_, cb)
		cb({})
	end

	vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, { buffer = bufnr, callback = save_cursor })
	vim.api.nvim_create_autocmd("BufWriteCmd", { buffer = bufnr, callback = submit })
	vim.api.nvim_create_autocmd("BufUnload", {
		buffer = bufnr,
		callback = function()
			text_lock.schedule(function()
				if vim.api.nvim_buf_is_valid(bufnr) and not vim.api.nvim_buf_is_loaded(bufnr) then
					vim.api.nvim_buf_delete(bufnr, { force = true })
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = bufnr,
		once = true,
		callback = function()
			ended = true
			send({ type = "detach" })
		end,
	})
	vim.keymap.set({ "n", "i", "v", "s", "o", "c" }, submit_key, submit, { buffer = bufnr, silent = true })
	vim.keymap.set({ "n", "i" }, cancel_key, function()
		vim.cmd.stopinsert()
		cancel()
	end, { buffer = bufnr, silent = true, nowait = true })
	vim.keymap.set("n", hide_key, function()
		view:close()
	end, { buffer = bufnr, silent = true, nowait = true })

	for key, action in pairs(opts.actions or {}) do
		vim.keymap.set({ "n", "i" }, key, function()
			action(set_prompt)
		end, { buffer = bufnr, silent = true })
	end

	item = {
		type = "input",
		display_name = opts.prompt,
		cwd = opts.cwd or opening_cwd(),
		status = "idle",
		term = term,
	}
	return item
end

return M
