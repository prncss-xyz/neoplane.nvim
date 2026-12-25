local M = {}
local config = require("neoplane.config")

local function ui_input(prompt, callback)
	vim.ui.input({ prompt = prompt }, callback)
end

---@param mode string
---@return boolean
local function is_blockwise_dollar(mode)
	return mode == "\22" and vim.fn.getcurpos()[5] == vim.v.maxcol
end

---Type of the active visual region. A blockwise `$` selection gets the width that reaches the end of its longest line,
---measured with 'linebreak' off as the visual operators do.
---@param mode string
---@param anchor integer[]
---@param cursor integer[]
---@return string
local function region_type(mode, anchor, cursor)
	if not is_blockwise_dollar(mode) then
		return mode
	end
	local linebreak = vim.wo.linebreak
	vim.wo[0][0].linebreak = false
	local left = math.huge
	for _, position in ipairs({ anchor, cursor }) do
		left = math.min(left, vim.fn.virtcol({ position[2], position[3], position[4] }, true)[1])
	end
	local right = 0
	for lnum = math.min(anchor[2], cursor[2]), math.max(anchor[2], cursor[2]) do
		right = math.max(right, vim.fn.virtcol({ lnum, "$" }))
	end
	vim.wo[0][0].linebreak = linebreak
	return mode .. (right - left + 1)
end

local selection_namespace = vim.api.nvim_create_namespace("neoplane-prompt-selection")

---@return string? text nil outside visual mode
local function selected_text()
	local mode = vim.fn.mode()
	if mode:match("[vV\22]") then
		local anchor, cursor = vim.fn.getpos("v"), vim.fn.getpos(".")
		local lines = vim.fn.getregion(anchor, cursor, { type = region_type(mode, anchor, cursor) })
		return table.concat(lines, "\n")
	end
end

local function normal(keys)
	vim.cmd.normal({ keys, bang = true, mods = { keepjumps = true } })
end

---Follow the visual selection through later edits of its buffer, with an extmark. Calling `delete` releases it; that of
---a prompt that never calls it, or that is cancelled, stays until the buffer closes.
---@return fun() delete Delete the selection without filling a register, whatever the current buffer and mode are; warn
---and delete nothing when the lines it is on changed, or when its buffer was closed or is not modifiable.
local function track_selection()
	local bufnr = vim.api.nvim_get_current_buf()
	local mode = vim.fn.mode()
	local extend = is_blockwise_dollar(mode) and "$" or ""
	local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
	if from[2] > to[2] or from[2] == to[2] and from[3] > to[3] then
		from, to = to, from
		extend = "o" .. extend
	end
	local lines = vim.api.nvim_buf_get_lines(bufnr, from[2] - 1, to[2], true)
	local mark = vim.api.nvim_buf_set_extmark(bufnr, selection_namespace, from[2] - 1, 0, {
		end_row = to[2] - 1,
		end_col = #lines[#lines],
	})

	local function delete()
		if not vim.api.nvim_buf_is_loaded(bufnr) then
			return false
		end
		local row, col, range =
			unpack(vim.api.nvim_buf_get_extmark_by_id(bufnr, selection_namespace, mark, { details = true }))
		vim.api.nvim_buf_del_extmark(bufnr, selection_namespace, mark)
		if
			not row
			or col ~= 0
			or range.end_col ~= #lines[#lines]
			or not vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, row, range.end_row + 1, false), lines)
			or not vim.bo[bufnr].modifiable
		then
			return false
		end
		vim.api.nvim_buf_call(bufnr, function()
			vim.fn.setpos("'[", { 0, row + 1, from[3], from[4] })
			vim.fn.setpos("']", { 0, range.end_row + 1, to[3], to[4] })
			normal(mode .. '`[o`]' .. extend .. '"_d')
		end)
		return true
	end

	return function()
		if vim.fn.mode():match("[vVsS\19\22]") then
			normal("\27")
		end
		if not delete() then
			vim.notify(
				"The selection was not deleted: its lines changed, or its buffer was closed or is not modifiable",
				vim.log.levels.WARN
			)
		end
	end
end

---Track the last visual selection of the current buffer, as `track_selection` does the active one.
---@return fun() delete
function M.track_last_selection()
	normal("gv")
	local delete = track_selection()
	normal("\27")
	return delete
end

---The input a prompt reads from: the visual selection when there is one, else what `read` asks for.
---It calls `continuation(contents, delete_selection, finish)`; `delete_selection` is nil without a selection, and
---otherwise deletes the text of `contents` from its buffer.
local function input_for_current_mode()
	local selection = selected_text()
	if selection and vim.trim(selection) == "" then
		selection = nil
	end
	local delete_selection = selection and track_selection()

	return function(prompt, continuation, read)
		if selection then
			continuation(selection, delete_selection)
			return
		end
		(read or ui_input)(prompt, function(input, finish)
			if input ~= nil and vim.trim(input) ~= "" then
				continuation(input, nil, finish)
			elseif finish then
				finish(false)
			end
		end)
	end
end

function M.run(contents, prompt, new_agent)
	local input = input_for_current_mode()
	vim.schedule(function()
		contents(input, prompt, new_agent)
	end)
end

function M.prompt(new_agent)
	local input = input_for_current_mode()
	local query = {
		tag = "agent",
		instance_count = vim.v.count > 0 and vim.v.count or nil,
	}
	local choices = vim.tbl_keys(config.prompts)
	vim.ui.select(choices, {
		prompt = "Select prompt: ",
	}, function(choice)
		if not choice then
			return
		end
		local contents = config.prompts[choice]
		if not contents then
			return
		end
		vim.schedule(function()
			if type(contents) == "string" then
				return require("neoplane.terms").put(query, contents, { new = new_agent })
			end
			contents(input, choice, new_agent, query)
		end)
	end)
end

return M
