local M = {}

---Active tasks by task file. An owner is a term or a launch reserving its task; its value tells whether it is busy: its
---job runs or is still being prepared.
---@type table<string, { project: string, owners: table<table, boolean> }>
local tasks = {}
local listeners = {}
local auto_owners = {}
local retained = {}
local discounted = {}
local auto_step_listeners = {}

---@param report? fun(err: any) handles an error a listener raises, which otherwise propagates
local function inform(subscribers, report)
	for listener in pairs(subscribers) do
		if report then
			local ok, err = pcall(listener)
			if not ok then
				report(err)
			end
		else
			listener()
		end
	end
end

---@param path string
---@return boolean
function M.has(path)
	return tasks[path] ~= nil
end

---Whether any task runs or prepares a job, regardless of retained idle terms.
---@return boolean
function M.any_busy()
	for path in pairs(tasks) do
		if M.is_busy(path) then
			return true
		end
	end
	return false
end

---Whether an owner of the task runs or prepares a job.
---@param path string
---@return boolean
function M.is_busy(path)
	return tasks[path] ~= nil and vim.tbl_contains(vim.tbl_values(tasks[path].owners), true)
end

---Run `action` on the owners of a task, then notify when that changed whether it is active or busy.
local function change(path, action, report)
	local had, busy, occupied = M.has(path), M.is_busy(path), M.occupies(path)
	action()
	if M.has(path) ~= had or M.is_busy(path) ~= busy or M.occupies(path) ~= occupied then
		inform(listeners, report)
	end
end

---@param path string task file the owner belongs to
---@param project string
---@param owner table term item, or launch reserving the task before its term exists. The task stays active while any owner remains, busy or not. An owner with `auto_step` set also counts toward `auto_step_count` until released.
function M.add(path, project, owner, is_retained)
	if owner.auto_step then
		auto_owners[owner] = true
	end
	change(path, function()
		retained[owner] = is_retained or nil
		tasks[path] = tasks[path] or { project = project, owners = {} }
		tasks[path].owners[owner] = true
	end)
end

function M.retain(path, owner)
	change(path, function()
		retained[owner] = true
	end)
end

---@param path string
---@param owner table
---@param busy boolean
function M.set_busy(path, owner, busy)
	if tasks[path] and tasks[path].owners[owner] ~= nil then
		change(path, function()
			tasks[path].owners[owner] = busy
		end)
	end
end

---Stop counting `owner` toward `auto_step_count`; its task stays active.
---@param owner table
---@param report? fun(err: any)
function M.release_auto_step(owner, report)
	if auto_owners[owner] then
		auto_owners[owner] = nil
		inform(auto_step_listeners, report)
	end
end

---@param path string
---@param owner table
---@param report? fun(err: any) handles an error a listener raises, which otherwise propagates
function M.remove(path, owner, report)
	if tasks[path] and tasks[path].owners[owner] ~= nil then
		change(path, function()
			tasks[path].owners[owner] = nil
			retained[owner] = nil
			if next(tasks[path].owners) == nil then
				tasks[path] = nil
			end
			M.release_auto_step(owner, report)
		end, report)
	end
end

function M.set_discounted(paths)
	local before = {}
	for path in pairs(tasks) do
		before[path] = M.occupies(path)
	end
	discounted = paths
	for path in pairs(tasks) do
		if before[path] ~= M.occupies(path) then
			return true
		end
	end
	return false
end

function M.occupies(path)
	local entry = tasks[path]
	if not entry then
		return false
	end
	for owner in pairs(entry.owners) do
		if not discounted[path] or not retained[owner] then
			return true
		end
	end
	return false
end

---What the active tasks take, whatever started them: `count` tasks, and the projects and scopes that hold one.
---@return { count: integer, projects: table<string, true>, scopes: table<string, true> }
function M.occupancy()
	local paths = require("neoplane.terms.artifacts.paths")
	local result = { count = 0, projects = {}, scopes = {} }
	for path, entry in pairs(tasks) do
		if M.occupies(path) then
			result.count = result.count + 1
			result.projects[entry.project] = true
			result.scopes[paths.scope(path, entry.project)] = true
		end
	end
	return result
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

---@param listener fun() called when a task becomes active, busy, idle or free
---@return fun() unsubscribe
function M.subscribe(listener)
	listeners[listener] = true
	return function()
		listeners[listener] = nil
	end
end

return M
