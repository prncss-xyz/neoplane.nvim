local M = {}

local function status_age(term)
	if not term.status_changed_at then
		return nil
	end
	local minutes = math.floor(os.difftime(os.time(), term.status_changed_at) / 60)
	if minutes < 1 then
		return nil
	end
	if minutes < 60 then
		return minutes .. "m"
	end
	return math.floor(minutes / 60) .. "h"
end

---Order the terms listed under one directory, in place.
---@param items table[]
function M.sort(items)
	table.sort(items, function(a, b)
		local a_key = a.key or ""
		local b_key = b.key or ""
		if a_key ~= b_key then
			return a_key < b_key
		end
		return (a.instance_count or 0) < (b.instance_count or 0)
	end)
end

---Status line of a term, to be completed with its status by `append_statuses`.
---@param item table
---@param format fun(item: table): string
---@return table
function M.row(item, format)
	local highlight = "NeoTreeFileName"
	if item.status == "failure" then
		highlight = "DiagnosticError"
	elseif item.changed or item.status == "killed" then
		highlight = "DiagnosticWarn"
	end
	return {
		instance_count = item.instance_count,
		item = item,
		text = format(item),
		term_status = item.status,
		highlight = highlight,
	}
end

---Append the status and its age to each row holding a `term_status`, aligned in one column.
---@param rows table[]
function M.append_statuses(rows)
	local status_column = 0
	for _, row in ipairs(rows) do
		if row.term_status then
			status_column = math.max(status_column, vim.fn.strdisplaywidth(row.text))
		end
	end
	for _, row in ipairs(rows) do
		if row.term_status then
			local padding = status_column - vim.fn.strdisplaywidth(row.text) + 1
			local age = status_age(row.item.term)
			local status = age and row.term_status .. " " .. age or row.term_status
			row.text = row.text .. string.rep(" ", padding) .. "(" .. status .. ")"
		end
	end
end

return M
