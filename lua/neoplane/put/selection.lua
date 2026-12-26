local M = {}
local region = require("neoplane.helpers.region")

local visual_types = {
	v = "v",
	V = "V",
	["\22"] = "\22",
	s = "v",
	S = "V",
	["\19"] = "\22",
}

local function selection(path, type_, start, end_, lines)
	return {
		path = path,
		start_row = start[2],
		start_col = start[3],
		end_row = end_[2],
		end_col = end_[3],
		linewise = type_ == "V",
		contents = table.concat(lines, "\n") .. "\n",
	}
end

function M.capture()
	local type_ = visual_types[vim.fn.mode()]
	if not type_ then
		return nil
	end

	local anchor = vim.fn.getpos("v")
	local cursor = vim.fn.getpos(".")
	local start, end_ = anchor, cursor
	if cursor[2] < anchor[2] or (cursor[2] == anchor[2] and cursor[3] < anchor[3]) then
		start, end_ = cursor, anchor
	end

	local region_type, block_start, block_end = region.type(type_, anchor, cursor)
	if block_start then
		start, end_ = block_start, block_end
	end

	local lines = vim.fn.getregion(anchor, cursor, { type = region_type })
	local path = require("neoplane.put.path").display(vim.api.nvim_buf_get_name(0))
	return selection(path, type_, start, end_, lines)
end

local function can_reselect()
	local ok, err = pcall(vim.api.nvim_set_current_buf, 0)
	if not ok and not err:match("^E565:") then
		error(err, 0)
	end
	return ok
end

local function capture_last_block(restore)
	local view = vim.fn.winsaveview()
	vim.cmd("noautocmd normal! gv")
	local ok, value = pcall(M.capture)
	if not restore then
		vim.cmd("noautocmd normal! \27")
	end
	vim.fn.winrestview(view)
	if restore then
		restore()
	end
	assert(ok, value)
	return assert(value, "last blockwise selection could not be reselected")
end

local function capture_block_from_other_mode(bufnr)
	local scratch = assert(
		tonumber(vim.api.nvim_exec2("noautocmd echo nvim_create_buf(v:false, v:true)", { output = true }).output)
	)
	local key = "<Plug>(neoplane-read-last-block)"
	local value
	local ok, err = pcall(function()
		vim.keymap.set("n", key, function()
			value = vim.api.nvim_buf_call(bufnr, capture_last_block)
		end, { buffer = scratch, nowait = true })
		vim.api.nvim_buf_call(scratch, function()
			vim.cmd("noautocmd normal " .. vim.keycode(key))
		end)
	end)
	vim.cmd("noautocmd bwipeout! " .. scratch)
	assert(ok, err)
	return assert(value)
end

local function restore_visual(mode, type_)
	local win = vim.api.nvim_get_current_win()
	local anchor = vim.fn.getpos("v")
	local view = vim.fn.winsaveview()
	local keys = mode == type_ and type_ or type_ .. "\7"
	return function()
		vim.api.nvim_win_call(win, function()
			vim.fn.setpos(".", anchor)
			vim.cmd("noautocmd normal! " .. keys)
			vim.fn.winrestview(view)
		end)
	end
end

function M.get(ctx)
	-- exit visual/select mode in the target buffer so marks are set
	local mode = vim.fn.mode()
	local active_type = visual_types[mode]
	if vim.api.nvim_get_current_buf() == ctx.bufnr and active_type then
		vim.cmd("noautocmd normal! \27")
		mode, active_type = "n", nil
	end

	local type_ = vim.api.nvim_buf_call(ctx.bufnr, vim.fn.visualmode)
	if type_ == "\22" and can_reselect() then
		if mode ~= "n" and not active_type then
			return capture_block_from_other_mode(ctx.bufnr)
		end
		local restore = active_type and restore_visual(mode, active_type)
		return vim.api.nvim_buf_call(ctx.bufnr, function()
			return capture_last_block(restore)
		end)
	end

	local start_mark = vim.api.nvim_buf_get_mark(ctx.bufnr, "<")
	local end_mark = vim.api.nvim_buf_get_mark(ctx.bufnr, ">")
	local start_row, start_col = start_mark[1] - 1, start_mark[2]
	local end_row, end_col = end_mark[1] - 1, end_mark[2] + 1
	if type_ == "V" then
		start_col = 0
		end_col = -1
	end

	local lines = vim.api.nvim_buf_get_text(ctx.bufnr, start_row, start_col, end_row, end_col, {})
	local path = require("neoplane.put.path").display(vim.api.nvim_buf_get_name(ctx.bufnr))
	return selection(path, type_, { 0, start_row + 1, start_col + 1 }, { 0, end_row + 1, end_mark[2] + 1 }, lines)
end

function M.span(value, instance)
	local path = require("neoplane.put.path").format(value.path)
	if value.linewise then
		if instance == nil or (instance.tag == "agent" or instance.key == "input") then
			return string.format("@%s:L%i-L%i", path, value.start_row, value.end_row)
		end
		return string.format("%s:%i-%i", path, value.start_row, value.end_row)
	end

	if instance == nil or (instance.tag == "agent" or instance.key == "input") then
		return string.format(
			"@%s:L%iC:%i-L%iC:%i",
			path,
			value.start_row,
			value.start_col,
			value.end_row,
			value.end_col
		)
	end
	return string.format("%s:%i:%i-%i:%i", path, value.start_row, value.start_col, value.end_row, value.end_col)
end

return M
