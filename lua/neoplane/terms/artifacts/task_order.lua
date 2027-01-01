---Order of tasks. A comparison only reads values computed beforehand, since one that waits, or whose inputs change, while
---a list is being sorted fails.
local M = {}

---Plain text comparison of the directories of two tasks.
---@param left table
---@param right table
---@return boolean
function M.by_path(left, right)
	return left.cwd < right.cwd
end

---Whether `left` comes before `right` by latest eligible step, then priority, then age; nil when all three are equal.
---@param left table
---@param right table
---@param latest_steps table<string, integer> position of the latest eligible step by task path, without the tasks that have none
---@return boolean?
function M.precedes(left, right, latest_steps)
	local left_step, right_step = latest_steps[left.path] or 0, latest_steps[right.path] or 0
	if left_step ~= right_step then
		return left_step > right_step
	end
	if left.priority ~= right.priority then
		return left.priority > right.priority
	end
	if left.created ~= right.created then
		return left.created < right.created
	end
end

---Sort tasks in place in task order, exact ties by path.
---@param tasks table[]
---@param latest_steps table<string, integer> as for `precedes`
function M.sort(tasks, latest_steps)
	table.sort(tasks, function(left, right)
		local first = M.precedes(left, right, latest_steps)
		if first == nil then
			return M.by_path(left, right)
		end
		return first
	end)
end

---How many subtasks, at any depth, each directory has among the tasks of `items`.
---@param items { task: table }[]
---@return table<string, integer>
function M.subtask_counts(items)
	local counts = {}
	for _, item in ipairs(items) do
		for directory in vim.fs.parents(item.task.cwd) do
			counts[directory] = (counts[directory] or 0) + 1
		end
	end
	return counts
end

---Copy of `items` in the same order, except that a parent before one of its subtasks moves right after the last of them.
---@generic T: { task: table }
---@param items T[]
---@return T[]
function M.subtasks_first(items)
	local pending = M.subtask_counts(items)
	local waiting, result = {}, {}
	local function add(item)
		table.insert(result, item)
		for directory in vim.fs.parents(item.task.cwd) do
			pending[directory] = pending[directory] - 1
			local parent = waiting[directory]
			if parent and pending[directory] == 0 then
				waiting[directory] = nil
				add(parent)
			end
		end
	end
	for _, item in ipairs(items) do
		if (pending[item.task.cwd] or 0) > 0 then
			waiting[item.task.cwd] = item
		else
			add(item)
		end
	end
	return result
end

return M
