local M = {}

local tasks = {}
local projects = {}
local listeners = {}
local auto_owners = {}
local auto_step_listeners = {}

local function notify()
	for listener in pairs(listeners) do
		listener()
	end
end

---@param path string task file the terminal's step belongs to
---@param project string
---@param owner table terminal item; a task stays active while any owner remains. An owner with `auto_step` set also counts toward `auto_step_count` until removed.
function M.add(path, project, owner)
	if owner.auto_step then
		auto_owners[owner] = true
	end
	local entry = tasks[path]
	if entry == nil then
		entry = { project = project, owners = {} }
		tasks[path] = entry
		projects[project] = (projects[project] or 0) + 1
	end
	local fresh = next(entry.owners) == nil
	entry.owners[owner] = true
	if fresh then
		notify()
	end
end

---Stop counting `owner` toward `auto_step_count`; its task stays active.
---@param owner table
function M.release_auto_step(owner)
	if auto_owners[owner] then
		auto_owners[owner] = nil
		for listener in pairs(auto_step_listeners) do
			listener()
		end
	end
end

---@param path string
---@param owner table
function M.remove(path, owner)
	local entry = tasks[path]
	if entry == nil or not entry.owners[owner] then
		return
	end
	entry.owners[owner] = nil
	M.release_auto_step(owner)
	if next(entry.owners) == nil then
		tasks[path] = nil
		projects[entry.project] = projects[entry.project] > 1 and projects[entry.project] - 1 or nil
		notify()
	end
end

function M.rollback(path, owner, report)
	local entry = tasks[path]
	local had_auto_step = auto_owners[owner] ~= nil
	auto_owners[owner] = nil
	local removed_task = false
	if entry and entry.owners[owner] then
		entry.owners[owner] = nil
		if next(entry.owners) == nil then
			tasks[path] = nil
			projects[entry.project] = projects[entry.project] > 1 and projects[entry.project] - 1 or nil
			removed_task = true
		end
	end
	local function inform(subscribers)
		for listener in pairs(subscribers) do
			local ok, err = pcall(listener)
			if not ok then
				report(err)
			end
		end
	end
	if had_auto_step then
		inform(auto_step_listeners)
	end
	if removed_task then
		inform(listeners)
	end
end

---@param path string
---@return boolean
function M.has(path)
	return tasks[path] ~= nil
end

---Projects with at least one active task, mapped to how many; do not mutate.
---@return table<string, integer>
function M.projects()
	return projects
end

---Terminals started by step-level auto triggers that have not detached or finished.
---@return integer
function M.auto_step_count()
	return vim.tbl_count(auto_owners)
end

---@param listener fun() called when an auto-step terminal stops counting
---@return fun() unsubscribe
function M.subscribe_auto_steps(listener)
	auto_step_listeners[listener] = true
	return function()
		auto_step_listeners[listener] = nil
	end
end

---@param listener fun()
---@return fun() unsubscribe
function M.subscribe(listener)
	listeners[listener] = true
	return function()
		listeners[listener] = nil
	end
end

return M
